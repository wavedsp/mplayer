# MPlayer

MPlayer is the native macOS port of WPlayer: a playlist-focused audio player
for MacOS, with a desktop layout intentionally close to WPlayer.
It uses AppKit and AVFoundation for the native UI and playback, with a bundled
FFmpeg 9.0.2 for formats macOS cannot decode. TagLib 2.3.2 is built into the app
for metadata and embedded artwork editing. The LGPL licenses and source of both
are included under `third_party` (see `THIRD_PARTY_NOTICES.md`).

## Features

- Persistent named playlists under `~/.mplayer`
- Each playlist remembers its selected file and playback position (the 200 most
  recently used playlists are kept); switching back reselects that file, and
  playing it resumes where it stopped. Previous/next and automatic advance start
  from the beginning, and Stop resets the saved position
- Drag/drop and multi-file import
- WAV, MP3, M4A, AAC, AIFF, CAF, FLAC, RAW and PCM playback through AVFoundation;
  WMA, Ogg Vorbis, Opus, APE, WavPack and Musepack through FFmpeg (also used for
  any file AVFoundation rejects)
- On first run (and after an upgrade) MPlayer detects which file types it can
  open: RAW, PCM and WAV always; the FFmpeg types whose demuxer and decoder are
  in the bundled FFmpeg; and those of MP3, M4A, M4B, AAC, AIFF/AIF/AIFC, CAF,
  FLAC, AC-3, E-AC-3, AMR and AU/SND that AVFoundation reports. A type MPlayer
  accepted before detection that AVFoundation omits is kept, and played through
  FFmpeg, when the bundled FFmpeg can decode it. The list is saved
  as `FormatCapabilities` in the app preferences and gates the open panel,
  drag/drop, Open With and command-line files; MPlayer > Detect Supported
  Formats re-runs the detection. Playlists keep files whose type is no longer
  detected
- Configurable raw PCM sample rate, channels and bit depth
- Persistent raw PCM format display in the status bar; click it to open Settings
- In-order, list-loop, shuffle, random, repeat-one and single-file modes
- Seeking, volume, mute, previous/next and five-second skip controls
- Numeric volume percentage with 1% steps for dragging, arrow keys, scrolling and accessibility controls
- Title, artist, album, duration, audio format and embedded artwork
- Sidecar `.lrc` lyrics (UTF-8 or BOM-marked UTF-16) with synchronized highlighting
  centered in the lyrics panel; without a sidecar, embedded lyrics (ID3v2 USLT,
  MP4, Xiph, ASF) are shown. Unreadable lyrics are reported in the status bar
- Browsing another file shows its lyrics without playback highlighting; click the
  song name above the playback controls to return to the playing file and resume synchronized lyrics
- Reveal in Finder and open the original file in the sibling MSap app
- Follow macOS appearance or choose Light/Dark, with Blue, Green, Red, Purple
  and Grey color schemes in Settings (Command-comma); choices persist across launches
- Solid selection highlights match the accent used by buttons and sliders
- Embedded cover artwork reloads when selecting tracks from saved playlists
- Fold file information down to playback controls using the chevron beside the
  playback status, or View > Show File Information
- View > Show Lyrics toggles lyrics; both visibility choices persist across launches
- Songs without embedded artwork use the full metadata area without an empty cover placeholder
- File property editing and online lookup (see below)
- Drag reordering for playlists and tracks
- Help > MPlayer Help (⌘?) opens a scrollable guide to the panels, playing
  modes, formats, lyrics and every shortcut key, in the current appearance and
  accent; MPlayer > About MPlayer shows the version

## Editing file properties

Track > Edit File Properties... (or the pencil button) edits File name, Title,
Artist, Album and cover art; only checked fields are written and a checked empty
tag clears it. With several files selected, File name and Title are disabled and
Artist/Album apply to all. RAW/PCM files only support renaming one file.
Renaming copies the matching `.lrc` to the new name and keeps the original;
an existing file or `.lrc` with the new name blocks the rename. Edits are staged
in hidden copies beside the originals and committed together; any failure,
including a playlist save failure, rolls everything back. Every playlist that
references an edited file is updated, and playback stops first if the playing
file is affected.

## Online properties, lyrics and pictures

Track > Fetch Property... searches LRCLIB in the background and lists candidates
ranked by normalized title, artist, album and duration (a filename such as
`01 - Artist - Title` is used as a hint). Selecting a candidate fills editable
File name, Title, Artist and Album fields with checkboxes and lists lyric
versions with a preview; Refresh lyrics list searches again with the edited
values. Save lyrics replaces the `.lrc` sidecar, and the optional picture
checkbox replaces the front cover with a MusicBrainz/Cover Art Archive image.
Cancel makes no changes.

The refresh button after + and the pencil (or Track > Fetch Confident Matches
for Playlist...) processes the current playlist one file at a time. Only
candidates with exactly matching normalized title and artist, a duration within
3 seconds and the same album (when known) are applied; ambiguous matches are
skipped. It never renames files and never replaces existing lyrics or pictures,
and ends with an updated/skipped/failed report.

Requests are HTTPS-only, size and time bounded, and MusicBrainz requests are
spaced at least 1.1 seconds apart. Service errors are reported rather than
treated as no matches.

Optionally, **Settings > Online lookup > Also search NetEase Cloud Music for
lyrics** (off by default) searches `music.163.com` alongside LRCLIB, which helps
with Chinese songs. Only the title and artist are sent. NetEase candidates show
", NetEase" in the Lyrics column; lyrics are fetched for the five best candidates.
The playlist fetch still prefers an exact LRCLIB match, and only falls back to
NetEase, or borrows NetEase lyrics for an LRCLIB match without any. This uses
NetEase's unofficial, undocumented web API, which may change or stop working at
any time.

## Build

Requirements:

- macOS 12 or later
- Xcode command-line tools (`xcode-select --install`)
- CMake 3.20 or later (`brew install cmake`)
- `nasm` (`brew install nasm`), needed by FFmpeg's x86_64 assembly. The first
  build runs `tools/build-ffmpeg.sh`, which compiles a universal (arm64 and
  x86_64) FFmpeg into `third_party/ffmpeg/install`, so `nasm` is needed even on
  Apple silicon and for arm64-only app builds. Without it FFmpeg's configure
  stops with `nasm not found or too old`. Later builds reuse the installed
  libraries and do not need `nasm` again; delete `third_party/ffmpeg/install`
  to rebuild FFmpeg. The build is decode-only with audio decoders only; every
  demuxer is kept, so audio inside any container still plays.
- An internet connection for that first FFmpeg build, unless
  `third_party/ffmpeg/ffmpeg-9.0.2.tar.xz` is already present

```sh
./build.sh
open build/mplayer.app
```

Use `./build.sh --universal` for a combined Apple silicon and Intel build.

To run appearance, settings, file-editing/lookup and icon regression tests:

```sh
cmake -S . -B build -DMPLAYER_BUILD_TESTS=ON
cmake --build build --parallel
ctest --test-dir build --output-on-failure
```

The appearance tests require a logged-in macOS desktop session and use separate
test preferences, leaving MPlayer's settings and playlists unchanged. The
editing tests use local fixtures and a fake lookup service; set
`MPLAYER_LIVE_TESTS=1` to also query LRCLIB, NetEase and MusicBrainz, and set
`MPLAYER_FFMPEG_FIXTURES` to a folder of WMA/Ogg/Opus files (3 seconds or longer)
to check FFmpeg playback, seeking, stop and end-of-file handling.
