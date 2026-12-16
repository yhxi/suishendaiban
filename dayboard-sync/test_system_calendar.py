import io
import json
from pathlib import Path
import tempfile
import unittest

from todo_service import create_application


class CalendarTest(unittest.TestCase):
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
            empty = {"events": [], "updatedAt": None}
            self.assertTrue(request("/healthz")["systemCalendar"])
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
            self.assertEqual(request("/v1/tasks", token=one, device="windows"), before)
            request(path, "DELETE", token=one, device="windows", expected=403)
            self.assertEqual(request(path, "DELETE", token=one), empty)
            self.assertEqual(request(path, "DELETE", token=one), empty)


if __name__ == "__main__":
    unittest.main()
