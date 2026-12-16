# SnapSort v1.2.0 — Personalization, Retrieval & Storage Roadmap

## Objectives & Guardrails
- **Instant first paint:** Every gallery tab renders from the local SQLite cache before any disk, MediaStore, or OCR work starts.
- **One gesture language:** Pinch-to-resize, pinch-to-zoom, double-tap zoom, swipe-to-paginate, and drag-to-dismiss behave the same on every screen.
- **User-owned appearance:** Accent color and a true-black AMOLED mode are persisted, applied live, and never require a restart.
- **Offline-first:** Search, indexing, actions, filters, and cleanup are fully local. No query or thumbnail ever leaves the device.
- **Flutter 3.24.3 / Dart 3.5.x:** All changes must keep `flutter analyze` at zero issues and the existing test suite green.

---

## Phase 0 — Personalization & Instant Gallery  ✅ Complete

### 0.1 Theme Accent Color Picker
- Persist `themeColorKey` next to the existing `ThemeMode` preference.
- Ship eight curated presets: **Default Indigo**, **Ocean Blue**, **Emerald**, **Teal**, **Amber**, **Rose**, **Violet**, **Monochrome Slate**.
- Generate both light and dark schemes with `ColorScheme.fromSeed`:
  - `DynamicSchemeVariant.monochrome` for Monochrome Slate.
  - `DynamicSchemeVariant.fidelity` for Emerald, Amber, and Rose.
  - `DynamicSchemeVariant.tonalSpot` for the remaining presets.
- Settings shows a circular swatch row with a check marker on the active accent; tapping a swatch repaints the whole app immediately.

- [x] `ThemeAccent` catalog + `AppTheme.buildTheme(...)` builder.
- [x] Persisted `themeColorKey` with unknown-key fallback to Default Indigo.
- [x] Live swatch picker under **Theme Mode**.

### 0.2 AMOLED Pure Black Dark Mode
- Persist `amoledDark` (default `false`).
- When enabled in dark mode, override `surface` and `scaffoldBackgroundColor` to `#000000`.
- Keep a dark elevated ladder on `surfaceContainerLow/Low/High/Highest` so cards, sheets, and inputs remain distinguishable.
- Avoid deprecated roles (`background`, `onBackground`, `surfaceVariant`).

- [x] AMOLED toggle under the accent picker with live updates.
- [x] Tests for persistence, pure-black surfaces, and non-AMOLED fallback.

### 0.3 Instant Cached Media Grid
- Load cached `media_items` rows from SQLite before touching the device roll.
- Run the incremental MediaStore/filesystem scan asynchronously afterwards.
- Persist only new or changed metadata and notify the grid only when something actually changed.
- Add `AutomaticKeepAliveClientMixin` to the Screenshots, Photos & Videos, and Sync tabs so scroll positions and loaded thumbnails survive tab switches.

- [x] Cached-first `MediaProvider.initialize(backgroundSync: true)`.
- [x] Metadata diff + orphan pruning in the background sync.
- [x] Keep-alive on the three top-level tabs.

### 0.4 Shared Zoomable Image Viewer
- Replace the per-screen zoom implementations with one reusable widget wrapping `InteractiveViewer` (`minScale: 1.0`, `maxScale: 4.0`) and a `TransformationController`.
- Track active pointers with a `Listener`.
- Lock the parent `PageView` (`NeverScrollableScrollPhysics`) and disable vertical drag-to-dismiss while two or more pointers are down or scale is greater than `1.01`.
- Animated double-tap zoom via `GestureDetector(onDoubleTapDown, onDoubleTap)` + `AnimationController` + `Matrix4Tween`:
  - `1.0x → 2.5x` centered on the tap position.
  - Already zoomed → identity.
- Reset to `1.0x` whenever the page changes.

- [x] Shared `ZoomableImage` widget used by the screenshot and media viewers.
- [x] Pointer/scale lock wired to `PageView.physics` and drag-to-dismiss.
- [x] Page-change zoom reset token.

