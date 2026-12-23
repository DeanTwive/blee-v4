# Blee

**Blee — The Running Community That Moves You.**

A cross-platform Flutter running tracker and social community app built for high-precision GPS telemetry, offline-first run persistence, and shareable Run Receipt cards.

---

## Tech Stack

- **Framework:** Flutter `3.41.7` / Dart `^3.11.5` (Android, iOS, Web)
- **State & Navigation:** `flutter_riverpod`, `go_router`
- **GPS & Sensors:** `geolocator` (Android foreground location service & iOS background location), `pedometer`, `permission_handler`
- **Offline-First Persistence:**
  - Active run telemetry & cold-boot crash recovery: SQLite (`sqflite` via `LocalRunDb` — `blee_gps_v2.db`)
  - Completed run history & sync queue: `SharedPreferences` + Cloud Firestore (`RunStorageService`)
- **Backend & Telemetry:** Firebase (`firebase_core`, `firebase_auth`, `cloud_firestore`, `firebase_crashlytics`, `firebase_analytics`) and Supabase (`supabase_flutter`)
- **Maps & Media:** `flutter_map`, `google_maps_flutter`, `image_picker`, `screenshot`, `share_plus`

---

## Local Setup

### Prerequisites
- Flutter SDK `3.41.7` (stable channel, Dart `^3.11.5`)
- Java 17 (for Android builds)
- Xcode (macOS, for iOS builds)

### Install Dependencies
```bash
flutter pub get
```

### Environment Variables (`--dart-define`)
Blee reads Supabase runtime configuration via compile-time Dart defines (never hardcode production secrets in source control):

| Variable | Purpose |
| --- | --- |
| `SUPABASE_URL` | Supabase project URL |
| `SUPABASE_ANON_KEY` | Supabase publishable / anon key |

Pass them inline or via a gitignored JSON file (e.g. `dart_defines.dev.json`):

```json
{
  "SUPABASE_URL": "https://your-project.supabase.co",
  "SUPABASE_ANON_KEY": "your-publishable-anon-key"
}
```

```bash
# Run on Android / iOS with dart-define file
flutter run --dart-define-from-file=dart_defines.dev.json

# Or pass inline
flutter run \
  --dart-define=SUPABASE_URL=https://your-project.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=your-publishable-anon-key
```

### Running on Web
Recommended (`web-server` avoids Chrome debug WebSocket issues):
```bash
flutter run -d web-server --web-port 3000 --web-hostname 127.0.0.1
```
Then open `http://localhost:3000` in your browser.

Direct Chrome launch:
```bash
flutter run -d chrome --web-port 3000 --web-hostname 127.0.0.1
```

---

## Quality Checks & Release Builds

### Local Quality Gate (Matches CI)
Run formatting verification, static analysis, and unit/widget tests before opening a PR:

```powershell
# Standard quality gate (pub get, dart format, flutter analyze, flutter test)
.\devops\scripts\check.ps1

# Include LCOV coverage report (coverage/lcov.info)
.\devops\scripts\check.ps1 -Coverage
```

### Release Builds
```powershell
# Android APK
.\devops\scripts\build_release.ps1 -Target apk -DartDefineFile dart_defines.prod.json

# Android Play Store App Bundle (AAB)
.\devops\scripts\build_release.ps1 -Target appbundle -DartDefineFile dart_defines.prod.json

# Web production bundle
.\devops\scripts\build_release.ps1 -Target web -DartDefineFile dart_defines.prod.json
```

> **Android Release Signing:** Place your gitignored `android/key.properties` file (`storePassword`, `keyPassword`, `keyAlias`, `storeFile`) in `android/` before producing store releases. When `android/key.properties` is absent, Gradle logs a warning and falls back to debug signing for local development builds only.

---

## Documentation

- **Product & Version Plans:** [`plans/README.md`](plans/README.md) (Master Plan, Dev Plan, Running Tracker Spec, Sprint Plans, [`CHANGELOG.md`](plans/versions/CHANGELOG.md))
- **DevOps & SRE Hub:** [`devops/README.md`](devops/README.md) (CI/CD workflow, [`RELEASE_CHECKLIST.md`](devops/checklists/RELEASE_CHECKLIST.md), [`INCIDENT_RUNBOOK.md`](devops/checklists/INCIDENT_RUNBOOK.md))
- **Active GitHub Actions CI:** [`.github/workflows/flutter-ci.yml`](.github/workflows/flutter-ci.yml)
