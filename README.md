# RawFlow

A macOS 14+ RAW photo and video workflow application. This repository is an **early scaffold**, not a usable photo manager.

## Structure

- `Sources/Core`: shared models and versioned edit recipes.
- `Sources/Catalog`: SwiftData asset model and catalog container.
- `Sources/Imaging`, `Analysis`, `ImportKit`, `ExportKit`: experimental rendering, culling, import, and export modules.
- `Sources/RawFlowUI`, `RawFlowApp`: initial SwiftUI library screen and application entry point.
- `Tests/CoreTests`: initial recipe and catalog tests.
- `Fixtures`: local test media (not committed).

The package has no third-party dependencies. The intended release configuration is sandboxed with user-selected file access and security-scoped bookmarks; `RawFlow.entitlements` is attached to the Xcode app target. Folder selection and bookmark creation are implemented; automatic volume discovery is not.

## Development

Install a current Xcode with its macOS SDK and select it using `xcode-select`. Open `Package.swift` in Xcode or run `swift test` from this directory. The initial `RawFlow.xcodeproj` defines an app target and attaches the entitlements. Signing and notarization configuration remain to be completed. `swift run RawFlow` can run the Swift package executable in a compatible development environment, but does not apply the app entitlements.

## Milestone 1 status

Incomplete: the package boundaries, initial catalog schema, UI shell, and entitlement file are drafted. The Swift package builds and its initial tests pass. The Xcode app target has not yet been verified: package resolution in the current sandbox cannot write Xcode’s user cache. The catalog schema is preliminary and has no migration plan. Folder-based import is in progress as described below; basic culling, editing, and export are experimental; video playback is not implemented. No RAW fixtures or performance measurements are included.

Once the toolchain is available, run `swift test`, launch the app, confirm the empty library appears, and verify that a persistent catalog reopens. Do not use this scaffold for an irreplaceable catalog.

## Import preview (in progress)

Open the app, select **Import folder…**, choose a folder or mounted card, and wait for scanning. Select files, choose an existing destination folder for the default **Copy files** option, then click **Import selected**. Copies are streamed to a temporary file and verified with SHA-256 before being placed in the destination; existing destination names are never overwritten. Originals are not deleted. Referenced items keep a security-scoped bookmark in the catalog. A failed catalog save after copying leaves the verified copy in the destination for manual recovery.

This is an early import slice, not a completed milestone. Volume discovery, incremental display while scanning, date/type/camera filters, RAW+JPEG stacks, custom naming/folders, cancellation/resume UI, video thumbnails, and large-card performance testing remain outstanding. ImageIO may generate a thumbnail when an embedded preview is unavailable. Duplicate detection currently uses filename, size, and EXIF capture time (falling back to modification time); it can produce false matches and is not content-based. Imported image previews attempt to restore security-scoped bookmarks; restoration after relaunch and actual sandboxed app behavior need end-to-end verification. No real Sony fixtures have been tested. Scanning reports directory-enumeration failures but individual unreadable file metadata may be skipped. Do not rely on this as a backup or production catalog.

## Library preview

Select an imported photo to rate it (1–5), flag it as picked (P) or rejected (X), or clear its flag (U). Use the filter and filename search to narrow the grid, and double-click a thumbnail to open it in Develop (press E for a larger preview). Ratings and flags are stored in the catalog. The grid, shortcuts, bookmark restoration, and persistence still need hands-on testing in the signed app. Zoom/pan, compare, and auto-cull remain unimplemented.

## Develop preview (experimental)

Select a library image and click **Develop** (or press D). Exposure, contrast, highlights, shadows, warmth, tint, vibrance, saturation, sharpening, and lens-correction settings are saved as a catalog recipe when you click Save; Cancel discards changes. Before shows the unadjusted image. The source file is not intentionally modified. ARW uses CIRAWFilter when available; other formats use Core Image. This is an early proxy renderer, not the completed Develop milestone: crop, precise RAW white balance, noise reduction, histogram, local/portrait tools, and history are absent, and library thumbnails do not yet reflect edits. RAW behavior and performance have not been verified with Sony fixtures. The automated rendering test currently fails in the restricted test environment because Core Image returns no rendered image, including with a software fallback; it must be investigated on a normal app launch before relying on this editor.

