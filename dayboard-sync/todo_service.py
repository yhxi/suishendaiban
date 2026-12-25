import calendar
import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
import threading
import time
import uuid
from collections import deque
from contextlib import closing, contextmanager
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import parse_qs


def now():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


class ApiError(Exception):
    def __init__(self, status, message, conflicts=None, field=None):
        super().__init__(message)
        self.status = status
        self.conflicts = conflicts
        self.field = field


def task_id(value):
    try:
        canonical = str(uuid.UUID(value))
    except (ValueError, TypeError, AttributeError):
        canonical = None
    if canonical != value or canonical is None:
        raise ApiError("400 Bad Request", "待办编号无效。")
    return canonical


def name_key(name):
    """Use matching trim/lower semantics across the native clients."""
    return name.strip().lower()


def task_tags(value):
    if not isinstance(value, list) or len(value) > 8:
        raise ApiError("400 Bad Request", "待办标签最多 8 个。", field="tags")
    result, seen = [], set()
    for tag in value:
        if (not isinstance(tag, str) or not 1 <= len(tag.strip()) <= 20
                or any(0xD800 <= ord(char) <= 0xDFFF for char in tag)):
            raise ApiError("400 Bad Request", "每个标签须为 1–20 个字符。", field="tags")
        tag = tag.strip()
        key = name_key(tag)
        if key not in seen:
            seen.add(key)
            result.append(tag)
    return result


def fields(body, creating=False):
    result = {}
    if creating or "title" in body:
        title = body.get("title")
        if not isinstance(title, str) or not 1 <= len(title.strip()) <= 160:
            raise ApiError("400 Bad Request", "待办标题须为 1–160 个字符。")
        result["title"] = title.strip()
    if creating or "dueDate" in body:
        due = body.get("dueDate")
        if due is not None:
            try:
                if date.fromisoformat(due).isoformat() != due:
                    raise ValueError()
            except (ValueError, TypeError):
                raise ApiError("400 Bad Request", "到期日期格式不正确。") from None
        result["dueDate"] = due
    if "completed" in body:
        if not isinstance(body["completed"], bool):
            raise ApiError("400 Bad Request", "完成状态无效。")
        result["completed"] = body["completed"]
    if creating or "notes" in body:
        notes = body.get("notes", "")
        if not isinstance(notes, str) or len(notes) > 1000:
            raise ApiError("400 Bad Request", "备注最多 1000 个字符。")
        result["notes"] = notes.strip()
    if creating or "priority" in body:
        priority = body.get("priority", 0)
        if type(priority) is not int or priority not in (0, 1, 2):
            raise ApiError("400 Bad Request", "优先级无效。")
        result["priority"] = priority
    if creating or "listId" in body:
        value = body.get("listId")
        result["listId"] = task_id(value) if value is not None else None
    if creating or "repeat" in body:
        value = body.get("repeat", "none")
        if value not in ("none", "daily", "weekly", "monthly"):
            raise ApiError("400 Bad Request", "重复频率无效。")
        result["repeat"] = value
    if creating or "repeatWorkdays" in body:
        workdays = body.get("repeatWorkdays", False)
        if type(workdays) is not bool or (workdays and result.get("repeat", "daily") != "daily"):
            raise ApiError("400 Bad Request", "工作日重复仅适用于每日重复。")
        result["repeatWorkdays"] = workdays
    if "archived" in body:
        if type(body["archived"]) is not bool or (creating and body["archived"]):
            raise ApiError("400 Bad Request", "Archive requires a completed task.", field="archived")
        result["archived"] = body["archived"]
    if "repeatAnchor" in body and body["repeatAnchor"] is not None:
        anchor = body["repeatAnchor"]
        if type(anchor) is not int or not 1 <= anchor <= 31 or result.get("repeat", "monthly") != "monthly":
            raise ApiError("400 Bad Request", "Invalid monthly repeat anchor.", field="repeatAnchor")
        result["repeatAnchor"] = anchor
    if creating or "tags" in body:
        result["tags"] = task_tags(body.get("tags", []))
    return result


def list_name(body):
    name = body.get("name")
    if not isinstance(name, str) or not 1 <= len(name.strip()) <= 40:
        raise ApiError("400 Bad Request", "清单名称须为 1–40 个字符。")
    return name.strip()


def next_due_date(due, interval, anchor, workdays=False):
    current = date.fromisoformat(due)
    try:
        if interval == "monthly":
            year, month0 = divmod(current.year * 12 + current.month, 12)
            month = month0 + 1
            return date(year, month, min(anchor, calendar.monthrange(year, month)[1])).isoformat()
        following = current + timedelta(days=1 if interval == "daily" else 7)
        if interval == "daily" and workdays:
            while following.weekday() >= 5:
                following += timedelta(days=1)
        return following.isoformat()
    except (OverflowError, ValueError):
        raise ApiError("400 Bad Request", "无法生成下一次日期。") from None


def calendar_events(body):
    events = body.get("events")
    if not isinstance(events, list) or len(events) > 2000:
        raise ApiError("400 Bad Request", "Invalid calendar event count.")
    result, seen = [], set()
    for event in events:
        if not isinstance(event, dict):
            raise ApiError("400 Bad Request", "Invalid calendar event.")
        identifier, title = event.get("id"), event.get("title")
        start, end, all_day = event.get("startMs"), event.get("endMs"), event.get("allDay")
        if (not isinstance(identifier, str) or not re.fullmatch(r"[!-~]{1,160}", identifier)
                or identifier in seen or not isinstance(title, str) or not 1 <= len(title.strip()) <= 160
                or any(0xD800 <= ord(char) <= 0xDFFF for char in title)
                or type(start) is not int or type(end) is not int or type(all_day) is not bool
                or not -2208988800000 <= start <= end <= 7258118400000):
            raise ApiError("400 Bad Request", "Invalid calendar event.")
        item = {"id": identifier, "title": title.strip(), "startMs": start, "endMs": end, "allDay": all_day}
        if "allDayStart" in event or "allDayEnd" in event:
            first, last = event.get("allDayStart"), event.get("allDayEnd")
            try:
                if not all_day or date.fromisoformat(first).isoformat() != first or date.fromisoformat(last).isoformat() != last or first >= last:
                    raise ValueError()
            except (ValueError, TypeError):
                raise ApiError("400 Bad Request", "Invalid all-day date range.") from None
            item.update(allDayStart=first, allDayEnd=last)
        seen.add(identifier)
        result.append(item)
    return sorted(result, key=lambda event: (event["startMs"], event["id"]))

