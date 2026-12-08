# SnapSort v1.1.0 — Architecture & Implementation Roadmap

## Objectives & Guardrails
- **Keep Screenshots fast:** Maintain strict separation between the OCR-first **Screenshots** tab and the new **Photos & Videos** tab (no automatic OCR on camera roll media).
- **Stay under ~30 MB per split APK:** Use `video_player` + `video_player_win` (~130 KB Windows Media Foundation DLL) instead of `media_kit`/`libmpv`.
- **Flutter 3.24.3 CI Compatibility:** Resolve package versions compatible with Flutter `3.24.3` / Dart `3.5.x` and preserve the `irondash_engine_context: 0.5.4` pin and native `.so` CI guard.
- **Offline-First:** All gallery, metadata, and LAN/hotspot streaming features work with zero internet access; the GitHub updater only runs on manual check or opt-in toggle and silently skips when offline.

---

## Phase 0 — Windows SQLite Fix & Persistent CI Signing Key

### 0.1 Fix Windows `SqliteException(14): unable to open database file`
- **Root Cause:** `sqflite_common_ffi`'s default `getDatabasesPath()` resolves to a relative path that may not exist or be writable in release `.exe` builds.
- **Change:**
  - On Windows (`Platform.isWindows`), resolve the DB directory via `path_provider`'s `getApplicationSupportDirectory()` (`%APPDATA%`).
  - Explicitly call `await Directory(dirname(dbPath)).create(recursive: true);` before `openDatabase()`.
- **Verification:** Add a unit/integration test confirming DB initialization succeeds in an isolated temp directory on Windows FFI.