The Develop window now includes a bottom filmstrip, previous/next controls, ratings, pick/reject buttons, and a persistent **Select for export** checkbox. Edits are saved when switching photos or clicking Done. The library can filter export selections or photos rated at least 3, 4, or 5 stars. An experimental JPEG export path is available as described below. The filmstrip contains the library items visible when Develop opens. These controls and the optional catalog field still require testing against an existing persistent catalog and a signed app.

Apple's Foundation Models framework may offer on-device image understanding on supported systems, but availability and OS requirements vary. This is a future enhancement, not an implemented learning feature. Any adaptive suggestions should be optional and reviewable, use locally stored user feedback, and have a non-AI fallback for macOS 14 and unsupported devices.

## JPEG export (experimental)

In Library, use the rating filter, click **Select visible for export**, use **Export settings…** to choose quality, long edge and metadata options, then click **Export selected…**. Individual photos can be marked in Library or Develop. Files are rendered one at a time away from the UI and written to a temporary file before being moved into place; existing destination files are only replaced when the option is enabled and confirmed. Errors are reported per file, and export selections remain selected. Video export is not supported.

The user has confirmed JPEG export works on their Mac; the Core Image render test still fails in the restricted agent environment. JPEGs default to 85% quality and a 2560-pixel long edge; original dimensions and other sizes are available. Common EXIF, TIFF and IPTC metadata is retained by default; GPS and maker notes are not copied, but IPTC and other retained text can still contain location information. Original EXIF dimensions are updated and the output orientation is set to 1. Metadata preservation and color-profile/preview matching have not been verified end to end with real camera files. There is no cancellation, progress persistence, resume, watermark, or queue across relaunches. Do not use as a production export workflow until tested with real photos and output inspected.

Develop includes Portrait, Landscape, and B&W creative starting looks. They replace current adjustments and are not camera-matching profiles. Lens correction is applied only when CIRAWFilter reports it is supported; other files are unaffected. The preview is downscaled before sharpening, so sharpening may not match full-resolution export. Neither the new controls nor Sony RAW lens support have been verified with camera fixtures. The existing render test fails in this environment.

A disk-backed catalog test confirms ratings, export selection, and recipes survive reopening in the test environment. A separate diagnostic showed that even a plain 4×4 CIImage cannot be rendered by a software CIContext in this restricted execution environment; this does not establish whether rendering works in a normal signed app. Editing and export must be verified there before the application can be considered functional.

The menu bar offers File → Import Folder and Export Selected, Library → Show Library and Develop Selected Photo, and Help → Copy Debug Info. The debug report includes system and app versions, catalog counts, and the latest session error; errors can contain filenames and paths, so review the clipboard before sharing. In Library, open **Export settings…** and enable **Replace existing JPEGs** to replace matching exported files after a confirmation. RawFlow protects paths of catalog originals, rejects ambiguous duplicate output names within one export, and writes a new temporary JPEG before atomically replacing an existing output. The selection is not a persistent export queue.

## Auto-cull preview

Click **Analyze photos**, then **Review suggestions**. The background pass analyzes at most a 512-pixel preview per image, one at a time. It flags mean luminance below 12/255 as very dark, shadow clipping above 55% of pixels at or below 3/255, highlight clipping above 25% at or above 252/255, and Laplacian variance below 35 as possibly soft (excluding very dark or almost-white images). Empty files and unreadable previews are also flagged; unavailable files are reported separately, not called corrupt. These thresholds are provisional, have not been calibrated on Sony fixtures, and can flag intentionally dark, bright, or low-detail images. Keep and Reject save flags; they do not delete files. Stop analysis finishes the current image and retains completed results. Rerunning retains reviewed decisions when the reason tags have not changed.

This is not the complete auto-cull milestone: face/eye analysis, duplicate detection, saliency-region or ISO normalization, motion-blur classification, scoring precision, threshold controls, automatic post-import execution, bulk review and Trash/undo are not implemented. Test generated images pass, but real camera previews, large libraries, and persistent catalog migration require hands-on testing.

Develop now fills the main app window; click Done to save and return to Library. The 2560-pixel export default favors smaller files, so choose Original size for full resolution. JPEGs do not embed RawFlow recipes; recipes remain in the catalog.

## Auto Beautify (experimental)

