.pragma library

var MAX_DEVICES = 20
var MAX_DURATION_MS = 86400000
var REDIRECT_URI = "http://127.0.0.1:43821/callback"
var ALLOWED_ART_RE = /^https:\/\/(i|mosaic)\.scdn\.co\/[^\s\x00-\x1f\x7f]+$/i
var DEVICE_ID_RE = /^[A-Za-z0-9_-]{1,128}$/

function cleanPlain(value, maxLen) {
  var limit = (typeof maxLen === "number" && maxLen > 0) ? maxLen : 200
  if (typeof value !== "string") return ""
  var s = value.replace(/[\x00-\x1f\x7f]+/g, " ").trim()
  if (s.length > limit) s = s.slice(0, limit - 1).replace(/\s+$/, "") + "\u2026"
  return s
}

function neutralizeMarkup(value, maxLen) {
  var limit = (typeof maxLen === "number" && maxLen > 0) ? maxLen : 240
  var s = value === null || value === undefined ? "" : String(value)
  s = s.replace(/[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]+/g, " ").trim()
  // Replace angle brackets so Qt Text.AutoText never parses HTML tags such as
  // <img src=...> while keeping ampersands readable in Text.PlainText sinks.
  s = s.replace(/</g, "\u2039").replace(/>/g, "\u203a")
  if (s.length > limit) s = s.slice(0, limit - 1).replace(/\s+$/, "") + "\u2026"
  return s
}

function allowedArtUrl(value) {
  if (typeof value !== "string") return ""
  var url = value.trim()
  if (!url || url.length > 512) return ""
  if (!ALLOWED_ART_RE.test(url)) return ""
  if (url.indexOf("@") !== -1) return ""
  return url
}

function clampInt(value, low, high, fallback) {
  if (typeof value !== "number" || !isFinite(value)) return fallback
  var n = Math.floor(value)
  if (n < low) return low
  if (n > high) return high
  return n
}

function sanitizeDevice(raw) {
  if (!raw || typeof raw !== "object") return null
  var id = typeof raw.id === "string" && DEVICE_ID_RE.test(raw.id.trim()) ? raw.id.trim() : ""
  var name = cleanPlain(raw.name, 120)
  if (!name && !id) return null
  var vol = (typeof raw.volume === "number" && isFinite(raw.volume) && raw.volume >= 0)
    ? clampInt(raw.volume, 0, 100, -1) : -1
  return {
    id: id,
    name: name || "Spotify Device",
    type: cleanPlain(raw.type, 40) || "Unknown",
    volume: vol,
    isActive: !!raw.isActive,
    isRestricted: !!raw.isRestricted,
    supportsVolume: raw.supportsVolume === undefined ? vol >= 0 : !!raw.supportsVolume
  }
}

function defaultState(authState) {
  return {
    authState: authState || "unconfigured",
    redirectUri: REDIRECT_URI,
    hasPlayback: false,
    isPlaying: false,
    itemType: "",
    title: "",
    artist: "",
    album: "",
    artUrl: "",
    progressMs: 0,
    durationMs: 0,
    shuffle: false,
    repeat: "off",
    device: null,
    devices: [],
    canPlay: false,
    canPause: false,
    canNext: false,
    canPrev: false,
    canShuffle: false,
    canRepeat: false,
    canSeek: false,
    retryAfterSec: 0,
    error: ""
  }
}

