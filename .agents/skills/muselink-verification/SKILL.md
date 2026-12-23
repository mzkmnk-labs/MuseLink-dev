---
name: muselink-verification
description: Choose and run isolated MuseLink checks for the Mac service, client transports, device channels, authorization, recovery and packaging.
---

# Verify a MuseLink change

Work from the repository root. Read [AGENTS.md](../../../AGENTS.md) and [CONTRIBUTING.md](../../../CONTRIBUTING.md). Choose the narrowest reproducer first, then run all available checks. No test requires a paired device, personal token or installed login job.

| Change | Fast check | Evidence |
| --- | --- | --- |
| Device metadata, archives and framing | `swift test --filter ProtocolTests` | Validate synthetic service messages and rejection of malformed inputs |
| Masking and gesture geometry | `swift test --filter SafetyTests` | Check redacted pixel samples, hidden tree branches and full paths |
| TLS | `swift test --filter HTTPSTests` | Verify a scoped test certificate and authenticated commands over loopback |
| Grants, masks, approval and recovery | `swift test --filter SessionTests` | Denied inputs produce zero reports, uncertain outcomes end the grant |
| MCP, private endpoints and cancellation | `swift test --filter TransportTests` | Check both sides of the address boundary and revocation during an active HTTP request |
| Full device scenarios | `swift build && swift test --filter ExerciseTests` | Ten synthetic rounds, one grant across the route change, verified effects and exact readback |
| CLI and login configuration | `make test` | Disposable home, isolated loopback port, daemon restart, token rotation and rendered login job |
| Documentation and CI | `make check` | Local links, bilingual command examples, shell and workflow checks |

## Before sending a change

Run `make verify` on macOS, `git diff --check` and `git diff --cached --check`. Review intended paths and scan a clean export of the index with redaction enabled. Keep credentials, personal identifiers, captures, build products and raw responses out of Git and test output.

Separate synthetic measurements from a [supervised device run](../../../docs/setup.md#supervised-ten-round-check). Never connect, pair, install, launch or send input to a real phone as a side effect of routine verification. State which checks ran, their denominators, whether the same grant survived, and what remains unverified.
