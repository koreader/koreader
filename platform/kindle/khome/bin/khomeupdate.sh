#!/bin/sh
# khome: check versions and install/update khome.
#
# A khome release is the whole thing in one zip: the reading engine (this KOReader
# fork), khome's interface, its plugins and these scripts. This is the only updater:
# upstream KOReader builds are never looked at.
#
#   khomeupdate.sh check             show firmware, the build this Kindle needs, the
#                                    installed version and the latest release
#   khomeupdate.sh check --machine   the same as key=value lines, for khome's Updates screen
#   khomeupdate.sh update            install the latest release if it's newer, missing,
#                                    or the wrong build for this Kindle
#   khomeupdate.sh update --force    reinstall the latest release even if up to date
#   khomeupdate.sh ensure            for Install: make sure a working build is present
#                                    (downloads it if needed; offline is fine if one is there)
#
# Downloads resume where they stopped, and nothing is unpacked until the sha256 checksum
# published with the release matches. Updates are unpacked over the existing folders,
# so settings, history, fonts and add-ons stay; files the new version no longer ships
# are removed.

# Paths and URLs can be overridden for testing off-device.
US="${KHOME_US:-/mnt/us}"
VAR_TMP="${KHOME_VAR_TMP:-/var/tmp}"
LIB_DIR="${KHOME_LIB_DIR:-/lib}"
CPUINFO="${KHOME_CPUINFO:-/proc/cpuinfo}"
PRETTYVERSION="${KHOME_PRETTYVERSION:-/etc/prettyversion.txt}"
# Where khome publishes its Kindle builds, and how its release zips are named
# (<prefix>-<build>-<tag>.zip). Both are set in khome.cfg by the build.
RELEASE_REPO="OWNER/khome"
ASSET_PREFIX="khome"
# release.cfg comes with each release (the build writes it); khome.cfg is the user's.
for cfg in "$US/khome/release.cfg" "$US/khome/khome.cfg"; do
    # shellcheck source=/dev/null
    [ -f "$cfg" ] && . "$cfg"
done
API_URL="${KHOME_API_URL:-https://api.github.com/repos/$RELEASE_REPO/releases/latest}"
LATEST_PAGE="${KHOME_LATEST_PAGE:-https://github.com/$RELEASE_REPO/releases/latest}"
DL_BASE="${KHOME_DL_BASE:-https://github.com/$RELEASE_REPO/releases/download}"

KOREADER_DIR="$US/koreader"
DL_DIR="$US/khome/download"
LOG="$US/khome/khome.log"
LOCK="$VAR_TMP/khome.updating"
NEED_KB=200000 # download (~40 MB) + unpacked copy, with margin
KEEP_JSON=0

log() {
    [ -d "$US/khome" ] && echo "$(date '+%Y-%m-%d %H:%M:%S') [update] $*" >>"$LOG"
}
say() {
    echo "$*"
    log "$*"
}
fail() {
    echo "ERROR: $*"
    log "ERROR: $*"
    exit 1
}

# --- what this Kindle needs, and what's installed ------------------------------

# Same rules KOReader uses for its own updates (Kindle:otaModel):
# hard-float firmware (5.16.3+) -> kindlehf; i.MX6/7 or MT8110 boards -> kindlepw2; else kindle.
device_flavor() {
    if [ -e "$LIB_DIR/ld-linux-armhf.so.3" ]; then
        echo kindlehf
        return
    fi
    hw="$(sed -n 's/^Hardware[[:space:]]*:[[:space:]]*//p' "$CPUINFO" 2>/dev/null | head -n 1)"
    case "$hw" in
        *"i.MX 6"* | *"i.MX6"* | *"i.MX 7"* | *"i.MX7"* | *MT8110*) echo kindlepw2 ;;
        *) echo kindle ;;
    esac
}

firmware_version() {
    v="$(sed -n 's/^Kindle \([0-9][0-9.]*\).*/\1/p' "$PRETTYVERSION" 2>/dev/null | head -n 1)"
    echo "${v:-unknown}"
}

