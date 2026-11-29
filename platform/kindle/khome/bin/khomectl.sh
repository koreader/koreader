#!/bin/sh
# khome control script. Run by the Library items ("khome - Install" ...), by KUAL on
# older jailbreaks, and by Recovery.
#
#   khomectl.sh install [--no-restart]  check this Kindle, add the boot job, restart into khome
#   khomectl.sh uninstall               remove the boot job: the Kindle is stock again
#                                       (books, settings and the khome files stay)
#   khomectl.sh start                   switch from the Kindle's interface to khome now
#   khomectl.sh on|off                  turn starting khome at boot on or off
#   khomectl.sh recovery                open Recovery at the next start
#   khomectl.sh ota block|allow|status  block or allow Amazon's own software updates
#   khomectl.sh update [--force]        install the latest khome release (see khomeupdate.sh)
#   khomectl.sh check                   show firmware and khome versions
#   khomectl.sh status                  show what is installed and the last log lines
#
# Install is safe to run again at any time: every step checks before it changes
# anything, so an interrupted install is finished by running it once more.

HERE="$(cd "$(dirname "$0")" 2>/dev/null && pwd)"
if [ ! -f "$HERE/khomelib.sh" ]; then
    echo "ERROR: khome's files are incomplete. Copy the khome folder to the Kindle again."
    exit 1
fi
# shellcheck source=platform/kindle/khome/bin/khomelib.sh
. "$HERE/khomelib.sh"
kh_load_cfg
LOG_TAG=ctl

# The installed files, wherever this copy of the script runs from (Recovery runs a
# copy on tmpfs).
BIN="$KHOME_DIR/bin"
CONF_SRC="$KHOME_DIR/khome.conf"
CONF_DST="$ETC_UPSTART/khome.conf"
KOUPDATE="$BIN/khomeupdate.sh"
PRETTYVERSION="${KHOME_PRETTYVERSION:-/etc/prettyversion.txt}"
NEED_FREE_KB=20000 # room for settings, covers and logs

fail() {
    echo ""
    echo "STOPPED: $*"
    echo "Nothing was left half-done; you can run this again."
    log "ERROR: $*"
    exit 1
}

STEP=0
STEPS=6
step() {
    STEP=$((STEP + 1))
    echo "[$STEP/$STEPS] $*"
}

need_root() {
    [ "$(id -u)" = 0 ] || fail "This needs a jailbroken Kindle. Run it from the Library (or KUAL), not from a computer."
}

is_installed() {
    [ -f "$CONF_DST" ]
}

rootfs_rw() {
    mntroot rw >/dev/null 2>&1 || fail "The Kindle wouldn't let its system files be changed (mntroot rw failed)."
}

rootfs_ro() {
    sync
    mntroot ro >/dev/null 2>&1
}

