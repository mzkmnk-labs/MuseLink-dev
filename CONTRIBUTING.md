# Contributing to MuseLink

Read the [overview](README.md), [architecture](docs/architecture.md) and [security policy](SECURITY.md). Keep changes focused and use original implementations. Write code and repository documentation in English and maintain matching Japanese user guides. Keep the shell examples identical in both languages.

## Development

Use macOS 27, Xcode 27 with Swift 6, Python 3, ShellCheck and actionlint. This is a Swift package with no external package dependencies. The Mac executable is the only product.

```sh
make check
make test
make build
make verify
```

`make check` reviews the public tree, links, translated shell examples, scripts and CI. It can run on Linux with Python 3, ShellCheck and actionlint. `make test` runs isolated Swift tests and a real CLI subprocess on loopback with a disposable home. `make verify` performs those checks, builds the optimized executable and repeats the CLI checks on the release binary. See [the verification guide](.agents/skills/muselink-verification/SKILL.md) for focused commands.

## Evidence

Keep simulated developer channels in the test target only. Exercise the actual framing, dispatcher and daemon where possible. Test cancellation, missing focus, stale frames, mismatched owners, protected surfaces, readback failures and interrupted input. An unapproved, rejected or stale action must have zero device input commits. An uncertain commit must never be tried again automatically.

A physical device requires a separate explicit request and owner supervision. Use the [ten-round check](docs/setup.md#supervised-ten-round-check) only on a dedicated phone approved by its owner. Keep test results for the synthetic peer, real USB, real Wi-Fi and CI separate. State the denominator and whether the grant changed. A Simulator cannot establish compatibility with the physical service endpoints.

## Before opening a pull request

Run `make verify`, `git diff --check` and `git diff --cached --check`. Inspect staged paths and scan a clean export of the index with redaction enabled. Keep generated products, account data, identifiers, screenshots, clipboard text, credentials and raw logs out of the repository and reports. Explain remaining risks and skipped checks. Follow [private reporting](SECURITY.md) for security issues.
