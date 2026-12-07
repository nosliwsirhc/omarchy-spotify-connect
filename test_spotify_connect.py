#!/usr/bin/env python3
"""Unit and UI-safety regression tests for chriswilson.spotify."""

from __future__ import annotations

import importlib.util
import json
import os
import stat
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

PLUGIN_DIR = Path(__file__).resolve().parent
HELPER_PATH = PLUGIN_DIR / "spotify-connect.py"
MODEL_JS_PATH = PLUGIN_DIR / "SpotifyModel.js"


def load_helper():
    spec = importlib.util.spec_from_file_location("spotify_connect_helper", HELPER_PATH)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


sc = load_helper()


class TestSanitizationAndBounds(unittest.TestCase):
    def test_clean_text_strips_controls_and_truncates(self):
        self.assertEqual(sc.clean_text("hello\n\tworld\x00!", 50), "hello world !")
        out = sc.clean_text("a" * 300, 20)
        self.assertEqual(len(out), 20)
        self.assertTrue(out.endswith("…"))
        self.assertEqual(sc.clean_text(123, 20), "")

    def test_art_url_allowlist(self):
        good = "https://i.scdn.co/image/ab67616d00001e02abcdef"
        mosaic = "https://mosaic.scdn.co/300/abc"
        self.assertEqual(sc.clean_art_url(good), good)
        self.assertEqual(sc.clean_art_url(mosaic), mosaic)
        for bad in (
            "http://i.scdn.co/image/foo",
            "https://evil.example/image/foo",
            "https://i.scdn.co.evil.example/foo",
            "https://user:pass@i.scdn.co/image/foo",
            "https://i.scdn.co:8443/image/foo",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "https://i.scdn.co/image/foo bar",
            "https://i.scdn.co/image/" + ("a" * 600),
        ):
            self.assertEqual(sc.clean_art_url(bad), "", f"should reject {bad!r}")

    def test_pick_art_url_prefers_medium_and_skips_untrusted(self):
        images = [
            {"url": "https://evil.example/300.jpg", "width": 300},
            {"url": "https://i.scdn.co/image/large", "width": 640},
            {"url": "https://i.scdn.co/image/med", "width": 300},
            {"url": "https://i.scdn.co/image/small", "width": 64},
        ]
        self.assertEqual(sc.pick_art_url(images), "https://i.scdn.co/image/med")

    def test_disallowed_api_host_blocked(self):
        with self.assertRaises(ValueError):
            sc._assert_allowed_url("https://example.invalid/v1/me/player")
        with self.assertRaises(ValueError):
            sc._assert_allowed_url("http://api.spotify.com/v1/me/player")

    def test_client_and_device_id_validation(self):
        self.assertEqual(sc.validate_client_id("a1b2c3d4e5f60718293a4b5c6d7e8f90"), "a1b2c3d4e5f60718293a4b5c6d7e8f90")
        for bad in ("short", "bad id with spaces", "../etc/passwd", "abc;rm -rf /"):
            with self.assertRaises(ValueError):
                sc.validate_client_id(bad)
        self.assertEqual(sc.validate_device_id("dev_123-ABC"), "dev_123-ABC")
        for bad in ("", "dev id", "dev/../../x", "a" * 200):
            with self.assertRaises(ValueError):
                sc.validate_device_id(bad)

    def test_devices_collection_capped(self):
        raw = {"devices": [{"id": f"dev_{i}", "name": f"Speaker {i}", "type": "Speaker", "volume_percent": 500} for i in range(40)]}
        devices = sc.normalize_devices_payload(raw)
        self.assertEqual(len(devices), sc.MAX_DEVICES)
        self.assertEqual(devices[0]["volume"], 100)

    def test_normalize_track_and_episode_and_disallows(self):
        track_payload = {
            "is_playing": True,
            "shuffle_state": True,
            "repeat_state": "context",
            "progress_ms": 999_999,
            "device": {
                "id": "sonos_1",
                "name": "Living Room <img src='https://example.invalid/x'>",
                "type": "Speaker",
                "volume_percent": 42,
                "is_active": True,
                "is_restricted": False,
                "supports_volume": True,
            },
            "item": {
                "type": "track",
                "name": "<b>Track</b> & Chill",
                "duration_ms": 180_000,
                "artists": [{"name": "Artist One"}, {"name": "Artist Two"}],
                "album": {
                    "name": "Album Name",
                    "images": [{"url": "https://i.scdn.co/image/art300", "width": 300}],
                },
            },
            "actions": {"disallows": {"skipping_prev": True}},
        }
        st = sc.normalize_playback_payload(track_payload)
        self.assertTrue(st["hasPlayback"])
        self.assertTrue(st["isPlaying"])
        self.assertEqual(st["progressMs"], 180_000)
        self.assertEqual(st["artist"], "Artist One, Artist Two")
        self.assertEqual(st["artUrl"], "https://i.scdn.co/image/art300")
        self.assertFalse(st["canPrev"])
        self.assertTrue(st["canNext"])
        self.assertTrue(st["canSeek"])

        ep_payload = {
            "is_playing": False,
            "device": {"id": "phone_1", "name": "iPhone", "type": "Smartphone", "is_restricted": True},
            "item": {
                "type": "episode",
                "name": "Episode 42",
                "duration_ms": 3600_000,
                "show": {"name": "My Podcast", "publisher": "Pub", "images": [{"url": "https://i.scdn.co/image/ep", "width": 300}]},
            },
        }
        ep = sc.normalize_playback_payload(ep_payload)
        self.assertEqual(ep["itemType"], "episode")
        self.assertEqual(ep["artist"], "My Podcast")
        self.assertEqual(ep["album"], "Pub")
        self.assertFalse(ep["canPlay"])
        self.assertFalse(ep["canNext"])

    def test_private_file_permissions_and_refresh_token_preservation(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = {
                "XDG_CONFIG_HOME": str(Path(tmp) / "cfg"),
                "XDG_STATE_HOME": str(Path(tmp) / "state"),
                "XDG_RUNTIME_DIR": str(Path(tmp) / "run"),
                "SPOTIFY_CONNECT_NO_KEYRING": "1",
            }
            Path(env["XDG_RUNTIME_DIR"]).mkdir()
            with mock.patch.dict(os.environ, env, clear=False):
                sc.save_config("a1b2c3d4e5f60718293a4b5c6d7e8f90")
                cfg_mode = stat.S_IMODE(sc._config_path().stat().st_mode)
                self.assertEqual(cfg_mode, 0o600)

                old_tokens = {
                    "access_token": "expired",
                    "refresh_token": "keep-me-rt",
                    "expires_at": time.time() - 10,
                }
                sc.save_tokens(old_tokens)
                tok_mode = stat.S_IMODE(sc._token_fallback_path().stat().st_mode)
                self.assertEqual(tok_mode, 0o600)

                fake_resp = json.dumps({"access_token": "fresh-at", "expires_in": 3600}).encode()
                with mock.patch.object(sc, "_http_request", return_value=(200, {}, fake_resp)):
                    updated, err, revoked = sc.refresh_access_token("a1b2c3d4e5f60718293a4b5c6d7e8f90", old_tokens)
                self.assertEqual(err, "")
                self.assertFalse(revoked)
                assert updated is not None
                self.assertEqual(updated["access_token"], "fresh-at")
                self.assertEqual(updated["refresh_token"], "keep-me-rt")

                # When Spotify rotates the refresh token, the new one must be saved.
                fake_rot = json.dumps({"access_token": "fresh-2", "refresh_token": "rotated-rt", "expires_in": 3600}).encode()
                with mock.patch.object(sc, "_http_request", return_value=(200, {}, fake_rot)):
                    updated2, _err2, _rev2 = sc.refresh_access_token("a1b2c3d4e5f60718293a4b5c6d7e8f90", updated)
                assert updated2 is not None
                self.assertEqual(updated2["refresh_token"], "rotated-rt")

                # Revoked refresh token clears stored tokens.
                fake_bad = json.dumps({"error": "invalid_grant"}).encode()
                with mock.patch.object(sc, "_http_request", return_value=(400, {}, fake_bad)):
                    updated3, _err3, revoked3 = sc.refresh_access_token("a1b2c3d4e5f60718293a4b5c6d7e8f90", updated2)
                self.assertIsNone(updated3)
                self.assertTrue(revoked3)
                self.assertIsNone(sc.load_tokens())

    def test_retry_after_clamping(self):
        self.assertEqual(sc._parse_retry_after({"retry-after": "1"}), 5)
        self.assertEqual(sc._parse_retry_after({"retry-after": "45"}), 45)
        self.assertEqual(sc._parse_retry_after({"retry-after": "9999"}), 300)
        self.assertEqual(sc._parse_retry_after({}), 30)


class TestSpotifyModelJs(unittest.TestCase):
    def test_js_markup_neutralization_and_state_validation(self):
        js_src = MODEL_JS_PATH.read_text(encoding="utf-8").replace(".pragma library", "")
        harness = js_src + r"""
const assert = (cond, msg) => { if (!cond) throw new Error(msg); };

const attack = '<img src="https://example.invalid/tracker"> & <b>R&B</b>\n\u202eevil';
const safe = neutralizeMarkup(attack);
assert(!safe.includes('<') && !safe.includes('>'), 'angle brackets must be neutralized: ' + safe);
assert(safe.includes('R&B'), 'ampersand preserved for plain text: ' + safe);
assert(!safe.includes('\n') && !safe.includes('\u202e'), 'control and bidi chars stripped');

assert(allowedArtUrl('https://i.scdn.co/image/abc123') === 'https://i.scdn.co/image/abc123', 'valid art');
assert(allowedArtUrl('https://example.invalid/tracker.png') === '', 'invalid art host');
assert(allowedArtUrl('https://i.scdn.co@evil.example/x.png') === '', 'userinfo rejected');

assert(formatTime(0) === '0:00', 'format 0');
assert(formatTime(65000) === '1:05', 'format 1:05');
assert(formatTime(3661000) === '1:01:01', 'format 1:01:01');
assert(formatTime(-5000) === '0:00', 'negative clamped');

const badState = validateState({
  authState: 'bogus',
  title: '<script>x</script>',
  artUrl: 'http://evil.invalid/x.png',
  durationMs: 100000,
  progressMs: 500000,
  devices: Array.from({ length: 30 }, (_, i) => ({ id: 'd' + i, name: 'Dev ' + i, volume: 150 }))
});
assert(badState.authState === 'unconfigured', 'invalid authState normalized');
assert(badState.artUrl === '', 'evil artUrl cleared');
assert(badState.progressMs === 100000, 'progress clamped to duration');
assert(badState.devices.length === 20, 'devices capped at 20');
assert(badState.devices[0].volume === 100, 'volume clamped');

assert(nextPollIntervalMs(5, 'unconfigured', false, false, false, 0, true, false) === 0, 'no poll when unconfigured');
assert(nextPollIntervalMs(5, 'ok', true, true, false, 0, false, false) === 0, 'no poll when autoRefresh disabled');
assert(nextPollIntervalMs(5, 'ok', true, true, false, 0, true, true) === 0, 'no poll when locked');
assert(nextPollIntervalMs(5, 'ok', true, true, false, 45, true, false) === 45000, 'respect retryAfter');
assert(nextPollIntervalMs(5, 'ok', true, true, false, 0, true, false) === 5000, 'playing interval');
assert(nextPollIntervalMs(5, 'ok', true, false, false, 0, true, false) === 12000, 'paused backoff');
assert(nextPollIntervalMs(5, 'ok', false, false, false, 0, true, false) === 15000, 'idle backoff');
assert(nextPollIntervalMs(10, 'ok', true, true, true, 0, true, false) === 4000, 'popup interval');
assert(volumeGlyph(0) === '\u{F0581}', 'vol mute');
assert(volumeGlyph(20) === '\u{F057F}', 'vol low');
assert(volumeGlyph(50) === '\u{F0580}', 'vol mid');
assert(volumeGlyph(90) === '\u{F057E}', 'vol high');
assert(repeatGlyph('track') === '\u{F0458}', 'repeat once');
assert(repeatGlyph('context') === '\u{F0456}', 'repeat context');
assert(isLightRgb(0.9, 0.85, 0.7) === true, 'light accent');
assert(isLightRgb(0.1, 0.12, 0.18) === false, 'dark accent');
console.log('JS_OK');
"""
        res = subprocess.run(["node", "-e", harness], capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("JS_OK", res.stdout)

    def test_qml_texts_use_plain_text_and_tooltips_neutralized(self):
        import re
        total_blocks = 0
        for qml_path in sorted(PLUGIN_DIR.glob("*.qml")):
            src = qml_path.read_text(encoding="utf-8")
            blocks = list(re.finditer(r"\bText\s*\{", src))
            total_blocks += len(blocks)
            for m in blocks:
                snippet = src[m.start() : m.start() + 300]
                self.assertIn(
                    "textFormat: Text.PlainText",
                    snippet,
                    f"{qml_path.name}: Text block missing PlainText: {snippet[:80]!r}",
                )
            for line in src.splitlines():
                if "showTooltip(" in line:
                    self.assertIn(
                        "SpotifyModel.neutralizeMarkup",
                        line,
                        f"{qml_path.name}: Unneutralized tooltip call: {line!r}",
                    )
        self.assertGreater(total_blocks, 0)


if __name__ == "__main__":
    unittest.main()
