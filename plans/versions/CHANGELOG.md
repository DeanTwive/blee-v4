# Blee Version Changelog

Chronological history of Blee product plan versions, technical specifications, and application releases.

---

## [v4.0] — Current Baseline (App `1.0.0+1`)
- **Master Plan:** [`../BLEE_MASTER_PLAN.md`](../BLEE_MASTER_PLAN.md) (v4.0 Final — 100/100 across all 8 scorecard pillars)
- **Dev Plan:** [`../BLEE_DEV_PLAN.md`](../BLEE_DEV_PLAN.md) (v2.0 Execution Roadmap)
- **Tracker Spec:** [`../RUNNING_TRACKER_MASTER_PLAN.md`](../RUNNING_TRACKER_MASTER_PLAN.md) (v3.1 Locked)
- **Release Notes:** [`./v4.0/RELEASE_NOTES.md`](./v4.0/RELEASE_NOTES.md)
- **Highlights:**
  - Finalized break-even analysis, network effects map, 66-day formation window, Peak-End Rule UX, and Live Beacon security.
  - Established Flutter 3.x + Firebase + Supabase PostGIS + SQLite offline-first architecture.
  - Implemented Sprint 1 foundation: Auth, 7-step identity onboarding, offline-first GPS tracking engine, run storage service, run receipt generation, and unit tests.

---

## [v3.1] — Running Tracker Telemetry Specification (Locked)
- **Spec:** [`../RUNNING_TRACKER_MASTER_PLAN.md`](../RUNNING_TRACKER_MASTER_PLAN.md)
- **Highlights:**
  - Continuous median/EMA-smoothed altitude signal for Grade Adjusted Pace (GAP) isolated from anchor hysteresis.
  - Monotonic `epoch_id` recovery across OS process kills and `paused_gap` distance jump suppression.
  - ACSM terrain-aware energy estimation and iOS `UIBackgroundModes: location` manifest lock.

---

## [v3.0] — Master Plan Iteration 3
- Refined GTM launch sequencing (BGC Saturday 6AM hyper-local launch), behavioral psychology grounding (SDT per tier), and technical feasibility validation.

---

## [v2.0] — Master Plan Iteration 2 & Agile Dev Plan
- Defined evidence-gated sprint progression (Stage 0 → Validate → GPS POC → Sprints 1–3 → Launch → Monetize).
- Added strict engineering guardrails: 5 Essential UI States, 8pt spacing grid, Riverpod unidirectional data flow, and deterministic resource disposal.

---

## [v1.0] — Initial Concept & Vision
- Established Blee's identity-first running community positioning ("The Running Community That Moves You"), countering competitive pace-shaming with effort-first culture and local running clubs.
