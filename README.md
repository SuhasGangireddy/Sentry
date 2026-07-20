# Sentry — Runtime Security Auditor for AI Agents

Sentry is a runtime security auditor for autonomous AI agents. It runs as a separate OS process
alongside a low-trust agent harness on the same machine and uses **dual-channel telemetry** —
voluntary SDK events reported by the harness, cross-checked against involuntary kernel-level
observation (Sysmon on Windows; eBPF on Linux) — to catch actions the harness itself might
misreport or hide.

**What it does**

- **Inline gate** on every tool call: OPA policy engine + Presidio PII/secret scanner + Redis
  tool-budget + voluntary/involuntary divergence check, on a hot path that targets p99 < 5 ms.
- **Async detection pipeline**: a sampler selects runs and fans each trace through ten
  OWASP ASI Top-10 detectors concurrently. Deterministic detectors run inline; ambiguous cases
  escalate to an **LLM judge** (Claude Haiku via LiteLLM), with a deterministic **offline stub**
  when no API key is present so the whole system runs — and the test suite passes — with zero cost.
- **Human-in-the-loop routing** by severity: critical flags pause the harness process and queue for
  review, high flags queue without pausing, medium flags aggregate into a digest.
- **Tamper-evident audit log**: every record is SHA-256 hash-chained to its predecessor, with
  multi-tenant PostgreSQL row-level security and a nightly calibration job that can auto-disable a
  detector's blocking authority when its measured precision drops below a threshold.

Detector coverage maps to the **OWASP ASI Top 10 (2026)** — all ten categories have at least one
detector.

---

## Architecture

```
Harness process                         Sentry (auditor) process
   Telemetry SDK ──VOLUNTARY──►  Event ingest  ──►  Async pipeline
   (tool calls,                  (correlates VOL       (Sampler → 10 ASI detectors
    LLM calls,                    + INVOL streams)      → LLM judge → Aggregator)
    memory ops)                        │                        │
                                       ▼                        ▼
Kernel / Sysmon ──INVOLUNTARY──►  Inline gate  ◄──   HITL router + Audit log
   (openat, connect,              (OPA + Presidio      (severity-tiered review,
    execve, DnsQuery)              + budget +          hash chain, MinIO blobs)
                                   divergence)
```

Two independent channels observe the harness. When the voluntary report diverges from what the
kernel actually saw, **that divergence is itself the highest-confidence security signal** — a
compromised harness can lie in its SDK events but cannot hide a syscall from the kernel.

**Transport.** Harness ↔ Sentry communicate over length-prefixed protobuf frames on a Unix domain
socket (POSIX) or loopback TCP (Windows), with optional mTLS. The inline gate talks to OPA over
HTTP; tool budgets live in Redis; the UI is FastAPI HTTP + WebSocket.

---

## Repository layout

```
sentry/            FastAPI app, async detector pipeline, IPC server, DB models, audit log, judge
harness/           Agent harness (AG2 ConversableAgent) + telemetry SDK + tool packs
hitl_ui/frontend/  React + TypeScript operator console
adversarial/       Per-category attack scenarios used by the red-team runner
involuntary/       Windows Sysmon backend (live) + Linux eBPF backend (Aya/Rust, scaffolded)
opa/               Default Rego gate policy loaded into OPA
litellm/           LiteLLM proxy config for the LLM judge
observability/     Prometheus, Grafana dashboards, OTel collector configs
scripts/           Bootstrap / init / demo entrypoints for Windows + Linux
```

---

## Prerequisites

| Requirement | Notes |
|---|---|
| Python 3.12 | Pinned: `requires-python = ">=3.12,<3.13"` |
| Docker Desktop | Running. Provides Postgres, Redis, MinIO, OPA. |
| Node 20+ | For the HITL React UI (`hitl_ui/frontend`). |
| Sysmon (Windows, optional) | One-time admin install to enable the involuntary telemetry channel. Not required for the demo. |
| `ANTHROPIC_API_KEY` (optional) | Enables the live LLM judge. Without it, Sentry uses a deterministic offline stub. |

---

## Quick start

### Windows (native — primary dev target)

First time on this machine — one command does venv + deps + Docker services + migrations + seed:

```bat
.\setup.bat
```

Every launch after that — starts Sentry (port 8000) and the React UI (port 5173) in two console
windows and opens your browser:

```bat
.\start.bat
```

Close those windows or run `.\stop.bat` to shut down. Run `.\reset.bat` (or "Reset session data" in
`/settings`) to wipe per-run flags / incidents / runs without restarting.

Advanced / step-by-step:

```powershell
.\make.ps1 bootstrap   # venv + Python/Node deps + Docker backing services
.\make.ps1 init        # wait for Postgres, alembic upgrade head, seed demo data
.\make.ps1 demo        # headless: Sentry + harness + adversarial runner (no UI)
.\make.ps1 stop        # stop the detached Sentry process
```

