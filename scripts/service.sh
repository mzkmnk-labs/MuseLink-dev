#!/bin/bash
# Install only at the owner's request. The job never starts a control session.
set -euo pipefail
umask 077

label=dev.muselink.daemon
agents="$HOME/Library/LaunchAgents"
plist="$agents/$label.plist"
root="$HOME/.muselink"
binary="$root/bin/muselink"
domain="gui/$(id -u)"

usage() {
    echo 'Usage: bash scripts/service.sh install|render [--http IP [--port PORT] [--identity LABEL]]' >&2
    echo '       bash scripts/service.sh remove' >&2
    exit 2
}

render() {
    # Escape paths and arguments as property list strings. No shell runs at login.
    local item index=0
    plutil -create xml1 "$tmp"
    plutil -insert Label -string "$label" "$tmp"
    plutil -insert LimitLoadToSessionType -string Aqua "$tmp"
    plutil -insert ProgramArguments -json '[]' "$tmp"
    for item in "$binary" daemon "$@"; do
        plutil -insert "ProgramArguments.$index" -string "$item" "$tmp"
        index=$((index + 1))
    done
    plutil -insert RunAtLoad -bool true "$tmp"
    plutil -insert KeepAlive -json '{"SuccessfulExit":false}' "$tmp"
    plutil -insert ThrottleInterval -integer 15 "$tmp"
    plutil -insert Umask -integer 63 "$tmp"
    plutil -lint -s "$tmp"
}

unload() {
    if launchctl print "$domain/$label" >/dev/null 2>&1; then
        launchctl bootout "$domain/$label"
    fi
}

[[ $# -ge 1 ]] || usage
action=$1
shift
case "$action" in
    render|install) ;;
    remove)
        [[ $# -eq 0 ]] || usage
        unload
        rm -f "$plist" "$binary"
        echo 'Removed the login job and its executable. Local pairing, tokens and audit files were kept.'
        exit 0
        ;;
    *) usage ;;
esac

options=("$@")
if [[ $# -gt 0 ]]; then
    [[ $1 == --http && $# -ge 2 ]] || usage
    shift 2
    port=false
    identity=false
    while [[ $# -gt 0 ]]; do
        [[ $# -ge 2 && -n $2 && $2 != --* ]] || usage
        case "$1" in
            --port) [[ $port == false && $2 =~ ^[1-9][0-9]{0,4}$ && $2 -le 65535 ]] || usage; port=true ;;
            --identity) [[ $identity == false ]] || usage; identity=true ;;
            *) usage ;;
        esac
        shift 2
    done
fi

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
render ${options[@]+"${options[@]}"}
if [[ $action == render ]]; then
    cat "$tmp"
    exit 0
fi

[[ -x .build/release/muselink ]] || { echo 'Run make build first.' >&2; exit 1; }
[[ ! -L $root && ! -L $root/bin && ! -L $binary && ! -L $plist ]] || exit 1
mkdir -p "$agents" "$root/bin"
chmod 700 "$root" "$root/bin"
unload
install -m 700 .build/release/muselink "$binary"
install -m 600 "$tmp" "$plist"
launchctl bootstrap "$domain" "$plist"
echo 'Installed. Run ~/.muselink/bin/muselink doctor to check readiness.'
