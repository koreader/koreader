#!/bin/sh
# khome: check versions and install/update khome (this KOReader fork).
#
#   khomeupdate.sh check           show firmware, the khome build this Kindle needs,
#                               the installed version and the latest stable release
#   khomeupdate.sh update          install the latest khome release if it's newer,
#                               missing, or the wrong build for this Kindle
#   khomeupdate.sh update --force  reinstall the latest stable even if up to date
#   khomeupdate.sh ensure          for Install: make sure a working khome build is present
#                               (downloads it if needed; offline is OK if one is installed)
#
# Updates are unpacked over the existing koreader/ runtime folder, the same way KOReader's
# own Kindle updater does it, so settings, history, fonts, plugins and patches stay.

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
CFG_FILE="$US/khome/khome.cfg"
# shellcheck source=/dev/null
[ -f "$CFG_FILE" ] && . "$CFG_FILE"
API_URL="${KHOME_API_URL:-https://api.github.com/repos/$RELEASE_REPO/releases/latest}"
LATEST_PAGE="${KHOME_LATEST_PAGE:-https://github.com/$RELEASE_REPO/releases/latest}"
DL_BASE="${KHOME_DL_BASE:-https://github.com/$RELEASE_REPO/releases/download}"

KOREADER_DIR="$US/koreader"
DL_DIR="$US/khome/download"
LOG="$US/khome/khome.log"
LOCK="$VAR_TMP/khome.updating"
NEED_KB=200000 # download (~40 MB) + unpacked copy, with margin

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

