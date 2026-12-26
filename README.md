![Mosaic — four illustrated videos playing at different points in their timelines](mosaic.svg)

<p align="center">
  <a href="https://github.com/choilive/mosaic/releases/latest/download/Mosaic-Mac.zip"><strong>Download for Mac</strong></a> &nbsp; · &nbsp;
  <a href="https://github.com/choilive/mosaic/releases/latest/download/Mosaic.html"><strong>Download single-file HTML</strong></a> &nbsp; · &nbsp;
  <a href="https://github.com/choilive/mosaic/releases">Release notes</a>
</p>

Mosaic plays live streams or a folder of videos side by side. Pick a layout, from a pair of clips to a 4 × 2 video wall or a custom grid. Each tile plays at its own pace and takes the next video when it finishes.

**Try it with eight clips and a 2 × 2 grid.** Clips 1–4 start together. If clip 3 ends first, clip 5 takes its place. The other three keep playing. You can expand any tile, scrub through it, then return to the grid without losing your place.

## Choose your player

| | Mac app | Single HTML file |
| --- | --- | --- |
| Start | Unzip and move **Mosaic.app** to Applications | Open **Mosaic.html** in Chrome |
| Requires | Apple silicon and macOS 26+ | A desktop browser with folder selection |
| Cast | Send the video grid directly to a Chromecast | Mirror the tab with Chrome’s Cast menu |
| Playback | AVFoundation with a Metal compositor | Browser video elements |

The Mac build is signed locally and hasn't been notarized by Apple. If macOS blocks it, you can [build from source](#build-from-source).

## Watch live channels

Select **Streams**, paste one link per line and click **Start wall**. For example, you can mix these link formats in the same grid.

```text
https://www.twitch.tv/channelname
https://kick.com/channelname
https://www.youtube.com/watch?v=VIDEO_ID
https://example.com/live/index.m3u8
```

Mosaic pins each channel to a tile. Reopen **Streams** to edit the list. Changing one line keeps the other tiles running. Hover for **Reconnect** or **Fullscreen**. **Stop streams** releases the players. Opening a folder switches back to the shared queue.

**Mac.** Direct HLS works out of the box. To resolve channel pages, install [yt-dlp](https://github.com/yt-dlp/yt-dlp) with `brew install yt-dlp`. Mosaic checks the Homebrew bin directories and requests public HLS renditions, preferring up to 720p per tile. You can also try `youtube.com/@handle/live`. Use the specific video link if a handle fails. No browser cookies are imported.

**Browser.** Direct HLS requires a server that allows cross-origin playback. The HTML includes [hls.js 1.6.13](https://github.com/video-dev/hls.js/tree/v1.6.13) under Apache 2.0. Twitch and YouTube embeds need a web origin. For local testing, put Mosaic.html alone in a new directory, run `python3 -m http.server 8000 --bind 127.0.0.1` there and open [localhost](http://localhost:8000/Mosaic.html).

**Site players.** The browser uses each platform’s embedded player. The Mac also tries it when a channel link cannot be resolved and a player URL is available. These tiles have their own playback and sound controls. Some channels require sign-in, disallow embedding or go offline. Use direct HLS for native casting. Live audio stays on the Mac.

## Drive the wall

Choose **Open folder**, then set the grid size in the top bar. Use **Fit** to see the entire frame or **Fill** to crop away empty space.

**Follow one video.** Click a tile to hear it. Hover to reveal its timeline, pause, skip and expand controls. Click the grid icon to return. Choose **Play all audio** to mix every tile or **Mute all** for silence.

**Change what plays next.** The queue is shared across the wall. Two controls that sound similar can have very different effects.

| I want to… | Use |
| --- | --- |
| Keep watching and mix up the remaining clips | **Queue → Shuffle up next** |
| Replace every tile with a random selection | **Shuffle all** |
| Move every tile forward in order | **Skip all** |
| Play the newest files next | **Sort → Modified · newest** |
| Start the whole folder in the selected order | **Restart all** |
| Send each finished clip to the back of the queue | **Loop** |

With Loop off, tiles go blank as the queue runs out. Mosaic tracks files by folder and name. It skips content hashing so large folders open faster. Separate copies of the same footage can appear together.

### Keyboard shortcuts

| Key | Action |
| --- | --- |
| ← / → | Seek five seconds in the tile under the pointer |
| Space | Pause or resume the grid when it has focus |
| M | Mute or restore the previous audio selection |
| F | Toggle fullscreen or return from a single tile |
| Esc | Leave fullscreen or close a dialog |
| ? | Show the in-app guide |

## Cast to a TV

On Mac, choose **Cast**, select the receiver and start with **1080p at 30 fps**. The TV receives one video containing the entire grid. Expanding a tile expands it on the TV too. Allow a few seconds for the TV buffer to catch up.

In Chrome, choose **Cast → Sources → Cast tab**. Press **F** to hide the player controls. Keep the app or tab open while casting.

<details>
<summary><strong>Picture quality, playback and network troubleshooting</strong></summary>

- **Soft picture** — A 1920-pixel-wide stream gives each tile 480 pixels across in a 4 × 2 grid. Switch to 2 × 2 for 960 pixels or expand a single tile.
- **TV missing** — Allow Local Network access and check that both devices are on the same network. Guest Wi-Fi may isolate devices.
- **Buffering** — Try 720p. The 4K mode is experimental and needs a receiver with 4K H.264 decoding.
- **Skipped videos** — Codec support varies by player. Try H.264 in MP4 if a WebM or MKV file won't play.

</details>

<details>
<summary><strong>What leaves my Mac?</strong></summary>

The native app sends a live HLS stream of the composed grid and selected audio. It keeps a short rolling buffer in memory. The receiver cannot browse your folder or download the source files through Mosaic.

Use a trusted network. The stream travels over unencrypted HTTP with a random session path and a receiver IP restriction. The Cast connection accepts local certificates without verifying receiver identity.

</details>

## Build from source

On an Apple silicon Mac with Swift, the macOS 26 SDK or newer, and Python 3 installed, run the following from the repository root.

```sh
bash build.sh
bash checks.sh
open Mosaic.app
```

The HTML edition needs no build step. Edit [Mosaic.html](Mosaic.html) for shared interface and queue changes. [prepare.py](prepare.py) adapts it for WebKit at build time using [controls.js](controls.js).

The Swift player decodes each video with AVFoundation. [Renderer.swift](Renderer.swift) composites the grid once on the GPU. The display and [VideoToolbox encoder](Encoder.swift) share that output. [Transport.swift](Transport.swift) packages H.264 and AAC for the receiver.

[Tests.swift](Tests.swift) covers Cast framing, playlist generation, HTTP media access and audio mixing. Physical receiver playback still needs a separate test.