do_install() {
    restart=1
    [ "$1" = --no-restart ] && restart=0

    echo "Installing khome"
    echo ""
    step "Checking this Kindle..."
    need_root
    [ -d "$ETC_UPSTART" ] || fail "This Kindle's software is too old for khome (firmware 5.x is needed)."
    if is_rootless; then
        fail "This Kindle's system is locked ('rootless'), so khome can't start at boot here. You can still open khome from the Library."
    fi
    fw="$(sed -n 's/^Kindle \([0-9][0-9.]*\).*/\1/p' "$PRETTYVERSION" 2>/dev/null | head -n 1)"
    echo "      Kindle software ${fw:-(unknown version)}: OK"

    step "Checking khome's files..."
    for f in "$CONF_SRC" "$BIN/khome.sh" "$BIN/khomelib.sh" "$BIN/khomerecovery.sh" "$KOUPDATE"; do
        [ -f "$f" ] || fail "A khome file is missing (${f#"$US"/}). Copy the khome folder to the Kindle again."
    done
    echo "      OK"

    step "Checking free space..."
    avail="$(df -k "$US" 2>/dev/null | tail -n 1 | awk '{print $(NF-2)}')"
    case "$avail" in '' | *[!0-9]*) avail="" ;; esac
    if [ -n "$avail" ] && [ "$avail" -lt "$NEED_FREE_KB" ]; then
        fail "The Kindle is almost full. Free up about $((NEED_FREE_KB / 1000)) MB (delete a few books) and try again."
    fi
    echo "      OK"

    step "Checking the khome build for this Kindle..."
    "$SH_BIN" "$KOUPDATE" ensure || fail "khome couldn't be set up (see above)."
    [ -f "$KOREADER_SH" ] || fail "khome's reader files are missing. Copy everything from the khome download to the Kindle again."

    step "Adding khome to the Kindle's startup..."
    if cmp -s "$CONF_SRC" "$CONF_DST"; then
        echo "      Already there."
    else
        rootfs_rw
        cp -f "$CONF_SRC" "$CONF_DST"
        chmod 644 "$CONF_DST" 2>/dev/null
        rootfs_ro
        cmp -s "$CONF_SRC" "$CONF_DST" || fail "The startup entry couldn't be written."
        echo "      Done."
    fi
    initctl reload-configuration >/dev/null 2>&1

    step "Finishing..."
    # The settings file is the user's: made once, never replaced.
    if [ ! -f "$KHOME_DIR/khome.cfg" ] && [ -f "$KHOME_DIR/khome.cfg.sample" ]; then
        cp "$KHOME_DIR/khome.cfg.sample" "$KHOME_DIR/khome.cfg"
    fi
    rm -rf "$KILL_SWITCH" "$RECOVERY_FLAG" "$RECOVERY_FLAG2"
    rm -f "$FAILS_FILE" "$STOCK_FLAG"
    log "Installed; khome starts at boot."
    echo "      Done."
    echo ""
    echo "khome is installed."
    echo "If khome ever fails to start, Recovery opens by itself."
    if [ "$restart" = 1 ]; then
        echo ""
        echo "Restarting into khome..."
        sync
        (sleep 3; reboot) >/dev/null 2>&1 &
    else
        echo "khome starts the next time the Kindle restarts."
    fi
}

do_uninstall() {
    need_root
    if is_installed; then
        echo "Removing khome from the Kindle's startup..."
        rootfs_rw
        rm -f "$CONF_DST"
        rootfs_ro
        [ -f "$CONF_DST" ] && fail "The startup entry couldn't be removed."
        initctl reload-configuration >/dev/null 2>&1
    else
        echo "khome wasn't in the Kindle's startup."
    fi
    # Stock means stock: if khome blocked Amazon's software updates, allow them again.
    # (Blocked by Jobman or the jailbreak itself? Then that is theirs to undo.)
    if [ -f "$OTA_MARK" ] && [ "$(ota_state)" = blocked ]; then
        ota_allow
        echo "(khome had blocked them. To keep your jailbreak, block them again with Jobman.)"
    fi
    rm -rf "$STATE_DIR"
    rm -f "$MANUAL_FLAG"
    rm -rf "$KILL_SWITCH" "$RECOVERY_FLAG" "$RECOVERY_FLAG2"
    log "Uninstalled."
    echo ""
    echo "Done. Your Kindle starts the normal way again, and your books are untouched."
    echo "To remove khome completely, delete the khome and koreader folders from a computer."
}

do_start() {
    need_root
    is_installed || fail "khome isn't installed yet. Open 'khome - Install' first."
    [ -f "$KOREADER_SH" ] || fail "khome's reader files are missing. Copy everything from the khome download to the Kindle again."
    if khome_running; then
        echo "khome is already running."
        exit 0
    fi
    touch "$MANUAL_FLAG"
    # -n: don't wait for the job to finish (it runs for as long as khome does).
    if ! out="$(start -n khome 2>&1)"; then
        rm -f "$MANUAL_FLAG"
        fail "khome couldn't be started: $out"
    fi
    log "Started from the Kindle's interface."
    echo "Starting khome..."
}

do_on() {
    rm -rf "$KILL_SWITCH"
    rm -f "$FAILS_FILE"
    log "Starting at boot turned on."
    echo "khome will start when the Kindle starts."
    is_installed || echo "(khome isn't installed yet: open 'khome - Install'.)"
}

do_off() {
    touch "$KILL_SWITCH"
    log "Starting at boot turned off."
    echo "The Kindle will start the normal way. Open 'khome' in the Library to use khome."
}

do_recovery() {
    touch "$RECOVERY_FLAG"
    log "Recovery requested for the next start."
    echo "Recovery will open the next time khome starts."
}

# --- Amazon software updates ---------------------------------------------------------
#
# An Amazon update can remove the jailbreak, and khome with it. Blocking works the way
# Jobman (by KindleTweaks) and the jailbreak's own hotfix do it, with the same names,
# so the three agree with each other: the two updater programs are renamed out of the
# way. Nothing is deleted, and "allow" puts them back.

