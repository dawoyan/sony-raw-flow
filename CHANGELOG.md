# Changelog

Notable changes to RawFlow, newest first. Earlier work is recorded in the git history.

## Unreleased

### 2026-12-26: Animal look refinements

**Status:** builds, and checked in the app on the same cat. Covered by the `swift test` run at 22:04: 106 tests, 0 failures, 6 skipped.

- The color correction now counts the fur as well as the background. Correcting by a blue wall alone gave a white cat a slight yellow tint.
- Dull fur is brightened a little. White fur is still kept from washing out.

### 2026-12-26: Cats and dogs

**Status:** builds, and the Animal look was checked in the app on one cat and one dog. Covered by the `swift test` run at 22:04: 106 tests, 0 failures, 6 skipped.

- New **Animal** look for cats and dogs: removes a blue cast from fur, snow and walls, brings out fur detail, clears the eyes, and keeps white fur from washing out.
- AI Auto, Portrait and **Enhance faces & animals** do this by themselves when a photo has a cat or dog and no human face. **Enhance faces & animals** changes only eyes and fur, not color.
- Animal eye areas now follow the size of the head. They had one fixed size, which covered most of a distant animal's face.

### 2026-12-26: Export at the top of Develop

**Status:** builds, and seen in the app. Covered by the `swift test` run at 22:04: 106 tests, 0 failures, 6 skipped.

- The Export panel is now the first panel in Develop.
- **Select for export** stays visible above the panels while you scroll.

### 2026-12-26: Teeth and eyes fixes

**Status:** builds, and checked in the app on a group photo: real teeth brightened, a finger over a mouth and closed lips left alone. Covered by the `swift test` run at 22:04: 106 tests, 0 failures, 6 skipped.

- Teeth are found by comparing them with the person's own skin. The first version missed a clear smile in a dark photo and brightened a finger held in front of another person's mouth.
- A mouth covered by a hand is skipped.
- Automatic eye light, eye clarity and teeth whitening are stronger.
- Photos saved with the first version keep their other edits, but need **Enhance faces** again for teeth.

### 2026-12-26: Portrait look and contrast

**Status:** `swift test` passed (99 tests, 0 failures, 6 skipped). Portrait was checked in the app on a dark portrait, and Enhance faces on a group photo, where the eyes were right but the teeth were not (fixed above).

#### Changed

- The Portrait look measures each photo as AI Auto does, then finds the faces. It removes a blue tint from skin, softens skin slightly, clears the eyes, and limits brightening so faces do not wash out. It used the same fixed values for every photo and never raised exposure, so dark portraits stayed dark.
- AI Auto also brightens eyes and whitens visible teeth when it finds a face. Face edits you already made are kept.
- New Face panel: **Enhance faces** finds faces, eyes and teeth in one click. Sliders for skin smoothing, eye light, eye clarity and teeth whitening adjust the result, and one button removes it.
- Teeth whitening only acts between open lips, and only on tooth-colored pixels.
- Contrast keeps detail in dark and bright areas. Even a small increase used to turn dark hair and clothes black. This covers the Contrast slider, subject and local contrast, and every look that uses contrast.
- Finding a subject mask no longer clears eye edits.
- **Photos already edited with contrast will look somewhat different**, usually with lighter shadows. Saved values are unchanged.

#### Removed

- Drawing around eyes by hand. Eyes are found automatically. Eye areas drawn earlier still work.

### 2026-12-26: Library layout and sidebar

**Status:** `swift test` passed (99 tests, 0 failures, 6 skipped). The full-width grid, date groups, collapsing, click-to-select and wider sidebar were checked in the app.

#### Added

- The sidebar lists every imported photo with a small thumbnail, rating and flag. Group by date taken, date imported, folder, file type or rating, and sort by newest, oldest, name or highest rated. Groups open and close, one at a time or all together. Grouping and sort are remembered; which groups are closed is remembered until RawFlow quits.
- Clicking a photo in the sidebar selects it and scrolls the grid to it, clearing the filter and search if they hide it. Double-click opens Develop. Right-click and Command-, Control- or Shift-click work as in the grid.
- Tests for grouping and sorting.

#### Fixed

- The Library grid now fills the window. It kept a narrow width and left about half the window empty.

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
