#!/usr/bin/env bash
# Everything a merge waits for, on this Mac.
#
#   ./scripts/verify.sh
#
# Run it on what was pushed, before a pull request is marked ready. GitHub
# runs only the guards, which need no Mac: nothing there builds or tests
# the app, so this is the one place that does. A build with zero warnings,
# every guard, every test and the app bundle. Exit 0 means all of it
# passed, and the last line names the commit.
#
# The bundle is built in a temporary folder. dist/ is not touched, so the
# app can be running from there.
#
# Portable to bash 3.2. Run from anywhere inside the repo.
set -uo pipefail

cd "$(dirname "$0")/.."
# The tests that need these return early without them, and pass.
for tool in ffmpeg fpcalc; do
    command -v "$tool" > /dev/null || {
        echo "verify: FAILED — $tool is missing (brew install ffmpeg chromaprint)"
        exit 1
    }
done

LOGS=$(mktemp -d "${TMPDIR:-/tmp}/sas-verify.XXXXXX")

# The commit, and whether what is checked is that commit.
stamp() {
    printf '%s' "$(git rev-parse --short HEAD)"
    [ -z "$(git status --porcelain)" ] || printf ' plus changes that are not committed'
}
STAMP=$(stamp)

# run <name> <command…>: its output to a log, its exit status beside it.
run() {
    local name=$1
    shift
    nice "$@" > "$LOGS/$name.log" 2>&1
    echo $? > "$LOGS/$name.rc"
}
suite() { run "$1" swift test --skip-build --ignore-lock --filter "^SightsAndSounds$1Tests\\."; }
bundle() {
    run bundle ./scripts/make-app-bundle.sh "$LOGS/app"
    [ "$(cat "$LOGS/bundle.rc")" = 0 ] && run bundle-is-whole ./scripts/bundle-is-whole.sh "$LOGS/app"
}

echo "verify: $STAMP"
echo "verify: building, with zero warnings"
# The compiler warns only about a file it compiles, so our own modules are
# compiled again each time. The dependencies are kept.
# They are in one of two places, by the version of Swift.
rm -rf .build/out/Intermediates.noindex/SightsAndSounds.build/Debug .build/debug/SightsAndSounds*.build
run build ./scripts/check-build-warnings.sh
if [ "$(cat "$LOGS/build.rc")" != 0 ]; then
    grep -E '(error|warning): |FAILED' "$LOGS/build.log" | sort -u | head -40
    echo "verify: FAILED — the build. Full output: $LOGS/build.log"
    exit 1
fi

# The Kit and App suites each use every core and hold tests that watch the
# clock, so the two never run side by side.
echo "verify: guards and tests"
for guard in scripts/check-*.sh; do
    case "$guard" in *check-build-warnings.sh) continue ;; esac
    run "$(basename "$guard" .sh)" "./$guard" &
done
suite Kit &
wait
suite App &
suite Remote &
wait
echo "verify: the app bundle"
bundle

failed=0
for rc in "$LOGS"/*.rc; do
    name=$(basename "$rc" .rc)
    if [ "$(cat "$rc")" = 0 ]; then
        printf '  passed  %s' "$name"
    else
        failed=1
        printf '  FAILED  %s' "$name"
    fi
    case "$name" in Kit | App | Remote)
        # A filter that matches nothing passes too. No tests is a failure.
        count=$(sed -nE 's/.*Test run with ([0-9]+) tests?.*/\1/p' "$LOGS/$name.log" | sort -n | tail -1)
        printf ' (%s tests)' "${count:-0}"
        [ "${count:-0}" -gt 0 ] || failed=1 ;;
    esac
    printf '\n'
    if [ "$(cat "$rc")" != 0 ]; then
        grep -E 'recorded an issue|error: |ERROR|FAILED|unexpected signal' "$LOGS/$name.log" | cut -c1-300 | head -20 | sed 's/^/      /'
    fi
done

if [ "$failed" -ne 0 ]; then
    echo "verify: FAILED — full output in $LOGS"
    exit 1
fi
rm -rf "$LOGS"
if [ "$(stamp)" != "$STAMP" ]; then
    echo "verify: FAILED — the files changed while they were being checked"
    exit 1
fi
echo "verify: everything passed at $STAMP"
