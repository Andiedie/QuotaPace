"""Read provider measurements locally. No account login material is copied into snapshots."""

import http.client
import ipaddress
import json
import os
import socket
import ssl
import subprocess
import time
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from quota import (
    GEMINI_ACCOUNT,
    account_id,
    agy_windows,
    cards,
    display_email,
    display_remark,
    gemini_cap,
    weight,
)

HOME = Path.home()
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or HOME / ".config")
BIN = HOME / ".local/bin"
PROVIDERS = ("claude", "codex", "opencode-go")


class LocalOnly(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def gateway(endpoint, query, method="GET", *, key=None):
    return _local_get("/v1/magpie/quotas/" + endpoint, query, method, key=key)


def _local_get(path, query, method="GET", *, key=None):
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), LocalOnly())
    url = "http://127.0.0.1:3425" + path
    if query:
        url += "?" + urllib.parse.urlencode(query)
    headers = {"Authorization": "Bearer " + key} if key else {}
    with opener.open(
        urllib.request.Request(url, method=method, headers=headers),
        timeout=35 if method == "POST" else 8,
    ) as response:
        data = response.read(8_000_001)
        if len(data) > 8_000_000:
            raise ValueError("card list too large")
        return json.loads(data)["data"] if method == "GET" else None


def remote_gateway(source, endpoint, query, method):
    return _remote_get(source, "/v1/magpie/quotas/" + endpoint, query, method)


def _remote_get(source, path, query, method):
    """Connect directly to the public HTTPS host, preserving hostname verification."""
    url = urllib.parse.urlsplit(source["url"])
    if url.scheme != "https" or not url.hostname:
        raise ValueError
    port = url.port or 443
    answers = socket.getaddrinfo(url.hostname, port, socket.AF_INET, socket.SOCK_STREAM)
    addresses = [ipaddress.ip_address(row[4][0]) for row in answers]
    if not addresses or not all(
        a.is_global and not a.is_multicast and not a.is_reserved for a in addresses
    ):
        raise ValueError
    timeout = 20 if method == "POST" else 8
    context = ssl.create_default_context()
    client = http.client.HTTPSConnection(url.hostname, port, timeout=timeout, context=context)
    headers = {"Accept": "application/json", "Connection": "close"}
    if source.get("key"):
        headers["Authorization"] = "Bearer " + source["key"]
    path = url.path + path
    if query:
        path += "?" + urllib.parse.urlencode(query)
    with socket.create_connection((str(addresses[0]), port), timeout=timeout) as stream:
        client.sock = context.wrap_socket(stream, server_hostname=url.hostname)
        try:
            client.request(method, path, headers=headers)
            with client.getresponse() as response:
                if response.status != 200:
                    raise OSError("Gateway unavailable")
                body = response.read(8_000_001)
                if len(body) > 8_000_000:
                    raise ValueError("Card list too large")
                return json.loads(body)["data"] if method == "GET" else None
        finally:
            client.close()


def source_request(source, endpoint, query, method="GET"):
    if source["id"] == "local":
        if source.get("key"):
            return gateway(endpoint, query, method, key=source["key"])
        return gateway(endpoint, query, method)
    return remote_gateway(source, endpoint, query, method)


def account_list(source):
    """Return routing-eligible accounts from Magpie; None if it cannot be read."""
    try:
        if source.get("id") == "local":
            rows = _local_get("/v1/magpie/accounts", {}, key=source.get("key"))
        else:
            rows = _remote_get(source, "/v1/magpie/accounts", {}, "GET")
    except (OSError, http.client.HTTPException, ValueError, KeyError, TypeError):
        return None
    if not isinstance(rows, list):
        return None
    states = {}
    for a in rows:
        if not isinstance(a, dict):
            continue
        provider, user, kind = a.get("provider"), a.get("user"), a.get("kind")
        if provider not in PROVIDERS:
            continue
        if kind != "account" and not (provider == "opencode-go" and kind == "key"):
            continue
        if not isinstance(user, str) or not user.strip():
            if provider == "opencode-go" and isinstance(a.get("id"), str) and a["id"].strip():
                user = a["id"]
            else:
                continue
        uid = account_id(provider, user)
        state = states.setdefault(uid, {"enabled": False, "user": user})
        state["enabled"] = state["enabled"] or a.get("on") is True
        if "label" in a:
            state["remark"] = display_remark(a.get("label"), user)
    return states


def check_source(source):
    rows = source_request(source, "cards", {"kept": 1})
    if not isinstance(rows, list):
        raise TypeError
    return rows


def metadata():
    entries = json.loads((CONFIG / "magpie/providers.json").read_text())["providers"]
    states = account_list({"id": "local"})
    if states is None:
        raise OSError("Magpie account eligibility unavailable")
    limits = {uid: dict(state) for uid, state in states.items()}
    for entry in entries:
        p = entry.get("id")
        if p not in PROVIDERS:
            continue
        for src, dest in [
            ("accountCaps", "all"),
            ("accountWindowCaps", "windows"),
            ("accountWindowAmounts", "amounts"),
        ]:
            for user, value in (entry.get(src) or {}).items():
                uid = account_id(p, user)
                if uid in limits:
                    limits[uid][dest] = value
    return limits


