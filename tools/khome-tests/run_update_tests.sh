#!/bin/sh
# Tests khomeupdate.sh (version check / install / update) under busybox, with a fake
# network (curl stub) serving small khome release zips that this script builds itself.
#   sh tools/khome-tests/run_update_tests.sh
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO/platform/kindle/khome"
BASE="${KHOME_TEST_DIR:-/tmp/khome-update-sim}"
PASS=0
FAIL=0
check() {
    d="$1"; shift
    if "$@"; then PASS=$((PASS + 1)); echo "  ok   $d"; else FAIL=$((FAIL + 1)); echo "  FAIL $d"; fi
}
command -v busybox >/dev/null 2>&1 || { echo "busybox is needed (the Kindle's shell)."; exit 1; }
command -v zip >/dev/null 2>&1 || { echo "zip is needed to build the test releases."; exit 1; }

BB="$BASE/busybox-bin"
ZIPS="$BASE/zips"
mkdir -p "$BASE" && rm -rf "${BASE:?}"/* && mkdir -p "$BB" "$ZIPS"
for a in $(busybox --list); do ln -s "$(command -v busybox)" "$BB/$a"; done

# A miniature khome release: same layout as the real zip.
mkrelease() { # flavor tag [extra file...]
    flavor="$1"; tag="$2"; shift 2
    w="$BASE/build/$flavor-$tag"
    mkdir -p "$w/koreader/ota" "$w/koreader/frontend" "$w/khome/bin" "$w/documents" "$w/extensions/khome" "$w/extensions/koreader"
    echo "-- reader" >"$w/koreader/reader.lua"
    echo "v2026.07.1-40-gabcdef12_2026-11-01_$flavor" >"$w/koreader/git-rev"
    echo "$tag" >"$w/koreader/khome-version"
    case "$flavor" in
        kindlehf) echo "ELF /lib/ld-linux-armhf.so.3 hard float" >"$w/koreader/luajit" ;;
        *) echo "ELF /lib/ld-linux.so.3 soft float" >"$w/koreader/luajit" ;;
    esac
    echo "module $tag" >"$w/koreader/frontend/module.lua"
    cp "$SRC"/bin/*.sh "$w/khome/bin/"
    cp "$SRC/khome.conf" "$SRC/khome.cfg.sample" "$w/khome/"
    printf 'RELEASE_REPO=OWNER/khome\nASSET_PREFIX=khome\n' >"$w/khome/release.cfg"
    cp "$SRC"/documents/*.sh "$w/documents/"
    cp "$SRC"/kual-extension/* "$w/extensions/khome/"
    echo "{}" >"$w/extensions/koreader/menu.json"
    for f in "$@"; do
        mkdir -p "$w/$(dirname "$f")"
        echo "extra $tag" >"$w/$f"
    done
    (cd "$w" && find koreader khome documents extensions -type f | sort >koreader/ota/package.index.tmp &&
        mv koreader/ota/package.index.tmp koreader/ota/package.index &&
        zip -q -r "$ZIPS/khome-$flavor-$tag.zip" koreader khome documents extensions)
}
mkrelease kindlehf v1.2.0
mkrelease kindlepw2 v1.2.0
mkrelease kindle v1.2.0
mkrelease kindlehf v1.1.0 koreader/frontend/old_removed_module.lua "documents/khome-old-item.sh" khome/bin/khomeold.sh
TAG=v1.2.0
sha_of() { sha256sum "$ZIPS/$1" | cut -d' ' -f1; }

setup() { # name hf|pw2|old [api sha for the kindlehf zip]
    T="$BASE/$1"
    rm -rf "$T"; mkdir -p "$T/us/khome/bin" "$T/vartmp" "$T/lib" "$T/stubs"
    cp "$SRC/bin/khomeupdate.sh" "$T/us/khome/bin/"
    printf 'RELEASE_REPO=OWNER/khome\nASSET_PREFIX=khome\n' >"$T/us/khome/release.cfg"
    case "$2" in
        hf) touch "$T/lib/ld-linux-armhf.so.3"; echo "Hardware	: Freescale i.MX 6SoloLite based Wario Board" >"$T/cpuinfo" ;;
        pw2) echo "Hardware	: Freescale i.MX 6SoloLite based Wario Board" >"$T/cpuinfo" ;;
        old) echo "Hardware	: Freescale MX50 Yoshi Board" >"$T/cpuinfo" ;;
    esac
    echo "Kindle 5.18.6 (4612440021)" >"$T/prettyversion"
    echo online >"$T/net"
    echo "$TAG" >"$T/tag"
    sha="${3:-$(sha_of "khome-kindlehf-$TAG.zip")}"
    # GitHub API reply in the real field order (digest before browser_download_url, an
    # uploader object in between). Only the kindlehf asset carries a digest here.
    cat >"$T/api.json" <<EOF
{"url":"https://api.github.com/repos/OWNER/khome/releases/267","tag_name":"$TAG","name":"khome 1.2.0","body":"- Faster library\r\n- Fixes","assets":[{"url":"https://api.github.com/repos/OWNER/khome/releases/assets/1","id":1,"name":"khome-kindle-$TAG.zip","label":"","uploader":{"login":"someone","id":2,"url":"https://api.github.com/users/someone"},"content_type":"application/zip","state":"uploaded","size":40000000,"digest":null,"download_count":5,"browser_download_url":"https://github.com/OWNER/khome/releases/download/$TAG/khome-kindle-$TAG.zip"},{"url":"https://api.github.com/repos/OWNER/khome/releases/assets/2","id":2,"name":"khome-kindlehf-$TAG.zip","label":"","uploader":{"login":"someone","id":2,"url":"https://api.github.com/users/someone"},"content_type":"application/zip","state":"uploaded","size":40708065,"digest":"sha256:$sha","download_count":9,"browser_download_url":"https://github.com/OWNER/khome/releases/download/$TAG/khome-kindlehf-$TAG.zip"},{"url":"https://api.github.com/repos/OWNER/khome/releases/assets/3","id":3,"name":"khome-kindlepw2-$TAG.zip","label":"","uploader":{"login":"someone","id":2},"content_type":"application/zip","state":"uploaded","size":40715224,"digest":null,"download_count":7,"browser_download_url":"https://github.com/OWNER/khome/releases/download/$TAG/khome-kindlepw2-$TAG.zip"}]}
EOF
    (cd "$ZIPS" && sha256sum khome-*-"$TAG".zip >"$T/sha256sums.txt")
    # curl stub. Network modes (file "net"): online, offline, ratelimit (API refuses),
    # nosums (no sha256sums.txt), cut (downloads stop half-way, once).
    cat >"$T/stubs/curl" <<EOF
#!/bin/sh
out=""; head=0; url=""; resume=0
while [ \$# -gt 0 ]; do
    case "\$1" in
        -o) out="\$2"; shift ;;
        -C) resume=1; shift ;;
        --connect-timeout|--retry) shift ;;
        http*) url="\$1" ;;
        -*I*) head=1 ;;
    esac
    shift
done
echo "\$url" >>"$T/curl-log"
mode="\$(cat "$T/net")"
tag="\$(cat "$T/tag")"
[ "\$mode" = offline ] && exit 6
case "\$url" in
    *api.github.com*) [ "\$mode" = ratelimit ] && exit 22; sed "s/$TAG/\$tag/g" "$T/api.json" >"\$out" ;;
    */releases/latest) [ \$head = 1 ] && printf 'HTTP/2 302\r\nlocation: https://github.com/OWNER/khome/releases/tag/%s\r\n\r\n' "\$tag" ;;
    */sha256sums.txt) [ "\$mode" = nosums ] && exit 22; cp "$T/sha256sums.txt" "\$out" ;;
    */releases/download/*)
        src="$ZIPS/\${url##*/}"
        [ -f "\$src" ] || exit 22
        if [ "\$mode" = cut ]; then
            head -c 4000 "\$src" >"\$out"; echo online >"$T/net"; exit 18
        fi
        if [ \$resume = 1 ] && [ -s "\$out" ]; then
            have=\$(wc -c <"\$out"); echo "resumed at \$have" >>"$T/curl-log"
            tail -c +\$((have + 1)) "\$src" >>"\$out"
        else
            cp "\$src" "\$out"
        fi ;;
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
ver() { head -n 1 "$T/us/koreader/khome-version" 2>/dev/null; }
out_has() { grep -q -- "$1" "$T/out"; }
downloaded() { grep -q "releases/download/.*zip" "$T/curl-log" 2>/dev/null; }

