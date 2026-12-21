"""Serve all views from a single private snapshot. Account emails belong only in authorized detail responses."""

from quota import LABELS, PERIODS, digest, iso, number, pool, window


def issue(code, message, affects, period=None, *, action=False):
    result = {"code": code, "message": message, "affects": affects, "actionRequired": action}
    if period:
        result["window"] = period
    return result


def reading(account, key, now, *, offline=False):
    w = window(account["windows"][key], key, now)
    problems = []
    status = "ok"
    if w["estimated"]:
        status = "estimated"
        problems.append(
            issue("pending_reset", "重置后还没有新读数，暂按满额估算", ["usage", "pace"], key)
        )
    elif w["rawUsedPct"] is None:
        status = "missing"
        problems.append(
            issue("missing_usage", "暂未获取用量，请稍后再看", ["usage", "pace", "reset_forecast"], key)
        )
    elif w["usedPct"] is None:
        status = "partial"
        problems.append(
            issue(
                "missing_cap",
                "无法读取额度上限，请检查 Magpie 账号设置",
                ["usage", "pace"],
                key,
                action=True,
            )
        )
    elif not w["resetAt"]:
        if w["rawUsedPct"] == 0:
            status = (
                "stale"
                if offline or account.get("failed") or account.get("cached") or not account.get("read")
                else "unused"
            )
        else:
            status = "partial"
            problems.append(
                issue(
                    "missing_reset_time",
                    "未返回重置时间，暂时无法计算配速",
                    ["pace", "reset_forecast"],
                    key,
                )
            )
    return dict(w, status=status, issues=problems)


def account_issues(a):
    if a.get("failed"):
        message = "刷新失败，显示上次读数" if a.get("windows") else "未能获取额度，请稍后再试"
        return [issue("refresh_failed", message, ["freshness"])]
    if not a.get("windows") and not a.get("excluded"):
        return [issue("missing_usage", "暂未获取额度，请稍后再看", ["usage", "pace"])]
    if a.get("cached") or not a.get("read"):
        return [issue("unknown_read_time", "显示缓存数据，实际更新时间未知", ["freshness"])]
    return []


def pool_issues(accounts, metrics, key):
    label = "周额度" if key == "7d" else "Fable"
    rows = [a["windows"].get(key, {}) for a in accounts if key not in a.get("excluded", [])]
    missing = sum(1 for w in rows if w.get("used") is None and not w.get("since"))
    needs_pace = any(w.get("used") not in (None, 0) or w.get("reset") for w in rows)
    no_reset = sum(
        1
        for w in rows
        if w.get("used") not in (None, 0) and not w.get("reset") and not w.get("since")
    )
    result = []
    if not rows:
        return result
    if metrics["usedPct"] is None and missing:
        result.append(
            issue(
                "missing_usage",
                f"{missing} 个账号未返回{label}用量，暂时无法计算合计",
                ["usage", "pace", "reset_forecast"],
                key,
            )
        )
    elif any(not w.get("cap") for w in rows):
        result.append(
            issue(
                "missing_cap",
                f"缺少{label}上限，请检查 Magpie 账号设置",
                ["usage", "pace"],
                key,
                action=True,
            )
        )
    elif metrics["usedPct"] is None or (
        metrics["expectedUsedPct"] is None and needs_pace and not no_reset
    ):
        result.append(
            issue("missing_weight", f"套餐倍率未知，无法合并{label}或配速", ["usage", "pace"], key)
        )
    if no_reset:
        result.append(
            issue(
                "missing_reset_time",
                f"{no_reset} 个账号缺少{label}重置时间，无法计算配速，预测可能不完整",
                ["pace", "reset_forecast"],
                key,
            )
        )
    if metrics["estimated"]:
        result.append(
            issue(
                "pending_reset",
                f"{label}重置后还没有新读数，已重置的账号暂按满额估算",
                ["usage", "pace"],
                key,
            )
        )
    return result


