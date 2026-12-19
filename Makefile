.DEFAULT_GOAL := help
.PHONY: help generate check test build device-build run verify agent-verify

help:
	@echo 'make generate      Generate the Xcode project'
	@echo 'make check         Audit repository contents and scripts'
	@echo 'make test          Run offline Swift and setup tests on macOS'
	@echo 'make build         Build MuseLink and MusePilot for the Simulator'
	@echo 'make device-build  Compile both iPhone products without signing'
	@echo 'make verify        Check, test and build for both SDKs'
	@echo 'make run           Install and open on MUSELINK_TEST_SIMULATOR'

generate:
	xcodegen generate --spec project.yml

check:
	python3 -B scripts/check-public.py
	shellcheck scripts/*.sh Tests/Setup/*.sh
	plutil -lint Sources/Info.plist Runner/Info.plist Live/Info.plist Live/*.lproj/*.strings Resources/*.xcprivacy Runner/*.xcprivacy Resources/*.lproj/*.strings

test:
	bash scripts/test-host.sh
	bash scripts/test-pilot.sh
	bash scripts/test-interop.sh
	bash Tests/Setup/run.sh

build:
	bash scripts/build.sh simulator

device-build:
	bash scripts/build.sh device

run: build
	bash scripts/run-simulator.sh

# Both builds generate the same project. Keep them sequential even under make -j.
verify: check test
	$(MAKE) build
	$(MAKE) device-build

agent-verify: verify
