# Blee v4.0 — Release Notes & Documentation Snapshot

- **Plan Version:** v4.0 (Final)
- **App Package Version:** `1.0.0+1` (`pubspec.yaml`)
- **Active Sprint:** Sprint 1 — Core MVP ([`../../sprint-1/SPRINT_1_PLAN.md`](../../sprint-1/SPRINT_1_PLAN.md))

---

## Included Specifications
- **Product & Business Strategy:** [`../../BLEE_MASTER_PLAN.md`](../../BLEE_MASTER_PLAN.md)
- **Executive Overview:** [`../../MASTER_PLAN.md`](../../MASTER_PLAN.md)
- **Engineering & Sprint Roadmap:** [`../../BLEE_DEV_PLAN.md`](../../BLEE_DEV_PLAN.md)
- **GPS & Telemetry Specification (v3.1):** [`../../RUNNING_TRACKER_MASTER_PLAN.md`](../../RUNNING_TRACKER_MASTER_PLAN.md)

## v4.0 Architectural Highlights
1. **Clean Feature-First Flutter Architecture:** `lib/core/` shared design tokens, routing (`go_router`), theme, and geo math; `lib/features/` partitioned into `auth`, `onboarding`, `home`, `tracking`, and `run_receipt`.
2. **Offline-First Telemetry Pipeline:** Local SQLite persistence (`sqflite`), GPS accuracy/speed sanitization (`gps_filter.dart`), cadence tracking (`pedometer`), and idempotent sync readiness.
3. **Identity-First Onboarding & Run Receipts:** 7-step identity onboarding funnel and high-resolution shareable Run Receipt card generation (`RepaintBoundary` + Cloudflare R2 pipeline).
4. **Hard Quality Gates:** WCAG 2.1 AA accessibility, 60/120 FPS frame budget, deterministic controller/stream disposal, and Crashlytics zero-crash release criteria.

## Next Version Targets (`v4.1` / Sprint 2)
- Local Running Groups directory & membership management
- Scheduled Group Runs & RSVP engine with FCM reminders
- Cryptographic Safety Live Beacon + public web viewer
- Community activity feed, privacy zones, and report/block moderation