# The installed khome version, like v1.2.0 (or v1.2.0-5-gabc123 for a build made
# between releases). Empty when there is no khome build (nothing, or plain KOReader).
installed_version() {
    [ -f "$KOREADER_DIR/khome-version" ] || return 0
    v="$(head -n 1 "$KOREADER_DIR/khome-version" | tr -d ' \r')"
    [ -n "$v" ] && echo "v${v#v}"
}

# The reading engine underneath (the KOReader version this khome was built from).
engine_version() {
    [ -f "$KOREADER_DIR/git-rev" ] && head -n 1 "$KOREADER_DIR/git-rev"
}

# hf / sf / none: which float ABI the installed KOReader was built for.
installed_abi() {
    [ -f "$KOREADER_DIR/luajit" ] || {
        echo none
        return
    }
    if grep -q "ld-linux-armhf" "$KOREADER_DIR/luajit"; then echo hf; else echo sf; fi
}

needed_abi() {
    [ "$1" = kindlehf ] && echo hf || echo sf
}

# --- version comparison: vMAJOR.MINOR.PATCH ------------------------------------------

num() {
    case "$1" in '' | *[!0-9]*) echo 0 ;; *)
        n="$(echo "$1" | sed 's/^0*//')"
        echo "${n:-0}"
        ;;
    esac
}

# "v1.2.3" -> "1 2 3 0"; "v1.2.3-5-gabc" (5 commits after 1.2.3) -> "1 2 3 5";
# "v1.2.3-dev-gabc" (a build made before 1.2.3 was released) -> "1 2 3 -1".
ver_key() {
    v="${1#v}"
    core="${v%%-*}"
    case "$v" in *-*) rest="${v#*-}" ;; *) rest="" ;; esac
    maj="${core%%.*}"
    case "$core" in *.*) r="${core#*.}" ;; *) r="" ;; esac
    min="${r%%.*}"
    case "$r" in *.*) pat="${r#*.}" ;; *) pat="" ;; esac
    pat="${pat%%.*}"
    case "$rest" in
        '') extra=0 ;;
        dev*) extra=-1 ;;
        *) extra="$(num "${rest%%-*}")" ;;
    esac
    echo "$(num "$maj") $(num "$min") $(num "$pat") $extra"
}

# Prints 1 if $1 is newer than $2, -1 if older, 0 if the same.
ver_cmp() {
    # shellcheck disable=SC2046
    set -- $(ver_key "$1") $(ver_key "$2")
    for pair in "$1 $5" "$2 $6" "$3 $7" "$4 $8"; do
        # shellcheck disable=SC2086
        set -- $pair
        if [ "$1" -gt "$2" ]; then
            echo 1
            return
        fi
        if [ "$1" -lt "$2" ]; then
            echo -1
            return
        fi
    done
    echo 0
}

# Release tags look like v1.2.3. Anything else (an upstream KOReader tag such as
# v2026.07, a typo) is not a khome release and is never installed.
is_release_tag() {
    echo "$1" | grep -Eq '^v[0-9]{1,3}\.[0-9]+\.[0-9]+$'
}

# --- network ------------------------------------------------------------------

fetch() { # url outfile
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 20 --retry 2 -o "$2" "$1"
    else
        wget -q -O "$2" "$1"
    fi
}

# Like fetch, but carries on from a partial file left by an interrupted download.
fetch_resume() { # url outfile
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 20 --retry 2 -C - -o "$2" "$1"
        rc=$?
        # 33/36: the server can't resume, or the partial file is no good: start over.
        if [ "$rc" = 33 ] || [ "$rc" = 36 ]; then
            rm -f "$2"
            curl -fsSL --connect-timeout 20 --retry 2 -o "$2" "$1"
            rc=$?
        fi
        return "$rc"
    fi
    wget -q -c -O "$2" "$1"
}

