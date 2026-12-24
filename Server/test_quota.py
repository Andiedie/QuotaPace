import json
import math
import unittest

from quota import (
    account_id,
    agy_windows,
    cards,
    display_remark,
    iso,
    plan_name,
    pool,
    timepoint,
    weight,
    window,
)

N = 1800000000


def report(buckets):
    return {
        "command": {
            "name": "usage",
            "data": {
                "groups": [
                    {
                        "name": "Claude and GPT models",
                        "buckets": [{"id": "3p-weekly", "window": "weekly", "remaining_fraction": 0}],
                    },
                    {"name": "Gemini Models", "buckets": buckets},
                ]
            },
        },
        "status": "SUCCESS",
    }


class TestSources(unittest.TestCase):
    def test_usage(self):
        w = agy_windows(
            report(
                [
                    {
                        "id": "gemini-weekly",
                        "window": "weekly",
                        "remaining_fraction": 0.25,
                        "reset_time": iso(N),
                    },
                    {"id": "gemini-5h", "window": "5h", "remainingFraction": 1},
                    {"id": "other", "disabled": True, "window": "5h", "remaining_fraction": 0},
                ]
            )
        )
        self.assertEqual(w, {"7d": {"used": 75.0, "reset": N}, "5h": {"used": 0.0, "reset": None}})
        self.assertIsNone(timepoint("1970-01-01T00:00:00Z"))
        self.assertIsNone(timepoint("2026-01-01T09:10:00"))
        # Gateways emit nanosecond fractions; keep them readable on Python 3.9.
        self.assertEqual(timepoint("2026-12-21T08:49:38.986924418+01:00"), 1797839378)

    def test_usage_failures(self):
        b = {"id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.2}
        for v in (None, True, "1", -1, 1.1, math.nan):
            with self.assertRaises(ValueError):
                agy_windows(report([dict(b, remaining_fraction=v)]))
        for d in [
            report([b, b]),
            report([]),
            {"status": "FAILURE"},
            dict(report([b]), status="FAILED"),
        ]:
            with self.assertRaises(ValueError):
                agy_windows(d)

    def test_cards(self):
        who = "a@example.invalid"
        w = {"name": "7 days", "used": 20, "resetsAt": iso(N + 200)}
        r = {
            "provider": "claude",
            "user": who,
            "plan": "team",
            "readAt": iso(N),
            "windows": [w, dict(w, name="7 days · Fable"), dict(w, name="5 hours", text="unknown")],
        }
        uid = account_id("claude", who)
        rules = {"accounts": {uid: {"plan": "team-premium", "weights": {"fable/7d": 3.125}}}}
        limits = {uid: {"all": 80, "windows": {"7 days": 70}, "enabled": True}}
        rows = cards("claude", [r, r, dict(r, user="skip")], limits, rules)
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0].get("email"), who)
        a = rows[0]["windows"]
        self.assertEqual(a["7d"]["cap"], 70)
        self.assertEqual(a["7d"]["weight"], 6.25)
        self.assertEqual(a["fable/7d"]["weight"], 3.125)
        self.assertEqual(a["fable/7d"]["cap"], 80)
        self.assertIsNone(a["5h"]["used"])
        limits[uid]["enabled"] = False
        self.assertEqual(cards("claude", [r], limits, rules), [])

    def test_unused_fable_borrows_weekly_reset(self):
        who = "fable@example.invalid"
        uid = account_id("claude", who)
        weekly = {"name": "7 days", "used": 10, "resetsAt": iso(N + 400)}
        base = {"provider": "claude", "user": who, "plan": "ultra", "readAt": iso(N)}
        limits = {uid: {"all": 100, "enabled": True}}

        def fable(rows):
            return cards("claude", [dict(base, windows=rows)], limits, {})[0]["windows"]["fable/7d"]

        got = fable([weekly, {"name": "7 days · Fable", "used": 0}])
        self.assertEqual(got["reset"], N + 400)
        self.assertEqual(got["used"], 0)
        self.assertIsNotNone(got["weight"])
        self.assertIsNone(fable([weekly, {"name": "7 days · Fable", "used": 3}])["reset"])
        self.assertIsNone(
            fable([{"name": "7 days", "used": 10}, {"name": "7 days · Fable", "used": 0}])["reset"]
        )

    def test_codex_team_plan_uses_plus_rate(self):
        self.assertEqual(plan_name("codex", "ChatGPT Team"), "team")
        self.assertEqual(weight("codex", "team", "7d"), 1)
        self.assertEqual(weight("codex", "team", "5h"), 1)
        self.assertIsNone(weight("codex", "unrecognized", "7d"))
        who = "team@example.invalid"
        uid = account_id("codex", who)
        row = {
            "provider": "codex",
            "user": who,
            "plan": "ChatGPT Team",
            "readAt": iso(N),
            "windows": [
                {"name": "5 hours", "used": 20, "resetsAt": iso(N + 1800)},
                {"name": "7 days", "used": 40, "resetsAt": iso(N + 3600)},
            ],
        }
        item = cards("codex", [row], {uid: {"enabled": True}}, {})[0]
        self.assertEqual(item["plan"], "team")
        self.assertEqual(item["windows"]["5h"]["weight"], 1)
        self.assertEqual(item["windows"]["7d"]["weight"], 1)

    def test_opencode_go_provider_card_uses_single_enabled_key_and_month_window(self):
        uid = account_id("opencode-go", "9353f53acc")
        row = {
            "provider": "opencode-go",
            "kind": "plan",
            "name": "OpenCode Go",
            "readAt": "2026-12-21T08:49:38.986924418+01:00",
            "windows": [
                {"name": "5 hours", "used": 0},
                {"name": "7 days", "used": 12.5, "resetsAt": iso(N + 7200)},
                {"name": "Month", "used": 37, "resetsAt": iso(N + 864000)},
            ],
        }
        limits = {uid: {"enabled": True, "user": "9353f53acc", "remark": "主账号密钥"}}
        item = cards("opencode-go", [row], limits, {})[0]
        self.assertEqual(item["id"], uid)
        self.assertEqual(item["plan"], "go")
        self.assertIsNone(item["email"])
        self.assertEqual(item["remark"], "主账号密钥")
        self.assertEqual(item["windows"]["5h"]["used"], 0)
        self.assertIsNone(item["windows"]["5h"]["reset"])
        self.assertEqual(item["windows"]["7d"]["used"], 12.5)
        self.assertEqual(item["windows"]["month"]["used"], 37)
        self.assertEqual(item["windows"]["month"]["weight"], 1)
        self.assertEqual(item["windows"]["month"]["cap"], 100)
        self.assertEqual(item["read"], 1797839378)
        self.assertEqual(cards("opencode-go", [row], {**limits, uid: {"enabled": False}}, {}), [])

    def test_opencode_go_without_a_unique_enabled_key_is_skipped(self):
        uid = account_id("opencode-go", "key-one")
        row = {"provider": "opencode-go", "windows": [{"name": "Month", "used": 0}]}
        self.assertEqual(cards("opencode-go", [row], {}, {}), [])
        both = {uid: {"enabled": True, "user": "key-one"}}
        other = account_id("opencode-go", "key-two")
        both[other] = {"enabled": True, "user": "key-two"}
        self.assertEqual(cards("opencode-go", [row], both, {}), [])

    def test_remarks_reject_derived_labels_and_keep_clean_user_names(self):
        user = "A+test@Example.org · Work"
        for derived in (
            "A+test@Example.org",
            "a+test@example.org",
            "a+test",
            "A+test@Example.org · Work",
            "   ",
            None,
            7,
        ):
            self.assertIsNone(display_remark(derived, user), derived)
        self.assertEqual(display_remark("  gigi   jiejie\n", user), "gigi jiejie")
        self.assertEqual(display_remark("w" * 150, user), "w" * 120)
        self.assertEqual(display_remark("备注名", user), "备注名")

    def test_cards_preserve_remark_absence_explicit_clear_and_value(self):
        who = "owner@example.org"
        uid = account_id("claude", who)
        row = {"provider": "claude", "user": who, "plan": "pro", "windows": []}
        base = {uid: {"enabled": True}}
        without = cards("claude", [row], base, {})[0]
        self.assertNotIn("remark", without)
        explicit = cards("claude", [row], {uid: {"enabled": True, "remark": None}}, {})[0]
        self.assertIn("remark", explicit)
        self.assertIsNone(explicit["remark"])
        named = cards("claude", [row], {uid: {"enabled": True, "remark": "gigi"}}, {})[0]
        self.assertEqual(named["remark"], "gigi")

    def test_only_mailbox_is_kept_from_a_decorated_identity(self):
        for value, expected in [
            ("A <a+test@example.org> (office)", "a+test@example.org"),
            ("not-an-email", None),
            ("invalid@@example.org", None),
        ]:
            row = {"user": value, "provider": "claude", "windows": [], "plan": "pro"}
            uid = account_id("claude", value)
            entry = cards("claude", [row], {uid: {"enabled": True}}, {})[0]
            self.assertEqual(entry.get("email"), expected)
            self.assertNotIn(value, json.dumps(entry))

    def test_magpie_tier_and_caps_override_old_user_rules(self):
        uid = account_id("claude", "work@example.org")
        row = {
            "user": "work@example.org",
            "provider": "claude",
            "plan": "max",
            "windows": [{"name": "7 days", "used": 45}],
        }
        meta = {uid: {"enabled": True, "all": 80}}
        rules = {
            "accounts": {uid: {"plan": "team-premium", "weights": {"7d": 23}, "not_applicable": ["7d"]}}
        }
        result = cards("claude", [row], meta, rules)[0]
        self.assertEqual(result["plan"], "max")
        self.assertEqual(result["windows"]["7d"]["weight"], 5)
        self.assertEqual(result["windows"]["7d"]["cap"], 80)
        row["plan"] = "team"
        result = cards("claude", [row], meta, rules)[0]
        self.assertEqual(result["plan"], "team-premium")
        self.assertEqual(result["windows"]["7d"]["weight"], 6.25)

    def test_rollover(self):
        w = window({"cap": 80, "weight": 5, "used": 30, "reset": N + 302400}, "7d", N)
        self.assertEqual(w["usedPct"], 37.5)
        self.assertEqual(w["expectedUsedPct"], 50)
        r = window({"cap": 100, "weight": 20, "used": 99, "reset": N}, "7d", N)
        self.assertEqual(r["usedPct"], 0)
        self.assertTrue(r["estimated"])
        self.assertEqual(r["resetAt"], iso(N + 604800))

    def test_forecast(self):
        items = [
            {"windows": {"7d": {"used": v, "cap": 100, "weight": 5, "reset": N + 60 * m}}}
            for v, m in [(94, 1232), (50, 7332)]
        ]
        p = pool(items, N)
        self.assertEqual(p["usedPct"], 72)
        self.assertEqual(round(p["paceUsedPp"]), 14)
        self.assertEqual(p["events"][0]["afterUsedPct"], 25)
        self.assertEqual(p["events"][0]["recoveryPp"], 47)
        self.assertAlmostEqual(p["events"][-1]["afterUsedPct"], 0)
        items[1]["windows"]["7d"].update(weight=10, cap=50, reset=N + 1232 * 60)
        p = pool(items, N)
        self.assertEqual(p["usedPct"], 97)
        self.assertEqual(len(p["events"]), 1)
        items[0]["windows"]["7d"]["weight"] = None
        self.assertIsNone(pool(items, N)["usedPct"])
        self.assertIsNone(pool(items + [{"windows": {}}], N)["usedPct"])
        self.assertIsNone(pool([], N)["usedPct"])