def provider_cards(rows, limits, rules):
    parsed = {}
    for provider in PROVIDERS:
        try:
            parsed[provider] = cards(provider, rows, limits, rules)
        except (ValueError, TypeError, KeyError, AttributeError, OverflowError):
            # Keep this provider's last good snapshot without dropping its healthy sibling.
            continue
    return parsed


def refresh_due(source, groups, limits, rules):
    """Use the measured time, not the time we just fetched a cached card."""
    latest = {}
    for group in groups.values():
        for account in group:
            week = account["windows"].get("7d", {})
            if week.get("used") is not None or "7d" in account["excluded"]:
                latest[account["id"]] = account.get("read") or 0
    now = time.time()
    pending = sorted(
        (latest.get(uid, 0), uid.partition("-")[0], meta["user"])
        for uid, meta in limits.items()
        if meta.get("enabled")
        and meta.get("user")
        and uid.partition("-")[0] in groups
        and uid.partition("-")[0] in source["providers"]
        and now - latest.get(uid, 0) > 60 * rules.get("staleMinutes", 30)
    )
    if not pending:
        return False
    deadline = rules.get("deadline", time.monotonic() + 90)

    def refresh(entry):
        if time.monotonic() >= deadline:
            return False
        _, provider, user = entry
        provider = "/".join(filter(None, [source.get("prefix"), provider]))
        try:
            source_request(source, "refresh", {"provider": provider, "user": user}, "POST")
        except (OSError, http.client.HTTPException):
            # Keep the last valid sample even when the gateway refuses a live query.
            return False
        return True

    with ThreadPoolExecutor(max_workers=2) as workers:
        results = list(workers.map(refresh, pending))
    return any(results)


def magpie(rules):
    limits = metadata()
    source = rules.get("source", {"id": "local", "providers": ["claude", "codex"]})
    groups = provider_cards(check_source(source), limits, rules)
    if refresh_due(source, groups, limits, rules):
        groups = provider_cards(check_source(source), limits, rules)
    result = {}
    for p, group in groups.items():
        expected = {k for k, v in limits.items() if k.startswith(p + "-") and v.get("enabled")}
        if not expected:
            result[p] = []
        elif {a["id"] for a in group} == expected:
            result[p] = group
    return result


def gemini(rules):
    def run(*args):
        return subprocess.run(
            [BIN / "agy", *args],
            check=False,
            cwd=HOME,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=45,
        )

    status = run("login", "--status")
    if status.returncode:
        raise PermissionError("login required")
    output = run("usage", "--json")
    if output.returncode:
        raise ValueError("usage unavailable")
    ws = agy_windows(json.loads(output.stdout))
    config = rules.get("gemini", {})
    plan = config.get("plan", "unknown")
    caps = rules.get("geminiCaps")
    for k, w in ws.items():
        w.update(weight=weight("gemini", plan, k), cap=gemini_cap(caps, k))
    return [
        {
            "id": GEMINI_ACCOUNT,
            "email": display_email(status.stdout.decode("utf-8", "replace")),
            "read": int(time.time()),
            "plan": plan,
            "windows": ws,
            "excluded": [],
            "cached": False,
            "failed": False,
        }
    ]


def apply_gemini_caps(accounts, caps):
    """Recompute Gemini caps from stored raw percentages; keep measurement times."""
    for account in accounts:
        for key, window in account.get("windows", {}).items():
            if key in ("5h", "7d"):
                window["cap"] = gemini_cap(caps, key)
    return accounts


def forwarded_cards(source):
    """Resolve the selected paths without mixing in accounts from the local gateway."""
    paths = {"/".join(filter(None, [source["prefix"], p])): p for p in source["providers"]}
    states = account_list(source)
    if states is None:
        raise OSError("Magpie account eligibility unavailable")
    rows = []
    limits = {}
    for row in check_source(source):
        if not isinstance(row, dict):
            continue
        raw_user = row.get("user")
        user = raw_user.strip() if isinstance(raw_user, str) else ""
        p = paths.get(row.get("provider"))
        if not p:
            continue
        if not user:
            if p != "opencode-go":
                continue
            owners = [
                meta["user"]
                for uid, meta in states.items()
                if uid.startswith(p + "-")
                and meta.get("enabled") is True
                and isinstance(meta.get("user"), str)
                and meta["user"].strip()
            ]
            if len(owners) != 1:
                continue
            user = owners[0]
        uid = account_id(p, user)
        state = states.get(uid, {})
        if state.get("enabled") is not True:
            continue
        limits[uid] = {"enabled": True, "user": user}
        if "remark" in state:
            limits[uid]["remark"] = state["remark"]
        rows.append(dict(row, provider=p, user=user))
    groups = provider_cards(rows, limits, {})
    return groups, limits


def forwarded(source, tag, rules):
    groups, limits = forwarded_cards(source)
    if refresh_due(source, groups, limits, rules):
        groups, _ = forwarded_cards(source)
    for p, group in groups.items():
        for a in group:
            a["id"] = account_id(p, tag + "\0" + a["id"])
            a["sourceId"] = source["id"]
    return groups