# Latest GitHub release of a project. Sets REL_TAG and REL_SHA256 (may be empty).
# Returns 1 if offline. The asset name may contain %TAG%.
release_info() { # api_url latest_page_url asset_name
    REL_TAG=""
    REL_SHA256=""
    json="$VAR_TMP/khome-release.json"
    rm -f "$json"
    if fetch "$1" "$json" 2>/dev/null; then
        REL_TAG="$(tr ',' '\n' <"$json" | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -n 1)"
    fi
    # Fallback if the API is rate limited: the /releases/latest redirect names the tag.
    if [ -z "$REL_TAG" ] && command -v curl >/dev/null 2>&1; then
        REL_TAG="$(curl -fsSI --connect-timeout 20 "$2" 2>/dev/null |
            tr -d '\r' | sed -n 's/^[Ll]ocation:.*\/tag\/\([^/[:space:]]*\).*/\1/p' | head -n 1)"
    fi
    [ -n "$REL_TAG" ] || return 1
    if [ -f "$json" ]; then
        # The asset's checksum, matched to the asset by name (field order doesn't matter).
        asset="$(echo "$3" | sed "s/%TAG%/$REL_TAG/")"
        REL_SHA256="$(tr ',' '\n' <"$json" | awk -v f="\"$asset\"" '
            /"url": *"https:\/\/api\.github\.com\/repos\/[^"]*\/releases\/assets\// {
                if (found) { print d; printed = 1; exit }
                found = 0; d = ""
            }
            /"name": *"/ { if (index($0, f)) found = 1 }
            /"digest": *"sha256:/ { d = $0 }
            END { if (found && !printed) print d }' |
            sed -n 's/.*sha256:\([0-9a-f]\{64\}\).*/\1/p')"
    fi
    # Fallback: the sha256sums.txt file published next to the zips.
    if [ -z "$REL_SHA256" ]; then
        sums="$VAR_TMP/khome-sha256sums.txt"
        rm -f "$sums"
        if fetch "$DL_BASE/$REL_TAG/sha256sums.txt" "$sums" 2>/dev/null; then
            asset="$(echo "$3" | sed "s/%TAG%/$REL_TAG/")"
            REL_SHA256="$(awk -v f="$asset" '{ n = $2; sub(/^\*/, "", n); if (n == f) print $1 }' "$sums" |
                grep -E '^[0-9a-f]{64}$' | head -n 1)"
        fi
        rm -f "$sums"
    fi
    # The Updates screen reads the release notes from this file.
    [ "$KEEP_JSON" = 1 ] || rm -f "$json"
    return 0
}

# Sets LATEST_TAG and LATEST_SHA256 for this Kindle's khome build. Returns 1 if offline,
# 2 if what the release channel offers isn't a khome release.
get_latest() { # flavor
    release_info "$API_URL" "$LATEST_PAGE" "$ASSET_PREFIX-$1-%TAG%.zip" || return 1
    LATEST_TAG="$REL_TAG"
    LATEST_SHA256="$REL_SHA256"
    is_release_tag "$LATEST_TAG" || return 2
    return 0
}

# Returns 1 (after deleting the file) unless the download matches the published checksum.
verify_sha() { # file expected_sha256
    if [ -z "$2" ]; then
        log "No published checksum for $1."
        return 1
    fi
    command -v sha256sum >/dev/null 2>&1 || {
        log "sha256sum is missing on this Kindle."
        return 1
    }
    got="$(sha256sum "$1" | awk '{print $1}')"
    if [ "$got" != "$2" ]; then
        rm -f "$1"
        return 1
    fi
    say "Checksum OK."
    return 0
}

free_kb() {
    df -k "$US" 2>/dev/null | tail -n 1 | awk '{print $(NF-2)}'
}

# --- commands -----------------------------------------------------------------

# Works out where this Kindle stands. Sets FLAVOR, HAVE, STATE (and LATEST_TAG,
# LATEST_SHA256 when online). STATE is one of:
#   missing    no khome build installed       wrongbuild  build doesn't fit this Kindle
#   update     a newer release exists         uptodate    nothing to do
#   offline    couldn't ask                   foreign     the channel offers something
#                                                         that isn't a khome release
survey() {
    FLAVOR="$(device_flavor)"
    HAVE="$(installed_version)"
    LATEST_TAG=""
    LATEST_SHA256=""
    local_state=ok
    if [ -z "$HAVE" ]; then
        local_state=missing
    elif [ "$(installed_abi)" != "$(needed_abi "$FLAVOR")" ]; then
        local_state=wrongbuild
    fi
    get_latest "$FLAVOR"
    case "$?" in
        1)
            STATE=offline
            return
            ;;
        2)
            STATE=foreign
            return
            ;;
    esac
    if [ "$local_state" != ok ]; then
        STATE="$local_state"
    elif [ "$(ver_cmp "$LATEST_TAG" "$HAVE")" = 1 ]; then
        STATE=update
    else
        STATE=uptodate
    fi
}

