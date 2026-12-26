# Changelog

Notable changes to RawFlow, newest first. Earlier work is recorded in the git history.

## Unreleased

### 2026-12-26: Clean Portrait review and fixes

Review of the uncommitted Clean Portrait work, followed by fixes for the problems found.

**Status:** `swift test` passed on 2026-12-26 at 21:02: 90 tests, 0 failures, 6 skipped. The fixes have not been tried by hand in the app.

#### Added

- Clean Portrait: choose a subject to protect, accept or paint background people and objects to remove, preview the result, then apply or discard it. See [docs/CleanPortrait.md](docs/CleanPortrait.md).
- Clean Portrait for a selection of photos: review them one by one, then export the approved ones.
- Full-resolution PNG export with a `.clean-portrait.json` sidecar. JPEG export is refused for these edits because it changes subject pixels.
- `scripts/install-portrait-models.sh`, which installs the two local models from archives you supply.
- A preview warning when a removal covers more than 15% of the photo. The check already existed but nothing used it.
- A regression test for the safety-margin fix below.

#### Fixed

- Export could refuse a cleanup that the preview had accepted. The subject's safety margin was rounded up again at full size and could touch the removal area, for example on 4032 × 3024 and 4032 × 2268 photos.
- Clean Portrait engine errors now explain the problem instead of showing an error number.
- While a Clean Portrait tool was active it took the pointer from the mask, gradient and eye tools. Starting one of those tools, crop or healing now ends Clean Portrait drawing and keeps its masks.
- Return and Escape now finish Clean Portrait drawing, as they do for other tools.
- Reverting all adjustments now also discards a pending Clean Portrait preview, which previously stayed on screen and blocked export.
- Choosing a starting look no longer removes an applied Clean Portrait edit.
- Importing from Develop now ends a Clean Portrait batch. Previously the next photo opened in Develop restarted it.
- A photo deleted during a batch is skipped. Previously the rest of the batch was dropped.
- The painting hint no longer says the subject's margin cannot be painted. Painting there is possible, but the preview rejects it.

#### Known limits

- Fills can smear, and object proposals are boxes that may include surroundings. Every result needs review.
- The model is loaded again for every render, so adjusting sliders after applying a cleanup may be slow.
- Masks are stored uncompressed in each photo's recipe, which adds several megabytes per cleaned photo.
