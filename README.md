# TileShift

[简体中文](README.zh-CN.md) · [Download v0.4.0](https://github.com/tREeFrOGcoder/TileShift/releases/tag/v0.4.0) · [Watch 21 seconds of playback](https://github.com/tREeFrOGcoder/TileShift/releases/download/v0.4.0/TileShift-Demo.mp4)

Turn a folder of photos into a macOS screen saver. Large tiles glide one row at a time, with enough room for portraits and landscapes. TileShift reads the originals where they are, including nested folders. Preview the layout, apply it once and quit the app. macOS runs the saver.

![TileShift showing the built-in landscapes and playback controls](https://raw.githubusercontent.com/tREeFrOGcoder/TileShift/v0.4.0/docs/studio-en.png)

## Get started

The project targets macOS 14 and later. Both the app and the screen saver build for Apple silicon and Intel. Testing so far covers Apple silicon. Third-party saver support and the placement of settings vary by macOS release.

**Build locally** with a recent Xcode toolchain, Python 3 and a logged-in desktop session.

~~~sh
git clone https://github.com/tREeFrOGcoder/TileShift.git
cd TileShift
make -j3 install
open ~/Applications/TileShift.app
~~~

To try the preview without installing, run `make preview` instead of the last two commands. The [release](https://github.com/tREeFrOGcoder/TileShift/releases/tag/v0.4.0) also includes a universal app with an embedded saver. This build uses ad hoc signing and has no Developer ID signature or Apple notarization. [macOS may block a downloaded copy](https://support.apple.com/en-us/102445). Building locally is the recommended path.

1. Click **Choose Photo Folder** or **Choose…**. Leave the optional snapshot box unchecked to read originals in place. Check the contents of subfolders before using them on a shared display.
2. Try **Balanced** for everyday use or **Sharp** for more detail as tiles expand. Adjust the hold time, glide and gap. Click **Apply to Screen Saver**.
3. If running the standalone app, use **Install Saver** to install its plug-in. Select TileShift in [System Settings](https://support.apple.com/guide/mac-help/mchl4b68853d/mac). Set the idle time so the screen saver starts before the display sleeps.
4. Quit TileShift. No login item is required. Reopen **My Albums** to switch folders and apply the new selection. Changes take effect the next time the saver starts.

**Presenting a demo?** The app opens on 14 landscapes drawn by the included Swift code. Space pauses, → advances, ⌘F enters full screen and Esc exits. ⌘D switches between Demo and My Albums and may immediately reveal personal photos. The system screen saver still uses your applied folder.

## What happens to the files?

| Choice | What changes on the next start | Local storage |
|---|---|---|
| **Link a folder** (default) | Scans the folder again, including new photos and removals | A private reference containing its path and directory identity |
| **Create an independent snapshot** (optional) | Keeps a fixed selection. Use Finder to change that copy. | An APFS clone when possible or a full copy of the original files |

TileShift skips hidden entries, symbolic links and the contents of packages. It uses formats readable by ImageIO, including JPEG, HEIC and PNG. If you move or replace a folder, select the new location again. The app and the system saver have [different file access](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox). If the app can preview photos but the saver cannot, reconnect the drive and, where available, open **Screen Saver Options → Grant Access**. Select the same folder. If access remains restricted, choose a folder in Pictures or explicitly create a snapshot. TileShift never silently copies an unavailable source.

Configuration is stored under `~/Pictures/.TileShift`. The active profile holds an album ID and playback settings. Folder references are in `links`, snapshots in `sets`. The optional read-only grant is stored in the saver host's preferences. Previous selections of `~/Pictures/TileShift` keep working. New installs have no private source selected.

**Remove** forgets a linked folder and leaves its files untouched. Removing a snapshot moves that copy and any files added to it to the Trash. Apply another selection before removing the active one. Snapshots preserve embedded camera and location metadata. TileShift has no upload feature or telemetry. Cloud-backed folders may sync or download files through their provider.

## Why tile size matters

A 6224 × 4672 photo would take about **111 MiB** at four bytes per pixel before any row padding. A tile only needs a fraction of those pixels. TileShift uses the image aspect ratio, EXIF orientation, tile dimensions and display scale to request a suitable ImageIO decode. It prepares incoming photos before the glide and limits decoding to two jobs per host process.

[See the same feather detail at two decode sizes](https://github.com/tREeFrOGcoder/TileShift/releases/download/v0.4.0/TileShift-Detail.png). The left side uses a deliberately restricted 256 × 192 decode. The right uses a 1920 × 1441 decode for a 1920 × 1440 tile, about 10.6 MiB of image data. Each panel shows the central 448 × 300 display pixels from the same photo. Both use TileShift's decoder. This controlled example makes no measurements of Apple's screen saver.

- **Eco** requests about 72% of the Balanced dimensions to save memory.
- **Balanced** targets each tile's initial pixel dimensions. A wider tile can scale up slightly later.
- **Sharp** reserves space for growth, subject to source resolution and decode limits.

The layout can leave margins to avoid aggressive cropping. Small albums may use a single row. Optional on-device Vision face framing is off by default. Core Animation handles motion. Actual frame rates depend on the host and display.

## Verify and maintain

~~~sh
make -j3 audit-check
make benchmark
build/Profile "$PWD/build/TileShift.saver" "/path/to/photo-folder" 43 -shufflePhotos NO
build/DetailProbe "/path/to/photo.jpg" new-comparison.png
make source
~~~

The tests use temporary homes and generated images. They cover 38,400 layout states, EXIF rotation, nested changes, cancellation, cross-process settings, demo isolation, installation and rollback backups. The benchmark uses synthetic 29 MP JPEGs. Profile samples two hidden windows. The UI reports image buffers including prefetch, while Profile also measures process footprint. Neither measures physical display FPS, total energy or peak lock-screen memory. DetailProbe writes a new comparison image that may contain private content. Keep it out of commits.

Run `make install` to update. Previous versions go to `~/Library/Application Support/TileShift/Backups`. To roll back, select another screen saver, quit TileShift and restore the saved app and saver. To uninstall, remove `~/Applications/TileShift.app` and `~/Library/Screen Savers/TileShift.saver`. Saved albums remain. The source target packages an explicit list of text files into `dist/TileShift-source.zip`.

## Roadmap

- [ ] Explore a separate desktop wallpaper mode with display-aware resizing, per-monitor framing and a bounded cache. This release only manages the screen saver and leaves desktop wallpaper and lock settings unchanged.

[MIT license](LICENSE) for the source and generated demo artwork. The photographic comparison is a separate release attachment, reserved for illustration and excluded from the software license.
