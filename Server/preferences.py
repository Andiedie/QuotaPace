"""Server-side collector preferences. Only the public projection goes to managers."""

import math
import re
import secrets
from copy import deepcopy
from urllib.parse import urlsplit

from quota import GEMINI_ACCOUNT, digest, gemini_cap, weight

LOCAL_URL = "http://127.0.0.1:3425"
CAP_POOLS = ("5h", "7d")
SOURCE_PROVIDERS = ("claude", "codex", "opencode-go")


def cap_value(value, *, optional=False):
    if value is None and optional:
        return None
    if type(value) not in (int, float) or not math.isfinite(value):
        raise ValueError
    if not 0.01 <= value <= 100 or round(value, 2) != value:
        raise ValueError
    return int(value) if isinstance(value, float) and value.is_integer() else value


def default_gemini_caps():
    return {key: None for key in CAP_POOLS}


def normalize_gemini_caps(saved):
    caps = default_gemini_caps()
    if not isinstance(saved, dict):
        return caps
    accounts = saved.get("accounts")
    if isinstance(accounts, dict):
        # Migrate the former account default plus optional pool overrides to
        # effective, independent 5h/7d caps.
        item = accounts.get(GEMINI_ACCOUNT)
        if isinstance(item, dict):
            try:
                account = cap_value(item.get("account", 100))
            except (TypeError, ValueError, OverflowError):
                account = None
            pools = item.get("pools") if isinstance(item.get("pools"), dict) else {}
            for key in CAP_POOLS:
                raw = pools.get(key)
                if raw is None:
                    raw = account
                try:
                    caps[key] = cap_value(raw, optional=True)
                except (TypeError, ValueError, OverflowError):
                    caps[key] = None
        return caps
    for key in CAP_POOLS:
        try:
            caps[key] = cap_value(saved.get(key), optional=True)
        except (TypeError, ValueError, OverflowError):
            caps[key] = None
    return caps


def defaults():
    return {
        "revision": "initial",
        "sources": [
            {
                "id": "local",
                "name": "本机 Magpie",
                "url": LOCAL_URL,
                "prefix": "",
                "enabled": True,
                "providers": list(SOURCE_PROVIDERS),
            }
        ],
        "geminiEnabled": True,
        "geminiCaps": default_gemini_caps(),
        "geminiProfiles": {},
        "refresh": {"staleMinutes": 30},
    }


def normalize(saved):
    """Keep source credentials and the old measurement age when upgrading settings."""
    refresh = saved["refresh"]
    sources = [
        dict(source, providers=list(source.get("providers", [])))
        for source in saved["sources"]
        if isinstance(source, dict)
    ]
    for source in sources:
        if (
            source.get("id") == "local"
            and isinstance(source.get("providers"), list)
            and "opencode-go" not in source["providers"]
        ):
            # Existing built-in sources gain the Magpie-backed provider on upgrade.
            source["providers"].append("opencode-go")
    return {
        "revision": saved["revision"],
        "sources": sources,
        "geminiEnabled": saved.get("geminiEnabled", refresh.get("geminiEnabled", True)),
        "geminiCaps": normalize_gemini_caps(saved.get("geminiCaps")),
        "geminiProfiles": saved.get("geminiProfiles", {}),
        "refresh": {"staleMinutes": refresh["staleMinutes"]},
    }


def origins(config):
    for source in config["sources"]:
        if not source["enabled"]:
            continue
        if source["id"] == "local" and not source["prefix"]:
            tag = ""
        else:
            # A changed destination must not inherit another gateway's readings.
            tag = digest("\0".join(source[k] for k in ("id", "url", "prefix")))[:24]
        yield tag, source, tuple(source["providers"])
    if config["geminiEnabled"]:
        yield "", None, ("gemini",)


def apply_policy(account, row):
    account["plan"] = row["plan"]
    for period, value in account["windows"].items():
        value.update(cap=gemini_cap(row["caps"], period), weight=weight("gemini", row["plan"], period))
    route = account.get("route", "native")
    if isinstance(route, str) and route.startswith("agys:"):
        account["remark"] = route[5:]
    else:
        account.pop("remark", None)
    return account


def visible(config, record):
    # A policy change takes effect even between two timer ticks. Never update a reading's age.
    policies = config.get("geminiProfiles", {})
    rows = []
    for account in record.get("accounts", []):
        uid = account.get("route", "native")
        policy = policies.get(uid, {})
        if not policy.get("enabled", uid == "native"):
            continue
        caps = config["geminiCaps"] if uid == "native" else policy["caps"]
        account = apply_policy(
            deepcopy(account), {"plan": policy.get("plan", account["plan"]), "caps": caps}
        )
        rows.append(account)
    return rows