USR_BIN="${KHOME_USR_BIN:-/usr/bin}"
OTA_MARK="$STATE_DIR/blocked-amazon-updates" # khome did the blocking (so Uninstall undoes it)

ota_chattr() { # +i|-i file...
    flag="$1"
    shift
    for tool in /bin/chattr.e2fsprogs chattr; do
        if command -v "$tool" >/dev/null 2>&1; then
            "$tool" "$flag" "$@" >/dev/null 2>&1
            return 0
        fi
    done
    return 0
}

# blocked | allowed | unknown (this Kindle has neither program under either name)
ota_state() {
    if [ -f "$USR_BIN/otav3" ] || [ -f "$USR_BIN/otaupd" ]; then
        echo allowed
    elif [ -f "$USR_BIN/otav3.bck" ] || [ -f "$USR_BIN/otaupd.bck" ]; then
        echo blocked
    else
        echo unknown
    fi
}

ota_block() {
    need_root
    case "$(ota_state)" in
        blocked)
            echo "Amazon software updates are already blocked."
            return 0
            ;;
        unknown) fail "This Kindle's updater wasn't found, so there is nothing to block." ;;
    esac
    stop otaupd >/dev/null 2>&1
    stop otav3 >/dev/null 2>&1
    rootfs_rw
    for name in otaupd otav3; do
        [ -f "$USR_BIN/$name" ] || continue
        ota_chattr -i "$USR_BIN/$name"
        mv -f "$USR_BIN/$name" "$USR_BIN/$name.bck"
        ota_chattr +i "$USR_BIN/$name.bck"
    done
    rootfs_ro
    [ "$(ota_state)" = blocked ] || fail "Amazon software updates couldn't be blocked."
    mkdir -p "$STATE_DIR" 2>/dev/null
    : >"$OTA_MARK"
    log "Amazon software updates blocked."
    echo "Amazon software updates are blocked."
}

ota_allow() {
    need_root
    case "$(ota_state)" in
        allowed)
            rm -f "$OTA_MARK"
            echo "Amazon software updates are already allowed."
            return 0
            ;;
        unknown) fail "This Kindle's updater wasn't found." ;;
    esac
    rootfs_rw
    for name in otaupd otav3; do
        [ -f "$USR_BIN/$name.bck" ] || continue
        ota_chattr -i "$USR_BIN/$name.bck"
        mv -f "$USR_BIN/$name.bck" "$USR_BIN/$name"
    done
    rootfs_ro
    [ "$(ota_state)" = allowed ] || fail "Amazon software updates couldn't be allowed again."
    rm -f "$OTA_MARK"
    start -n otaupd >/dev/null 2>&1
    start -n otav3 >/dev/null 2>&1
    log "Amazon software updates allowed again."
    echo "Amazon software updates are allowed again."
}

do_ota() {
    case "$1" in
        block) ota_block ;;
        allow) ota_allow ;;
        status | '')
            echo "state=$(ota_state)"
            if [ -f "$OTA_MARK" ]; then echo "by=khome"; else echo "by=other"; fi
            ;;
        *)
            echo "Usage: $0 ota block|allow|status"
            exit 2
            ;;
    esac
}

do_status() {
    if is_installed; then echo "Startup entry: installed"; else echo "Startup entry: not installed"; fi
    if [ -e "$KILL_SWITCH" ]; then echo "Starts at boot: no (KHOME_OFF exists)"; else echo "Starts at boot: yes"; fi
    echo "Failed starts in a row: $(get_fails)"
    echo "USB: $USB_MODE"
    if [ -f "$LOG" ]; then
        echo "Last log lines:"
        tail -n 5 "$LOG"
    fi
}

SH_BIN="${KHOME_SH:-/bin/sh}"

case "$1" in
    install)
        shift
        do_install "$@"
        ;;
    uninstall) do_uninstall ;;
    start) do_start ;;
    on) do_on ;;
    off) do_off ;;
    recovery) do_recovery ;;
    ota)
        shift
        do_ota "$@"
        ;;
    status) do_status ;;
    update)
        shift
        "$SH_BIN" "$KOUPDATE" update "$@"
        ;;
    check) "$SH_BIN" "$KOUPDATE" check ;;
    *)
        echo "Usage: $0 install|uninstall|start|on|off|recovery|ota block|allow|status|update [--force]|check|status"
        exit 2
        ;;
esac
