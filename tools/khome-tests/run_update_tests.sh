#!/bin/sh
# Tests khomeupdate.sh (KOReader version check / install / update) against real
# KOReader release zips, a fake network (curl stub) and busybox tools.
# Usage: sh tools/khome-tests/run_update_tests.sh <dir with koreader-kindlehf/kindlepw2-v2026.07.1.zip>
# (Upstream KOReader zips stand in for khome release zips: same layout; ASSET_PREFIX=koreader.)
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO/platform/kindle/khome"
ZIPDIR="${1:?usage: run_update_tests.sh <dir with koreader-kindlehf/kindlepw2-v2026.07.1.zip>}"
TAG=v2026.07.1
HF_SHA="$(sha256sum "$ZIPDIR/koreader-kindlehf-$TAG.zip" | cut -d' ' -f1)"
BASE=/tmp/khome-update-sim
PASS=0
FAIL=0
check() {
    d="$1"; shift
    if "$@"; then PASS=$((PASS + 1)); echo "  ok   $d"; else FAIL=$((FAIL + 1)); echo "  FAIL $d"; fi
}

BB="$BASE/busybox-bin"
rm -rf "$BASE"; mkdir -p "$BB"
busybox --install -s "$BB" 2>/dev/null || for a in $(busybox --list); do ln -s "$(command -v busybox)" "$BB/$a"; done

setup() { # name flavor(hf|pw2|old)
    T="$BASE/$1"
    rm -rf "$T"; mkdir -p "$T/us/khome/bin" "$T/vartmp" "$T/lib" "$T/stubs"
    cp "$SRC/bin/khomeupdate.sh" "$T/us/khome/bin/"
    printf 'RELEASE_REPO=OWNER/khome\nASSET_PREFIX=koreader\n' >"$T/us/khome/khome.cfg"
    case "$2" in
        hf) touch "$T/lib/ld-linux-armhf.so.3"; echo "Hardware	: Freescale i.MX 6SoloLite based Wario Board" >"$T/cpuinfo" ;;
        pw2) echo "Hardware	: Freescale i.MX 6SoloLite based Wario Board" >"$T/cpuinfo" ;;
        old) echo "Hardware	: Freescale MX50 Yoshi Board" >"$T/cpuinfo" ;;
    esac
    echo "Kindle 5.18.6 (4612440021)" >"$T/prettyversion"
    echo online >"$T/net"
    # GitHub API reply in the real field order (digest before browser_download_url,
    # uploader object in between), with the real checksum for kindlehf.
    sha="${3:-$HF_SHA}"
    cat >"$T/api.json" <<EOF
{"url":"https://api.github.com/repos/koreader/koreader/releases/267","tag_name":"$TAG","name":"KOReader 2026.07.1","assets":[{"url":"https://api.github.com/repos/koreader/koreader/releases/assets/1","id":1,"name":"koreader-kindle-$TAG.zip","label":"","uploader":{"login":"Frenzie","id":2,"url":"https://api.github.com/users/Frenzie"},"content_type":"application/zip","state":"uploaded","size":40000000,"digest":"sha256:1111111111111111111111111111111111111111111111111111111111111111","download_count":5,"browser_download_url":"https://github.com/koreader/koreader/releases/download/$TAG/koreader-kindle-$TAG.zip"},{"url":"https://api.github.com/repos/koreader/koreader/releases/assets/2","id":2,"name":"koreader-kindlehf-$TAG.zip","label":"","uploader":{"login":"Frenzie","id":2,"url":"https://api.github.com/users/Frenzie"},"content_type":"application/zip","state":"uploaded","size":40708065,"digest":"sha256:$sha","download_count":9,"browser_download_url":"https://github.com/koreader/koreader/releases/download/$TAG/koreader-kindlehf-$TAG.zip"},{"url":"https://api.github.com/repos/koreader/koreader/releases/assets/3","id":3,"name":"koreader-kindlepw2-$TAG.zip","label":"","uploader":{"login":"Frenzie","id":2},"content_type":"application/zip","state":"uploaded","size":40715224,"digest":null,"download_count":7,"browser_download_url":"https://github.com/koreader/koreader/releases/download/$TAG/koreader-kindlepw2-$TAG.zip"}]}
EOF
    cat >"$T/stubs/curl" <<EOF
