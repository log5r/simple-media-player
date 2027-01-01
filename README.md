# SimpleMediaPlayer

**English** | [日本語](README.ja.md)

A media player packed with my personal interests.
It supports importing audio and video files, browsing a local library, playlist management, playback controls, lyrics display, and audio visualization.

## Requirements

- Xcode 27.1+ (with Swift 6+ and the Music Understanding SDK; Xcode 27.1 Beta is supported)
- Apple platform SDKs supported by the Xcode project
- macOS 27+, iOS 27+, or iPadOS 27+ (music analysis uses [Music Understanding](https://developer.apple.com/documentation/musicunderstanding))

The [embedded audio metadata support matrix](docs/embedded-audio-metadata.md) ([日本語](docs/embedded-audio-metadata.ja.md)) describes supported fields and formats.
See [extended audio formats](docs/extended-audio-formats.md) ([日本語](docs/extended-audio-formats.ja.md)) for WMA, WavPack, Monkey's Audio, and Musepack playback, caching, and limitations.

## Up Next, timed lyrics, and video resume

Choose **Play Next** or **Play Last** from a track’s menu to queue it, even if it’s already in the queue. Open **Up Next** in the Mac or iPad toolbar or on the iPhone deck. Use the menu beside an upcoming track to move or remove that occurrence. Your library and saved playlists stay unchanged. **Clear Queue** stops playback and removes all entries, including the current one.

Shuffle reorders the tracks after the current one. If Repeat All is on, Shuffle also reorders the tracks that play after the queue wraps. Turning Shuffle off restores the original order with additions and removals applied. Repeat cycles through Off, All, and One. You can still skip to the next track while repeating one track.

For gapless playback, queue tracks with the same sample rate and channel layout. When the next track is ready in time, playback continues automatically and keeps any recorded silence. Compressed files may retain padding if the decoder cannot identify it. If formats differ or preloading is unavailable, the player finishes the current track before loading the next one.

Select a timed lyric to jump to that line. Paused playback stays paused. After scrolling manually, choose **Follow Current Line** to resume automatic scrolling.

When you reopen an unfinished library video, choose whether to resume or start from the beginning. Finishing the video or deleting it from the library clears the saved position.

## Practice and song discovery

Open **Up Next → Practice**, set A and B at the playback positions you want, then choose **Start Loop**. The interval must be at least half a second long. When analysis is available, you can snap to a beat or loop 1, 2, 4 or 8 bars or the current section. Seeking outside the interval ends the loop. You can also save named cue points on library songs and jump to them while paused.

In **Music analysis** on the LED panel, select vocals, drums, bass or other instruments to analyze and display when that part is active. Choose **Song structure and pace** to return to the original view.

In **All Songs → Advanced Search**, filter by the original BPM range, tonic and major or minor key. Playback speed and pitch adjustments leave the results unchanged. Enter a name and choose **Save as Smart Playlist** to keep the search and sort order. The list updates as your library changes.

In **Up Next**, **Similar Songs** adds only the suggestion you select. **Smart Shuffle** favors playing recent songs later. The app keeps up to 100 distinct library songs played for at least 10 seconds in local history. Use **Settings → Playback Controls → Clear Listening History** to erase it.

## System playback controls and video

Use Now Playing in Control Center or on the Lock Screen to play, pause, move between tracks, and seek. Supported headphones and Mac media keys also control playback. Stopping an audio track leaves it available to restart from the beginning. Clearing the queue removes it from Now Playing.

On iPhone and iPad, audio can continue while you use other apps or lock the screen. After an interruption such as a phone call, playback resumes only if the system recommends it and you still want the same item to play. Disconnecting headphones pauses playback.

In either the standard or full-screen video view, open **Audio and Subtitles** to switch between available tracks. Use **Start Picture in Picture** when available to move the video to a floating window. Drag the seek bar to preview a scene and release to jump there. If a preview is unavailable, you can still use the time display.

For videos without artwork, the library can show a frame selected on your device. This leaves the original file and exported tags unchanged. If you explicitly remove artwork, the library keeps it blank.

## iPhone Duo

On the open inner display, the app uses the sidebar, media list, details panel, and LED playback panel. Smaller windows and the closed outer display use the iPhone tabs and deck. Playback and library navigation continue across layout changes. [Layout and verification](docs/iphone-duo.md) describe the supported behavior and Simulator checks.

## Localization

The app supports English and Japanese and follows the system's language preference.
UI text is maintained in `SimpleMediaPlayer/Localizable.xcstrings`; the Music
permission explanation is maintained in `SimpleMediaPlayer/InfoPlist.xcstrings`.
Keep LED faceplate legends (`EQ`, `KEY`, `SPEED`, `VOLUME`, `ON`/`OFF`), `BPM`,
and numeric displays unchanged in both languages. Localize accessibility
descriptions separately. Language-independent catalog entries use
`shouldTranslate: false`.

## Build and Test

The build runs SwiftLint automatically. Before your first build, open the project
in Xcode, let it resolve packages, and choose **Trust & Enable** for the plugin.
This also applies when building with `start.sh`, `install.sh`, or `install-ios.sh`.
See the [SwiftLint guide](docs/swiftlint.md) for lint commands and configuration.

```sh
xcodebuild -project SimpleMediaPlayer.xcodeproj -scheme SimpleMediaPlayer build
xcodebuild -project SimpleMediaPlayer.xcodeproj -scheme SimpleMediaPlayer test
```

On macOS, run `./scripts/benchmark-library.py` to measure initial display, search,
sorting, playlist candidates, and scrolling while adding 500 tracks. It runs
three trials each with 10,000, 50,000, and 100,000 tracks in an isolated
in-memory store and writes results to `.build/library-*/`. Use
`./scripts/benchmark-library.py --help` to select a commit or library size.

## Run Outside Xcode Debugging

Use the repository-local launch script to build and run a normal macOS app
bundle without Xcode's debug run:

```sh
./start.sh
```

With no arguments, the script launches an existing Release build, or builds it
first when it does not exist. Build artifacts are kept under the repository's
gitignored `.build/` directory. The following options are also available and
can be combined:

```sh
./start.sh rebuild       # Clean, rebuild, install in ~/Applications, and launch Release
./start.sh debug         # Build and launch Debug
./start.sh rebuild debug # Clean, rebuild, install in the same location, and launch Debug
```

The app bundle contains the executable at:

```text
.build/DerivedData/Build/Products/Release/SimpleMediaPlayer.app/Contents/MacOS/SimpleMediaPlayer
```

For a distributable macOS build, use Xcode's Product > Archive flow with the
`SimpleMediaPlayer` scheme and export the archived app. iPhone and iPad builds
must be signed and installed through Xcode, Finder, Apple Configurator, or an
equivalent deployment workflow; they are not launched as standalone executable
files like a macOS app.

## Install the macOS App

From the repository root, run this command to build the Release app with ad hoc
signing and install it in `~/Applications`.

```sh
./install.sh --scheme SimpleMediaPlayer
```

If you already built Release with `./start.sh`, you can install that copy directly.

```sh
./install.sh --app .build/DerivedData/Build/Products/Release/SimpleMediaPlayer.app
```

Just before installation, the script force-quits any running copies with the
same bundle ID. You can then open the app from `~/Applications`.
Use `--destination DIR` to choose another folder. Run `./install.sh --help`
to list all options.

## Install on an iPhone

Set up [code signing](#code-signing) and install `xcsift`. Enable Developer Mode on the
iPhone, connect it over USB or Wi-Fi, and wait for it to become available in Xcode.

```sh
./install-ios.sh
```

The script builds and signs the Release app for iPhone, then installs it. If
multiple iPhones are available, use `./install-ios.sh --device UDID` with a UDID
from the list. Open the installed app from the iPhone Home Screen.

## Music Library on iPhone and iPad

On iPhone and iPad, the library menu offers **Play from Music…** and
**Import from Music…**. Both open the system media picker for songs that are
downloaded to the device and have no DRM; Apple Music subscription songs and
protected or cloud-only items are not available.

- **Play from Music…** exports one song to a temporary copy and plays it with
  the app's own player, so the equalizer, key and speed controls, visualizers,
  and music analysis work as usual. Nothing is added to the library. The app
  removes the temporary copy when you replace or clear the queue that contains it.
  Editing, copying, and AAC conversion are disabled for such songs.
- **Import from Music…** exports the selected songs into the app's media
  directory and registers them as regular library items. AAC, Apple Lossless,
  MP3, AIFF, and WAV keep their encoding; other encodings are converted to AAC
  and the result message says so. The song's Music metadata and artwork take
  precedence over tags embedded in the file. Songs already imported from Music
  are skipped. The original in the Music library is never changed.

The feature requires Music library access (`NSAppleMusicUsageDescription`); the
app explains the reason and offers to open Settings when access was denied.

## Media Storage

Imported media files are copied into the app's own media directory and managed
there instead of being referenced directly from their original locations.

For the sandboxed macOS app, the media directory is based on the app's bundle
identifier:

```text
~/Library/Containers/<Bundle ID>/Data/Library/Application Support/<Bundle ID>/Media
```

Files are stored with UUID-based names while preserving their original file
extensions, such as `2E3102B4-4359-4180-A481-C7EAB1DE9E49.mp3`.

## Code Signing

Simulator builds work out of the box. If you don't have access to the default
signing team on macOS, or you're building for a physical iPhone or iPad, set
your Apple Developer Team ID in `Configs/Signing.local.xcconfig` (gitignored).

```
DEVELOPMENT_TEAM = XXXXXXXXXX
```

The app, unit tests, and UI tests share this setting in Debug and Release.
Selecting different teams for individual targets in Xcode can prevent the
macOS app from loading the test bundle.

## License

The source code is licensed under the [MIT License](LICENSE).

The bundled fonts are licensed under the SIL Open Font License (OFL), not MIT:

- DSEG7 Classic Mini — [OFL-DSEG.txt](SimpleMediaPlayer/Resources/Fonts/OFL-DSEG.txt)
- DotGothic16 — [OFL-DotGothic16.txt](SimpleMediaPlayer/Resources/Fonts/OFL-DotGothic16.txt)
- Dotrice — [OFL-Dotrice.txt](SimpleMediaPlayer/Resources/Fonts/OFL-Dotrice.txt)
