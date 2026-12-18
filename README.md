<p align="center"><img src="docs/logo.svg" width="120" alt="Grab logo"></p>

<h1 align="center">Grab</h1>

<p align="center"><b>A fast download manager for Android that also saves videos from web pages. No ads.</b></p>

<p align="center"><a href="https://github.com/Bayraminadresi/grab/releases/latest/download/Grab-arm64-v8a.apk"><b>⬇ Download Grab-arm64-v8a.apk</b></a><br>Android 11+ · 19 MB</p>

---

Grab splits each file into parts and downloads the parts at the same time over several connections, so big files arrive faster. A stopped download continues where it was, even after the phone restarts.

## What you can do

- **Faster downloads**: up to 16 connections per file. When one part finishes early, it takes over half of the slowest part, so no connection waits near the end.
- **Pause and continue**: every part remembers how far it got. If the file changed on the server, the app notices and starts it again instead of making a broken file.
- **Videos from web pages**: open the built-in browser, play the video, and tap *videos* to see what the page loaded. MP4, WebM and MP3 files download as they are; HLS streams (`.m3u8`) let you choose the quality, and their pieces are downloaded, decrypted (AES-128) and joined into one file.
- **Picture and sound joined**: when a site sends the sound separately (HLS audio groups, DASH), both are downloaded and joined into one MP4. HLS videos made of `.ts` pieces are saved as `.mp4` too. This uses Android's own MediaExtractor/MediaMuxer: nothing is re-encoded and no extra library is added.
- **DASH videos** (`.mpd`): found in the browser, with every quality and its size; sound is chosen automatically. Copy-protected (DRM) and live streams are not supported.
- **Copied links**: copy a link in another app, come back to Grab and it asks whether to download it (can be turned off in Settings).
- **Files on this page**: one tap lists every picture, document, archive, music and video file the page links to; pick some and download them together.
- **Subtitles**: subtitle files and the subtitle tracks of HLS videos are listed under the videos and saved as one `.vtt` file.
- **Size before you download**: every found video shows its quality, length and (estimated) size; each HLS quality shows its own size.
- **Tabs**: the browser has tabs (top right), a plain start page and an address bar you can edit; searches go to DuckDuckGo.
- **Add links from anywhere**: paste a link, *Share → Grab* from another app, or let the app offer the link on your clipboard.
- **Queue and speed limit**: choose how many downloads run at the same time and cap the speed.
- **Runs in the background** with progress in the notification shade; you can close the app.
- Finished files go to **Download/Grab**. Open or share them from the list or the notification.
- English and Turkish. Light, dark or system theme.

## Limits

- Videos protected with DRM, and sites that play video as `blob:` streams (for example YouTube), cannot be saved.
- When a stream sends sound separately from the picture, only the picture is saved.
- Live streams cannot be saved.
- Android 15 lets background downloads run about 6 hours a day; after that the app pauses them and you can resume.

## Privacy

- **No account, no ads, no analytics, no trackers.** Files go straight from the server to your phone.
- **Open source.** Anyone can check that the app does exactly what is described here.

## How it works

The download engine is plain Dart in [`lib/engine`](lib/engine) and is tested against a local web server in [`test/engine_test.dart`](test/engine_test.dart):

1. A `Range: bytes=0-0` request tells the file size and whether the server allows byte ranges.
2. The file is cut into ranges; each connection writes its range straight into its place in the file, so nothing has to be joined afterwards.
3. Progress of every range is saved, and `If-Range` with the file's ETag makes sure a resumed download still belongs to the same file.

License: MIT
