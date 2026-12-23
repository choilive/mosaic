# Mosaic

Play a whole folder of videos in a customizable grid. Every tile draws from one shared queue. In a 2 × 2 grid, the first four videos start together. Whichever finishes first gets video five while the other three keep playing.

[Download the latest release](https://github.com/choilive/mosaic/releases/latest) · [Standalone HTML](Mosaic.html)

## Start watching

| Edition | How to run | Chromecast |
| --- | --- | --- |
| Mac | Unzip `Mosaic-Mac.zip` and move `Mosaic.app` to Applications. Requires Apple silicon and macOS 26 or later. | Use **Cast** in Mosaic to send the grid to your TV. |
| Browser | Download `Mosaic.html` and open it in Chrome. The player runs from a single file. | Use Chrome’s **Cast tab** option. |

The Mac build is ad hoc signed. Apple hasn't notarized it, so macOS may block a downloaded copy. You can also build it locally.

Open a folder, pick a grid size and choose a playback order. Try **4 × 2** for eight streams. Mosaic loads videos on demand. It tracks queue entries without scanning the contents of every file, so separate copies of the same video can still appear together.

## Controls

- Hover over a tile to reveal its timeline. Press **←** or **→** to move five seconds in that tile.
- Use the tile’s expand button to watch it alone. The other videos continue playing. On Mac, the TV follows the expanded view.
- **Skip all** advances the entire grid. **Shuffle** randomizes playback. Sort by filename or modification date for a predictable order.
- Audio starts muted. Enable one tile or use the global audio controls.
- Press **?** for the full shortcut list.

## Casting from a Mac

Use the same trusted IPv4 network for the Mac and receiver. Allow Local Network access, choose **Cast**, and start at **1080p / 30 fps / 10 Mbps**. Keep Mosaic open. The TV buffers several seconds of video, so controls take effect on the Mac first.

- **TV missing?** Check Bonjour, guest network isolation and Local Network permission.
- **Playback stalls?** Try 720p and check the Mac firewall. 4K is experimental and requires a receiver that supports 4K H.264.
- **Small tiles look soft?** A 1080p stream gives each tile 480 pixels of width in a 4 × 2 grid. Switch to 2 × 2 for 960 pixels per tile.
- **Files skipped?** Try MP4 or MOV with H.264 or HEVC. AVFoundation and Chrome support different formats, especially WebM and MKV.

### Privacy

The Mac streams the rendered wall over local HTTP. The server restricts access to the receiver IP and a random session path. It keeps a short buffer in memory and does not serve your folder or original files. The stream is unencrypted and Mosaic accepts local Cast certificates without verifying receiver identity. Choose a receiver you recognize on a trusted network.

## Build and test

Use an Apple silicon Mac with Swift, the macOS 26 SDK or newer, and Python 3. Run these commands from the repository root.

```sh
bash build.sh
bash checks.sh
open Mosaic.app
```

The build generates and signs the app locally. The checks cover Cast framing, HLS delivery and audio behavior. Optional `ffprobe` inspects AAC output when an encoder is available. A physical Chromecast is needed to verify network playback.

## How it works

`Mosaic.html` is both the browser player and the source for the Mac interface. During the build, `prepare.py` adapts it with `controls.js` for WebKit. Edit the shared HTML directly and rebuild to update both editions.

Swift manages AVFoundation playback and mixes audio. A Metal-backed Core Image compositor renders the grid once. The local display and VideoToolbox encoder share those frames. Mosaic combines H.264 and AAC into a live HLS stream for the receiver. Only commands and playback state cross the JavaScript bridge.