echo "1. Fresh Kindle (hard-float firmware), nothing installed: ensure installs khome"
setup fresh hf
upd ensure
check "exit 0" [ "$(rc)" = 0 ]
check "khome $TAG installed" [ "$(ver)" = "$TAG" ]
check "picked the kindlehf build" grep -q "khome-kindlehf-$TAG.zip" "$T/curl-log"
check "checksum verified" out_has "Checksum OK"
check "hard-float binaries present" grep -q "ld-linux-armhf" "$T/us/koreader/luajit"
check "khome's scripts, Library items and KUAL menu unpacked" sh -c "[ -f '$T/us/khome/bin/khome.sh' ] && [ -f '$T/us/documents/khome-install.sh' ] && [ -f '$T/us/extensions/khome/menu.json' ]"
check "a settings file was made for the user" cmp -s "$T/us/khome/khome.cfg.sample" "$T/us/khome/khome.cfg"
check "download cleaned up" [ ! -d "$T/us/khome/download" ]
check "update lock removed" [ ! -f "$T/vartmp/khome.updating" ]
check "screen-saver prevented then restored" sh -c "grep -q 'preventScreenSaver 1' '$T/lipc' && tail -n 1 '$T/lipc' | grep -q 'preventScreenSaver 0'"
sed 's/^/     | /' "$T/out"

