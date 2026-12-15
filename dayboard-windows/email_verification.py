import argparse
import collections
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import smtplib
import ssl
import threading
import time
from email.message import EmailMessage
from wsgiref.simple_server import WSGIRequestHandler, make_server


class RequestError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


class Verification:
    def __init__(self, send_mail, clock=time.monotonic):
        self.send_mail = send_mail
        self.clock = clock
        self.key = secrets.token_bytes(32)
        self.lock = threading.Lock()
        self.pending = {}
        self.last_sent = {}
        self.sends = collections.deque()

    def digest(self, challenge, email, code):
        return hmac.digest(self.key, f"{challenge}:{email}:{code}".encode(), hashlib.sha256)

    def request(self, email):
        now = self.clock()
        mailbox = email.casefold()
        challenge = secrets.token_urlsafe(24)
        code = f"{secrets.randbelow(1000000):06d}"
        with self.lock:
            self.pending = {key: item for key, item in self.pending.items() if item["expires"] > now}
            self.last_sent = {key: sent for key, sent in self.last_sent.items() if now - sent < 60}
            while self.sends and now - self.sends[0] >= 600:
                self.sends.popleft()
            if mailbox in self.last_sent or len(self.sends) >= 120:
                raise RequestError("429 Too Many Requests", "发送过于频繁，请稍后再试。")
            self.last_sent[mailbox] = now
            self.sends.append(now)
            for key, item in list(self.pending.items()):
                if item["email"].casefold() == mailbox:
                    del self.pending[key]
            self.pending[challenge] = {
                "email": email, "digest": self.digest(challenge, email, code),
                "expires": now + 600, "remaining": 5,
            }
        try:
            self.send_mail(email, code, challenge)
        except (OSError, smtplib.SMTPException):
            with self.lock:
                self.pending.pop(challenge, None)
            raise RequestError("503 Service Unavailable", "验证邮件暂时无法发送，请稍后再试。") from None
        return {"challengeId": challenge}

    def verify(self, email, challenge, code):
        error = RequestError("400 Bad Request", "验证码不正确或已失效，请确认后重试。")
        if not isinstance(challenge, str) or not re.fullmatch(r"[A-Za-z0-9_-]{32}", challenge):
            raise error
        if not isinstance(code, str) or not re.fullmatch(r"[0-9]{6}", code):
            raise error
        with self.lock:
            item = self.pending.get(challenge)
            if not item or item["email"] != email:
                raise error
            if item["expires"] <= self.clock():
                del self.pending[challenge]
                raise error
            if not hmac.compare_digest(item["digest"], self.digest(challenge, email, code)):
                item["remaining"] -= 1
                if item["remaining"] == 0:
                    del self.pending[challenge]
                raise error
            del self.pending[challenge]
        return {"verified": True, "email": email}


def normalize_email(value):
    if not isinstance(value, str) or len(value) > 254:
        raise RequestError("400 Bad Request", "请输入有效的邮箱地址。")
    local, at, domain = value.strip().rpartition("@")
    atom = r"[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+"
    hostname = r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
    if (not at or len(local) > 64
            or not re.fullmatch(rf"{atom}(?:\.{atom})*", local)
            or not re.fullmatch(rf"{hostname}(?:\.{hostname})+", domain)):
        raise RequestError("400 Bad Request", "请输入有效的邮箱地址。")
    return f"{local}@{domain.lower()}"


def make_application(verification):
    def application(environ, start_response):
        status = "200 OK"
        try:
            path = environ["PATH_INFO"]
            if environ["REQUEST_METHOD"] != "POST" or path not in ("/v1/email/request", "/v1/email/verify"):
                raise RequestError("404 Not Found", "接口不存在。")
            size = int(environ.get("CONTENT_LENGTH", "0") or 0)
            if not 1 <= size <= 4096:
                raise RequestError("400 Bad Request", "请求无效。")
            data = json.loads(environ["wsgi.input"].read(size))
            if not isinstance(data, dict):
                raise RequestError("400 Bad Request", "请求无效。")
            email = normalize_email(data.get("email"))
            if path == "/v1/email/request":
                result = verification.request(email)
            else:
                result = verification.verify(email, data.get("challengeId"), data.get("code"))
        except RequestError as error:
            status, result = error.status, {"message": str(error)}
        except (ValueError, UnicodeDecodeError):
            status, result = "400 Bad Request", {"message": "请求无效。"}
        body = json.dumps(result, ensure_ascii=False).encode()
        start_response(status, [
            ("Content-Type", "application/json; charset=utf-8"),
            ("Content-Length", str(len(body))),
            ("Cache-Control", "no-store"),
        ])
        return [body]

    return application


def create_application():
    host, user, password, sender = (os.environ[name] for name in
                                    ("SMTP_HOST", "SMTP_USER", "SMTP_PASSWORD", "SMTP_FROM"))
    port = int(os.environ.get("SMTP_PORT", "587"))
    context = ssl.create_default_context()

    def deliver(recipient, code, challenge):
        message = EmailMessage()
        message["From"], message["To"] = sender, recipient
        message["Subject"] = "随身待办注册验证码"
        message.set_content(f"你的随身待办注册验证码是 {code}，10 分钟内有效。")
        if port == 465:
            connection = smtplib.SMTP_SSL(host, port, timeout=6, context=context)
        else:
            connection = smtplib.SMTP(host, port, timeout=6)
        with connection as smtp:
            if port != 465:
                smtp.starttls(context=context)
            smtp.login(user, password)
            smtp.send_message(message)

    return make_application(Verification(deliver))


class QuietHandler(WSGIRequestHandler):
    def log_message(self, format, *args):
        pass


def main():
    parser = argparse.ArgumentParser(description="随身待办本地邮件验证测试服务")
    parser.add_argument("--test-outbox", type=Path, required=True)
    parser.add_argument("--ready-file", type=Path, required=True)
    args = parser.parse_args()
    args.test_outbox.mkdir(parents=True, exist_ok=True)

    def deliver(email, code, challenge):
        (args.test_outbox / f"{challenge}.json").write_text(
            json.dumps({"email": email, "code": code}), encoding="utf-8"
        )

    application = make_application(Verification(deliver))
    with make_server("127.0.0.1", 0, application, handler_class=QuietHandler) as server:
        args.ready_file.write_text(f"http://127.0.0.1:{server.server_port}", encoding="ascii")
        server.serve_forever()


if __name__ == "__main__":
    main()
