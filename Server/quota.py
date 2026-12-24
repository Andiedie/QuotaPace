"""QuotaPace calculations, using Unix seconds internally and percentages in [0,100]."""

import hashlib
import math
import re
from collections import defaultdict
from datetime import datetime, timezone
from typing import Any

WEEK = 604800
MONTH = 30 * 86400
PERIODS = {"5h": 18000, "7d": WEEK, "fable/7d": WEEK, "month": MONTH}
LABELS = {
    "claude": "Claude",
    "codex": "Codex",
    "gemini": "Gemini",
    "opencode-go": "OpenCode Go",
}
GEMINI_ACCOUNT = "gemini-primary"
WEIGHTS = {
    "claude": {"pro": 1, "max": 5, "ultra": 10, "team-premium": 6.25},
    "fable": {"max": 2.5, "ultra": 5, "team-premium": 3.125},
    "codex": {"plus": 1, "team": 1, "pro-100": 10, "pro-200": 20, "pro-500": 50},
    "gemini": {"pro": 1, "ultra": 20, "ultra-5x": 5, "ultra-20x": 20},
}


def iso(t):
    if t is None:
        return None
    return datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def timepoint(value):
    if not isinstance(value, str):
        return None
    text = value.replace("Z", "+00:00")
    # Python 3.9 accepts at most microsecond precision; current gateways emit nanoseconds.
    head, point, fraction = text.partition(".")
    if point and fraction:
        digits = ""
        rest = fraction
        for ch in fraction:
            if ch.isdigit():
                digits += ch
                rest = rest[1:]
            else:
                rest = fraction[len(digits) :]
                break
        if len(digits) > 6:
            text = head + "." + digits[:6] + rest
    try:
        d = datetime.fromisoformat(text)
        return int(d.timestamp()) if d.tzinfo and d.timestamp() > 0 else None
    except (ValueError, OSError, OverflowError):
        return None


def number(v):
    return type(v) in (int, float) and math.isfinite(v) and v >= 0


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


def account_id(provider, user):
    return provider + "-" + digest(provider + "\0" + user.strip().lower())[:24]


def display_email(value):
    """Keep only the mailbox, never a workspace label or an entire CLI response."""
    if not isinstance(value, str):
        return None
    match = re.search(
        r"(?<![\w.+@-])[\w.!#$%&'*+/=?^`{|}~-]{1,64}@[\w-]+(?:\.[\w-]+)+(?![\w@-])", value[:4096]
    )
    return match.group() if match and len(match.group()) <= 254 else None


def display_remark(value, user=None):
    """Keep a user-set Magpie remark, rejecting labels derived from the account identity."""
    if not isinstance(value, str):
        return None
    printable = "".join(ch if ch.isprintable() else " " for ch in value[:4096])
    text = " ".join(printable.split())
    if not text:
        return None
    if isinstance(user, str):
        identity = user.strip().casefold()
        candidates = {identity}
        email = display_email(user)
        if email:
            address = email.casefold()
            candidates.update({address, address.split("@", 1)[0]})
        if text.casefold() in candidates:
            return None
    return text[:120].rstrip()


def agy_windows(report):
    command = report.get("command") or {}
    if report.get("status") != "SUCCESS" or command.get("name") != "usage":
        raise ValueError("usage failed")
    output = {}
    for group in command["data"]["groups"]:
        name = group.get("name") or group.get("display_name") or group.get("displayName") or ""
        if name.lower().strip() not in ("gemini", "gemini models"):
            continue
        for b in group["buckets"]:
            if b.get("disabled") or not (b.get("id") or b.get("bucketId") or b.get("bucket_id")):
                continue
            k = {"weekly": "7d", "7d": "7d", "5h": "5h"}.get(b.get("window"))
            if not k:
                continue
            r = b.get("remaining") or {}
            frac = b.get("remaining_fraction", b.get("remainingFraction", r.get("remainingFraction")))
            if frac is None and r.get("case") == "remainingFraction":
                frac = r.get("value")
            if frac is None or k in output or not number(frac) or frac > 1:
                raise ValueError("invalid or duplicated Gemini measurement")
            output[k] = {
                "used": round((1 - frac) * 100, 6),
                "reset": timepoint(b.get("reset_time") or b.get("resetTime")),
            }
    if not output:
        raise ValueError("no Gemini measurement")
    return output


