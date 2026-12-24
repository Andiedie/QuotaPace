import json
import tempfile
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

from quota import iso, parse_wallet
from service import Store, collect
from views import detail, mac_snapshot, summary


class TestViews(unittest.TestCase):
    def setUp(self):
        self.now = 1800000000
        self.acc = {
            "read": self.now,
            "plan": "pro",
            "id": "a001",
            "quantity": 2,
            "credits": 10,
            "expiries": [self.now - 1, None],
            "windows": {"7d": {"used": 10, "cap": 50, "weight": 5, "reset": self.now + 1000}},
        }
        self.data = {"codex": {"accounts": [self.acc], "checked": self.now}}

    def test_unused_short_window_is_not_an_error(self):
        w = {"used": 0, "weight": 1, "cap": 80, "reset": None}
        self.acc["windows"]["5h"] = w

        def short():
            account = detail("codex", self.data, self.now, ["detail"])["accounts"][0]
            return next(x for x in account["windows"] if x["period"] == "5h")

        self.assertEqual(short().get("status"), "unused")
        self.assertEqual(short()["issues"], [])
        self.assertEqual(short()["usedPct"], 0)
        self.assertIsNone(short()["expectedUsedPct"])
        w["reset"] = self.now + 9000
        self.assertEqual(short()["status"], "ok")
        self.assertEqual(short()["expectedUsedPct"], 50)
        w["reset"] = self.now
        self.assertEqual(short()["status"], "estimated")
        w.update(used=10, reset=None)
        self.assertEqual(short()["issues"][0]["code"], "missing_reset_time")
        self.assertEqual(short()["issues"][0]["affects"], ["pace", "reset_forecast"])
        self.assertEqual(summary(self.data, self.now)["pools"][1]["status"], "ok")
        w.update(used=None)
        self.assertEqual(short()["status"], "missing")
        w.update(used=0)
        self.acc["failed"] = True
        self.assertNotEqual(short().get("status"), "unused")

    def test_unused_week_is_not_an_error(self):
        self.data["codex"]["accounts"][0]["windows"]["7d"].update(used=0, reset=None)
        row = summary(self.data, self.now)["pools"][1]
        self.assertEqual(row["status"], "ok")
        self.assertEqual(row["issues"], [])
        self.assertEqual(row["usedPct"], 0)
        self.assertIsNone(row["expectedUsedPct"])
        account = detail("codex", self.data, self.now, ["detail"])["accounts"][0]
        self.assertEqual(account["windows"][0]["status"], "unused")
        self.assertEqual(account["windows"][0]["issues"], [])

    def test_successfully_empty_provider_is_not_an_error(self):
        self.data["claude"] = {"accounts": [], "checked": self.now, "empty": True}
        result = summary(self.data, self.now)["pools"][0]
        self.assertEqual(result["status"], "missing")
        self.assertEqual(result["reason"], "没有启用的账号")
        self.assertEqual(
            result["issues"],
            [
                {
                    "code": "no_enabled_accounts",
                    "message": "没有启用的账号",
                    "affects": ["usage"],
                    "actionRequired": False,
                }
            ],
        )
        failed = summary(
            {**self.data, "claude": {"accounts": [], "empty": True, "error": "unavailable"}},
            self.now,
        )["pools"][0]
        self.assertEqual(failed["reason"], "没有启用的账号")
        self.assertEqual(failed["issues"][0]["code"], "no_enabled_accounts")
        del self.data["claude"]["empty"]
        old = summary(self.data, self.now)["pools"][0]
        self.assertEqual(old["issues"][0]["code"], "no_readings")

    def test_age_alone_is_not_a_failed_refresh(self):
        self.acc["read"] = self.now - 1801

        def status():
            return summary(self.data, self.now)["pools"][1]

        self.assertEqual(status()["status"], "stale")
        self.assertIsNone(status()["reason"])
        self.assertEqual(status()["issues"], [])
        self.acc["failed"] = True
        self.assertIn("刷新失败", status()["reason"])
        row = detail("codex", self.data, self.now, ["detail"])["accounts"][0]
        self.assertTrue(row["failed"])
        self.assertEqual(row["issues"][0]["code"], "refresh_failed")
        self.acc.update(failed=False, cached=True, read=None)
        self.assertIn("缓存", status()["reason"])
        self.data["codex"]["error"] = "unavailable"
        self.assertIn("上次", status()["reason"])
        self.assertEqual(
            mac_snapshot(self.data, self.now, [])["groups"]["local|codex"]["status"], "stale"
        )
        self.data["gemini"] = {"accounts": [], "error": "auth"}
        self.assertIn("agy", summary(self.data, self.now)["pools"][2]["reason"])
        self.assertTrue(summary(self.data, self.now)["pools"][2]["issues"][0]["actionRequired"])

    def test_separate_weekly_and_fable_issues(self):
        self.acc["windows"]["fable/7d"] = {"used": 30, "cap": 100, "weight": 2, "reset": None}
        data = {"claude": self.data["codex"]}
        d = detail("claude", data, self.now, ["detail"])
        self.assertEqual(d["status"], "ok")
        self.assertEqual(len(d["fable"].get("issues", [])), 1)
        self.assertEqual(d["fable"]["issues"][0]["window"], "fable/7d")
        self.acc["windows"]["7d"]["reset"] = None
        row = summary(data, self.now)["pools"][0]
        self.assertEqual(row["issues"][0]["code"], "missing_reset_time")
        self.assertIn("1 个账号", row["reason"])
        self.assertNotIn(self.acc["id"], json.dumps(row))

    def test_unused_fable_without_reset_does_not_report_missing_weight(self):
        rows = []
        for uid, used, reset in (("a", 0, None), ("b", 30, self.now + 1000)):
            rows.append(
                dict(
                    self.acc,
                    id=uid,
                    plan="ultra",
                    windows={
                        "7d": {"used": 10, "cap": 100, "weight": 10, "reset": self.now + 1000},
                        "fable/7d": {"used": used, "cap": 100, "weight": 5, "reset": reset},
                    },
                )
            )
        data = {"claude": {"accounts": rows, "checked": self.now}}
        fable = detail("claude", data, self.now, ["detail"])["fable"]
        self.assertEqual(fable["issues"], [])
        self.assertAlmostEqual(fable["usedPct"], 15)
        self.assertIsNone(fable["expectedUsedPct"])
        self.assertIsNone(fable["paceUsedPp"])
        rows[0]["windows"]["fable/7d"]["weight"] = None
        fable = detail("claude", data, self.now, ["detail"])["fable"]
        self.assertEqual(fable["issues"][0]["code"], "missing_weight")

    def test_unused_week_without_reset_does_not_report_missing_weight(self):
        self.data["codex"]["accounts"].append(
            dict(
                self.acc,
                id="a002",
                windows={"7d": {"used": 0, "cap": 50, "weight": 5, "reset": None}},
            )
        )
        row = summary(self.data, self.now)["pools"][1]
        self.assertEqual(row["issues"], [])
        self.assertAlmostEqual(row["usedPct"], 10)
        self.assertIsNone(row["expectedUsedPct"])

    def test_unused_fable_borrows_weekly_cycle(self):
        from quota import account_id, cards

        who = "fable@example.invalid"
        uid = account_id("claude", who)
        row = {
            "provider": "claude",
            "user": who,
            "plan": "ultra",
            "readAt": iso(self.now),
            "windows": [
                {"name": "7 days", "used": 10, "resetsAt": iso(self.now + 1000)},
                {"name": "7 days · Fable", "used": 0},
            ],
        }
        accounts = cards("claude", [row], {uid: {"all": 100, "enabled": True}}, {})
        data = {"claude": {"accounts": accounts, "checked": self.now}}
        result = detail("claude", data, self.now, ["detail"])
        fable = result["fable"]
        expected = 100 - 1000 * 100 / (7 * 24 * 3600)
        self.assertEqual(fable["issues"], [])
        self.assertAlmostEqual(fable["usedPct"], 0)
        self.assertAlmostEqual(fable["expectedUsedPct"], expected)
        self.assertAlmostEqual(fable["paceUsedPp"], -expected)
        window = next(w for w in result["accounts"][0]["windows"] if w["period"] == "fable/7d")
        self.assertEqual(window["status"], "ok")
        self.assertEqual(window["resetAt"], iso(self.now + 1000))
        self.assertAlmostEqual(window["effectiveExpectedUsedPct"], expected)

    def test_first_poll_is_not_a_failure(self):
        self.data["codex"]["error"] = "pending"
        s = summary(self.data, self.now)["pools"][1]
        self.assertNotIn("失败", s["reason"] or "")
        self.assertEqual(s["issues"][0]["code"], "pending")

    def test_fable_reset_schedule_is_independent_of_weekly_forecast(self):
        from views import forecast

        rows = []
        for i, used in enumerate((34, 100)):
            slots = {
                "7d": {"used": 60, "cap": 100, "weight": 1, "reset": self.now + 600},
                "fable/7d": {"used": used, "cap": 100, "weight": 1, "reset": self.now + 1800 * (i + 1)},
            }
            rows.append(dict(self.acc, id=str(i), windows=slots))
        data = {"claude": {"accounts": rows, "checked": self.now}}
        fable = detail("claude", data, self.now, ["detail"])["fable"]
        self.assertIn("events", fable)
        self.assertEqual(
            [e["at"] for e in fable["events"]], [iso(self.now + t) for t in (600, 1800, 3600)]
        )
        self.assertEqual(len(fable["events"]), 3)
        self.assertAlmostEqual(fable["events"][0]["recoveryPp"], 10.011494252873561)
        self.assertEqual([round(e["recoveryPp"], 6) for e in fable["events"][1:]], [17, 50])
        self.assertEqual(fable["events"][0]["at"], iso(self.now + 600))
        self.assertEqual(fable["events"][0]["recoveryPp"], fable["recoveryPp"])
        events = forecast(data, self.now)["events"]
        self.assertEqual([e["at"] for e in events], [iso(self.now + 600)])
        self.assertNotIn("events", summary(data, self.now)["pools"][0])

    def test_remarks_only_appear_in_authorized_account_details(self):
        self.acc["remark"] = "gigi"
        d = detail("codex", self.data, self.now, ["detail"])["accounts"][0]
        self.assertEqual(d["remark"], "gigi")
        m = mac_snapshot(self.data, self.now, ["detail"])["groups"]["local|codex"]["accounts"][0]
        self.assertEqual(m["remark"], "gigi")
        self.assertNotIn("remark", json.dumps(summary(self.data, self.now)))
        from views import forecast

        self.assertNotIn("remark", json.dumps(forecast(self.data, self.now)))
        self.acc["remark"] = None
        self.assertNotIn("remark", detail("codex", self.data, self.now, ["detail"])["accounts"][0])
        self.assertNotIn(
            "remark",
            mac_snapshot(self.data, self.now, ["detail"])["groups"]["local|codex"]["accounts"][0],
        )

    def test_mac_schema_and_wallet(self):
        out = mac_snapshot(self.data, self.now, ["detail"])
        a = out["groups"]["local|codex"]["accounts"][0]
        self.assertEqual(a["read"], self.now - 978307200)
        self.assertNotIn("quantity", a)
        self.assertEqual(a["expiries"], [])
        self.assertIsNone(detail("codex", self.data, self.now, ["detail"])["wallet"])
        self.assertEqual(detail("codex", self.data, self.now, ["wallet"])["wallet"]["expiries"], [None])
        s = summary(self.data, self.now)["pools"]
        self.assertEqual(s[1]["usedPct"], 20)
        self.assertNotIn("credits", json.dumps(s))
        self.assertEqual(s[1]["observedAt"], iso(self.now))
        self.assertEqual(s[2]["status"], "missing")
        self.assertEqual(summary(self.data, self.now + 1200)["pools"][1]["status"], "estimated")
        self.assertEqual(summary(self.data, self.now + 7200)["pools"][1]["status"], "stale")

    def test_wallet_swaps_with_its_account_even_for_identical_mailboxes(self):
        scopes = ["detail", "wallet"]
        stamp = self.now + 3600
        full = {"credits": 12.5, "quantity": 2, "expiries": [None, stamp]}
        zero = {"credits": 0, "quantity": 0, "expiries": []}
        a = dict(self.acc, email="same@example.org", **full)
        b = dict(self.acc, id="b002", email=a["email"], **zero)
        rows = [a, b]
        data = {"codex": {"accounts": rows}}
        before = detail("codex", data, self.now, scopes)
        a.update(zero)
        b.update(full)
        after = detail("codex", data, self.now, scopes)
        self.assertEqual(before["wallet"], after["wallet"])
        self.assertNotEqual(before["accounts"], after["accounts"])
        first, second = before["accounts"]
        self.assertNotEqual(first["accountKey"], second["accountKey"])
        self.assertNotEqual(a["id"], first["accountKey"])
        self.assertEqual(first["wallet"], dict(full, expiries=[iso(stamp), None]))
        self.assertEqual(second["wallet"], zero)
        for i, original in enumerate(before["accounts"]):
            self.assertEqual(after["accounts"][i]["accountKey"], original["accountKey"])
            self.assertEqual(after["accounts"][1 - i]["wallet"], original["wallet"])
        rows.reverse()
        reordered = detail("codex", data, self.now, scopes)
        self.assertEqual(reordered["accounts"], after["accounts"][::-1])
        self.assertEqual(b["expiries"], [None, stamp])

    def test_usable_cards_and_known_subtotals(self):
        scopes = ["detail", "wallet"]
        empty = {"id": "blank", "plan": "plus", "windows": {}}
        zero = dict(empty, id="zero", quantity=0, credits=0)
        due = dict(self.acc, quantity=3, expiries=[self.now, self.now - 1, None])

        def result(*accounts):
            return detail("codex", {"codex": {"accounts": accounts}}, self.now, scopes)

        d = result(empty, zero, due)
        self.assertEqual(d["accounts"][2]["wallet"], {"credits": 10, "quantity": 1, "expiries": [None]})
        self.assertEqual(
            d["wallet"],
            {
                "credits": 10,
                "quantity": 1,
                "expiries": [None],
                "partial": True,
                "creditsPartial": True,
                "cardsPartial": True,
            },
        )
        self.assertIsNone(result(empty)["wallet"]["quantity"])
        self.assertIsNone(result(empty)["wallet"]["credits"])
        self.assertEqual(result(empty, zero)["wallet"]["quantity"], 0)
        self.assertEqual(result(empty, zero)["wallet"]["credits"], 0)
        self.assertFalse(result(zero)["wallet"]["partial"])
        self.assertTrue(result()["wallet"]["partial"])
        only_cards = result(dict(empty, quantity=2))["wallet"]
        self.assertEqual(only_cards["expiries"], [None, None])
        self.assertTrue(only_cards["creditsPartial"])
        self.assertFalse(only_cards["cardsPartial"])
        self.assertFalse(result(dict(empty, credits=0))["wallet"]["creditsPartial"])

    def test_wallet_snapshot_dates_agree_across_wire_formats(self):
        scopes = ["detail", "wallet"]
        future = self.now + 300
        for source, expected in [
            ({"quantity": 2}, [None, None]),
            ({"quantity": 1, "expiries": [future, future]}, [future]),
            ({"quantity": 2, "expiries": None}, [None, None]),
            ({"quantity": 4, "expiries": ["bad", future, 10**30, False]}, [future, None, None, None]),
            ({"quantity": None, "expiries": [future]}, []),
        ]:
            with self.subTest(source=source):
                row = dict(source, id="legacy", plan="plus", windows={})
                data = {"codex": {"accounts": [row]}}
                d = detail("codex", data, self.now, scopes)
                w = d["accounts"][0]["wallet"]
                m = mac_snapshot(data, self.now, scopes)["groups"]["local|codex"]["accounts"][0]
                self.assertEqual(w["expiries"], [iso(t) for t in expected])
                self.assertEqual(m["expiries"], [t - 978307200 if t else None for t in expected])
                self.assertEqual(w["quantity"], source["quantity"])
                self.assertEqual(d["wallet"]["expiries"], w["expiries"])

    def test_bad_card_metadata_does_not_drop_the_balance(self):
        for resets in ["unavailable", {"each": 1}, {"each": [None, {"id": []}], "count": 2}]:
            with self.subTest(resets=resets):
                result = parse_wallet({"balance": "12.50 Credits", "resets": resets})
                self.assertEqual(result["credits"], 12.5)
                if isinstance(resets, dict) and resets.get("count"):
                    self.assertEqual(result["expiries"], [None, None])
                else:
                    self.assertNotIn("quantity", result)

    def test_bad_balance_cannot_break_other_wallet_fields(self):
        for malformed in [", credits", "1,23 credits", "9" * 400 + " credits"]:
            with self.subTest(kind=malformed[:8]):
                wallet = parse_wallet({"balance": malformed, "resets": {"count": 0}})
                self.assertNotIn("credits", wallet)
                self.assertEqual(wallet["quantity"], 0)
        self.assertEqual(parse_wallet({"balance": "1,023.50 Credits"})["credits"], 1023.5)

    def test_shared_fable(self):
        self.acc["windows"]["fable/7d"] = {"used": 10, "cap": 100, "weight": 5, "reset": self.now + 1}
        result = detail("claude", {"claude": self.data["codex"]}, self.now, [])
        self.assertAlmostEqual(result["usableFablePct"], 80)
        self.assertAlmostEqual(result["fable"]["usedPct"], 20)
        metrics = result["accounts"][0]["windows"][-1]
        self.assertAlmostEqual(metrics["effectiveUsedPct"], 20)
        self.assertAlmostEqual(metrics["effectiveRemainingPct"], 80)

    def test_effective_fable_uses_each_accounts_weekly_headroom(self):
        def account(uid, fable_used, weekly_used):
            return {
                "id": uid,
                "plan": "ultra",
                "read": self.now,
                "windows": {
                    "7d": {"used": weekly_used, "cap": 100, "weight": 10, "reset": self.now + 3600},
                    "fable/7d": {
                        "used": fable_used,
                        "cap": 100,
                        "weight": 5,
                        "reset": self.now + 3600,
                    },
                },
            }

        data = {
            "claude": {
                "accounts": [
                    account("a", 25, 80),
                    account("b", 100, 100),
                ],
                "checked": self.now,
            }
        }
        result = detail("claude", data, self.now, ["detail"])
        # a: used 125, usable min(375, 200)=200 -> effective 325
        # b: used 500, usable 0 -> effective 500; total used 625, effective 825
        self.assertAlmostEqual(result["fable"]["usedPct"], 625 / 825 * 100)
        self.assertAlmostEqual(result["usableFablePct"], 200 / 825 * 100)
        first = next(w for w in result["accounts"][0]["windows"] if w["period"] == "fable/7d")
        self.assertAlmostEqual(first["effectiveUsedPct"], 125 / 325 * 100)
        self.assertAlmostEqual(first["effectiveRemainingPct"], 200 / 325 * 100)
        second = next(w for w in result["accounts"][1]["windows"] if w["period"] == "fable/7d")
        self.assertAlmostEqual(second["effectiveUsedPct"], 100)
        self.assertAlmostEqual(second["effectiveRemainingPct"], 0)

    def test_invite_is_atomic_and_expires(self):
        with tempfile.TemporaryDirectory() as folder:
            s = Store(Path(folder))
            code = s.invite(["summary"])
            with ThreadPoolExecutor(4) as threads:
                results = list(threads.map(lambda _: s.pair(code, "Android"), range(4)))
            self.assertEqual(sum(bool(x) for x in results), 1)
            other = s.invite(["summary"])
            with patch("service.time.time", return_value=time.time() + 601):
                self.assertIsNone(s.pair(other, "Android"))

    def test_duplicate_sync(self):
        with tempfile.TemporaryDirectory() as folder:
            s = Store(Path(folder))
            with (
                patch("service.magpie", return_value={"claude": [], "codex": [self.acc]}) as mp,
                patch("service.discover", return_value=None),
                patch("service.gemini", return_value=[self.acc]) as gg,
            ):
                collect(s)
                collect(s)
                self.assertEqual((mp.call_count, gg.call_count), (1, 1))
                mp.return_value = {"claude": [], "codex": [dict(self.acc, read=self.now - 200)]}
                result = collect(s, True)
                self.assertEqual(result["codex"]["accounts"][0]["read"], self.now)