In Develop, **Auto Beautify** uses Apple Vision locally on an oriented thumbnail to detect faces and classify possible nature scenes. It applies a gentle shadow, vibrance and sharpening adjustment and, for detected faces, a soft elliptical face-region blur. The Face smoothing slider and Undo Auto Beautify allow adjustment and reversal. Detected regions and edits are stored in the recipe; no photo is uploaded. This is not skin segmentation or a learned personal model: smoothing can affect eyes, hair, or other details, and scene classification can be wrong. Check results before export. Face-region alignment, real Sony images, and the preview/export output have not been validated; the Core Image render test remains unavailable in the restricted environment.

Develop now has a Before/After toggle (backslash), a corner exposure slider, and one local lighting mask per photo. Choose Oval, Rectangle or Brush and drag on the image; adjust Area light and Feather. Drawing another mask replaces the previous one. Masks and adjustments are stored in the recipe and applied by the same pipeline during export. This is an experimental single-mask implementation rather than Lightroom's full mask stack; preview/export alignment, RAW orientation, and rendering on real photos still need hands-on verification. The restricted agent environment cannot complete the Core Image render test. Auto Beautify now uses stronger starting values, which can be undone or changed.

Export opens a thumbnail review each time. Uncheck unwanted photos before choosing a folder; cancelling keeps the existing export selection. When export starts, unchecked photos are removed from that selection. Replacement of existing JPEGs is enabled by default and confirmed before export. Catalog originals are protected.

New copy imports put RAWs in a `RAW` subfolder and other imported media in `Other Originals` under the chosen destination. This does not move previously imported files; referenced imports stay where they are. The **Undeveloped RAW** filter includes RAWs whose saved recipe matches the unadjusted defaults; it excludes unreadable or unknown-version recipes. You can move one or all visible matching RAWs to Trash after a count-and-size confirmation. This moves the actual original, including files referenced on a removable drive; restoration is through Finder's Trash. Trash behavior with removable drives and security-scoped bookmarks requires hands-on testing in the signed app.

The Library shows an export checkbox on each thumbnail. Export review takes a snapshot of selected assets and initializes its checkboxes from that snapshot; cancelling leaves the catalog selection unchanged. Help → Copy Debug Info includes up to 40 recent recorded actions stored in the app's local preferences across launches. It is not a complete event log and may contain filenames or error paths; review before sharing.

The Light sliders run from -100 to 100. Exposure reaches pure white and pure black at its ends. Highlights and Shadows brighten or darken their own tones by a luminance gain that keeps hue. Highlights and Shadows sliders use negative values to darken and positive values to brighten. The displayed Highlights value is the inverse of the legacy stored value. Highlights and shadows now use a consistent tonal curve in both directions, so existing tonal adjustments may look different. The curve direction is covered by numerical tests; Core Image visual output for all sliders still requires verification on a normal Mac app launch.

### MergeKit prototype

The Develop merge feature uses `Sources/Imaging/PhotoMerger.swift`, not this package. `Packages/MergeKit` contains experimental burst-processing components: linear RGB merging with shared channel decisions, translation-only pyramid alignment, provisional noise estimation, and a macOS RAW decoder that renders regions. These components are not yet connected into a complete merge tool. Rotation, local alignment, robust motion handling, output files and reports remain unfinished. The RAW decoder has not been tested on a Sony file, and the prototype must not be used for actual photo merges. No real-image quality, performance, memory, or source-integrity claims have been verified.

Run its tests with `swift test --package-path Packages/MergeKit`.

### Sony AF metadata (experimental)

The separate `Packages/SonyAFKit` package reads a limited set of plainly stored Sony MakerNote and EXIF tags using bounded file reads. It skips the excluded MakerNote blocks, reports HEIF as unsupported, and leaves Eye AF status unknown. The Library's large photo preview can show an orange focus rectangle and Vision-detected face boxes; press F to toggle the overlay. A dashed focus rectangle means the camera-reported location could be its default center. Face and eye information is labeled as image analysis, not Eye AF. Metadata and image analysis are local and do not write to the source.