do_check() {
    if [ "$1" = --machine ]; then
        KEEP_JSON=1
        survey
        echo "flavor=$FLAVOR"
        echo "installed=$HAVE"
        echo "engine=$(engine_version)"
        echo "firmware=$(firmware_version)"
        echo "latest=$LATEST_TAG"
        echo "state=$STATE"
        echo "notes=$VAR_TMP/khome-release.json"
        return 0
    fi
    survey
    echo "Kindle software: $(firmware_version)"
    echo "khome build this Kindle needs: $FLAVOR"
    case "$HAVE" in
        '') echo "Installed khome: none" ;;
        *)
            if [ "$(installed_abi)" != "$(needed_abi "$FLAVOR")" ]; then
                echo "Installed khome: $HAVE (WRONG BUILD for this Kindle)"
            else
                echo "Installed khome: $HAVE"
            fi
            ;;
    esac
    case "$STATE" in
        offline)
            echo "Latest khome: couldn't reach the update server (is Wi-Fi on?)"
            return 0
            ;;
        foreign)
            echo "Latest khome: the update server offers '$LATEST_TAG', which isn't a khome release."
            return 0
            ;;
    esac
    echo "Latest khome: $LATEST_TAG"
    case "$STATE" in
        missing | wrongbuild) echo "-> Open 'khome - Update' to install the right build." ;;
        update) echo "-> Update available. Open 'khome - Update'." ;;
        *) echo "-> Up to date." ;;
    esac
}