def combined(config, raw):
    """Group the latest contribution from each active origin by provider."""
    result = {}
    for tag, _source, names in origins(config):
        source_data = raw.get("extra", {}).get(tag, {}) if tag else raw
        for provider in names:
            record = source_data.get(provider, {})
            row = result.setdefault(
                provider, {"accounts": [], "staleMinutes": config["refresh"]["staleMinutes"]}
            )
            checked = record.get("checked")
            if checked:
                row["checked"] = min(row.get("checked", checked), checked)
            if record.get("error") or not record:
                row["error"] = record.get("error", "pending")
            if record.get("empty"):
                row["empty"] = True
            if provider == "gemini" and ("routes" in record or config.get("geminiProfiles")):
                active = visible(config, record)
                row["accounts"].extend(active)
                if record.get("incomplete"):
                    row["incomplete"] = True
                if not active and record.get("accounts"):
                    row["empty"] = True
            else:
                row["accounts"].extend(record.get("accounts", []))
    return result


def public(config):
    sources = [
        {
            **{k: s[k] for k in ("id", "name", "url", "prefix", "enabled", "providers")},
            "hasKey": bool(s.get("key")),
        }
        for s in config["sources"]
    ]
    return {
        "revision": config["revision"],
        "sources": sources,
        "geminiEnabled": config["geminiEnabled"],
        "geminiCaps": config["geminiCaps"],
        "refresh": config["refresh"],
    }


def gateway_url(value, local):
    if not isinstance(value, str) or not re.fullmatch(r"[!-~]{1,512}", value):
        raise ValueError
    value = value.rstrip("/")
    if local:
        if value != LOCAL_URL:
            raise ValueError
        return value
    parts = urlsplit(value)
    if (
        parts.scheme != "https"
        or not parts.hostname
        or parts.username is not None
        or "?" in value
        or "#" in value
        or "\\" in value
        or "%" in value
        or parts.port == 0
        or not re.fullmatch(r"[a-zA-Z0-9.:-]+", parts.netloc)
        or not re.fullmatch(r"(?:/[a-zA-Z0-9_-][a-zA-Z0-9._~-]*)*", parts.path)
    ):
        raise ValueError
    return "https://" + parts.netloc.lower() + parts.path


def source_input(sources, draft):
    if not isinstance(draft, dict):
        raise TypeError
    uid = draft.get("id", "")
    previous = next((s for s in sources if s["id"] == uid), {})
    if not isinstance(uid, str) or (uid and not previous):
        raise ValueError
    url = gateway_url(draft.get("url"), uid == "local")
    prefix = draft.get("prefix", "")
    if (
        not isinstance(prefix, str)
        or len(prefix) > 128
        or (
            prefix
            and not re.fullmatch(
                r"[a-zA-Z0-9_-][a-zA-Z0-9._-]*(?:/[a-zA-Z0-9_-][a-zA-Z0-9._-]*)*", prefix
            )
        )
    ):
        raise ValueError
    name, enabled, providers = draft.get("name"), draft.get("enabled"), draft.get("providers")
    if (
        not isinstance(name, str)
        or not name.strip()
        or len(name) > 64
        or not name.isprintable()
        or not isinstance(enabled, bool)
        or not isinstance(providers, list)
        or not providers
        or any(p not in SOURCE_PROVIDERS for p in providers)
        or len(set(providers)) != len(providers)
    ):
        raise ValueError
    key = draft.get("key", "")
    clear = draft.get("clearKey", False)
    if (
        not isinstance(clear, bool)
        or not isinstance(key, str)
        or not re.fullmatch(r"[!-~]{0,2048}", key)
        or (key and clear)
    ):
        raise ValueError
    if not key and not clear and previous.get("key"):
        if previous["url"] != url:
            raise ValueError
        key = previous["key"]
    item = {
        "id": uid or secrets.token_hex(8),
        "url": url,
        "name": name.strip(),
        "prefix": prefix,
        "enabled": enabled,
        "providers": providers,
    }
    if key:
        item["key"] = key
    return item


def change_source(config, payload):
    sources = config["sources"]
    if payload["action"] == "remove":
        uid = payload.get("id")
        if uid == "local" or not any(s["id"] == uid for s in sources):
            raise ValueError
        config["sources"] = [s for s in sources if s["id"] != uid]
        return
    item = source_input(sources, payload.get("source"))
    for s in sources:
        if (
            s["id"] != item["id"]
            and s["url"] == item["url"]
            and s["prefix"] == item["prefix"]
            and set(s["providers"]).intersection(item["providers"])
        ):
            raise ValueError
    for i, s in enumerate(sources):
        if s["id"] == item["id"]:
            sources[i] = item
            return
    if len(sources) >= 8:
        raise ValueError
    sources.append(item)


def change(config, payload):
    action = payload.get("action")
    if action in ("source", "remove"):
        change_source(config, payload)
    elif action == "gemini":
        if not isinstance(payload.get("enabled"), bool):
            raise ValueError
        config["geminiEnabled"] = payload["enabled"]
    elif action == "geminiCaps":
        value = payload.get("geminiCaps")
        if not isinstance(value, dict) or set(value) != set(CAP_POOLS):
            raise ValueError
        config["geminiCaps"] = {key: cap_value(value[key], optional=True) for key in CAP_POOLS}
    elif action == "refresh":
        refresh = payload.get("refresh")
        if not isinstance(refresh, dict) or set(refresh) != {"staleMinutes"}:
            raise ValueError
        minutes = refresh["staleMinutes"]
        if type(minutes) is not int or not 1 <= minutes <= 1440:
            raise ValueError
        config["refresh"] = refresh
    else:
        raise ValueError
