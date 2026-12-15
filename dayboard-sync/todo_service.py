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
from datetime import date, datetime, timezone
from pathlib import Path


def now():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


class ApiError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


def task_id(value):
    try:
        canonical = str(uuid.UUID(value))
    except (ValueError, TypeError, AttributeError):
        canonical = None
    if canonical != value or canonical is None:
        raise ApiError("400 Bad Request", "待办编号无效。")
    return canonical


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
    return result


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
                CREATE TABLE IF NOT EXISTS clients (
                    platform TEXT PRIMARY KEY, revision INTEGER NOT NULL, checkedAt TEXT NOT NULL
                );
            """)
            columns = {column["name"] for column in db.execute("PRAGMA table_info(tasks)")}
            if "notes" not in columns:
                db.execute("ALTER TABLE tasks ADD COLUMN notes TEXT NOT NULL DEFAULT ''")
            if "priority" not in columns:
                db.execute("ALTER TABLE tasks ADD COLUMN priority INTEGER NOT NULL DEFAULT 0")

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

    def snapshot(self, db, include_tasks=False):
        snapshot = {"revision": self.revision(db), "windows": None, "harmony": None}
        for row in db.execute("SELECT platform, revision, checkedAt FROM clients"):
            snapshot[row["platform"]] = {"revision": row["revision"], "checkedAt": row["checkedAt"]}
        if include_tasks:
            snapshot["tasks"] = [
                dict(row) for row in db.execute(
                    "SELECT * FROM tasks WHERE id NOT IN (SELECT id FROM deleted_tasks) ORDER BY completedAt IS NOT NULL, createdAt DESC, id"
                )
            ]
        return snapshot

    def get(self):
        with self.transaction() as db:
            return self.snapshot(db, include_tasks=True)

    def create(self, body):
        identifier = task_id(body.get("id"))
        data = fields(body, creating=True)
        with self.transaction(write=True) as db:
            current = db.execute("SELECT * FROM tasks WHERE id = ?", (identifier,)).fetchone()
            if not current:
                if db.execute("SELECT COUNT(*) FROM tasks WHERE id NOT IN (SELECT id FROM deleted_tasks)").fetchone()[0] >= 3000:
                    raise ApiError("409 Conflict", "测试工作区已达到任务数量上限。")
                timestamp = now()
                db.execute("INSERT INTO tasks VALUES (?, ?, ?, NULL, ?, ?, ?, ?)",
                           (identifier, data["title"], data["dueDate"], timestamp, timestamp, data["notes"], data["priority"]))
                db.execute("UPDATE workspace SET revision = revision + 1 WHERE singleton = 1")
            return self.snapshot(db, include_tasks=True)

    def patch(self, identifier, body):
        data = fields(body)
        if not data:
            raise ApiError("400 Bad Request", "没有可保存的修改。")
        with self.transaction(write=True) as db:
            current = db.execute("SELECT * FROM tasks WHERE id = ?", (task_id(identifier),)).fetchone()
            if not current:
                raise ApiError("404 Not Found", "这条待办不存在。")
            if db.execute("SELECT 1 FROM deleted_tasks WHERE id = ?", (identifier,)).fetchone():
                # Acknowledge queued edits from older clients without resurrecting deleted tasks.
                return self.snapshot(db, include_tasks=True)
            title = data.get("title", current["title"])
            due_date = data.get("dueDate", current["dueDate"])
            done = data.get("completed", current["completedAt"] is not None)
            notes = data.get("notes", current["notes"])
            priority = data.get("priority", current["priority"])
            if (title, due_date, done, notes, priority) != (
                current["title"], current["dueDate"], current["completedAt"] is not None, current["notes"], current["priority"]
            ):
                timestamp = now()
                completed = (current["completedAt"] or timestamp) if done else None
                db.execute("UPDATE tasks SET title=?, dueDate=?, completedAt=?, updatedAt=?, notes=?, priority=? WHERE id=?",
                           (title, due_date, completed, timestamp, notes, priority, identifier))
                db.execute("UPDATE workspace SET revision = revision + 1 WHERE singleton = 1")
            return self.snapshot(db, include_tasks=True)

    def set_deleted(self, identifier, deleted):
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
            return self.snapshot(db, include_tasks=True)

    def merge(self, body):
        entries = body.get("tasks")
        if not isinstance(entries, list) or len(entries) > 3000:
            raise ApiError("400 Bad Request", "待办导入内容无效。")
        rows = []
        for entry in entries:
            if not isinstance(entry, dict):
                raise ApiError("400 Bad Request", "待办导入内容无效。")
            data = fields(entry, creating=True)
            rows.append((
                task_id(entry.get("id")), data["title"], data["dueDate"],
                imported_timestamp(entry.get("completedAt"), required=False),
                imported_timestamp(entry.get("createdAt"), required=True),
                imported_timestamp(entry.get("updatedAt"), required=True),
                data["notes"], data["priority"],
            ))
        with self.transaction(write=True) as db:
            changes = db.total_changes
            db.executemany("INSERT OR IGNORE INTO tasks VALUES (?, ?, ?, ?, ?, ?, ?, ?)", rows)
            if db.execute("SELECT COUNT(*) FROM tasks WHERE id NOT IN (SELECT id FROM deleted_tasks)").fetchone()[0] > 3000:
                raise ApiError("409 Conflict", "合并后待办数量超出工作区上限。")
            if db.total_changes > changes:
                db.execute("UPDATE workspace SET revision = revision + 1 WHERE singleton = 1")
            return self.snapshot(db, include_tasks=True)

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
            if path == "/healthz" and method == "GET":
                result = {"ready": True, "accountSync": True}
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
                    result = workspace.get()
                elif path == "/v1/tasks" and method == "POST":
                    result = workspace.create(read_body(environ))
                elif path == "/v1/tasks/merge" and method == "POST":
                    result = workspace.merge(read_body(environ, limit=1024 * 1024))
                elif re.fullmatch(r"/v1/tasks/[^/]+", path) and method == "DELETE":
                    result = workspace.set_deleted(path.rsplit("/", 1)[1], deleted=True)
                elif re.fullmatch(r"/v1/tasks/[^/]+/restore", path) and method == "POST":
                    result = workspace.set_deleted(path.split("/")[3], deleted=False)
                elif path.startswith("/v1/tasks/") and method == "PATCH":
                    result = workspace.patch(path[len("/v1/tasks/"):], read_body(environ))
                elif path == "/v1/sync/ack" and method == "POST":
                    result = workspace.acknowledge(environ.get("HTTP_X_DEVICE_KIND"), read_body(environ).get("revision"))
                else:
                    raise ApiError("404 Not Found", "接口不存在。")
        except ApiError as error:
            status, result = error.status, {"message": str(error)}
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