def calendar_window(body):
    window = body.get("window")
    if window is None:
        return None
    if not isinstance(window, dict):
        raise ApiError("400 Bad Request", "Invalid calendar window.")
    start, end = window.get("start"), window.get("end")
    first, last = window.get("first"), window.get("last")
    try:
        days = (date.fromisoformat(last) - date.fromisoformat(first)).days
        if (type(start) is not int or type(end) is not int or not 0 < end - start <= 733 * 86400000
                or not 1 <= days <= 731 or date.fromisoformat(first).isoformat() != first
                or date.fromisoformat(last).isoformat() != last):
            raise ValueError()
    except (ValueError, TypeError):
        raise ApiError("400 Bad Request", "Invalid calendar window.") from None
    return window


def calendar_event_in_window(event, window):
    if event.get("allDayStart") and event.get("allDayEnd"):
        return event["allDayStart"] < window["last"] and event["allDayEnd"] > window["first"]
    return event["startMs"] < window["end"] and event["endMs"] > window["start"]


def imported_timestamp(value, *, required):
    if value is None and not required:
        return None
    if not isinstance(value, str) or len(value) > 40:
        raise ApiError("400 Bad Request", "导入的任务时间无效。")
    try:
        parsed = datetime.fromisoformat(value)
        if parsed.tzinfo is None:
            raise ValueError()
    except ValueError:
        raise ApiError("400 Bad Request", "导入的任务时间无效。") from None
    return value


