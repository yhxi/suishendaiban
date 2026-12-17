import concurrent.futures
from contextlib import closing
from pathlib import Path
import sqlite3
import tempfile
import unittest
import uuid

from todo_service import ApiError, Workspace


def uid():
    return str(uuid.uuid4())


class OrganizerTest(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.TemporaryDirectory()
        self.addCleanup(self.root.cleanup)
        self.file = Path(self.root.name) / "tasks.sqlite3"
        # Simulate the exact positional inserts used by v0.2.7 without modifying old table shape.
        with closing(sqlite3.connect(self.file)) as db, db:
            db.execute("""CREATE TABLE tasks (id TEXT PRIMARY KEY,title TEXT NOT NULL,dueDate TEXT,
                completedAt TEXT,createdAt TEXT NOT NULL,updatedAt TEXT NOT NULL,
                notes TEXT NOT NULL DEFAULT '',priority INTEGER NOT NULL DEFAULT 0)""")
        self.workspace = Workspace(self.file)

    def tasks(self):
        return {row["id"]: row for row in self.workspace.get()["tasks"]}

    def add(self, **extra):
        key = uid()
        self.workspace.create({"id": key, "title": "Old task", **extra})
        return key

    def test_old_inserts_and_patches(self):
        identifier = uid()
        with closing(sqlite3.connect(self.file)) as db, db:
            db.execute("INSERT INTO tasks VALUES (?, ?, ?, NULL, ?, ?, ?, ?)",
                       (identifier, "legacy", None, "2026-12-15", "2026-12-15", "", 0))
        self.assertIsNone(self.tasks()[identifier]["listId"])
        self.assertEqual(self.tasks()[identifier]["repeat"], "none")
        new = self.add(repeat="weekly", dueDate="2026-12-15")
        self.workspace.patch(new, {"title": "edited from old client"})
        self.assertEqual(self.tasks()[new]["repeat"], "weekly")
        self.workspace.patch(new, {"dueDate": None})
        self.assertEqual(self.tasks()[new]["repeat"], "none")

    def test_conditional_patch_conflicts_and_keeps_independent_fields(self):
        item = self.add(dueDate="2026-12-15", notes="original")
        self.workspace.patch(item, {"dueDate": "2026-12-20", "base": {"dueDate": "2026-12-15"}})
        self.workspace.patch(item, {"notes": "remote", "base": {"notes": "original"}})
        before = self.workspace.get()
        with self.assertRaises(ApiError) as caught:
            self.workspace.patch(item, {
                "dueDate": "2026-12-25", "notes": "mine", "title": "new title",
                "base": {"dueDate": "2026-12-15", "notes": "original"}
            })
        self.assertEqual(caught.exception.status, "409 Conflict")
        self.assertEqual(caught.exception.conflicts, {"dueDate": "2026-12-20", "notes": "remote"})
        self.assertEqual(before, self.workspace.get())
        body = {"dueDate": "2026-12-20", "notes": "mine", "title": "new title",
                "base": {"dueDate": "2026-12-20", "notes": "remote"}}
        saved = self.workspace.patch(item, body)
        self.assertEqual(self.workspace.patch(item, body), saved)
        self.assertEqual(self.tasks()[item]["notes"], "mine")
        self.assertEqual(self.tasks()[item]["title"], "new title")
        with self.assertRaises(ApiError):
            self.workspace.patch(item, {"notes": "test", "base": {"dueDate": None}})

    def test_lists_idempotence_account_isolation_and_delete(self):
        key = uid()
        self.assertEqual(self.workspace.mutate_list(key, "POST", {"name": "Work"})["lists"], [{"id":key,"name":"Work"}])
        before = self.workspace.get()
        self.assertEqual(self.workspace.mutate_list(key, "POST", {"name": "Work"}), before)
        item = self.add(listId=key, repeat="daily", dueDate="2026-12-15")
        self.assertEqual(self.tasks()[item]["listId"], key)
        self.workspace.mutate_list(key, "PATCH", {"name": "Office"})
        separate = Workspace(Path(self.root.name) / "other.sqlite3")
        self.assertEqual(separate.get()["lists"], [])
        with self.assertRaises(ApiError):
            separate.mutate_list(key, "PATCH", {"name": "Invalid"})
        self.workspace.set_deleted(item, True)
        after = self.workspace.mutate_list(key, "DELETE")
        self.assertEqual(after["lists"], [])
        self.assertEqual(self.workspace.mutate_list(key, "DELETE"), after)
        self.workspace.set_deleted(item, False)
        self.assertIsNone(self.tasks()[item]["listId"])
        self.assertEqual(self.tasks()[item]["repeat"], "daily")
        with self.assertRaises(ApiError):
            self.workspace.mutate_list(key, "POST", {"name": "Stale create"})
        stale = self.add(listId=key)
        self.assertIsNone(self.tasks()[stale]["listId"])

    def test_concurrent_repeat_and_retry(self):
        key = uid()
        self.workspace.mutate_list(key, "POST", {"name": "Work"})
        item = self.add(repeat="weekly", dueDate="2026-12-15", listId=key, notes="n", priority=2)
        old = self.workspace.get()["revision"]
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            revisions = list(pool.map(lambda _: self.workspace.patch(item, {"completed":True})["revision"], range(8)))
        self.assertEqual(set(revisions), {old + 1})
        future, = [t for t in self.tasks().values() if t["id"] != item]
        self.assertEqual((future["dueDate"], future["completedAt"], future["notes"], future["priority"], future["listId"]),
                         ("2026-12-22", None, "n", 2, key))
        self.workspace.patch(item, {"completed":False})
        self.workspace.patch(item, {"completed":True})
        self.assertEqual(len(self.tasks()), 2)
        self.workspace.set_deleted(future["id"], True)
        self.workspace.patch(item, {"completed":False})
        self.workspace.patch(item, {"completed":True})
        self.assertEqual(list(self.tasks()), [item])

    def test_import_keeps_organization_without_overwriting_remote(self):
        key = uid()
        self.workspace.mutate_list(key, "POST", {"name": "Work"})
        old = self.add()
        new = uid()
        date_value = "2026-12-15"
        times = {"createdAt": "2026-12-15T00:00:00+00:00", "updatedAt": "2026-12-15T00:00:00+00:00"}
        entry = {"title": "Local", "dueDate": date_value, "listId": key, "repeat": "daily", **times}
        payload = {"tasks": [{"id": old, **entry}, {"id": new, **entry}]}
        self.workspace.merge(payload)
        tasks = self.tasks()
        self.assertEqual(tasks[old]["repeat"], "none")
        self.assertEqual((tasks[new]["listId"], tasks[new]["repeat"]), (key, "daily"))
        rev = self.workspace.get()["revision"]
        self.assertEqual(self.workspace.merge(payload)["revision"], rev)

    def test_month_clamp_and_anchor_restore(self):
        item = self.add(repeat="monthly", dueDate="2027-01-31")
        self.workspace.patch(item, {"completed":True})
        next_one, = [t for t in self.tasks().values() if not t["completedAt"]]
        self.assertEqual(next_one["dueDate"], "2027-02-28")
        self.workspace.patch(next_one["id"], {"completed":True})
        next_one, = [t for t in self.tasks().values() if not t["completedAt"]]
        self.assertEqual(next_one["dueDate"], "2027-03-31")

    def test_bad_dates_do_not_change_revision(self):
        before = self.workspace.get()["revision"]
        with self.assertRaises(ApiError):
            self.add(repeat="daily")
        self.assertEqual(self.workspace.get()["revision"], before)
        item = self.add(repeat="daily", dueDate="9999-12-31")
        before = self.workspace.get()["revision"]
        with self.assertRaises(ApiError):
            self.workspace.patch(item, {"completed":True})
        self.assertEqual(self.workspace.get()["revision"], before)
        self.assertIsNone(self.tasks()[item]["completedAt"])


if __name__ == "__main__":
    unittest.main()