### 0.2 Persistent Android Release Keystore (Prerequisite for In-App Updates)
- **Why:** Android rejects in-place APK upgrades if the new APK is signed with a different key than the installed build.
- **Change:**
  - Update `android/app/build.gradle` to load signing config from environment variables (`KEYSTORE_PATH`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`) with a safe fallback to debug signing for local dev builds.
  - Update `.github/workflows/release.yml` to decode `secrets.KEYSTORE_BASE64` into a temporary `.jks` file before `flutter build apk --release`.

---

## Phase 1 — Gallery UX Polish & Silent Progress Notifications

### 1.1 Chronological Date Headers & Exact Timestamps
- Group screenshot and media grids by local date buckets (**Today**, **Yesterday**, **6 Dec**, or **6 Dec 2025** for prior years).
- Render using `CustomScrollView` with `SliverToBoxAdapter` (date header) + `SliverGrid` per bucket.
- Display the full timestamp (`6 Dec 2026 · 7:55 PM`) in the full-screen viewer header and info sheet.

### 1.2 3-Column Visual Category Cards
- Upgrade the Categories view from a text list to a 3-column visual card grid:
  - Rounded cover thumbnail showing the most recent matching screenshot.
  - Category title and item count underneath (e.g., `Chat · 44`, `Document · 327`).
  - Pull-to-refresh gesture to re-run incremental indexing.

### 1.3 Silent Background Progress Notifications
- Add `flutter_local_notifications` (Flutter 3.24.3-compatible version).
- Add a pure-white transparent monochrome vector drawable at `android/app/src/main/res/drawable/ic_stat_snapsort.xml` so the status bar icon renders cleanly instead of a solid square.
- Create a silent notification channel (`Importance.low`, `onlyAlertOnce: true`, `showProgress: true`).
- Throttle progress updates to every ~350–500 ms (or every 5 items) to avoid Android notification rate-limiting.
- Wire into both **OCR/metadata indexing** (`320/369 processed`) and **LAN/hotspot transfers** (`450 MB / 1.8 GB` with a `Cancel` action), backed by an Android `dataSync` foreground service during active transfers.

---

## Phase 2 — Separate `Photos & Videos` Tab & Local Playback

### 2.1 Bottom Navigation Structure
- **Tab 1 — Screenshots:** Existing OCR workspace, Smart Folders, URL chips, voice notes.
- **Tab 2 — Photos & Videos:** Full device camera roll & local albums (no automatic OCR).
- **Tab 3 — Sync / Remote:** Existing QR Host & Client workspace, upgraded to browse both tabs.

### 2.2 SQLite Schema Migration (Metadata Indexing)
- Add a non-destructive migration (bump DB version) adding a `media_items` table (or columns):
  - `id`, `path`, `media_type` (`image` | `video`), `created_at`, `file_size`, `width`, `height`, `duration_ms`, `camera_model`, `mime_type`, `sha256` (nullable, computed lazily/on transfer).
- Add lightweight metadata filter chips on the **Photos & Videos** tab (Videos Only, 4K / High-Res, Large Files > 50 MB, Camera Model).

### 2.3 Lightweight Local Video Playback
- Add `video_player` and `video_player_win` (compatible with Flutter `3.24.3`).
- Render a compact duration badge (`▶ 2:08:52`) in the bottom-left corner of video thumbnails.
- Add a clean in-app video viewer with play/pause, scrub bar, mute, and playback speed controls.

---

## Phase 3 — Lossless LAN/Hotspot Browsing, `206` Streaming & Direct Downloads

### 3.1 Embedded Dart `HttpServer` Upgrades
Set `server.autoCompress = false` on raw media endpoints to avoid wasting mobile CPU gzipping already-compressed MP4/JPG files.

| Endpoint | Purpose | Implementation Notes |
| :--- | :--- | :--- |
| `GET /api/media?tab=screenshots\|gallery&page=1` | Paginated metadata list | Returns JSON with `id`, `media_type`, `created_at`, `duration_ms`, `file_size`, `mime_type`. |
| `GET /api/media/{id}/thumb` | Fast grid thumbnails | Serves cached `320px` JPEG thumbnails so remote scrolling stays responsive. |
| `GET /api/media/{id}/raw` | Streaming & lossless download | Pulls `asset.originFile` via `photo_manager`; supports `Accept-Ranges: bytes` and HTTP `206 Partial Content`. |

### 3.2 Zero-OOM Disk-to-Socket Streaming
- Parse `Range: bytes=<start>-<end>` headers on `/api/media/{id}/raw`.
- Respond with `206 Partial Content`, `Content-Range`, `Content-Length`, and `Content-Type`.
- Pipe chunks directly via `file.openRead(start, end)` → `response.addStream(...)` so RAM usage remains flat even on multi-GB 4K videos.

### 3.3 Remote Client Experience
- Add a **Screenshots | Photos & Videos** switcher inside the Remote view.
- Tap a remote video → stream immediately via `VideoPlayerController.networkUrl(...)` (uses `206` byte-range requests for fast start and scrubbing).
- Tap **Download** → stream directly to local storage with:
  - Resumable byte-range support if the hotspot drops briefly.
  - On-the-fly **SHA-256** verification compared against the host header (`X-File-SHA256` or post-transfer checksum).
  - Live progress in the silent notification bar.

---

## Phase 4 — In-App GitHub Releases Updater

### 4.1 Release Check & Dialog
- Add `package_info_plus`, `device_info_plus`, and `open_filex` (Flutter 3.24.3-compatible versions).
- Query `https://api.github.com/repos/25-Ankit/SnapSort/releases/latest` (or `/releases` when **Include dev builds** is enabled to include `prerelease: true`).
- Show an update dialog displaying:
  - New version vs installed version and Markdown release notes (`body`).
  - **Include dev builds** toggle (persisted in `SharedPreferences`).
  - **Update**, **Ignore** (stores ignored `tag_name`), and **Cancel** buttons.

### 4.2 Determinate Download Modal & Platform Install
- Auto-select the matching release asset:
  - Android: `arm64-v8a` → `SnapSort-Android-11-to-16-arm64.apk`; fallback → `SnapSort-Android-10-arm32.apk`.
  - Windows: `SnapSort-Windows-x64.zip`.
- Show a `"Downloading update..."` modal with live byte progress (`14.2 MB / 23.8 MB · 60%`), **Cancel**, and **Background** (minimizes to the silent progress notification).
- On completion:
  - **Android:** Trigger native APK install via `open_filex` (configure `FileProvider` and `REQUEST_INSTALL_PACKAGES` in `AndroidManifest.xml`).
  - **Windows:** Open the download folder with the `.zip` highlighted so the user can extract and replace cleanly.
