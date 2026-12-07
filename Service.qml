import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "SpotifyModel.js" as SpotifyModel

Item {
  id: root

  property var shell: null
  property var manifest: null

  readonly property string helperPath: {
    var raw = String(Qt.resolvedUrl("spotify-connect.py"))
    if (raw.indexOf("file://") === 0) return decodeURIComponent(raw.slice(7))
    return raw
  }

  property var playback: SpotifyModel.defaultState("unconfigured")
  property bool busy: statusProc.running
  property bool actionBusy: actionProc.running
  property string actionError: ""
  property double lastUpdatedMs: 0

  // Driven by BarWidget instances from shell.json settings.
  property bool autoRefresh: true
  property int pollIntervalSec: 5
  property int openPopupCount: 0
  readonly property bool anyPopupOpen: openPopupCount > 0
  readonly property bool sessionLocked: !!(shell && shell.sessionLocked)

  // Convenience bindings for BarWidget consumers.
  readonly property string authState: playback.authState
  readonly property string redirectUri: playback.redirectUri || SpotifyModel.REDIRECT_URI
  readonly property bool hasPlayback: playback.hasPlayback
  readonly property bool isPlaying: playback.isPlaying
  readonly property string itemType: playback.itemType || ""
  readonly property string title: playback.title
  readonly property string artist: playback.artist
  readonly property string album: playback.album
  readonly property string artUrl: playback.artUrl
  readonly property int progressMs: playback.progressMs
  readonly property int durationMs: playback.durationMs
  readonly property bool shuffle: playback.shuffle
  readonly property string repeatMode: playback.repeat
  readonly property var activeDevice: playback.device
  readonly property var devices: playback.devices || []
  readonly property bool canPlay: playback.canPlay
  readonly property bool canPause: playback.canPause
  readonly property bool canNext: playback.canNext
  readonly property bool canPrev: playback.canPrev
  readonly property bool canShuffle: playback.canShuffle
  readonly property bool canRepeat: playback.canRepeat
  readonly property bool canSeek: playback.canSeek
  readonly property string statusError: actionError || playback.error

  property bool _pendingPoll: false
  property bool _pendingWithDevices: false
  property bool _lastPollWithDevices: false
  property var _pendingActionArgs: null

  function scheduleNextPoll() {
    pollTimer.stop()
    var ms = SpotifyModel.nextPollIntervalMs(
      root.pollIntervalSec,
      root.authState,
      root.hasPlayback,
      root.isPlaying,
      root.anyPopupOpen,
      root.playback.retryAfterSec,
      root.autoRefresh,
      root.sessionLocked
    )
    if (ms > 0) {
      pollTimer.interval = ms
      pollTimer.start()
    }
  }

  function poll(withDevices) {
    var wantDevices = !!withDevices || root.anyPopupOpen
    if (statusProc.running) {
      root._pendingPoll = true
      root._pendingWithDevices = root._pendingWithDevices || wantDevices
      return
    }
    root._lastPollWithDevices = wantDevices
    statusProc.command = wantDevices
      ? ["python3", root.helperPath, "status", "--with-devices"]
      : ["python3", root.helperPath, "status"]
    statusProc.running = true
  }

  function runHelperAction(args) {
    if (!Array.isArray(args) || args.length === 0) return
    if (actionProc.running) {
      root._pendingActionArgs = args
      return
    }
    root.actionError = ""
    actionProc.command = ["python3", root.helperPath].concat(args)
    actionProc.running = true
  }

  function _patchPlayback(patch) {
    root.playback = Object.assign({}, root.playback, patch)
  }

  function togglePlayPause() {
    if (root.authState !== "ok") return
    var nextPlaying = !root.isPlaying
    _patchPlayback({ isPlaying: nextPlaying })
    runHelperAction([nextPlaying ? "play" : "pause"])
  }

  function nextTrack() {
    if (root.authState !== "ok") return
    runHelperAction(["next"])
  }

  function previousTrack() {
    if (root.authState !== "ok") return
    runHelperAction(["previous"])
  }

  function toggleShuffle() {
    if (root.authState !== "ok") return
    var nextShuffle = !root.shuffle
    _patchPlayback({ shuffle: nextShuffle })
    runHelperAction(["shuffle", nextShuffle ? "on" : "off"])
  }

  function cycleRepeat() {
    if (root.authState !== "ok") return
    var nextRep = SpotifyModel.nextRepeatState(root.repeatMode)
    _patchPlayback({ repeat: nextRep })
    runHelperAction(["repeat", nextRep])
  }

  function seekTo(positionMs) {
    if (root.authState !== "ok" || root.durationMs <= 0) return
    var clamped = SpotifyModel.clampInt(positionMs, 0, root.durationMs, 0)
    _patchPlayback({ progressMs: clamped })
    runHelperAction(["seek", String(clamped)])
  }

  function transferToDevice(deviceId) {
    if (root.authState !== "ok" || !deviceId) return
    var cleanId = String(deviceId).trim()
    if (!SpotifyModel.DEVICE_ID_RE.test(cleanId)) return
    var nextDevices = (root.devices || []).map(function(d) {
      return Object.assign({}, d, { isActive: d.id === cleanId })
    })
    var target = null
    for (var i = 0; i < nextDevices.length; i++) {
      if (nextDevices[i].id === cleanId) { target = nextDevices[i]; break }
    }
    if (target) _patchPlayback({ device: target, devices: nextDevices })
    var args = ["transfer", cleanId]
    if (root.isPlaying) args.push("--play")
    runHelperAction(args)
  }

  function setVolume(percent) {
    if (root.authState !== "ok") return
    var clamped = SpotifyModel.clampInt(percent, 0, 100, 50)
    if (root.activeDevice) {
      var devCopy = Object.assign({}, root.activeDevice, { volume: clamped })
      var listCopy = (root.devices || []).map(function(d) {
        return d.id === devCopy.id ? Object.assign({}, d, { volume: clamped }) : d
      })
      _patchPlayback({ device: devCopy, devices: listCopy })
    }
    runHelperAction(["volume", String(clamped)])
  }

  function nudgeVolume(delta) {
    if (!root.activeDevice || root.activeDevice.volume < 0) return
    setVolume(root.activeDevice.volume + delta)
  }

  function logout() {
    runHelperAction(["logout"])
  }

  function launchSignIn() {
    if (authTermProc.running) return
    authTermProc.command = ["xdg-terminal-exec", "-e", "python3", root.helperPath, "auth"]
    authTermProc.running = true
  }

  function setPopupOpened(opened) {
    if (opened) {
      root.openPopupCount = root.openPopupCount + 1
      root.poll(true)
    } else {
      root.openPopupCount = Math.max(0, root.openPopupCount - 1)
      root.scheduleNextPoll()
    }
  }

  onAutoRefreshChanged: scheduleNextPoll()
  onPollIntervalSecChanged: scheduleNextPoll()
  onSessionLockedChanged: {
    if (sessionLocked) pollTimer.stop()
    else if (root.authState === "ok" && root.autoRefresh) poll(root.anyPopupOpen)
  }

  Component.onCompleted: poll(false)

  Timer {
    id: pollTimer
    repeat: false
    onTriggered: root.poll(root.anyPopupOpen)
  }

  Timer {
    id: settleTimer
    interval: 400
    repeat: false
    onTriggered: root.poll(root.anyPopupOpen)
  }

  Process {
    id: statusProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (!raw) return
        try {
          var parsed = JSON.parse(raw)
          var next = SpotifyModel.validateState(parsed)
          // Preserve cached device list on lightweight background polls.
          if (!root._lastPollWithDevices && next.authState === "ok" && next.devices.length === 0 && root.playback.devices.length > 0) {
            next.devices = root.playback.devices
          }
          // On transient errors while already authenticated, keep displaying the last track
          // instead of flashing the bar widget away.
          if (next.authState === "ok" && next.error !== "" && !next.hasPlayback && root.playback.hasPlayback) {
            next.hasPlayback = root.playback.hasPlayback
            next.isPlaying = root.playback.isPlaying
            next.title = root.playback.title
            next.artist = root.playback.artist
            next.album = root.playback.album
            next.artUrl = root.playback.artUrl
            next.progressMs = root.playback.progressMs
            next.durationMs = root.playback.durationMs
            next.shuffle = root.playback.shuffle
            next.repeat = root.playback.repeat
            next.device = root.playback.device
            next.canPlay = root.playback.canPlay
            next.canPause = root.playback.canPause
            next.canNext = root.playback.canNext
            next.canPrev = root.playback.canPrev
            next.canShuffle = root.playback.canShuffle
            next.canRepeat = root.playback.canRepeat
            next.canSeek = root.playback.canSeek
          } else {
            root.lastUpdatedMs = Date.now()
          }
          if (next.error === "") root.actionError = ""
          root.playback = next
        } catch (e) {
          root.actionError = "Invalid response from Spotify helper."
        }
      }
    }
    onExited: {
      if (root._pendingPoll) {
        var wantDev = root._pendingWithDevices
        root._pendingPoll = false
        root._pendingWithDevices = false
        Qt.callLater(function() { root.poll(wantDev) })
      } else {
        root.scheduleNextPoll()
      }
    }
  }

  Process {
    id: actionProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (!raw) return
        try {
          var parsed = JSON.parse(raw)
          if (parsed.authState === "needs_auth" || parsed.authState === "unconfigured") {
            root.playback = SpotifyModel.defaultState(parsed.authState)
          }
          if (parsed.error) {
            root.actionError = SpotifyModel.cleanPlain(String(parsed.error), 200)
          } else {
            root.actionError = ""
          }
          if (typeof parsed.retryAfterSec === "number" && parsed.retryAfterSec > 0) {
            var copy = Object.assign({}, root.playback)
            copy.retryAfterSec = SpotifyModel.clampInt(parsed.retryAfterSec, 5, 300, 30)
            root.playback = copy
          }
        } catch (e) {
          root.actionError = "Unexpected action response."
        }
      }
    }
    onExited: {
      if (root._pendingActionArgs) {
        var queued = root._pendingActionArgs
        root._pendingActionArgs = null
        Qt.callLater(function() { root.runHelperAction(queued) })
        return
      }
      if (root.authState === "ok") settleTimer.restart()
      else root.scheduleNextPoll()
    }
  }

  Process {
    id: authTermProc
    onExited: root.poll(true)
  }

  ShellIpc {
    target: "chriswilson.spotify"

    function refresh() {
      root.actionError = ""
      root.poll(true)
      return "ok"
    }

    function playPause() {
      root.togglePlayPause()
      return "ok"
    }

    function next() {
      root.nextTrack()
      return "ok"
    }

    function previous() {
      root.previousTrack()
      return "ok"
    }
  }
}
