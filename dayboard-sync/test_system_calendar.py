from contextlib import closing
import io
import json
import sqlite3
from pathlib import Path
import tempfile
import unittest

from todo_service import Workspace, create_application


class CalendarTest(unittest.TestCase):
    def test_existing_snapshot_and_rollback(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "existing.sqlite3"
            with closing(sqlite3.connect(path)) as db, db:
                db.execute("""CREATE TABLE system_calendar (
                    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
                    events TEXT NOT NULL, updatedAt TEXT NOT NULL)""")
                db.execute("INSERT INTO system_calendar VALUES (1, '[]', '2026-12-15T01:00:00Z')")
            first = Workspace(path).calendar("GET")
            self.assertIsNotNone(first["snapshotId"])
            self.assertIsNone(first["windowsReceivedAt"])
            receipt = Workspace(path).calendar_ack(first["snapshotId"])
            self.assertEqual(Workspace(path).calendar_status(), receipt)
            # The previous binary changes only its original table; a restarted new binary
            # must never retain an acknowledgement for that different snapshot.
            with closing(sqlite3.connect(path)) as db, db:
                db.execute("UPDATE system_calendar SET events='[{}]'")
            new = Workspace(path).calendar("GET")
            self.assertNotEqual(first["snapshotId"], new["snapshotId"])
            self.assertIsNone(new["windowsReceivedAt"])

    def test_endpoints(self):
        with tempfile.TemporaryDirectory() as folder:
            app = create_application(Path(folder) / "legacy.sqlite3")

            def request(path, method="GET", body=None, token="", device="harmony", expected=200):
                data = json.dumps(body).encode() if body is not None else b""
                labels = []
                result = app({
                    "PATH_INFO": path, "REQUEST_METHOD": method,
                    "CONTENT_LENGTH": str(len(data)), "wsgi.input": io.BytesIO(data),
                    "HTTP_AUTHORIZATION": "Bearer " + token, "HTTP_X_DEVICE_KIND": device,
                }, lambda status, headers: labels.append(int(status.split()[0])))
                self.assertEqual(labels, [expected])
                return json.loads(b"".join(result))

            def account(name):
                return request("/v1/auth/register", "POST", {"username": name, "password": "test-secret-123"})["token"]

            one, two = account("calendar-test"), account("calendar-other")
            path = "/v1/calendar-events"
            before = request("/v1/tasks", token=one, device="windows")
            empty = {"events": [], "updatedAt": None, "snapshotId": None, "windowsReceivedAt": None}
            self.assertTrue(request("/healthz")["systemCalendar"])
            self.assertTrue(request("/healthz")["systemCalendarReceipts"])
            zero = request(path, "PUT", {"events": []}, one)
            self.assertEqual(zero["events"], [])
            self.assertIsNotNone(zero["snapshotId"])
            zero_ack = request(path + "/ack", "POST", {"snapshotId":zero["snapshotId"]}, one, "windows")
            self.assertIsNotNone(zero_ack["windowsReceivedAt"])
            request(path, "DELETE", token=one)

            request(path, expected=401)
            self.assertEqual(request(path, token=one), empty)
            event = {"id": "opaque-1", "title": " meeting ", "startMs": 1797292800000,
                     "endMs": 1797379200000, "allDay": True,
                     "allDayStart": "2026-12-15", "allDayEnd": "2026-12-16",
                     "notes": "do not store", "attendees": ["private@example.test"]}
            body = {"events": [event]}
            request(path, "PUT", body, one, "windows", 403)
            received = request(path, "PUT", body, one)
            self.assertTrue(received["updatedAt"])
            self.assertEqual(received["events"][0]["title"], "meeting")
            self.assertNotIn("attendees", received["events"][0])
            self.assertNotIn("notes", received["events"][0])
            self.assertEqual(request(path, token=one, device="windows"), received)
            self.assertEqual(request(path, "PUT", body, one), received)
            self.assertEqual(request(path, token=two), empty)
            for invalid in ([event, event], [dict(event, endMs=0)], [dict(event, allDayEnd="2026-12-15")], [dict(event, title=chr(0xD800))]):
                request(path, "PUT", {"events": invalid}, one, expected=400)
            self.assertEqual(request(path, token=one), received)
            later = {"id": "opaque-2", "title": "strategic management", "startMs": 1797661200000,
                     "endMs": 1797690000000, "allDay": False}
            partial = {"events": [later]}
            request(path, "PATCH", partial, one, "windows", 403)
            merged = request(path, "PATCH", partial, one)
            self.assertEqual([item["title"] for item in merged["events"]], ["meeting", "strategic management"])
            self.assertEqual(request(path, "PATCH", partial, one), merged)
            self.assertEqual(request(path, token=two), empty)
            changed = dict(later, title="moved")
            window = {"start": 1797638400000, "end": 1797724800000, "first": "2026-12-19", "last": "2026-12-20"}
            bounded = request(path, "PATCH", {"events": [changed], "window": window}, one)
            self.assertEqual([item["title"] for item in bounded["events"]], ["meeting", "moved"])
            request(path, "PATCH", {"events": [event], "window": window}, one, expected=400)
            self.assertEqual(request(path, token=one, device="windows"), bounded)
            cleared_window = request(path, "PATCH", {"events": [], "window": window}, one)
            self.assertEqual([item["title"] for item in cleared_window["events"]], ["meeting"])
            dec24 = dict(event, id="dec24", title="deleted from phone", startMs=1798070400000,
                         endMs=1798156800000, allDayStart="2026-12-24", allDayEnd="2026-12-25")
            dec24_window = {"start": 1798070400000, "end": 1798156800000,
                            "first": "2026-12-24", "last": "2026-12-25"}
            with_dec24 = request(path, "PATCH", {"events": [dec24], "window": dec24_window}, one)
            self.assertEqual(request(path, "PATCH", {"events": []}, one), with_dec24)
            without_dec24 = request(path, "PATCH", {"events": [], "window": dec24_window}, one)
            self.assertNotEqual(without_dec24["snapshotId"], with_dec24["snapshotId"])
            self.assertEqual([item["id"] for item in request(path, token=one, device="windows")["events"]], ["opaque-1"])
            self.assertEqual(request("/v1/tasks", token=one, device="windows"), before)
            request(path, "DELETE", token=one, device="windows", expected=403)
            self.assertEqual(request(path, "DELETE", token=one), empty)
            self.assertEqual(request(path, "DELETE", token=one), empty)
            self.assertEqual(request(path + "/status", token=one), {k: v for k, v in empty.items() if k != "events"})
            received = request(path, "PUT", body, one)
            sid = received["snapshotId"]
            req = {"snapshotId": sid}
            self.assertIsNone(received["windowsReceivedAt"])
            request(path + "/ack", "POST", req, one, "harmony", 403)
            request(path + "/ack", "POST", req, two, "windows", 409)
            request(path + "/ack", "POST", {"snapshotId": "bad"}, one, "windows", 400)
            ack = request(path + "/ack", "POST", req, one, "windows")
            self.assertTrue(ack["windowsReceivedAt"])
            self.assertEqual(ack, request(path + "/status", token=one))
            self.assertEqual(ack, request(path + "/ack", "POST", req, one, "windows"))
            self.assertEqual(ack["windowsReceivedAt"], request(path, "PUT", body, one)["windowsReceivedAt"])
            new = request(path, "PUT", {"events": [dict(event, title="updated")]}, one)
            self.assertNotEqual(sid, new["snapshotId"])
            self.assertIsNone(new["windowsReceivedAt"])
            request(path + "/ack", "POST", req, one, "windows", 409)
            request(path, "DELETE", token=one)
            request(path + "/ack", "POST", {"snapshotId": new["snapshotId"]}, one, "windows", 409)


if __name__ == "__main__":
    unittest.main()