class Workspace:
    def __init__(self, path):
        self.path = path
        with closing(self.connect()) as db:
            db.execute("PRAGMA journal_mode=WAL")
            db.executescript("""
                CREATE TABLE IF NOT EXISTS workspace (
                    singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
                    revision INTEGER NOT NULL
                );
                INSERT OR IGNORE INTO workspace VALUES (1, 0);
                CREATE TABLE IF NOT EXISTS tasks (
                    id TEXT PRIMARY KEY, title TEXT NOT NULL, dueDate TEXT,
                    completedAt TEXT, createdAt TEXT NOT NULL, updatedAt TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS deleted_tasks (
                    id TEXT PRIMARY KEY, deletedAt TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS lists (
                    id TEXT PRIMARY KEY, name TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS deleted_lists (id TEXT PRIMARY KEY);
                CREATE TABLE IF NOT EXISTS task_organization (
                    id TEXT PRIMARY KEY, listId TEXT, repeat TEXT NOT NULL, repeatAnchor INTEGER,
                    repeatWorkdays INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX IF NOT EXISTS task_organization_list ON task_organization (listId);
                CREATE TABLE IF NOT EXISTS task_tags (
                    id TEXT PRIMARY KEY, tags TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS system_calendar (
                    singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
                    events TEXT NOT NULL, updatedAt TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS calendar_receipt (
                    singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
                    snapshotId TEXT NOT NULL, windowsReceivedAt TEXT, eventFingerprint TEXT
                );
                CREATE TABLE IF NOT EXISTS clients (
                    platform TEXT PRIMARY KEY, revision INTEGER NOT NULL, checkedAt TEXT NOT NULL
                );
            """)
            columns = {column["name"] for column in db.execute("PRAGMA table_info(tasks)")}
            if "notes" not in columns:
                db.execute("ALTER TABLE tasks ADD COLUMN notes TEXT NOT NULL DEFAULT ''")
            if "priority" not in columns:
                db.execute("ALTER TABLE tasks ADD COLUMN priority INTEGER NOT NULL DEFAULT 0")
            # Keep the old tasks schema intact: an older service can still read and write it.

        self.setup_repeat_workdays()
        self.setup_calendar_receipt()
        self.setup_delta_archive()

    def setup_delta_archive(self):
        # One row per changed id is sufficient: delta sends the latest authoritative row
        # or tombstone, not historical events. The migration floor forbids deltas from
        # caches predating journal initialization. Trigger writes share the task mutation
        # transaction, including rollbacks and writes by legacy service versions.
        # A completed transactional schema marker avoids taking a write lock on
        # subsequent Workspace initialization. Account objects are also cached
        # per service process; this fast path mainly benefits worker restarts.
        def migrated(db):
            columns = {row["name"] for row in db.execute("PRAGMA table_info(delta_metadata)")}
            if "schemaVersion" not in columns:
                return False
            row = db.execute("SELECT schemaVersion FROM delta_metadata WHERE singleton=1").fetchone()
            return bool(row and row["schemaVersion"] == 1)

        with self.transaction() as db:
            if migrated(db):
                return
        with self.transaction(write=True) as db:
            if migrated(db):
                return
            db.execute("""CREATE TABLE IF NOT EXISTS task_archive (
                          id TEXT PRIMARY KEY, archivedAt TEXT NOT NULL)""")
            db.execute("""CREATE TABLE IF NOT EXISTS task_changes (
                          id TEXT PRIMARY KEY, revision INTEGER NOT NULL)""")
            db.execute("CREATE INDEX IF NOT EXISTS task_changes_revision ON task_changes(revision)")
            db.execute("""CREATE TABLE IF NOT EXISTS delta_metadata (
                          singleton INTEGER PRIMARY KEY CHECK(singleton=1), floor INTEGER NOT NULL,
                          schemaVersion INTEGER NOT NULL DEFAULT 0)""")
            if "schemaVersion" not in {row["name"] for row in db.execute("PRAGMA table_info(delta_metadata)")}:
                db.execute("ALTER TABLE delta_metadata ADD COLUMN schemaVersion INTEGER NOT NULL DEFAULT 0")
            db.execute("INSERT OR IGNORE INTO delta_metadata(singleton,floor,schemaVersion) VALUES (1,?,0)",
                       (self.revision(db),))
            for table in ("tasks", "task_organization", "task_tags", "deleted_tasks", "task_archive"):
                for action in ("INSERT", "UPDATE", "DELETE"):
                    row = "OLD" if action == "DELETE" else "NEW"
                    db.execute(f"""CREATE TRIGGER IF NOT EXISTS delta_{table}_{action.lower()}
                                AFTER {action} ON {table} BEGIN
                                UPDATE task_changes SET revision=(SELECT revision+1 FROM workspace WHERE singleton=1)
                                  WHERE id={row}.id;
                                INSERT INTO task_changes(id,revision)
                                  SELECT {row}.id, (SELECT revision+1 FROM workspace WHERE singleton=1)
                                  WHERE NOT EXISTS(SELECT 1 FROM task_changes WHERE id={row}.id);
                                END""")
            # Even an older service binary must unarchive a reopened occurrence.
            db.execute("""CREATE TRIGGER IF NOT EXISTS archive_reopen AFTER UPDATE OF completedAt ON tasks
                          WHEN NEW.completedAt IS NULL BEGIN DELETE FROM task_archive WHERE id=NEW.id; END""")
            db.execute("UPDATE delta_metadata SET schemaVersion=1 WHERE singleton=1")

    def setup_repeat_workdays(self):
        # Preserve positional inserts in the legacy tasks table. The metadata migration
        # is additive, serialized across concurrent account initialization, and defaults off.
        with self.transaction(write=True) as db:
            columns = {row["name"] for row in db.execute("PRAGMA table_info(task_organization)")}
            if "repeatWorkdays" not in columns:
                db.execute("ALTER TABLE task_organization ADD COLUMN repeatWorkdays INTEGER NOT NULL DEFAULT 0")

    def setup_calendar_receipt(self):
        with self.transaction(write=True) as db:
            columns = {row["name"] for row in db.execute("PRAGMA table_info(calendar_receipt)")}
            if "eventFingerprint" not in columns:
                db.execute("ALTER TABLE calendar_receipt ADD COLUMN eventFingerprint TEXT")
            row = db.execute("SELECT events, updatedAt FROM system_calendar WHERE singleton=1").fetchone()
            if row:
                self.ensure_calendar_receipt(db, row)
            else:
                db.execute("DELETE FROM calendar_receipt WHERE singleton=1")

    @staticmethod
    def ensure_calendar_receipt(db, row):
        fingerprint = hashlib.sha256((row["updatedAt"] + "\n" + row["events"]).encode("utf-8")).hexdigest()
        db.execute("""INSERT INTO calendar_receipt (singleton,snapshotId,windowsReceivedAt,eventFingerprint)
                      VALUES (1, ?, NULL, ?)
                      ON CONFLICT(singleton) DO UPDATE SET snapshotId=excluded.snapshotId,
                      windowsReceivedAt=NULL,eventFingerprint=excluded.eventFingerprint
                      WHERE calendar_receipt.eventFingerprint IS NOT excluded.eventFingerprint""",
                   (uuid.uuid4().hex, fingerprint))

    def connect(self):
        db = sqlite3.connect(self.path, timeout=5)
        db.row_factory = sqlite3.Row
        return db

    @contextmanager
    def transaction(self, write=False):
        with closing(self.connect()) as db, db:
            db.execute("BEGIN IMMEDIATE" if write else "BEGIN")
            yield db

    @staticmethod
    def revision(db):
        return db.execute("SELECT revision FROM workspace WHERE singleton = 1").fetchone()[0]

    def snapshot(self, db, include_tasks=False, since=None):
        snapshot = {"revision": self.revision(db), "windows": None, "harmony": None,
                    "repeatWorkdaysSupported": True, "archiveSupported": True, "incrementalSupported": True}
        for row in db.execute("SELECT platform, revision, checkedAt FROM clients"):
            snapshot[row["platform"]] = {"revision": row["revision"], "checkedAt": row["checkedAt"]}
        if include_tasks:
            floor = db.execute("SELECT floor FROM delta_metadata WHERE singleton=1").fetchone()[0]
            delta = type(since) is int and floor <= since <= snapshot["revision"]
            filter_sql = " AND t.id IN (SELECT id FROM task_changes WHERE revision>? AND revision<=?)" if delta else ""
            params = (since, snapshot["revision"]) if delta else ()
            tasks = []
            for row in db.execute(
                """SELECT t.*, o.listId, COALESCE(o.repeat, 'none') AS repeat,
                          COALESCE(o.repeatWorkdays, 0) AS repeatWorkdays,
                          CASE WHEN o.repeat = 'monthly' THEN o.repeatAnchor ELSE NULL END AS repeatAnchor,
                          COALESCE(g.tags, '[]') AS tags,
                          CASE WHEN t.completedAt IS NOT NULL THEN a.archivedAt ELSE NULL END AS archivedAt
                   FROM tasks t LEFT JOIN task_organization o ON t.id=o.id
                   LEFT JOIN task_tags g ON t.id=g.id
                   LEFT JOIN task_archive a ON t.id=a.id
                   WHERE t.id NOT IN (SELECT id FROM deleted_tasks)""" + filter_sql +
                " ORDER BY t.completedAt IS NOT NULL, t.createdAt DESC, t.id", params
            ):
                task = dict(row)
                task["repeatWorkdays"] = task["repeat"] == "daily" and bool(task["repeatWorkdays"])
                task["tags"] = json.loads(task["tags"])
                tasks.append(task)
            snapshot["tasks"] = tasks
            if delta:
                snapshot.update(delta=True, baseRevision=since)
                snapshot["removedTaskIds"] = [row["id"] for row in db.execute(
                    """SELECT c.id FROM task_changes c LEFT JOIN tasks t ON t.id=c.id
                       LEFT JOIN deleted_tasks d ON d.id=c.id
                       WHERE c.revision>? AND c.revision<=? AND (t.id IS NULL OR d.id IS NOT NULL)
                       ORDER BY c.id""", params)]
            snapshot["tagsSupported"] = True
            snapshot["lists"] = [dict(row) for row in db.execute("SELECT id, name FROM lists ORDER BY name, id")]
        return snapshot

    @staticmethod
    def calendar_delivery(db, row):
        if not row:
            return {"snapshotId": None, "updatedAt": None, "windowsReceivedAt": None}
        receipt = db.execute("SELECT snapshotId, windowsReceivedAt FROM calendar_receipt WHERE singleton=1").fetchone()
        return {
            "snapshotId": receipt["snapshotId"] if receipt else None,
            "updatedAt": row["updatedAt"],
            "windowsReceivedAt": receipt["windowsReceivedAt"] if receipt else None,
        }

    def calendar_status(self):
        with self.transaction() as db:
            row = db.execute("SELECT updatedAt FROM system_calendar WHERE singleton=1").fetchone()
            return self.calendar_delivery(db, row)

    def calendar_ack(self, snapshot_id):
        if not isinstance(snapshot_id, str) or not re.fullmatch(r"[a-f0-9]{32}", snapshot_id):
            raise ApiError("400 Bad Request", "Invalid calendar snapshot ID.")
        with self.transaction(write=True) as db:
            row = db.execute("SELECT updatedAt FROM system_calendar WHERE singleton=1").fetchone()
            current = self.calendar_delivery(db, row)
            if current["snapshotId"] != snapshot_id:
                raise ApiError("409 Conflict", "Calendar snapshot is no longer current.")
            db.execute("""UPDATE calendar_receipt SET windowsReceivedAt=?
                          WHERE singleton=1 AND windowsReceivedAt IS NULL""", (now(),))
            return self.calendar_delivery(db, row)

    def calendar(self, method, body=None):
        events = calendar_events(body) if method in ("PUT", "PATCH") else None
        window = calendar_window(body) if method == "PATCH" else None
        if window and any(not calendar_event_in_window(event, window) for event in events):
            raise ApiError("400 Bad Request", "Calendar event outside the refresh window.")
        with self.transaction(write=method != "GET") as db:
            if method == "PATCH" or window:
                previous = db.execute("SELECT events FROM system_calendar WHERE singleton=1").fetchone()
                prior_events = json.loads(previous["events"]) if previous else []
                merged = {event["id"]: event for event in prior_events
                          if not window or not calendar_event_in_window(event, window)}
                merged.update((event["id"], event) for event in events)
                if len(merged) > 2000:
                    raise ApiError("409 Conflict", "日程超过共享容量，已保留原有日程。")
                events = sorted(merged.values(), key=lambda event: (event["startMs"], event["id"]))
            if method in ("PUT", "PATCH"):
                document = json.dumps(events, ensure_ascii=False, separators=(",", ":"))
                db.execute("""INSERT INTO system_calendar VALUES (1, ?, ?)
                              ON CONFLICT(singleton) DO UPDATE SET events=excluded.events, updatedAt=excluded.updatedAt
                              WHERE system_calendar.events != excluded.events""", (document, now()))
            elif method == "DELETE":
                db.execute("DELETE FROM system_calendar WHERE singleton=1")
                db.execute("DELETE FROM calendar_receipt WHERE singleton=1")
            row = db.execute("SELECT events, updatedAt FROM system_calendar WHERE singleton=1").fetchone()
            if row and method in ("PUT", "PATCH"):
                self.ensure_calendar_receipt(db, row)
            return {"events": json.loads(row["events"]) if row else [], **self.calendar_delivery(db, row)}

    def get(self, since=None):
        with self.transaction() as db:
            return self.snapshot(db, include_tasks=True, since=since)

    @staticmethod
    def valid_list(db, identifier):
        return identifier if identifier and db.execute("SELECT 1 FROM lists WHERE id=?", (identifier,)).fetchone() else None

    @staticmethod
    def ensure_capacity(db):
        if db.execute("SELECT COUNT(*) FROM tasks WHERE id NOT IN (SELECT id FROM deleted_tasks)").fetchone()[0] >= 3000:
            raise ApiError("409 Conflict", "测试工作区已达到任务数量上限。")

    @staticmethod
    def organize(db, identifier, list_id, repeat, anchor, workdays=False):
        if list_id is None and repeat == "none":
            db.execute("DELETE FROM task_organization WHERE id=?", (identifier,))
        else:
            db.execute("""INSERT INTO task_organization (id,listId,repeat,repeatAnchor,repeatWorkdays)
                          VALUES (?,?,?,?,?)
                          ON CONFLICT(id) DO UPDATE SET listId=excluded.listId,
                            repeat=excluded.repeat, repeatAnchor=excluded.repeatAnchor,
                            repeatWorkdays=excluded.repeatWorkdays""",
                       (identifier, list_id, repeat, anchor, int(workdays and repeat == "daily")))

    @staticmethod
    def tags_for(db, identifier):
        row = db.execute("SELECT tags FROM task_tags WHERE id=?", (identifier,)).fetchone()
        return json.loads(row["tags"]) if row else []

    @staticmethod
    def save_tags(db, identifier, tags):
        if not tags:
            db.execute("DELETE FROM task_tags WHERE id=?", (identifier,))
        else:
            db.execute("""INSERT INTO task_tags (id,tags) VALUES (?,?)
                          ON CONFLICT(id) DO UPDATE SET tags=excluded.tags""",
                       (identifier, json.dumps(tags, ensure_ascii=False, separators=(",", ":"))))

    @staticmethod
    def ensure_unique_list_name(db, identifier, name):
        # BEGIN IMMEDIATE already holds the write lock, so this check and the following
        # write are atomic. Avoid a UNIQUE schema migration that could break legacy duplicates.
        key = name_key(name)
        if any(name_key(row["name"]) == key for row in
               db.execute("SELECT name FROM lists WHERE id<>?", (identifier,))):
            raise ApiError("409 Conflict", "已有同名清单，请换一个名称。", field="listName")

    def mutate_list(self, identifier, method, body=None, since=None):
        identifier = task_id(identifier)
        name = list_name(body) if method != "DELETE" else None
        with self.transaction(write=True) as db:
            current = db.execute("SELECT name FROM lists WHERE id=?", (identifier,)).fetchone()
            changed = False
            if method == "POST":
                if current is None:
                    if db.execute("SELECT 1 FROM deleted_lists WHERE id=?", (identifier,)).fetchone():
                        raise ApiError("409 Conflict", "这份清单已删除，请重新创建。")
                    self.ensure_unique_list_name(db, identifier, name)
                    if db.execute("SELECT COUNT(*) FROM lists").fetchone()[0] >= 100:
                        raise ApiError("409 Conflict", "自定义清单最多 100 份。")
                    db.execute("INSERT INTO lists (id,name) VALUES (?,?)", (identifier, name))
                    changed = True
            elif method == "PATCH":
                if current is None:
                    raise ApiError("404 Not Found", "这份清单不存在。")
                if current["name"] != name:
                    self.ensure_unique_list_name(db, identifier, name)
                    db.execute("UPDATE lists SET name=? WHERE id=?", (name, identifier))
                    changed = True
            elif current is not None:
                db.execute("""UPDATE tasks SET updatedAt=?
                              WHERE id IN (SELECT id FROM task_organization WHERE listId=?)""", (now(), identifier))
                db.execute("DELETE FROM task_organization WHERE listId=? AND repeat='none'", (identifier,))
                db.execute("UPDATE task_organization SET listId=NULL WHERE listId=?", (identifier,))
                db.execute("DELETE FROM lists WHERE id=?", (identifier,))
                db.execute("INSERT OR IGNORE INTO deleted_lists (id) VALUES (?)", (identifier,))
                changed = True
            if changed:
                db.execute("UPDATE workspace SET revision = revision + 1 WHERE singleton = 1")
            return self.snapshot(db, include_tasks=True, since=since)

    def create(self, body, since=None):
        identifier = task_id(body.get("id"))
        data = fields(body, creating=True)
        with self.transaction(write=True) as db:
            current = db.execute("SELECT * FROM tasks WHERE id = ?", (identifier,)).fetchone()
            if not current:
                self.ensure_capacity(db)
                due, repeat = data["dueDate"], data["repeat"]
                if repeat != "none" and not due:
                    raise ApiError("400 Bad Request", "重复待办须设置日期。")
                timestamp = now()
                anchor = (data.get("repeatAnchor") or date.fromisoformat(due).day) if repeat == "monthly" else None
                db.execute("""INSERT INTO tasks (id,title,dueDate,completedAt,createdAt,updatedAt,notes,priority)
                              VALUES (?,?,?,NULL,?,?,?,?)""",
                           (identifier, data["title"], due, timestamp, timestamp, data["notes"], data["priority"]))
                self.organize(db, identifier, self.valid_list(db, data["listId"]), repeat, anchor,
                              data["repeatWorkdays"])
                self.save_tags(db, identifier, data["tags"])
                db.execute("UPDATE workspace SET revision = revision + 1 WHERE singleton = 1")
            return self.snapshot(db, include_tasks=True, since=since)

    def patch(self, identifier, body, since=None):
        data = fields(body)
        base = body.get("base")
        if base is not None:
            if (not isinstance(base, dict) or not set(base) <= {"dueDate", "notes"}
                    or not set(base) <= set(data)):
                raise ApiError("400 Bad Request", "待办编辑基线无效。")
            base = fields(base)
        if not data:
            raise ApiError("400 Bad Request", "没有可保存的修改。")
        with self.transaction(write=True) as db:
            current = db.execute("SELECT * FROM tasks WHERE id = ?", (task_id(identifier),)).fetchone()
            if not current:
                raise ApiError("404 Not Found", "这条待办不存在。")
            if db.execute("SELECT 1 FROM deleted_tasks WHERE id = ?", (identifier,)).fetchone():
                # Acknowledge queued edits from older clients without resurrecting deleted tasks.
                return self.snapshot(db, include_tasks=True, since=since)
            conflicts = {key: current[key] for key, original in (base or {}).items()
                         if current[key] != original and current[key] != data[key]}
            if conflicts:
                raise ApiError("409 Conflict", "待办已在另一端修改，请选择保留的内容。", conflicts)
            title = data.get("title", current["title"])
            due_date = data.get("dueDate", current["dueDate"])
            done = data.get("completed", current["completedAt"] is not None)
            notes = data.get("notes", current["notes"])
            priority = data.get("priority", current["priority"])
            current_tags = self.tags_for(db, identifier)
            tags = data.get("tags", current_tags)
            metadata = db.execute("SELECT * FROM task_organization WHERE id=?", (identifier,)).fetchone()
            current_list = metadata["listId"] if metadata else None
            current_repeat = metadata["repeat"] if metadata else "none"
            current_workdays = bool(metadata["repeatWorkdays"]) if metadata and current_repeat == "daily" else False
            list_id = self.valid_list(db, data["listId"]) if "listId" in data else current_list
            repeat = data.get("repeat", current_repeat)
            # Old clients can still remove dates. Clearing the date disables recurrence if no rule was sent.
            if "dueDate" in data and due_date is None and "repeat" not in data:
                repeat = "none"
            if repeat != "none" and not due_date:
                raise ApiError("400 Bad Request", "重复待办须设置日期。")
            workdays = data.get("repeatWorkdays", current_workdays if repeat == "daily" else False)
            if workdays and repeat != "daily":
                raise ApiError("400 Bad Request", "工作日重复仅适用于每日重复。")
            if "repeatAnchor" in data and repeat != "monthly":
                raise ApiError("400 Bad Request", "Invalid monthly repeat anchor.", field="repeatAnchor")
            anchor = None
            current_anchor = metadata["repeatAnchor"] if metadata and current_repeat == "monthly" else None
            if repeat == "monthly":
                anchor = data.get("repeatAnchor") or (current_anchor if due_date == current["dueDate"] else None)
                anchor = anchor or date.fromisoformat(due_date).day
            archived_row = db.execute("SELECT archivedAt FROM task_archive WHERE id=?", (identifier,)).fetchone()
            was_archived = archived_row is not None and current["completedAt"] is not None
            archived = data.get("archived", was_archived) if done else False
            if data.get("archived") and not done:
                raise ApiError("409 Conflict", "Only completed tasks can be archived.", field="archived")
            was_done = current["completedAt"] is not None
            if (title, due_date, done, notes, priority, list_id, repeat, tags, workdays, anchor, archived) != (
                current["title"], current["dueDate"], was_done, current["notes"], current["priority"],
                current_list, current_repeat, current_tags, current_workdays, current_anchor, was_archived
            ):
                timestamp = now()
                completed = (current["completedAt"] or timestamp) if done else None
                if done and not was_done and repeat != "none":
                    # The next ID depends on this occurrence only, not client, time, or mutable fields.
                    # Reopening a completed occurrence never deletes or duplicates the next task.
                    next_id = str(uuid.uuid5(uuid.NAMESPACE_URL, "suishendaiban-repeat/" + identifier))
                    if not db.execute("SELECT 1 FROM tasks WHERE id=?", (next_id,)).fetchone():
                        self.ensure_capacity(db)
                        following = next_due_date(due_date, repeat, anchor, workdays)
                        db.execute("""INSERT INTO tasks (id,title,dueDate,completedAt,createdAt,updatedAt,notes,priority)
                                      VALUES (?,?,?,NULL,?,?,?,?)""",
                                   (next_id, title, following, timestamp, timestamp, notes, priority))
                        self.organize(db, next_id, list_id, repeat, anchor, workdays)
                        self.save_tags(db, next_id, tags)
                db.execute("""UPDATE tasks SET title=?, dueDate=?, completedAt=?, updatedAt=?, notes=?, priority=? WHERE id=?""",
                           (title, due_date, completed, timestamp, notes, priority, identifier))
                self.organize(db, identifier, list_id, repeat, anchor, workdays)
                if tags != current_tags:
                    self.save_tags(db, identifier, tags)
                if archived and not was_archived:
                    db.execute("INSERT OR REPLACE INTO task_archive VALUES (?,?)", (identifier, timestamp))
                elif not archived:
                    db.execute("DELETE FROM task_archive WHERE id=?", (identifier,))
                db.execute("UPDATE workspace SET revision = revision + 1 WHERE singleton = 1")
            return self.snapshot(db, include_tasks=True, since=since)

    def set_deleted(self, identifier, deleted, since=None):
        identifier = task_id(identifier)
        with self.transaction(write=True) as db:
            if not db.execute("SELECT 1 FROM tasks WHERE id = ?", (identifier,)).fetchone():
                raise ApiError("404 Not Found", "\u5f85\u529e\u4e0d\u5b58\u5728\u3002")
            if deleted:
                change = db.execute("INSERT OR IGNORE INTO deleted_tasks VALUES (?, ?)", (identifier, now()))
            else:
                change = db.execute("DELETE FROM deleted_tasks WHERE id = ?", (identifier,))
                if change.rowcount and db.execute(
                    "SELECT COUNT(*) FROM tasks WHERE id NOT IN (SELECT id FROM deleted_tasks)"
                ).fetchone()[0] > 3000:
                    raise ApiError("409 Conflict", "\u6e05\u5355\u5df2\u6ee1\uff0c\u65e0\u6cd5\u6062\u590d\u5f85\u529e\u3002")
            if change.rowcount:
                db.execute("UPDATE tasks SET updatedAt = ? WHERE id = ?", (now(), identifier))
                db.execute("UPDATE workspace SET revision = revision + 1 WHERE singleton = 1")
            return self.snapshot(db, include_tasks=True, since=since)

    def merge(self, body, since=None):
        entries = body.get("tasks")
        if not isinstance(entries, list) or len(entries) > 3000:
            raise ApiError("400 Bad Request", "待办导入内容无效。")
        rows = []
        for entry in entries:
            if not isinstance(entry, dict):
                raise ApiError("400 Bad Request", "待办导入内容无效。")
            data = fields(entry, creating=True)
            imported_anchor = entry.get("repeatAnchor")
            if imported_anchor is not None and (
                data["repeat"] != "monthly" or type(imported_anchor) is not int or not 1 <= imported_anchor <= 31
            ):
                raise ApiError("400 Bad Request", "备份中的每月重复日期无效。")
            archived_at = imported_timestamp(entry.get("archivedAt"), required=False)
            completed_at = imported_timestamp(entry.get("completedAt"), required=False)
            if archived_at is not None and completed_at is None:
                raise ApiError("400 Bad Request", "Only completed tasks can be archived.", field="archived")
            rows.append((
                task_id(entry.get("id")), data["title"], data["dueDate"],
                completed_at,
                imported_timestamp(entry.get("createdAt"), required=True),
                imported_timestamp(entry.get("updatedAt"), required=True),
                data["notes"], data["priority"], data["listId"], data["repeat"], data["tags"],
                data["repeatWorkdays"], imported_anchor, archived_at,
            ))
        with self.transaction(write=True) as db:
            changes = db.total_changes
            for row in rows:
                identifier, _, due, _, _, _, _, _, list_id, repeat, tags, workdays, imported_anchor, archived_at = row
                if repeat != "none" and not due:
                    raise ApiError("400 Bad Request", "重复待办须设置日期。")
                inserted = db.execute("""INSERT OR IGNORE INTO tasks
                                      (id,title,dueDate,completedAt,createdAt,updatedAt,notes,priority)
                                      VALUES (?,?,?,?,?,?,?,?)""", row[:8])
                if inserted.rowcount:
                    anchor = (imported_anchor or date.fromisoformat(due).day) if repeat == "monthly" else None
                    self.organize(db, identifier, self.valid_list(db, list_id), repeat, anchor, workdays)
                    self.save_tags(db, identifier, tags)
                    if archived_at is not None:
                        db.execute("INSERT OR REPLACE INTO task_archive VALUES (?,?)", (identifier, archived_at))
            if db.execute("SELECT COUNT(*) FROM tasks WHERE id NOT IN (SELECT id FROM deleted_tasks)").fetchone()[0] > 3000:
                raise ApiError("409 Conflict", "合并后待办数量超出工作区上限。")
            if db.total_changes > changes:
                db.execute("UPDATE workspace SET revision = revision + 1 WHERE singleton = 1")
            return self.snapshot(db, include_tasks=True, since=since)

    def acknowledge(self, platform, revision):
        with self.transaction(write=True) as db:
            if platform not in ("windows", "harmony") or type(revision) is not int or not 0 <= revision <= self.revision(db):
                raise ApiError("400 Bad Request", "同步确认无效。")
            db.execute("""
                INSERT INTO clients (platform, revision, checkedAt) VALUES (?, ?, ?)
                ON CONFLICT(platform) DO UPDATE SET revision=excluded.revision, checkedAt=excluded.checkedAt
                WHERE clients.revision <= excluded.revision
            """, (platform, revision, now()))
            return self.snapshot(db)