#!/bin/sh
out=""; head=0; url=""
while [ \$# -gt 0 ]; do
    case "\$1" in
        -o) out="\$2"; shift ;;
        --connect-timeout|--retry) shift ;;
        http*) url="\$1" ;;
        -*I*) head=1 ;;
    esac
    shift
done
echo "\$url" >>"$T/curl-log"
mode="\$(cat "$T/net")"
[ "\$mode" = offline ] && exit 6
case "\$url" in
    *api.github.com*) [ "\$mode" = ratelimit ] && exit 22; cp "$T/api.json" "\$out" ;;
    */releases/latest) [ \$head = 1 ] && printf 'HTTP/2 302\r\nlocation: https://github.com/koreader/koreader/releases/tag/$TAG\r\n\r\n' ;;
    */releases/download/*) cp "$ZIPDIR/\${url##*/}" "\$out" || exit 22 ;;
    *) exit 22 ;;
esac
EOF
    printf '#!/bin/sh\n[ "$1" = reader.lua ] && [ -f "%s/running" ]\n' "$T" >"$T/stubs/pidof"
    printf '#!/bin/sh\necho "Filesystem 1K-blocks Used Available Use%% Mounted on"\necho "fuse 6000000 1000000 $(cat %s/df 2>/dev/null || echo 5000000) 17%% /mnt/us"\n' "$T" >"$T/stubs/df"
    printf '#!/bin/sh\necho "$*" >>"%s/lipc"\n' "$T" >"$T/stubs/lipc-set-prop"
    chmod +x "$T/stubs/"*
}

upd() {
    env PATH="$T/stubs:$BB:/usr/bin:/bin" KHOME_US="$T/us" KHOME_VAR_TMP="$T/vartmp" \
        KHOME_LIB_DIR="$T/lib" KHOME_CPUINFO="$T/cpuinfo" KHOME_PRETTYVERSION="$T/prettyversion" \
        busybox sh "$T/us/khome/bin/khomeupdate.sh" "$@" >"$T/out" 2>&1
    echo $? >"$T/rc"
}
rc() { cat "$T/rc"; }
ver() { head -n 1 "$T/us/koreader/git-rev" 2>/dev/null; }
out_has() { grep -q "$1" "$T/out"; }

echo "1. Fresh Kindle (hard-float firmware), no KOReader: ensure installs it"
setup fresh hf
upd ensure
check "exit 0" [ "$(rc)" = 0 ]
check "KOReader $TAG installed" [ "$(ver)" = "$TAG" ]
check "picked the kindlehf build" grep -q "koreader-kindlehf-$TAG.zip" "$T/curl-log"
check "checksum verified" out_has "Checksum OK"
check "hard-float binaries present" grep -q "ld-linux-armhf" "$T/us/koreader/luajit"
check "KOReader's KUAL extension unpacked too" [ -f "$T/us/extensions/koreader/menu.json" ]
check "download cleaned up" [ ! -d "$T/us/khome/download" ]
check "update lock removed" [ ! -f "$T/vartmp/khome.updating" ]
check "screen-saver prevented then restored" sh -c "grep -q 'preventScreenSaver 1' '$T/lipc' && tail -n 1 '$T/lipc' | grep -q 'preventScreenSaver 0'"
sed 's/^/     | /' "$T/out"

echo "2. Same version again: up to date, nothing downloaded"
: >"$T/curl-log"; upd update
check "says up to date" out_has "is up to date"
check "no zip downloaded" sh -c "! grep -q releases/download '$T/curl-log'"

echo "3. check command"
upd check
sed 's/^/     | /' "$T/out"
check "reports firmware, build, installed, latest" sh -c "grep -q '5.18.6' '$T/out' && grep -q 'needs: kindlehf' '$T/out' && grep -q 'Installed khome: $TAG' '$T/out' && grep -q 'Up to date' '$T/out'"

