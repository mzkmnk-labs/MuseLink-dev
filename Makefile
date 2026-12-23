.DEFAULT_GOAL := help
.PHONY: help check test build verify

SWIFT_FLAGS := -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors

help:
	@echo 'make check    Check repository contents, scripts and workflow'
	@echo 'make test     Run isolated Swift, CLI and transport tests on macOS'
	@echo 'make build    Build the release executable for macOS'
	@echo 'make verify   Run all offline checks and build the executable'

check:
	python3 -B scripts/check-public.py
	shellcheck scripts/*.sh
	actionlint -ignore '^label "xcode-27" is unknown[.]'

test:
	swift build $(SWIFT_FLAGS)
	MUSELINK_TEST_BINARY="$(CURDIR)/.build/debug/muselink" swift test $(SWIFT_FLAGS)
	python3 -B scripts/test-cli.py .build/debug/muselink

build:
	swift build -c release $(SWIFT_FLAGS)

verify: check test
	$(MAKE) build
	python3 -B scripts/test-cli.py .build/release/muselink