echo "2. Same version again: up to date, nothing downloaded"
: >"$T/curl-log"; upd update
check "says up to date" out_has "is up to date"
check "no zip downloaded" sh -c "! grep -q 'releases/download/.*zip' '$T/curl-log'"
: >"$T/curl-log"; upd ensure
check "ensure with a good build doesn't go online at all" sh -c "grep -q 'is ready' '$T/out' && [ ! -s '$T/curl-log' ]"

echo "3. check command"
upd check
sed 's/^/     | /' "$T/out"
check "reports firmware, build, installed, latest" sh -c "grep -q '5.18.6' '$T/out' && grep -q 'needs: kindlehf' '$T/out' && grep -q 'Installed khome: $TAG' '$T/out' && grep -q 'Up to date' '$T/out'"
upd check --machine
check "machine-readable form for the Updates screen" sh -c "grep -qx 'state=uptodate' '$T/out' && grep -qx 'installed=$TAG' '$T/out' && grep -qx 'latest=$TAG' '$T/out' && grep -qx 'flavor=kindlehf' '$T/out' && grep -q '^engine=v2026.07.1' '$T/out'"
check "release notes kept for the Updates screen" grep -q "Faster library" "$T/vartmp/khome-release.json"

echo "4. Older khome installed: update keeps settings, removes stale files"
setup older hf; echo v1.1.0 >"$T/tag"
(cd "$ZIPS" && sha256sum khome-kindlehf-v1.1.0.zip >"$T/sha256sums.txt"); echo nodigest >/dev/null
sed -i 's/"digest":"sha256:[0-9a-f]*"/"digest":null/' "$T/api.json"
upd update
check "v1.1.0 installed first (checksum from sha256sums.txt)" sh -c "[ \"\$(head -n1 '$T/us/koreader/khome-version')\" = v1.1.0 ] && grep -q 'Checksum OK' '$T/out'"
echo "$TAG" >"$T/tag"; (cd "$ZIPS" && sha256sum khome-*-"$TAG".zip >"$T/sha256sums.txt")
echo 'return { keep = "me" }' >"$T/us/koreader/settings.reader.lua"
echo "MAX_FAILS=7" >"$T/us/khome/khome.cfg"
echo "log line" >"$T/us/khome/khome.log"
mkdir -p "$T/us/koreader/plugins/addon.koplugin" "$T/us/documents"
echo keep >"$T/us/koreader/plugins/addon.koplugin/main.lua"
echo book >"$T/us/documents/My Book.epub"
upd check; check "check sees the update" out_has "Update available"
upd check --machine; check "  (state=update)" grep -qx "state=update" "$T/out"
upd update
check "updated to $TAG" [ "$(ver)" = "$TAG" ]
check "reader settings kept" grep -q keep "$T/us/koreader/settings.reader.lua"
check "the user's khome.cfg and log kept" sh -c "grep -q 'MAX_FAILS=7' '$T/us/khome/khome.cfg' && [ -f '$T/us/khome/khome.log' ]"
check "add-on plugin and books kept" sh -c "[ -f '$T/us/koreader/plugins/addon.koplugin/main.lua' ] && [ -f '$T/us/documents/My Book.epub' ]"
check "files the new version dropped are removed (engine, scripts, Library items)" sh -c "[ ! -f '$T/us/koreader/frontend/old_removed_module.lua' ] && [ ! -f '$T/us/khome/bin/khomeold.sh' ] && [ ! -f '$T/us/documents/khome-old-item.sh' ]"
check "shipped files still there" sh -c "[ -f '$T/us/koreader/reader.lua' ] && [ -f '$T/us/documents/khome-install.sh' ]"

