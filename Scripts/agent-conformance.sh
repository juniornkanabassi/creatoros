#!/bin/zsh
# CreatorOS agent-interface conformance on synthetic data (JuniorOS agent interface standard, T1 to T4).
# The real creatoros CLI and the real MCP adapter run against a fake app on a disposable control socket; nothing launches
# CreatorOS, shows a window or reads a real library.
#   zsh Scripts/agent-conformance.sh [creatoros binary]     report: $AGENT_REPORT_DIR (default /private/tmp/aistd-build)
set -euo pipefail
cd "${0:A:h}/.."
source_root=$PWD
development="${DEVELOPMENT_ROOT:-$HOME/JuniorOS/02 Projects/Development}"
reports="${AGENT_REPORT_DIR:-/private/tmp/aistd-build}"
mkdir -p "$reports"
cli="${1:-}"
if [[ -z $cli ]]; then
    build="${CREATOROS_BUILD:-/private/tmp/aistd-build/creatoros}"
    swift build --product creatoros --scratch-path "$build" >&2
    cli="$build/debug/creatoros"
fi
revision=$(git rev-parse HEAD)
fixture="$source_root/Scripts/agent-conformance/fixture.json"
baseline="$source_root/Scripts/agent-conformance/baseline.json"

# 1. The app's own checks (they make and remove their own scratch tree).
own=0
python3 -I Scripts/agent-conformance/check.py --cli "$cli" --plist Resources/Info.plist --mcp mcp/creatoros-mcp.mjs \
    --baseline "$baseline" --revision "$revision" --report "$reports/creatoros-own-report.json" || own=$?

# 2. The shared harness. Its fake app answers {home}/tmp/control.sock (see harness-fixture.json); this tree holds a copy of
# the CLI laid out like the app bundle, with no ProjectTemplates beside it, so nothing can ever be launched.
harness="$development/Tools/agent_conformance.py"
if [[ ! -f $harness ]]; then
    print "NOT RUN shared harness: $harness does not exist (own checks exit $own)"
    exit $own
fi
scratch=$(mktemp -d /private/tmp/aistd-cos-XXXXXX)
chmod 700 "$scratch"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/Contents/MacOS" "$scratch/Contents/Resources/mcp"
cp "$cli" "$scratch/Contents/MacOS/creatoros"
cp Resources/Info.plist "$scratch/Contents/Info.plist"
cp mcp/creatoros-mcp.mjs "$scratch/Contents/Resources/mcp/"  # finds ../../MacOS/creatoros as in the bundle
argv() { python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' "$@"; }
harness_rc=0
python3 -I "$harness" --cli "$(argv "$scratch/Contents/MacOS/creatoros")" \
    --mcp "$(argv "$(command -v node)" "$scratch/Contents/Resources/mcp/creatoros-mcp.mjs")" \
    --fixture Scripts/agent-conformance/harness-fixture.json --baseline Scripts/agent-conformance/harness-baseline.json \
    --home "$scratch/run" --revision "$revision" --report "$reports/creatoros-harness-report.json" || harness_rc=$?
print "own checks exit $own, harness exit $harness_rc, reports in $reports"
(( own == 0 && harness_rc == 0 ))
