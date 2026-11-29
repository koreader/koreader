#!/bin/sh
# Check that a Kindle release zip has everything a khome install needs, in the places
# the installer and updater expect. Run on the output of "./kodev release kindlehf".
#   sh tools/khome-tests/check_release_zip.sh khome-kindlehf-v1.2.0.zip
ZIP="${1:?usage: check_release_zip.sh <release.zip>}"
PASS=0
FAIL=0
LIST="$(mktemp)"
trap 'rm -f "$LIST"' EXIT
unzip -Z1 "$ZIP" >"$LIST" 2>/dev/null || { echo "Not a readable zip: $ZIP"; exit 1; }

has() { grep -qx -- "$1" "$LIST"; }
check() {
    d="$1"; shift
    if "$@"; then PASS=$((PASS + 1)); echo "  ok   $d"; else FAIL=$((FAIL + 1)); echo "  FAIL $d"; fi
}
content() { unzip -p "$ZIP" "$1" 2>/dev/null; }

name="$(basename "$ZIP")"
check "named khome-<build>-v<version>.zip" sh -c "echo '$name' | grep -Eq '^khome-(kindle|kindlehf|kindlepw2|kindle-legacy)(-debug)?-v[0-9]+\.[0-9]+\.[0-9]+(-.*)?\.zip$'"

for f in koreader/reader.lua koreader/koreader.sh koreader/luajit koreader/fbink koreader/git-rev \
    koreader/khome-version koreader/ota/package.index \
    koreader/plugins/khome.koplugin/main.lua koreader/plugins/inkterm.koplugin/main.lua \
    khome/khome.conf khome/khome.cfg.sample khome/release.cfg \
    khome/bin/khome.sh khome/bin/khomelib.sh khome/bin/khomerecovery.sh khome/bin/khomectl.sh khome/bin/khomeupdate.sh \
    documents/khome.sh documents/khome-install.sh documents/khome-update.sh documents/khome-check.sh documents/khome-uninstall.sh \
    extensions/khome/config.xml extensions/khome/menu.json; do
    check "has $f" has "$f"
done

check "does not ship the user's settings file (updates must never replace it)" sh -c "! grep -qx 'khome/khome.cfg' '$LIST'"
check "does not ship test tools or specs" sh -c "! grep -q -E '^koreader/(tools|spec)/' '$LIST'"
check "only khome's folders at the top level" sh -c "! grep -v -E '^(koreader|khome|documents|extensions)/' '$LIST' | grep -q ."
check "no file names with spaces (the manifest and updater split on them)" sh -c "! grep -q ' ' '$LIST'"

version="$(content koreader/khome-version | head -n 1)"
check "khome version file says v<major>.<minor>.<patch>... ($version)" sh -c "echo '$version' | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+'"
check "zip name carries that version" sh -c "echo '$name' | grep -qF -- '-$version.zip'"
repo="$(content khome/release.cfg | sed -n 's/^RELEASE_REPO=//p')"
check "update channel is set ($repo)" sh -c "[ -n '$repo' ] && [ '$repo' != OWNER/khome ]"
check "boot job holds the Kindle interface back" sh -c "unzip -p '$ZIP' khome/khome.conf | grep -q '^start on starting lab126_gui'"

# The manifest drives the removal of stale files on update: it must list khome's files too.
MAN="$(mktemp)"
content koreader/ota/package.index >"$MAN"
for f in koreader/reader.lua khome/bin/khome.sh documents/khome-install.sh extensions/khome/menu.json; do
    check "manifest lists $f" grep -qx -- "$f" "$MAN"
done
rm -f "$MAN"

echo
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