### 0.5 Two-Finger Pinch Grid Resize
- Extract the Screenshots-only pinch logic into a reusable widget.
- Only react when `pointerCount >= 2`; one-finger scrolling stays untouched.
- Pinch in (`scale < 0.8`) increases columns; pinch out (`scale > 1.25`) decreases them.
- Clamp to `2..5` columns, give haptic feedback, and persist through the existing grid-columns setting.
- Enable on both the Screenshots and Photos & Videos grids.

- [x] `PinchToResizeGrid` with one step per pinch.
- [x] Persisted column changes from both galleries.
- [x] Updated gesture tests for the `2..5` clamp.

### 0.6 Swipeable Tab Shell
- Replace the `IndexedStack` body with a `PageView` + `PageController`.
- Keep the bottom `NavigationBar` in sync via `onPageChanged`; tapping a destination animates to that page.
- Temporarily lock the outer `PageView` physics while a grid pinch is active so the gesture stays anchored.

- [x] Three-page `PageView` with nav synchronization.
- [x] Pinch-to-page-lock bridge shared by both galleries.

### 0.7 Color Role Audit
- Replace hardcoded accent colors in badges, tiles, sync status, and destructive actions with `colorScheme` roles (`primary`, `error`, `tertiaryContainer`, `surfaceContainerHighest`, etc.).
- Keep intentional black/white viewer overlays.

- [x] Hardcoded `Colors.green/blue/orange/red/redAccent` accents removed from `lib/`.

**Verification:** `flutter analyze` reports zero issues; `flutter test` passes, including new theme persistence, AMOLED, zoom, and pinch-column tests.

---

## Phase 1 — IR Core (Local Retrieval Engine)  ✅ Complete

### 1.1 Unified Text Index
- Index OCR text, titles, notes, tags, source app, and extracted entities into one FTS4 document per screenshot/media item.
- Keep the index incremental: only changed rows are re-tokenized.
- Store field weights so title/tag matches outrank raw OCR body matches.

- [x] SQLite schema bumped from v4 to v5 with new columns: `entities_json`, `qr_payload`, `dominant_color`, `is_dark_theme`, `dhash`, `expires_at`
- [x] `saved_searches` table added for Phase 3 Smart Views
- [x] FTS5 detection at migration/open time with fallback to FTS4
- [x] External-content FTS5 virtual table with `tokenize = 'porter unicode61 remove_diacritics 1'` over `tags`, `note`, `source_app`, `extracted_text`, `qr_payload`
- [x] FTS4 fallback with `simple` tokenizer and sync triggers
- [x] Backfill existing rows into FTS index during v4→v5 migration

### 1.2 Query Understanding
- Support quoted phrases, implicit AND, `-exclude`, and field prefixes (`tag:`, `app:`, `type:`, `after:`, `before:`).
- Normalize dates ("last week", "December") into absolute ranges.
- Surface the parsed interpretation as removable filter chips so users can correct it.

### 1.3 Ranking & Snippets
- Rank results with BM25 plus recency and open/copy frequency.
- Return highlighted OCR snippets around the best match.
- Fall back to substring matching when FTS tokenization misses CJK or emoji-heavy text.

- [x] FTS5: weighted `bm25()` (tags > notes > app > qr_payload > ocr_text) and `snippet()`
- [x] FTS4 fallback: pure-Dart weighted BM25 ranking + highlighted 1-line snippet
- [x] Search snippet preview on screenshot result cards with matched tokens highlighted in `Theme.of(context).colorScheme.primaryContainer`

### 1.4 Index Maintenance
- Rebuild hooks for schema migrations and Smart Folder backfills.
- Debounced re-index on import, delete, OCR completion, and tag edits.
- Integrity check that reports stale or orphaned index rows.

- [x] "Did you mean?" typo-tolerant search: Levenshtein distance <= 2 against distinct indexed tokens/tags
- [x] Tappable suggestion chip re-runs corrected query

