import io
import json
import secrets
import tempfile
import threading
import time
import unittest
from http.client import HTTPConnection
from pathlib import Path

from service import MAX_BODY, Handler, Store, digest, load, save, server


class WebTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.store = Store(Path(folder.name))
        self.api = server(self.store, 0)
        threading.Thread(target=self.api.serve_forever, args=(0.01,), daemon=True).start()
        self.addCleanup(self.api.server_close)
        self.addCleanup(self.api.shutdown)
        self.cookie = None

    def request(self, path, body=None, status=200, origin="https://quota.example"):
        h = {
            "Host": "quota.example",
            "X-QuotaPace": "web",
            "Origin": origin,
            "Content-Type": "application/json",
        }
        if self.cookie:
            h["Cookie"] = self.cookie
        c = HTTPConnection(*self.api.server_address, timeout=5)
        try:
            c.request(
                "POST" if body is not None else "GET",
                path,
                json.dumps(body) if body is not None else None,
                h,
            )
            res = c.getresponse()
            data = json.loads(res.read())
            self.assertEqual(res.status, status)
            self.assertIn("no-store", res.getheader("Cache-Control"))
            return data, res.getheader("Set-Cookie")
        finally:
            c.close()

    def test_origin_denial_discards_only_bounded_post_body(self):
        class Denied(Handler):
            def web_request(self):
                return False

            def send_json(self, code, body, **kwargs):
                return code, body

        for length, consumed in [(5, 5), (MAX_BODY + 1, 0), (-1, 0), ("bad", 0)]:
            request = object.__new__(Denied)
            request.path = "/web/pair"
            request.headers = {"Content-Length": str(length)}
            request.rfile = io.BytesIO(b"abcde")
            self.assertEqual(request.do_POST(), (403, {"error": "same_origin_required"}))
            self.assertEqual(request.rfile.tell(), consumed)
        self.assertEqual(self.store.devices(), [])

    def pair(self, scopes):
        post = {"code": self.store.invite(scopes), "device": "Web iPad"}
        self.request("/web/pair", post, 403, "https://other.example")
        result, cookie = self.request("/web/pair", post)
        self.assertNotIn("token", result)
        for field in ("__Host-qp=", "HttpOnly", "Secure", "SameSite=Strict", "Path=/", "Max-Age="):
            self.assertIn(field, cookie)
        self.cookie = cookie.split(";", 1)[0]
        return result["deviceId"]

    def test_profile_settings_with_discovery_and_device_binding(self):
        token = secrets.token_urlsafe(32)
        self.store.server_token_hash = digest(token)
        self.store.manage = True
        info, cookie = self.request("/web/pair", {"token": token})
        self.cookie = cookie.split(";", 1)[0]
        uid = "agys:work"
        save(self.store.snapshot, {"gemini": {"routes": {uid: {"state": "disabled"}}}})
        initial = self.request("/web/settings")[0]
        self.assertEqual(initial["geminiAccounts"][1]["id"], uid)
        body = {
            "action": "geminiAccount",
            "deviceId": info["deviceId"],
            "revision": initial["revision"],
            "id": uid,
            "enabled": True,
            "plan": "ultra-5x",
            "caps": {"5h": 60, "7d": None},
        }
        self.request("/web/settings", dict(body, deviceId="other"), 409)
        self.request("/web/settings", body, 403, "https://elsewhere.example")
        result = self.request("/web/settings", body)[0]
        self.assertEqual(result["geminiAccounts"][1]["caps"], body["caps"])
        self.assertTrue(result["geminiAccounts"][1]["enabled"])
        self.request("/web/settings", body, 409)
        self.assertEqual(self.request("/web/settings")[0], result)
        self.assertNotIn("binding", json.dumps(result))
        self.assertNotIn("approved", json.dumps(result))

    def test_shared_refresh_settings(self):
        token = secrets.token_urlsafe(32)
        self.store.server_token_hash = digest(token)
        self.store.manage = True
        info, cookie = self.request("/web/pair", {"token": token})
        self.cookie = cookie.split(";", 1)[0]
        initial = self.request("/web/settings")[0]
        body = {
            "action": "refresh",
            "deviceId": info["deviceId"],
            "revision": initial["revision"],
            "refresh": {"staleMinutes": 17},
        }
        self.request("/web/settings", body, 403, "https://elsewhere.example")
        self.request("/web/settings", dict(body, deviceId="another"), 409)
        for bad in [0, True, 1441, "30", 1.5]:
            self.request("/web/settings", dict(body, refresh={"staleMinutes": bad}), 400)
        result = self.request("/web/settings", body)[0]
        self.assertNotEqual(result["revision"], initial["revision"])
        self.assertEqual(result["refresh"], body["refresh"])
        self.request("/web/settings", body, 409)
        self.assertEqual(self.request("/web/settings")[0], result)
        self.assertEqual(Store(self.store.path).config()["refresh"], body["refresh"])
        self.assertEqual(self.store.settings.stat().st_mode & 0o777, 0o600)
        self.cookie = None
        self.request("/web/settings", body, 401)
        self.pair(["summary", "detail", "wallet"])
        self.request("/web/settings", body, 403)

    def test_scopes_and_disconnection(self):
        now = int(time.time())
        account = {
            "id": "account-A001",
            "plan": "pro",
            "read": now,
            "credits": 42,
            "quantity": 1,
            "expiries": [None],
            "windows": {"7d": {"used": 20, "weight": 2, "cap": 80, "reset": now + 300}},
        }
        save(self.store.snapshot, {"codex": {"checked": now, "accounts": [account]}})
        for scopes in [["summary", "detail"], ["summary", "detail", "wallet"]]:
            uid = self.pair(scopes)
            body, _ = self.request("/web/data")
            self.assertEqual(body["summary"]["pools"][1]["usedPct"], 25)
            self.assertEqual(body["forecast"]["generatedAt"], body["summary"]["generatedAt"])
            self.assertNotIn("account-A001", json.dumps(body))
            item = body["details"]["codex"]
            self.assertEqual(item["accounts"][0]["windows"][0]["capPct"], 80)
            if "wallet" in scopes:
                self.assertEqual(item["wallet"]["credits"], 42)
                self.assertEqual(
                    item["accounts"][0]["wallet"], {"credits": 42, "quantity": 1, "expiries": [None]}
                )
            else:
                self.assertIsNone(item["wallet"])
                self.assertNotIn("wallet", item["accounts"][0])
                self.assertNotIn("credits", json.dumps(body))
            self.request("/web/logout", {"deviceId": "old-tab"}, 409)
            self.request("/web/logout", {"deviceId": uid}, 403, "https://elsewhere.example")
            self.request("/web/data")
            _, cleared = self.request("/web/logout", {"deviceId": uid})
            self.assertIn("Max-Age=0", cleared)
            self.assertEqual(self.store.devices(), [])
            self.request("/web/data", status=401)

    def test_browser_expiry_and_native_device_independence(self):
        self.pair(["summary", "detail"])
        native = self.store.pair(self.store.invite(["summary"]), "Mac")
        auth = load(self.store.auth)
        for device in auth["devices"].values():
            if "webUntil" in device:
                device["webUntil"] = int(time.time()) - 1
        save(self.store.auth, auth)
        self.request("/web/data", status=401)
        self.assertEqual(self.store.permissions("Bearer " + native["token"]), {"summary"})
        self.assertEqual(self.store.devices()[0]["id"], native["deviceId"])
        self.assertEqual(len(self.store.devices()), 1)

    def test_token_sign_in(self):
        value = secrets.token_urlsafe(32)
        post = {"token": value}
        self.request("/web/pair", post, 401)
        self.store.server_token_hash = digest(value)
        self.request("/web/pair", post, 403, "https://other.example")
        self.assertFalse(self.store.devices())
        first, cookie = self.request("/web/pair", post)
        self.assertNotIn("token", first)
        self.assertNotIn(value, cookie)
        for flag in ("HttpOnly", "Secure", "SameSite=Strict"):
            self.assertIn(flag, cookie)
        self.cookie = cookie.split(";", 1)[0]
        mail = "test+web@example.org"
        save(
            self.store.snapshot,
            {
                "codex": {
                    "accounts": [{"id": "codex-AA00", "plan": "pro", "windows": {}, "email": mail}]
                }
            },
        )
        data, _ = self.request("/web/data")
        self.assertEqual(data["details"]["codex"]["accounts"][0].get("email"), mail)
        self.assertNotIn(mail, json.dumps(data["summary"]))
        self.assertIn("wallet", first["scopes"])
        self.assertEqual(len(data["details"]), 4)
        self.request("/web/logout", {"deviceId": first["deviceId"]})
        self.request("/web/data", status=401)
        second, _ = self.request("/web/pair", post)
        self.assertNotEqual(first["deviceId"], second["deviceId"])

    def test_token_login_cleans_expired_cookies(self):
        value = secrets.token_urlsafe(32)
        self.store.server_token_hash = digest(value)
        post = {"token": value}
        self.request("/web/pair", post)
        auth = load(self.store.auth)
        for device in auth["devices"].values():
            device["webUntil"] = 1
        save(self.store.auth, auth)
        self.request("/web/pair", post)
        self.assertEqual(len(load(self.store.auth)["devices"]), 1)

    def test_browser_session(self):
        self.request("/web/data", status=401)
        uid = self.pair(["summary"])
        result, _ = self.request("/web/data")
        self.assertEqual(result["deviceId"], uid)
        self.assertNotIn("token", result)
        self.assertEqual(len(result["summary"]["pools"]), 4)
        self.assertEqual(result["forecast"]["events"], [])
        self.assertEqual(result["details"], {})
        self.request("/v1/summary", status=401)
        self.assertTrue(self.store.revoke(uid))
        self.request("/web/data", status=401)
