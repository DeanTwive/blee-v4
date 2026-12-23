# Blee — Plans & Version Documentation

Central hub for all Blee product plans, architectural specifications, sprint backlogs, and versioned release documentation.

## Core Planning Documents

| Document | Version | Purpose |
| --- | --- | --- |
| [`BLEE_MASTER_PLAN.md`](./BLEE_MASTER_PLAN.md) | v4.0 (Final) | Product vision, behavioral psychology, GTM strategy, unit economics, safety, and technical feasibility |
| [`MASTER_PLAN.md`](./MASTER_PLAN.md) | v4.0 Reference | Executive overview of North Star metric, sprint gates, and technical stack |
| [`BLEE_DEV_PLAN.md`](./BLEE_DEV_PLAN.md) | v2.0 (for v4.0 App) | Agile execution roadmap from Stage 0 through Launch and Monetization |
| [`RUNNING_TRACKER_MASTER_PLAN.md`](./RUNNING_TRACKER_MASTER_PLAN.md) | v3.1 (Locked) | High-precision GPS telemetry, sensor pipeline, GAP/energy math, and offline persistence spec |

## Version Documentation

All release notes, version snapshots, and changelog records live under [`versions/`](./versions/):

- [`versions/CHANGELOG.md`](./versions/CHANGELOG.md) — Chronological ledger of app, plan, and spec versions
- [`versions/v4.0/RELEASE_NOTES.md`](./versions/v4.0/RELEASE_NOTES.md) — Current v4.0 baseline release notes and scope

### Adding a New Version
When planning or shipping a new version (e.g. `v4.1`, `v5.0`):
1. Create a folder `plans/versions/vX.Y/` with `RELEASE_NOTES.md` (plus any version-specific specs or migration guides).
2. Add an entry to [`versions/CHANGELOG.md`](./versions/CHANGELOG.md).
3. Link any associated sprint plan under `plans/sprint-N/`.

## Sprint Plans

- [`sprint-1/SPRINT_1_PLAN.md`](./sprint-1/SPRINT_1_PLAN.md) — Core MVP: Auth, 7-Step Onboarding, GPS Tracker, and Run Receipt

## Related Folders

- [`../devops/README.md`](../devops/README.md) — DevOps team workflow, CI/CD pipelines, release checklists, and incident runbooks