def plan_name(provider, raw):
    name = re.sub("[ _]+", "-", raw.strip().lower()).replace("×", "x")
    if provider == "codex":
        name = re.sub("^pro(100|200|500)$", r"pro-\1", name.removeprefix("chatgpt-").replace("$", ""))
        name = {"prolite": "pro-100", "pro": "pro-200", "promax": "pro-500"}.get(name, name)
    elif provider == "claude":
        name = {
            "max-5x": "max",
            "max5": "max",
            "max-20x": "ultra",
            "max20": "ultra",
            "team-premium-seat": "team-premium",
            "team-standard-seat": "team-standard",
        }.get(name, name)
    return name if re.fullmatch("[a-z0-9-]{1,40}", name) else "unknown"


def weight(provider, plan, key):
    if provider == "opencode-go":
        return 1
    return WEIGHTS["fable" if key == "fable/7d" else provider].get(plan)


def gemini_cap(caps, key):
    """Resolve Gemini's optional cap for one window; blank means 100."""
    if isinstance(caps, dict):
        cap = caps.get(key)
        if number(cap) and 0 < cap <= 100:
            return cap
    return 100


def cap_for(w, meta):
    key = w["name"].lower().strip()
    fixed = meta.get("amounts", {}).get(key)
    limit = w.get("limit")
    if number(fixed) and fixed and number(limit) and limit:
        return min(100, fixed * 100 / limit)
    cap = meta.get("windows", {}).get(key)
    if not (number(cap) and cap):
        cap = None if w.get("aside") else meta.get("all")
    return min(100, cap) if number(cap) and cap else 100


def parse_wallet(row):
    result = {}
    m = re.fullmatch(
        r"([0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(\.[0-9]+)?\s+credits?",
        str(row.get("balance", "")).strip(),
        re.IGNORECASE,
    )
    if m:
        value = float(m[1].replace(",", "") + (m[2] or ""))
        if number(value):
            result["credits"] = value
    resets = row.get("resets")
    if not isinstance(resets, dict):
        return result
    seen, dates = set(), []
    each = resets.get("each")
    for e in each[:1000] if isinstance(each, list) else []:
        if not isinstance(e, dict):
            continue
        key = e.get("id")
        if isinstance(key, (str, int)) and key:
            if key in seen:
                continue
            seen.add(key)
        dates.append(timepoint(e.get("until")))
    size = resets.get("count", len(dates) if dates else None)
    if type(size) is int and size >= 0:
        size = min(size, 1000)
        if not dates and size:
            dates.append(timepoint(resets.get("until")))
        result["quantity"] = size
        result["expiries"] = (dates + [None] * size)[:size]
    return result


def cards(provider, rows, limits, rules):
    unique: dict[str, dict[str, Any]] = {}
    keys = {
        "7 days": "7d",
        "7 day": "7d",
        "7d": "7d",
        "weekly": "7d",
        "5 hours": "5h",
        "5 hour": "5h",
        "5h": "5h",
        "month": "month",
        "monthly": "month",
        "30 days": "month",
        "30d": "month",
    }
    for row in rows:
        if not isinstance(row, dict) or row.get("provider") != provider:
            continue
        raw_user = row.get("user")
        user = raw_user.strip() if isinstance(raw_user, str) else ""
        if not user and provider == "opencode-go":
            # Magpie exposes single API-key plans as one provider-level card without user.
            owners = [
                meta["user"]
                for uid, meta in limits.items()
                if uid.startswith(provider + "-")
                and meta.get("enabled") is True
                and isinstance(meta.get("user"), str)
                and meta["user"].strip()
            ]
            if len(owners) == 1:
                user = owners[0]
        if not user:
            continue
        uid = account_id(provider, user)
        meta = limits.get(uid, {})
        if meta.get("enabled") is not True:
            continue
        raw_plan = row.get("plan") or ("go" if provider == "opencode-go" else "unknown")
        plan = plan_name(provider, raw_plan)
        # Older Magpie versions report only “team”. Preserve a verified seat type
        # while that label is ambiguous, never override a concrete upstream tier.
        if provider == "claude" and plan == "team":
            seat = rules.get("accounts", {}).get(uid, {}).get("plan")
            if seat in ("team-premium", "team-standard"):
                plan = seat
        excluded = set()
        windows = {}
        for w in row.get("windows", []):
            parts = [x.strip().lower() for x in w.get("name", "").split("·")]
            periods = [keys[x] for x in parts if x in keys]
            if len(periods) != 1:
                continue
            tag = (w.get("pool") or " · ".join(x for x in parts if x not in keys)).lower()
            key = periods[0]
            if tag == "fable" and key == "7d" and provider == "claude":
                key = "fable/7d"
            elif tag:
                continue
            if key in excluded or w.get("unlimited"):
                excluded.add(key)
                continue
            used = w.get("used")
            if w.get("notReadSince") or w.get("text") or "balance" in w or not number(used):
                used = None
            windows[key] = {
                "cap": cap_for(w, meta),
                "used": used,
                "reset": timepoint(w.get("resetsAt")),
                "since": timepoint(w.get("notReadSince")),
                "weight": weight(provider, plan, key),
            }
        if provider == "claude":
            fable, weekly = windows.get("fable/7d"), windows.get("7d")
            if fable and weekly and fable["used"] == 0 and fable["reset"] is None:
                fable["reset"] = weekly["reset"]
        if provider == "claude" and "fable/7d" not in windows and plan in ("pro", "team-standard"):
            excluded.add("fable/7d")
        read = timepoint(row.get("readAt"))
        item: dict[str, Any] = {
            "id": uid,
            "email": display_email(user),
            "plan": plan,
            "windows": windows,
            "excluded": sorted(excluded),
            "cached": read is None,
            "failed": bool(row.get("readError")),
            "read": read,
        }
        if "remark" in meta:
            item["remark"] = meta["remark"]
        if provider == "codex":
            item.update(parse_wallet(row))
        if uid not in unique or (item["read"] or 0) > (unique[uid]["read"] or 0):
            unique[uid] = item
    return [unique[k] for k in sorted(unique)]


