import QtQuick
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "SpotifyModel.js" as SpotifyModel

Column {
  id: panel

  property QtObject bar: null
  property var strings: null
  property bool panelVisible: false

  property string authState: "unconfigured"
  property string redirectUri: SpotifyModel.REDIRECT_URI
  property bool hasPlayback: false
  property bool isPlaying: false
  property string itemType: ""
  property string title: ""
  property string artist: ""
  property string album: ""
  property string artUrl: ""
  property int displayProgressMs: 0
  property int durationMs: 0
  property bool shuffle: false
  property string repeatMode: "off"
  property var activeDevice: null
  property var devices: []
  property bool canPlay: false
  property bool canPause: false
  property bool canNext: false
  property bool canPrev: false
  property bool canShuffle: false
  property bool canRepeat: false
  property bool canSeek: false
  property bool isBusy: false
  property bool autoRefresh: true
  property string statusError: ""

  signal togglePlayPauseRequested()
  signal nextRequested()
  signal previousRequested()
  signal toggleShuffleRequested()
  signal cycleRepeatRequested()
  signal seekRequested(int positionMs)
  signal volumeRequested(int percent)
  signal transferRequested(string deviceId)
  signal refreshRequested()
  signal openSpotifyRequested()
  signal signInRequested()
  signal signOutRequested()
  signal toggleAutoRefreshRequested()

  property int _lastNonZeroVolume: 50

  readonly property color fg: bar ? bar.foreground : Commons.Color.popups.text
  readonly property color fgSub: Commons.Util.alpha(fg, 0.78)
  readonly property color fgMuted: Commons.Util.alpha(fg, 0.52)
  readonly property color accent: Commons.Color.accent
  readonly property color accentSoft: Commons.Util.alpha(accent, 0.14)
  readonly property color accentBorder: Commons.Util.alpha(accent, 0.34)
  readonly property color surfaceSoft: Style.normalFillFor(fg, accent)
  readonly property color surfaceHover: Style.hoverFillFor(fg, accent)
  readonly property color surfaceBorder: Commons.Util.alpha(fg, 0.10)
  readonly property color onAccent: SpotifyModel.isLightRgb(accent.r, accent.g, accent.b) ? "#111216" : "#f5f6f8"
  readonly property string uiFont: bar && bar.fontFamily ? bar.fontFamily : Style.font.family
  readonly property real innerRadius: Style.cornerRadius > 0 ? Math.min(Style.space(10), Style.cornerRadius) : 0
  readonly property real artRadius: Style.cornerRadius > 0 ? Math.min(Style.space(8), Style.cornerRadius) : 0
  readonly property real pillRadius: Style.cornerRadius > 0 ? 999 : 0

  readonly property bool seeking: seekSlider.dragging
  readonly property bool volumeVisible: !!activeDevice && activeDevice.supportsVolume && !activeDevice.isRestricted && activeDevice.volume >= 0

  function t(key) {
    return strings ? strings.t(key) : key
  }

  function tn(key, count) {
    return strings ? strings.tn(key, count) : key
  }

  onActiveDeviceChanged: {
    if (activeDevice && activeDevice.volume > 0) {
      _lastNonZeroVolume = activeDevice.volume
    }
  }

  spacing: Style.space(12)

  // === Top Header Bar ===
  Item {
    id: headerBar
    width: parent.width
    height: Math.max(Style.space(26), headerActions.implicitHeight)
    readonly property real maxPillWidth: Math.max(Style.space(90), width - headerActions.implicitWidth - Style.space(8))
    readonly property real maxPillTextWidth: Math.max(Style.space(40), maxPillWidth - Style.space(46))

    BorderSurface {
      id: statusPill
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      height: Style.space(24)
      width: Math.min(headerBar.maxPillWidth, pillRow.implicitWidth + Style.space(18))
      radius: panel.pillRadius
      color: panel.hasPlayback && panel.isPlaying ? panel.accentSoft : panel.surfaceSoft
      borderSpec: Border.flat(
        panel.hasPlayback && panel.isPlaying ? panel.accentBorder : panel.surfaceBorder,
        1
      )

      Row {
        id: pillRow
        anchors.centerIn: parent
        spacing: Style.space(6)

        Rectangle {
          width: Style.space(6)
          height: Style.space(6)
          radius: width / 2
          anchors.verticalCenter: parent.verticalCenter
          visible: panel.authState === "ok" && panel.hasPlayback
          color: panel.isPlaying ? panel.accent : panel.fgMuted

          SequentialAnimation on opacity {
            running: panel.panelVisible && panel.isPlaying && !Style.reduceMotion
            loops: Animation.Infinite
            onRunningChanged: if (!running) opacity = 1.0
            NumberAnimation { from: 1.0; to: 0.35; duration: Style.duration(950); easing.type: Easing.OutCubic }
            NumberAnimation { from: 0.35; to: 1.0; duration: Style.duration(950); easing.type: Easing.OutCubic }
          }
        }

        Text {
          textFormat: Text.PlainText
          anchors.verticalCenter: parent.verticalCenter
          text: panel.hasPlayback && panel.activeDevice
            ? SpotifyModel.deviceGlyph(panel.activeDevice.type)
            : "󰓇"
          color: panel.hasPlayback && panel.isPlaying ? panel.accent : panel.fgSub
          font.family: panel.uiFont
          font.pixelSize: Style.font.caption + 1
        }

        Text {
          textFormat: Text.PlainText
          anchors.verticalCenter: parent.verticalCenter
          text: panel.hasPlayback && panel.activeDevice && panel.activeDevice.name
            ? panel.activeDevice.name
            : panel.t("title")
          color: panel.hasPlayback && panel.isPlaying ? panel.accent : panel.fgSub
          font.family: panel.uiFont
          font.pixelSize: Style.font.caption
          font.bold: true
          elide: Text.ElideRight
          width: Math.min(implicitWidth, headerBar.maxPillTextWidth)
        }
      }
    }

    Row {
      id: headerActions
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(4)

      PanelActionButton {
        visible: panel.authState === "ok"
        iconText: "󰑐"
        foreground: panel.fgSub
        fontFamily: panel.uiFont
        fontSize: Style.font.body
        size: Style.space(25)
        opacity: panel.isBusy ? 0.45 : 1.0
        onClicked: panel.refreshRequested()
      }

      PanelActionButton {
        iconText: "󰏌"
        foreground: panel.fgSub
        fontFamily: panel.uiFont
        fontSize: Style.font.body
        size: Style.space(25)
        onClicked: panel.openSpotifyRequested()
      }
    }
  }

  // === State 1: Unconfigured / Needs Sign-In ===
  BorderSurface {
    width: parent.width
    height: setupCol.implicitHeight + Style.space(28)
    visible: panel.authState !== "ok"
    radius: panel.innerRadius
    color: panel.surfaceSoft
    borderSpec: Border.flat(panel.surfaceBorder, 1)

    Column {
      id: setupCol
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.margins: Style.space(14)
      spacing: Style.space(10)

      Row {
        spacing: Style.space(10)
        width: parent.width

        BorderSurface {
          width: Style.space(38)
          height: Style.space(38)
          radius: panel.artRadius
          color: panel.accentSoft
          borderSpec: Border.flat(panel.accentBorder, 1)

          Text {
            textFormat: Text.PlainText
            anchors.centerIn: parent
            text: "󰓇"
            color: panel.accent
            font.family: panel.uiFont
            font.pixelSize: Style.font.iconLarge + 2
          }
        }

        Column {
          width: parent.width - Style.space(48)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(2)

          Text {
            textFormat: Text.PlainText
            text: panel.authState === "unconfigured" ? panel.t("setupTitle") : panel.t("title")
            color: panel.fg
            font.family: panel.uiFont
            font.pixelSize: Style.font.title
            font.bold: true
            elide: Text.ElideRight
            width: parent.width
          }

          Text {
            textFormat: Text.PlainText
            text: "OAuth 2.0 PKCE"
            color: panel.fgMuted
            font.family: panel.uiFont
            font.pixelSize: Style.font.caption
          }
        }
      }

      Text {
        textFormat: Text.PlainText
        text: panel.authState === "unconfigured"
          ? panel.t("setupBody").arg(panel.redirectUri)
          : panel.t("signInRequired")
        color: panel.fgSub
        font.family: panel.uiFont
        font.pixelSize: Style.font.bodySmall
        lineHeight: 1.35
        wrapMode: Text.WordWrap
        width: parent.width
      }

      Row {
        spacing: Style.space(8)
        topPadding: Style.space(2)

        BorderSurface {
          id: signInBtn
          height: Style.space(32)
          width: signInInner.implicitWidth + Style.space(24)
          radius: panel.artRadius
          color: signInMouse.pressed
            ? Commons.Util.alpha(panel.accent, 0.80)
            : (signInMouse.containsMouse ? Commons.Util.alpha(panel.accent, 0.92) : panel.accent)
          scale: signInMouse.pressed ? 0.97 : 1.0
          Behavior on scale { NumberAnimation { duration: Style.duration(90); easing.type: Easing.OutCubic } }

          Row {
            id: signInInner
            anchors.centerIn: parent
            spacing: Style.space(6)

            Text {
              textFormat: Text.PlainText
              text: "󰍂"
              color: panel.onAccent
              font.family: panel.uiFont
              font.pixelSize: Style.font.body
              anchors.verticalCenter: parent.verticalCenter
            }
            Text {
              textFormat: Text.PlainText
              text: panel.t("signInButton")
              color: panel.onAccent
              font.family: panel.uiFont
              font.pixelSize: Style.font.bodySmall
              font.bold: true
              anchors.verticalCenter: parent.verticalCenter
            }
          }

          MouseArea {
            id: signInMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: panel.signInRequested()
          }
        }

        Button {
          iconText: "󰏌"
          text: panel.t("openSpotify")
          fontSize: Style.font.bodySmall
          foreground: panel.fg
          bordered: true
          horizontalPadding: Style.space(12)
          verticalPadding: Style.space(6)
          onClicked: panel.openSpotifyRequested()
        }
      }
    }
  }

  // === State 2: Authenticated, Idle ===
  BorderSurface {
    width: parent.width
    height: idleRow.implicitHeight + Style.space(28)
    visible: panel.authState === "ok" && !panel.hasPlayback
    radius: panel.innerRadius
    color: panel.surfaceSoft
    borderSpec: Border.flat(panel.surfaceBorder, 1)

    Row {
      id: idleRow
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.margins: Style.space(14)
      spacing: Style.space(12)

      BorderSurface {
        width: Style.space(48)
        height: Style.space(48)
        radius: panel.artRadius
        color: Commons.Util.alpha(panel.fg, 0.06)
        borderSpec: Border.flat(panel.surfaceBorder, 1)

        Text {
          textFormat: Text.PlainText
          anchors.centerIn: parent
          text: "󰓇"
          color: panel.fgMuted
          font.family: panel.uiFont
          font.pixelSize: Style.font.displayLarge - 4
        }
      }

      Column {
        width: parent.width - Style.space(60)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(3)

        Text {
          textFormat: Text.PlainText
          text: panel.t("nothingPlaying")
          color: panel.fg
          font.family: panel.uiFont
          font.pixelSize: Style.font.subtitle
          font.bold: true
          elide: Text.ElideRight
          width: parent.width
        }

        Text {
          textFormat: Text.PlainText
          text: panel.t("idleHint")
          color: panel.fgMuted
          font.family: panel.uiFont
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
          lineHeight: 1.3
          width: parent.width
        }
      }
    }
  }

  // === State 3: Authenticated, Now Playing ===
  Column {
    width: parent.width
    spacing: Style.space(12)
    visible: panel.authState === "ok" && panel.hasPlayback

    // Hero card with soft ambient accent wash & large 92x92 album art
    BorderSurface {
      id: heroCard
      width: parent.width
      height: Math.max(Style.space(92), metaCol.implicitHeight) + Style.space(24)
      radius: panel.innerRadius
      color: panel.surfaceSoft
      borderSpec: Border.flat(panel.isPlaying ? Commons.Util.alpha(panel.accent, 0.22) : panel.surfaceBorder, 1)

      Rectangle {
        anchors.fill: parent
        anchors.margins: 1
        radius: Math.max(0, heroCard.radius - 1)
        gradient: Gradient {
          orientation: Gradient.Horizontal
          GradientStop { position: 0.0; color: Commons.Util.alpha(panel.accent, panel.isPlaying ? 0.09 : 0.03) }
          GradientStop { position: 0.55; color: Commons.Util.alpha(panel.accent, panel.isPlaying ? 0.025 : 0.008) }
          GradientStop { position: 1.0; color: "transparent" }
        }
      }

      Row {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        anchors.leftMargin: Style.space(12)
        anchors.rightMargin: Style.space(12)
        spacing: Style.space(14)

        BorderSurface {
          id: artFrame
          width: Style.space(92)
          height: Style.space(92)
          anchors.verticalCenter: parent.verticalCenter
          radius: panel.artRadius
          color: Commons.Util.alpha(panel.accent, 0.10)
          borderSpec: Border.flat(Commons.Util.alpha(panel.fg, 0.16), 1)
          clip: true

          SizedImage {
            id: albumArt
            anchors.fill: parent
            anchors.margins: 1
            crop: true
            cache: false
            url: panel.panelVisible && panel.artUrl !== "" ? panel.artUrl : ""
            visible: String(url) !== ""
          }

          Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            visible: albumArt.status !== Image.Ready
            gradient: Gradient {
              GradientStop { position: 0.0; color: Commons.Util.alpha(panel.accent, 0.18) }
              GradientStop { position: 1.0; color: Commons.Util.alpha(panel.fg, 0.04) }
            }

            Text {
              textFormat: Text.PlainText
              anchors.centerIn: parent
              text: "󰓇"
              color: panel.isPlaying ? panel.accent : panel.fgMuted
              font.family: panel.uiFont
              font.pixelSize: Style.space(34)
            }
          }
        }

        Column {
          id: metaCol
          width: parent.width - artFrame.width - Style.space(14)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(4)

          Row {
            spacing: Style.space(5)

            Text {
              textFormat: Text.PlainText
              visible: panel.isPlaying
              text: "󰺢"
              color: panel.accent
              font.family: panel.uiFont
              font.pixelSize: Style.font.caption
              anchors.verticalCenter: parent.verticalCenter
            }

            Text {
              textFormat: Text.PlainText
              text: (panel.isPlaying
                ? (panel.itemType === "episode" ? panel.t("podcast") : panel.t("nowPlaying"))
                : panel.t("pausedLabel")).toUpperCase()
              color: panel.isPlaying ? panel.accent : panel.fgMuted
              font.family: panel.uiFont
              font.pixelSize: Math.max(9, Style.font.caption - 1)
              font.bold: true
              font.letterSpacing: 0.9
              anchors.verticalCenter: parent.verticalCenter
            }
          }

          Text {
            textFormat: Text.PlainText
            text: panel.title || panel.t("nothingPlaying")
            color: panel.fg
            font.family: panel.uiFont
            font.pixelSize: Style.font.title + 1
            font.bold: true
            wrapMode: Text.Wrap
            maximumLineCount: 2
            elide: Text.ElideRight
            lineHeight: 1.16
            width: parent.width
          }

          Text {
            textFormat: Text.PlainText
            text: panel.artist
            color: panel.fgSub
            font.family: panel.uiFont
            font.pixelSize: Style.font.body
            elide: Text.ElideRight
            width: parent.width
            visible: text !== ""
          }

          Text {
            textFormat: Text.PlainText
            text: panel.album
            color: panel.fgMuted
            font.family: panel.uiFont
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
            width: parent.width
            visible: text !== "" && text !== panel.title
          }
        }
      }
    }

    // Interactive scrubber / seek slider
    Column {
      width: parent.width
      spacing: Style.space(1)
      visible: panel.durationMs > 0

      PanelSlider {
        id: seekSlider
        bar: panel.bar
        width: parent.width
        implicitHeight: Style.space(18)
        minimum: 0
        maximum: Math.max(1, panel.durationMs)
        step: 5000
        integer: true
        value: panel.displayProgressMs
        trackHeight: Style.space(4)
        knobSize: Style.space(10)
        trackColor: Commons.Util.alpha(panel.fg, 0.14)
        fillColor: panel.accent
        knobColor: panel.accent
        enabled: panel.canSeek
        onReleased: function(v) { panel.seekRequested(Math.round(v)) }
      }

      Item {
        width: parent.width
        height: elapsedText.implicitHeight

        Text {
          id: elapsedText
          textFormat: Text.PlainText
          anchors.left: parent.left
          anchors.leftMargin: Style.space(4)
          text: SpotifyModel.formatTime(seekSlider.dragging ? seekSlider.liveValue : panel.displayProgressMs)
          color: seekSlider.dragging ? panel.accent : panel.fgMuted
          font.family: panel.uiFont
          font.pixelSize: Style.font.caption
        }

        Text {
          textFormat: Text.PlainText
          anchors.right: parent.right
          anchors.rightMargin: Style.space(4)
          text: SpotifyModel.formatTime(panel.durationMs)
          color: panel.fgMuted
          font.family: panel.uiFont
          font.pixelSize: Style.font.caption
        }
      }
    }

    // Transport Deck (not mirrored in RTL, matching omarchy.media)
    Row {
      anchors.horizontalCenter: parent.horizontalCenter
      spacing: Style.space(12)
      LayoutMirroring.enabled: false
      LayoutMirroring.childrenInherit: true

      // Shuffle
      Item {
        width: Style.space(34)
        height: Style.space(48)
        anchors.verticalCenter: parent.verticalCenter

        BorderSurface {
          id: shufBox
          anchors.centerIn: parent
          width: Style.space(32)
          height: Style.space(32)
          radius: panel.pillRadius
          color: panel.shuffle
            ? panel.accentSoft
            : (shufMouse.containsMouse && panel.canShuffle ? panel.surfaceHover : "transparent")
          scale: shufMouse.pressed && panel.canShuffle ? 0.94 : 1.0
          Behavior on color { ColorAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic } }
          Behavior on scale { NumberAnimation { duration: Style.duration(90); easing.type: Easing.OutCubic } }

          Text {
            textFormat: Text.PlainText
            anchors.centerIn: parent
            text: "󰒝"
            color: panel.shuffle ? panel.accent : panel.fgSub
            opacity: panel.canShuffle ? 1.0 : 0.32
            font.family: panel.uiFont
            font.pixelSize: Style.font.icon
          }

          MouseArea {
            id: shufMouse
            anchors.fill: parent
            hoverEnabled: true
            enabled: panel.canShuffle
            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: panel.toggleShuffleRequested()
          }
        }

        Rectangle {
          width: Style.space(4)
          height: Style.space(4)
          radius: width / 2
          color: panel.accent
          anchors.horizontalCenter: parent.horizontalCenter
          anchors.top: shufBox.bottom
          anchors.topMargin: Style.space(3)
          visible: panel.shuffle
        }
      }

      // Previous
      BorderSurface {
        width: Style.space(38)
        height: Style.space(38)
        anchors.verticalCenter: parent.verticalCenter
        radius: panel.pillRadius
        color: prevMouse.containsMouse && panel.canPrev ? panel.surfaceHover : "transparent"
        scale: prevMouse.pressed && panel.canPrev ? 0.93 : 1.0
        Behavior on color { ColorAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic } }
        Behavior on scale { NumberAnimation { duration: Style.duration(90); easing.type: Easing.OutCubic } }

        Text {
          textFormat: Text.PlainText
          anchors.centerIn: parent
          text: "󰒮"
          color: panel.fg
          opacity: panel.canPrev ? 1.0 : 0.30
          font.family: panel.uiFont
          font.pixelSize: Style.font.iconLarge + 2
        }

        MouseArea {
          id: prevMouse
          anchors.fill: parent
          hoverEnabled: true
          enabled: panel.canPrev
          cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
          onClicked: panel.previousRequested()
        }
      }

      // Primary Hero Play / Pause button
      BorderSurface {
        readonly property bool canToggle: panel.isPlaying ? panel.canPause : panel.canPlay
        width: Style.space(46)
        height: Style.space(46)
        anchors.verticalCenter: parent.verticalCenter
        radius: panel.pillRadius
        color: !canToggle
          ? Commons.Util.alpha(panel.fg, 0.14)
          : (playMouse.pressed
            ? Commons.Util.alpha(panel.accent, 0.80)
            : (playMouse.containsMouse ? Commons.Util.alpha(panel.accent, 0.92) : panel.accent))
        scale: playMouse.pressed && canToggle ? 0.94 : (playMouse.containsMouse && canToggle ? 1.04 : 1.0)
        Behavior on color { ColorAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic } }
        Behavior on scale { NumberAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic } }

        Text {
          textFormat: Text.PlainText
          anchors.centerIn: parent
          anchors.horizontalCenterOffset: panel.isPlaying ? 0 : Style.space(1)
          text: panel.isPlaying ? "󰏤" : "󰐊"
          color: parent.canToggle ? panel.onAccent : panel.fgMuted
          font.family: panel.uiFont
          font.pixelSize: Style.font.iconLarge + 4
        }

        MouseArea {
          id: playMouse
          anchors.fill: parent
          hoverEnabled: true
          enabled: parent.canToggle
          cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
          onClicked: panel.togglePlayPauseRequested()
        }
      }

      // Next
      BorderSurface {
        width: Style.space(38)
        height: Style.space(38)
        anchors.verticalCenter: parent.verticalCenter
        radius: panel.pillRadius
        color: nextMouse.containsMouse && panel.canNext ? panel.surfaceHover : "transparent"
        scale: nextMouse.pressed && panel.canNext ? 0.93 : 1.0
        Behavior on color { ColorAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic } }
        Behavior on scale { NumberAnimation { duration: Style.duration(90); easing.type: Easing.OutCubic } }

        Text {
          textFormat: Text.PlainText
          anchors.centerIn: parent
          text: "󰒭"
          color: panel.fg
          opacity: panel.canNext ? 1.0 : 0.30
          font.family: panel.uiFont
          font.pixelSize: Style.font.iconLarge + 2
        }

        MouseArea {
          id: nextMouse
          anchors.fill: parent
          hoverEnabled: true
          enabled: panel.canNext
          cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
          onClicked: panel.nextRequested()
        }
      }

      // Repeat (off / context / track with dedicated repeat-once glyph)
      Item {
        width: Style.space(34)
        height: Style.space(48)
        anchors.verticalCenter: parent.verticalCenter

        BorderSurface {
          id: repBox
          anchors.centerIn: parent
          width: Style.space(32)
          height: Style.space(32)
          radius: panel.pillRadius
          color: panel.repeatMode !== "off"
            ? panel.accentSoft
            : (repMouse.containsMouse && panel.canRepeat ? panel.surfaceHover : "transparent")
          scale: repMouse.pressed && panel.canRepeat ? 0.94 : 1.0
          Behavior on color { ColorAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic } }
          Behavior on scale { NumberAnimation { duration: Style.duration(90); easing.type: Easing.OutCubic } }

          Text {
            textFormat: Text.PlainText
            anchors.centerIn: parent
            text: SpotifyModel.repeatGlyph(panel.repeatMode)
            color: panel.repeatMode !== "off" ? panel.accent : panel.fgSub
            opacity: panel.canRepeat ? 1.0 : 0.32
            font.family: panel.uiFont
            font.pixelSize: Style.font.icon
          }

          MouseArea {
            id: repMouse
            anchors.fill: parent
            hoverEnabled: true
            enabled: panel.canRepeat
            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: panel.cycleRepeatRequested()
          }
        }

        Rectangle {
          width: Style.space(4)
          height: Style.space(4)
          radius: width / 2
          color: panel.accent
          anchors.horizontalCenter: parent.horizontalCenter
          anchors.top: repBox.bottom
          anchors.topMargin: Style.space(3)
          visible: panel.repeatMode !== "off"
        }
      }
    }

    // Volume slider strip (native PanelSlider + click icon to mute/unmute)
    BorderSurface {
      width: parent.width
      height: Style.space(34)
      visible: panel.volumeVisible
      radius: panel.artRadius
      color: panel.surfaceSoft
      borderSpec: Border.flat(panel.surfaceBorder, 1)

      Item {
        anchors.fill: parent
        anchors.leftMargin: Style.space(8)
        anchors.rightMargin: Style.space(10)

        BorderSurface {
          id: muteBtn
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(24)
          height: Style.space(24)
          radius: panel.artRadius
          color: muteMouse.containsMouse ? panel.surfaceHover : "transparent"

          Text {
            textFormat: Text.PlainText
            anchors.centerIn: parent
            text: SpotifyModel.volumeGlyph(Math.round(volSlider.liveValue))
            color: Math.round(volSlider.liveValue) === 0 ? panel.fgMuted : panel.fgSub
            font.family: panel.uiFont
            font.pixelSize: Style.font.icon
          }

          MouseArea {
            id: muteMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              if (!panel.activeDevice) return
              if (panel.activeDevice.volume > 0) {
                panel._lastNonZeroVolume = panel.activeDevice.volume
                panel.volumeRequested(0)
              } else {
                panel.volumeRequested(Math.max(10, panel._lastNonZeroVolume))
              }
            }
          }
        }

        PanelSlider {
          id: volSlider
          bar: panel.bar
          anchors.left: muteBtn.right
          anchors.right: volLabel.left
          anchors.verticalCenter: parent.verticalCenter
          anchors.leftMargin: Style.space(4)
          anchors.rightMargin: Style.space(4)
          implicitHeight: Style.space(24)
          minimum: 0
          maximum: 100
          step: 5
          integer: true
          value: panel.activeDevice && panel.activeDevice.volume >= 0 ? panel.activeDevice.volume : 0
          trackHeight: Style.space(4)
          knobSize: Style.space(11)
          trackColor: Commons.Util.alpha(panel.fg, 0.14)
          fillColor: volSlider.dragging ? panel.accent : panel.fgSub
          knobColor: volSlider.dragging ? panel.accent : panel.fg
          onReleased: function(v) { panel.volumeRequested(Math.round(v)) }
        }

        Text {
          id: volLabel
          textFormat: Text.PlainText
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(34)
          horizontalAlignment: Text.AlignRight
          text: panel.t("volume").arg(Commons.I18n.formatNumber(Math.round(volSlider.liveValue)))
          color: volSlider.dragging ? panel.accent : panel.fgMuted
          font.family: panel.uiFont
          font.pixelSize: Style.font.caption
        }
      }
    }

    Text {
      textFormat: Text.PlainText
      visible: !!panel.activeDevice && panel.activeDevice.isRestricted
      text: panel.t("restrictedDevice")
      color: panel.fgMuted
      font.family: panel.uiFont
      font.pixelSize: Style.font.caption
      horizontalAlignment: Text.AlignHCenter
      width: parent.width
    }
  }

  // === Error Banner ===
  BorderSurface {
    width: parent.width
    height: errText.implicitHeight + Style.space(12)
    visible: panel.statusError !== ""
    radius: panel.artRadius
    color: Commons.Util.alpha(bar ? bar.urgent : panel.accent, 0.12)
    borderSpec: Border.flat(Commons.Util.alpha(bar ? bar.urgent : panel.accent, 0.30), 1)

    Text {
      id: errText
      textFormat: Text.PlainText
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.margins: Style.space(10)
      text: panel.statusError
      color: bar ? bar.urgent : panel.accent
      font.family: panel.uiFont
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }
  }

  // === Spotify Connect Devices ===
  PanelSeparator {
    visible: panel.authState === "ok" && panel.devices.length > 0
    foreground: panel.fg
  }

  Column {
    id: deviceList
    visible: panel.authState === "ok" && panel.devices.length > 0
    width: parent.width
    spacing: Style.space(6)

    Item {
      width: parent.width
      height: devHeader.implicitHeight

      PanelSectionHeader {
        id: devHeader
        anchors.left: parent.left
        text: panel.t("devices")
        foreground: panel.fg
        fontFamily: panel.uiFont
      }

      Text {
        textFormat: Text.PlainText
        anchors.right: parent.right
        anchors.baseline: devHeader.baseline
        text: panel.tn("devicesCount", panel.devices.length).arg(Commons.I18n.formatNumber(panel.devices.length))
        color: panel.fgMuted
        font.family: panel.uiFont
        font.pixelSize: Style.font.caption
      }
    }

    Repeater {
      model: panel.devices

      BorderSurface {
        id: devRow
        required property var modelData
        readonly property var deviceItem: modelData || null
        readonly property bool selected: !!(deviceItem && deviceItem.isActive)
        readonly property bool restricted: !!(deviceItem && deviceItem.isRestricted)
        readonly property bool clickable: !!(deviceItem && deviceItem.id && !restricted && !selected)
        readonly property string subtitle: {
          if (!deviceItem) return ""
          if (selected) {
            if (deviceItem.supportsVolume && !restricted && deviceItem.volume >= 0) {
              return panel.t("activeWithVolume").arg(Commons.I18n.formatNumber(deviceItem.volume))
            }
            return panel.t("activeStatus")
          }
          if (restricted) return panel.t("restricted")
          return panel.t("availableStatus")
        }

        width: deviceList.width
        height: Style.space(42)
        radius: panel.artRadius
        color: selected
          ? panel.accentSoft
          : (devMouse.containsMouse && clickable ? panel.surfaceHover : "transparent")
        borderSpec: selected
          ? Border.flat(panel.accentBorder, 1)
          : (devMouse.containsMouse && clickable ? Border.flat(panel.surfaceBorder, 1) : Border.none())
        Behavior on color { ColorAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic } }

        Item {
          anchors.fill: parent
          anchors.leftMargin: Style.space(8)
          anchors.rightMargin: Style.space(10)

          BorderSurface {
            id: devIconBox
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(28)
            height: Style.space(28)
            radius: Math.max(0, panel.artRadius - 2)
            color: devRow.selected ? Commons.Util.alpha(panel.accent, 0.20) : panel.surfaceSoft

            Text {
              textFormat: Text.PlainText
              anchors.centerIn: parent
              text: devRow.deviceItem ? SpotifyModel.deviceGlyph(devRow.deviceItem.type) : ""
              color: devRow.selected ? panel.accent : panel.fgSub
              font.family: panel.uiFont
              font.pixelSize: Style.font.icon
            }
          }

          Column {
            anchors.left: devIconBox.right
            anchors.right: devTrailing.left
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(8)
            spacing: Style.space(1)

            Text {
              textFormat: Text.PlainText
              text: devRow.deviceItem ? (devRow.deviceItem.name || "") : ""
              color: devRow.selected ? panel.fg : panel.fgSub
              font.family: panel.uiFont
              font.pixelSize: Style.font.bodySmall
              font.bold: devRow.selected
              elide: Text.ElideRight
              width: parent.width
            }

            Text {
              textFormat: Text.PlainText
              text: devRow.subtitle
              color: devRow.selected ? panel.accent : panel.fgMuted
              font.family: panel.uiFont
              font.pixelSize: Math.max(9, Style.font.caption - 1)
              elide: Text.ElideRight
              width: parent.width
            }
          }

          Item {
            id: devTrailing
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            width: devRow.selected ? Style.space(18) : (devMouse.containsMouse && devRow.clickable ? switchLbl.implicitWidth + Style.space(4) : 0)
            height: Style.space(20)

            Text {
              textFormat: Text.PlainText
              anchors.centerIn: parent
              visible: devRow.selected
              text: panel.isPlaying ? "󰺢" : "󰄬"
              color: panel.accent
              font.family: panel.uiFont
              font.pixelSize: Style.font.body
            }

            Text {
              id: switchLbl
              textFormat: Text.PlainText
              anchors.centerIn: parent
              visible: !devRow.selected && devMouse.containsMouse && devRow.clickable
              text: panel.t("switchTo")
              color: panel.fgSub
              font.family: panel.uiFont
              font.pixelSize: Style.font.caption
            }
          }
        }

        MouseArea {
          id: devMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: devRow.clickable ? Qt.PointingHandCursor : Qt.ArrowCursor
          onClicked: {
            if (devRow.clickable && devRow.deviceItem) {
              panel.transferRequested(devRow.deviceItem.id)
            }
          }
        }
      }
    }
  }

  // === Subtle Footer ===
  PanelSeparator {
    visible: panel.authState === "ok"
    foreground: panel.fg
  }

  Item {
    visible: panel.authState === "ok"
    width: parent.width
    height: Style.space(22)

    BorderSurface {
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      height: Style.space(22)
      width: syncRow.implicitWidth + Style.space(10)
      radius: panel.artRadius
      color: syncMouse.containsMouse ? panel.surfaceHover : "transparent"

      Row {
        id: syncRow
        anchors.centerIn: parent
        spacing: Style.space(6)

        Rectangle {
          width: Style.space(6)
          height: Style.space(6)
          radius: width / 2
          anchors.verticalCenter: parent.verticalCenter
          color: panel.autoRefresh ? panel.accent : "transparent"
          border.width: panel.autoRefresh ? 0 : 1
          border.color: panel.fgMuted
        }

        Text {
          textFormat: Text.PlainText
          anchors.verticalCenter: parent.verticalCenter
          text: panel.autoRefresh ? panel.t("liveSync") : panel.t("manualSync")
          color: panel.autoRefresh ? panel.fgMuted : panel.accent
          font.family: panel.uiFont
          font.pixelSize: Style.font.caption
        }
      }

      MouseArea {
        id: syncMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: panel.toggleAutoRefreshRequested()
      }
    }

    BorderSurface {
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      height: Style.space(22)
      width: outRow.implicitWidth + Style.space(10)
      radius: panel.artRadius
      color: outMouse.containsMouse ? panel.surfaceHover : "transparent"

      Row {
        id: outRow
        anchors.centerIn: parent
        spacing: Style.space(4)

        Text {
          textFormat: Text.PlainText
          anchors.verticalCenter: parent.verticalCenter
          text: "󰍃"
          color: outMouse.containsMouse ? panel.fgSub : panel.fgMuted
          font.family: panel.uiFont
          font.pixelSize: Style.font.caption + 1
        }

        Text {
          textFormat: Text.PlainText
          anchors.verticalCenter: parent.verticalCenter
          text: panel.t("signOut")
          color: outMouse.containsMouse ? panel.fgSub : panel.fgMuted
          font.family: panel.uiFont
          font.pixelSize: Style.font.caption
        }
      }

      MouseArea {
        id: outMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: panel.signOutRequested()
      }
    }
  }
}
