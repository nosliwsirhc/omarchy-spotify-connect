#!/usr/bin/env python3
"""Spotify Web API helper (OAuth 2.0 PKCE + Connect playback control) for chriswilson.spotify."""

from __future__ import annotations

import argparse
import base64
import contextlib
import fcntl
import hashlib
import hmac
import html
import http.server
import json
import os
import re
import secrets
import shutil
import stat
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

REDIRECT_HOST = "127.0.0.1"
REDIRECT_PORT = 43821
REDIRECT_PATH = "/callback"
REDIRECT_URI = f"http://{REDIRECT_HOST}:{REDIRECT_PORT}{REDIRECT_PATH}"

AUTH_URL = "https://accounts.spotify.com/authorize"
TOKEN_URL = "https://accounts.spotify.com/api/token"
API_BASE = "https://api.spotify.com/v1"
ALLOWED_API_HOSTS = frozenset({"api.spotify.com", "accounts.spotify.com"})
ALLOWED_ART_HOSTS = frozenset({"i.scdn.co", "mosaic.scdn.co"})
SCOPES = "user-read-playback-state user-modify-playback-state"

KEYRING_SERVICE = "chriswilson.spotify"
KEYRING_ACCOUNT = "oauth-tokens"
KEYRING_LABEL = "Omarchy Spotify Connect OAuth Tokens"

HTTP_TIMEOUT_SEC = 8
MAX_RESPONSE_BYTES = 262_144
MAX_DEVICES = 20
MAX_DURATION_MS = 86_400_000

CLIENT_ID_RE = re.compile(r"^[A-Za-z0-9]{16,64}$")
DEVICE_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,128}$")
CONTROL_CHARS_RE = re.compile(r"[\x00-\x1f\x7f]+")
VALID_REPEAT = frozenset({"off", "context", "track"})


def _config_path() -> Path:
    base = os.environ.get("XDG_CONFIG_HOME") or str(Path.home() / ".config")
    return Path(base) / "omarchy" / "spotify-connect.json"


def _token_fallback_path() -> Path:
    base = os.environ.get("XDG_STATE_HOME") or str(Path.home() / ".local" / "state")
    return Path(base) / "omarchy" / "spotify-connect-tokens.json"


def _lock_path() -> Path:
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    if runtime and os.path.isdir(runtime):
        return Path(runtime) / "chriswilson-spotify.lock"
    base = os.environ.get("XDG_STATE_HOME") or str(Path.home() / ".local" / "state")
    return Path(base) / "omarchy" / "spotify-connect.lock"


