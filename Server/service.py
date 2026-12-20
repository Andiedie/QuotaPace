#!/usr/bin/env python3
"""QuotaPace: a loopback-only API and an independent scheduled collector."""

import argparse
import fcntl
import json
import os
import re
import secrets
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from http.cookies import CookieError, SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import preferences
from gemini_profiles import choices, collect_profiles, discover, edit
from quota import LABELS, digest, iso
from sources import CONFIG, apply_gemini_caps, check_source, forwarded, gemini, magpie, metadata
from views import detail, forecast, mac_snapshot, summary

BASE = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "quotapace"
RULES = CONFIG / "quotapace/rules.json"
MAX_BODY = 2048
WEB_COOKIE = "__Host-qp"
WEB_LIFETIME = 180 * 86400


def read_server_token(path):
    value = os.environ.get("QUOTAPACE_TOKEN")
    if value is None:
        try:
            value = path.read_text(encoding="utf-8").removesuffix("\n")
        except FileNotFoundError:
            return None
    if not re.fullmatch(r"[!-~]{1,256}", value):
        raise ValueError("Invalid QuotaPace token configuration")
    return digest(value)


def encoded(obj):
    return json.dumps(obj, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode()


def save(path, obj):
    # Write once and publish atomically, so concurrent widget requests never see half a snapshot.
    fd, temp = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as out:
            out.write(encoded(obj))
            out.flush()
            os.fsync(out.fileno())
        os.replace(temp, path)
    finally:
        Path(temp).unlink(missing_ok=True)


def load(path):
    try:
        return json.loads(path.read_bytes())
    except FileNotFoundError:
        return {}


class Store:
    def __init__(self, folder, *, server_token_hash=None, manage=False):
        self.manage = manage
        self.settings = folder / "settings.json"
        self.server_token_hash = server_token_hash
        self.path = folder
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.auth = folder / "access.json"
        self.snapshot = folder / "snapshot.json"
        with self.lock("devices"):
            if not self.auth.exists():
                save(self.auth, {"serviceId": secrets.token_hex(12), "devices": {}, "invites": {}})

    @contextmanager
    def lock(self, name):
        with (self.path / (name + ".lock")).open("a") as fp:
            fcntl.flock(fp, fcntl.LOCK_EX)
            yield

    def config(self):
        if self.settings.exists():
            return preferences.normalize(load(self.settings))
        return preferences.defaults()

    def readings(self):
        return preferences.combined(self.config(), load(self.snapshot))

    def apply_token(self):
        # Only the HTTP service owns rotation. Collectors and CLI commands also open this store.
        with self.lock("devices"):
            data = load(self.auth)
            if data.get("serverTokenHash") == self.server_token_hash:
                return
            data["devices"] = {k: v for k, v in data["devices"].items() if not v.get("shared")}
            data["serverTokenHash"] = self.server_token_hash
            save(self.auth, data)

    def invite(self, scopes):
        code = "".join(secrets.choice("ABCDEFGHJKLMNPQRSTUVWXYZ23456789") for _ in range(16))
        now = int(time.time())
        with self.lock("devices"):
            data = load(self.auth)
            data["invites"] = {k: v for k, v in data["invites"].items() if v["until"] > now}
            data["invites"][digest(code)] = {"until": now + 600, "scopes": scopes}
            save(self.auth, data)
        return "-".join(code[i : i + 4] for i in range(0, 16, 4))

    def connect(self, value, device, *, browser=False):
        if not isinstance(value, str) or not self.server_token_hash:
            return None
        if not re.fullmatch(r"[!-~]{1,256}", value) or not secrets.compare_digest(
            self.server_token_hash, digest(value)
        ):
            return None
        if not isinstance(device, str) or not re.fullmatch(r"[\w .-]{1,48}", device):
            return None
        with self.lock("devices"):
            scopes = ["summary", "detail", "wallet"]
            if self.manage:
                scopes.append("manage")
            return self.issue(load(self.auth), device, scopes, browser, shared=True)

    def pair(self, code, device, *, browser=False):
        if not isinstance(code, str) or not isinstance(device, str):
            return None
        code = code.upper().replace("-", "").strip()
        if not re.fullmatch("[A-Z2-9]{16}", code) or not re.fullmatch(r"[\w .-]{1,48}", device):
            return None
        with self.lock("devices"):
            data = load(self.auth)
            invite = data["invites"].pop(digest(code), None)
            if not invite or invite["until"] <= time.time():
                return None
            return self.issue(data, device, invite["scopes"], browser)

    def issue(self, data, device, scopes, browser, *, shared=False):
        now = int(time.time())
        data["devices"] = {
            key: d for key, d in data["devices"].items() if "webUntil" not in d or d["webUntil"] > now
        }
        token = secrets.token_urlsafe(32)
        record = {
            "id": secrets.token_hex(6),
            "label": device,
            "created": iso(now),
            "scopes": scopes,
        }
        if shared:
            record["shared"] = True
        if browser:
            record["webUntil"] = now + WEB_LIFETIME
        data["devices"][digest(token)] = record
        save(self.auth, data)
        return {
            "serviceId": data["serviceId"],
            "token": token,
            "scopes": record["scopes"],
            "deviceId": record["id"],
        }

    def devices(self):
        now = time.time()
        return [
            r for r in load(self.auth)["devices"].values() if "webUntil" not in r or r["webUntil"] > now
        ]

    def revoke(self, uid):
        with self.lock("devices"):
            data = load(self.auth)
            for key, record in data["devices"].items():
                if record["id"] == uid:
                    del data["devices"][key]
                    save(self.auth, data)
                    return True
        return False

    def web_device(self, cookie):
        try:
            value = SimpleCookie(cookie).get(WEB_COOKIE)
        except CookieError:
            return None
        if not value:
            return None
        record = load(self.auth)["devices"].get(digest(value.value))
        return record if record and record.get("webUntil", 0) > time.time() else None

    def permissions(self, header):
        if not header.startswith("Bearer ") or len(header) > 120:
            return set()
        record = load(self.auth)["devices"].get(digest(header[7:]))
        return set(record["scopes"]) if record and "webUntil" not in record else set()


def merge(old, items):
    prior = {a["id"]: a for a in old}
    for a in items:
        prev = prior.get(a["id"])
        if not prev:
            continue
        week = a.get("windows", {}).get("7d", {})
        missing_week = (
            week.get("used") is None
            and not week.get("since")
            and "7d" not in a.get("excluded", [])
            and prev.get("windows", {}).get("7d", {}).get("used") is not None
        )
        # Older snapshots may carry the card cache time in place of a measurement.
        if prev.get("cached"):
            prev = dict(prev, read=None)
        if missing_week or a.get("failed") or (a.get("read") or 0) < (prev.get("read") or 0):
            a.update(prev, failed=True)
        elif "remark" not in a and prev.get("remark"):
            a["remark"] = prev["remark"]
    return items


def collect(store, force=False):
    with store.lock("collect"):
        data = load(store.snapshot)
        config = store.config()
        minutes = config["refresh"]["staleMinutes"]
        rules = dict(
            load(RULES),
            staleMinutes=minutes,
            deadline=time.monotonic() + 90,
            geminiCaps=config["geminiCaps"],
        )
        now = int(time.time())
        changed = data.get("settingsRevision") != config["revision"]
        data["settingsRevision"] = config["revision"]
        active = list(preferences.origins(config))
        inventory = discover() if config["geminiEnabled"] else None
        managed = (
            inventory is not None or config.get("geminiProfiles") or "routes" in data.get("gemini", {})
        )
        data["extra"] = {tag: data.get("extra", {}).get(tag, {}) for tag, _, _ in active if tag}
        with ThreadPoolExecutor(max_workers=4) as jobs:
            work = []
            for tag, src, names in active:
                records = data["extra"][tag] if tag else data
                if src is None and managed:
                    task = jobs.submit(
                        collect_profiles, config, records.get("gemini", {}), inventory, rules, force
                    )
                    work.append((records, names, task))
                    continue
                if (
                    not force
                    and not changed
                    and all(now < records.get(p, {}).get("next", 0) for p in names)
                ):
                    continue
                if src is None:
                    # Recompute from the actual sample on policy edits. An edit alone is not usage.
                    old = records.get("gemini", {})
                    apply_gemini_caps(old.get("accounts", []), rules["geminiCaps"])
                    observed = min((a.get("read") or 0 for a in old.get("accounts", [])), default=0)
                    if (
                        not force
                        and observed
                        and now <= observed + minutes * 60
                        and not old.get("error")
                    ):
                        old["next"] = observed + minutes * 60 + 1
                        continue
                    task = jobs.submit(gemini, rules)
                elif tag:
                    task = jobs.submit(forwarded, src, tag, rules)
                else:
                    task = jobs.submit(magpie, dict(rules, source=src))
                work.append((records, names, task))
            for records, names, future in work:
                error = "unavailable"
                try:
                    result = future.result()
                    if names == ("gemini",) and managed:
                        records["gemini"] = result
                        continue
                    if names == ("gemini",):
                        result = {"gemini": result}
                except Exception as exc:  # noqa: BLE001 - isolate each provider at its worker boundary
                    result = {}
                    if isinstance(exc, PermissionError) and names == ("gemini",):
                        error = "auth"
                    # Provider errors can contain private data. Never log their contents.
                    print("collect", names[0], type(exc).__name__, flush=True)
                checked = int(time.time())
                for p in names:
                    previous = records.get(p, {})
                    if p in result:
                        accounts = merge(previous.get("accounts", []), result[p])
                        # Magpie cards are a local/cache read. Only stale accounts need a live query.
                        due = now + 60
                        if p == "gemini":
                            due = (
                                min((a.get("read") or 0 for a in accounts), default=checked)
                                + minutes * 60
                                + 1
                            )
                        records[p] = {
                            "checked": checked,
                            "accounts": accounts,
                            "next": due,
                        }
                        if not accounts:
                            records[p]["empty"] = True
                    else:
                        failures = min(6, previous.get("failures", 0) + 1)
                        delay = min(3600, 300 * (2 ** (failures - 1)))
                        accounts = previous.get("accounts", [])
                        if src is not None and tag == "":
                            try:
                                known = metadata()
                            except Exception:  # noqa: BLE001 - keep the prior membership if status is unknown
                                known = None
                            if known is not None:
                                accounts = [
                                    a
                                    for a in accounts
                                    if known.get(a["id"], {}).get("enabled") is not False
                                ]
                        records[p] = dict(
                            previous,
                            accounts=accounts,
                            error=error,
                            failures=failures,
                            checked=checked,
                            next=checked + delay,
                        )
            if work or force or changed:
                save(store.snapshot, data)
    return preferences.combined(config, data)


class Handler(BaseHTTPRequestHandler):
    server: "LocalServer"
    server_version = "QuotaPace"
    sys_version = ""

    def log_message(self, *args):
        # Omit raw URLs, device IDs and headers from logs.
        pass

    def send_json(self, code, body, *, cookie=None):
        payload = encoded(body)
        self.send_response(code)
        self.send_header("Cache-Control", "private, no-store")
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("X-Content-Type-Options", "nosniff")
        if cookie is not None:
            age = WEB_LIFETIME if cookie else 0
            self.send_header(
                "Set-Cookie",
                f"{WEB_COOKIE}={cookie}; Path=/; Max-Age={age}; Secure; HttpOnly; SameSite=Strict",
            )
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def web_request(self):
        # Only the first-party UI sends this header. No cross-origin preflight is allowed.
        origin = self.headers.get("Origin")
        return (
            self.headers.get("X-QuotaPace") == "web"
            and self.headers.get("Sec-Fetch-Site", "same-origin") == "same-origin"
            and (
                (not origin and self.command == "GET")
                or origin == "https://" + self.headers.get("Host", "")
            )
        )

    def do_POST(self):
        settings = self.path in ("/v1/settings", "/web/settings")
        browser = self.path in {"/web/pair", "/web/logout", "/web/settings"}
        if browser and not self.web_request():
            # Unread POST bytes can reset a TLS connection before WebKit gets the
            # error body. Discard only a bounded payload, without interpreting it.
            try:
                size = int(self.headers.get("Content-Length", "-1"))
                if 0 < size <= (8192 if settings else MAX_BODY) and not self.headers.get(
                    "Transfer-Encoding"
                ):
                    self.rfile.read(size)
            except (ValueError, OSError):
                pass
            return self.send_json(403, {"error": "same_origin_required"})
        if not browser and self.path != "/v1/pair" and not settings:
            return self.send_json(404, {"error": "not_found"})
        if self.headers.get_content_type() != "application/json":
            return self.send_json(415, {"error": "json_required"})
        try:
            size = int(self.headers.get("Content-Length", "-1"))
            if not 0 < size <= (8192 if settings else MAX_BODY) or self.headers.get(
                "Transfer-Encoding"
            ):
                raise ValueError
            payload = json.loads(self.rfile.read(size))
            if not isinstance(payload, dict):
                return self.send_json(400, {"error": "invalid_request"})
        except (ValueError, RecursionError):
            return self.send_json(400, {"error": "invalid_request"})
        if settings:
            return self.settings_request(payload)
        if browser:
            device = self.server.store.web_device(self.headers.get("Cookie", ""))
            if self.path == "/web/logout":
                if device:
                    # Another tab may have paired a different account since this page loaded.
                    if device["id"] != payload.get("deviceId"):
                        return self.send_json(409, {"error": "device_changed"})
                    self.server.store.revoke(device["id"])
                return self.send_json(200, {"disconnected": True}, cookie="")
            if device:
                return self.send_json(409, {"error": "already_paired"})
        if "token" in payload:
            pair = self.server.store.connect(
                payload["token"], payload.get("device", "Web" if browser else "Client"), browser=browser
            )
        else:
            pair = self.server.store.pair(payload.get("code"), payload.get("device"), browser=browser)
        if not pair:
            return self.send_json(401, {"error": "invalid_credentials"})
        cookie = pair.pop("token") if browser else None
        self.send_json(200, pair, cookie=cookie)

    def settings_request(self, payload=None):
        store = self.server.store
        device = None
        if self.path == "/web/settings":
            if not self.web_request():
                return self.send_json(403, {"error": "same_origin_required"})
            device = store.web_device(self.headers.get("Cookie", ""))
            scopes = device["scopes"] if device else []
        else:
            scopes = store.permissions(self.headers.get("Authorization", ""))
        if not scopes:
            return self.send_json(401, {"error": "device_unauthorized"})
        if not store.manage or "manage" not in scopes:
            return self.send_json(403, {"error": "read_only"})
        if device and payload is not None and payload.get("deviceId") != device["id"]:
            return self.send_json(409, {"error": "device_changed"})
        probe = None
        with store.lock("settings"):
            config = store.config()
            record = load(store.snapshot).get("gemini", {})
            epoch = record.get("consentEpoch")

            def revision():
                return digest(config["revision"] + ":" + epoch)[:24] if epoch else config["revision"]

            if payload is not None:
                if payload.get("revision") != revision():
                    return self.send_json(409, {"error": "settings_changed"})
                try:
                    if payload.get("action") == "test":
                        probe = preferences.source_input(config["sources"], payload.get("source"))
                    elif payload.get("action") == "geminiAccount":
                        edit(config, payload, record)
                    else:
                        preferences.change(config, payload)
                except (ValueError, TypeError, OverflowError):
                    return self.send_json(400, {"error": "invalid_settings"})
                if probe is None:
                    config["revision"] = secrets.token_hex(12)
                    save(store.settings, config)
        # A connection check must not keep other clients waiting for the preferences lock.
        if probe is not None:
            try:
                check_source(probe)
            except Exception:  # noqa: BLE001 - never include gateway messages or credentials
                return self.send_json(422, {"error": "gateway_unavailable"})
        result = preferences.public(config)
        result["revision"] = revision()
        if "routes" in record or config.get("geminiProfiles"):
            result["geminiAccounts"] = choices(
                config, record, load(RULES).get("gemini", {}).get("plan", "unknown")
            )
        self.send_json(200, result)

    def do_GET(self):
        if self.path in ("/v1/settings", "/web/settings"):
            return self.settings_request()
        store = self.server.store
        if self.path == "/healthz":
            return self.send_json(200, {"service": "QuotaPace", "version": 1})
        if self.path == "/web/data":
            if not self.web_request():
                return self.send_json(403, {"error": "same_origin_required"})
            device = store.web_device(self.headers.get("Cookie", ""))
            if not device:
                return self.send_json(401, {"error": "device_unauthorized"})
            now = int(time.time())
            data = store.readings()
            body = {
                "deviceId": device["id"],
                "device": device["label"],
                "scopes": device["scopes"],
                "summary": summary(data, now),
                "forecast": forecast(data, now),
                "details": {},
            }
            if "detail" in device["scopes"]:
                body["details"] = {p: detail(p, data, now, device["scopes"]) for p in LABELS}
            return self.send_json(200, body)
        scopes = store.permissions(self.headers.get("Authorization", ""))
        if not scopes:
            return self.send_json(401, {"error": "device_unauthorized"})
        now = int(time.time())
        data = store.readings()
        if self.path == "/v1/summary":
            body = summary(data, now)
        elif self.path == "/v1/forecast":
            body = forecast(data, now)
        elif self.path == "/v1/mac" or self.path in {"/v1/pools/" + p for p in LABELS}:
            if "detail" not in scopes:
                return self.send_json(403, {"error": "detail_not_permitted"})
            if self.path == "/v1/mac":
                body = mac_snapshot(data, now, scopes)
            else:
                body = detail(self.path.rsplit("/", 1)[1], data, now, scopes)
        else:
            return self.send_json(404, {"error": "not_found"})
        self.send_json(200, body)


class LocalServer(ThreadingHTTPServer):
    store: Store
    slots = threading.BoundedSemaphore(24)

    def process_request(self, request, address):
        request.settimeout(8)
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        super().process_request(request, address)

    def process_request_thread(self, request, address):
        try:
            super().process_request_thread(request, address)
        finally:
            self.slots.release()


def server(store, port):
    api = LocalServer(("127.0.0.1", port), Handler)
    try:
        store.apply_token()
    except Exception:
        api.server_close()
        raise
    api.store = store
    return api


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(prog="quotapace")
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("serve").add_argument("--port", type=int, default=3436)
    sub.add_parser("collect").add_argument("--force", action="store_true")
    sub.add_parser("invite").add_argument(
        "--scope", choices=["summary", "detail", "wallet"], default="detail"
    )
    sub.add_parser("devices")
    sub.add_parser("status")
    sub.add_parser("revoke").add_argument("id")
    args = parser.parse_args()
    store = Store(BASE)
    if args.cmd == "serve":
        try:
            store.server_token_hash = read_server_token(CONFIG / "quotapace/token")
        except (ValueError, OSError):
            raise SystemExit("Check QUOTAPACE_TOKEN or the QuotaPace token file") from None
        store.manage = os.environ.get("QUOTAPACE_MANAGE") == "1"
        with server(store, args.port) as api:
            api.serve_forever()
    elif args.cmd == "collect":
        collect(store, args.force)
    elif args.cmd == "invite":
        scopes = ["summary", "detail", "wallet"]
        print(store.invite(scopes[: scopes.index(args.scope) + 1]))
    elif args.cmd == "revoke":
        if not store.revoke(args.id):
            raise SystemExit("unknown device")
    elif args.cmd == "devices":
        print(json.dumps(store.devices(), ensure_ascii=False))
    elif args.cmd == "status":
        data = store.readings()
        for p in summary(data, int(time.time()))["pools"]:
            print(
                p["id"],
                p["status"],
                len(data.get(p["id"], {}).get("accounts", [])),
                p["observedAt"],
                p["checkedAt"],
            )


if __name__ == "__main__":
    main()