def window(w, key, now):
    span = PERIODS[key]
    cap, used, reset = (w.get(k) for k in ("cap", "used", "reset"))
    past = w.get("since") or reset
    estimated = past is not None and past <= now
    if estimated:
        used = 0
        if not reset or reset <= now:
            reset = past + ((now - past) // span + 1) * span
    pct = min(100, used * 100 / cap) if number(used) and cap else None
    tick = min(100, max(0, 100 - (reset - now) * 100 / span)) if reset else None
    return {
        "period": key,
        "usedPct": pct,
        "rawUsedPct": used,
        "capPct": cap,
        "expectedUsedPct": tick,
        "resetAt": iso(reset),
        "estimated": estimated,
        "weight": w.get("weight"),
    }


def pool(accounts, now, key="7d"):
    ws = [
        window(a["windows"].get(key, {}), key, now)
        for a in accounts
        if key not in a.get("excluded", [])
    ]
    capacity = [(w["weight"] or 0) * (w["capPct"] or 0) / 100 for w in ws]
    total = sum(capacity) if all(capacity) else 0

    def avg(field):
        vs = [w[field] for w in ws]
        if not vs or None in vs:
            return None
        if all(x == vs[0] for x in vs):
            return vs[0]
        if total:
            return sum(x * c for x, c in zip(vs, capacity)) / total
        return None

    used, tick = avg("usedPct"), avg("expectedUsedPct")
    pace = used - tick if used is not None and tick is not None else None
    at = defaultdict(list)
    after = used
    for j, w in enumerate(ws):
        t = timepoint(w["resetAt"])
        if not t and w["usedPct"] != 0:
            after = None
        if t and now < t <= now + WEEK and w["usedPct"]:
            at[t].append(j)
    events = []
    for t, ids in sorted(at.items()):
        gain = (
            sum(ws[i]["usedPct"] * capacity[i] for i in ids) / total
            if total
            else used
            if len(ws) == 1
            else None
        )
        after = max(0, after - gain) if gain is not None and after is not None else None
        events.append({"at": iso(t), "recoveryPp": gain, "afterUsedPct": after})
    event = events[0] if events else {}
    return {
        "usedPct": used,
        "expectedUsedPct": tick,
        "paceUsedPp": pace,
        "estimated": any(w["estimated"] for w in ws),
        "events": events,
        "nextResetAt": event.get("at"),
        "recoveryPp": event.get("recoveryPp"),
        "afterUsedPct": event.get("afterUsedPct"),
    }


def _fable_units(account, now, *, reset_fable=False, reset_weekly=False):
    """Return one account's usable Fable capacity in the shared weekly units."""
    fable_raw = account.get("windows", {}).get("fable/7d")
    weekly_raw = account.get("windows", {}).get("7d")
    if not fable_raw or not weekly_raw:
        return None
    fable = window(fable_raw, "fable/7d", now)
    weekly = window(weekly_raw, "7d", now)
    if not all(
        x.get("weight") and x.get("capPct") and x.get("usedPct") is not None for x in (fable, weekly)
    ):
        return None
    fc = fable["capPct"] * fable["weight"]
    wc = weekly["capPct"] * weekly["weight"]
    fu = 0 if reset_fable else fable["usedPct"]
    wu = 0 if reset_weekly else weekly["usedPct"]
    used = fc * fu / 100
    usable = min(fc * (100 - fu) / 100, wc * (100 - wu) / 100)
    reset = timepoint(fable["resetAt"])
    tick = min(100.0, max(0.0, 100.0 - (reset - now) * 100.0 / WEEK)) if reset else None
    return {
        "id": account["id"],
        "fable": fable,
        "weekly": weekly,
        "usedUnits": used,
        "usableUnits": usable,
        "effectiveUnits": used + usable,
        "fableReset": reset,
        "weeklyReset": timepoint(weekly["resetAt"]),
        "tick": tick,
        "estimated": fable["estimated"] or weekly["estimated"],
    }


def _fable_totals(states):
    used = sum(s["usedUnits"] for s in states)
    usable = sum(s["usableUnits"] for s in states)
    effective = used + usable
    if effective <= 0:
        return used, usable, effective, None
    return used, usable, effective, used * 100.0 / effective


def _fable_expected(states, total):
    measured = [s for s in states if s["effectiveUnits"] > 0]
    if total <= 0 or not measured or any(s["tick"] is None for s in measured):
        return None
    return sum(s["tick"] * s["effectiveUnits"] for s in measured) / total


def fable_pool(accounts, now):
    """Fable metrics in effective capacity: Fable used plus headroom shared with the week.

    The effective capacity is per account (used Fable + min(Fable remaining,
    weekly remaining)) and only then aggregated. Raw nominal Fable percentages
    are intentionally not averaged here.
    """
    entries = [a for a in accounts if "fable/7d" not in a.get("excluded", [])]
    states = [_fable_units(a, now) for a in entries]
    if not entries:
        return {
            "usedPct": None,
            "remainingPct": None,
            "expectedUsedPct": None,
            "paceUsedPp": None,
            "estimated": False,
            "events": [],
            "nextResetAt": None,
            "recoveryPp": None,
            "afterUsedPct": None,
        }
    if any(s is None for s in states):
        return {
            "usedPct": None,
            "remainingPct": None,
            "expectedUsedPct": None,
            "paceUsedPp": None,
            "estimated": False,
            "events": [],
            "nextResetAt": None,
            "recoveryPp": None,
            "afterUsedPct": None,
        }
    _, usable, effective, used_pct = _fable_totals(states)
    shown_used = used_pct if used_pct is not None else 100.0
    shown_remaining = 100.0 - shown_used if used_pct is not None else 0.0
    expected = _fable_expected(states, effective)
    pace = shown_used - expected if expected is not None else None
    times = sorted(
        {t for s in states for t in (s["fableReset"], s["weeklyReset"]) if t and now < t <= now + WEEK}
    )
    done_fable, done_weekly = set(), set()
    events = []
    previous_used = used_pct
    previous_usable = usable
    for t in times:
        for s in states:
            if s["fableReset"] == t:
                done_fable.add(s["id"])
            if s["weeklyReset"] == t:
                done_weekly.add(s["id"])
        updated = []
        for account, base in zip(entries, states):
            updated.append(
                _fable_units(
                    account,
                    now,
                    reset_fable=account["id"] in done_fable,
                    reset_weekly=account["id"] in done_weekly,
                )
            )
        if any(s is None for s in updated):
            continue
        _, next_usable, _next_effective, next_used = _fable_totals(updated)
        gain = (
            previous_used - next_used if previous_used is not None and next_used is not None else None
        )
        if next_usable > previous_usable + 1e-9 and gain is not None and gain > 0:
            events.append(
                {
                    "at": iso(t),
                    "recoveryPp": gain,
                    "afterUsedPct": next_used,
                }
            )
        previous_usable = next_usable
        previous_used = next_used
    event = events[0] if events else {}
    return {
        "usedPct": shown_used,
        "remainingPct": shown_remaining,
        "expectedUsedPct": expected,
        "paceUsedPp": pace,
        "estimated": any(s["estimated"] for s in states),
        "events": events,
        "nextResetAt": event.get("at"),
        "recoveryPp": event.get("recoveryPp"),
        "afterUsedPct": event.get("afterUsedPct"),
    }


def fable_account_metrics(account, now):
    """Effective Fable values for one account row."""
    state = _fable_units(account, now)
    if state is None:
        return {
            "effectiveUsedPct": None,
            "effectiveRemainingPct": None,
            "effectiveExpectedUsedPct": None,
            "effectivePaceUsedPp": None,
        }
    effective = state["effectiveUnits"]
    if effective > 0:
        used = state["usedUnits"] * 100.0 / effective
        remaining = state["usableUnits"] * 100.0 / effective
    else:
        used, remaining = 100.0, 0.0
    expected = state["tick"]
    return {
        "effectiveUsedPct": used,
        "effectiveRemainingPct": remaining,
        "effectiveExpectedUsedPct": expected,
        "effectivePaceUsedPp": used - expected if expected is not None else None,
    }