**Verification:** `flutter analyze` zero issues; `flutter test` passes including v4→v5 migration, FTS5/FTS4 ranking + snippet, Levenshtein suggestions.

---

## Phase 2 — Actionable Indexing  ✅ Complete

### 2.1 Entity Extraction
- Extract OTPs, tracking numbers, URLs, emails, phone numbers, dates, amounts, and addresses from OCR text.
- Store entities with type, confidence, and character offsets so actions can quote the exact source.
- Re-run extraction only for changed OCR text.

- [x] Pure-Dart `EntityExtractor` with regex for phone, email, UPI (`name@bank`), currency amounts (INR/USD/EUR), order/tracking IDs
- [x] Entities stored in `entities_json` column, backfill via Settings re-index
- [x] One-tap copy action chips in viewer: Copy Number, Copy Email, Copy UPI, Copy Amount, Copy ID

### 2.2 One-Tap Actions
- Show action cards in the viewer and search results: **Copy OTP**, **Open Link**, **Track Package**, **Call**, **Email**, **Add to Calendar**, **Open Map**.
- Use platform launch APIs with confirmation before any external app opens.
- Copy actions never require network access.

- [x] Entity action chips rendered next to existing Copy Link chip in viewer
- [x] QR/barcode payload action chip ("Copy QR Data") when payload exists

### 2.3 Reminders & Expiry
- Detect expiry dates, booking times, and payment deadlines.
- Offer local notifications with sensible defaults and per-item dismissal.
- Never auto-create calendar events or reminders without an explicit tap.

- [x] `expires_at` column reserved in schema for Phase 2.3 expiry reminders

### 2.4 Document Summaries
- Generate a compact local summary (merchant, total, date, order/tracking ID) for receipts and tickets.
- Use rule-based field extraction first, with OCR heuristics as fallback.
- Keep raw OCR available for verification.

**Verification:** entity extraction fixtures, action-copy widget tests, QR payload indexing tests.

---

## Phase 3 — Faceted & Visual Filters

### 3.1 Facet Rail
- Add a collapsible facet rail to Screenshots and Photos & Videos:
  - Source app, category, date range, has OCR text, has links, media type, camera model.
- Show live counts per facet and disable zero-result values.
- Multi-select facets compose with the existing Smart Filter chips.

### 3.2 Visual Filters
- Filter by orientation (portrait/landscape), aspect-ratio bucket, and dominant color.
- Add an "images with little text" and "text-heavy screenshots" toggle powered by OCR density.
- Keep thumbnails cached; visual filtering must not trigger full-resolution decodes.

### 3.3 Saved Smart Views
- Let users save a facet combination as a Smart Folder.
- Persist the facet set, sort order, and grid density.
- Support rename, reorder, and delete from the sidebar.

**Verification:** facet count tests, combined filter tests, and a saved-view round-trip test.

---

## Phase 4 — Storage Hygiene

### 4.1 Duplicate Detection
- Detect exact duplicates with SHA-256 and near-duplicates with a perceptual hash.
- Group duplicates and keep the best copy by resolution, size, and recency.
- Require explicit confirmation before deleting any copy.

### 4.2 Review Queues
- Add **Large files**, **Old screenshots**, **Blurry / low-information**, and **Orphaned media** queues.
- Show reclaimable space per queue and per selection.
- Batch selection with an undo window before permanent deletion.

### 4.3 Cache & Database Cleanup
- Prune stale thumbnail caches, temporary transfers, and orphaned `media_items` rows.
- Vacuum/optimize SQLite after large deletions.
- Never delete originals as part of cache cleanup.

### 4.4 Storage Dashboard
- Summarize total indexed size, reclaimable bytes, duplicate groups, and cache size.
- Link each metric directly to its review queue.
- Refresh incrementally after imports, deletions, and sync downloads.

**Verification:** duplicate-grouping tests with synthetic hashes, safe-delete/undo tests, and a cache-pruning test that leaves originals untouched.
