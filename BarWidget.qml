import QtQuick
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "SpotifyModel.js" as SpotifyModel

BarWidget {
  id: root
  moduleName: "chriswilson.spotify"

  // Preview properties for `omarchy agent look plugin --set ...`
  property string previewAuth: ""
  property bool previewPlaying: false
  property string previewTitle: ""
  property string previewArtist: ""
  property string previewAlbum: ""
  property string previewDevice: ""
  property string previewDeviceType: "Speaker"
  property int previewVolume: 49
  property int previewProgressMs: 0
  property int previewDurationMs: 0
  property string previewError: ""

  readonly property bool previewActive: previewAuth !== "" || previewTitle !== ""

  readonly property var spotifyService: bar && bar.shell ? bar.shell.serviceFor("chriswilson.spotify") : null

  readonly property bool optAutoRefresh: setting("autoRefresh", true) !== false
  readonly property int optPollIntervalSec: SpotifyModel.clampInt(setting("pollIntervalSec", 5), 3, 30, 5)
  readonly property real optMaxLabelWidth: SpotifyModel.clampInt(setting("maxLabelWidth", 240), 80, 360, 240)
  readonly property bool optHideWhenIdle: setting("hideWhenIdle", false) === true

  readonly property string authState: previewActive ? (previewAuth || "ok") : (spotifyService ? spotifyService.authState : "unconfigured")
  readonly property string redirectUri: spotifyService ? spotifyService.redirectUri : SpotifyModel.REDIRECT_URI
  readonly property bool hasPlayback: previewActive ? (previewTitle !== "" || previewArtist !== "") : (spotifyService ? spotifyService.hasPlayback : false)
  readonly property bool isPlaying: previewActive ? previewPlaying : (spotifyService ? spotifyService.isPlaying : false)
  readonly property string itemType: previewActive ? "track" : (spotifyService ? spotifyService.itemType : "")
  readonly property string title: previewActive ? previewTitle : (spotifyService ? spotifyService.title : "")
  readonly property string artist: previewActive ? previewArtist : (spotifyService ? spotifyService.artist : "")
  readonly property string album: previewActive ? previewAlbum : (spotifyService ? spotifyService.album : "")
  readonly property string artUrl: previewActive ? "" : (spotifyService ? spotifyService.artUrl : "")
  readonly property int durationMs: previewActive ? previewDurationMs : (spotifyService ? spotifyService.durationMs : 0)
  readonly property int baseProgressMs: previewActive ? previewProgressMs : (spotifyService ? spotifyService.progressMs : 0)
  readonly property bool shuffle: previewActive ? false : (spotifyService ? spotifyService.shuffle : false)
  readonly property string repeatMode: previewActive ? "off" : (spotifyService ? spotifyService.repeatMode : "off")
  readonly property var activeDevice: previewActive
    ? (previewDevice !== "" ? ({ id: "preview-1", name: previewDevice, type: previewDeviceType, volume: previewVolume, isActive: true, isRestricted: false, supportsVolume: previewVolume >= 0 }) : null)
    : (spotifyService ? spotifyService.activeDevice : null)
  readonly property var devices: previewActive
    ? (activeDevice ? [
        activeDevice,
        { id: "preview-2", name: "Web Player (Chrome)", type: "Computer", volume: 100, isActive: false, isRestricted: false, supportsVolume: true }
      ] : [])
    : (spotifyService ? spotifyService.devices : [])
  readonly property bool canPlay: previewActive ? true : (spotifyService ? spotifyService.canPlay : false)
  readonly property bool canPause: previewActive ? true : (spotifyService ? spotifyService.canPause : false)
  readonly property bool canNext: previewActive ? true : (spotifyService ? spotifyService.canNext : false)
  readonly property bool canPrev: previewActive ? true : (spotifyService ? spotifyService.canPrev : false)
  readonly property bool canShuffle: previewActive ? true : (spotifyService ? spotifyService.canShuffle : false)
  readonly property bool canRepeat: previewActive ? true : (spotifyService ? spotifyService.canRepeat : false)
  readonly property bool canSeek: previewActive ? durationMs > 0 : (spotifyService ? spotifyService.canSeek : false)
  readonly property bool isBusy: previewActive ? false : (spotifyService ? (spotifyService.busy || spotifyService.actionBusy) : false)
  readonly property string statusError: previewActive ? previewError : (spotifyService ? spotifyService.statusError : "")

  property bool popupOpen: false
  property bool _popupCounted: false
  property int displayProgressMs: baseProgressMs

  readonly property bool tooltipHovered: barMouse.containsMouse
  readonly property bool acceptsUnderFullscreen: true
  readonly property bool scrolling: scrollAnim.running
  readonly property bool shownInBar: !(optHideWhenIdle && authState === "ok" && !hasPlayback && !popupOpen)

  readonly property color fgBar: root.bar ? root.bar.barForeground : Commons.Color.foreground
  readonly property string uiFont: root.bar && root.bar.fontFamily ? root.bar.fontFamily : Style.font.family

  function close() { popupOpen = false }

  function syncSettings() {
    if (!spotifyService) return
    spotifyService.autoRefresh = optAutoRefresh
    spotifyService.pollIntervalSec = optPollIntervalSec
  }

  function openSpotifyApp() {
    if (!root.bar) return
    root.bar.run("omarchy-launch-or-focus-webapp '[a-z]+-open\\.spotify\\.com_+' https://open.spotify.com/")
  }

  function toggleAutoRefresh() {
    if (!root.bar || !root.bar.shell) return
    var updated = Object.assign({}, root.settings || {}, { autoRefresh: !optAutoRefresh })
    root.bar.shell.updateEntryInline(root.moduleName, updated)
  }

  function buildTooltipText() {
    if (authState === "unconfigured") return strings.t("tooltipSetup")
    if (authState === "needs_auth") return strings.t("tooltipSignIn")
    if (!hasPlayback) return strings.t("tooltipIdle")
    var track = artist ? strings.t("tooltipTrack").arg(title).arg(artist) : title
    if (activeDevice && activeDevice.name) {
      return SpotifyModel.neutralizeMarkup(strings.t("tooltipTrackOnDevice").arg(track).arg(activeDevice.name))
    }
    return SpotifyModel.neutralizeMarkup(track)
  }

  onSpotifyServiceChanged: {
    syncSettings()
    if (popupOpen && !_popupCounted && spotifyService) {
      _popupCounted = true
      spotifyService.setPopupOpened(true)
    }
  }
  onOptAutoRefreshChanged: syncSettings()
  onOptPollIntervalSecChanged: syncSettings()
  onBaseProgressMsChanged: if (!popupBody.seeking) displayProgressMs = baseProgressMs
  onPopupOpenChanged: {
    if (!spotifyService) return
    if (popupOpen && !_popupCounted) {
      _popupCounted = true
      spotifyService.setPopupOpened(true)
    } else if (!popupOpen && _popupCounted) {
      _popupCounted = false
      spotifyService.setPopupOpened(false)
    }
  }
  Component.onCompleted: syncSettings()
  Component.onDestruction: {
    if (_popupCounted && spotifyService) {
      _popupCounted = false
      spotifyService.setPopupOpened(false)
    }
  }

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  Timer {
    id: progressTick
    interval: 1000
    repeat: true
    running: popup.visible && root.isPlaying && root.durationMs > 0 && !popupBody.seeking
    onTriggered: {
      root.displayProgressMs = Math.min(root.durationMs, root.displayProgressMs + 1000)
    }
  }

  visible: shownInBar
  implicitWidth: shownInBar ? row.implicitWidth + Style.space(14) : 0
  implicitHeight: barSize

  Rectangle {
    id: hoverPill
    anchors.fill: parent
    anchors.topMargin: Style.space(3)
    anchors.bottomMargin: Style.space(3)
    radius: Style.spacing.labelGap
    color: (barMouse.containsMouse || root.popupOpen)
      ? Style.hoverFillFor(root.fgBar, Commons.Color.accent)
      : "transparent"
    Behavior on color {
      ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
    }
  }

  Row {
    id: row
    anchors.centerIn: parent
    spacing: Style.space(6)

    Text {
      id: brandGlyph
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      text: "󰓇"
      property real dim: root.isPlaying ? 1.0 : (root.hasPlayback ? 1.35 : 1.7)
      color: root.isPlaying ? Commons.Color.accent : Qt.darker(root.fgBar, dim)
      font.family: root.uiFont
      font.pixelSize: Style.font.icon
      Behavior on dim {
        enabled: !root.bar || root.bar.foregroundAnimationEnabled
        NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic }
      }
    }

    Text {
      id: pausedGlyph
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      visible: root.hasPlayback && !root.isPlaying && !root.vertical
      text: "󰐊"
      color: Qt.darker(root.fgBar, 1.45)
      font.family: root.uiFont
      font.pixelSize: Style.font.bodySmall
    }

    Item {
      id: scrollClip
      width: Math.min(root.optMaxLabelWidth, labelText.implicitWidth)
      height: Math.max(brandGlyph.height, labelText.implicitHeight)
      clip: true
      anchors.verticalCenter: parent.verticalCenter
      visible: !root.vertical && root.hasPlayback && root.title !== ""

      Text {
        id: labelText
        textFormat: Text.PlainText
        text: root.title + (root.artist ? " · " + root.artist : "")
        color: root.isPlaying ? root.fgBar : Qt.darker(root.fgBar, 1.25)
        font.family: root.uiFont
        font.pixelSize: Style.font.body
        anchors.verticalCenter: parent.verticalCenter
        width: scrollAnim.running ? implicitWidth : scrollClip.width
        elide: scrollAnim.running ? Text.ElideNone : Text.ElideRight

        property bool needsScroll: implicitWidth > scrollClip.width

        NumberAnimation on x {
          id: scrollAnim
          running: labelText.needsScroll && root.isPlaying && root.visible && !!root.bar && !root.bar.barHidden && !root.underFullscreen && !root.bar.sessionLocked && !root.popupOpen && !root.vertical && !Style.reduceMotion
          onRunningChanged: if (!running) labelText.x = 0
          loops: Animation.Infinite
          duration: Style.duration(Math.max(6000, labelText.implicitWidth * 25))
          from: scrollClip.width
          to: -labelText.implicitWidth
          easing.type: Easing.Linear
        }
      }
    }
  }

  MouseArea {
    id: barMouse
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton

    // Left-click toggles the panel; right-click toggles play/pause; middle-click skips.
    onClicked: function(mouse) {
      if (mouse.button === Qt.RightButton) {
        if (root.authState === "ok" && root.hasPlayback) {
          if (root.spotifyService) root.spotifyService.togglePlayPause()
        } else {
          root.popupOpen = !root.popupOpen
        }
      } else if (mouse.button === Qt.MiddleButton) {
        if (root.authState === "ok" && root.hasPlayback && root.spotifyService) {
          root.spotifyService.nextTrack()
        }
      } else {
        root.popupOpen = !root.popupOpen
      }
    }
    onWheel: function(wheel) {
      if (!root.hasPlayback || root.authState !== "ok" || !root.spotifyService) return
      if (wheel.angleDelta.y > 0) root.spotifyService.previousTrack()
      else if (wheel.angleDelta.y < 0) root.spotifyService.nextTrack()
    }
    onEntered: if (root.bar) root.bar.showTooltip(root, SpotifyModel.neutralizeMarkup(root.buildTooltipText()))
    onExited: if (root.bar) root.bar.hideTooltip(root)
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(356))
    contentHeight: popup.fittedContentHeight(popupBody.implicitHeight)

    PopupContent {
      id: popupBody
      width: parent.width
      bar: root.bar
      strings: strings
      panelVisible: popup.visible

      authState: root.authState
      redirectUri: root.redirectUri
      hasPlayback: root.hasPlayback
      isPlaying: root.isPlaying
      itemType: root.itemType
      title: root.title
      artist: root.artist
      album: root.album
      artUrl: root.artUrl
      displayProgressMs: root.displayProgressMs
      durationMs: root.durationMs
      shuffle: root.shuffle
      repeatMode: root.repeatMode
      activeDevice: root.activeDevice
      devices: root.devices
      canPlay: root.canPlay
      canPause: root.canPause
      canNext: root.canNext
      canPrev: root.canPrev
      canShuffle: root.canShuffle
      canRepeat: root.canRepeat
      canSeek: root.canSeek
      isBusy: root.isBusy
      autoRefresh: root.optAutoRefresh
      statusError: root.statusError

      onTogglePlayPauseRequested: if (root.spotifyService) root.spotifyService.togglePlayPause()
      onNextRequested: if (root.spotifyService) root.spotifyService.nextTrack()
      onPreviousRequested: if (root.spotifyService) root.spotifyService.previousTrack()
      onToggleShuffleRequested: if (root.spotifyService) root.spotifyService.toggleShuffle()
      onCycleRepeatRequested: if (root.spotifyService) root.spotifyService.cycleRepeat()
      onSeekRequested: function(ms) {
        root.displayProgressMs = ms
        if (root.spotifyService) root.spotifyService.seekTo(ms)
      }
      onVolumeRequested: function(pct) { if (root.spotifyService) root.spotifyService.setVolume(pct) }
      onTransferRequested: function(id) { if (root.spotifyService) root.spotifyService.transferToDevice(id) }
      onRefreshRequested: if (root.spotifyService) root.spotifyService.poll(true)
      onOpenSpotifyRequested: {
        root.popupOpen = false
        root.openSpotifyApp()
      }
      onSignInRequested: {
        root.popupOpen = false
        if (root.spotifyService) root.spotifyService.launchSignIn()
      }
      onSignOutRequested: if (root.spotifyService) root.spotifyService.logout()
      onToggleAutoRefreshRequested: root.toggleAutoRefresh()
    }
  }
}