echo "4. Older version installed: update keeps settings, removes stale files"
printf 'v2026.03\n' >"$T/us/koreader/git-rev"
echo 'return { keep = "me" }' >"$T/us/koreader/settings.reader.lua"
mkdir -p "$T/us/koreader/plugins/khome.koplugin" "$T/us/koreader/patches"
echo keep >"$T/us/koreader/plugins/khome.koplugin/main.lua"
echo keep >"$T/us/koreader/patches/2-khome-power.lua"
echo "koreader/frontend/old_removed_module.lua" >>"$T/us/koreader/ota/package.index"
echo stale >"$T/us/koreader/frontend/old_removed_module.lua"
upd check; check "check sees the update" out_has "Update available"
upd update
check "updated to $TAG" [ "$(ver)" = "$TAG" ]
check "user settings kept" grep -q keep "$T/us/koreader/settings.reader.lua"
check "our plugin and patch kept" sh -c "[ -f '$T/us/koreader/plugins/khome.koplugin/main.lua' ] && [ -f '$T/us/koreader/patches/2-khome-power.lua' ]"
check "file dropped by the new version removed" [ ! -f "$T/us/koreader/frontend/old_removed_module.lua" ]
check "shipped files still there" [ -f "$T/us/koreader/reader.lua" ]

echo "5. Wrong build installed (soft-float on hard-float firmware) gets replaced"
printf 'junk /lib/ld-linux.so.3 junk' >"$T/us/koreader/luajit"
upd check; check "check flags the wrong build" out_has "WRONG BUILD"
upd update
check "reinstalled" out_has "wrong build for this Kindle"
check "hard-float again" grep -q "ld-linux-armhf" "$T/us/koreader/luajit"

echo "6. Newer development build installed: not downgraded"
printf 'v2026.07.1-45-gabcdef12_2026-09-01\n' >"$T/us/koreader/git-rev"
: >"$T/curl-log"; upd update
check "left alone" sh -c "out=\$(cat '$T/out'); echo \"\$out\" | grep -q 'up to date' && ! grep -q releases/download '$T/curl-log'"
upd update --force
check "--force reinstalls the stable" [ "$(ver)" = "$TAG" ]

echo "7. Corrupt download (checksum mismatch): nothing changes"
setup badsum hf 0000000000000000000000000000000000000000000000000000000000000000
upd update
check "fails" [ "$(rc)" = 1 ]
check "explains" out_has "checksum mismatch"
check "no KOReader written" [ ! -d "$T/us/koreader" ]
check "partial download removed" sh -c "! ls '$T/us/khome/download/'*.part >/dev/null 2>&1"

echo "8. Offline"
setup offline hf; echo offline >"$T/net"
upd update; check "update fails with a Wi-Fi hint" sh -c "[ \$(cat '$T/rc') = 1 ] && grep -q 'Turn Wi-Fi on' '$T/out'"
upd ensure; check "ensure without KOReader fails too" [ "$(rc)" = 1 ]
mkdir -p "$T/us/koreader"; echo "$TAG" >"$T/us/koreader/git-rev"; echo "x ld-linux-armhf.so.3 x" >"$T/us/koreader/luajit"
upd ensure; check "ensure with a working KOReader is fine offline" sh -c "[ \$(cat '$T/rc') = 0 ] && grep -q offline '$T/out'"
upd check; check "check says it couldn't reach GitHub" out_has "couldn't reach GitHub"

echo "9. GitHub API rate-limited: falls back to the release redirect"
setup ratelimit hf; echo ratelimit >"$T/net"
upd update
check "installed anyway" [ "$(ver)" = "$TAG" ]
check "no checksum claimed" sh -c "! grep -q 'Checksum OK' '$T/out'"

echo "10. Build selection"
setup pw2 pw2; upd check; check "i.MX6 soft-float -> kindlepw2" out_has "needs: kindlepw2"
setup old old; upd check; check "older board -> kindle" out_has "needs: kindle$"
setup pw2i pw2; upd update
check "kindlepw2 zip installed" sh -c "grep -q 'koreader-kindlepw2-$TAG.zip' '$T/curl-log' && [ \"\$(head -n1 '$T/us/koreader/git-rev')\" = '$TAG' ]"
check "kindlepw2 has no published checksum: still installs" sh -c "! grep -q 'Checksum OK' '$T/out'"

echo "11. Refuses while khome is running, or without space"
setup running hf; touch "$T/running"; upd update
check "refuses while running" sh -c "[ \$(cat '$T/rc') = 1 ] && grep -q 'khome is running' '$T/out'"
setup nospace hf; echo 50000 >"$T/df"; upd update
check "refuses without space" sh -c "[ \$(cat '$T/rc') = 1 ] && grep -q 'Not enough free space' '$T/out'"

echo
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