All Sony models and the assumption that focus coordinates are unrotated are **unverified**: there are no real camera fixtures in this project. The overlay has not been checked against a rotated or cropped photograph. The reader can return partial results for missing, unsupported, or malformed metadata. Vision uses an embedded preview when available; it can fail or misidentify subjects, and sharpness numbers are not calibrated. The preview now offers experimental full-resolution focus zoom, crop, rotation and straighten, along with review-only focus diagnostics. These are not yet validated in a running UI or against real files. Preview Keep/Reject overrides are stored in the catalog; Dismiss is local to the preview. The main batch culling logic remains unchanged. The validator does not yet perform an ExifTool comparison.

To try your ARW, import it into RawFlow and double-click its thumbnail. Inspect the focus rectangle and the AF information below the photo; compare it with the focus location shown by your camera or an independent tool. A missing rectangle means the required plain tags were not found. Keep a copy of any file you want to use as a repeatable fixture in `Fixtures/`; that directory is excluded from Git. Run synthetic tests with `swift test --package-path Packages/SonyAFKit`.

The experimental coordinate report tool can be run with:

```sh
swift run --package-path Packages/SonyAFKit sonyaf-validate /path/to/photos --output /path/to/new-empty-report
```

It writes local overlay images for both coordinate assumptions, per-file JSON and an HTML index. It does not currently generate `comparison.csv`; a report does not establish that either assumption or any camera model is correct.

### Open the latest local build

Double-click **Run RawFlow.command** in the project folder. It builds the current source, creates an ad-hoc-signed app in `.build/runner/RawFlow.app`, and opens that app. The launcher stops any running RawFlow process before starting the updated build. It force-closes a process that does not stop after a short wait, so save edits before running it. The older `RawFlow.app` in the project folder is not replaced. If macOS blocks the launcher the first time, open it from Terminal with `./'Run RawFlow.command'` or use Finder’s Open command.

Help → Copy Debug Info includes the source revision for apps made by this launcher. A `-modified` suffix means source files had uncommitted changes at build time. The launcher uses the app’s existing sandbox entitlements and bundle identifier; if macOS asks for file access again, reselect the folder. Development builds and security-scoped bookmark behavior still need verification on the target Mac.

### Import, Develop zoom, and RAW removal

The import screen can filter to **Today's photos** (capture date, or file modification date when capture date is unavailable) and **Only new photos**. RawFlow stores content fingerprints and imported file paths locally in its application support folder, and tries to add existing catalog originals to that history on the next scan. Scanning reads each file to calculate its fingerprint and may take time. If an old catalog file cannot be accessed, legacy filename/size/date matching is only a fallback and may be uncertain. Copies are stored in the destination's `RAW` and `Other Originals` subfolders.

In Develop, double-click the photo for 100% zoom and double-click again to fit. Select the magnifying-glass tool or hold Command while dragging to zoom to a rectangle. Zooming requests a full-resolution render with the current edits; rendering can take time. **Export Photo** proposes the original filename and exports a full-resolution JPEG; the save dialog lets you choose the destination. Batch export retains its separate size setting.

The import screen can move selected RAW files from the source folder to macOS Trash, and Develop can move the current catalog RAW to Trash. Both require confirmation and act on the actual files, including files on a card. The import action skips files currently referenced by the catalog; Develop removes the catalog entry after a successful move. There is no in-app undo: use Finder’s Trash to restore files while the volume is available. These actions and full-resolution Develop rendering require testing in the signed app with real files.

When an import destination contains a file with the same name, RawFlow compares its contents with the source. For identical files it asks once whether to replace all identical conflicts or skip all identical conflicts during that import. Same-name files with different contents are preserved and imported under a numbered name. Errors for individual files are reported after the remaining selections have been attempted. The **Only new photos** filter can skip files already recorded in import history before a destination conflict occurs.

### Heal and remove (experimental)

In Develop, choose **Heal brush** or **Remove object**, set brush size, edge hardness and strength, and paint the area. A circular cursor shows the brush diameter, and the pending strokes are shown in red; click **Apply heal** or **Remove painted area**. Develop’s Undo and Redo buttons (Command-Z and Shift-Command-Z) work during the current editing session. Strokes are saved as non-destructive recipe data and are applied when rendering or exporting; original photos are not rewritten.

