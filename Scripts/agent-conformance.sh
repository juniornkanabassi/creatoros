#!/bin/zsh
# CreatorOS agent-interface conformance on synthetic data (JuniorOS agent interface standard, T1 to T4).
# The real creatoros CLI and the real MCP adapter run against a fake app on a disposable control socket; nothing launches
# CreatorOS, shows a window or reads a real library. The shared harness also runs the app suite in harness-fixture.json
# (CoreChecks and Scripts/agent-conformance/check.py, which holds the frozen 1.9.1 transcripts and the pitfall tests).
# Do not run it under lockf: the app-suite commands take /private/tmp/aistd-xcode.lock themselves.
#   zsh Scripts/agent-conformance.sh [creatoros binary]     reports: $AGENT_REPORT_DIR (default /private/tmp/aistd-build)
# AGENT_CONFORMANCE_PYTHON: the python3 that runs the harness (default python3). Its sandbox forbids running *.app binaries,
# so framework builds (Homebrew, python.org, Xcode) fail its canary; use a plain one such as /opt/anaconda3/bin/python3.
set -euo pipefail
cd "${0:A:h}/.."
development="${AGENT_DEVELOPMENT_ROOT:-${DEVELOPMENT_ROOT:-$HOME/JuniorOS/02 Projects/Development}}"
reports="${AGENT_REPORT_DIR:-/private/tmp/aistd-build}"
py="${AGENT_CONFORMANCE_PYTHON:-python3}"
export CREATOROS_BUILD="${CREATOROS_BUILD:-/private/tmp/aistd-build/creatoros}"  # the app suite (harness-fixture.json) builds here too
build="$CREATOROS_BUILD"
mkdir -p "$reports"
cli="${1:-}"
if [[ -z $cli ]]; then
    lockf -k /private/tmp/aistd-xcode.lock swift build --product creatoros --scratch-path "$build" >&2
    cli="$build/debug/creatoros"
fi
harness="$development/Tools/agent_conformance.py"
if [[ ! -f $harness ]]; then
    print "NOT RUN shared harness: $harness does not exist; running the app's own check only"
    exec python3 -I Scripts/agent-conformance/check.py --cli "$cli" --plist Resources/Info.plist --mcp mcp/creatoros-mcp.mjs \
        --baseline Scripts/agent-conformance/baseline.json --revision "$(git rev-parse HEAD)" --report "$reports/creatoros-own-report.json"
fi
# A copy of the CLI laid out like the app bundle, with no ProjectTemplates beside it, so nothing can ever be launched.
scratch=$(mktemp -d /private/tmp/aistd-cos-XXXXXX)
chmod 700 "$scratch"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/Contents/MacOS" "$scratch/Contents/Resources/mcp"
cp "$cli" "$scratch/Contents/MacOS/creatoros"
cp Resources/Info.plist "$scratch/Contents/Info.plist"
cp mcp/creatoros-mcp.mjs "$scratch/Contents/Resources/mcp/"  # finds ../../MacOS/creatoros as in the bundle
argv() { python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' "$@"; }
rc=0
"$py" -I "$harness" --cli "$(argv "$scratch/Contents/MacOS/creatoros")" \
    --mcp "$(argv "$(command -v node)" "$scratch/Contents/Resources/mcp/creatoros-mcp.mjs")" \
    --fixture Scripts/agent-conformance/harness-fixture.json --baseline Scripts/agent-conformance/harness-baseline.json \
    --home "$scratch/run" --revision "$(git rev-parse HEAD)" --report "$reports/creatoros-harness-report.json" --run-app-suite \
    --evidence-out "$reports/creatoros-harness-evidence.json" || rc=1
"$py" -I "$development/Tools/agent_conformance_selftest.py" --evidence "$reports/creatoros-harness-evidence.json" \
    --fixture Scripts/agent-conformance/harness-fixture.json --baseline Scripts/agent-conformance/harness-baseline.json || rc=1
exit $rc
