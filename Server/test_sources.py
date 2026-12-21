"""Offline coverage for converting partial Magpie responses into per-provider snapshots."""

import json
import tempfile
import unittest
from pathlib import Path
from typing import Any
from unittest.mock import Mock, patch

from quota import account_id, iso
from sources import (
    LocalOnly,
    account_list,
    apply_gemini_caps,
    forwarded,
    gemini,
    magpie,
    metadata,
)
from test_quota import report


class SourcesTest(unittest.TestCase):
    def setUp(self):
        self.limits: dict[str, dict[str, Any]] = {
            account_id(p, "sample"): {"enabled": True} for p in ("codex", "claude")
        }
        self.rows: list[dict[str, Any]] = [
            {
                "provider": p,
                "user": "sample",
                "plan": "pro",
                "readAt": iso(1800000000),
                "windows": [{"name": "7 days", "used": 15}],
            }
            for p in ("codex", "claude")
        ]

    def test_gateway_declines_redirects_with_urllib_arguments(self):
        self.assertIsNone(
            LocalOnly().redirect_request(
                req=None, fp=None, code=302, msg="Found", headers={}, newurl="https://other.example.org"
            )
        )

    def test_refresh_respects_selected_provider_threshold_and_account(self):
        now = 1800000000
        for meta in self.limits.values():
            meta["user"] = "sample"
        self.limits[account_id("claude", "ignored")] = {"enabled": False, "user": "ignored"}
        rules = {
            "source": {"providers": ["claude"], "id": "local", "key": "fixture"},
            "staleMinutes": 5,
        }
        rows = [dict(r, readAt=iso(now - 301)) for r in self.rows]
        with (
            patch("sources.metadata", return_value=self.limits),
            patch("sources.time.time", return_value=now),
            patch("sources.gateway", return_value=rows) as gw,
        ):
            magpie(rules)
            self.assertEqual(gw.call_args_list[1].args[1], {"user": "sample", "provider": "claude"})
            self.assertEqual(gw.call_count, 3)
            self.assertTrue(all(c.kwargs.get("key") == "fixture" for c in gw.call_args_list))

    def test_forwarded_refresh_only_uses_stale_enabled_accounts_under_the_prefix(self):
        now = 1800000000
        src = {"id": "office", "prefix": "studio", "providers": ["claude"]}
        base = dict(
            self.rows[1], provider="studio/claude", user="old@example.org", readAt=iso(now - 301)
        )
        rows = [
            base,
            dict(base, user="equal@example.org", readAt=iso(now - 300)),
            dict(base, user="off@example.org", on=False),
            dict(base, provider="claude"),
            dict(base, user="fresh@example.org", readAt=iso(now - 1)),
        ]

        def respond(source, endpoint, query, method):
            if endpoint == "refresh":
                self.assertEqual(method, "POST")
                self.assertEqual(query, {"user": "old@example.org", "provider": "studio/claude"})
                rows[0] = dict(base, readAt=iso(now))
            return rows

        with (
            patch("sources.remote_gateway", side_effect=respond) as http,
            patch(
                "sources.account_list",
                return_value={
                    account_id("claude", user): {"enabled": user != "off@example.org", "user": user}
                    for user in (
                        "old@example.org",
                        "equal@example.org",
                        "off@example.org",
                        "fresh@example.org",
                    )
                },
            ),
            patch("sources.time.time", return_value=now),
        ):
            value = forwarded(src, "gateway", {"staleMinutes": 5})
            self.assertEqual(http.call_count, 3)
            self.assertEqual(
                {x["email"]: x["read"] for x in value["claude"]},
                {"old@example.org": now, "equal@example.org": now - 300, "fresh@example.org": now - 1},
            )
            forwarded(src, "gateway", {"staleMinutes": 5})
            self.assertEqual(http.call_count, 4)

    def test_forwarded_uses_gateway_account_eligibility(self):
        now = 1800000000
        src = {"id": "office", "prefix": "studio", "providers": ["claude"]}
        base = dict(self.rows[1], provider="studio/claude", user="on@example.org", readAt=iso(now - 1))
        rows = [
            base,
            dict(base, user="off@example.org"),
            dict(base, user="paused@example.org"),
        ]
        states = {
            account_id("claude", "on@example.org"): {
                "enabled": True,
                "user": "on@example.org",
                "remark": "gigi",
            },
            account_id("claude", "off@example.org"): {"enabled": False, "user": "off@example.org"},
            account_id("claude", "paused@example.org"): {
                "enabled": False,
                "user": "paused@example.org",
            },
        }
        with (
            patch("sources.account_list", return_value=states),
            patch("sources.remote_gateway", return_value=rows) as http,
            patch("sources.time.time", return_value=now),
        ):
            result = forwarded(src, "gateway", {"staleMinutes": 5})
        self.assertEqual([a["email"] for a in result["claude"]], ["on@example.org"])
        self.assertEqual(result["claude"][0]["remark"], "gigi")
        self.assertEqual(http.call_count, 1)

    def test_gemini_mail_from_existing_login_status(self):
        b = {"id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.2}
        status = Mock(returncode=0, stdout=b"Signed in as Test <gemini+qa@example.org> (personal)")
        usage = Mock(returncode=0, stdout=json.dumps(report([b])).encode())
        with patch("sources.subprocess.run", side_effect=[status, usage]):
            row = gemini(
                {"gemini": {"plan": "ultra", "caps": {"7d": 10}, "weights": {"gemini/7d": 3}}}
            )[0]
        self.assertEqual(row["windows"]["7d"]["cap"], 100)
        self.assertEqual(row["windows"]["7d"]["weight"], 20)
        self.assertEqual(row.get("email"), "gemini+qa@example.org")
        self.assertNotIn("personal", json.dumps(row))

    def test_gemini_caps_use_pool_settings_without_an_account_default(self):
        b = {"id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.2}
        short = {"id": "gemini-5h", "window": "5h", "remaining_fraction": 1}
        status = Mock(returncode=0, stdout=b"Signed in as Test <gemini+qa@example.org> (personal)")
        usage = Mock(returncode=0, stdout=json.dumps(report([b, short])).encode())
        rules = {
            "gemini": {"plan": "ultra", "caps": {"7d": 10}, "weights": {"gemini/7d": 3}},
            "geminiCaps": {"5h": None, "7d": 60},
        }
        with patch("sources.subprocess.run", side_effect=[status, usage]):
            row = gemini(rules)[0]
        self.assertEqual(row["windows"]["7d"]["cap"], 60)
        self.assertEqual(row["windows"]["5h"]["cap"], 100)
        self.assertEqual(row["windows"]["7d"]["weight"], 20)
        self.assertEqual(row["windows"]["7d"]["used"], 80)

    def test_local_magpie_hides_paused_account_and_keeps_active_sibling(self):
        now = 1800000000
        active, paused = "active@example.org", "paused@example.org"
        limits = {
            account_id("claude", active): {"enabled": True, "user": active},
            account_id("claude", paused): {"enabled": False, "user": paused},
        }
        base = dict(self.rows[1], provider="claude", readAt=iso(now), plan="pro")
        rows = [dict(base, user=active), dict(base, user=paused)]
        with (
            patch("sources.metadata", return_value=limits),
            patch("sources.gateway", return_value=rows) as http,
            patch("sources.time.time", return_value=now),
        ):
            result = magpie({"staleMinutes": 5})
        self.assertEqual([a["email"] for a in result["claude"]], [active])
        self.assertEqual(http.call_count, 1)

    def test_gemini_caps_recompute_from_stored_measurement_without_a_new_read(self):
        read = 1800000000
        accounts = [
            {
                "id": "gemini-primary",
                "read": read,
                "windows": {
                    "7d": {"used": 30, "cap": 100, "weight": 20, "reset": read + 2000},
                    "5h": {"used": 24, "cap": 100, "weight": 20, "reset": read + 900},
                },
            }
        ]
        caps = {"5h": 60, "7d": None}
        apply_gemini_caps(accounts, caps)
        self.assertEqual(accounts[0]["read"], read)
        self.assertEqual(accounts[0]["windows"]["7d"]["used"], 30)
        self.assertEqual(accounts[0]["windows"]["5h"]["cap"], 60)
        self.assertEqual(accounts[0]["windows"]["7d"]["cap"], 100)
        self.assertEqual(accounts[0]["windows"]["5h"]["used"], 24)

    def test_account_list_reads_magpie_accounts_route(self):
        rows = [
            {
                "provider": "claude",
                "kind": "account",
                "user": "on@example.org",
                "on": True,
                "label": "gigi",
            },
            {
                "provider": "claude",
                "kind": "account",
                "user": "off@example.org",
                "on": False,
                "label": "off@example.org",
            },
            {
                "provider": "codex",
                "kind": "account",
                "user": "paused@example.org",
                "on": False,
                "label": "paused nick",
            },
            {
                "provider": "claude",
                "kind": "account",
                "user": "legacy@example.org",
                "on": True,
            },
            {"provider": "claude", "kind": "key", "user": "", "on": True, "id": "key-1"},
            {"provider": "commandcode-plan", "kind": "account", "user": "x", "on": True},
            {
                "provider": "opencode-go",
                "kind": "key",
                "id": "9353f53acc",
                "pin": "opencode-go/9353f53acc",
                "on": True,
                "label": "主账号密钥",
            },
        ]
        seen = {}

        def local(path, query, method="GET", *, key=None):
            seen.update(path=path, query=query, method=method, key=key)
            return rows

        with patch("sources._local_get", side_effect=local):
            states = account_list({"id": "local", "key": "fixture"})
        self.assertEqual(
            states,
            {
                account_id("claude", "on@example.org"): {
                    "enabled": True,
                    "user": "on@example.org",
                    "remark": "gigi",
                },
                account_id("claude", "off@example.org"): {
                    "enabled": False,
                    "user": "off@example.org",
                    "remark": None,
                },
                account_id("codex", "paused@example.org"): {
                    "enabled": False,
                    "user": "paused@example.org",
                    "remark": "paused nick",
                },
                account_id("claude", "legacy@example.org"): {
                    "enabled": True,
                    "user": "legacy@example.org",
                },
                account_id("opencode-go", "9353f53acc"): {
                    "enabled": True,
                    "user": "9353f53acc",
                    "remark": "主账号密钥",
                },
            },
        )
        self.assertEqual(
            seen, {"path": "/v1/magpie/accounts", "query": {}, "method": "GET", "key": "fixture"}
        )
        with patch("sources._local_get", side_effect=OSError("down")):
            self.assertIsNone(account_list({"id": "local"}))

    def test_metadata_uses_account_eligibility_and_magpie_caps(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp) / "magpie"
            folder.mkdir()
            user_on, user_off = "on@example.org", "off@example.org"
            (folder / "providers.json").write_text(
                json.dumps(
                    {
                        "providers": [
                            {
                                "id": "claude",
                                "accountCaps": {user_on: 80, user_off: 70},
                                "accountWindowCaps": {user_on: {"5 hours": 60}},
                            }
                        ]
                    }
                )
            )
            states = {
                account_id("claude", user_on): {"enabled": True, "user": user_on},
                account_id("claude", user_off): {"enabled": False, "user": user_off},
            }
            with (
                patch("sources.CONFIG", Path(tmp)),
                patch("sources.account_list", return_value=states),
            ):
                limits = metadata()
        on_id, off_id = account_id("claude", user_on), account_id("claude", user_off)
        self.assertEqual(limits[on_id]["enabled"], True)
        self.assertEqual(limits[on_id]["all"], 80)
        self.assertEqual(limits[on_id]["windows"], {"5 hours": 60})
        self.assertEqual(limits[on_id]["user"], user_on)
        self.assertEqual(limits[off_id]["enabled"], False)
        self.assertEqual(limits[off_id]["all"], 70)

    def test_metadata_keeps_membership_unknown_when_account_list_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp) / "magpie"
            folder.mkdir()
            (folder / "providers.json").write_text(json.dumps({"providers": []}))
            with (
                patch("sources.CONFIG", Path(tmp)),
                patch("sources.account_list", return_value=None),
                self.assertRaises(OSError),
            ):
                metadata()

    def test_opencode_go_provider_card_scopes_to_the_enabled_magpie_key(self):
        now = 1800000000
        uid = account_id("opencode-go", "9353f53acc")
        limits = {uid: {"enabled": True, "user": "9353f53acc", "remark": "主账号密钥"}}
        card = {
            "provider": "opencode-go",
            "kind": "plan",
            "readAt": iso(now),
            "windows": [
                {"name": "5 hours", "used": 0},
                {"name": "7 days", "used": 20, "resetsAt": iso(now + 3600)},
                {"name": "Month", "used": 40, "resetsAt": iso(now + 864000)},
            ],
        }
        with (
            patch("sources.metadata", return_value=limits),
            patch("sources.gateway", return_value=[card]),
            patch("sources.time.time", return_value=now),
        ):
            data = magpie({})
        self.assertEqual(len(data["opencode-go"]), 1)
        account = data["opencode-go"][0]
        self.assertEqual(account["remark"], "主账号密钥")
        self.assertEqual(account["plan"], "go")
        self.assertEqual(account["windows"]["month"]["used"], 40)
        self.assertEqual(account["windows"]["7d"]["used"], 20)

    def test_bad_card_does_not_suppress_healthy_provider(self):
        self.rows[0]["windows"] = None
        with (
            patch("sources.metadata", return_value=self.limits),
            patch("sources.gateway", return_value=self.rows),
        ):
            data = magpie({})
        self.assertNotIn("codex", data)
        self.assertEqual(data["opencode-go"], [])
        self.assertEqual(data["claude"][0]["windows"]["7d"]["used"], 15)

    def test_recent_cache_date_is_not_a_measurement(self):
        now = 1800000000
        cached = dict(self.rows[0], readAt=None, asOf=iso(now))
        self.limits[account_id("codex", "sample")]["user"] = "sample"
        with (
            patch("sources.time.time", return_value=now),
            patch("sources.metadata", return_value=self.limits),
            patch("sources.gateway", side_effect=[[cached], OSError()]) as gw,
        ):
            entry = magpie({})["codex"][0]
        self.assertEqual(gw.call_count, 2)
        self.assertEqual(gw.call_args.args[0], "refresh")
        self.assertIsNone(entry["read"])
        self.assertEqual(entry["windows"]["7d"]["used"], 15)

    def test_refresh_enabled_account_without_a_cached_card(self):
        self.limits[account_id("codex", "sample")]["user"] = "sample"
        self.limits[account_id("codex", "off")] = {"enabled": False, "user": "off"}
        with (
            patch("sources.time.time", return_value=1800000000),
            patch("sources.metadata", return_value=self.limits),
            patch("sources.gateway", side_effect=[self.rows[1:], None, self.rows]) as http,
        ):
            data = magpie({})
        self.assertIn("codex", data)
        self.assertEqual(http.call_count, 3)
        self.assertEqual(
            http.call_args_list[1].args, ("refresh", {"provider": "codex", "user": "sample"}, "POST")
        )
        self.assertNotIn("sample", str(data))

    def test_broken_record_is_ignored_without_losing_sibling_cards(self):
        with (
            patch("sources.metadata", return_value=self.limits),
            patch("sources.gateway", return_value=[None, *self.rows]),
        ):
            data = magpie({})
        self.assertEqual(set(data), {"codex", "claude", "opencode-go"})

    def test_missing_weekly_read_is_not_fresh_just_because_the_card_is_new(self):
        self.rows[0]["windows"][0]["used"] = None
        self.limits[account_id("codex", "sample")]["user"] = "sample"
        with (
            patch("sources.time.time", return_value=1800000000),
            patch("sources.metadata", return_value=self.limits),
            patch("sources.gateway", side_effect=[self.rows, None, self.rows]) as http,
        ):
            magpie({})
        self.assertEqual(http.call_count, 3)

    def test_all_overdue_accounts_are_served_in_one_pass_with_two_in_flight(self):
        import threading
        import time

        now = 1800000000
        fixture = [
            dict(self.rows[1], user=str(i), readAt=iso(now - age))
            for i, age in enumerate([2200, 2150, 2100, 2050, 2000, 1810, 1801, 1800, 30])
        ]
        limits = {
            account_id("claude", x["user"]): {"enabled": True, "user": x["user"]} for x in fixture
        }
        pending = []
        lock = threading.Lock()
        active = peak = 0

        def respond(endpoint, query, method="GET"):
            nonlocal active, peak
            if endpoint == "cards":
                return fixture
            with lock:
                active += 1
                peak = max(active, peak)
                pending.append(query["user"])
            time.sleep(0.01)
            with lock:
                active -= 1
            if query["user"] == "1":
                raise OSError()

        with (
            patch("sources.time.time", return_value=now),
            patch("sources.metadata", return_value=limits),
            patch("sources.gateway", side_effect=respond),
        ):
            magpie({})
        self.assertEqual(sorted(pending), list("0123456"))
        self.assertLessEqual(peak, 2)
