# Blee Pre-Release Verification Checklist

Every release candidate MUST pass all sections below before promotion to TestFlight, Play Store Closed/Production, or Web Production.

---

## 1. Versioning & Documentation
- [ ] `version:` bumped in `pubspec.yaml` (`MAJOR.MINOR.PATCH+BUILD`).
- [ ] Entry added to `plans/versions/CHANGELOG.md`.
- [ ] Release notes created in `plans/versions/vX.Y/RELEASE_NOTES.md`.

## 2. Code Quality & Automated Tests (Developer + QA)
- [ ] `.\devops\scripts\check.ps1` passes with zero analyzer errors/warnings and 100% test pass rate.
- [ ] All controllers, timers, and `StreamSubscription` instances deterministically disposed.
- [ ] Every data-driven screen handles all 5 UI states (Ideal, Loading skeleton, Empty, Error + Retry, Offline/Cached).

## 3. GPS & Offline Resilience (QA + DevOps)
- [ ] Background GPS tracking verified with screen locked (Android Foreground Service + iOS Background Location).
- [ ] Offline run completion persists cleanly to SQLite (`sqflite`) and syncs idempotently when network returns.
- [ ] Process kill recovery preserves elapsed state without phantom distance jumps.

## 4. Security & Privacy (Security Engineer)
- [ ] Zero secrets, API keys, service account JSONs, or `.env` files committed to Git.
- [ ] Supabase RLS policies and/or Firestore Security Rules verified against unauthorized read/write attempts.
- [ ] Location permission usage strings (`AndroidManifest.xml`, `Info.plist`) clearly explain foreground & background tracking.
- [ ] Privacy zones and user block/report flows verified (where enabled in sprint scope).

## 5. Accessibility & Visual Polish (Designer)
- [ ] Contrast meets WCAG 2.1 AA (4.5:1 normal text, 3:1 large telemetry text) in dark & light themes.
- [ ] Interactive touch targets >= 48x48 dp.
- [ ] No `RenderFlex` overflows under 200% system text scaling.

## 6. Observability & Rollback Readiness (DevOps / SRE)
- [ ] Firebase Crashlytics active and reporting non-fatal + fatal errors cleanly.
- [ ] Analytics events verified for key funnel steps (onboarding, run start/complete, receipt share).
- [ ] Phased rollout percentage configured (e.g., 10% → 25% → 100%) with rollback build retained.
