import json
import secrets
import tempfile
import threading
import time
import unittest
from http.client import HTTPConnection
from pathlib import Path
from unittest.mock import patch

import service
from quota import account_id, iso, parse_wallet
from service import Store, collect, merge, server


class ServiceTest(unittest.TestCase):
    def setUp(self):
        # Never discover a developer’s live profiles during offline tests.
        inventory = patch("service.discover", return_value=None)
        inventory.start()
        self.addCleanup(inventory.stop)
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.store = Store(Path(self.directory.name))
        self.api = server(self.store, 0)
        t = threading.Thread(target=self.api.serve_forever, kwargs={"poll_interval": 0.03}, daemon=True)
        t.start()
        self.addCleanup(self.api.server_close)
        self.addCleanup(self.api.shutdown)

    def req(self, path="/v1/summary", token=None, data=None, status=200):
        conn = HTTPConnection(*self.api.server_address, timeout=4)
        headers = {"Content-Type": "application/json"}
        if token:
            headers["Authorization"] = "Bearer " + token
        conn.request(
            "GET" if data is None else "POST", path, None if data is None else json.dumps(data), headers
        )
        res = conn.getresponse()
        body = res.read()
        conn.close()
        self.assertEqual(res.status, status, body[:120])
        self.assertIn("no-store", res.getheader("Cache-Control"))
        return json.loads(body)

    def test_profile_settings_and_collection(self):
        token = self.manager()
        now = 1800000000
        route = "agys:work"
        files = {route: "saved", "agys:zcopy": "saved", "agys:test": "unsafe"}
        users = {
            "native": "primary@example.org",
            route: "work@example.org",
            "agys:zcopy": "WORK@example.org",
        }
        measured = []

        def fetch(uid, deadline):
            measured.append(uid)
            return {k: {"used": 30, "reset": now + 5000} for k in ("5h", "7d")}

        def config():
            cfg = self.req("/v1/settings", token)
            self.assertNotIn("@", json.dumps(cfg))
            return {row["id"]: row for row in cfg["geminiAccounts"]}

        def change(uid, flag=True, limit=None, status=200, **edits):
            body = {
                "action": "geminiAccount",
                "id": uid,
                "enabled": flag,
                "plan": "pro",
                "caps": {"5h": limit, "7d": None},
                "revision": self.req("/v1/settings", token)["revision"],
            }
            self.req("/v1/settings", token, dict(body, **edits), status)

        def rows():
            return self.req("/v1/mac", token)["groups"]["local|agy-cli"]["accounts"]

        with (
            patch("service.time.time", side_effect=lambda: now),
            patch("service.discover", return_value=files) as discovery,
            patch("service.magpie", return_value={"claude": [], "codex": []}),
            patch("gemini_profiles.identity", side_effect=lambda uid, _: users[uid]),
            patch("gemini_profiles.usage", side_effect=fetch) as usage,
        ):
            collect(self.store)
            self.assertEqual(measured, ["native"])
            self.assertFalse(config()[route]["enabled"])
            self.assertEqual(config()["agys:test"]["state"], "unsafe")
            for data in (
                {"id": "agys:../x"},
                {"id": "agys:other"},
                {"caps": {"7d": None}},
                {"plan": "abc"},
                {"caps": {"7d": False, "5h": None}},
                {"enabled": 1},
            ):
                change(route, status=400, **data)
            change(route, revision="stale", status=409)
            change(route, limit=60)
            change("agys:zcopy")
            collect(self.store)
            self.assertEqual(measured, ["native", route])
            self.assertEqual(len(rows()), 2)
            self.assertEqual(len({r["id"] for r in rows()}), 2)
            self.assertEqual(config()["agys:zcopy"]["state"], "duplicate")
            self.assertEqual(config()[route]["caps"], {"5h": 60, "7d": None})
            self.assertEqual(rows()[1]["windows"]["5h"]["cap"], 60)
            self.assertEqual(rows()[1]["remark"], "work")
            self.assertNotIn("remark", rows()[0])
            gems = self.req("/v1/pools/gemini", token)["accounts"]
            self.assertEqual(sorted(a.get("remark") for a in gems if a.get("remark")), ["work"])
            self.assertNotIn("agys:", json.dumps(self.req(token=token)))
            self.assertNotIn("@", json.dumps(service.load(self.store.settings)))
            change("agys:zcopy", False)
            change(route, limit=80, plan="ultra-5x")
            before = rows()[1]["read"]
            collect(self.store)
            self.assertEqual(rows()[1]["windows"]["5h"]["weight"], 5)
            self.assertEqual(rows()[1]["read"], before)
            self.assertEqual(len(measured), 2)
            now += 1801
            usage.side_effect = lambda uid, deadline: (
                fetch(uid, deadline) if uid == "native" else (_ for _ in ()).throw(OSError())
            )
            collect(self.store)
            self.assertEqual([r["failed"] for r in rows()], [False, True])
            self.assertEqual(rows()[1]["read"], before)
            self.assertEqual(rows()[0]["read"], before + 1801)
            usage.reset_mock()
            now += 60
            collect(self.store)
            usage.assert_not_called()
            usage.side_effect = fetch
            discovery.return_value = None
            collect(self.store, True)
            self.assertEqual(config()[route]["state"], "unavailable")
            self.assertTrue(rows()[1]["failed"])
            discovery.return_value = files
            stale = self.req("/v1/settings", token)["revision"]
            users[route] = "new@example.org"
            collect(self.store, True)
            self.assertEqual(len(rows()), 1)
            self.assertEqual(config()[route]["state"], "changed")
            self.assertFalse(config()[route]["enabled"])
            self.assertEqual(config()[route]["caps"]["5h"], None)
            change(route, revision=stale, status=409)
            change(route)
            collect(self.store)
            self.assertEqual(rows()[1]["email"], users[route])
            self.assertEqual(rows()[1]["windows"]["5h"]["cap"], 100)
            del files[route]
            collect(self.store)
            self.assertEqual(len(rows()), 1)
            change("native", False)
            self.assertEqual(rows(), [])
            self.assertFalse(config()["native"]["enabled"])

    def test_token_connections(self):
        value = "aB-+_=" + secrets.token_urlsafe(32)
        self.store.server_token_hash = service.digest(value)
        post = {"token": value, "device": "Android"}
        self.req("/v1/pair", data={**post, "token": value.swapcase()}, status=401)
        self.req("/v1/pair", data={**post, "token": value.replace("-", "")}, status=401)
        self.req("/v1/pair", data={**post, "token": None}, status=401)
        first = self.req("/v1/pair", data=post)
        second = self.req("/v1/pair", data={"token": value})
        self.assertNotEqual(first["token"], second["token"])
        self.assertNotIn(value, self.store.auth.read_text())
        self.assertEqual(first["scopes"], ["summary", "detail", "wallet"])
        self.assertNotIn(value, json.dumps(first))
        self.req("/v1/mac", first["token"])
        self.req("/v1/pools/codex", second["token"])
        self.store.revoke(first["deviceId"])
        self.req(token=first["token"], status=401)
        self.req(token=second["token"])

    def test_management_is_opt_in_only_for_new_shared_logins(self):
        value = secrets.token_urlsafe(24)
        self.store.server_token_hash = service.digest(value)
        old = self.req("/v1/pair", data={"token": value})
        self.store.manage = True
        user = self.req("/v1/pair", data={"token": value})
        self.assertIn("manage", user["scopes"])
        self.req("/v1/settings", status=401)
        self.req("/v1/settings", old["token"], status=403)
        opts = self.req("/v1/settings", user["token"])
        self.assertEqual(opts["sources"][0]["id"], "local")
        self.assertEqual(opts["refresh"], {"staleMinutes": 30})
        self.assertTrue(opts["geminiEnabled"])
        self.assertNotIn("accounts", opts)
        self.store.manage = False
        self.req("/v1/settings", user["token"], status=403)

    def manager(self):
        value = secrets.token_urlsafe(32)
        self.store.server_token_hash = service.digest(value)
        self.store.manage = True
        return self.req("/v1/pair", data={"token": value})["token"]

    def test_account_email_is_only_in_authenticated_details(self):
        token = self.manager()
        now = int(time.time())
        email = "user+one@example.org"
        account = {"id": "claude-a004", "plan": "max", "read": now, "windows": {}, "email": email}
        other = {"id": "claude-a005", "plan": "pro", "read": now, "windows": {}}
        service.save(self.store.snapshot, {"claude": {"checked": now, "accounts": [account, other]}})
        for path in ("/v1/settings", "/v1/summary", "/v1/forecast", "/healthz"):
            self.assertNotIn(email, json.dumps(self.req(path, token)))
        rows = self.req("/v1/pools/claude", token)["accounts"]
        self.assertEqual(rows[0].get("email"), email)
        self.assertEqual(rows[0]["label"], email)
        self.assertEqual(rows[1]["label"], "账号 A005")
        self.assertEqual(
            self.req("/v1/mac", token)["groups"]["local|claude"]["accounts"][0]["email"], email
        )

    def test_wallet_access_and_ownership_across_clients(self):
        now = int(time.time())
        a = {"id": "first", "plan": "plus", "read": now, "windows": {}}
        b = dict(a, id="second")
        token = self.manager()
        limited = self.store.pair(self.store.invite(["summary", "detail"]), "Android")["token"]
        summary_only = self.store.pair(self.store.invite(["summary"]), "iPad")["token"]
        self.req("/v1/pools/codex", summary_only, status=403)

        paid = parse_wallet(
            {
                "balance": "12.50 Credits",
                "resets": {
                    "count": 3,
                    "each": [
                        {"id": "card-private", "until": iso(now + 7200)},
                        {"id": "card-private", "until": iso(now + 7200)},
                        {"id": "expired", "until": iso(now - 1)},
                    ],
                },
            }
        )
        free = parse_wallet({"balance": "0 credits", "resets": {"count": 0}})
        for i in range(2):
            a.update(free if i else paid)
            b.update(paid if i else free)
            service.save(self.store.snapshot, {"codex": {"checked": now, "accounts": [a, b]}})
            pool = self.req("/v1/pools/codex", token)
            mac = self.req("/v1/mac", token)["groups"]["local|codex"]["accounts"]
            self.assertEqual(pool["wallet"]["quantity"], 2)
            self.assertEqual(pool["wallet"]["credits"], 12.5)
            for j, item in enumerate(pool["accounts"]):
                wallet = item["wallet"]
                self.assertEqual(wallet["credits"], 12.5 if i == j else 0)
                self.assertEqual(wallet["credits"], mac[j]["credits"])
                dates = [
                    iso(t + 978307200) if t else None
                    for t in mac[j]["expiries"]
                    if t is None or t + 978307200 > now
                ]
                self.assertEqual(wallet["expiries"], dates)
                self.assertEqual(wallet["quantity"], len(dates))
            self.assertNotIn("card-private", json.dumps([pool, mac]))
            restricted = self.req("/v1/pools/codex", limited)
            self.assertIsNone(restricted["wallet"])
            self.assertNotIn("wallet", restricted["accounts"][0])
            for path in ("/v1/summary", "/v1/forecast", "/v1/mac"):
                result = self.req(path, limited if path == "/v1/mac" else token)
                self.assertNotIn("credits", json.dumps(result))
                self.assertNotIn("accountKey", json.dumps(result))

    def test_sources_are_shared_and_key_is_write_only(self):
        token = self.manager()
        first = self.req("/v1/settings", token)
        key = secrets.token_urlsafe(32)
        draft = {
            "id": "",
            "name": "Studio",
            "prefix": "office",
            "url": "https://studio.example.org",
            "enabled": True,
            "providers": ["claude"],
            "key": key,
        }

        def write(c, source, status=200):
            return self.req(
                "/v1/settings",
                token,
                {"action": "source", "revision": c["revision"], "source": source},
                status,
            )

        second = write(first, draft)
        self.assertNotIn(key, json.dumps(second))
        self.assertTrue(second["sources"][1]["hasKey"])
        self.assertEqual(self.req("/v1/settings", token), second)
        source = second["sources"][1]
        write(second, dict(source, url="https://another.example.org"), 400)
        write(second, dict(draft, providers=[]), 400)
        write(second, dict(draft, prefix="/"), 400)
        write(second, dict(draft, url="http://example.org"), 400)
        write(second, dict(draft, url="https://name@example.org"), 400)
        third = write(second, dict(source, name="工作室", enabled=False))
        self.assertEqual(self.store.config()["sources"][1]["key"], key)
        self.assertFalse(third["sources"][1]["enabled"])
        fourth = write(third, dict(third["sources"][1], clearKey=True))
        self.assertFalse(fourth["sources"][1]["hasKey"])
        self.assertNotIn(key, self.store.settings.read_text())
        erase = {"action": "remove", "revision": fourth["revision"], "id": "local"}
        self.req("/v1/settings", token, erase, 400)
        response = self.req("/v1/settings", token, dict(erase, id=source["id"]))
        self.assertEqual(response["sources"], first["sources"])

    def test_gateway_test_uses_draft_without_persisting_or_forwarding_data(self):
        token = self.manager()
        initial = self.req("/v1/settings", token)
        body = {"action": "test", "revision": initial["revision"], "source": initial["sources"][0]}
        with patch("sources.gateway", return_value=[{"user": "private", "provider": "claude"}]) as api:
            result = self.req("/v1/settings", token, body)
            self.assertEqual(result, initial)
            self.assertEqual(api.call_count, 1)
        with patch("sources.gateway", side_effect=OSError("sensitive")):
            result = self.req("/v1/settings", token, body, 422)
            self.assertNotIn("sensitive", str(result))
        self.assertFalse(self.store.settings.exists())

    def test_gemini_caps_are_shared_validated_and_round_trip(self):
        token = self.manager()
        initial = self.req("/v1/settings", token)
        self.assertEqual(initial["geminiCaps"], {"5h": None, "7d": None})
        caps = {"5h": 60, "7d": None}
        body = {
            "action": "geminiCaps",
            "revision": initial["revision"],
            "geminiCaps": caps,
        }
        for bad in [
            {"5h": 0, "7d": None},
            {"5h": -1, "7d": None},
            {"5h": 101, "7d": None},
            {"5h": 0.001, "7d": None},
            {"5h": 1.234, "7d": None},
            {"5h": True, "7d": None},
            {"5h": "80", "7d": None},
            {"5h": None, "7d": 101},
            {"5h": None, "7d": 0},
            {"5h": 60},
            {"5h": None, "7d": None, "extra": 1},
            {"5h": None, "7d": None, "account": 80},
            {"account": 80, "pools": caps},
        ]:
            self.req("/v1/settings", token, dict(body, geminiCaps=bad), 400)
        self.assertEqual(self.store.config()["geminiCaps"], initial["geminiCaps"])
        saved = self.req("/v1/settings", token, body)
        self.assertEqual(saved["geminiCaps"], caps)
        self.assertNotEqual(saved["revision"], initial["revision"])
        self.assertEqual(self.store.config()["geminiCaps"], saved["geminiCaps"])
        self.assertEqual(Store(self.store.path).config()["geminiCaps"], saved["geminiCaps"])
        cleared = self.req(
            "/v1/settings",
            token,
            {
                "action": "geminiCaps",
                "revision": saved["revision"],
                "geminiCaps": {"5h": None, "7d": 45.5},
            },
        )
        self.assertEqual(cleared["geminiCaps"], {"5h": None, "7d": 45.5})
        self.req("/v1/settings", token, body, 409)

    def test_legacy_gemini_account_caps_migrate_to_effective_window_caps(self):
        legacy = {"accounts": {"gemini-primary": {"account": 80, "pools": {"5h": 60, "7d": None}}}}
        self.assertEqual(service.preferences.normalize_gemini_caps(legacy), {"5h": 60, "7d": 80})
        self.assertEqual(
            service.preferences.normalize_gemini_caps({"5h": None, "7d": 45.5}),
            {"5h": None, "7d": 45.5},
        )

    def test_gemini_cap_edit_reinterprets_last_measurement_without_querying_agy(self):
        token = self.manager()
        now = 1800000000
        read = now - 60
        account = {
            "id": "gemini-primary",
            "email": "gemini+qa@example.org",
            "plan": "ultra",
            "read": read,
            "cached": False,
            "failed": False,
            "windows": {
                "7d": {"used": 30, "cap": 100, "weight": 20, "reset": now + 7000},
                "5h": {"used": 24, "cap": 100, "weight": 20, "reset": now + 900},
            },
            "excluded": [],
        }
        service.save(
            self.store.snapshot,
            {"gemini": {"checked": now, "accounts": [account]}},
        )
        config = self.req("/v1/settings", token)
        self.req(
            "/v1/settings",
            token,
            {
                "action": "geminiCaps",
                "revision": config["revision"],
                "geminiCaps": {"5h": 60, "7d": None},
            },
        )
        with (
            patch("service.time.time", return_value=now),
            patch("service.magpie", return_value={"claude": [], "codex": []}),
            patch("service.gemini", side_effect=AssertionError("caps edit queried agy")),
        ):
            collect(self.store)
        detail = self.req("/v1/pools/gemini", token)
        windows = {w["period"]: w for w in detail["accounts"][0]["windows"]}
        self.assertEqual(windows["7d"]["capPct"], 100)
        self.assertEqual(windows["7d"]["usedPct"], 30)
        self.assertEqual(windows["5h"]["capPct"], 60)
        self.assertEqual(windows["5h"]["usedPct"], 40)
        self.assertEqual(detail["accounts"][0]["observedAt"], iso(read))
        saved = service.load(self.store.snapshot)["gemini"]["accounts"][0]
        self.assertEqual(saved["read"], read)
        self.assertEqual(saved["windows"]["7d"]["used"], 30)
        self.assertEqual(saved["windows"]["5h"]["used"], 24)

    def test_successful_empty_provider_keeps_a_neutral_state(self):
        token = self.manager()
        config = self.store.config()
        config["geminiEnabled"] = False
        service.save(self.store.settings, config)
        with (
            patch("service.time.time", return_value=1800000000),
            patch("service.magpie", return_value={"claude": [], "codex": []}),
        ):
            collect(self.store)
        self.assertTrue(service.load(self.store.snapshot)["claude"]["empty"])
        pool = self.req(token=token)["pools"][0]
        self.assertEqual(pool["status"], "missing")
        self.assertEqual(pool["reason"], "没有启用的账号")
        self.assertFalse(pool["issues"][0]["actionRequired"])

    def test_failed_account_eligibility_keeps_previous_membership(self):
        token = self.manager()
        config = self.store.config()
        config["geminiEnabled"] = False
        service.save(self.store.settings, config)
        now = 1800000000
        ids = ["claude-on", "claude-off"]
        old = {
            "checked": now,
            "accounts": [
                {
                    "id": uid,
                    "read": now,
                    "plan": "pro",
                    "windows": {"7d": {"used": 10, "cap": 100, "weight": 1, "reset": now + 1000}},
                }
                for uid in ids
            ],
        }
        service.save(self.store.snapshot, {"claude": old})
        with (
            patch("service.time.time", return_value=now),
            patch("service.magpie", side_effect=OSError("gateway down")),
            patch("service.metadata", side_effect=OSError("account list down")),
        ):
            collect(self.store)
        result = service.load(self.store.snapshot)["claude"]
        self.assertEqual([a["id"] for a in result["accounts"]], ids)
        pools = self.req(token=token)["pools"]
        self.assertEqual(pools[0]["status"], "stale")
        self.assertEqual(len(self.req("/v1/pools/claude", token)["accounts"]), 2)

    def test_manual_stop_prunes_old_account_even_when_quota_refresh_fails(self):
        token = self.manager()
        config = self.store.config()
        config["geminiEnabled"] = False
        service.save(self.store.settings, config)
        now = 1800000000
        on_id, off_id = "claude-on", "claude-off"
        old = {
            "checked": now,
            "accounts": [
                {
                    "id": on_id,
                    "read": now,
                    "plan": "pro",
                    "windows": {"7d": {"used": 10, "cap": 100, "weight": 1, "reset": now + 1000}},
                },
                {
                    "id": off_id,
                    "read": now,
                    "plan": "pro",
                    "windows": {"7d": {"used": 20, "cap": 100, "weight": 1, "reset": now + 1000}},
                },
            ],
        }
        service.save(self.store.snapshot, {"claude": old})
        limits = {
            on_id: {"enabled": True},
            off_id: {"enabled": False},
        }
        with (
            patch("service.time.time", return_value=now),
            patch("service.magpie", side_effect=OSError("gateway down")),
            patch("service.metadata", return_value=limits),
        ):
            collect(self.store)
        result = service.load(self.store.snapshot)["claude"]
        self.assertEqual([a["id"] for a in result["accounts"]], [on_id])
        self.assertEqual(result["error"], "unavailable")
        pools = self.req(token=token)["pools"]
        self.assertEqual(
            [a["label"] for a in self.req("/v1/pools/claude", token)["accounts"]],
            ["账号 " + on_id[-4:].upper()],
        )
        self.assertEqual(pools[0]["status"], "stale")

    def test_magpie_owns_account_rules_even_for_legacy_settings(self):
        token = self.manager()
        now = int(time.time())
        account = {
            "id": "claude-a004",
            "plan": "max",
            "read": now,
            "windows": {"7d": {"cap": 80, "used": 40, "weight": 5, "reset": now + 600}},
        }
        service.save(self.store.snapshot, {"claude": {"checked": now, "accounts": [account]}})
        old = self.store.config()
        old["overrides"] = {account["id"]: {"enabled": False, "caps": {"7d": 60}, "weights": {"7d": 1}}}
        old["refresh"] = {
            "magpieMinutes": 10,
            "geminiMinutes": 30,
            "staleMinutes": 17,
            "geminiEnabled": False,
            "refreshStale": False,
        }
        old.pop("geminiEnabled", None)
        service.save(self.store.settings, old)
        cfg = self.req("/v1/settings", token)
        self.assertNotIn("accounts", cfg)
        self.assertEqual(cfg["refresh"], {"staleMinutes": 17})
        self.assertFalse(cfg["geminiEnabled"])
        self.assertEqual(self.req(token=token)["pools"][0]["usedPct"], 50)
        for action in ("account", "resetAccount"):
            self.req(
                "/v1/settings",
                token,
                {
                    "action": action,
                    "revision": cfg["revision"],
                    "id": account["id"],
                    "account": {"id": account["id"], "enabled": False},
                },
                400,
            )
        for invalid in (1, None, "false"):
            self.req(
                "/v1/settings",
                token,
                {"action": "gemini", "revision": cfg["revision"], "enabled": invalid},
                400,
            )
        cfg = self.req(
            "/v1/settings", token, {"action": "gemini", "revision": cfg["revision"], "enabled": True}
        )
        self.assertEqual(cfg["refresh"], {"staleMinutes": 17})
        self.assertTrue(cfg["geminiEnabled"])
        self.assertNotIn("overrides", service.load(self.store.settings))
        self.assertEqual(service.load(self.store.snapshot)["claude"]["accounts"][0], account)

    def test_collector_fans_in_by_origin_and_forgets_paused_measurements(self):
        token = self.manager()
        first = self.req("/v1/settings", token)
        other = {
            "id": "",
            "name": "Lab",
            "prefix": "team",
            "url": "https://studio.example.org",
            "enabled": True,
            "providers": ["claude"],
            "key": secrets.token_urlsafe(24),
        }
        s = self.req(
            "/v1/settings", token, {"action": "source", "revision": first["revision"], "source": other}
        )
        s = self.req(
            "/v1/settings",
            token,
            {
                "action": "gemini",
                "revision": s["revision"],
                "enabled": False,
            },
        )
        uid = service.digest("sample")
        now = int(time.time())
        sample = {
            "id": uid,
            "plan": "pro",
            "read": now,
            "windows": {"7d": {"cap": 100, "weight": 1, "used": 30, "reset": now + 7200}},
        }
        row = {
            "provider": "team/claude",
            "plan": "pro",
            "user": "sample@example.org",
            "readAt": service.iso(now),
            "windows": [{"name": "7 days", "used": 60, "resetsAt": service.iso(now + 7200)}],
        }
        with (
            patch("service.time.time", return_value=now),
            patch("service.magpie", return_value={"claude": [sample], "codex": []}),
            patch("service.gemini", return_value=[]) as agy,
            patch(
                "sources.account_list",
                return_value={
                    account_id("claude", "sample@example.org"): {
                        "enabled": True,
                        "user": "sample@example.org",
                    }
                },
            ),
            patch("sources.remote_gateway", return_value=[row, dict(row, provider="claude")]) as remote,
        ):
            collect(self.store)
            collect(self.store)
            self.assertEqual(remote.call_count, 1)
            agy.assert_not_called()
            snapshot = service.load(self.store.snapshot)
            self.assertEqual(snapshot["claude"]["checked"], now)
            self.assertEqual(snapshot["claude"]["next"], now + 60)
            self.assertNotIn(other["key"], json.dumps(snapshot))
            self.assertIn(
                row["user"], [r.get("email") for r in self.req("/v1/pools/claude", token)["accounts"]]
            )
            self.assertEqual(self.req(token=token)["pools"][0]["usedPct"], 45)
            current = self.req("/v1/settings", token)
            self.assertNotIn("accounts", current)
            self.assertFalse(current["geminiEnabled"])
            remote.side_effect = OSError()
            collect(self.store, True)
            self.assertEqual(self.req(token=token)["pools"][0]["status"], "stale")
            self.assertEqual(self.req(token=token)["pools"][0]["usedPct"], 45)
            paused = dict(s["sources"][1], enabled=False)
            self.req(
                "/v1/settings", token, {"action": "source", "revision": s["revision"], "source": paused}
            )
            self.assertEqual(self.req(token=token)["pools"][0]["usedPct"], 30)
            collect(self.store, True)
            self.assertEqual(remote.call_count, 2)

    def test_legacy_cache_date_cannot_hide_a_measurement(self):
        old = {"id": "sample", "read": 1800000000, "cached": True}
        fresh = {"id": "sample", "read": 1799999940, "cached": False}
        merged = merge([old], [fresh])[0]
        self.assertEqual(merged["read"], 1799999940)
        self.assertFalse(merged["cached"])

    def test_slow_card_read_does_not_skip_the_next_timer_tick(self):
        start = 1800000000
        now = start
        cfg = self.store.config()
        cfg["geminiEnabled"] = False
        service.save(self.store.settings, cfg)

        def slow_read(rules):
            nonlocal now
            now += 3
            return {"claude": [], "codex": []}

        with (
            patch("service.time.time", side_effect=lambda: now),
            patch("service.magpie", side_effect=slow_read) as mp,
        ):
            collect(self.store)
            collect(self.store)
            self.assertEqual(mp.call_count, 1)
            now = start + 60
            collect(self.store)
            self.assertEqual(mp.call_count, 2)

    def test_one_age_for_cached_magpie_and_direct_gemini(self):
        token = self.manager()
        start = 1800000000
        now = start
        config = self.store.config()
        config["refresh"] = {"staleMinutes": 5}
        service.save(self.store.settings, config)

        def sample(t):
            return {
                "id": "codex-13",
                "read": t,
                "plan": "pro",
                "windows": {"7d": {"used": 32, "reset": start + 50000, "cap": 100, "weight": 1}},
            }

        with (
            patch("service.time.time", side_effect=lambda: now),
            patch("service.magpie", return_value={"claude": [], "codex": [sample(start - 240)]}) as mp,
            patch("service.gemini", return_value=[sample(start)]) as gg,
        ):
            collect(self.store)
            self.assertEqual(mp.call_args.args[0]["staleMinutes"], 5)
            now += 60
            collect(self.store)
            self.assertEqual(mp.call_count, 2)
            self.assertEqual(gg.call_count, 1)
            self.assertEqual(self.req(token=token)["pools"][1]["status"], "ok")
            now += 1
            self.assertEqual(self.req(token=token)["pools"][1]["status"], "stale")
            now = start + 300
            collect(self.store)
            self.assertEqual(gg.call_count, 1)
            now += 1
            gg.return_value = [sample(now)]
            collect(self.store)
            self.assertEqual(gg.call_count, 2)
            cfg = self.req("/v1/settings", token)
            self.req(
                "/v1/settings",
                token,
                {"action": "refresh", "revision": cfg["revision"], "refresh": {"staleMinutes": 120}},
            )
            now += 2700
            collect(self.store)
            self.assertEqual(gg.call_count, 2)
            self.assertEqual(self.req(token=token)["pools"][1]["status"], "ok")
            cfg = self.req("/v1/settings", token)
            self.req(
                "/v1/settings",
                token,
                {"action": "refresh", "revision": cfg["revision"], "refresh": {"staleMinutes": 1}},
            )
            collect(self.store)
            self.assertEqual(gg.call_count, 3)

    def test_auth(self):
        self.req(status=401)
        self.req(token="wrong", status=401)
        code = self.store.invite(["summary"])
        post = {"device": "Android", "code": code}
        d = self.req("/v1/pair", data=post)
        token = d["token"]
        self.assertTrue(d["serviceId"])
        self.assertEqual(d["scopes"], ["summary"])
        self.req("/v1/pair", data=post, status=401)
        self.req("/v1/pools/codex", token, status=403)
        with patch("service.collect", side_effect=AssertionError("client triggered collection")):
            self.assertEqual(len(self.req(token=token)["pools"]), 4)
        self.assertNotIn(token, self.store.auth.read_text())
        self.assertNotIn(code, self.store.auth.read_text())
        self.store.revoke(self.store.devices()[0]["id"])
        self.req(token=token, status=401)

    def test_merge_preserves_known_remark_until_explicitly_cleared(self):
        base = {
            "id": "a",
            "read": 180,
            "windows": {"7d": {"used": 10, "reset": 7200}},
            "remark": "gigi",
        }
        fresh = dict(base, read=181, remark=None)
        self.assertIsNone(merge([base], [fresh])[0]["remark"])
        unknown = {k: v for k, v in base.items() if k != "remark"}
        unknown["read"] = 181
        self.assertEqual(merge([base], [unknown])[0]["remark"], "gigi")
        failed = dict(unknown, read=182, failed=True)
        self.assertEqual(merge([base], [failed])[0]["remark"], "gigi")

    def test_new_card_with_no_weekly_sample_preserves_the_last_measured_value(self):
        earlier = {"id": "sample", "read": 120, "windows": {"7d": {"used": 26, "reset": 7200}}}
        empty = dict(earlier, read=180, windows={"7d": {"used": None, "reset": 7200}})
        result = merge([earlier], [empty])[0]
        self.assertEqual(result["read"], 120)
        self.assertEqual(result["windows"]["7d"]["used"], 26)
        self.assertTrue(result["failed"])
        rollover = dict(earlier, read=180, windows={"7d": {"used": None, "since": 179}})
        self.assertEqual(merge([earlier], [rollover])[0]["read"], 180)
        unlimited = dict(earlier, read=180, windows={}, excluded=["7d"])
        self.assertEqual(merge([earlier], [unlimited])[0]["windows"], {})

    def test_recovery_is_independent_of_other_accounts_and_unknown_after_value(self):
        token = self.manager()
        now = int(time.time())

        def sample(uid, used, reset):
            return {
                "id": uid,
                "plan": "max",
                "read": now,
                "windows": {"7d": {"used": used, "reset": reset, "cap": 100, "weight": 5}},
            }

        for used, reset in [(100, now + 400), (80, now + 400), (60, None)]:
            rows = [sample("A001", 34, now + 200), sample("A002", used, reset)]
            service.save(self.store.snapshot, {"claude": {"checked": now, "accounts": rows}})
            first = self.req("/v1/forecast", token)["events"][0]
            self.assertEqual(first["recoveryPp"], 17)
            self.assertEqual(self.req(token=token)["pools"][0]["recoveryPp"], 17)
            if reset is None:
                self.assertIsNone(first["afterUsedPct"])

    def test_partial(self):
        token = self.req(
            "/v1/pair",
            data={"device": "iPad", "code": self.store.invite(["summary", "detail", "wallet"])},
        )["token"]
        ts = int(time.time())
        acc = {
            "id": "anon",
            "read": ts,
            "windows": {"7d": {"used": 50, "reset": ts + 3600, "cap": 100, "weight": 1}},
            "plan": "pro",
        }
        with (
            patch("service.magpie", return_value={"claude": [acc], "codex": [acc]}),
            patch("service.gemini", side_effect=PermissionError),
        ):
            collect(self.store, True)
        d = self.req(token=token)
        self.assertEqual([x["status"] for x in d["pools"]], ["ok", "ok", "auth", "missing"])
        self.assertEqual(self.req("/v1/pools/codex", token)["accounts"][0]["windows"][0]["usedPct"], 50)
        self.assertEqual(len(self.req("/v1/forecast", token)["events"]), 2)
        self.req("/v1/refresh", token, status=404)
        with patch("service.magpie", side_effect=OSError), patch("service.gemini", return_value=[acc]):
            collect(self.store, True)
        d = self.req(token=token)["pools"]
        self.assertEqual(d[0]["usedPct"], 50)
        self.assertEqual(d[0]["status"], "stale")
        self.assertEqual(d[2]["status"], "ok")
        self.assertEqual(d[0]["observedAt"], d[2]["observedAt"])
        self.assertIsNone(self.req("/v1/pools/claude", token)["wallet"])