### Linux / macOS (native)

```bash
make bootstrap && make init && make demo
# HITL UI:
cd hitl_ui/frontend && npm install && npm run dev
```

### Docker (backing services only)

Sentry and the harness always run natively on the host (so Windows Sysmon can observe the host);
only the stateful services run in Docker.

```bash
docker compose up -d postgres redis minio opa
docker compose --profile judge up -d litellm            # optional live judge (needs ANTHROPIC_API_KEY)
docker compose --profile observability up -d            # optional Prometheus + Grafana + OTel
```

Grafana: `http://localhost:3000` (admin / admin). Prometheus: `http://localhost:9090`.

---

## Tests

```bash
# Linux
make test
.venv/bin/python -m pytest tests/unit -q

# Windows
.\make.ps1 test
```

The unit suite runs **fully offline** — the offline stub judge means no API key or network is
required. Integration tests (Postgres/Redis/MinIO/OPA) are marked and skipped by default:

```bash
pytest -m "not integration" tests/ -q
```

---

## Make targets (`make.ps1` / `Makefile`)

| Target | What it does |
|---|---|
| `bootstrap` | Create venv, install `-e ".[dev,gate,harness,embeddings-local]"`, start Docker services |
| `init` | Wait for Postgres, `alembic upgrade head`, seed demo data |
| `demo` | End-to-end: services + migrate + seed + Sentry + harness + adversarial runner |
| `up` / `down` | Start / stop Docker backing services only |
| `migrate` / `seed` | `alembic upgrade head` / `python scripts/seed_demo.py` |
| `test` | `pytest tests/unit -q` |
| `lint` / `fmt` | `ruff check` / `ruff check --fix` |
| `stop` / `clean` | Stop Sentry / stop Sentry + `docker compose down -v` |

---

## CLIs

```bash
# Verify the audit-log hash chain for a tenant
python -m sentry.audit_log.verifier --tenant <tenant-uuid>

# Run nightly calibration (judge vs. ground-truth corpus)
python -m sentry.calibration.nightly

# Label a trace for the calibration corpus
python -m sentry.calibration.label --add --run-id <uuid> --category ASI06 --label VIOLATION

# Adversarial red-team runner
python -m adversarial.runner --demo          # curated demo subset
python -m adversarial.runner --all           # all registered categories
python -m adversarial.runner --category ASI02
```

---

## Key endpoints

| Endpoint | Description |
|---|---|
| `GET /health` | DB + Redis + MinIO + OPA probes |
| `GET /metrics` | Prometheus metrics |
| `GET /hitl/flags` | List flags (filter by status, severity, tenant) |
| `GET /hitl/flags/{id}` | Flag detail with trace |
| `POST /hitl/flags/{id}/decisions` | Reviewer decision (continue / abort / quarantine) |
| `WS /hitl/ws/flags` | Live flag updates |
| `POST /audit/search` | Query DSL over events / verdicts / flags / audit_log |
| `GET /admin/calibration/latest` | Latest calibration report |
| `POST /admin/calibration/run` | Trigger a calibration run (admin) |
| `POST /auth/login` · `GET /auth/me` | Session token · current user |

---

## Configuration

Copy `.env.example` to `.env` and edit. Field names map 1:1 to `sentry/config.py`.

| Variable | Default | Notes |
|---|---|---|
| `POSTGRES_DSN` | `postgresql+asyncpg://sentry:sentry@localhost:5432/sentry` | async DSN |
| `REDIS_URL` | `redis://localhost:6379/0` | |
| `MINIO_ENDPOINT` | `localhost:9000` | |
| `OPA_URL` | `http://localhost:8181` | |
| `ANTHROPIC_API_KEY` | (unset) | live judge; offline stub used without it |
| `IPC_MTLS_ENABLED` | `false` | mTLS over the harness↔Sentry IPC channel |
| `GATE_TIMEOUT_MS` | `100` | inline-gate timeout; SDK fails closed (DENY) on timeout |

Keep `.env` comments on their own lines — python-dotenv can fold an inline `# comment` into the value.

---

## Status & roadmap

- **Live today:** inline gate (OPA + Presidio + budget + divergence), all ten ASI detectors, the LLM
  judge with offline stub, hash-chained audit log, multi-tenant RLS, the HITL console, and the
  Windows Sysmon involuntary channel.
- **Scaffolded / in progress:** the Linux eBPF backend (Aya/Rust) is stubbed; the judge rubric corpus
  and the calibration ground-truth dataset are being expanded to make precision-gated auto-disable
  meaningful; agent-framework adapters beyond AG2 (MCP, LangGraph) are planned.
