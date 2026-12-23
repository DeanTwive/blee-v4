# Multi-Agent DevOps & Product Team Workflow

How the 8 global specialist agents (`devops-team` plugin) collaborate end-to-end to ship reliable, high-craft releases.

---

## 1. End-to-End Feature Delivery Pipeline

```mermaid
flowchart LR
    PM["1. Product Manager\nPRD, Acceptance Criteria, KPIs"] --> ARCH["2. Architect\nData Model, Contracts, Layering"]
    PM --> DES["2. UI/UX Designer\nFlows, 5 UI States, Tokens, A11y"]
    ARCH --> DEV["3. Developer\nClean Code, Perf, Unit Tests"]
    DES --> DEV
    DEV --> QA["4. QA Engineer\nTest Matrix, Edge Cases, Regressions"]
    DEV --> SEC["4. Security & Privacy\nAuth, RLS, Secrets, PII Audit"]
    QA --> OPS["5. DevOps / SRE\nCI/CD, Build, Telemetry, Rollout"]
    SEC --> OPS
    OPS --> GTM["6. Growth & Marketing\nRelease Notes, ASO, Launch Campaign"]
```

## 2. Role Handoff Contracts

| Stage | Owner | Inputs | Required Output (Definition of Ready / Done) |
| --- | --- | --- | --- |
| **1. Scope** | `product-manager-agent` | User goal, version plan (`plans/`) | Scoped user stories, acceptance criteria, non-goals, success metrics |
| **2. Design & Architecture** | `architect-agent` + `designer-agent` | Scoped PRD | Layer interfaces, schema/API contract, component specs, all 5 UI states, WCAG AA checks |
| **3. Build** | `developer-agent` | Architecture + UI spec | Clean, modular code, deterministic disposal, `flutter analyze` clean |
| **4. Verify** | `qa-engineer-agent` + `security-privacy-agent` | Code diff & spec | Passing unit/widget/integration tests, edge-case coverage, security & privacy sign-off |
| **5. Ship** | `devops-sre-agent` | Verified branch | Green CI, release build artifacts, Crashlytics/analytics verification, changelog entry |
| **6. Grow** | `growth-marketing-agent` | Shipped release | Store copy/ASO updates, launch messaging, onboarding/retention funnel tracking |

## 3. Common Multi-Agent Playbooks

### A. Full Feature Build
1. Ask `product-manager-agent` to refine requirements and exit criteria.
2. Run `architect-agent` and `designer-agent` in parallel to produce technical and UX specs.
3. Have `developer-agent` implement the feature following both specs.
4. Run `qa-engineer-agent` and `security-privacy-agent` in parallel to validate tests, edge cases, and security.
5. Have `devops-sre-agent` verify CI, build artifacts, and update `plans/versions/`.

### B. Full App Health Audit
Run in parallel on the current codebase:
- `architect-agent` — Layer boundary violations, state coupling, technical debt
- `designer-agent` — Spacing grid, dark-mode contrast, missing UI states, overflow risks
- `qa-engineer-agent` — Missing tests, flaky logic, offline/GPS edge cases
- `security-privacy-agent` — Hardcoded keys, auth gaps, RLS/Firestore rules, PII exposure
- `devops-sre-agent` — Build reproducibility, CI gaps, observability/Crashlytics coverage
- `growth-marketing-agent` — Onboarding friction, shareability, positioning, monetization readiness

### C. Release Readiness Gate
Before cutting a new version tag in `plans/versions/`:
1. Complete [`checklists/RELEASE_CHECKLIST.md`](./checklists/RELEASE_CHECKLIST.md).
2. Run `.\devops\scripts\check.ps1`.
3. Update `plans/versions/CHANGELOG.md` and create `plans/versions/vX.Y/RELEASE_NOTES.md`.
