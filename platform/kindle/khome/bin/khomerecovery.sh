#!/bin/sh
# khome Recovery: a big-button menu drawn straight on the e-ink screen with FBInk.
# It needs nothing from khome itself (no Lua, no plugins, no settings), so it still
# works when khome can't start.
#
#   khomerecovery.sh menu      show the menu; the choice is written to
#                              $RUN_DIR/recovery.choice (start, safe, usb, stock,
#                              uninstall, jobman, restart, or timeout)
#
# Two ways to choose, picked automatically:
#   zones  tap a button. Needs FBInk (to know where the rows are) and a touch screen.
#   scan   the highlight moves down the list by itself; tap anywhere or press any
#          button when it is on the one you want. Works with any input at all.
# Left alone for RECOVERY_TIMEOUT seconds, the answer is "timeout", which the
# supervisor treats as "show the Kindle's own interface".

HERE="$(cd "$(dirname "$0")" 2>/dev/null && pwd)"
# shellcheck source=platform/kindle/khome/bin/khomelib.sh
. "$HERE/khomelib.sh" || exit 1
kh_load_cfg
LOG_TAG=recovery

SCAN_SECS="${KHOME_SCAN_SECS:-4}"
CHOICE_FILE="$RUN_DIR/recovery.choice"

# Menu state: parallel lists, one entry per line.
M_KEYS=""
M_LABELS=""
M_COUNT=0

menu_reset() {
    M_KEYS=""
    M_LABELS=""
    M_COUNT=0
}

menu_add() { # key label
    M_KEYS="$M_KEYS$1
"
    M_LABELS="$M_LABELS$2
"
    M_COUNT=$((M_COUNT + 1))
}

menu_key() { # index (1-based)
    echo "$M_KEYS" | sed -n "${1}p"
}

menu_label() {
    echo "$M_LABELS" | sed -n "${1}p"
}

# Layout: HEAD rows of heading, then M_COUNT equal bands, then a footer.
HEAD=7
FOOT=3
BAND=0

menu_layout() {
    BAND=0
    scr_has_grid || return 1
    BAND=$(((SCR_ROWS - HEAD - FOOT) / M_COUNT))
    [ "$BAND" -ge 3 ] || return 1
    return 0
}

# Draw one button. "on" = highlighted (white on black).
menu_draw_item() { # index on|off
    label="$(menu_label "$1")"
    if [ "$BAND" -gt 0 ]; then
        top=$((HEAD + ($1 - 1) * BAND))
        mid=$((top + (BAND - 1) / 2))
        if [ "$2" = on ]; then
            if [ "$BAND" -ge 4 ]; then
                scr_row $((mid - 1)) " " inv
                scr_row $((mid + 1)) " " inv
            fi
            scr_row "$mid" "$label" inv
        else
            if [ "$BAND" -ge 4 ]; then
                scr_row $((mid - 1)) " "
                scr_row $((mid + 1)) " "
            fi
            scr_row "$mid" "[ $label ]"
        fi
    else
        # No usable grid: a plain list, one entry every other row.
        if [ "$2" = on ]; then
            scr_row $((HEAD + 2 * ($1 - 1))) "> $label <"
        else
            scr_row $((HEAD + 2 * ($1 - 1))) "  $label  "
        fi
    fi
}

menu_draw() { # title subtitle mode highlighted
    scr_clear
    scr_row 1 "$1" inv
    scr_row 3 "$2"
    i=1
    while [ "$i" -le "$M_COUNT" ]; do
        if [ "$3" = zones ] || [ "$i" = "$4" ]; then
            menu_draw_item "$i" on
        else
            menu_draw_item "$i" off
        fi
        i=$((i + 1))
    done
    if [ "$3" = zones ]; then
        scr_status "Tap a button."
    else
        scr_status "Tap when the one you want is highlighted."
    fi
}

# Which button is under a touch at pixel row $1? Prints an index, or nothing.
menu_hit() {
    [ "$BAND" -gt 0 ] || return 0
    row=$((($1 - SCR_TOP) / SCR_FONTH))
    [ "$row" -ge "$HEAD" ] || return 0
    idx=$(((row - HEAD) / BAND + 1))
    [ "$idx" -le "$M_COUNT" ] && echo "$idx"
    return 0
}

# Show the current menu and wait. Prints the chosen key, or "timeout".
menu_choose() { # title subtitle timeout
    mode=scan
    if [ "${KHOME_RECOVERY_INPUT:-auto}" != scan ] && menu_layout; then
        mode=zones
    fi
    inp_start
    if [ "$mode" = zones ]; then
        menu_draw "$1" "$2" zones 0
        waited=0
        while [ "$waited" -lt "$3" ]; do
            t0="$(date +%s)"
            if inp_wait $(($3 - waited)); then
                if [ "$INP_KIND" = touch ]; then
                    idx="$(menu_hit "$INP_Y")"
                    if [ -n "$idx" ]; then
                        inp_stop
                        menu_key "$idx"
                        return 0
                    fi
                fi
            fi
            waited=$((waited + $(date +%s) - t0 + 1))
        done
    else
        # In scan mode the layout may still be known (FBInk present) or not (eips).
        menu_layout
        cur=1
        menu_draw "$1" "$2" scan "$cur"
        waited=0
        while [ "$waited" -lt "$3" ]; do
            if inp_wait "$SCAN_SECS"; then
                inp_stop
                menu_key "$cur"
                return 0
            fi
            waited=$((waited + SCAN_SECS))
            prev="$cur"
            cur=$((cur % M_COUNT + 1))
            if [ "$BAND" -gt 0 ]; then
                menu_draw_item "$prev" off
                menu_draw_item "$cur" on
            else
                menu_draw "$1" "$2" scan "$cur"
            fi
        done
    fi
    inp_stop
    echo timeout
}

do_menu() {
    scr_init
    keep_awake 1
    reason="${KHOME_RECOVERY_REASON:-}"
    while :; do
        menu_reset
        menu_add start "Start khome"
        menu_add safe "Safe mode (khome without add-ons)"
        menu_add usb "Connect to a computer"
        menu_add stock "Kindle screen, just this once"
        menu_add uninstall "Uninstall khome"
        if [ -f "$US/jobman/jobman" ]; then
            menu_add jobman "Jobman recovery"
        fi
        menu_add restart "Restart the Kindle"
        choice="$(menu_choose "khome Recovery" "$reason" "$RECOVERY_TIMEOUT")"

        if [ "$choice" = uninstall ]; then
            menu_reset
            menu_add no "No, go back"
            menu_add yes "Yes, uninstall khome"
            sure="$(menu_choose "Uninstall khome?" "Your books and settings stay." 60)"
            [ "$sure" = yes ] || continue
        fi
        break
    done
    keep_awake 0
    mkdir -p "$RUN_DIR" 2>/dev/null
    echo "$choice" >"$CHOICE_FILE"
    log "Menu choice: $choice"
}

case "$1" in
    menu) do_menu ;;
    *)
        echo "Usage: $0 menu"
        exit 2
        ;;
esac
