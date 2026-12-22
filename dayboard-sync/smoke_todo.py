import argparse
import hashlib
import json
from pathlib import Path
import secrets
import threading
from urllib.error import HTTPError
from urllib.request import Request, urlopen
import uuid
from wsgiref.simple_server import WSGIRequestHandler, make_server

from todo_service import Workspace, create_application


class Quiet(WSGIRequestHandler):
    def log_message(self, *args):
        pass


def verify(base, key, legacy_key, legacy_task):
    def request(path, method="GET", body=None, platform="windows", status=200, token=key):
        headers = {"Authorization": "Bearer " + token, "X-Device-Kind": platform, "Content-Type": "application/json"}
        data = json.dumps(body).encode() if body is not None else None
        try:
            reply = urlopen(Request(base + path, data, headers, method=method), timeout=5)
        except HTTPError as error:
            reply = error
        with reply:
            assert reply.status == status, (reply.status, status)
            return json.load(reply)

    request("/v1/tasks", token="", status=401)
    request("/v1/tasks", token=legacy_key, status=401)
    health = request("/healthz")
    assert health["tagsSupported"] and health["uniqueListNames"]
    initial = request("/v1/tasks")
    assert initial["revision"] == 0 and initial["tasks"] == [] and initial["tagsSupported"]
    first = {"id": str(uuid.uuid4()), "title": "双端测试", "dueDate": "2027-01-05", "notes": "会议备忘", "priority": 2}
    saved = request("/v1/tasks", "POST", first)
    assert saved["revision"] == 1 and request("/v1/tasks", "POST", first)["revision"] == 1
    seen = request("/v1/sync/ack", "POST", {"revision": 1})
    assert seen["windows"]["revision"] == 1 and seen["harmony"] is None
    on_phone = request("/v1/tasks", platform="harmony")
    assert on_phone["tasks"][0]["id"] == first["id"]
    assert on_phone["tasks"][0]["notes"] == first["notes"] and on_phone["tasks"][0]["priority"] == first["priority"]
    synced = request("/v1/sync/ack", "POST", {"revision": 1}, platform="harmony")
    assert synced["harmony"]["revision"] == synced["windows"]["revision"] == synced["revision"] == 1
    done = request("/v1/tasks/" + first["id"], "PATCH", {"completed": True}, platform="harmony")
    assert done["revision"] == 2 and done["tasks"][0]["completedAt"] and done["tasks"][0]["dueDate"] == first["dueDate"]
    request("/v1/sync/ack", "POST", {"revision": 2}, platform="harmony")
    assert request("/v1/tasks")["windows"]["revision"] == 1
    confirmed = request("/v1/sync/ack", "POST", {"revision": 2})
    assert confirmed["windows"]["revision"] == confirmed["harmony"]["revision"] == 2
    assert request("/v1/sync/ack", "POST", {"revision": 1})["windows"]["revision"] == 2
    historical = {
        "id": str(uuid.uuid4()), "title": "已有任务", "dueDate": "2027-01-01",
        "createdAt": "2026-12-10T09:00:00+00:00", "updatedAt": "2026-12-12T09:00:00+00:00",
        "completedAt": "2026-12-12T09:00:00+00:00",
    }
    merge = request("/v1/tasks/merge", "POST", {"tasks": [historical]})
    restored = next(row for row in merge["tasks"] if row["id"] == historical["id"])
    assert merge["revision"] == 3 and all(restored.get(field) == value for field, value in historical.items())
    assert request("/v1/tasks/merge", "POST", {"tasks": [historical]})["revision"] == 3
    other = request("/v1/auth/register", "POST", {"username": "other-user", "password": "second-workspace-123"}, token="")
    assert request("/v1/tasks", token=other["token"])["tasks"] == []
    request("/v1/tasks/" + first["id"], "PATCH", {"completed": False}, token=other["token"], status=404)
    task_path = "/v1/tasks/" + first["id"]
    request(task_path, "DELETE", token=other["token"], status=404)
    removed = request(task_path, "DELETE", platform="harmony")
    assert removed["revision"] == 4
    assert [row["id"] for row in request("/v1/tasks")["tasks"]] == [historical["id"]]
    assert request(task_path, "DELETE", platform="harmony") == removed
    assert request(task_path, "PATCH", {"completed": False, "title": "stale"}) == removed
    assert request("/v1/tasks", "POST", first) == removed
    assert request("/v1/tasks/merge", "POST", {"tasks": [done["tasks"][0]]}) == removed
    undone = request(task_path + "/restore", "POST", platform="harmony")
    original = next(row for row in undone["tasks"] if row["id"] == first["id"])
    assert undone["revision"] == 5 and original["title"] == first["title"]
    assert original["completedAt"] == done["tasks"][0]["completedAt"]
    assert original["notes"] == first["notes"] and original["priority"] == first["priority"]
    assert request(task_path + "/restore", "POST", platform="harmony") == undone
    request("/v1/auth/login", "POST", {"username": "other-user", "password": "invalid-password"}, token="", status=401)
    phone = request("/v1/auth/login", "POST", {"username": "test-user", "password": "test-password-123"}, token="", platform="harmony")
    assert request("/v1/tasks", token=phone["token"])["revision"] == 5
    request("/v1/auth/logout", "POST", token=phone["token"])
    request("/v1/tasks", token=phone["token"], status=401)
    request("/v1/auth/adopt-legacy", "POST", {"proof": legacy_key}, token="", status=401)
    adopted = request("/v1/auth/adopt-legacy", "POST", {"proof": legacy_key})
    assert any(row["id"] == legacy_task for row in adopted["tasks"])
    assert request("/v1/auth/adopt-legacy", "POST", {"proof": legacy_key})["revision"] == adopted["revision"]
    request("/v1/auth/adopt-legacy", "POST", {"proof": legacy_key}, token=other["token"], status=409)
    request(task_path, "PATCH", {"notes": "Phone edit", "base": {"notes": "会议备忘"}}, platform="harmony")
    conflict = request(task_path, "PATCH", {"notes": "PC edit", "base": {"notes": "会议备忘"}}, status=409)
    assert conflict["conflicts"] == {"notes": "Phone edit"}
    request(task_path, "PATCH", {"notes": "PC edit", "base": {"notes": "Phone edit"}})
    assert next(row for row in request("/v1/tasks")["tasks"] if row["id"] == first["id"])["notes"] == "PC edit"
    request(task_path, "PATCH", {"tags": [" 工作 ", "Urgent", "urgent"]}, platform="harmony")
    updated = next(row for row in request("/v1/tasks")["tasks"] if row["id"] == first["id"])
    assert updated["tags"] == ["工作", "Urgent"]
    request(task_path, "PATCH", {"notes": "legacy client update"})
    updated = next(row for row in request("/v1/tasks", platform="harmony")["tasks"] if row["id"] == first["id"])
    assert updated["tags"] == ["工作", "Urgent"]
    request("/v1/lists", "POST", {"id": str(uuid.uuid4()), "name": " Work "}, platform="harmony")
    duplicate = request("/v1/lists", "POST", {"id": str(uuid.uuid4()), "name": "work"}, status=409)
    assert duplicate == {"message": "已有同名清单，请换一个名称。", "field": "listName"}
    assert len(request("/v1/tasks")["lists"]) == 1
    # Max-length non-ASCII fields including tags fit in the bounded task POST body.
    large = {"id": str(uuid.uuid4()), "title": "中" * 160, "notes": "笔" * 1000,
             "tags": [str(index) + "签" * 19 for index in range(8)]}
    sent = request("/v1/tasks", "POST", large, platform="windows")
    assert next(task for task in sent["tasks"] if task["id"] == large["id"])["tags"] == large["tags"]
    # Workday recurrence remains interoperable with legacy Windows payloads.
    assert health["repeatWorkdaysSupported"] and initial["repeatWorkdaysSupported"]
    weekday = {"id": str(uuid.uuid4()), "title": "Workday recurrence", "dueDate": "2026-12-25",
               "repeat": "daily", "repeatWorkdays": True}
    result = request("/v1/tasks", "POST", weekday, platform="harmony")
    assert next(t for t in result["tasks"] if t["id"] == weekday["id"])["repeatWorkdays"] is True
    path = "/v1/tasks/" + weekday["id"]
    request(path, "PATCH", {"repeat": "daily", "notes": "Edited by legacy Windows"})
    result = request(path, "PATCH", {"completed": True})
    next_id = str(uuid.uuid5(uuid.NAMESPACE_URL, "suishendaiban-repeat/" + weekday["id"]))
    following = next(t for t in result["tasks"] if t["id"] == next_id)
    assert (following["dueDate"], following["repeatWorkdays"]) == ("2026-12-28", True)
    assert request(path, "PATCH", {"completed": True}) == result
    request("/v1/tasks/" + next_id, "PATCH", {"repeatWorkdays": False}, platform="harmony")
    result = request("/v1/tasks/" + next_id, "PATCH", {"completed": True})
    future_id = str(uuid.uuid5(uuid.NAMESPACE_URL, "suishendaiban-repeat/" + next_id))
    assert next(t for t in result["tasks"] if t["id"] == future_id)["repeatWorkdays"] is False





def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--serve", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    legacy_key = secrets.token_urlsafe(32)
    legacy_path = args.output / "test.sqlite3"
    legacy_task = str(uuid.uuid4())
    Workspace(legacy_path).create({"id": legacy_task, "title": "旧工作区待办"})
    application = create_application(legacy_path, hashlib.sha256(legacy_key.encode()).hexdigest())
    with make_server("127.0.0.1", 0, application, handler_class=Quiet) as server:
        base = f"http://127.0.0.1:{server.server_port}"
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            credentials = {"username": "test-user", "password": "test-password-123"}
            req = Request(base + "/v1/auth/register", json.dumps(credentials).encode(), {"Content-Type": "application/json"})
            with urlopen(req, timeout=4) as response:
                session = json.load(response)
            if args.serve:
                data = {"base": base, "key": session["token"], "accountId": session["accountId"]}
                (args.output / "ready.json").write_text(json.dumps(data), encoding="utf-8")
                thread.join()
            else:
                verify(base, session["token"], legacy_key, legacy_task)
                print("Account isolation, two-platform synchronization, legacy migration and session revocation passed.")
        finally:
            server.shutdown()
            thread.join()


if __name__ == "__main__":
    main()