def state(record, now):
    accounts = record.get("accounts", [])
    observed = min((0 if a.get("cached") else a.get("read") or 0 for a in accounts), default=0) or None
    metrics = pool(accounts, now)
    failures = sum(bool(a.get("failed")) for a in accounts)
    problems = []
    if not accounts and record.get("empty"):
        problems.append(issue("no_enabled_accounts", "没有启用的账号", ["usage"]))
        status = "missing"
    elif record.get("error") == "auth":
        problems.append(
            issue(
                "login_required",
                "Gemini 登录已失效，请在服务器上重新登录 agy",
                ["freshness"],
                action=True,
            )
        )
        status = "auth"
    elif record.get("error") == "pending":
        problems.append(issue("pending", "等待来源首次同步，请稍后再看", ["freshness"]))
        status = "partial" if accounts else "missing"
    elif record.get("error"):
        reason = "刷新失败，显示上次读数" if accounts else "暂时无法获取额度，请稍后再试"
        problems.append(issue("source_unavailable", reason, ["freshness"]))
        status = "stale" if accounts else "missing"
    elif not accounts:
        problems.append(
            issue("no_readings", "还没有额度读数，请检查来源是否已启用", ["usage"], action=True)
        )
        status = "missing"
    else:
        if record.get("incomplete"):
            problems.append(
                issue(
                    "gemini_partial",
                    "部分账号未能采集，请检查 Gemini 来源",
                    ["usage", "freshness"],
                    action=True,
                )
            )
        if failures:
            reason = (
                f"{failures} 个账号刷新失败，合计包含上次读数"
                if metrics["usedPct"] is not None
                else f"{failures} 个账号刷新失败，请稍后再试"
            )
            problems.append(issue("refresh_failed", reason, ["freshness"]))
        elif not observed:
            problems.append(
                issue("unknown_read_time", "部分读数来自缓存，实际更新时间未知", ["freshness"])
            )
        problems.extend(pool_issues(accounts, metrics, "7d"))
        if not observed or now - observed > 60 * record.get("staleMinutes", 30):
            status = "stale"
        elif metrics["estimated"]:
            status = "estimated"
        else:
            status = "partial" if problems else "ok"
    return {
        "status": status,
        "issues": problems,
        "reason": problems[0]["message"] if problems else None,
        "observedAt": iso(observed),
        "checkedAt": iso(record.get("checked")),
    }, metrics


def summary(data, now):
    rows = []
    for p, label in LABELS.items():
        info, metrics = state(data.get(p, {}), now)
        metrics.pop("events")
        rows.append(dict(id=p, label=label, period="7d", **info, **metrics))
    return {
        "schemaVersion": 1,
        "revision": digest(repr(rows))[:24],
        "generatedAt": iso(now),
        "pools": rows,
    }


def forecast(data, now):
    events = [
        dict(id=p, **e)
        for p in LABELS
        for e in pool(data.get(p, {}).get("accounts", []), now)["events"]
    ]
    return {"generatedAt": iso(now), "events": sorted(events, key=lambda e: e["at"])}


def wallet_fields(a):
    """Normalize the stored count and dates before encoding either client format."""
    credits = a.get("credits")
    if not number(credits):
        credits = None
    count = a.get("quantity")
    if type(count) is not int or not 0 <= count <= 1000:
        return credits, None, []
    values = a.get("expiries")
    values = values[:count] if isinstance(values, list) else []
    # UTC Unix seconds up to the last second of year 9999. A bad date is still one card.
    dates = [t if type(t) in (int, float) and 0 < t < 253402300800 else None for t in values]
    dates.extend([None] * (count - len(dates)))
    dates.sort(key=lambda t: (t is None, t))
    return credits, count, dates


def account_wallet(a, now):
    """Keep one entry per usable card, including cards with no reported expiry."""
    credits, count, dates = wallet_fields(a)
    usable = [iso(t) for t in dates if t is None or t > now]
    return {
        "credits": credits,
        "quantity": len(usable) if count is not None else None,
        "expiries": usable,
    }


def pooled_wallet(wallets):
    credits = [w["credits"] for w in wallets if w["credits"] is not None]
    counts = [w["quantity"] for w in wallets if w["quantity"] is not None]
    expiries = [t for w in wallets for t in w["expiries"]]
    missing_credits = not wallets or len(credits) != len(wallets)
    missing_cards = not wallets or len(counts) != len(wallets)
    return {
        "credits": sum(credits) if credits else None,
        "quantity": sum(counts) if counts else None,
        "expiries": sorted(expiries, key=lambda t: (t is None, t)),
        "creditsPartial": missing_credits,
        "cardsPartial": missing_cards,
        "partial": missing_credits or missing_cards,
    }