The default **Automatic nearby texture** option compares nearby patches from the same image and adjusts the sampled patch toward the surrounding tone. It is a local image-matching algorithm, not a trained AI or generative fill. It can work for small, similar textures but may repeat details or produce visible seams, especially around large objects, people, complex backgrounds, or edges. Heal and Remove use the same matching algorithm with different starting brush sizes. For another photo, select an imported image under Sample. The current implementation samples that photo at corresponding positions and provides manual horizontal and vertical shifts; it does **not** automatically align handheld frames. Use similarly framed images, check the result, and undo if it looks wrong. The source photo must remain accessible for future renders and exports. Retouch currently uses an 8-bit RGB intermediate; quality and performance have not been validated on real RAW files.

### Merge photos (experimental)

In Develop's filmstrip, Control- or Command-click photos to select several, or Shift-click to select a range. The bar above the filmstrip then offers:

- **Merge HDR**: for bracketed exposures; keeps detail in both highlights and shadows.
- **Merge Crisp**: takes the sharpest areas of each photo, for focus stacks or partly blurred bursts.
- **Merge Best**: weighs exposure and sharpness together, and averages matching areas to reduce noise.

Photos must show the same scene at the same dimensions (2 to 20 photos). One is chosen automatically as the reference: it supplies the framing and everything that moved. The others are aligned to it with Vision. Areas that differ in tone or texture are replaced with the reference photo, developed at each frame's exposure, so a moving subject appears once. Moved areas therefore gain no extra range, sharpness or noise reduction from the other photos. Photos that cannot be aligned are skipped and named. Merging starts from the original files, so existing Develop adjustments are not included.

The result is a new uncompressed 16-bit Display P3 TIFF (about 8 bytes per pixel) that is added to the library and opened in Develop. Originals are never changed. The shaders were checked with simulated brackets, focus stacks and noisy bursts; results on real Sony RAW files still need review.

### Crop, level and panels

In Develop, **Crop & level** has a Crop button, a ratio picker and a Straighten slider (up to 15 degrees either way). The frame stays inside the turned photo, so there are no empty corners. Cropping is saved in the recipe, runs after all other edits, and applies to exports; the original file is not changed. Presets keep the current crop. Return applies the crop, brush or other tool in use and Escape cancels it; neither key leaves Develop.

The Develop controls are grouped into panels that open and close with a click. Each panel's state is remembered.

### Delete from disk

Right-click a photo in the filmstrip or Library, or select several and click **Delete from Disk…**. After confirmation the actual files move to the macOS Trash and their catalog entries are removed. Files used by another catalog entry are kept.

### Tags and export names

After import, Apple Vision looks at each photo on this Mac and suggests tags; photos already in the catalog are tagged too. Edit them in the Library side panel or in Develop's **Tags** panel. The Library search finds tags as well as file names, and every word must match. Exported JPEGs carry the tags as IPTC keywords, which Spotlight and other photo apps can search. RAW originals are not modified.

Exports are named by capture date and first tag, such as `2026-12-23_11-26-48_dog.jpg`; photos taken in the same second get a number. RawFlow remembers the last export folder, and separately the last folder used for merges.

### Render and export failures

Exports and previews report rendering errors instead of silently omitting edits. RAW rendering requires a working CIRAWFilter decoder; an embedded preview is not substituted. Failed files are reported individually during batch export.

### Batch focus suggestions

Analyze photos combines exposure checks with SmartCull focus review and groups photos taken within three seconds when their perceptual fingerprints are similar. The best frame is a provisional suggestion based on exposure, focus review and preview sharpness. The app does not automatically reject or delete anything. Similarity and focus can be wrong, especially with moving subjects; review the suggested group. Sharpness scores use previews and are not full-resolution focus measurements.

### Clean Portrait (experimental)

In Develop or the Library, **Clean Portrait** removes background people and objects around a subject you choose. Review the preview, then apply or discard it. It needs two local models that are not in git; `scripts/install-portrait-models.sh` installs them from archives you supply. These edits export as full-resolution PNG with a JSON sidecar, not JPEG. See [docs/CleanPortrait.md](docs/CleanPortrait.md) for setup and limits, and [CHANGELOG.md](CHANGELOG.md) for recent changes.

### Library sidebar

The sidebar lists all imported photos, whatever filter the grid uses. Choose how to group and sort them at the top of the list. Click a photo to find it in the grid, or double-click to open it in Develop.
