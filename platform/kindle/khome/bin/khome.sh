#!/bin/sh
# khome supervisor.
#
# Started by /etc/upstart/khome.conf at boot, or on demand by "khomectl.sh start".
# It keeps khome (this KOReader fork) on screen in place of the Kindle's own interface
# and decides what happens whenever khome stops:
#
#   Restart / Power off      -> let the device do that
#   "Kindle screen"          -> start the Kindle's own interface, until the next reboot
#   Connect to computer      -> lend the storage to the computer, then come back
#   open an app              -> step aside while the app runs, then come back
#   crash                    -> start khome again; after MAX_FAILS in a row: Recovery
#
# Ways back that need no computer and no working khome:
#   - MAX_FAILS failed starts in a row (counted across reboots) open Recovery.
#   - Pressing the power button RECOVERY_PRESSES times within RECOVERY_WINDOW seconds
#     opens Recovery.
#   - A file or folder named KHOME_RECOVERY (or RECOVERY) on the Kindle's drive opens
#     Recovery at the next start; one named KHOME_OFF keeps the Kindle's own interface.
#   - Recovery left alone for RECOVERY_TIMEOUT seconds starts the Kindle's own interface.
#   - With khome's files deleted, the boot job does nothing and the Kindle boots as stock.

VAR_TMP="${KHOME_VAR_TMP:-/var/tmp}"
SH="${KHOME_SH:-/bin/sh}"
HERE="$(cd "$(dirname "$0")" 2>/dev/null && pwd)"

