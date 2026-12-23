# Blee Incident Response Runbook

Standard operating procedure for diagnosing, mitigating, and resolving production incidents.

---

## 1. Severity Levels

| Severity | Definition | Response SLA | Action |
| --- | --- | --- | --- |
| **P0 — Critical** | App crashes on launch, total auth failure, data loss during run save, or active security/PII leak | Immediate (< 15 min) | Halt phased rollout, open war room, ship hotfix or disable offending feature |
| **P1 — High** | Background GPS dropping on major OEMs, sync failing for subset of users, Run Receipt export broken | < 2 hours | Reproduce, ship hotfix in next patch build |
| **P2 — Medium** | Non-blocking UI glitches, minor analytics drop, isolated device edge case | Next business day | Log issue, schedule in active sprint |
| **P3 — Low** | Cosmetic spacing/copy polish, minor refactor | Backlog | Track in sprint planning |

---

## 2. Common Failure Playbooks

### A. Crashlytics Crash Spike After Release
1. Pause phased rollout in Google Play Console / App Store Connect immediately.
2. Inspect the top stack trace in Firebase Crashlytics (`lib/core/utils/crash_reporter.dart` routes mobile errors to `FirebaseCrashlytics` and web errors to console logs) and filter by app version, OS version, and OEM.
3. Isolate the offending commit with `git log` / `git bisect` and reproduce with a unit/widget test.
4. Patch, run `.\devops\scripts\check.ps1 -Coverage`, bump patch version (`+1` in `pubspec.yaml`), and document in `plans/versions/CHANGELOG.md`.

### B. Background GPS Drop, Cold-Boot Recovery, or Battery Drain Regression
1. Identify the affected OEM/OS (Samsung OneUI, Xiaomi MIUI/HyperOS, Android 14+, iOS Background/Standby).
2. **Android Foreground Service**:
   - Confirm `com.baseflow.geolocator.GeolocatorLocationService` (`android:foregroundServiceType="location"`) is declared in `android/app/src/main/AndroidManifest.xml` with `FOREGROUND_SERVICE` and `FOREGROUND_SERVICE_LOCATION`.
   - Verify `AndroidSettings.foregroundNotificationConfig` in `lib/features/tracking/data/gps_repository.dart` (`notificationTitle: 'Blee Running Tracker'`, `enableWakeLock: true`) and confirm Android 13+ `POST_NOTIFICATIONS` permission is requested prior to starting the stream.
3. **iOS Background Location & Media Permissions**:
   - Confirm `UIBackgroundModes: location`, `NSLocationWhenInUseUsageDescription`, `NSLocationAlwaysAndWhenInUseUsageDescription`, `NSMotionUsageDescription`, and camera/photo usage descriptions are present in `ios/Runner/Info.plist`.
4. **Telemetry Filtering & SQLite Persistence**:
   - Inspect `lib/features/tracking/data/gps_filter.dart` accuracy/speed filtering and `GpsFilter.decimatePolyline(...)` behavior.
   - Check `lib/features/tracking/data/local_run_db.dart` (`LocalRunDb`, SQLite database `blee_gps_v2.db` with `runs`, `raw_telemetry`, and `run_events` tables): verify atomic batch writes (`insertTelemetryBatch`) are not stalling and `getUnfinishedRun()` cleanly recovers interrupted `running`/`paused` sessions on cold boot.
5. Verify no high-frequency widget rebuilds are running on the UI thread during 1 Hz GPS ticks.

### C. Cloud Firestore / Firebase / Supabase Outage or Run Sync Errors
1. Verify upstream status pages (Firebase Status, Supabase Status).
2. Confirm **dual-tier completed run persistence** in `lib/features/tracking/data/run_storage_service.dart` (`RunStorageService`):
   - **Local tier**: Completed runs are immediately written to `SharedPreferences` (`blee_local_runs_v1`), with routes >250 points decimated (`GpsFilter.decimatePolyline`, 2.0 m epsilon) to prevent storage bloat, and queued under `blee_pending_sync_run_ids_v1`.
   - **Cloud tier**: `syncRunToFirestore()` writes idempotently to Cloud Firestore `runs/{runId}` via `.set(data, SetOptions(merge: true))` with an 8-second timeout; failures preserve the run locally and retry later via `syncPendingRuns()`.
3. Confirm in-progress telemetry remains safe in `LocalRunDb` (`blee_gps_v2.db` on mobile; in-memory fallback on Web) without throwing unhandled UI exceptions.
4. For auth or Supabase startup issues, verify `lib/main.dart` guarded initialization and check that `--dart-define` / `--dart-define-from-file` values (`SUPABASE_URL`, `SUPABASE_ANON_KEY`) were injected into the build.

### D. Suspected Security or Privacy Leak
1. Revoke compromised keys/tokens immediately and rotate secrets (Firebase/Supabase keys, Android upload keystore if exposed).
2. Audit `firestore.rules`, Supabase RLS policies, and Android/iOS platform security flags (`android:allowBackup="false"`, `android:usesCleartextTraffic="false"`).
3. Verify no secret files (`.env`, `dart_defines*.json`, `android/key.properties`, `*.keystore`, `*service-account*.json`) were committed to git history.
4. Engage `security-privacy-agent` to audit affected code paths and add regression tests before re-enabling impacted features.

---

## 3. Post-Incident Postmortem (Blameless)
Within 48 hours of any P0/P1 incident, record:
1. Timeline (detection -> mitigation -> resolution)
2. Root cause & contributing factors
3. Permanent preventive actions (automated tests, lint rules, alerts, checklist updates)
