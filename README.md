# Omarchy Spotify Connect

A top-bar widget and popup controller for [Omarchy](https://omarchy.org/) that shows live now-playing info and controls **Spotify Connect** devices (speakers, phones, web players, TVs) via the Spotify Web API — even when Spotify isn't playing audio locally over MPRIS.

## Features

- **Bar widget:** themed Spotify glyph with scrolling/eliding `title · artist` label; automatically adapts to horizontal and vertical bars.
- **Intuitive controls:**
  - **Left-click:** open / close the playback panel
  - **Right-click:** play / pause *(opens the panel when idle or unconfigured)*
  - **Middle-click:** next track
  - **Scroll up / down:** previous / next track
- **Popup panel:**
  - Live device status pill, refresh, and open-Spotify shortcut
  - `92×92` lazy-loaded album art (validated strictly against Spotify's CDN hosts)
  - Interactive seek scrubber (`PanelSlider`) with live timestamps
  - Shuffle, previous, play/pause, next, and repeat (`off` / `playlist` / `track`) controls with optimistic UI updates
  - Smooth draggable device volume slider with click-to-mute memory
  - **Connect device switcher** showing active, available, and restricted devices
  - Inline **Auto-refresh** toggle and **Sign out** control
- **Security & hygiene:**
  - Uses **OAuth 2.0 PKCE** (no Client Secret required) with loopback redirect `http://127.0.0.1:43821/callback`
  - Stores OAuth tokens in GNOME Keyring via `secret-tool` (falling back to a `0600` file only if `secret-tool` is unavailable), protected by `flock` during token refresh
  - Makes zero network calls while unconfigured, locked, or when auto-refresh is turned off; respects `429 Retry-After`
  - Every `Text` element uses `Text.PlainText`, dynamic tooltip strings neutralize HTML angle brackets, and API redirects are blocked
- **IPC routes** (for Hyprland keybindings or scripts):
  - `omarchy-shell chriswilson.spotify refresh`
  - `omarchy-shell chriswilson.spotify playPause`
  - `omarchy-shell chriswilson.spotify next`
  - `omarchy-shell chriswilson.spotify previous`

## Requirements

- Omarchy Linux (Quickshell bar)
- Python 3 (standard library only — no `pip` packages needed)
- A **Spotify Premium** account *(required by Spotify's Web API Development Mode and playback control endpoints)*

## Install

```bash
omarchy plugin add https://github.com/nosliwsirhc/omarchy-spotify-connect.git --enable
```

Update later with:

```bash
omarchy plugin update chriswilson.spotify
```

## Setup (Spotify Developer App)

Each user creates their own personal Spotify Developer app (takes about a minute):

1. Open the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard) and sign in.
2. Click **Create app**:
   - **App name:** `Omarchy Spotify Bar` *(any name)*
   - **App description:** `Top bar Spotify Connect widget`
   - **Website:** leave blank
   - **Redirect URI:** enter this exact URL and click **Add** *(Spotify blocks `localhost`; use `127.0.0.1` over `http://` with no trailing slash)*:
     ```text
     http://127.0.0.1:43821/callback
     ```
   - **APIs / SDKs:** check **Web API**
3. Accept the Developer Terms of Service and click **Save**.
4. Open **Settings → Basic Information** and copy your **Client ID** *(you do not need the Client Secret)*.
5. Click the Spotify icon on your Omarchy top bar → **Sign in**, paste your Client ID into the terminal, and approve access in your browser.
   - Or run directly: `python3 ~/.config/omarchy/plugins/chriswilson.spotify/spotify-connect.py auth`

Your Client ID is saved locally to `~/.config/omarchy/spotify-connect.json` (`0600`) and your OAuth tokens are stored in GNOME Keyring — neither is stored inside the plugin folder.

## Options

Configure per-widget options in `~/.config/omarchy/shell.json` or with `omarchy bar set`:

| Option | Type | Default | Description |
| --- | --- | --- | --- |
| `autoRefresh` | boolean | `true` | Enable periodic background polling (`5s` playing, `12s` paused, `15s` idle; stops when screen is locked) |
| `pollIntervalSec` | integer (`3–30`) | `5` | Active playback poll interval in seconds |
| `maxLabelWidth` | integer (`80–360`) | `240` | Maximum bar label width in pixels before scrolling/eliding |
| `hideWhenIdle` | boolean | `false` | Hide the bar icon when nothing is playing |

Example:

```bash
omarchy bar set chriswilson.spotify maxLabelWidth 280 --json
omarchy bar set chriswilson.spotify hideWhenIdle true --json
omarchy bar set chriswilson.spotify autoRefresh false --json
```

## Network disclosure

When signed in with `autoRefresh: true`, the background helper polls `https://api.spotify.com/v1/me/player` at `pollIntervalSec` while playing (backing off while paused or idle and stopping while the session is locked), fetches `https://api.spotify.com/v1/me/player/devices` only while the popup is open, refreshes tokens against `https://accounts.spotify.com/api/token`, and loads album cover images only from `https://i.scdn.co/` or `https://mosaic.scdn.co/` while the popup is visible.

## Development & tests

```bash
python3 test_spotify_connect.py -v
omarchy plugin validate .
omarchy agent look plugin . --set previewAuth=ok --set previewPlaying=true --set 'previewTitle=Track Name' --set 'previewArtist=Artist'
```

## Updates & contributing

I use this plugin daily on my own machine — whenever I make improvements locally, I push them here so you can pull them anytime with `omarchy plugin update chriswilson.spotify`.

Feel free to fork it, tweak it, borrow pieces, open issues, or submit pull requests — do whatever you want with it under the MIT license.

## License

[MIT](LICENSE)