def hash_token(token):
    return hashlib.sha256(token.encode()).digest()


class Accounts:
    def __init__(self, storage):
        self.storage = storage
        self.db_path = storage / "accounts.sqlite3"
        self.lock = threading.Lock()
        self.events = deque()
        self.attempts = {}
        self.workspaces = {}
        with closing(sqlite3.connect(self.db_path)) as db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS accounts (
                    id TEXT PRIMARY KEY, username TEXT UNIQUE NOT NULL, salt BLOB NOT NULL, digest BLOB NOT NULL
                );
                CREATE TABLE IF NOT EXISTS sessions (
                    digest BLOB PRIMARY KEY, account TEXT NOT NULL, expires INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS legacy_owner (singleton INTEGER PRIMARY KEY CHECK(singleton = 1), account TEXT NOT NULL);
            """)

    def session(self, body, register=False):
        username, password = body.get("username"), body.get("password")
        if not isinstance(username, str) or not isinstance(password, str) or not 10 <= len(password) <= 128:
            raise ApiError("400 Bad Request", "用户名或密码格式不正确。")
        username = username.strip().lower()
        if not re.fullmatch(r"[a-z0-9_.-]{3,32}", username):
            raise ApiError("400 Bad Request", "用户名须为 3–32 位字母、数字或 . _ -。")
        instant = time.monotonic()
        with self.lock:
            while self.events and instant - self.events[0] >= 60:
                self.events.popleft()
            self.attempts = {name: [value for value in times if instant - value < 300]
                             for name, times in self.attempts.items() if times and instant - times[-1] < 300}
            recent = self.attempts.setdefault(username, [])
            if len(recent) >= 10 or len(self.events) >= 100:
                raise ApiError("429 Too Many Requests", "登录请求过于频繁，请稍后再试。")
            recent.append(instant)
            self.events.append(instant)
        with closing(sqlite3.connect(self.db_path, timeout=5)) as db:
            if register:
                identifier, salt = str(uuid.uuid4()), secrets.token_bytes(16)
                digest = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, 600000)
                try:
                    with db:
                        db.execute("INSERT INTO accounts VALUES (?, ?, ?, ?)", (identifier, username, salt, digest))
                except sqlite3.IntegrityError:
                    raise ApiError("409 Conflict", "这个用户名已注册。") from None
            else:
                row = db.execute("SELECT id, salt, digest FROM accounts WHERE username=?", (username,)).fetchone()
                digest = hashlib.pbkdf2_hmac("sha256", password.encode(), row[1] if row else bytes(16), 600000)
                if not row or not hmac.compare_digest(digest, row[2]):
                    raise ApiError("401 Unauthorized", "用户名或密码不正确。")
                identifier = row[0]
            token = secrets.token_urlsafe(32)
            with db:
                db.execute("DELETE FROM sessions WHERE expires <= ?", (int(time.time()),))
                db.execute("INSERT INTO sessions VALUES (?, ?, ?)",
                           (hash_token(token), identifier, int(time.time()) + 30 * 86400))
        return {"accountId": identifier, "username": username, "token": token}

    def authenticate(self, token):
        if not re.fullmatch(r"[A-Za-z0-9_-]{43}", token):
            raise ApiError("401 Unauthorized", "请登录随身待办账号。")
        with closing(sqlite3.connect(self.db_path, timeout=5)) as db:
            row = db.execute("SELECT account FROM sessions WHERE digest=? AND expires>?", (hash_token(token), int(time.time()))).fetchone()
        if not row:
            raise ApiError("401 Unauthorized", "登录已失效，请重新登录。")
        return row[0]

    def logout(self, token):
        with closing(sqlite3.connect(self.db_path, timeout=5)) as db, db:
            db.execute("DELETE FROM sessions WHERE digest=?", (hash_token(token),))
        return {"signedOut": True}

    def workspace(self, identifier):
        with self.lock:
            if identifier not in self.workspaces:
                self.workspaces[identifier] = Workspace(self.storage / f"account-{identifier}.sqlite3")
            return self.workspaces[identifier]

    def adopt(self, identifier, credential, old_hash, old_workspace):
        if not old_hash or not isinstance(credential, str) or len(credential) != 43 or not hmac.compare_digest(
            hash_token(credential), old_hash
        ):
            raise ApiError("403 Forbidden", "无法确认旧工作区所有权。")
        with closing(sqlite3.connect(self.db_path, timeout=5)) as db, db:
            db.execute("BEGIN IMMEDIATE")
            owner = db.execute("SELECT account FROM legacy_owner WHERE singleton=1").fetchone()
            if owner and owner[0] != identifier:
                raise ApiError("409 Conflict", "旧工作区已经迁入其他账号。")
            db.execute("INSERT OR IGNORE INTO legacy_owner VALUES (1, ?)", (identifier,))
        return self.workspace(identifier).merge({"tasks": old_workspace.get()["tasks"]})


def create_application(path=None, token_hash=None):
    if path is None:
        path = Path(os.environ["STATE_DIRECTORY"]) / "tasks.sqlite3"
    path = Path(path)
    legacy_hash = bytes.fromhex(token_hash or os.environ.get("SUISHEN_TOKEN_SHA256", ""))
    if legacy_hash and len(legacy_hash) != 32:
        raise ValueError("SUISHEN_TOKEN_SHA256 must be a SHA-256 digest")
    old_workspace = Workspace(path)
    accounts = Accounts(path.parent)

    def application(environ, start_response):
        status = "200 OK"
        try:
            path = environ["PATH_INFO"]
            method = environ["REQUEST_METHOD"]
            # Invalid/out-of-range/ambiguous bases fall back to a complete snapshot.
            query = environ.get("QUERY_STRING", "")
            since = None
            if len(query) <= 512:
                try:
                    bases = parse_qs(query, keep_blank_values=True, max_num_fields=12).get("since", [])
                    if len(bases) == 1 and re.fullmatch(r"[0-9]{1,16}", bases[0]):
                        value = int(bases[0])
                        if value <= 9007199254740991:
                            since = value
                except ValueError:
                    pass
            if path == "/healthz" and method == "GET":
                result = {"ready": True, "accountSync": True, "customLists": True, "recurringTasks": True,
                          "systemCalendar": True, "systemCalendarMerge": True, "systemCalendarReceipts": True,
                          "tagsSupported": True, "uniqueListNames": True, "repeatWorkdaysSupported": True,
                          "archiveSupported": True, "incrementalSupported": True}
            elif path in ("/v1/auth/login", "/v1/auth/register") and method == "POST":
                result = accounts.session(read_body(environ), register=path.endswith("/register"))
            else:
                scheme, _, token = environ.get("HTTP_AUTHORIZATION", "").partition(" ")
                if scheme.lower() != "bearer":
                    raise ApiError("401 Unauthorized", "请登录随身待办账号。")
                identifier = accounts.authenticate(token)
                workspace = accounts.workspace(identifier)
                if path == "/v1/auth/logout" and method == "POST":
                    result = accounts.logout(token)
                elif path == "/v1/auth/adopt-legacy" and method == "POST":
                    result = accounts.adopt(identifier, read_body(environ).get("proof"), legacy_hash, old_workspace)
                elif path == "/v1/tasks" and method == "GET":
                    result = workspace.get(since=since)
                elif path == "/v1/tasks" and method == "POST":
                    result = workspace.create(read_body(environ, limit=16384), since=since)
                elif path == "/v1/tasks/merge" and method == "POST":
                    result = workspace.merge(read_body(environ, limit=1024 * 1024), since=since)
                elif re.fullmatch(r"/v1/tasks/[^/]+", path) and method == "DELETE":
                    result = workspace.set_deleted(path.rsplit("/", 1)[1], deleted=True, since=since)
                elif re.fullmatch(r"/v1/tasks/[^/]+/restore", path) and method == "POST":
                    result = workspace.set_deleted(path.split("/")[3], deleted=False, since=since)
                elif path.startswith("/v1/tasks/") and method == "PATCH":
                    result = workspace.patch(path[len("/v1/tasks/"):], read_body(environ, limit=16384), since=since)
                elif path == "/v1/lists" and method == "POST":
                    body = read_body(environ)
                    result = workspace.mutate_list(body.get("id"), method, body, since=since)
                elif re.fullmatch(r"/v1/lists/[^/]+", path) and method in ("PATCH", "DELETE"):
                    result = workspace.mutate_list(path.rsplit("/", 1)[1], method,
                                                   read_body(environ) if method == "PATCH" else None, since=since)
                elif path == "/v1/calendar-events" and method in ("GET", "PUT", "PATCH", "DELETE"):
                    if method != "GET" and environ.get("HTTP_X_DEVICE_KIND") != "harmony":
                        raise ApiError("403 Forbidden", "Calendar is read-only on this device.")
                    body = read_body(environ, limit=1024 * 1024) if method in ("PUT", "PATCH") else None
                    result = workspace.calendar(method, body)
                elif path == "/v1/calendar-events/status" and method == "GET":
                    result = workspace.calendar_status()
                elif path == "/v1/calendar-events/ack" and method == "POST":
                    if environ.get("HTTP_X_DEVICE_KIND") != "windows":
                        raise ApiError("403 Forbidden", "Only Windows can acknowledge a calendar snapshot.")
                    result = workspace.calendar_ack(read_body(environ).get("snapshotId"))
                elif path == "/v1/sync/ack" and method == "POST":
                    result = workspace.acknowledge(environ.get("HTTP_X_DEVICE_KIND"), read_body(environ).get("revision"))
                else:
                    raise ApiError("404 Not Found", "接口不存在。")
        except ApiError as error:
            status, result = error.status, {"message": str(error)}
            if error.conflicts:
                result["conflicts"] = error.conflicts
            if error.field:
                result["field"] = error.field
        except sqlite3.OperationalError:
            status, result = "503 Service Unavailable", {"message": "存储暂时不可用。"}
        data = json.dumps(result, ensure_ascii=False).encode("utf-8")
        start_response(status, [
            ("Content-Type", "application/json; charset=utf-8"),
            ("Content-Length", str(len(data))),
            ("Cache-Control", "no-store"),
        ])
        return [data]
    return application


def read_body(environ, limit=4096):
    try:
        length = int(environ.get("CONTENT_LENGTH") or "0")
        if not 1 <= length <= limit:
            raise ValueError()
        result = json.loads(environ["wsgi.input"].read(length))
        if not isinstance(result, dict):
            raise ValueError()
    except (ValueError, UnicodeDecodeError):
        raise ApiError("400 Bad Request", "请求内容无效。") from None
    return result
