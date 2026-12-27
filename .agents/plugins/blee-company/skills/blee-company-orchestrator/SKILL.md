---
name: blee-company-orchestrator
description: Coordinates Blee's 9 project-specific running-company specialist agents (telemetry-agent, perf-battery-agent, runner-ux-agent, qa-chaos-agent, community-agent, sync-offline-agent, blee-safety-privacy-agent, coach-ai-agent, monetization-club-agent) plus blee-ux-critic. Use whenever planning, auditing, or improving features in blee-v4.
---

# Blee Running Company Orchestrator

Route work across Blee's domain specialists based on the area of the app being touched.

## Routing Matrix

| Change Area in `blee-v4` | Required Specialists |
| --- | --- |
| `lib/features/tracking/**`, `lib/core/utils/geo_math.dart` | `telemetry-agent`, `perf-battery-agent`, `qa-chaos-agent`, `runner-ux-agent` |
| `run_storage_service.dart`, `local_run_db.dart`, `run_history_provider.dart`, `profile_repository.dart`, `cloudflare_r2_repository.dart` | `sync-offline-agent`, `qa-chaos-agent`, `blee-safety-privacy-agent` |
| `lib/features/run_receipt/**`, `strava_share_dialog.dart`, `lib/features/home/**`, `lib/features/onboarding/**` | `community-agent`, `runner-ux-agent`, `blee-safety-privacy-agent`, `blee-ux-critic` |
| AI coaching, RPE plans, Run Science Hub | `coach-ai-agent`, `runner-ux-agent`, `qa-chaos-agent` |
| Blee Pro subscriptions, Blee Pack B2B clubs, paywalls | `monetization-club-agent`, `community-agent`, `blee-safety-privacy-agent` |
| Full App Audit / Release Gate | Run all 9 specialists in parallel (read-only audit mode), synthesize into a prioritized P0–P3 plan, get user approval, then execute fixes cleanly in disjoint batches. |

## Guardrails
- Always enforce Blee's North Star: **GPS Reliability First, Community Second, Monetization Third** (`plans/BLEE_MASTER_PLAN.md`, `plans/RUNNING_TRACKER_MASTER_PLAN.md`).
- Never let two write-enabled agents edit the same files concurrently.
- Always present a prioritized plan for approval before sweeping multi-module refactors when requested.
