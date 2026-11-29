#!/bin/sh
# khome shared shell library: paths, settings, logging, the e-ink screen (FBInk, with
# eips as a fallback) and touch/button input. Sourced by khome.sh, khomerecovery.sh
# and khomectl.sh; never run on its own.
#
# The supervisor runs from a copy in /var/tmp (see khome.conf), because the user
# storage can go away under it (USB drive mode) and files there can change while a
# script is running. Nothing here may assume $US is mounted unless it checks.

# --- paths (all overridable for off-device tests) ------------------------------------

US="${KHOME_US:-/mnt/us}"
VAR_LOCAL="${KHOME_VAR_LOCAL:-/var/local}"
VAR_TMP="${KHOME_VAR_TMP:-/var/tmp}"
ETC_UPSTART="${KHOME_ETC_UPSTART:-/etc/upstart}"
CMDLINE="${KHOME_CMDLINE:-/proc/cmdline}"
INPUT_GLOB="${KHOME_INPUT_GLOB:-/dev/input/event*}"
KPM="${KHOME_KPM:-/var/local/kmc/bin/kpm}"

KHOME_DIR="$US/khome"
KOREADER_DIR="$US/koreader"
KOREADER_SH="$KOREADER_DIR/koreader.sh"
LOG="$KHOME_DIR/khome.log"
STATE_DIR="$VAR_LOCAL/khome"
FAILS_FILE="$STATE_DIR/fails"
RUN_DIR="$VAR_TMP/khome"              # our private tmpfs folder: script copies, fbink, buffers
PENDING_LOG="$RUN_DIR/pending.log"    # log lines written while $US was away

KILL_SWITCH="$US/KHOME_OFF"           # file or folder: autostart off
RECOVERY_FLAG="$US/KHOME_RECOVERY"    # file or folder: open Recovery at the next start
RECOVERY_FLAG2="$US/RECOVERY"         # same, shorter name
STOCK_FLAG="$VAR_TMP/khome.stock"     # Kindle UI chosen until the next reboot (tmpfs)
MANUAL_FLAG="$VAR_TMP/khome.manual"   # set by "khomectl.sh start"
ACTION_FILE="$VAR_TMP/khome.action"   # why khome is exiting: reboot, poweroff, recovery
RUN_FILE="$VAR_TMP/khome.run"         # token of the launch currently running
HANDOFF_FILE="$VAR_TMP/khome.handoff" # app to open while khome steps aside
UPDATE_LOCK="$VAR_TMP/khome.updating" # khomeupdate.sh is replacing files
SUP_PID_FILE="$VAR_TMP/khome.pid"     # the running supervisor

# --- settings ----------------------------------------------------------------------

BOOT_DELAY=0
TAP_TO_SKIP=1
MAX_FAILS=3
HEALTHY_AFTER=120
RESTART_DELAY=3
HANDOFF_DELAY=15
RECOVERY_TIMEOUT=300
RECOVERY_PRESSES=5
RECOVERY_WINDOW=8
USB_MODE=auto
USB_TIMEOUT=3600

kh_load_cfg() {
    # release.cfg comes with each release; khome.cfg is the user's and wins.
    for cfg in "$KHOME_DIR/release.cfg" "$KHOME_DIR/khome.cfg"; do
        # shellcheck source=/dev/null
        [ -f "$cfg" ] && . "$cfg"
    done
    case "$BOOT_DELAY" in '' | *[!0-9]*) BOOT_DELAY=0 ;; esac
    case "$TAP_TO_SKIP" in 0) ;; *) TAP_TO_SKIP=1 ;; esac
    case "$MAX_FAILS" in '' | *[!0-9]* | 0) MAX_FAILS=3 ;; esac
    case "$HEALTHY_AFTER" in '' | *[!0-9]*) HEALTHY_AFTER=120 ;; esac
    case "$RESTART_DELAY" in '' | *[!0-9]*) RESTART_DELAY=3 ;; esac
    case "$HANDOFF_DELAY" in '' | *[!0-9]*) HANDOFF_DELAY=15 ;; esac
    case "$RECOVERY_TIMEOUT" in '' | *[!0-9]*) RECOVERY_TIMEOUT=300 ;; esac
    case "$RECOVERY_PRESSES" in '' | *[!0-9]*) RECOVERY_PRESSES=5 ;; esac
    case "$RECOVERY_WINDOW" in '' | *[!0-9]* | 0) RECOVERY_WINDOW=8 ;; esac
    case "$USB_MODE" in auto | mtp | storage | off) ;; *) USB_MODE=auto ;; esac
    case "$USB_TIMEOUT" in '' | *[!0-9]* | 0) USB_TIMEOUT=3600 ;; esac
}

