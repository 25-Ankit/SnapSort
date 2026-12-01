# SnapSort — Screen Organizer

SnapSort is a fast, free, offline-first screenshot organizer. It indexes local
screenshots with on-device OCR and makes them instantly searchable.

## Platforms

- **Android 10–16 (API 29–36)** — `armeabi-v7a` and `arm64-v8a`
- **Windows Desktop** — Windows 10/11 x64

## Phase 1 Status

Implemented:

- SnapSort branding (Android label, app title, home app bar)
- Android 10–16 storage permissions, including limited/selected photo access
- Windows runner scaffold and `sqflite_common_ffi` initialization
- Cross-platform `ScreenshotStorage` abstraction:
  - `AndroidGalleryAdapter` (`photo_manager`)
  - `WindowsFolderAdapter` (`dart:io` scan + watcher)
- SQLite schema **v3** with `file_path`, dimensions, source/device/category
  metadata, `#tags`, and 1-line notes; FTS4 indexes OCR text, tags, and notes
- v2 → v3 migration preserving existing rows

## Development

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

The internal Dart package name remains `snap_index`, and the database file is
still `snap_index.db`.