installed_version() {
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

# --- version comparison (mirrors KOReader's Version:getNormalizedVersion) ------

num() {
    n="$(echo "$1" | sed 's/^0*//')"
    echo "${n:-0}"
}

# "v2026.07.1-45-gabc_2026-08-01" -> "2026 7 1 45" (year, month, point, commits since tag)
ver_key() {
    f="$(echo "$1" | sed -n 's/^v\([0-9]\{4\}\)\.\([0-9]\{2\}\)\.\{0,1\}\([0-9]\{0,2\}\)-\{0,1\}\([0-9]*\).*/\1:\2:\3:\4/p')"
    old_ifs="$IFS"
    IFS=:
    # shellcheck disable=SC2086
    set -- ${f:-0:0:0:0}
    IFS="$old_ifs"
    echo "$(num "$1") $(num "$2") $(num "$3") $(num "$4")"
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

# --- network ------------------------------------------------------------------

fetch() { # url outfile
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 20 --retry 2 -o "$2" "$1"
    else
        wget -q -O "$2" "$1"
    fi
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
    rm -f "$json"
    return 0
}

# Sets LATEST_TAG and LATEST_SHA256 for this Kindle's khome build. Returns 1 if offline.
get_latest() { # flavor
    release_info "$API_URL" "$LATEST_PAGE" "$ASSET_PREFIX-$1-%TAG%.zip" || return 1
    LATEST_TAG="$REL_TAG"
    LATEST_SHA256="$REL_SHA256"
    return 0
}

# Returns 1 (after deleting the file) if a published checksum doesn't match.
verify_sha() { # file expected_sha256
    if [ -n "$2" ] && command -v sha256sum >/dev/null 2>&1; then
        got="$(sha256sum "$1" | awk '{print $1}')"
        if [ "$got" != "$2" ]; then
            rm -f "$1"
            return 1
        fi
        say "Checksum OK."
    else
        log "No checksum available for $1; relying on the zip check."
    fi
    return 0
}

free_kb() {
    df -k "$US" 2>/dev/null | tail -n 1 | awk '{print $(NF-2)}'
}

# --- commands -----------------------------------------------------------------

do_check() {
    flavor="$(device_flavor)"
    have="$(installed_version)"
    abi="$(installed_abi)"
    echo "Kindle firmware: $(firmware_version)"
    echo "khome build this Kindle needs: $flavor"
    if [ -z "$have" ]; then
        echo "Installed khome: none"
    elif [ "$abi" != "$(needed_abi "$flavor")" ]; then
        echo "Installed khome: $have (WRONG BUILD for this Kindle)"
    else
        echo "Installed khome: $have"
    fi
    if ! get_latest "$flavor"; then
        echo "Latest khome: couldn't reach GitHub (turn Wi-Fi on?)"
        return 0
    fi
    echo "Latest khome: $LATEST_TAG"
    if [ -z "$have" ] || [ "$abi" != "$(needed_abi "$flavor")" ]; then
        echo "-> Run 'khome - Update' to install the right build."
    elif [ "$(ver_cmp "$LATEST_TAG" "$have")" = 1 ]; then
        echo "-> Update available. Run 'khome - Update'."
    else
        echo "-> Up to date."
    fi
}

do_update() { # [--force] [--quiet-offline]
    force=0
    quiet_offline=0
    for a in "$@"; do
        [ "$a" = --force ] && force=1
        [ "$a" = --quiet-offline ] && quiet_offline=1
    done

    if pidof reader.lua >/dev/null 2>&1; then
        fail "khome is running. Use Recovery or the Library item 'khome - Update' instead."
    fi

    flavor="$(device_flavor)"
    have="$(installed_version)"
    abi="$(installed_abi)"
    want_abi="$(needed_abi "$flavor")"

    if ! get_latest "$flavor"; then
        if [ "$quiet_offline" = 1 ]; then
            say "Couldn't check for khome updates (offline); keeping ${have:-the current version}."
            return 0
        fi
        fail "Couldn't reach GitHub. Turn Wi-Fi on (and airplane mode off) and try again."
    fi

    if [ -z "$have" ]; then
        reason="khome isn't installed"
    elif [ "$abi" != "$want_abi" ]; then
        reason="the installed khome is the wrong build for this Kindle"
    elif [ "$(ver_cmp "$LATEST_TAG" "$have")" = 1 ]; then
        reason="$LATEST_TAG is newer than $have"
    elif [ "$force" = 1 ]; then
        reason="reinstall requested"
    else
        say "khome $have is up to date (latest release: $LATEST_TAG)."
        return 0
    fi
    say "Installing khome $LATEST_TAG ($flavor): $reason."

    avail="$(free_kb)"
    case "$avail" in '' | *[!0-9]*) avail="" ;; esac
    if [ -n "$avail" ] && [ "$avail" -lt "$NEED_KB" ]; then
        fail "Not enough free space: need about $((NEED_KB / 1000)) MB, have $((avail / 1000)) MB."
    fi

    touch "$LOCK"
    trap 'rm -f "$LOCK"; lipc-set-prop com.lab126.powerd preventScreenSaver 0 >/dev/null 2>&1' EXIT
    # Don't let the Kindle fall asleep (and drop Wi-Fi) mid-download.
    lipc-set-prop com.lab126.powerd preventScreenSaver 1 >/dev/null 2>&1

    asset="$ASSET_PREFIX-$flavor-$LATEST_TAG.zip"
    zip="$DL_DIR/$asset"
    mkdir -p "$DL_DIR"
    rm -f "$zip.part"
    say "Downloading $asset (about 40 MB)..."
    fetch "$DL_BASE/$LATEST_TAG/$asset" "$zip.part" || {
        rm -f "$zip.part"
        fail "Download failed. Check Wi-Fi and try again."
    }

    verify_sha "$zip.part" "$LATEST_SHA256" ||
        fail "Download is corrupt (checksum mismatch). Nothing was changed; try again."
    mv -f "$zip.part" "$zip"

    if ! unzip -l "$zip" 2>/dev/null | grep -q " koreader/reader.lua$"; then
        rm -f "$zip"
        fail "That download isn't a khome package. Nothing was changed."
    fi

    old_index="$VAR_TMP/khome-old-package.index"
    rm -f "$old_index"
    [ -f "$KOREADER_DIR/ota/package.index" ] && cp -f "$KOREADER_DIR/ota/package.index" "$old_index"

    say "Unpacking..."
    if ! unzip -q -o "$zip" -d "$US"; then
        sync
        fail "Unpacking failed; khome may be half-updated. Free some space and run Update again."
    fi

    # Remove files the old version shipped but the new one doesn't (like KOReader's own updater).
    if [ -f "$old_index" ] && [ -f "$KOREADER_DIR/ota/package.index" ]; then
        grep -xvFf "$KOREADER_DIR/ota/package.index" "$old_index" |
            grep -E '^(koreader|extensions/koreader)/' |
            while IFS= read -r f; do
                case "$f" in *..*) continue ;; esac
                rm -f "$US/$f"
            done
        log "Removed files that the new version no longer ships."
    fi
    rm -f "$old_index" "$zip"
    rmdir "$DL_DIR" 2>/dev/null
    sync

    now="$(installed_version)"
    if [ "$now" != "$LATEST_TAG" ]; then
        say "Warning: expected $LATEST_TAG but the folder now says ${now:-nothing}."
    fi
    say "khome ${have:-(none)} -> ${now:-?} done."
    return 0
}

do_ensure() {
    flavor="$(device_flavor)"
    if [ -z "$(installed_version)" ] || [ "$(installed_abi)" != "$(needed_abi "$flavor")" ]; then
        do_update
    else
        do_update --quiet-offline
    fi
}

case "$1" in
    check) do_check ;;
    update)
        shift
        do_update "$@"
        ;;
    ensure) do_ensure ;;
    *)
        echo "Usage: $0 check|update [--force]|ensure"
        exit 2
        ;;
esac