do_update() { # [--force]
    force=0
    for a in "$@"; do
        [ "$a" = --force ] && force=1
    done

    if pidof reader.lua >/dev/null 2>&1; then
        fail "khome is running. Use Settings > Updates in khome instead."
    fi

    survey
    case "$STATE" in
        offline) fail "Couldn't reach the update server. Turn Wi-Fi on (and airplane mode off) and try again." ;;
        foreign) fail "The update server offers '$LATEST_TAG', which isn't a khome release. Nothing was changed." ;;
        missing) reason="khome isn't installed" ;;
        wrongbuild) reason="the installed khome is the wrong build for this Kindle" ;;
        update) reason="$LATEST_TAG is newer than $HAVE" ;;
        *)
            if [ "$force" = 1 ]; then
                reason="reinstall requested"
            else
                say "khome $HAVE is up to date (latest release: $LATEST_TAG)."
                return 0
            fi
            ;;
    esac
    say "Installing khome $LATEST_TAG ($FLAVOR): $reason."

    avail="$(free_kb)"
    case "$avail" in '' | *[!0-9]*) avail="" ;; esac
    if [ -n "$avail" ] && [ "$avail" -lt "$NEED_KB" ]; then
        fail "Not enough free space: need about $((NEED_KB / 1000)) MB, have $((avail / 1000)) MB."
    fi
    if [ -z "$LATEST_SHA256" ]; then
        fail "This release has no published checksum, so the download can't be verified. Nothing was changed; try again later."
    fi

    touch "$LOCK"
    trap 'rm -f "$LOCK"; lipc-set-prop com.lab126.powerd preventScreenSaver 0 >/dev/null 2>&1' EXIT
    # Don't let the Kindle fall asleep (and drop Wi-Fi) mid-download.
    lipc-set-prop com.lab126.powerd preventScreenSaver 1 >/dev/null 2>&1

    asset="$ASSET_PREFIX-$FLAVOR-$LATEST_TAG.zip"
    zip="$DL_DIR/$asset"
    mkdir -p "$DL_DIR"
    # Partial downloads of other versions are of no use.
    for old in "$DL_DIR"/*.part; do
        [ -e "$old" ] || continue
        [ "$old" = "$zip.part" ] || rm -f "$old"
    done
    if [ -s "$zip.part" ]; then
        say "Carrying on with the download of $asset..."
    else
        say "Downloading $asset (about 40 MB)..."
    fi
    fetch_resume "$DL_BASE/$LATEST_TAG/$asset" "$zip.part" ||
        fail "The download stopped. Check Wi-Fi and try again: it carries on where it left off."

    verify_sha "$zip.part" "$LATEST_SHA256" ||
        fail "The download is damaged (checksum mismatch). Nothing was changed; try again."
    mv -f "$zip.part" "$zip"

    listing="$VAR_TMP/khome-zip.list"
    unzip -l "$zip" >"$listing" 2>/dev/null
    if ! grep -q " koreader/reader.lua$" "$listing" || ! grep -q " koreader/khome-version$" "$listing"; then
        rm -f "$zip" "$listing"
        fail "That download isn't a khome package. Nothing was changed."
    fi
    # Everything in a khome package lives in these folders; anything else is refused.
    names="$VAR_TMP/khome-zip.names"
    awk 'NF >= 4 && $2 ~ /^[0-9][0-9-]*$/ { n = $4; for (i = 5; i <= NF; i++) n = n " " $i; print n }' "$listing" >"$names"
    if grep -q -v -E '^(koreader|khome|documents|extensions)/' "$names" || grep -q -F '..' "$names"; then
        rm -f "$zip" "$listing" "$names"
        fail "That download has files where they don't belong. Nothing was changed."
    fi
    rm -f "$listing" "$names"

    old_index="$VAR_TMP/khome-old-package.index"
    rm -f "$old_index"
    [ -f "$KOREADER_DIR/ota/package.index" ] && cp -f "$KOREADER_DIR/ota/package.index" "$old_index"

    say "Unpacking..."
    if ! unzip -q -o "$zip" -d "$US"; then
        sync
        fail "Unpacking failed; khome may be half-updated. Free some space and run the update again."
    fi

    # Remove files the old version shipped but the new one doesn't.
    if [ -f "$old_index" ] && [ -f "$KOREADER_DIR/ota/package.index" ]; then
        grep -xvFf "$KOREADER_DIR/ota/package.index" "$old_index" |
            grep -E '^(koreader/|extensions/koreader/|extensions/khome/|khome/|documents/khome)' |
            while IFS= read -r f; do
                case "$f" in '' | *..* | khome/khome.cfg | khome/khome.log) continue ;; esac
                rm -f "${US:?}/${f:?}"
            done
        log "Removed files that the new version no longer ships."
    fi
    # The user's own settings file is never shipped; make one on first install.
    if [ ! -f "$US/khome/khome.cfg" ] && [ -f "$US/khome/khome.cfg.sample" ]; then
        cp "$US/khome/khome.cfg.sample" "$US/khome/khome.cfg"
    fi
    rm -f "$old_index" "$zip"
    rmdir "$DL_DIR" 2>/dev/null
    sync

    now="$(installed_version)"
    if [ "$now" != "$LATEST_TAG" ]; then
        say "Warning: expected $LATEST_TAG but the folder now says ${now:-nothing}."
    fi
    say "khome ${HAVE:-(none)} -> ${now:-?} done."
    return 0
}

# For Install: a working build for this Kindle must be present. One that is already
# there is left as it is (updates are offered from khome's Updates screen).
do_ensure() {
    have="$(installed_version)"
    if [ -n "$have" ] && [ "$(installed_abi)" = "$(needed_abi "$(device_flavor)")" ]; then
        say "khome $have is ready."
        return 0
    fi
    do_update
}

case "$1" in
    check)
        shift
        do_check "$@"
        ;;
    update)
        shift
        do_update "$@"
        ;;
    ensure) do_ensure ;;
    *)
        echo "Usage: $0 check [--machine]|update [--force]|ensure"
        exit 2
        ;;
esac
