# Blee DevOps Hub

Central operational workspace for CI/CD pipelines, release automation, quality gates, incident response, and multi-agent team workflows for **Blee**.

## Directory Structure

```text
devops/
├── README.md                        # This overview
├── TEAM_WORKFLOW.md                 # Multi-agent delivery lifecycle & handoff contracts
├── ci-cd/
│   └── flutter-ci.yml               # GitHub Actions CI/CD workflow template (analyze, test, build)
├── scripts/
│   ├── check.ps1                    # Local pre-PR quality gate (format, analyze, test)
│   └── build_release.ps1            # Standardized Android (APK/AAB) & Web release builder
└── checklists/
    ├── RELEASE_CHECKLIST.md         # Mandatory pre-release verification gates
    └── INCIDENT_RUNBOOK.md          # Production triage, rollback & hotfix procedures
```

## Quick Commands (Windows PowerShell)

```powershell
# Run full local quality gate (pub get, format check, analyze, tests)
.\devops\scripts\check.ps1

# Build Android release APK
.\devops\scripts\build_release.ps1 -Target apk

# Build Android Play Store App Bundle (AAB)
.\devops\scripts\build_release.ps1 -Target appbundle

# Build Web production bundle
.\devops\scripts\build_release.ps1 -Target web
```

## Global DevOps Agent Team

This project is powered by the global **DevOps & Product Team** plugin (`~/.gemini/config/plugins/devops-team/`), available across all projects:

| Agent | Role | Primary Ownership |
| --- | --- | --- |
| `product-manager-agent` | Product Manager | Roadmaps, PRDs, sprint planning, KPIs, prioritization |
| `architect-agent` | Software Architect | System design, layer boundaries, data schemas, ADRs, scalability |
| `designer-agent` | UI/UX Designer | Visual hierarchy, 8pt grid, 5 UI states, design tokens, WCAG AA |
| `developer-agent` | Senior Developer | Clean feature implementation, refactoring, 60/120 FPS performance |
| `qa-engineer-agent` | QA Engineer | Test plans, unit/widget/integration tests, chaos & edge-case testing |
| `security-privacy-agent` | Security & Privacy | Auth, RLS/Firestore rules, secrets hygiene, threat modeling, compliance |
| `devops-sre-agent` | DevOps / SRE | CI/CD, release engineering, monitoring, Crashlytics, incident runbooks |
| `growth-marketing-agent` | Sales & Marketing | Positioning, GTM playbooks, ASO/SEO, landing copy, viral loops, pricing |

See [`TEAM_WORKFLOW.md`](./TEAM_WORKFLOW.md) for how these agents collaborate on features, audits, and releases, and [`../plans/README.md`](../plans/README.md) for version and sprint plans.
