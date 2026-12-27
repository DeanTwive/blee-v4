# Blee Running Company Team (Project-Only Plugin)

Scoped strictly to `blee-v4` (`.agents/plugins/blee-company/`). Complements the global `devops-team` plugin and the project-only `blee-ux-critic` agent with 9 running-app domain specialists plus an orchestrator skill.

## Specialist Roster

| Agent | Mode | Domain Focus |
| --- | --- | --- |
| `telemetry-agent` | Read/Write | GPS filtering, Haversine/RDP, Minetti GAP, elevation hysteresis, cadence, ACSM calories, `.fit`/`.gpx` |
| `perf-battery-agent` | Read/Write | Background GPS battery (<6%/hr), OEM Doze/iOS survival, SQLite latency (<3ms), 60/120 FPS, memory leaks |
| `runner-ux-agent` | Read/Write | Direct-sunlight contrast, sweaty-thumb >=48dp targets, 0.2s/1.0s HUD glanceability, haptics, audio cues |
| `qa-chaos-agent` | Read/Write | Airplane mode, dead battery/process kill, midnight/DST crossings, GPS tunnels, double-taps, corrupt/split files |
| `community-agent` | Read/Write | Run Receipt share cards, Peak-End Rule, `blee.run` viral hooks, effort-first copy, clubs/RSVPs, ASO |
| `sync-offline-agent` | Read/Write | SQLite (`LocalRunDb`), local persistence, Firestore/Supabase PostGIS, Cloudflare R2, idempotency, account switch |
| `blee-safety-privacy-agent` | Read-Only | Home-address masking, Privacy Zones, Live Beacon token security & disclaimers, RLS/Rules, store compliance |
| `coach-ai-agent` | Read/Write | Physiological safety of training/RPE/cadence coaching, overtraining guardrails, free-tier LLM token efficiency |
| `monetization-club-agent` | Read/Write | Blee Pro (RevenueCat), Rhythm Shields, Blee Pack B2B club portal (Stripe), ethical non-dark-pattern paywalls |

## Coordinator Skill
- `blee-company-orchestrator` — Automatically routes Blee tasks and audits to the right subset of specialists.