def detail(p, data, now, scopes):
    record = data.get(p, {})
    entries = record.get("accounts", [])
    accounts = []
    wallets = [] if p == "codex" and "wallet" in scopes else None
    left = total = 0
    known = True
    for a in entries:
        ws = [
            reading(a, k, now, offline=bool(record.get("error")))
            for k in PERIODS
            if k in a["windows"] and k not in a.get("excluded", [])
        ]
        accounts.append(
            {
                "accountKey": digest(p + "\0" + a["id"])[:24],
                "label": a.get("email") or "账号 " + a["id"][-4:].upper(),
                "email": a.get("email"),
                "plan": a["plan"],
                "windows": ws,
                "observedAt": None if a.get("cached") else iso(a.get("read")),
                "failed": bool(a.get("failed")),
                "cached": bool(a.get("cached")),
                "issues": account_issues(a),
                **({"remark": a["remark"]} if a.get("remark") else {}),
            }
        )
        if wallets is not None:
            wallet = account_wallet(a, now)
            wallets.append(wallet)
            if "detail" in scopes:
                accounts[-1]["wallet"] = wallet
        by_key = {w["period"]: w for w in ws}
        if p == "claude" and "fable/7d" not in a.get("excluded", []):
            f, w = by_key.get("fable/7d", {}), by_key.get("7d", {})
            if all(
                x.get("weight") and x.get("capPct") and x.get("usedPct") is not None for x in (f, w)
            ):
                fc, wc = [x["capPct"] * x["weight"] for x in (f, w)]
                total += fc
                left += min(fc * (100 - f["usedPct"]), wc * (100 - w["usedPct"]))
            else:
                known = False
    fable = None
    if p == "claude" and any("fable/7d" in a.get("windows", {}) for a in entries):
        fable = pool(entries, now, "fable/7d")
        fable["issues"] = pool_issues(entries, fable, "fable/7d")
    return dict(
        fable=fable,
        id=p,
        label=LABELS[p],
        accounts=accounts,
        wallet=pooled_wallet(wallets) if wallets is not None else None,
        **state(record, now)[0],
        usableFablePct=left / total if known and total else None,
    )


def mac_snapshot(data, now, scopes):
    def apple(t):
        return t - 978307200 if t else None

    out = {"groups": {}, "catalog": {"local": []}, "checked": {}, "errors": {}}
    times = []
    for p in LABELS:
        record = data.get(p, {})
        source = "agy-cli" if p == "gemini" else p
        gid = "local|" + source
        out["catalog"]["local"].append(source)
        info = state(record, now)[0]
        group = {
            "id": gid,
            "accounts": [],
            "issue": info["reason"],
            "status": info["status"],
            "issues": info["issues"],
        }
        if record.get("checked"):
            times.append(record["checked"])
        for a in record.get("accounts", []):
            uid = a["id"]
            acc = {
                "id": uid,
                "email": a.get("email"),
                "plan": a["plan"],
                "read": apple(a.get("read")),
                "cached": a.get("cached", False),
                "failed": a.get("failed", False),
                "windows": {},
                "excluded": a.get("excluded", []),
                "expiries": [],
            }
            if a.get("remark"):
                acc["remark"] = a["remark"]
            for k, w in a["windows"].items():
                acc["windows"][k] = {
                    "id": uid,
                    "weight": w.get("weight"),
                    "cap": w.get("cap"),
                    "used": w.get("used"),
                    "reset": apple(w.get("reset")),
                    "since": apple(w.get("since")),
                    "duration": PERIODS[k],
                    "estimated": False,
                }
            if "wallet" in scopes and p == "codex":
                credits, count, dates = wallet_fields(a)
                acc.update(credits=credits, quantity=count, expiries=[apple(t) for t in dates])
            group["accounts"].append(acc)
        out["groups"][gid] = group
    if times:
        out["checked"]["local"] = apple(min(times))
    return out