function validateState(raw) {
  if (!raw || typeof raw !== "object") return defaultState("unconfigured")
  var auth = raw.authState
  if (auth !== "ok" && auth !== "unconfigured" && auth !== "needs_auth") {
    auth = "unconfigured"
  }
  var out = defaultState(auth)
  var rep = String(raw.repeat || "off").toLowerCase()
  out.repeat = (rep === "context" || rep === "track") ? rep : "off"
  out.isPlaying = !!raw.isPlaying
  out.shuffle = !!raw.shuffle
  var it = String(raw.itemType || "").toLowerCase()
  out.itemType = (it === "track" || it === "episode" || it === "ad") ? it : ""
  out.title = cleanPlain(raw.title, 200)
  out.artist = cleanPlain(raw.artist, 200)
  out.album = cleanPlain(raw.album, 200)
  out.artUrl = allowedArtUrl(raw.artUrl)
  out.durationMs = clampInt(raw.durationMs, 0, MAX_DURATION_MS, 0)
  out.progressMs = clampInt(raw.progressMs, 0, out.durationMs > 0 ? out.durationMs : MAX_DURATION_MS, 0)
  out.device = sanitizeDevice(raw.device)
  var list = []
  if (Array.isArray(raw.devices)) {
    for (var i = 0; i < raw.devices.length && list.length < MAX_DEVICES; i++) {
      var d = sanitizeDevice(raw.devices[i])
      if (d) list.push(d)
    }
  }
  out.devices = list
  out.hasPlayback = !!(raw.hasPlayback && (out.title || out.artist || (out.device && out.isPlaying)))
  out.canPlay = !!raw.canPlay
  out.canPause = !!raw.canPause
  out.canNext = !!raw.canNext
  out.canPrev = !!raw.canPrev
  out.canShuffle = !!raw.canShuffle
  out.canRepeat = !!raw.canRepeat
  out.canSeek = raw.canSeek === undefined ? out.durationMs > 0 : !!raw.canSeek
  out.retryAfterSec = clampInt(raw.retryAfterSec, 0, 300, 0)
  out.error = cleanPlain(raw.error, 200)
  return out
}

function formatTime(ms) {
  var totalSec = Math.max(0, Math.floor((typeof ms === "number" && isFinite(ms) ? ms : 0) / 1000))
  var hours = Math.floor(totalSec / 3600)
  var mins = Math.floor((totalSec % 3600) / 60)
  var secs = totalSec % 60
  var secStr = secs < 10 ? "0" + secs : String(secs)
  if (hours > 0) {
    var minStr = mins < 10 ? "0" + mins : String(mins)
    return hours + ":" + minStr + ":" + secStr
  }
  return mins + ":" + secStr
}

function deviceGlyph(type) {
  var t = String(type || "").toLowerCase()
  if (t === "computer") return "\u{F0322}"
  if (t === "smartphone" || t === "tablet") return "\u{F011C}"
  if (t === "speaker" || t === "avr" || t === "stb" || t === "audiodongle") return "\u{F04C3}"
  if (t === "tv") return "\u{F0502}"
  if (t === "castaudio" || t === "castvideo") return "\u{F0118}"
  return "\u{F0FB0}"
}

function nextRepeatState(current) {
  if (current === "off") return "context"
  if (current === "context") return "track"
  return "off"
}

function repeatGlyph(mode) {
  return mode === "track" ? "\u{F0458}" : "\u{F0456}"
}

function volumeGlyph(volume) {
  var v = clampInt(volume, 0, 100, 0)
  if (v <= 0) return "\u{F0581}"
  if (v <= 33) return "\u{F057F}"
  if (v <= 66) return "\u{F0580}"
  return "\u{F057E}"
}

function isLightRgb(r, g, b) {
  return (0.2126 * r + 0.7152 * g + 0.0722 * b) > 0.52
}

function nextPollIntervalMs(baseSec, authState, hasPlayback, isPlaying, popupOpen, retryAfterSec, autoRefresh, sessionLocked) {
  if (sessionLocked || autoRefresh === false) return 0
  if (authState !== "ok") return 0
  if (typeof retryAfterSec === "number" && retryAfterSec > 0) {
    return clampInt(retryAfterSec, 5, 300, 30) * 1000
  }
  var base = clampInt(baseSec, 3, 30, 5)
  if (popupOpen) return Math.max(3, Math.min(base, 4)) * 1000
  if (isPlaying) return base * 1000
  if (hasPlayback) return Math.max(base * 2, 12) * 1000
  return Math.max(base * 3, 15) * 1000
}