# Run from a private copy on tmpfs: the user storage can be lent to a computer while
# we run, and files on it can change under a running script (updates).
if [ "$HERE" != "$VAR_TMP/khome" ] && [ -z "$KHOME_NO_STAGE" ]; then
    if mkdir -p "$VAR_TMP/khome" 2>/dev/null && cp -f "$HERE"/*.sh "$VAR_TMP/khome/" 2>/dev/null; then
        exec "$SH" "$VAR_TMP/khome/khome.sh" "$@"
    fi
fi

if [ ! -f "$HERE/khomelib.sh" ]; then
    # Something is badly wrong with our files: get out of the way.
    start -n lab126_gui >/dev/null 2>&1
    exit 0
fi
# shellcheck source=platform/kindle/khome/bin/khomelib.sh
. "$HERE/khomelib.sh"
kh_load_cfg

MOUNTS="${KHOME_MOUNTS:-/proc/mounts}"
SAFE=""         # 1 = next launch is safe mode
WATCH_PID=""
WATCH_FIFO="$RUN_DIR/power.fifo"
WATCH_SRC_PID="$RUN_DIR/power.pid"

# --- leaving ---------------------------------------------------------------------

# Hand the screen to the Kindle's own interface and stay out of the way until reboot.
go_stock() { # reason
    log "$1"
    touch "$STOCK_FLAG"
    keep_awake 0
    stock_ui_start
    rm -f "$SUP_PID_FILE"
    exit 0
}

# --- power-button pattern ------------------------------------------------------------

# While khome runs, count power-button presses (powerd announces each one). Enough of
# them in a short time means "khome is not usable, get me out": ask for Recovery and
# stop khome. Costs nothing at boot and nothing while reading.
watch_power() {
    [ "$RECOVERY_PRESSES" -gt 0 ] || return 0
    command -v lipc-wait-event >/dev/null 2>&1 || return 0
    rm -f "$WATCH_FIFO"
    mkfifo "$WATCH_FIFO" 2>/dev/null || return 0
    (
        lipc-wait-event -m -s 0 com.lab126.powerd goingToScreenSaver,outOfScreenSaver >"$WATCH_FIFO" 2>/dev/null &
        echo $! >"$WATCH_SRC_PID"
        stamps=""
        while read -r _event; do
            now="$(date +%s)"
            kept=""
            count=0
            for s in $stamps "$now"; do
                if [ $((now - s)) -le "$RECOVERY_WINDOW" ]; then
                    kept="$kept $s"
                    count=$((count + 1))
                fi
            done
            stamps="$kept"
            if [ "$count" -ge "$RECOVERY_PRESSES" ]; then
                log "Power button pressed $count times in ${RECOVERY_WINDOW}s: opening Recovery."
                echo recovery >"$ACTION_FILE"
                killall -TERM reader.lua 2>/dev/null
                break
            fi
        done <"$WATCH_FIFO"
        kill "$(cat "$WATCH_SRC_PID" 2>/dev/null)" 2>/dev/null
    ) &
    WATCH_PID=$!
}

unwatch_power() {
    [ -n "$WATCH_PID" ] || return 0
    src="$(cat "$WATCH_SRC_PID" 2>/dev/null)"
    [ -n "$src" ] && kill "$src" 2>/dev/null
    kill "$WATCH_PID" 2>/dev/null
    wait "$WATCH_PID" 2>/dev/null
    WATCH_PID=""
    rm -f "$WATCH_FIFO" "$WATCH_SRC_PID"
}

# --- USB -----------------------------------------------------------------------------

# How this Kindle talks to a computer: "mtp" (files are served while khome keeps
# running), "storage" (the whole drive is lent to the computer, so khome has to stop
# first) or "off".
usb_kind() {
    case "$USB_MODE" in
        mtp | storage | off)
            echo "$USB_MODE"
            return
            ;;
    esac
    # shellcheck disable=SC2010
    if ls "$ETC_UPSTART" 2>/dev/null | grep -qi mtp; then
        echo mtp
    else
        echo storage
    fi
}

us_mounted() {
    grep -q " $US " "$MOUNTS" 2>/dev/null
}

# Lend the drive to a computer. khome is not running here, and volumd (the Kindle's
# own storage service) does the actual work as soon as it sees the computer.
# We only explain, wait, and notice when the drive comes back.
usb_session() {
    kind="$(usb_kind)"
    log "USB file transfer ($kind)."
    scr_init
    keep_awake 1
    killall -CONT volumd 2>/dev/null
    if [ "$kind" = mtp ]; then
        scr_message "Copy books from your computer" \
            "Plug the Kindle into your computer." \
            "It shows up as a device called Kindle." \
            "Copy your books into its documents folder." \
            "" \
            "Tap the screen when you have finished."
        inp_start
        inp_wait "$USB_TIMEOUT"
        inp_stop
        keep_awake 0
        sync
        return 0
    fi

    scr_message "Connect to your computer" \
        "Plug the Kindle into your computer." \
        "Copy your books into the documents folder." \
        "Then eject the Kindle on the computer." \
        "" \
        "Nothing happening? Unplug the cable" \
        "and plug it in again." \
        "" \
        "Tap the screen to go back to khome."
    inp_start
    waited=0
    lent=""
    while [ "$waited" -lt "$USB_TIMEOUT" ]; do
        if us_mounted; then
            if [ -n "$lent" ]; then
                log "The drive is back after ${waited}s."
                break
            fi
            # Still ours: a tap means "never mind".
            if inp_wait 2; then
                log "USB file transfer cancelled by a tap."
                break
            fi
            waited=$((waited + 2))
        else
            if [ -z "$lent" ]; then
                lent=1
                scr_message "Connected" \
                    "Your computer can see the Kindle now." \
                    "Copy your books into the documents folder." \
                    "" \
                    "When you have finished, eject the Kindle" \
                    "on the computer, or just unplug it."
            fi
            sleep 2
            waited=$((waited + 2))
        fi
    done
    inp_stop
    # Give a remount a moment to settle before anything reads the drive.
    n=0
    while ! us_mounted && [ "$n" -lt 30 ]; do
        sleep 1
        n=$((n + 1))
    done
    us_mounted || log "The drive did not come back within 30s."
    sync
    keep_awake 0
    scr_message "khome" "Starting..."
    return 0
}

# --- apps ----------------------------------------------------------------------------

# Jobman (by KindleTweaks) draws on the screen by itself. Like Jobman's own boot job,
# run it from a copy on tmpfs.
run_jobman() { # [--recovery reason]
    if [ ! -f "$US/jobman/jobman" ]; then
        log "Jobman isn't installed."
        return 0
    fi
    log "Opening Jobman."
    jm="${KHOME_TMP:-/tmp}/jobman"
    mkdir -p "$jm" 2>/dev/null
    cp -r "$US/jobman/"* "$jm/" 2>/dev/null
    chmod +x "$jm/jobman" 2>/dev/null
    scr_init
    scr_clear
    (cd "$jm" && ./jobman "$@" </dev/null >/dev/null 2>&1)
    log "Jobman closed."
    return 0
}

# Step aside while an app runs. Requests look like "fb:<package>" (the app draws on
# the screen by itself: nothing else needs to run) or "ui:<package>" (the app needs
# the Kindle's own interface around it). Returns 0 to go back to khome, 1 to leave
# the supervisor (the Kindle's interface has the screen).
run_handoff() { # request
    case "$1" in
        fb:*)
            mode=fb
            id="${1#fb:}"
            ;;
        ui:*)
            mode=ui
            id="${1#ui:}"
            ;;
        *)
            mode=ui
            id="$1"
            ;;
    esac
    case "$id" in
        '' | *[!A-Za-z0-9_.-]*)
            log "Ignoring a malformed app request."
            return 0
            ;;
    esac
    if [ "$mode" = fb ]; then
        if [ "$id" = jobman ]; then
            run_jobman
            return 0
        fi
        log "Opening $id (draws on the screen by itself)."
        scr_init
        scr_clear
        t0="$(date +%s)"
        "$KPM" launch "$id" >>"$PENDING_LOG" 2>&1
        log "$id closed after $(($(date +%s) - t0))s; going back to khome."
        return 0
    fi
    log "Opening $id in the Kindle's own interface."
    if [ "$(stock_ui_state)" = starting ]; then
        # The Kindle's interface is waiting for our boot job to end. Let it go, and
        # leave a helper behind that opens the app and brings khome back afterwards.
        if command -v setsid >/dev/null 2>&1; then
            setsid "$SH" "$HERE/khome.sh" --resume-app "$id" >/dev/null 2>&1 &
        else
            "$SH" "$HERE/khome.sh" --resume-app "$id" >/dev/null 2>&1 &
        fi
        return 1
    fi
    stock_ui_start
    wait_for_app "$id" || return 1
    stock_ui_stop
    return 0
}

# Open an app inside the Kindle's interface. Returns 0 once it has closed again,
# 1 if it went to the background (so nobody can tell when the user is done with it).
wait_for_app() { # id
    sleep "$HANDOFF_DELAY"
    t0="$(date +%s)"
    "$KPM" launch "$1" >>"$PENDING_LOG" 2>&1
    took=$(($(date +%s) - t0))
    if [ "$took" -ge 5 ]; then
        log "$1 closed after ${took}s; going back to khome."
        return 0
    fi
    log "$1 kept running in the background; staying on the Kindle's interface (open 'khome' to return)."
    return 1
}

# --- updates -------------------------------------------------------------------------

# Install the latest khome release (asked for from khome's Updates screen). khome is
# stopped while its files are replaced; progress is shown line by line. Afterwards the
# supervisor itself is replaced by the new version's.
run_update() {
    log "Updating khome."
    scr_init
    keep_awake 1
    scr_message "Updating khome" "Keep the Kindle on Wi-Fi." "This takes a few minutes."
    out="$RUN_DIR/update.out"
    rm -f "$RUN_DIR/update.rc"
    # The updater on the drive, not our copy: it is the one that knows this release.
    (
        "$SH" "$KHOME_DIR/bin/khomeupdate.sh" update 2>&1
        echo $? >"$RUN_DIR/update.rc"
    ) | while IFS= read -r line; do
        echo "$line" >>"$out"
        scr_status "$line"
    done
    rc="$(cat "$RUN_DIR/update.rc" 2>/dev/null)"
    last="$(tail -n 1 "$out" 2>/dev/null)"
    rm -f "$out" "$RUN_DIR/update.rc"
    keep_awake 0
    if [ "$rc" = 0 ]; then
        log "Update finished: $last"
        scr_message "khome" "Starting..."
        # Carry on as the new version's supervisor.
        if [ -f "$KHOME_DIR/bin/khome.sh" ] && [ -f "$KHOME_DIR/bin/khomelib.sh" ]; then
            cp -f "$KHOME_DIR/bin/"*.sh "$RUN_DIR/" 2>/dev/null
            rm -f "$SUP_PID_FILE"
            touch "$MANUAL_FLAG"
            exec "$SH" "$RUN_DIR/khome.sh"
        fi
        return 0
    fi
    log "Update failed: $last"
    scr_message "The update didn't finish" "${last#ERROR: }" "" "khome will start again in a moment."
    sleep "${KHOME_UPDATE_PAUSE:-8}"
    return 0
}

# --- Recovery ------------------------------------------------------------------------

# Show the Recovery menu until the user picks something that ends it. Returns when
# khome should be started (SAFE says how); every other outcome exits the supervisor.
recovery() { # reason
    log "Recovery: $1"
    rm -rf "$RECOVERY_FLAG" "$RECOVERY_FLAG2" 2>/dev/null
    while :; do
        KHOME_RECOVERY_REASON="$1" "$SH" "$HERE/khomerecovery.sh" menu
        choice="$(cat "$RUN_DIR/recovery.choice" 2>/dev/null)"
        rm -f "$RUN_DIR/recovery.choice"
        log "Recovery choice: ${choice:-none}"
        case "$choice" in
            start)
                SAFE=""
                set_fails 0
                return 0
                ;;
            safe)
                SAFE=1
                set_fails 0
                return 0
                ;;
            usb)
                usb_session
                ;;
            jobman)
                run_jobman --recovery "khome"
                ;;
            uninstall)
                scr_message "Uninstalling khome" "One moment..."
                "$SH" "$HERE/khomectl.sh" uninstall >>"$PENDING_LOG" 2>&1
                go_stock "Uninstalled from Recovery; starting the Kindle's own interface."
                ;;
            restart)
                log "Restart chosen in Recovery."
                scr_message "Restarting" "One moment..."
                rm -f "$SUP_PID_FILE"
                sync
                reboot
                exit 0
                ;;
            stock)
                scr_message "Kindle screen" "Starting..."
                go_stock "Kindle's own interface chosen in Recovery, for this boot."
                ;;
            *)
                scr_message "Kindle screen" "Starting..."
                go_stock "Recovery was left alone (or could not be shown); starting the Kindle's own interface."
                ;;
        esac
    done
}

# Reset the failure counter once a launch has stayed up for HEALTHY_AFTER seconds.
health_timer() { # token
    sleep "$HEALTHY_AFTER"
    [ "$(cat "$RUN_FILE" 2>/dev/null)" = "$1" ] || return 0
    khome_running || return 0
    set_fails 0
    log "khome has been up for ${HEALTHY_AFTER}s; failure counter reset."
}

# --- start ---------------------------------------------------------------------------

mkdir -p "$RUN_DIR" 2>/dev/null

# The helper left behind by a "ui:" app request at boot (see run_handoff).
if [ "$1" = --resume-app ]; then
    trap '' HUP
    if wait_for_app "$2"; then
        touch "$MANUAL_FLAG"
        start -n khome >/dev/null 2>&1
    else
        touch "$STOCK_FLAG"
    fi
    exit 0
fi

trim_log

MODE=boot
if [ -f "$MANUAL_FLAG" ]; then
    MODE=manual
    rm -f "$MANUAL_FLAG"
fi
log "---- khome supervisor started ($MODE)"

# One supervisor at a time.
other="$(cat "$SUP_PID_FILE" 2>/dev/null)"
if [ -n "$other" ] && [ "$other" != "$$" ] && kill -0 "$other" 2>/dev/null; then
    log "Another supervisor ($other) is already running; nothing to do."
    exit 0
fi
echo "$$" >"$SUP_PID_FILE"

if khome_running; then
    log "khome is already running; nothing to do."
    exit 0
fi

if [ -f "$UPDATE_LOCK" ]; then
    log "khome is being updated; not starting it now."
    rm -f "$SUP_PID_FILE"
    exit 0
fi

if [ ! -f "$KOREADER_SH" ]; then
    go_stock "khome's files are missing ($KOREADER_SH); starting the Kindle's own interface."
fi

if [ "$MODE" = boot ]; then
    if [ -e "$KILL_SWITCH" ]; then
        go_stock "$KILL_SWITCH exists; autostart is off."
    fi
    if [ -f "$STOCK_FLAG" ]; then
        log "The Kindle's own interface was chosen for this boot; staying out of the way."
        rm -f "$SUP_PID_FILE"
        exit 0
    fi
    if [ -e "$RECOVERY_FLAG" ] || [ -e "$RECOVERY_FLAG2" ]; then
        recovery "You asked for Recovery."
    else
        fails="$(get_fails)"
        if [ "$fails" -ge "$MAX_FAILS" ]; then
            recovery "khome could not start $fails times in a row."
        fi
    fi
else
    # Started on purpose from the Kindle's interface: fresh start.
    rm -f "$STOCK_FLAG"
    set_fails 0
fi

# The Kindle's own interface must not be drawing while khome runs. At boot it never
# started (our boot job is holding it back); after a manual start it is running.
stock_ui_stop

attempt=0
while :; do
    attempt=$((attempt + 1))
    fails=$(($(get_fails) + 1))
    set_fails "$fails"

    token="$$-$attempt-$(date +%s)"
    echo "$token" >"$RUN_FILE"
    rm -f "$ACTION_FILE"
    health_timer "$token" &
    timer=$!
    watch_power

    KHOME_USB="$(usb_kind)"
    # Say what is happening while the reader loads (over the boot picture, or after a crash).
    scr_init
    scr_message "khome" "Starting..."
    log "Starting khome${SAFE:+ in safe mode} (failed starts before this one: $((fails - 1))/$MAX_FAILS)."
    started="$(date +%s)"
    KHOME=1 KHOME_SAFE="$SAFE" KHOME_USB="$KHOME_USB" "$SH" "$KOREADER_SH" --framework_stop
    rc=$?
    ran=$(($(date +%s) - started))
    SAFE=""

    kill "$timer" 2>/dev/null
    unwatch_power
    rm -f "$RUN_FILE"
    action="$(cat "$ACTION_FILE" 2>/dev/null)"
    rm -f "$ACTION_FILE"
    log "khome exited with code $rc after ${ran}s${action:+ (requested: $action)}."

    case "$action" in
        reboot | poweroff)
            set_fails 0
            log "Leaving the $action to the device."
            rm -f "$SUP_PID_FILE"
            exit 0
            ;;
        recovery)
            set_fails 0
            recovery "Opened on request."
            continue
            ;;
        update)
            set_fails 0
            run_update
            continue
            ;;
    esac

    if [ "$rc" -eq 86 ]; then
        set_fails 0
        usb_session
        continue
    fi

    if [ "$rc" -eq 0 ]; then
        set_fails 0
        handoff="$(cat "$HANDOFF_FILE" 2>/dev/null)"
        rm -f "$HANDOFF_FILE"
        if [ -n "$handoff" ]; then
            run_handoff "$handoff" && continue
            touch "$STOCK_FLAG"
            rm -f "$SUP_PID_FILE"
            exit 0
        fi
        go_stock "The Kindle's own interface was chosen; staying there until the next reboot."
    fi

    # Crash or abnormal exit.
    [ "$ran" -ge "$HEALTHY_AFTER" ] && set_fails 0
    fails="$(get_fails)"
    if [ "$fails" -ge "$MAX_FAILS" ]; then
        recovery "khome could not start $fails times in a row."
        continue
    fi
    log "Starting khome again in ${RESTART_DELAY}s."
    sleep "$RESTART_DELAY"
    if [ -e "$KILL_SWITCH" ] && [ "$MODE" = boot ]; then
        go_stock "$KILL_SWITCH appeared; not starting khome again."
    fi
    if [ -f "$UPDATE_LOCK" ]; then
        go_stock "khome is being updated; not starting it again."
    fi
done