# --- logging -----------------------------------------------------------------------

LOG_TAG=""

# True when the user storage is there to be written to.
us_ready() {
    [ -d "$KHOME_DIR" ]
}

log() {
    line="$(date '+%Y-%m-%d %H:%M:%S') ${LOG_TAG:+[$LOG_TAG] }$*"
    if us_ready; then
        if [ -s "$PENDING_LOG" ]; then
            cat "$PENDING_LOG" >>"$LOG" 2>/dev/null && rm -f "$PENDING_LOG"
        fi
        echo "$line" >>"$LOG" 2>/dev/null
    else
        mkdir -p "$RUN_DIR" 2>/dev/null
        echo "$line" >>"$PENDING_LOG" 2>/dev/null
    fi
}

trim_log() {
    [ -f "$LOG" ] || return 0
    if [ "$(wc -l <"$LOG")" -gt 500 ]; then
        tail -n 300 "$LOG" >"$LOG.tmp" && mv -f "$LOG.tmp" "$LOG"
    fi
}

# --- small helpers -----------------------------------------------------------------

get_fails() {
    n="$(cat "$FAILS_FILE" 2>/dev/null)"
    case "$n" in '' | *[!0-9]*) n=0 ;; esac
    echo "$n"
}

set_fails() {
    mkdir -p "$STATE_DIR" 2>/dev/null
    echo "$1" >"$FAILS_FILE"
    sync
}

# Sleep for a number of milliseconds (busybox sleep may not take fractions).
msleep() {
    if command -v usleep >/dev/null 2>&1; then
        usleep "$(($1 * 1000))"
    else
        sleep "$((($1 + 999) / 1000))"
    fi
}

is_rootless() {
    grep -q "androidboot.veritymode" "$CMDLINE" 2>/dev/null
}

khome_running() {
    pidof reader.lua >/dev/null 2>&1
}

