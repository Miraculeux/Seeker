# Seeker

A native dual-pane file manager for macOS, built with SwiftUI.

## Requirements

- macOS 26 or later
- Apple Silicon for the packaged release
- Swift 6.2 or later to build from source

## Features

**Settings → General → Language** switches Seeker between Follow System (default),
简体中文 and English without reopening windows. Unsupported system languages
fall back to English. Some native macOS menus may require a relaunch.

### File Browsing & Operations

- Independent panes and tabs, with List, Icon and Column views; expandable folders in List view.
- File rows accept the activating click, so double-clicking a file after switching back from another app opens it without an extra double-click.
- Favorites, mounted volumes, a Computer overview, editable paths and navigation history.
- Filename filtering with case-insensitive `*` and `?` wildcards.
- Copy, move, cut/paste, duplicate, rename, batch rename, new files/folders and deletion.
- Copy a single file or folder, browse to the destination, then choose **Paste as Symbolic Link** in the Edit or context menu (or **Link** in the Explorer-style toolbar). Like Paste, a selected folder is the destination; otherwise the selected file's parent or current folder is used. Links use absolute source paths, keep the clipboard intact and support Undo. Existing names are preserved with numbered alternatives; cut and multi-item clipboards are not supported. Moving or deleting the source can break the link.
- Copies preserve empty directories; overwrites require filesystem support for atomic swaps.
- Copying into a same-named folder merges its contents recursively and keeps destination-only items. Same-named files offer Replace, Keep Both, Skip and Cancel, with Apply to all for the remaining batch. Copying within the original folder still creates a numbered duplicate; moves and folder sync retain their separate conflict policies.
- Cross-pane transfers, drag and drop, and browser image imports. Local-file drops support Undo in the receiving pane after the transfer finishes; Undo is unavailable during queued/running transfers so it cannot undo an older action mid-transfer.
- Native file-promise drag and drop: Seeker can offer files and folders for asynchronous delivery and receive promised files into any browser view. Incoming promises are always copied (even with Shift), use the existing conflict handling, and support Undo after import. Existing file URL and legacy filename drag types remain available for local apps. This supplies the public AppKit integration used by compatible drag bridges; actual cross-Mac Screen Sharing support depends on the macOS versions and client and requires testing on both Macs.
- Dropping files back into their original folder does nothing unless Option is held to explicitly create a copy. Shift-drag still moves files to another folder; press Escape during a drag to cancel. Copy/Paste within the same folder still creates numbered duplicates.
- Trash browsing and Put Back: Seeker remembers original locations for items it trashes; other items require a restore folder.
- ZIP compression and extraction of ZIP, CPGZ and CPIO archives.
- Quick Look, Auto Preview, file information, sharing and Open Terminal Here.
  The Info panel shows tags, audio details and embedded cover art for FLAC and Ogg (Vorbis/Opus). Without a cover it uses the usual Quick Look preview.
- **Video Summary:** select a supported video and click the film-stack
  toolbar icon, or right-click it and choose **Generate Video Summary**. A
  standalone window automatically generates up to 16 timestamped representative
  frames, with cancellation, regeneration and PNG contact-sheet export.
  MP4, MOV and M4V prefer macOS decoding; unsupported native codecs fall back
  to FFmpeg. MKV, WebM, AVI, MPG/MPEG, TS/MTS/M2TS, WMV, FLV, VOB, OGV,
  3GP/3G2, MXF, ASF, DIVX and F4V use FFmpeg. Actual codec support depends on
  the installed FFmpeg build. The source video is never modified.
- Configurable columns, appearance, shortcuts and per-folder view settings.
- **Always Open With:** sets the macOS default application for the file's content
  type, so Finder and Seeker both use it. macOS may request confirmation; failed
  changes are reported without saving a new preference. Extensions sharing a
  content type change together. Remove the choice in the context menu or
  **Settings → File Types** to restore the previous system default (unless it
  has since been changed outside Seeker). If there was no previous handler,
  choose a replacement in Finder's Get Info window. Older Seeker-only choices
  must be selected again to apply to Finder.

**Clear Extended Attributes** is available for application bundles. It requires
administrator authorization and permanently removes all extended attributes,
including quarantine, Finder tags and custom metadata. Use only on trusted apps.

### Search & Folder Tools

- **Search:** filename wildcards or indexed text through Spotlight, with optional recursive searching.
- **Find Duplicates:** content-hash detection, linked duplicate groups, comparison explorers and bulk Move to Trash. Scans selected folders in the active visible pane, or its current directory when no folders are selected; a hidden right pane is never the active scan source.
- **Compare Folders:** find entries unique to each side by name or relative path, not by file contents.
- **Sync Folders:** preview and apply Update, Mirror or Two-way plans based on file size and modification time. Mirror moves destination-only files to Trash; Update and Two-way do not delete.
- **Similar Images:** visual matching with Vision, perceptual hashing and optional semantic scoring.
- **Semantic Search:** text-to-image search with local Core ML models, OCR matching and cached image analysis.

The tool-window bar brings existing search, comparison and sync windows forward without restarting their tasks.

Video summaries use local AVFoundation or FFmpeg decoding, sparse sampling approximately
every 30 seconds (at least 16 candidates for videos long enough, capped at 240),
black/white-frame and sharpness filtering, perceptual deduplication and temporal
coverage. Short scenes can be missed; repetitive videos may yield fewer than 16
frames. This is a visual overview, not an AI or audio-based semantic summary.
Summaries are cached under `~/Library/Caches/<bundleID>/video-summaries/`, bounded
to 128 MB and invalidated by source path, size and modification time.
**Generate Again** bypasses cached results.
**Settings → General → Caches → Video Summary Cache → Clear Cache** deletes
video summary cache files independently of icon-view thumbnails and exported PNGs.
This section also displays the cache size and can reveal its folder in Seeker.
Open summaries remain visible; subsequent generation can populate the cache again.

