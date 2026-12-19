#!/usr/bin/env bash
# Build both apps without a development team or a provisioning profile.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    echo "Usage: scripts/build.sh simulator|device [--without-activity]" >&2
    exit 2
}

case "${1:-}" in
    simulator)
        platform="iOS Simulator"
        sdk=iphonesimulator
        flags=('CODE_SIGN_IDENTITY=-' "ARCHS=$(uname -m)" ONLY_ACTIVE_ARCH=YES)
        ;;
    device)
        platform=iOS
        sdk=iphoneos
        flags=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
        ;;
    *) usage ;;
esac
derived="$PWD/build/$1"
shift
spec=project.yml
if (( $# )); then
    [[ $# == 1 && $1 == --without-activity ]] || usage
    spec=project-core.yml
    derived="$derived-core"
fi

xcodegen generate --spec "$spec"
opts=(-project MuseMouse.xcodeproj -configuration Release -jobs 3
      -destination "generic/platform=$platform" -derivedDataPath "$derived"
      DEVELOPMENT_TEAM= "${flags[@]}")
xcodebuild "${opts[@]}" -scheme MuseMouse build
xcodebuild "${opts[@]}" -scheme MusePilot build-for-testing
python3 -B scripts/check-products.py "$derived/Build/Products/Release-$sdk" "$@"
