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

    def test_duplicate_list_names_are_atomic_and_legacy_safe(self):
        key = uid()
        self.workspace.mutate_list(key, "POST", {"name": " Work "})
        before = self.workspace.get()
        self.assertEqual(self.workspace.mutate_list(key, "POST", {"name": "work"}), before)
        for method, candidate in (("POST", uid()), ("PATCH", uid())):
            if method == "PATCH":
                self.workspace.mutate_list(candidate, "POST", {"name": "Other"})
            original = self.workspace.get()
            with self.assertRaises(ApiError) as caught:
                self.workspace.mutate_list(candidate, method, {"name": " WORK  "})
            self.assertEqual(caught.exception.status, "409 Conflict")
            self.assertEqual(caught.exception.field, "listName")
            self.assertEqual(str(caught.exception), "已有同名清单，请换一个名称。")
            self.assertEqual(self.workspace.get(), original)
        self.workspace.mutate_list(key, "PATCH", {"name": "work"})
        # Imported legacy duplicates must be preserved and still allow no-op retries or removal.
        legacy = uid()
        with closing(sqlite3.connect(self.file)) as db, db:
            db.execute("INSERT INTO lists (id,name) VALUES (?,?)", (legacy, "WORK"))
        reopened = Workspace(self.file)
        self.assertEqual(len([x for x in reopened.get()["lists"] if x["name"].lower() == "work"]), 2)
        prior = reopened.get()
        self.assertEqual(reopened.mutate_list(legacy, "PATCH", {"name": "WORK"}), prior)
        reopened.mutate_list(legacy, "PATCH", {"name": "New name"})

    def test_concurrent_duplicate_list_creation(self):
        ids = [uid() for _ in range(6)]
        old = self.workspace.get()["revision"]
        def create(key):
            try:
                return self.workspace.mutate_list(key, "POST", {"name": " 同名 "})["revision"]
            except ApiError as error:
                self.assertEqual(error.status, "409 Conflict")
                self.assertEqual(error.field, "listName")
                return None
        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
            results = list(pool.map(create, ids))
        self.assertEqual(results.count(old + 1), 1)
        self.assertEqual(results.count(None), 5)
        self.assertEqual(len(self.workspace.get()["lists"]), 1)

    def test_tag_migration_validation_and_legacy_compatibility(self):
        legacy = uid()
        with closing(sqlite3.connect(self.file)) as db, db:
            db.execute("INSERT INTO tasks VALUES (?, ?, ?, NULL, ?, ?, ?, ?)",
                       (legacy, "legacy", None, "2026-12-15", "2026-12-15", "", 0))
        self.assertEqual(self.tasks()[legacy]["tags"], [])
        self.assertTrue(self.workspace.get()["tagsSupported"])
        item = self.add(tags=[" Office ", "office", "今日"], repeat="weekly", dueDate="2026-12-15")
        self.assertEqual(self.tasks()[item]["tags"], ["Office", "今日"])
        self.workspace.patch(item, {"notes": "old client"})
        self.assertEqual(self.tasks()[item]["tags"], ["Office", "今日"])
        # Invalid tags cannot alter any task or revision.
        for invalid in (None, "tag", [0], [""], ["   "], ["a" * 21], ["a"] * 9, ["\ud800"]):
            before = self.workspace.get()
            with self.assertRaises(ApiError) as caught:
                self.workspace.patch(item, {"tags": invalid, "title": "invalid"})
            self.assertEqual(caught.exception.status, "400 Bad Request")
            self.assertEqual(self.workspace.get(), before)
        saved = self.workspace.patch(item, {"tags": ["new", " New ", "重要"]})
        self.assertEqual(self.workspace.patch(item, {"tags": ["new", "NEW", "重要"]}), saved)
        self.workspace.patch(item, {"completed": True})
        future, = [task for task in self.tasks().values() if task["id"] not in (legacy,item)]
        self.assertEqual(future["tags"], ["new", "重要"])
        self.workspace.set_deleted(item, True)
        self.workspace.set_deleted(item, False)
        self.assertEqual(self.tasks()[item]["tags"], ["new", "重要"])
        self.workspace.patch(item, {"tags": []})
        self.assertEqual(self.tasks()[item]["tags"], [])
        self.assertEqual(Workspace(self.file).get(), self.workspace.get())
        separate = Workspace(Path(self.root.name) / "separate.sqlite3")
        self.assertEqual(separate.get()["tasks"], [])

    def test_merge_tags_preserve_existing_tasks(self):
        old = self.add(tags=["existing"])
        fresh = uid()
        times = {"createdAt": "2026-12-15T00:00:00+00:00", "updatedAt": "2026-12-15T00:00:00+00:00"}
        self.workspace.merge({"tasks": [
            {"id": old, "title": "old backup", "tags": ["backup"], **times},
            {"id": fresh, "title": "new backup", "tags": ["A", " a ", "B"], **times}
        ]})
        self.assertEqual(self.tasks()[old]["tags"], ["existing"])
        self.assertEqual(self.tasks()[fresh]["tags"], ["A", "B"])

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

    def test_workdays_migration_and_legacy_completion(self):
        # Build the exact metadata schema shipped before workday recurrence.
        old_path = Path(self.root.name) / "legacy-workdays.sqlite3"
        item = uid()
        with closing(sqlite3.connect(old_path)) as db, db:
            db.execute("""CREATE TABLE task_organization (
                id TEXT PRIMARY KEY, listId TEXT, repeat TEXT NOT NULL, repeatAnchor INTEGER
            )""")
            db.execute("INSERT INTO task_organization VALUES (?,NULL,'daily',NULL)", (item,))
            db.execute("""CREATE TABLE tasks (id TEXT PRIMARY KEY,title TEXT NOT NULL,dueDate TEXT,
                completedAt TEXT,createdAt TEXT NOT NULL,updatedAt TEXT NOT NULL,
                notes TEXT NOT NULL DEFAULT '',priority INTEGER NOT NULL DEFAULT 0)""")
            db.execute("INSERT INTO tasks VALUES (?,?,?,NULL,?,?,?,?)",
                       (item, "Legacy daily", "2026-12-25", "2026-12-20", "2026-12-20", "keep", 1))
        legacy = Workspace(old_path)
        initial = legacy.get()
        self.assertTrue(initial["repeatWorkdaysSupported"])
        self.assertIs(initial["tasks"][0]["repeatWorkdays"], False)
        legacy.patch(item, {"completed": True})
        following = next(t for t in legacy.get()["tasks"] if t["id"] != item)
        self.assertEqual(following["dueDate"], "2026-12-26")
        self.assertEqual(Workspace(old_path).get(), legacy.get())

        folder = uid()
        self.workspace.mutate_list(folder, "POST", {"name": "Work"})
        friday = self.add(repeat="daily", repeatWorkdays=True, dueDate="2026-12-25",
                          listId=folder, notes="keep", priority=2, tags=["office"])
        # A full edit from old Windows still includes the base daily rule, not the new flag.
        self.workspace.patch(friday, {"notes": "legacy", "repeat": "daily"})
        self.assertIs(self.tasks()[friday]["repeatWorkdays"], True)
        before = self.workspace.get()["revision"]
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            results = list(pool.map(lambda _: self.workspace.patch(friday, {"completed": True}), range(8)))
        self.assertEqual({r["revision"] for r in results}, {before + 1})
        successor, = [t for t in self.tasks().values() if t["id"] != friday]
        self.assertEqual((successor["dueDate"], successor["repeat"], successor["repeatWorkdays"],
                          successor["listId"], successor["notes"], successor["priority"], successor["tags"]),
                         ("2026-12-28", "daily", True, folder, "legacy", 2, ["office"]))
        self.workspace.set_deleted(successor["id"], True)
        self.workspace.set_deleted(successor["id"], False)
        self.assertIs(self.tasks()[successor["id"]]["repeatWorkdays"], True)
        self.assertEqual(Workspace(self.file).get(), self.workspace.get())

    def test_workdays_weekend_and_explicit_reset(self):
        for due, following in (("2026-12-24", "2026-12-25"), ("2026-12-25", "2026-12-28"),
                               ("2026-12-26", "2026-12-28"), ("2026-12-27", "2026-12-28")):
            item = self.add(repeat="daily", repeatWorkdays=True, dueDate=due)
            result = self.workspace.patch(item, {"completed": True})
            expected_id = str(uuid.uuid5(uuid.NAMESPACE_URL, "suishendaiban-repeat/" + item))
            next_one = self.tasks()[expected_id]
            self.assertEqual(next_one["dueDate"], following)
            self.assertIs(next_one["repeatWorkdays"], True)
            self.assertEqual(self.workspace.patch(item, {"completed": True}), result)

        item = self.add(repeat="daily", repeatWorkdays=True, dueDate="2026-12-25")
        before = self.workspace.get()["revision"]
        reset = self.workspace.patch(item, {"repeatWorkdays": False})
        self.assertEqual(reset["revision"], before + 1)
        self.assertIs(self.tasks()[item]["repeatWorkdays"], False)
        self.assertEqual(self.workspace.patch(item, {"repeatWorkdays": False}), reset)
        self.workspace.patch(item, {"completed": True})
        next_id = str(uuid.uuid5(uuid.NAMESPACE_URL, "suishendaiban-repeat/" + item))
        self.assertEqual(self.tasks()[next_id]["dueDate"], "2026-12-26")
        self.assertIs(self.tasks()[next_id]["repeatWorkdays"], False)

        item = self.add(repeat="daily", repeatWorkdays=True, dueDate="2026-12-25")
        self.workspace.patch(item, {"repeat": "weekly"})
        self.assertIs(self.tasks()[item]["repeatWorkdays"], False)
        self.workspace.patch(item, {"repeat": "daily"})
        self.assertIs(self.tasks()[item]["repeatWorkdays"], False)
        self.workspace.patch(item, {"repeatWorkdays": True})
        self.workspace.patch(item, {"dueDate": None})
        self.assertEqual(self.tasks()[item]["repeat"], "none")
        self.assertIs(self.tasks()[item]["repeatWorkdays"], False)

    def test_workdays_backup_and_invalid_payloads(self):
        item = self.add(repeat="daily", repeatWorkdays=True, dueDate="2026-12-25")
        exported = self.tasks()[item]
        copy = Workspace(Path(self.root.name) / "restore.sqlite3")
        merged = copy.merge({"tasks": [exported]})
        self.assertIs(merged["tasks"][0]["repeatWorkdays"], True)
        old_export = dict(exported)
        old_export.pop("repeatWorkdays")
        self.assertEqual(copy.merge({"tasks": [old_export]}), merged)
        copy.patch(item, {"completed": True})
        self.assertEqual(next(t["dueDate"] for t in copy.get()["tasks"] if t["id"] != item), "2026-12-28")

        for invalid in (None, 0, 1, "true", [], {}):
            before = self.workspace.get()
            with self.assertRaises(ApiError):
                self.workspace.patch(item, {"repeatWorkdays": invalid, "notes": "must not change"})
            self.assertEqual(self.workspace.get(), before)
        for rule in ("none", "weekly", "monthly"):
            before = self.workspace.get()
            with self.assertRaises(ApiError):
                self.workspace.patch(item, {"repeat": rule, "repeatWorkdays": True})
            with self.assertRaises(ApiError):
                self.add(repeat=rule, repeatWorkdays=True, dueDate="2026-12-25")
            self.assertEqual(self.workspace.get(), before)

    def test_month_clamp_and_anchor_restore(self):
        item = self.add(repeat="monthly", dueDate="2027-01-31")
        self.workspace.patch(item, {"completed":True})
        next_one, = [t for t in self.tasks().values() if not t["completedAt"]]
        self.assertEqual(next_one["dueDate"], "2027-02-28")
        self.assertEqual(next_one["repeatAnchor"], 31)
        restored = Workspace(Path(self.root.name) / "monthly-backup.sqlite3")
        restored.merge({"tasks": [next_one]})
        self.assertEqual(restored.get()["tasks"][0]["repeatAnchor"], 31)
        restored.patch(next_one["id"], {"completed":True})
        self.assertEqual(next(t["dueDate"] for t in restored.get()["tasks"] if not t["completedAt"]), "2027-03-31")
        for invalid in (0, 32, "31", True):
            before = restored.get()
            with self.assertRaises(ApiError):
                restored.merge({"tasks": [{**next_one, "id": uid(), "repeatAnchor": invalid}]})
            self.assertEqual(restored.get(), before)
        # Old backups without an anchor still use their stored due date as before.
        copy = dict(next_one)
        copy.pop("repeatAnchor")
        copy["id"] = uid()
        restored.merge({"tasks": [copy]})
        self.assertEqual(next(t["repeatAnchor"] for t in restored.get()["tasks"] if t["id"] == copy["id"]), 28)
        with self.assertRaises(ApiError):
            restored.merge({"tasks": [{**next_one, "repeat": "daily", "id": uid()}]})
        self.workspace.patch(next_one["id"], {"completed":True})
        next_one, = [t for t in self.tasks().values() if not t["completedAt"]]
        self.assertEqual(next_one["dueDate"], "2027-03-31")
        self.assertEqual(next_one["repeatAnchor"], 31)
        self.workspace.patch(next_one["id"], {"dueDate":"2027-04-15"})
        self.assertEqual(self.tasks()[next_one["id"]]["repeatAnchor"], 15)
        self.workspace.patch(next_one["id"], {"repeat":"daily"})
        self.assertIsNone(self.tasks()[next_one["id"]]["repeatAnchor"])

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