# The Kindle's own interface is the upstart job lab126_gui. At boot our own job holds
# it back ("starting": it waits for our job to end, and goes ahead by itself the moment
# we exit). After a manual start from the Kindle's interface it is "running".
stock_ui_state() {
    case "$(status lab126_gui 2>/dev/null)" in
        *start/running*) echo running ;;
        *start/*) echo starting ;;
        *stop/waiting*) echo stopped ;;
        *stop/*) echo stopping ;;
        *) echo unknown ;;
    esac
}

stock_ui_start() {
    case "$(stock_ui_state)" in
        running | starting) ;;
        *) start -n lab126_gui >/dev/null 2>&1 ;;
    esac
    return 0
}

# Only ever stop it when it is fully up: while it is being held back by our boot job,
# "stop" would wait for us while we wait for it.
stock_ui_stop() {
    case "$(stock_ui_state)" in
        running) stop lab126_gui >/dev/null 2>&1 ;;
    esac
    return 0
}

keep_awake() { # 1 = stay awake, 0 = back to normal
    lipc-set-prop com.lab126.powerd preventScreenSaver "$1" >/dev/null 2>&1
    return 0
}

# --- screen ------------------------------------------------------------------------
#
# Everything is laid out in text rows of FBInk's built-in font, so it needs no font
# files and no images. SCR_COLS/SCR_ROWS/SCR_FONTH describe that grid.

FBINK=""
SCR_ROWS=0
SCR_COLS=0
SCR_FONTH=0
SCR_TOP=0

scr_init() {
    mkdir -p "$RUN_DIR" 2>/dev/null
    FBINK=""
    if [ -n "$KHOME_FBINK" ]; then
        FBINK="$KHOME_FBINK"
    else
        # Run FBInk from tmpfs: the copy on the user storage can vanish (USB drive
        # mode) or change (updates) while we are using it.
        if [ -f "$KOREADER_DIR/fbink" ]; then
            cp -f "$KOREADER_DIR/fbink" "$RUN_DIR/fbink" 2>/dev/null && chmod 755 "$RUN_DIR/fbink" 2>/dev/null
        fi
        for f in "$RUN_DIR/fbink" "$VAR_TMP/fbink" "$US/libkh/bin/fbink"; do
            if [ -x "$f" ]; then
                FBINK="$f"
                break
            fi
        done
    fi
    SCR_ROWS=0
    SCR_COLS=0
    SCR_FONTH=0
    SCR_TOP=0
    [ -n "$FBINK" ] || return 1
    info="$("$FBINK" -q -e 2>/dev/null | tr ';' '\n')"
    SCR_ROWS="$(echo "$info" | sed -n 's/^MAXROWS=\([0-9]*\)$/\1/p' | head -n 1)"
    SCR_COLS="$(echo "$info" | sed -n 's/^MAXCOLS=\([0-9]*\)$/\1/p' | head -n 1)"
    SCR_FONTH="$(echo "$info" | sed -n 's/^FONTH=\([0-9]*\)$/\1/p' | head -n 1)"
    SCR_TOP="$(echo "$info" | sed -n 's/^viewVertOrigin=\([0-9]*\)$/\1/p' | head -n 1)"
    case "$SCR_ROWS" in '' | *[!0-9]*) SCR_ROWS=0 ;; esac
    case "$SCR_COLS" in '' | *[!0-9]*) SCR_COLS=0 ;; esac
    case "$SCR_FONTH" in '' | *[!0-9]*) SCR_FONTH=0 ;; esac
    case "$SCR_TOP" in '' | *[!0-9]*) SCR_TOP=0 ;; esac
    return 0
}

# True when we know the text grid well enough to map a touch to a row.
scr_has_grid() {
    [ -n "$FBINK" ] && [ "$SCR_ROWS" -gt 0 ] && [ "$SCR_FONTH" -gt 0 ]
}

scr_clear() {
    if [ -n "$FBINK" ]; then
        "$FBINK" -q -c -f >/dev/null 2>&1
    elif command -v eips >/dev/null 2>&1; then
        eips -c >/dev/null 2>&1
    fi
    EIPS_ROW=2
    return 0
}

# Print one centred line on a text row. "inv" as a third argument makes it white on
# black across the whole width (our "button" look).
scr_row() { # row text [inv]
    text="$2"
    [ -n "$text" ] || text=" "
    if [ -n "$FBINK" ]; then
        if [ "$3" = inv ]; then
            "$FBINK" -q -p -m -h -y "$1" "$text" >/dev/null 2>&1
        else
            "$FBINK" -q -p -m -y "$1" "$text" >/dev/null 2>&1
        fi
    elif command -v eips >/dev/null 2>&1; then
        # eips has its own, coarser grid: just print the lines one under another.
        eips 1 "${EIPS_ROW:-2}" "$(printf '%-48s' "$text")" >/dev/null 2>&1
        EIPS_ROW=$((${EIPS_ROW:-2} + 2))
    fi
    return 0
}

# A full-screen message: a title and a few lines, centred.
scr_message() { # title line...
    scr_clear
    title="$1"
    shift
    row=3
    scr_row "$row" "$title" inv
    row=$((row + 3))
    for l in "$@"; do
        scr_row "$row" "$l"
        row=$((row + 2))
    done
    return 0
}

# One line at the bottom of the screen, for progress.
scr_status() {
    if [ -n "$FBINK" ]; then
        "$FBINK" -q -p -m -y -3 "$1" >/dev/null 2>&1
    elif command -v eips >/dev/null 2>&1; then
        eips 1 38 "$(printf '%-48s' "$1")" >/dev/null 2>&1
    fi
    return 0
}

# --- input -------------------------------------------------------------------------
#
# Each input device is read by a background dd into a file on tmpfs. A tap shows up as
# a burst of 16-byte kernel input events; inp_wait decodes the burst with od + awk.
# It reports only real presses (a touch, a button), so sensors that chatter by
# themselves can't trigger anything.

INP_DIR=""
INP_PIDS=""
INP_KIND=none # none | touch | key
INP_X=0
INP_Y=0
INP_KEY=0
EVENT_SIZE="${KHOME_EVENT_SIZE:-16}"

inp_start() {
    INP_DIR="$RUN_DIR/input"
    rm -rf "$INP_DIR"
    mkdir -p "$INP_DIR"
    INP_PIDS=""
    for dev in $INPUT_GLOB; do
        [ -e "$dev" ] || continue
        dd if="$dev" of="$INP_DIR/${dev##*/}" bs="$EVENT_SIZE" count=4096 >/dev/null 2>&1 &
        INP_PIDS="$INP_PIDS $!"
    done
}

