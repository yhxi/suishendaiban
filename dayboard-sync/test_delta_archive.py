import concurrent.futures
import io
import json
import sqlite3
import tempfile
import unittest
import uuid
from contextlib import closing
from pathlib import Path

from todo_service import ApiError, Workspace, create_application


def uid():
    return str(uuid.uuid4())


def rows(snapshot):
    return {row["id"]: row for row in snapshot["tasks"]}


class DeltaArchiveTest(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.file = Path(root.name) / "tasks.sqlite3"
        self.workspace = Workspace(self.file)

    def add(self, **fields):
        key = uid()
        self.workspace.create({"id": key, "title": "Task", **fields})
        return key

    def assert_delta_matches_full(self, before, delta):
        self.assertTrue(delta["delta"])
        self.assertEqual(delta["baseRevision"], before["revision"])
        merged = rows(before)
        for identifier in delta["removedTaskIds"]:
            merged.pop(identifier, None)
        merged.update(rows(delta))
        actual = self.workspace.get()
        self.assertEqual(merged, rows(actual))
        self.assertEqual(delta["lists"], actual["lists"])
        self.assertEqual(delta["revision"], actual["revision"])

    def test_idle_and_multi_revision_delta(self):
        a, b = self.add(), self.add()
        snapshot = self.workspace.get()
        empty = self.workspace.get(since=snapshot["revision"])
        self.assert_delta_matches_full(snapshot, empty)
        self.assertEqual(empty["tasks"], [])
        self.assertEqual(empty["removedTaskIds"], [])
        self.workspace.patch(a, {"tags": ["work"]})
        self.workspace.patch(a, {"title": "Changed"})
        delta = self.workspace.patch(b, {"notes": "New"}, since=snapshot["revision"])
        self.assert_delta_matches_full(snapshot, delta)
        self.assertEqual(len(delta["tasks"]), 2)
        self.assertFalse("delta" in self.workspace.get(since=-1))
        self.assertFalse("delta" in self.workspace.get(since=100000))

    def test_lists_delete_and_tombstone_restore(self):
        list_id = uid()
        self.workspace.mutate_list(list_id, "POST", {"name": "Test"})
        task = self.add(listId=list_id)
        snapshot = self.workspace.get()
        delta = self.workspace.mutate_list(list_id, "PATCH", {"name": "Renamed"}, since=snapshot["revision"])
        self.assert_delta_matches_full(snapshot, delta)
        self.assertEqual(delta["tasks"], [])
        before_delete = self.workspace.get()
        delta = self.workspace.mutate_list(list_id, "DELETE", since=before_delete["revision"])
        self.assert_delta_matches_full(before_delete, delta)
        self.assertIsNone(delta["tasks"][0]["listId"])
        prior = self.workspace.get()
        d = self.workspace.set_deleted(task, True, since=prior["revision"])
        self.assert_delta_matches_full(prior, d)
        self.assertEqual(d["removedTaskIds"], [task])
        self.assertEqual(d["tasks"], [])
        removed = self.workspace.get()
        d = self.workspace.set_deleted(task, False, since=removed["revision"])
        self.assert_delta_matches_full(removed, d)
        self.assertEqual(d["removedTaskIds"], [])
        self.assertEqual(len(d["tasks"]), 1)
        self.assert_delta_matches_full(prior, self.workspace.get(since=prior["revision"]))

    def test_archive_restore_and_legacy_updates(self):
        identifier = self.add()
        initial = self.workspace.get()
        with self.assertRaises(ApiError):
            self.workspace.patch(identifier, {"archived": True})
        self.assertEqual(initial, self.workspace.get())
        self.workspace.patch(identifier, {"completed": True})
        before = self.workspace.get()
        archived = self.workspace.patch(identifier, {"archived": True}, since=before["revision"])
        self.assert_delta_matches_full(before, archived)
        stamp = archived["tasks"][0]["archivedAt"]
        self.assertTrue(stamp)
        # New and legacy snapshots preserve the task; ordinary legacy edits cannot unarchive it.
        full = self.workspace.patch(identifier, {"title": "Legacy edit"})
        self.assertEqual(rows(full)[identifier]["archivedAt"], stamp)
        revision = full["revision"]
        repeated = self.workspace.patch(identifier, {"archived": True}, since=revision)
        self.assertEqual(repeated["revision"], revision)
        self.assertFalse(repeated["tasks"])
        self.workspace.patch(identifier, {"archived": False})
        self.assertIsNone(rows(self.workspace.get())[identifier]["archivedAt"])
        self.workspace.patch(identifier, {"archived": True})
        self.workspace.set_deleted(identifier, True)
        self.workspace.set_deleted(identifier, False)
        self.assertIsNotNone(rows(self.workspace.get())[identifier]["archivedAt"])
        self.workspace.patch(identifier, {"completed": False})
        self.assertIsNone(rows(self.workspace.get())[identifier]["archivedAt"])
        self.assertIsNone(rows(self.workspace.get())[identifier]["completedAt"])

    def test_recurrence_and_anchor_only_edit(self):
        item = self.add(dueDate="2026-02-28", repeat="monthly", repeatAnchor=31)
        before = self.workspace.get()
        delta = self.workspace.patch(item, {"completed": True}, since=before["revision"])
        self.assert_delta_matches_full(before, delta)
        self.assertEqual(len(delta["tasks"]), 2)
        future = next(t for t in delta["tasks"] if t["id"] != item)
        self.assertEqual(future["dueDate"], "2026-03-31")
        self.workspace.patch(item, {"archived": True})
        self.assertIsNone(rows(self.workspace.get())[future["id"]]["archivedAt"])
        before = self.workspace.get()
        delta = self.workspace.patch(future["id"], {"repeatAnchor": 30}, since=before["revision"])
        self.assert_delta_matches_full(before, delta)
        self.assertEqual(delta["tasks"][0]["repeatAnchor"], 30)
        with self.assertRaises(ApiError):
            self.workspace.patch(future["id"], {"repeatAnchor": 32})
        with self.assertRaises(ApiError):
            self.workspace.patch(future["id"], {"repeat": "none", "repeatAnchor": 31})

    def test_backup_archive_preservation(self):
        task = self.add(dueDate="2026-02-28", repeat="monthly", repeatAnchor=31)
        self.workspace.patch(task, {"completed": True})
        self.workspace.patch(task, {"archived": True})
        snapshot = self.workspace.get()
        imported = Workspace(self.file.parent / "other.sqlite3")
        imported.merge({"tasks": snapshot["tasks"]})
        self.assertEqual(rows(imported.get()), rows(snapshot))
        imported.patch(task, {"archived": False})
        imported.merge({"tasks": snapshot["tasks"]})
        self.assertIsNone(rows(imported.get())[task]["archivedAt"])

    def test_migration_floor_and_atomicity(self):
        task = self.add(dueDate="2026-12-25")
        # Emulate database that pre-dates incremental/archive schema.
        with closing(sqlite3.connect(self.file)) as db, db:
            for name, in db.execute("SELECT name FROM sqlite_master WHERE type='trigger'").fetchall():
                db.execute(f'DROP TRIGGER "{name}"')
            db.execute("DROP TABLE delta_metadata")
            db.execute("DROP TABLE task_changes")
            db.execute("DROP TABLE task_archive")
        migrated = Workspace(self.file)
        baseline = migrated.get()
        self.assertFalse("delta" in migrated.get(since=0))
        self.assertTrue(migrated.get(since=baseline["revision"])["delta"])
        # A conflict must not publish a journal entry or revision.
        with self.assertRaises(ApiError):
            migrated.patch(task, {"dueDate": "2026-12-31", "base": {"dueDate": "2026-12-24"}})
        self.assertEqual(migrated.get(since=baseline["revision"])["tasks"], [])
        self.assertEqual(migrated.get(), baseline)
        self.workspace = migrated
        self.assert_delta_matches_full(baseline, migrated.patch(task, {"notes": "post-migration"}, since=baseline["revision"]))

    def test_concurrent_updates_and_checkpoint_restart(self):
        ids = [self.add() for _ in range(12)]
        baseline = self.workspace.get()
        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
            snapshots = list(pool.map(lambda task: self.workspace.patch(task, {"notes": "Concurrent"}), ids))
        self.workspace = Workspace(self.file)
        self.assert_delta_matches_full(baseline, self.workspace.get(since=baseline["revision"]))
        self.assertEqual(len(self.workspace.get(since=baseline["revision"])["tasks"]), len(ids))

    def test_http_opt_in_and_account_isolation(self):
        app = create_application(self.file)
        def call(method, path, body=None, token=None):
            endpoint, _, query = path.partition("?")
            payload = json.dumps(body or {}).encode()
            env = {"PATH_INFO": endpoint, "QUERY_STRING": query, "REQUEST_METHOD": method,
                   "CONTENT_LENGTH": str(len(payload)), "wsgi.input": io.BytesIO(payload),
                   "HTTP_AUTHORIZATION": "Bearer " + token if token else "",
                   "HTTP_X_DEVICE_KIND": "windows"}
            status = []
            reply = json.loads(b"".join(app(env, lambda value, _headers: status.append(value))))
            return status[0], reply
        _, alice = call("POST", "/v1/auth/register", {"username": "alice", "password": "test-password"})
        _, bob = call("POST", "/v1/auth/register", {"username": "bob", "password": "test-password"})
        a, b = alice["token"], bob["token"]
        identifier = uid()
        _, initial = call("GET", "/v1/tasks", token=a)
        _, created = call("POST", f"/v1/tasks?since={initial['revision']}", {"id": identifier, "title":"Alice"}, a)
        self.assertTrue(created["delta"])
        self.assertEqual(created["baseRevision"], initial["revision"])
        self.assertEqual(created["tasks"][0]["id"], identifier)
        _, d = call("GET", "/v1/tasks?since=0", token=b)
        self.assertTrue(d["delta"])
        self.assertEqual(d["tasks"], [])
        for bad in ("-1", "abc", "9999999999999999", "0&since=1"):
            _, full = call("GET", "/v1/tasks?since=" + bad, token=a)
            self.assertNotIn("delta", full)
            self.assertEqual(rows(full)[identifier]["title"], "Alice")
        _, done = call("PATCH", f"/v1/tasks/{identifier}?since={created['revision']}", {"completed":True}, a)
        _, archived = call("PATCH", f"/v1/tasks/{identifier}?since={done['revision']}", {"archived":True}, a)
        self.assertTrue(rows(archived)[identifier]["archivedAt"])
        _, removed = call("DELETE", f"/v1/tasks/{identifier}?since={archived['revision']}", token=a)
        self.assertEqual(removed["removedTaskIds"], [identifier])
        _, restored = call("POST", f"/v1/tasks/{identifier}/restore?since={removed['revision']}", token=a)
        self.assertTrue(rows(restored)[identifier]["archivedAt"])
        self.assertEqual(call("GET", "/v1/tasks?since=0")[0], "401 Unauthorized")
        self.assertEqual(call("PATCH", f"/v1/tasks/{identifier}", {"archived":False}, b)[0], "404 Not Found")


if __name__ == "__main__":
    unittest.main()
