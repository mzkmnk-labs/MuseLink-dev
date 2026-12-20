#!/usr/bin/env bash
# An optional test of isolated Simulator apps with an SDK peer.
# Builds never include the paired-account store, real target IDs or real WS.
set -euo pipefail
: "${MUSELINK_TEST_SIMULATOR:?Set the UDID of an already running MuseLink Simulator}"
if [[ $# -eq 1 && "$1" == --finish-lifecycle ]]; then
    sdk=""
elif [[ $# -ge 1 && -d "$1/linux/src/musegadget" ]]; then
    sdk="$(cd "$1/linux/src" && pwd -P)"
    shift
else
    echo "Usage: scripts/test-pilot-loop.sh --finish-lifecycle" >&2
    echo "Usage: scripts/test-pilot-loop.sh /path/to/muse-gadget-sdk [--warm-fixtures] [--normal --stop --leave --no-tab --alert --secure --keyboard --stale --tabs --cold-tabs --delayed-path --budget --handoff --from-muse --wrong-source --scroll --pages --row --decline --confirm --unchanged --recover-tabs --path-tabs --idle-image --roam --move --refresh-field --late-field --pending-field --anonymous-field --renamed-field --dense-field --opening-field --unstable-screen --stale-field --button-field --duplicate-field --replaced-field --reused-field --no-keyboard --custom-panel --tap-panel --roam-pages --page-cycle --roam-scroll --home --live-stop --many --no-field --link-exit --chat-exit --roam-secure --elements --path --partial --danger --missing]" >&2
    exit 2
fi
cd "$(dirname "$0")/.."
export PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$sdk"
python3 Tests/pilot-loop.py --check "$@"
umask 077
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
mkdir -p "$out"/{Host,Shared}
# Keep production login, installed app identifiers and network code out of PilotLab.
spec=project.yml
if [[ $# -eq 1 && "$1" == --live-stop ]]; then
    spec=activity.yml
    cp -R Live Models Tests/PilotLab/activity.yml "$out/"
fi
cp Sources/Progress/PilotLiveProgress.swift "$out/Host/"
cp Runner/ScreenReview.swift Tests/Pilot/DenseImage.swift "$out/"
cp Tests/PilotLab/{Board,Chat,Host,PilotTarget,Writer}.swift Tests/PilotLab/project.yml Runner/MusePilot.swift "$out/"
cp Sources/Journal.swift Sources/Pilot/{PilotSession,PilotView,PilotStop,PilotWork,PilotProgress}.swift \
    Sources/Transport/{MuseNoise,MuseFraming,MuseChannel,LinkFailure,PilotControl,GadgetControl}.swift "$out/Host/"
cp Sources/Shared/{SessionStatus,PilotRequestLifecycle,ScreenMap,ActionReview,TapTicket,PilotOCR,PilotRules,PilotFrame,PilotWire}.swift "$out/Shared/"
xcrun --sdk macosx swiftc -swift-version 6 -warnings-as-errors Tests/PilotLab/ReadSample.swift -o "$out/reader"
(
    cd "$out"
    xcodegen generate --spec "$spec"
    xcodebuild -quiet -project PilotLab.xcodeproj -scheme LabSuite -configuration Release \
        -derivedDataPath "$out/build" -destination "generic/platform=iOS Simulator" \
        CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM="" ONLY_ACTIVE_ARCH=YES "ARCHS=$(uname -m)" build-for-testing
)
python3 Tests/pilot-loop.py "$out/build/Build/Products/Release-iphonesimulator" "$out/reader" "$@"