FFmpeg is optional and is not bundled or installed automatically. When needed,
Seeker checks for **both `ffmpeg` and `ffprobe`** in PATH, `/opt/homebrew/bin`,
`/usr/local/bin`, `/opt/local/bin`, `~/.local/bin` and `~/bin`. If either is missing,
the summary window explains how to install them, offers a copyable
`brew install ffmpeg` command and links to installation guidance. After installing,
click **Generate Again**; no restart is needed for installations in these common
locations. Native decoding and existing cached summaries do not require FFmpeg.

### Metadata & Conversion

- Edit image EXIF/IPTC fields and remove GPS, camera serial numbers and private comments.
- Edit audio/video tags for MP3, FLAC, MP4/M4A/MOV, AIFF, DSF, DFF, Matroska/WebM and AVI; cover art is available where supported.
  If tags cannot be read, saving is disabled for that file. Batch edits skip failed reads and report them.
  The editor also reads legacy QuickTime text fields and Matroska Segment titles. Edits use MP4-style tags and Matroska Tags, respectively.
  Native readers limit metadata payloads to 64 MiB (32 MiB for the Ogg header scan), independent of the media file size.
- Read-only tags for WAV, AAC, OGG, Opus, WMA, TS, MPG/MPEG, WMV and FLV.
- Convert NetEase Cloud Music `.ncm` files to MP3 or FLAC, with tags and cover art when available.

### AI Models

Download a model in **Settings → AI Models** before using Semantic Search or optional semantic image scoring.
SigLIP 2 Base Multilingual is the default; MobileCLIP-S2 and S0 are English-optimized alternatives.
Inference runs locally. Download sources and model storage are configurable in the same settings tab.

## Common Shortcuts

These defaults are configurable in **Settings → Shortcuts**:

| Action | Shortcut |
|---|---|
| Open / Rename | ⌘O / Return |
| New Folder / New File | ⌘⇧N / ⌘⌥N |
| Move to Trash | ⌘⌫ |
| Copy / Move to Other Pane | ⌘⇧C / ⌘⇧M |
| Back / Forward | ⌘[ / ⌘] |
| Enclosing Folder / Go to Folder | ⌘↑ / ⌘⇧G |
| Show Hidden Files | ⌘⇧. |
| Toggle Dual Pane / Favorites | ⌘U / ⌘B |
| List / Icon / Column View | ⌘1 / ⌘2 / ⌘3 |
| New Tab / Close Tab | ⌘T / ⌘W |

Space opens Quick Look; → / ← expand or collapse folders in List view.
These controls are separate from the configurable shortcuts above.

## URL Integration

Use `seeker://open?path=…` to open a folder or `seeker://reveal?path=…`
to select an item in its parent folder. URL-encode the path when needed.

## Build & Install

```bash
swift build
swift run
```

To package an arm64 release:

```bash
./scripts/build-release.sh 1.1.0
```

The script creates a DMG in `dist/`. It uses an available code-signing identity,
or ad-hoc signing if none is available; override with `SIGN_IDENTITY`.
Builds are not notarized.

To build, install and launch the local release without creating a DMG:

```bash
./scripts/build-release.sh --install
```

Install mode gracefully quits the installed app, backs it up, replaces the whole
bundle in `/Applications`, verifies its signature and contents, and checks that
the new app stays running for three seconds. If replacement, verification or
launch fails, it restores the previous version (and relaunches it if it was
running). If the old app refuses to quit within 30 seconds, installation stops
without replacing it. Finish active file transfers before installing.
The destination must be writable; `INSTALL_DIR` can override it with an existing
absolute directory. Concurrent installations to the same directory are rejected.
If automatic recovery fails, the script reports where it retained the backup.
Temporary build directories are unique and cleaned up on exit.

The optional version argument labels the DMG; it does not change the version in
`Info.plist`. Tests and Git commits remain separate steps.

Open the DMG and drag **Seeker** to **Applications**. Follow macOS security
prompts only for a build you trust. Open Terminal Here may request permission
to control Terminal under **System Settings → Privacy & Security → Automation**.

## Tests & Coverage

```bash
swift test
swift test --enable-code-coverage
swift test --show-codecov-path
```

Release packaging and installation control-flow tests use mocked macOS commands
and do not touch `/Applications`:

```bash
bash scripts/test-build-release.sh
```

Tests cover core file workflows, metadata, search, caches, tokenizers and NCM
conversion using synthetic fixtures. The last command prints the coverage JSON path.
Use the full suite when comparing coverage; overall totals also include UI and startup code.

Trash tests move disposable files and folders to the system Trash and undo the move.
If macOS denies directory listing, the test checks the reported permission error.
Separate Trash view tests use temporary directories to verify multi-volume listings
and partial read failures without querying Finder.

To report application coverage without tests, generated sources or bundled xxHash C:

```bash
BIN_DIR="$(swift build --show-bin-path)"
xcrun llvm-cov report "$BIN_DIR/SeekerTests.xctest/Contents/MacOS/SeekerTests" \
  -instr-profile="$BIN_DIR/codecov/default.profdata" \
  -ignore-filename-regex='/Seeker/Tests/|/\.build/|/CXXHash/'
```

## License

MIT
