#!/bin/sh
# Run every off-device khome suite. Needs: busybox, luajit, python3 (+ pyte), and an
# emulator build (./kodev build) for the busted specs.
#
#   sh tools/khome-tests/run_all.sh            everything
#   sh tools/khome-tests/run_all.sh --quick    skip the busted specs
#   KHOME_UPDATE_ZIPS=<dir> ...                also run the updater suite against release zips
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="$REPO/tools/khome-tests"
cd "$REPO" || exit 1
FAILED=""
run() { # name, command...
    name="$1"; shift
    printf '== %s\n' "$name"
    if "$@" >"/tmp/khome-run-all.$$" 2>&1 </dev/null; then
        grep -E '^passed: |Ok: ' "/tmp/khome-run-all.$$" | tail -n 1
    else
        tail -n 25 "/tmp/khome-run-all.$$"
        FAILED="$FAILED $name"
    fi
    rm -f "/tmp/khome-run-all.$$"
}

run "supervisor, Recovery, installer" sh "$HERE/run_tests.sh"
run "khome plugin (mocked)" sh "$HERE/run_plugin_tests.sh"
run "terminal engine" luajit "$HERE/test_vt.lua" plugins/inkterm.koplugin
run "terminal shell (pty)" luajit "$HERE/test_pty.lua" plugins/inkterm.koplugin
if python3 -c 'import pyte' 2>/dev/null; then
    run "terminal engine vs pyte" python3 "$HERE/vt_compare.py" plugins/inkterm.koplugin
else
    echo "== terminal engine vs pyte: skipped (pip install pyte)"
fi
if [ -n "$KHOME_UPDATE_ZIPS" ]; then
    run "updater" sh "$HERE/run_update_tests.sh" "$KHOME_UPDATE_ZIPS"
else
    echo "== updater: skipped (set KHOME_UPDATE_ZIPS to a folder with release zips)"
fi
if [ "$1" != --quick ]; then
    for spec in spec/unit/khome*_spec.lua spec/unit/inkterm*_spec.lua; do
        [ -f "$spec" ] || continue
        name="$(basename "$spec" _spec.lua)"
        run "spec $name" ./kodev test -b front "$name"
    done
fi

echo
if [ -n "$FAILED" ]; then
    echo "FAILED:$FAILED"
    exit 1
fi
echo "All khome suites passed."