inp_stop() {
    for p in $INP_PIDS; do kill "$p" 2>/dev/null; done
    for p in $INP_PIDS; do wait "$p" 2>/dev/null; done
    INP_PIDS=""
}

# Decode the events gathered so far. Prints "touch X Y", "key CODE" or "none".
inp_decode() {
    for f in "$INP_DIR"/*; do
        [ -s "$f" ] || continue
        od -v -x "$f" 2>/dev/null
    done | awk -v words="$((EVENT_SIZE / 2))" '
        function hex(s,    i, c, n, d) {
            n = 0
            for (i = 1; i <= length(s); i++) {
                c = substr(s, i, 1)
                d = index("0123456789abcdef", tolower(c)) - 1
                if (d < 0) return 0
                n = n * 16 + d
            }
            return n
        }
        {
            # od -x: an offset, then 16-bit words in host byte order.
            for (i = 2; i <= NF; i++) {
                w[++n] = $i
                if (n == words) {
                    type = hex(w[words - 3]); code = hex(w[words - 2]); value = hex(w[words - 1])
                    n = 0
                    if (type == 3) {                      # EV_ABS
                        if (code == 53 || code == 0) { x = value; have_x = 1 }
                        if (code == 54 || code == 1) { y = value; have_y = 1 }
                    } else if (type == 1 && value == 1) { # EV_KEY, pressed
                        if (code == 330 || code == 325) touched = 1   # BTN_TOUCH, BTN_TOOL_FINGER
                        else if (!key) key = code
                    }
                }
            }
        }
        END {
            if (have_x && have_y) print "touch", x, y
            else if (key) print "key", key
            else if (touched) print "touch", 0, 0
            else print "none"
        }'
}

# Wait up to $1 seconds for a tap or a button press.
# Sets INP_KIND, INP_X, INP_Y, INP_KEY. Returns 1 on timeout.
inp_wait() {
    INP_KIND=none
    INP_X=0
    INP_Y=0
    INP_KEY=0
    waited=0
    [ -n "$INP_PIDS" ] || inp_start
    while [ "$waited" -lt "$1" ]; do
        got=""
        for f in "$INP_DIR"/*; do
            if [ -s "$f" ]; then
                got=1
                break
            fi
        done
        if [ -n "$got" ]; then
            msleep 400 # let the rest of the tap arrive
            inp_stop
            # shellcheck disable=SC2046
            set -- "$1" $(inp_decode)
            inp_start
            case "$2" in
                touch)
                    INP_KIND=touch
                    INP_X="${3:-0}"
                    INP_Y="${4:-0}"
                    return 0
                    ;;
                key)
                    INP_KIND=key
                    INP_KEY="${3:-0}"
                    return 0
                    ;;
            esac
            # Noise (a sensor, a release without a press): keep waiting.
        fi
        sleep 1
        waited=$((waited + 1))
    done
    return 1
}