echo "5. Wrong build installed (soft-float on hard-float firmware) gets replaced"
printf 'junk /lib/ld-linux.so.3 junk' >"$T/us/koreader/luajit"
upd check; check "check flags the wrong build" out_has "WRONG BUILD"
upd update
check "reinstalled" out_has "wrong build for this Kindle"
check "hard-float again" grep -q "ld-linux-armhf" "$T/us/koreader/luajit"

echo "6. Version ordering"
printf 'v1.2.0-45-gabcdef12\n' >"$T/us/koreader/khome-version"
: >"$T/curl-log"; upd update
check "a build newer than the release is not downgraded" sh -c "grep -q 'up to date' '$T/out' && ! grep -q 'releases/download/.*zip' '$T/curl-log'"
upd update --force
check "--force reinstalls the release" [ "$(ver)" = "$TAG" ]
for pair in "v1.2.0-dev-gabc update" "v1.1.9 update" "v0.9.12 update" "v1.2.0 uptodate" "v1.2.1 uptodate" "v1.10.0 uptodate" "v2.0.0 uptodate" "1.2.0 uptodate"; do
    set -- $pair
    echo "$1" >"$T/us/koreader/khome-version"; upd check --machine
    check "installed $1 vs release $TAG -> $2" grep -qx "state=$2" "$T/out"
done
echo "$TAG" >"$T/us/koreader/khome-version"

echo "7. Only khome releases are ever installed"
setup foreign hf; echo "v2026.07.1" >"$T/tag"
upd update
check "an upstream KOReader tag on the channel is refused" sh -c "[ \$(cat '$T/rc') = 1 ] && grep -q \"isn't a khome release\" '$T/out' && ! grep -q 'releases/download/.*zip' '$T/curl-log'"
check "nothing written" [ ! -d "$T/us/koreader" ]
upd check --machine; check "state=foreign" grep -qx "state=foreign" "$T/out"
setup notkhome hf
w="$BASE/build/plain"; mkdir -p "$w/koreader"; echo x >"$w/koreader/reader.lua"; echo "x ld-linux-armhf x" >"$w/koreader/luajit"
(cd "$w" && rm -f "$ZIPS/plain.zip" && zip -q -r "$ZIPS/plain.zip" koreader)
cp "$ZIPS/khome-kindlehf-$TAG.zip" "$BASE/real.zip"; cp "$ZIPS/plain.zip" "$ZIPS/khome-kindlehf-$TAG.zip"
sed -i "s/\"digest\":\"sha256:[0-9a-f]*\"/\"digest\":\"sha256:$(sha_of "khome-kindlehf-$TAG.zip")\"/" "$T/api.json"
upd update
check "a plain KOReader zip under a khome name is refused" sh -c "[ \$(cat '$T/rc') = 1 ] && grep -q \"isn't a khome package\" '$T/out' && [ ! -d '$T/us/koreader' ]"
w="$BASE/build/stray"; rm -rf "$w"; mkdir -p "$w"; (cd "$w" && unzip -q "$BASE/real.zip" && mkdir -p system && echo x >system/evil.sh && rm -f "$ZIPS/khome-kindlehf-$TAG.zip" && zip -q -r "$ZIPS/khome-kindlehf-$TAG.zip" koreader khome documents extensions system)
sed -i "s/\"digest\":\"sha256:[0-9a-f]*\"/\"digest\":\"sha256:$(sha_of "khome-kindlehf-$TAG.zip")\"/" "$T/api.json"
upd update
check "a package with files outside khome's folders is refused" sh -c "[ \$(cat '$T/rc') = 1 ] && grep -q \"where they don't belong\" '$T/out' && [ ! -e '$T/us/system' ] && [ ! -d '$T/us/koreader' ]"
cp "$BASE/real.zip" "$ZIPS/khome-kindlehf-$TAG.zip"