@contextlib.contextmanager
def _token_lock():
    path = _lock_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(str(path), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        try:
            os.fchmod(fd, 0o600)
        except OSError:
            pass
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


def _write_private_json(path: Path, data: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.{os.getpid()}.{secrets.token_hex(4)}.tmp")
    payload = (json.dumps(data, indent=2, sort_keys=True) + "\n").encode("utf-8")
    fd = os.open(str(tmp), os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
    try:
        os.fchmod(fd, 0o600)
        os.write(fd, payload)
        os.fsync(fd)
    except BaseException:
        os.close(fd)
        with contextlib.suppress(OSError):
            tmp.unlink()
        raise
    os.close(fd)
    os.replace(str(tmp), str(path))


def _read_json_file(path: Path, max_bytes: int = 65_536) -> dict[str, Any] | None:
    try:
        st = path.stat()
        if not stat.S_ISREG(st.st_mode) or st.st_size > max_bytes:
            return None
        raw = path.read_bytes()
        parsed = json.loads(raw.decode("utf-8"))
        return parsed if isinstance(parsed, dict) else None
    except (OSError, ValueError):
        return None


def clean_text(value: Any, max_len: int) -> str:
    if not isinstance(value, str):
        return ""
    cleaned = CONTROL_CHARS_RE.sub(" ", value).strip()
    if len(cleaned) > max_len:
        cleaned = cleaned[: max_len - 1].rstrip() + "…"
    return cleaned


def clean_art_url(value: Any) -> str:
    if not isinstance(value, str):
        return ""
    url = value.strip()
    if not url or len(url) > 512 or CONTROL_CHARS_RE.search(url) or any(c.isspace() for c in url):
        return ""
    try:
        parts = urllib.parse.urlsplit(url)
    except ValueError:
        return ""
    if parts.scheme != "https":
        return ""
    if (parts.hostname or "").lower() not in ALLOWED_ART_HOSTS:
        return ""
    if parts.port is not None or parts.username is not None or parts.password is not None:
        return ""
    if not parts.path.startswith("/"):
        return ""
    return url


def pick_art_url(images: Any) -> str:
    if not isinstance(images, list):
        return ""
    candidates: list[tuple[int, str]] = []
    for entry in images[:10]:
        if not isinstance(entry, dict):
            continue
        url = clean_art_url(entry.get("url"))
        if not url:
            continue
        w = entry.get("width")
        width = w if isinstance(w, int) and 1 <= w <= 4096 else 300
        # Prefer medium cover art (~300px) for crisp 64x64 HiDPI rendering without fetching huge files.
        candidates.append((abs(width - 300), url))
    if not candidates:
        return ""
    candidates.sort(key=lambda pair: pair[0])
    return candidates[0][1]


def clamp_int(value: Any, low: int, high: int, default: int = 0) -> int:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return default
    iv = int(value)
    return max(low, min(high, iv))


def validate_client_id(value: str) -> str:
    cid = value.strip()
    if not CLIENT_ID_RE.match(cid):
        raise ValueError("Invalid Spotify Client ID (expected 16–64 alphanumeric characters).")
    return cid


def validate_device_id(value: str) -> str:
    did = value.strip()
    if not DEVICE_ID_RE.match(did):
        raise ValueError("Invalid Spotify device ID.")
    return did


def load_config() -> dict[str, str]:
    data = _read_json_file(_config_path())
    if not data:
        return {}
    cid = data.get("client_id")
    if not isinstance(cid, str) or not CLIENT_ID_RE.match(cid.strip()):
        return {}
    return {
        "client_id": cid.strip(),
        "redirect_uri": REDIRECT_URI,
    }


def save_config(client_id: str) -> None:
    cid = validate_client_id(client_id)
    _write_private_json(_config_path(), {"client_id": cid, "redirect_uri": REDIRECT_URI})


def _has_secret_tool() -> bool:
    return bool(shutil.which("secret-tool")) and not os.environ.get("SPOTIFY_CONNECT_NO_KEYRING")


def load_tokens() -> dict[str, Any] | None:
    if _has_secret_tool():
        try:
            res = subprocess.run(
                [
                    "secret-tool",
                    "lookup",
                    "service",
                    KEYRING_SERVICE,
                    "account",
                    KEYRING_ACCOUNT,
                ],
                capture_output=True,
                text=True,
                timeout=5,
                check=False,
            )
            if res.returncode == 0 and res.stdout.strip():
                parsed = json.loads(res.stdout)
                if isinstance(parsed, dict) and parsed.get("refresh_token"):
                    return parsed
        except (OSError, subprocess.SubprocessError, ValueError):
            pass

    parsed = _read_json_file(_token_fallback_path())
    if isinstance(parsed, dict) and (parsed.get("refresh_token") or parsed.get("access_token")):
        return parsed
    return None


def save_tokens(tokens: dict[str, Any]) -> str:
    clean = {
        "access_token": str(tokens.get("access_token") or ""),
        "refresh_token": str(tokens.get("refresh_token") or ""),
        "expires_at": float(tokens.get("expires_at") or 0),
        "scope": str(tokens.get("scope") or SCOPES),
    }
    payload = json.dumps(clean, sort_keys=True)
    if _has_secret_tool():
        try:
            res = subprocess.run(
                [
                    "secret-tool",
                    "store",
                    f"--label={KEYRING_LABEL}",
                    "service",
                    KEYRING_SERVICE,
                    "account",
                    KEYRING_ACCOUNT,
                ],
                input=payload,
                capture_output=True,
                text=True,
                timeout=5,
                check=False,
            )
            if res.returncode == 0:
                with contextlib.suppress(OSError):
                    _token_fallback_path().unlink()
                return "keyring"
        except (OSError, subprocess.SubprocessError):
            pass

    _write_private_json(_token_fallback_path(), clean)
    return "file"


def clear_tokens() -> None:
    if _has_secret_tool():
        with contextlib.suppress(OSError, subprocess.SubprocessError):
            subprocess.run(
                [
                    "secret-tool",
                    "clear",
                    "service",
                    KEYRING_SERVICE,
                    "account",
                    KEYRING_ACCOUNT,
                ],
                capture_output=True,
                timeout=5,
                check=False,
            )
    with contextlib.suppress(OSError):
        _token_fallback_path().unlink()


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise urllib.error.HTTPError(req.full_url, code, f"Unexpected redirect blocked ({code})", headers, fp)


_OPENER = urllib.request.build_opener(_NoRedirectHandler())


def _assert_allowed_url(url: str) -> None:
    parts = urllib.parse.urlsplit(url)
    if parts.scheme != "https" or (parts.hostname or "").lower() not in ALLOWED_API_HOSTS:
        raise ValueError(f"Blocked request to disallowed URL host: {parts.hostname!r}")


def _http_request(
    method: str,
    url: str,
    *,
    headers: dict[str, str] | None = None,
    body: bytes | None = None,
    timeout: int = HTTP_TIMEOUT_SEC,
) -> tuple[int, dict[str, str], bytes]:
    _assert_allowed_url(url)
    req_headers = {"User-Agent": "omarchy-spotify-connect/1.0", "Accept": "application/json"}
    if headers:
        req_headers.update(headers)
    req = urllib.request.Request(url, data=body, headers=req_headers, method=method)
    try:
        with _OPENER.open(req, timeout=timeout) as resp:
            status = int(getattr(resp, "status", 200))
            hdrs = {k.lower(): v for k, v in resp.headers.items()}
            data = resp.read(MAX_RESPONSE_BYTES + 1)
            if len(data) > MAX_RESPONSE_BYTES:
                raise ValueError("Response exceeded maximum allowed size.")
            return status, hdrs, data
    except urllib.error.HTTPError as err:
        hdrs = {k.lower(): v for k, v in (err.headers.items() if err.headers else [])}
        data = b""
        with contextlib.suppress(Exception):
            data = err.read(MAX_RESPONSE_BYTES)
        return int(err.code), hdrs, data


def _parse_json_bytes(data: bytes) -> dict[str, Any] | None:
    if not data or not data.strip():
        return None
    try:
        parsed = json.loads(data.decode("utf-8"))
        return parsed if isinstance(parsed, dict) else None
    except ValueError:
        return None


def _parse_retry_after(headers: dict[str, str]) -> int:
    raw = headers.get("retry-after", "").strip()
    try:
        val = int(float(raw))
    except ValueError:
        val = 30
    return max(5, min(300, val))


def _format_api_error(status: int, data: bytes) -> str:
    parsed = _parse_json_bytes(data)
    reason = ""
    msg = ""
    if parsed and isinstance(parsed.get("error"), dict):
        reason = str(parsed["error"].get("reason") or "").upper()
        msg = clean_text(parsed["error"].get("message"), 160)
    elif parsed and isinstance(parsed.get("error_description"), str):
        msg = clean_text(parsed.get("error_description"), 160)

    if status == 403 and reason == "PREMIUM_REQUIRED":
        return "Spotify Premium is required for playback controls."
    if status == 404 or reason == "NO_ACTIVE_DEVICE":
        return "No active Spotify device found."
    if status == 429:
        return "Rate limited by Spotify; backing off."
    if status == 401:
        return "Spotify session expired; please sign in again."
    return msg or f"Spotify API error ({status})."


def refresh_access_token(client_id: str, tokens: dict[str, Any]) -> tuple[dict[str, Any] | None, str, bool]:
    """Returns (new_tokens, error_message, auth_revoked)."""
    refresh_token = str(tokens.get("refresh_token") or "").strip()
    if not refresh_token:
        return None, "Missing refresh token; please sign in again.", True

    form = urllib.parse.urlencode(
        {
            "client_id": client_id,
            "grant_type": "refresh_token",
            "refresh_token": refresh_token,
        }
    ).encode("utf-8")
    try:
        status, _hdrs, data = _http_request(
            "POST",
            TOKEN_URL,
            headers={"Content-Type": "application/x-www-form-urlencoded"},
            body=form,
        )
    except (urllib.error.URLError, TimeoutError, ValueError, OSError) as exc:
        return None, clean_text(f"Network error refreshing token: {exc}", 160), False

    parsed = _parse_json_bytes(data)
    if status == 200 and parsed and isinstance(parsed.get("access_token"), str) and parsed["access_token"]:
        expires_in = clamp_int(parsed.get("expires_in"), 60, 86_400, 3600)
        # Spotify PKCE may rotate refresh_token; keep the existing one if omitted.
        next_refresh = str(parsed.get("refresh_token") or "").strip() or refresh_token
        updated = {
            "access_token": parsed["access_token"],
            "refresh_token": next_refresh,
            "expires_at": time.time() + expires_in,
            "scope": str(parsed.get("scope") or tokens.get("scope") or SCOPES),
        }
        save_tokens(updated)
        return updated, "", False

    err_code = str((parsed or {}).get("error") or "").lower()
    if status in (400, 401) and err_code in ("invalid_grant", "invalid_client"):
        clear_tokens()
        return None, "Spotify authorization expired or was revoked; please sign in again.", True
    return None, _format_api_error(status, data), False


def get_valid_access_token(client_id: str, *, force_refresh: bool = False) -> tuple[str | None, str, str]:
    """Returns (access_token, auth_state, error_message)."""
    with _token_lock():
        tokens = load_tokens()
        if not tokens:
            return None, "needs_auth", ""
        access = str(tokens.get("access_token") or "").strip()
        expires_at = float(tokens.get("expires_at") or 0)
        if not force_refresh and access and time.time() < expires_at - 90:
            return access, "ok", ""
        updated, err, revoked = refresh_access_token(client_id, tokens)
        if updated:
            return updated["access_token"], "ok", ""
        return None, ("needs_auth" if revoked else "ok"), err


def spotify_api(
    client_id: str,
    method: str,
    path: str,
    *,
    json_body: dict[str, Any] | None = None,
) -> tuple[int, dict[str, str], bytes, str, str]:
    """Returns (status, headers, body, auth_state, error_message)."""
    token, auth_state, err = get_valid_access_token(client_id, force_refresh=False)
    if not token:
        return 0, {}, b"", auth_state, err

    url = API_BASE + path
    body_bytes = json.dumps(json_body).encode("utf-8") if json_body is not None else None
    hdrs = {"Authorization": f"Bearer {token}"}
    if body_bytes is not None:
        hdrs["Content-Type"] = "application/json"

    try:
        status, resp_hdrs, data = _http_request(method, url, headers=hdrs, body=body_bytes)
    except (urllib.error.URLError, TimeoutError, ValueError, OSError) as exc:
        return 0, {}, b"", "ok", clean_text(f"Network error: {exc}", 160)

    if status == 401:
        token2, auth_state2, err2 = get_valid_access_token(client_id, force_refresh=True)
        if not token2:
            return 401, resp_hdrs, data, auth_state2, err2
        hdrs["Authorization"] = f"Bearer {token2}"
        try:
            status, resp_hdrs, data = _http_request(method, url, headers=hdrs, body=body_bytes)
        except (urllib.error.URLError, TimeoutError, ValueError, OSError) as exc:
            return 0, {}, b"", "ok", clean_text(f"Network error: {exc}", 160)

    return status, resp_hdrs, data, "ok", ""


def normalize_device(raw: Any) -> dict[str, Any] | None:
    if not isinstance(raw, dict):
        return None
    did = raw.get("id")
    clean_id = did.strip() if isinstance(did, str) and DEVICE_ID_RE.match(did.strip()) else ""
    name = clean_text(raw.get("name"), 120)
    if not name and not clean_id:
        return None
    vol_raw = raw.get("volume_percent")
    volume = clamp_int(vol_raw, 0, 100, -1) if vol_raw is not None else -1
    supports_vol = bool(raw.get("supports_volume", volume >= 0))
    return {
        "id": clean_id,
        "name": name or "Spotify Device",
        "type": clean_text(raw.get("type"), 40) or "Unknown",
        "volume": volume,
        "isActive": bool(raw.get("is_active", False)),
        "isRestricted": bool(raw.get("is_restricted", False)),
        "supportsVolume": supports_vol,
    }


def normalize_devices_payload(raw: Any) -> list[dict[str, Any]]:
    if not isinstance(raw, dict):
        return []
    entries = raw.get("devices")
    if not isinstance(entries, list):
        return []
    result: list[dict[str, Any]] = []
    for entry in entries:
        if len(result) >= MAX_DEVICES:
            break
        dev = normalize_device(entry)
        if dev:
            result.append(dev)
    return result


def empty_state(auth_state: str, error: str = "", retry_after: int = 0) -> dict[str, Any]:
    return {
        "authState": auth_state,
        "redirectUri": REDIRECT_URI,
        "hasPlayback": False,
        "isPlaying": False,
        "itemType": "",
        "title": "",
        "artist": "",
        "album": "",
        "artUrl": "",
        "progressMs": 0,
        "durationMs": 0,
        "shuffle": False,
        "repeat": "off",
        "device": None,
        "devices": [],
        "canPlay": False,
        "canPause": False,
        "canNext": False,
        "canPrev": False,
        "canShuffle": False,
        "canRepeat": False,
        "canSeek": False,
        "retryAfterSec": clamp_int(retry_after, 0, 300, 0),
        "error": clean_text(error, 200),
    }


def normalize_playback_payload(raw: Any, devices: list[dict[str, Any]] | None = None) -> dict[str, Any]:
    state = empty_state("ok")
    if devices is not None:
        state["devices"] = devices[:MAX_DEVICES]
    if not isinstance(raw, dict):
        return state

    device = normalize_device(raw.get("device"))
    state["device"] = device
    state["isPlaying"] = bool(raw.get("is_playing", False))
    state["shuffle"] = bool(raw.get("shuffle_state", False))
    rep = str(raw.get("repeat_state") or "off").lower()
    state["repeat"] = rep if rep in VALID_REPEAT else "off"

    item = raw.get("item")
    playing_type = str(raw.get("currently_playing_type") or "").lower()
    if isinstance(item, dict):
        item_type = str(item.get("type") or playing_type or "track").lower()
        state["itemType"] = item_type if item_type in ("track", "episode") else "track"
        state["title"] = clean_text(item.get("name"), 200)
        state["durationMs"] = clamp_int(item.get("duration_ms"), 0, MAX_DURATION_MS, 0)
        if state["itemType"] == "episode":
            show = item.get("show") if isinstance(item.get("show"), dict) else {}
            state["artist"] = clean_text(show.get("name") or show.get("publisher"), 200)
            state["album"] = clean_text(show.get("publisher") if show.get("name") else "", 200)
            state["artUrl"] = pick_art_url(item.get("images")) or pick_art_url(show.get("images"))
        else:
            artists_raw = item.get("artists")
            names: list[str] = []
            if isinstance(artists_raw, list):
                for a in artists_raw[:8]:
                    if isinstance(a, dict):
                        nm = clean_text(a.get("name"), 80)
                        if nm:
                            names.append(nm)
            state["artist"] = clean_text(", ".join(names), 200)
            album = item.get("album") if isinstance(item.get("album"), dict) else {}
            state["album"] = clean_text(album.get("name"), 200)
            state["artUrl"] = pick_art_url(album.get("images"))
    elif playing_type == "ad":
        state["itemType"] = "ad"
        state["title"] = "Advertisement"

    progress = clamp_int(raw.get("progress_ms"), 0, MAX_DURATION_MS, 0)
    if state["durationMs"] > 0:
        progress = min(progress, state["durationMs"])
    state["progressMs"] = progress
    state["hasPlayback"] = bool(state["title"] or state["artist"] or (device is not None and state["isPlaying"]))

    actions = raw.get("actions") if isinstance(raw.get("actions"), dict) else {}
    disallows = actions.get("disallows") if isinstance(actions.get("disallows"), dict) else {}
    restricted = bool(device and device.get("isRestricted"))
    state["canPlay"] = not restricted and not bool(disallows.get("resuming", False))
    state["canPause"] = not restricted and not bool(disallows.get("pausing", False))
    state["canNext"] = not restricted and not bool(disallows.get("skipping_next", False))
    state["canPrev"] = not restricted and not bool(disallows.get("skipping_prev", False))
    state["canShuffle"] = not restricted and not bool(disallows.get("toggling_shuffle", False))
    state["canRepeat"] = not restricted and not (
        bool(disallows.get("toggling_repeat_context", False))
        and bool(disallows.get("toggling_repeat_track", False))
    )
    state["canSeek"] = not restricted and not bool(disallows.get("seeking", False))
    return state


def _emit(payload: dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def cmd_status(with_devices: bool) -> int:
    cfg = load_config()
    if not cfg:
        _emit(empty_state("unconfigured"))
        return 0

    client_id = cfg["client_id"]
    status, hdrs, data, auth_state, err = spotify_api(
        client_id, "GET", "/me/player?additional_types=track,episode"
    )
    if auth_state != "ok":
        _emit(empty_state(auth_state, err))
        return 0
    if status == 0:
        _emit(empty_state("ok", err))
        return 0
    if status == 429:
        _emit(empty_state("ok", _format_api_error(status, data), _parse_retry_after(hdrs)))
        return 0

    devices: list[dict[str, Any]] = []
    dev_err = ""
    if with_devices:
        ds, dhdrs, ddata, dauth, derr = spotify_api(client_id, "GET", "/me/player/devices")
        if dauth == "ok" and ds == 200:
            devices = normalize_devices_payload(_parse_json_bytes(ddata))
        elif ds == 429:
            _emit(empty_state("ok", _format_api_error(ds, ddata), _parse_retry_after(dhdrs)))
            return 0
        elif derr:
            dev_err = derr

    if status == 204 or not data.strip():
        out = empty_state("ok", dev_err)
        out["devices"] = devices
        _emit(out)
        return 0
    if status == 200:
        out = normalize_playback_payload(_parse_json_bytes(data), devices)
        if dev_err:
            out["error"] = clean_text(dev_err, 200)
        _emit(out)
        return 0

    _emit(empty_state("ok", _format_api_error(status, data)))
    return 0


def cmd_action(method: str, path: str, *, json_body: dict[str, Any] | None = None) -> int:
    cfg = load_config()
    if not cfg:
        _emit({"ok": False, "authState": "unconfigured", "retryAfterSec": 0, "error": "Spotify Connect is not configured."})
        return 0
    status, hdrs, data, auth_state, err = spotify_api(cfg["client_id"], method, path, json_body=json_body)
    if auth_state != "ok":
        _emit({"ok": False, "authState": auth_state, "retryAfterSec": 0, "error": clean_text(err, 200)})
        return 0
    if status in (200, 202, 204):
        _emit({"ok": True, "authState": "ok", "retryAfterSec": 0, "error": ""})
        return 0
    if status == 429:
        _emit({"ok": False, "authState": "ok", "retryAfterSec": _parse_retry_after(hdrs), "error": _format_api_error(status, data)})
        return 0
    msg = err if status == 0 else _format_api_error(status, data)
    _emit({"ok": False, "authState": "ok", "retryAfterSec": 0, "error": clean_text(msg, 200)})
    return 0


def cmd_toggle() -> int:
    cfg = load_config()
    if not cfg:
        _emit({"ok": False, "authState": "unconfigured", "retryAfterSec": 0, "error": "Spotify Connect is not configured."})
        return 0
    status, hdrs, data, auth_state, err = spotify_api(cfg["client_id"], "GET", "/me/player")
    if auth_state != "ok":
        _emit({"ok": False, "authState": auth_state, "retryAfterSec": 0, "error": clean_text(err, 200)})
        return 0
    if status == 429:
        _emit({"ok": False, "authState": "ok", "retryAfterSec": _parse_retry_after(hdrs), "error": _format_api_error(status, data)})
        return 0
    if status == 200:
        parsed = _parse_json_bytes(data) or {}
        endpoint = "/me/player/pause" if parsed.get("is_playing") else "/me/player/play"
        return cmd_action("PUT", endpoint)
    if status == 204:
        return cmd_action("PUT", "/me/player/play")
    msg = err if status == 0 else _format_api_error(status, data)
    _emit({"ok": False, "authState": "ok", "retryAfterSec": 0, "error": clean_text(msg, 200)})
    return 0


def _notify_shell_refresh() -> None:
    shell_bin = shutil.which("omarchy-shell")
    if not shell_bin:
        return
    with contextlib.suppress(OSError, subprocess.SubprocessError):
        subprocess.run([shell_bin, "-q", "chriswilson.spotify", "refresh"], timeout=3, check=False)


def _open_browser(url: str) -> bool:
    for candidate in ("omarchy-launch-browser", "xdg-open"):
        exe = shutil.which(candidate)
        if exe:
            try:
                subprocess.Popen(
                    [exe, url],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    start_new_session=True,
                )
                return True
            except OSError:
                continue
    return False


class _LoopbackServer(http.server.HTTPServer):
    allow_reuse_address = True


def _build_pkce() -> tuple[str, str]:
    verifier = secrets.token_urlsafe(48)
    digest = hashlib.sha256(verifier.encode("ascii")).digest()
    challenge = base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")
    return verifier, challenge


def cmd_auth(client_id_arg: str | None, client_id_file: str | None, no_open: bool, timeout_sec: int) -> int:
    raw_cid = ""
    if client_id_file:
        raw_cid = Path(client_id_file).read_text(encoding="utf-8").strip()
    elif client_id_arg:
        raw_cid = client_id_arg.strip()
    else:
        raw_cid = load_config().get("client_id", "")

    if not raw_cid:
        if sys.stdin.isatty():
            print("Create an app at https://developer.spotify.com/dashboard")
            print(f"Add Redirect URI: {REDIRECT_URI}")
            print()
            raw_cid = input("Spotify Client ID: ").strip()
        else:
            sys.stderr.write("No Spotify Client ID configured. Pass --client-id-file or --client-id.\n")
            return 1

    try:
        client_id = validate_client_id(raw_cid)
    except ValueError as exc:
        sys.stderr.write(f"{exc}\n")
        return 1

    save_config(client_id)
    verifier, challenge = _build_pkce()
    expected_state = secrets.token_urlsafe(24)

    params = urllib.parse.urlencode(
        {
            "response_type": "code",
            "client_id": client_id,
            "scope": SCOPES,
            "code_challenge_method": "S256",
            "code_challenge": challenge,
            "redirect_uri": REDIRECT_URI,
            "state": expected_state,
        }
    )
    authorize_url = f"{AUTH_URL}?{params}"

    result: dict[str, str] = {}

    class CallbackHandler(http.server.BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
            return

        def _send_html(self, code: int, title: str, body: str) -> None:
            page = (
                "<!doctype html><meta charset='utf-8'>"
                f"<title>{html.escape(title)}</title>"
                "<style>body{font-family:system-ui,sans-serif;background:#111;color:#eee;"
                "display:flex;align-items:center;justify-content:center;min-height:100vh;margin:0}"
                ".card{max-width:420px;padding:28px;border:1px solid #333;border-radius:12px;"
                "background:#1a1a1a}h1{font-size:18px;margin:0 0 8px}p{color:#bbb;margin:0;line-height:1.5}</style>"
                f"<div class='card'><h1>{html.escape(title)}</h1><p>{html.escape(body)}</p></div>"
            ).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(page)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(page)

        def do_GET(self) -> None:  # noqa: N802
            parsed = urllib.parse.urlsplit(self.path)
            if parsed.path != REDIRECT_PATH:
                self._send_html(404, "Not found", "Expected the Spotify OAuth callback path.")
                return
            qs = urllib.parse.parse_qs(parsed.query, keep_blank_values=False)
            got_state = (qs.get("state") or [""])[0]
            if not got_state or not hmac.compare_digest(got_state, expected_state):
                result["error"] = "OAuth state mismatch."
                self._send_html(400, "Sign-in rejected", "State mismatch. Please retry from Omarchy.")
                return
            if "error" in qs:
                err_val = clean_text((qs.get("error") or ["access_denied"])[0], 120)
                result["error"] = err_val
                self._send_html(400, "Spotify sign-in canceled", f"Spotify returned: {err_val}")
                return
            code = (qs.get("code") or [""])[0].strip()
            if not code:
                result["error"] = "Missing authorization code."
                self._send_html(400, "Missing code", "Spotify did not return an authorization code.")
                return
            result["code"] = code
            self._send_html(
                200,
                "Spotify Connect linked",
                "You can close this tab and return to Omarchy. Your top bar widget will update automatically.",
            )

    try:
        server = _LoopbackServer((REDIRECT_HOST, REDIRECT_PORT), CallbackHandler)
    except OSError as exc:
        sys.stderr.write(f"Could not bind {REDIRECT_HOST}:{REDIRECT_PORT}: {exc}\n")
        return 1

    server.timeout = 1.0
    deadline = time.monotonic() + max(30, min(900, timeout_sec))

    print(f"Listening on {REDIRECT_URI}")
    print(f"Authorize URL: {authorize_url}", flush=True)
    if not no_open:
        _open_browser(authorize_url)

    try:
        while not result and time.monotonic() < deadline:
            server.handle_request()
    finally:
        server.server_close()

    if "error" in result:
        sys.stderr.write(f"Authorization failed: {result['error']}\n")
        return 1
    if "code" not in result:
        sys.stderr.write("Timed out waiting for Spotify OAuth callback.\n")
        return 1

    form = urllib.parse.urlencode(
        {
            "client_id": client_id,
            "grant_type": "authorization_code",
            "code": result["code"],
            "redirect_uri": REDIRECT_URI,
            "code_verifier": verifier,
        }
    ).encode("utf-8")
    try:
        status, _hdrs, data = _http_request(
            "POST",
            TOKEN_URL,
            headers={"Content-Type": "application/x-www-form-urlencoded"},
            body=form,
        )
    except (urllib.error.URLError, TimeoutError, ValueError, OSError) as exc:
        sys.stderr.write(f"Token exchange failed: {exc}\n")
        return 1

    parsed = _parse_json_bytes(data)
    if status != 200 or not parsed or not parsed.get("access_token") or not parsed.get("refresh_token"):
        sys.stderr.write(f"Token exchange error: {_format_api_error(status, data)}\n")
        return 1

    expires_in = clamp_int(parsed.get("expires_in"), 60, 86_400, 3600)
    with _token_lock():
        backend = save_tokens(
            {
                "access_token": parsed["access_token"],
                "refresh_token": parsed["refresh_token"],
                "expires_at": time.time() + expires_in,
                "scope": str(parsed.get("scope") or SCOPES),
            }
        )
    _notify_shell_refresh()
    print(f"Spotify Connect authorized (tokens saved via {backend}).", flush=True)
    return 0


def cmd_save_client_id(file_path: str | None, value: str | None) -> int:
    raw = Path(file_path).read_text(encoding="utf-8").strip() if file_path else (value or "").strip()
    try:
        save_config(raw)
    except ValueError as exc:
        sys.stderr.write(f"{exc}\n")
        return 1
    _notify_shell_refresh()
    print("Saved Spotify Client ID.")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Spotify Connect Web API helper for Omarchy.")
    sub = parser.add_subparsers(dest="command", required=True)

    p_status = sub.add_parser("status")
    p_status.add_argument("--with-devices", action="store_true")

    sub.add_parser("play")
    sub.add_parser("pause")
    sub.add_parser("toggle")
    sub.add_parser("next")
    sub.add_parser("previous")

    p_transfer = sub.add_parser("transfer")
    p_transfer.add_argument("device_id")
    p_transfer.add_argument("--play", action="store_true")

    p_vol = sub.add_parser("volume")
    p_vol.add_argument("percent", type=int)

    p_seek = sub.add_parser("seek")
    p_seek.add_argument("position_ms", type=int)

    p_shuf = sub.add_parser("shuffle")
    p_shuf.add_argument("state", choices=("on", "off"))

    p_rep = sub.add_parser("repeat")
    p_rep.add_argument("state", choices=("off", "context", "track"))

    p_auth = sub.add_parser("auth")
    p_auth.add_argument("--client-id")
    p_auth.add_argument("--client-id-file")
    p_auth.add_argument("--no-open", action="store_true")
    p_auth.add_argument("--timeout", type=int, default=300)

    p_save = sub.add_parser("save-client-id")
    p_save.add_argument("--file")
    p_save.add_argument("--value")

    sub.add_parser("logout")

    args = parser.parse_args(argv)

    if args.command == "status":
        return cmd_status(args.with_devices)
    if args.command == "play":
        return cmd_action("PUT", "/me/player/play")
    if args.command == "pause":
        return cmd_action("PUT", "/me/player/pause")
    if args.command == "toggle":
        return cmd_toggle()
    if args.command == "next":
        return cmd_action("POST", "/me/player/next")
    if args.command == "previous":
        return cmd_action("POST", "/me/player/previous")
    if args.command == "transfer":
        try:
            did = validate_device_id(args.device_id)
        except ValueError as exc:
            _emit({"ok": False, "authState": "ok", "retryAfterSec": 0, "error": str(exc)})
            return 0
        return cmd_action("PUT", "/me/player", json_body={"device_ids": [did], "play": bool(args.play)})
    if args.command == "volume":
        pct = clamp_int(args.percent, 0, 100, 50)
        return cmd_action("PUT", f"/me/player/volume?volume_percent={pct}")
    if args.command == "seek":
        pos = clamp_int(args.position_ms, 0, MAX_DURATION_MS, 0)
        return cmd_action("PUT", f"/me/player/seek?position_ms={pos}")
    if args.command == "shuffle":
        flag = "true" if args.state == "on" else "false"
        return cmd_action("PUT", f"/me/player/shuffle?state={flag}")
    if args.command == "repeat":
        return cmd_action("PUT", f"/me/player/repeat?state={args.state}")
    if args.command == "auth":
        return cmd_auth(args.client_id, args.client_id_file, args.no_open, args.timeout)
    if args.command == "save-client-id":
        return cmd_save_client_id(args.file, args.value)
    if args.command == "logout":
        with _token_lock():
            clear_tokens()
        _notify_shell_refresh()
        _emit({"ok": True, "authState": "needs_auth", "retryAfterSec": 0, "error": ""})
        return 0
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