echo "8. Damaged or unverifiable downloads change nothing"
setup badsum hf 0000000000000000000000000000000000000000000000000000000000000000
upd update
check "checksum mismatch: fails" [ "$(rc)" = 1 ]
check "explains" out_has "checksum mismatch"
check "nothing written" [ ! -d "$T/us/koreader" ]
check "bad download removed" sh -c "! ls '$T/us/khome/download/'*.part >/dev/null 2>&1"
setup nosum pw2; echo nosums >"$T/net"
upd update
check "no published checksum at all: refused, nothing downloaded" sh -c "[ \$(cat '$T/rc') = 1 ] && grep -q \"can't be verified\" '$T/out' && ! grep -q 'releases/download/.*zip' '$T/curl-log' && [ ! -d '$T/us/koreader' ]"

echo "9. Interrupted download carries on where it stopped"
setup resume hf; echo cut >"$T/net"
upd update
check "first try stops" sh -c "[ \$(cat '$T/rc') = 1 ] && grep -q 'carries on where it left off' '$T/out'"
check "partial file kept" [ -s "$T/us/khome/download/khome-kindlehf-$TAG.zip.part" ]
upd update
check "second try resumes instead of starting over" grep -q "resumed at 4000" "$T/curl-log"
check "and the result verifies and installs" sh -c "grep -q 'Checksum OK' '$T/out' && [ \"\$(head -n1 '$T/us/koreader/khome-version')\" = '$TAG' ]"

echo "10. Offline"
setup offline hf; echo offline >"$T/net"
upd update; check "update fails with a Wi-Fi hint" sh -c "[ \$(cat '$T/rc') = 1 ] && grep -q 'Turn Wi-Fi on' '$T/out'"
upd ensure; check "ensure without khome fails too" [ "$(rc)" = 1 ]
mkdir -p "$T/us/koreader"; echo "$TAG" >"$T/us/koreader/khome-version"; echo "x ld-linux-armhf.so.3 x" >"$T/us/koreader/luajit"
upd ensure; check "ensure with a working khome is fine offline" sh -c "[ \$(cat '$T/rc') = 0 ] && grep -q 'is ready' '$T/out'"
upd check; check "check says it couldn't reach the server" out_has "couldn't reach the update server"
upd check --machine; check "state=offline" grep -qx "state=offline" "$T/out"

echo "11. GitHub API rate-limited: falls back to the release redirect and sha256sums.txt"
setup ratelimit hf; echo ratelimit >"$T/net"
upd update
check "installed, verified" sh -c "[ \"\$(head -n1 '$T/us/koreader/khome-version')\" = '$TAG' ] && grep -q 'Checksum OK' '$T/out'"

echo "12. Build selection"
setup pw2 pw2; upd check; check "i.MX6 soft-float -> kindlepw2" out_has "needs: kindlepw2"
setup old old; upd check; check "older board -> kindle" out_has "needs: kindle$"
setup pw2i pw2; upd update
check "kindlepw2 zip installed (checksum from sha256sums.txt)" sh -c "grep -q 'khome-kindlepw2-$TAG.zip' '$T/curl-log' && [ \"\$(head -n1 '$T/us/koreader/khome-version')\" = '$TAG' ] && grep -q 'Checksum OK' '$T/out'"

echo "13. An existing plain KOReader is replaced by khome, keeping its settings"
setup plainko hf; mkdir -p "$T/us/koreader"; echo "v2026.07.1" >"$T/us/koreader/git-rev"
echo "x ld-linux-armhf.so.3 x" >"$T/us/koreader/luajit"; echo 'return { mine = true }' >"$T/us/koreader/settings.reader.lua"
upd check; check "not counted as khome" out_has "Installed khome: none"
upd ensure
check "khome installed over it, settings kept" sh -c "[ \"\$(head -n1 '$T/us/koreader/khome-version')\" = '$TAG' ] && grep -q mine '$T/us/koreader/settings.reader.lua'"

echo "14. Refuses while khome is running, or without space"
setup running hf; touch "$T/running"; upd update
check "refuses while running" sh -c "[ \$(cat '$T/rc') = 1 ] && grep -q 'khome is running' '$T/out'"
setup nospace hf; echo 50000 >"$T/df"; upd update
check "refuses without space" sh -c "[ \$(cat '$T/rc') = 1 ] && grep -q 'Not enough free space' '$T/out'"

echo
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
