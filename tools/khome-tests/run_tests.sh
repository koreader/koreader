#!/bin/sh
# Off-device tests for khome's device side: the real supervisor, Recovery menu and
# installer run under busybox sh against a fake Kindle (fake filesystem, a fake
# koreader.sh that follows a script, stubbed system tools, synthetic touch events).
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO/platform/kindle/khome"
BASE="${KHOME_TEST_DIR:-/tmp/khome-sim}"
PASS=0
FAIL=0

command -v busybox >/dev/null 2>&1 || { echo "busybox is needed (the Kindle's shell)."; exit 1; }

check() { # description, command...
    desc="$1"; shift
    if "$@"; then PASS=$((PASS + 1)); echo "  ok   $desc"; else FAIL=$((FAIL + 1)); echo "  FAIL $desc"; fi
}
count_calls() { [ -f "$T/calls" ] && wc -l <"$T/calls" | tr -d ' ' || echo 0; }
fails_val() { cat "$T/varlocal/khome/fails" 2>/dev/null || echo none; }
sys_has() { grep -q -- "$1" "$T/syscalls" 2>/dev/null; }
screen_has() { grep -q -- "$1" "$T/screen" 2>/dev/null; }
log_has() { grep -q -- "$1" "$T/us/khome/khome.log" 2>/dev/null; }

# --- synthetic input events (16 bytes each, like a 32-bit Kindle) --------------------
byte() { printf "\\$(printf '%03o' "$1")"; }
le16() { byte $(($1 & 255)); byte $((($1 >> 8) & 255)); }
ev() { # type code value
    printf '\0\0\0\0\0\0\0\0'; le16 "$1"; le16 "$2"; le16 "$3"; le16 0
}
tap() { # x y   (pixels)
    ev 3 53 "$1"; ev 3 54 "$2"; ev 1 330 1; ev 0 0 0; ev 1 330 0; ev 0 0 0
}
keypress() { ev 1 "$1" 1; ev 0 0 0; ev 1 "$1" 0; ev 0 0 0; }
noise() { ev 3 40 7; ev 0 0 0; ev 1 330 0; ev 0 0 0; } # sensor chatter + a release
# Pixel row of the middle of Recovery button N when there are COUNT buttons
# (fake screen: 60 text rows of 24 px; 7 rows of heading, 3 of footer).
button_y() { # n count
    band=$(((60 - 7 - 3) / $2))
    echo $(((7 + ($1 - 1) * band + band / 2) * 24))
}

setup() { # name, plan lines...
    T="$BASE/$1"; shift
    rm -rf "$T"; mkdir -p "$T/us/koreader" "$T/varlocal" "$T/vartmp" "$T/etc_upstart" "$T/stubs" "$T/input"
    cp -r "$SRC" "$T/us/khome"
    printf 'MAX_FAILS=3\nHEALTHY_AFTER=2\nRESTART_DELAY=0\nRECOVERY_TIMEOUT=2\nHANDOFF_DELAY=0\n' >"$T/us/khome/khome.cfg"
    : >"$T/input/event0"; : >"$T/input/event1"
    : >"$T/plan"
    for l in "$@"; do echo "$l" >>"$T/plan"; done
    echo "rootfs / ext3 ro 0 0" >"$T/mounts"; echo "fsp $T/us fuse rw 0 0" >>"$T/mounts"
    # Fake koreader.sh. Plan line: "<exit code> <seconds to run> <what happens>"
    cat >"$T/us/koreader/koreader.sh" <<'EOS'
#!/bin/sh
echo "args=$* KHOME=$KHOME SAFE=$KHOME_SAFE USB=$KHOME_USB" >>"$FAKE_T/calls"
line="$(head -n 1 "$FAKE_T/plan")"; sed -i 1d "$FAKE_T/plan"
set -- $line
echo $$ >"$FAKE_T/vartmp/fake_running"
trap 'rm -f "$FAKE_T/vartmp/fake_running"; exit 143' TERM
n=0; while [ "$n" -lt "$((${2:-0} * 5))" ]; do usleep 200000; n=$((n + 1)); done
rm -f "$FAKE_T/vartmp/fake_running"
case "${3:-none}" in
    reboot | poweroff | recovery | update) echo "$3" >"$FAKE_T/vartmp/khome.action" ;;
    handoff=*) echo "${3#handoff=}" >"$FAKE_T/vartmp/khome.handoff" ;;
    devreboot) kill -9 "$PPID"; exit 0 ;;  # whole device "reboots": supervisor dies too
esac
exit "${1:-0}"
EOS
    for s in mntroot eips reboot lipc-set-prop; do
        printf '#!/bin/sh\necho "%s $*" >>"$FAKE_T/syscalls"\n' "$s" >"$T/stubs/$s"
    done
    # upstart: lab126_gui is the Kindle's interface. "starting" = held back by our
    # boot job (the state at boot); "running" = up (the state for a manual start).
    echo "start/starting" >"$T/gui"
    cat >"$T/stubs/start" <<'EOS'
#!/bin/sh
echo "start $*" >>"$FAKE_T/syscalls"
for a in "$@"; do [ "$a" = lab126_gui ] && echo "start/running" >"$FAKE_T/gui"; done
exit 0
EOS
    cat >"$T/stubs/stop" <<'EOS'
#!/bin/sh
echo "stop $*" >>"$FAKE_T/syscalls"
if [ "$1" = lab126_gui ]; then
    # Stopping it while our own job holds it back would never return on a real Kindle.
    grep -q starting "$FAKE_T/gui" && { echo "DEADLOCK stop while held" >>"$FAKE_T/syscalls"; exit 1; }
    echo "stop/waiting" >"$FAKE_T/gui"
fi
exit 0
EOS
    printf '#!/bin/sh\n[ "$1" = lab126_gui ] && echo "lab126_gui $(cat "$FAKE_T/gui")"\n' >"$T/stubs/status"
    printf '#!/bin/sh\necho "initctl $*" >>"$FAKE_T/syscalls"\n[ -f "$FAKE_T/initctl_fail" ] && { echo "initctl: Job is already running: khome"; exit 1; }\nexit 0\n' >"$T/stubs/initctl"
    printf '#!/bin/sh\n[ "$1" = reader.lua ] && [ -f "$FAKE_T/vartmp/fake_running" ]\n' >"$T/stubs/pidof"
    cat >"$T/stubs/killall" <<'EOS'
#!/bin/sh
echo "killall $*" >>"$FAKE_T/syscalls"
[ "$2" = reader.lua ] && kill "$(cat "$FAKE_T/vartmp/fake_running" 2>/dev/null)" 2>/dev/null
exit 0
EOS
    # powerd announcements: lines of "sleep N" or an event name, from $T/powerd.
    cat >"$T/stubs/lipc-wait-event" <<'EOS'
#!/bin/sh
[ -f "$FAKE_T/powerd" ] || exec sleep 20
while read -r a b; do
    if [ "$a" = sleep ]; then sleep "$b"; else echo "$a 1"; fi
done <"$FAKE_T/powerd"
exec sleep 20
EOS
    # FBInk: records what is drawn; reports a 60-row grid unless told otherwise.
    cat >"$T/stubs/fbink" <<'EOS'
#!/bin/sh
case " $* " in
    *" -e "*) [ -f "$FAKE_T/nogrid" ] || echo "viewWidth=1072;viewHeight=1448;viewVertOrigin=0;FONTW=24;FONTH=24;MAXCOLS=44;MAXROWS=60;" ;;
    *) echo "$*" >>"$FAKE_T/screen" ;;
esac
EOS
    printf '#!/bin/sh\nexit 6\n' >"$T/stubs/curl"
    printf '#!/bin/sh\nexec busybox sh "$@"\n' >"$T/stubs/sh"
    # The scripts insist on root; pretend, so the suite also runs as a normal user.
    printf '#!/bin/sh\n[ "$1" = -u ] && { echo "${FAKE_UID:-0}"; exit 0; }\nexec /usr/bin/id "$@"\n' >"$T/stubs/id"
    printf '#!/bin/sh\necho "kpm $*" >>"$FAKE_T/kpmcalls"\nsleep "$(cat "$FAKE_T/kpm_sleep" 2>/dev/null || echo 0)"\n' >"$T/stubs/kpm"
    for a in usleep od awk dd mkfifo; do printf '#!/bin/sh\nexec busybox %s "$@"\n' "$a" >"$T/stubs/$a"; done
    chmod +x "$T/stubs/"*
    echo "BOOT_IMAGE=/boot quiet" >"$T/cmdline"
    mkdir -p "$T/lib"; touch "$T/lib/ld-linux-armhf.so.3"
    echo "v2026.07.1_kindlehf" >"$T/us/koreader/git-rev"; echo "x /lib/ld-linux-armhf.so.3 x" >"$T/us/koreader/luajit"
    echo "v0.1.0" >"$T/us/koreader/khome-version"
}

kenv() {
    env PATH="$T/stubs:$PATH" FAKE_T="$T" KHOME_US="$T/us" KHOME_VAR_LOCAL="$T/varlocal" \
        KHOME_VAR_TMP="$T/vartmp" KHOME_ETC_UPSTART="$T/etc_upstart" KHOME_CMDLINE="$T/cmdline" \
        KHOME_INPUT_GLOB="$T/input/event*" KHOME_KPM="$T/stubs/kpm" KHOME_FBINK="$T/stubs/fbink" \
        KHOME_SH="$T/stubs/sh" KHOME_MOUNTS="$T/mounts" KHOME_LIB_DIR="$T/lib" \
        KHOME_CPUINFO=/dev/null KHOME_PRETTYVERSION=/dev/null KHOME_USR_BIN="$T/usrbin" "$@"
}
run_sup() { kenv busybox sh "$T/us/khome/bin/khome.sh"; }
run_ctl() { kenv busybox sh "$T/us/khome/bin/khomectl.sh" "$@"; }
run_menu() { kenv "$@" busybox sh "$T/us/khome/bin/khomerecovery.sh" menu; }
choice() { cat "$T/vartmp/khome/recovery.choice" 2>/dev/null; }

echo "1. Boot, then the user chooses the Kindle screen"
setup exit "0 0 none"; run_sup
check "khome launched once" [ "$(count_calls)" = 1 ]
check "launched with KHOME=1, framework stopped" grep -q "args=--framework_stop KHOME=1" "$T/calls"
check "ran from its tmpfs copy" [ -f "$T/vartmp/khome/khome.sh" ]
check "said 'Starting...' on screen while loading" sh -c "grep -q 'khome' '$T/screen' && grep -q 'Starting...' '$T/screen'"
check "Kindle interface never touched: it was held back, and goes ahead when the job ends" sh -c "! grep -q 'lab126_gui' '$T/syscalls' 2>/dev/null"
check "Kindle interface kept for this boot (stock flag)" [ -f "$T/vartmp/khome.stock" ]
check "failure counter back to 0" [ "$(fails_val)" = 0 ]

echo "2. The boot job fires again after that"
run_sup
check "no second launch" [ "$(count_calls)" = 1 ]

echo "3. KHOME_OFF present at boot"
setup killsw "0 0 none"; touch "$T/us/KHOME_OFF"; run_sup
check "no launch" [ "$(count_calls)" = 0 ]
check "stepped aside for the Kindle interface" sh -c "[ -f '$T/vartmp/khome.stock' ] && ! grep -q DEADLOCK '$T/syscalls' 2>/dev/null"

echo "4. KHOME_OFF can be a folder"
setup killdir "0 0 none"; mkdir "$T/us/KHOME_OFF"; run_sup
check "no launch" [ "$(count_calls)" = 0 ]

echo "5. khome's files deleted over USB"
setup nokor; rm -rf "$T/us/koreader"; run_sup
check "stepped aside for the Kindle interface" [ -f "$T/vartmp/khome.stock" ]
check "logged why" log_has "files are missing"
setup nokhome; rm -rf "$T/us/khome/bin/khomelib.sh"; KHOME_NO_STAGE=1 run_sup
check "even without its own library: asks for the Kindle interface" sys_has "start -n lab126_gui"

echo "6. Crash loop (3 quick crashes) opens Recovery; left alone, the Kindle interface starts"
setup crash "139 0 none" "139 0 none" "139 0 none" "0 0 none"; run_sup
check "exactly 3 launches" [ "$(count_calls)" = 3 ]
check "Recovery shown" screen_has "khome Recovery"
check "says why" screen_has "could not start 3 times"
check "big buttons drawn" sh -c "grep -c -- '-h -y' '$T/screen' | grep -qv '^0$'"
check "stepped aside after the timeout" [ -f "$T/vartmp/khome.stock" ]
check "never tried to stop the held-back interface" sh -c "! grep -q DEADLOCK '$T/syscalls'"
check "autostart NOT switched off" [ ! -e "$T/us/KHOME_OFF" ]
check "counter still 3" [ "$(fails_val)" = 3 ]
check "screen kept awake while the menu was up" sys_has "preventScreenSaver 1"
rm -f "$T/vartmp/khome.stock" "$T/screen"; run_sup
check "next boot: Recovery again, no launch" sh -c "[ \$(wc -l <'$T/calls') = 3 ] && grep -q 'khome Recovery' '$T/screen'"

echo "7. Crash loop, then 'Start khome' in Recovery"
setup crashstart "139 0 none" "139 0 none" "139 0 none" "0 0 none"
tap 500 "$(button_y 1 6)" >"$T/input/event1"; run_sup
check "4th launch after the tap" [ "$(count_calls)" = 4 ]
check "counter reset" [ "$(fails_val)" = 0 ]
check "normal mode" sh -c "tail -n 1 '$T/calls' | grep -q 'SAFE= '"

echo "8. Safe mode from Recovery"
setup safe "139 0 none" "139 0 none" "139 0 none" "0 0 none"
tap 500 "$(button_y 2 6)" >"$T/input/event1"; run_sup
check "launched with KHOME_SAFE=1" sh -c "tail -n 1 '$T/calls' | grep -q 'SAFE=1 '"

echo "9. One crash, then fine, then Kindle screen"
setup onecrash "1 0 none" "0 0 none"; run_sup
check "2 launches" [ "$(count_calls)" = 2 ]
check "no Recovery" sh -c "! grep -q 'khome Recovery' '$T/screen' 2>/dev/null"
check "counter 0" [ "$(fails_val)" = 0 ]

echo "10. Crashes spread out by healthy runs don't open Recovery"
setup spread "139 3 none" "139 3 none" "139 3 none" "139 3 none" "0 0 none"; run_sup
check "5 launches (healthy runs reset the counter)" [ "$(count_calls)" = 5 ]
check "no Recovery" sh -c "! grep -q 'khome Recovery' '$T/screen' 2>/dev/null"

echo "11. Boot loop: the device reboots while khome starts, 3 boots in a row"
setup bootloop "0 0 devreboot" "0 0 devreboot" "0 0 devreboot" "0 0 none"
run_sup 2>/dev/null; run_sup 2>/dev/null; run_sup 2>/dev/null
check "3 launches" [ "$(count_calls)" = 3 ]
check "counter persisted at 3" [ "$(fails_val)" = 3 ]
run_sup
check "4th boot: Recovery instead of a launch" sh -c "[ \$(wc -l <'$T/calls') = 3 ] && grep -q 'khome Recovery' '$T/screen'"

echo "12. Restart from khome's menu"
setup reboot "0 0 reboot"; run_sup
check "not treated as 'Kindle screen'" [ ! -f "$T/vartmp/khome.stock" ]
check "no stock flag: after the restart khome boots again" [ ! -f "$T/vartmp/khome.stock" ]
check "counter 0" [ "$(fails_val)" = 0 ]
check "logged" log_has "Leaving the reboot to the device"

echo "13. Manual start from the Kindle interface ignores KHOME_OFF and the stock flag"
setup manual "0 0 none"; touch "$T/us/KHOME_OFF" "$T/vartmp/khome.stock" "$T/vartmp/khome.manual"
echo "start/running" >"$T/gui"; run_sup
check "launched" [ "$(count_calls)" = 1 ]
check "manual flag consumed" [ ! -f "$T/vartmp/khome.manual" ]
check "Kindle interface stopped first, started again after" sh -c "grep 'lab126_gui' '$T/syscalls' | tr '\n' ' ' | grep -q 'stop lab126_gui.*start -n lab126_gui'"

echo "14. Already running / being updated / second supervisor"
setup running "0 0 none"; echo 1 >"$T/vartmp/fake_running"; run_sup
check "no second copy" [ "$(count_calls)" = 0 ]
setup locked "0 0 none"; touch "$T/vartmp/khome.updating"; run_sup
check "no launch during an update" [ "$(count_calls)" = 0 ]
setup twosup "0 0 none"; echo $$ >"$T/vartmp/khome.pid"; run_sup
check "no launch while another supervisor lives" [ "$(count_calls)" = 0 ]

echo "15. Bad values in khome.cfg fall back to defaults"
setup badcfg "0 0 none"; printf 'MAX_FAILS=0\nHEALTHY_AFTER=\nRESTART_DELAY=x\nRECOVERY_TIMEOUT=soon\nUSB_MODE=floppy\n' >"$T/us/khome/khome.cfg"; run_sup
check "still runs" [ "$(count_calls)" = 1 ]

echo "16. A KHOME_RECOVERY (or RECOVERY) file on the drive opens Recovery at boot"
setup flag "0 0 none"; touch "$T/us/KHOME_RECOVERY"
tap 500 "$(button_y 1 6)" >"$T/input/event1"; run_sup
check "Recovery shown before any launch" screen_has "You asked for Recovery"
check "flag removed" [ ! -e "$T/us/KHOME_RECOVERY" ]
check "then khome started" [ "$(count_calls)" = 1 ]
setup flag2 "0 0 none"; mkdir "$T/us/RECOVERY"; run_sup
check "RECOVERY folder works too" sh -c "grep -q 'khome Recovery' '$T/screen' && [ ! -e '$T/us/RECOVERY' ]"

echo "17. Power button pressed 5 times quickly while khome runs opens Recovery"
setup power "0 8 none" "0 0 none"
printf 'sleep 1\ngoingToScreenSaver\noutOfScreenSaver\ngoingToScreenSaver\noutOfScreenSaver\ngoingToScreenSaver\n' >"$T/powerd"
run_sup
check "khome was stopped" sys_has "killall -TERM reader.lua"
check "Recovery shown" screen_has "khome Recovery"
check "logged" log_has "Power button pressed 5 times"
check "not counted as a crash" [ "$(fails_val)" = 0 ]
setup power4 "0 3 none"
printf 'sleep 1\ngoingToScreenSaver\noutOfScreenSaver\ngoingToScreenSaver\noutOfScreenSaver\n' >"$T/powerd"
run_sup
check "4 presses: nothing happens" sh -c "! grep -q 'khome Recovery' '$T/screen' 2>/dev/null"
setup powerslow "0 7 none"; printf 'RECOVERY_WINDOW=2\nRECOVERY_TIMEOUT=2\n' >"$T/us/khome/khome.cfg"
printf 'sleep 1\ngoingToScreenSaver\noutOfScreenSaver\nsleep 3\ngoingToScreenSaver\noutOfScreenSaver\ngoingToScreenSaver\n' >"$T/powerd"
run_sup
check "5 presses spread out: nothing happens" sh -c "! grep -q 'khome Recovery' '$T/screen' 2>/dev/null"

echo "18. Recovery opened from khome's own menu"
setup fromui "0 0 recovery" "0 0 none"
tap 500 "$(button_y 1 6)" >"$T/input/event1"; run_sup
check "Recovery shown, then khome again" sh -c "grep -q 'Opened on request' '$T/screen' && [ \$(wc -l <'$T/calls') = 2 ]"

echo "19. Recovery menu: taps, noise, timeout"
setup menu
tap 500 "$(button_y 4 6)" >"$T/input/event1"; run_menu env
check "tap on the 4th button -> Kindle screen" [ "$(choice)" = stock ]
tap 500 "$(button_y 6 6)" >"$T/input/event1"; run_menu env
check "tap on the last button -> restart" [ "$(choice)" = restart ]
noise >"$T/input/event0"; tap 500 40 >"$T/input/event1"; run_menu env
check "sensor noise and a tap on the heading choose nothing" [ "$(choice)" = timeout ]
: >"$T/input/event0"; keypress 116 >"$T/input/event1"; run_menu env
check "with tap zones, a button press alone chooses nothing" [ "$(choice)" = timeout ]
mkdir -p "$T/us/jobman"; touch "$T/us/jobman/jobman"
tap 500 "$(button_y 6 7)" >"$T/input/event1"; run_menu env
check "Jobman offered when it is installed" [ "$(choice)" = jobman ]
rm -rf "$T/us/jobman"

echo "20. Recovery menu: Uninstall asks first"
setup menuun
rm -f "$T/input/event1"; mkfifo "$T/input/event1"
( tap 500 "$(button_y 5 6)" >"$T/input/event1"; sleep 2; tap 500 "$(button_y 1 2)" >"$T/input/event1"
  sleep 2; tap 500 "$(button_y 4 6)" >"$T/input/event1" ) &
printf 'RECOVERY_TIMEOUT=20\n' >>"$T/us/khome/khome.cfg"; run_menu env; wait
check "asked" screen_has "Uninstall khome?"
check "'No, go back' returns to the menu; next choice counts" [ "$(choice)" = stock ]
setup menuun2
tap 500 "$(button_y 5 6)" >"$T/input/event1"; run_menu env
check "confirmed (same spot is 'Yes') -> uninstall" [ "$(choice)" = uninstall ]

echo "21. Recovery menu without FBInk's grid: the highlight scans, any press chooses"
setup scan; touch "$T/nogrid"
keypress 116 >"$T/input/event1"; run_menu env KHOME_SCAN_SECS=1
check "immediate press picks the first entry" [ "$(choice)" = start ]
check "highlight drawn" screen_has "> Start khome <"
: >"$T/input/event1"; rm -f "$T/screen"; run_menu env KHOME_SCAN_SECS=1 RECOVERY_TIMEOUT=3
check "highlight moves on by itself" screen_has "> Safe mode"
check "nobody there: timeout" [ "$(choice)" = timeout ]

echo "22. Uninstall from Recovery after a crash loop"
setup recun "139 0 none" "139 0 none" "139 0 none"
touch "$T/etc_upstart/khome.conf"
tap 500 "$(button_y 5 6)" >"$T/input/event1"; run_sup
check "boot job removed" [ ! -f "$T/etc_upstart/khome.conf" ]
check "stepped aside for the Kindle interface" [ -f "$T/vartmp/khome.stock" ]
check "books and khome folder untouched" [ -f "$T/us/koreader/koreader.sh" ]

echo "23. Connect to computer (drive lent to the computer), then back"
setup usb "86 0 none" "0 0 none"
( sleep 2; grep -v " $T/us " "$T/mounts" >"$T/mounts.new"; cp "$T/mounts.new" "$T/mounts"
  sleep 4; echo "fsp $T/us fuse rw 0 0" >>"$T/mounts" ) &
run_sup; wait
check "explained on screen" screen_has "Connect to your computer"
check "storage service woken" sys_has "killall -CONT volumd"
check "noticed the computer" screen_has "Your computer can see the Kindle now"
check "khome started again afterwards" [ "$(count_calls)" = 2 ]
check "not counted as a crash" [ "$(fails_val)" = 0 ]
check "log lines from the gap were kept" log_has "The drive is back"
check "told khome this Kindle lends its drive" grep -q "USB=storage" "$T/calls"

echo "24. Connect to computer, cancelled with a tap"
setup usbcancel "86 0 none" "0 0 none"
tap 300 700 >"$T/input/event1"; run_sup
check "back in khome" [ "$(count_calls)" = 2 ]
check "logged" log_has "cancelled by a tap"

echo "25. Kindles that serve files while running (MTP)"
setup mtp "0 0 none"; touch "$T/etc_upstart/mtp.conf"; run_sup
check "khome told so" grep -q "USB=mtp" "$T/calls"
setup mtpcfg "0 0 none"; printf 'USB_MODE=mtp\n' >>"$T/us/khome/khome.cfg"; run_sup
check "can be forced in khome.cfg" grep -q "USB=mtp" "$T/calls"

echo "26. Open an app that needs the Kindle interface; it closes; back to khome"
setup handoff_fg "0 0 handoff=ui:kterm" "0 0 none"; echo 6 >"$T/kpm_sleep"
touch "$T/vartmp/khome.manual"; echo "start/running" >"$T/gui"; run_sup
check "kpm launch kterm" grep -q "kpm launch kterm" "$T/kpmcalls"
check "Kindle interface started for it, stopped after" sh -c "grep 'lab126_gui' '$T/syscalls' | tr '\n' ' ' | grep -q 'start -n lab126_gui.*stop lab126_gui'"
check "khome relaunched after the app closed" [ "$(count_calls)" = 2 ]
check "request consumed" [ ! -f "$T/vartmp/khome.handoff" ]

echo "27. App that detaches: stay on the Kindle interface"
setup handoff_bg "0 0 handoff=kterm" "0 0 none"
touch "$T/vartmp/khome.manual"; echo "start/running" >"$T/gui"; run_sup
check "launched once, then stayed" sh -c "[ \$(wc -l <'$T/calls') = 1 ] && [ -f '$T/vartmp/khome.stock' ]"

echo "28. App that draws on the screen by itself: no Kindle interface at all"
setup handoff_fb "0 0 handoff=fb:inkpad" "0 0 none"; run_sup
check "kpm launch inkpad" grep -q "kpm launch inkpad" "$T/kpmcalls"
check "Kindle interface not involved" sh -c "! grep -q 'lab126_gui' '$T/syscalls' 2>/dev/null"
check "khome relaunched" [ "$(count_calls)" = 2 ]

echo "29. Malformed app request is ignored"
setup handoff_bad "0 0 handoff=fb:kterm;reboot" "0 0 none"; run_sup
check "nothing launched" [ ! -f "$T/kpmcalls" ]
check "khome comes back" [ "$(count_calls)" = 2 ]

echo "29b. App that needs the Kindle interface, asked for while that interface is held back at boot"
setup handoff_boot "0 0 handoff=ui:kterm" "0 0 none"; echo 6 >"$T/kpm_sleep"; run_sup
check "supervisor let go (so the Kindle interface can come up)" [ "$(count_calls)" = 1 ]
check "never tried to stop the held-back interface" sh -c "! grep -q DEADLOCK '$T/syscalls' 2>/dev/null"
n=0; while [ "$n" -lt 12 ] && ! grep -q "start -n khome" "$T/syscalls" 2>/dev/null; do sleep 1; n=$((n + 1)); done
check "helper opened the app" grep -q "kpm launch kterm" "$T/kpmcalls"
check "helper asked for khome again once the app closed" sh -c "grep -q 'start -n khome' '$T/syscalls' && [ -f '$T/vartmp/khome.manual' ]"

echo "29c. Jobman from Recovery runs from a tmpfs copy"
setup jobman "139 0 none" "139 0 none" "139 0 none" "0 0 none"
mkdir -p "$T/us/jobman" "$T/tmp"; printf '#!/bin/sh\necho "jobman $* in $(pwd)" >>"%s/jobmancalls"\n' "$T" >"$T/us/jobman/jobman"
rm -f "$T/input/event1"; mkfifo "$T/input/event1"
printf 'RECOVERY_TIMEOUT=15\n' >>"$T/us/khome/khome.cfg"
( tap 500 "$(button_y 6 7)" >"$T/input/event1"; sleep 2; tap 500 "$(button_y 1 7)" >"$T/input/event1" ) &
KHOME_TMP="$T/tmp" run_sup; wait
check "Jobman ran in recovery mode from tmpfs" grep -q "jobman --recovery khome in $T/tmp/jobman" "$T/jobmancalls"
check "back to the menu, then khome started" [ "$(count_calls)" = 4 ]

echo "29d. Update asked for from khome's Updates screen"
setup update "0 0 update" "0 0 none"
printf '#!/bin/sh\necho "Downloading..."\necho "khome v0.1.0 -> v0.2.0 done."\necho "# new version" >>"%s/us/khome/bin/khome.sh"\n' "$T" >"$T/us/khome/bin/khomeupdate.sh"
run_sup
check "progress shown" sh -c "grep -q 'Updating khome' '$T/screen' && grep -q 'Downloading...' '$T/screen'"
check "carried on as the new version's supervisor" grep -q "# new version" "$T/vartmp/khome/khome.sh"
check "khome started again" [ "$(count_calls)" = 2 ]
check "not counted as a crash" [ "$(fails_val)" = 0 ]
setup updatefail "0 0 update" "0 0 none"
printf '#!/bin/sh\necho "ERROR: The download stopped. Check Wi-Fi and try again."\nexit 1\n' >"$T/us/khome/bin/khomeupdate.sh"
KHOME_UPDATE_PAUSE=1 run_sup
check "failure explained on screen, in plain words" sh -c "grep -q \"The update didn't finish\" '$T/screen' && grep -q 'The download stopped. Check Wi-Fi' '$T/screen'"
check "khome comes back anyway" [ "$(count_calls)" = 2 ]

echo "30. Install: checks, boot job, restart"
setup ctl; rm -f "$T/us/khome/khome.cfg"
out="$(run_ctl install)"; echo "$out" | sed 's/^/     | /'
check "boot job copied" cmp -s "$T/us/khome/khome.conf" "$T/etc_upstart/khome.conf"
check "system files opened for writing, then closed again" sh -c "grep -q 'mntroot rw' '$T/syscalls' && tail -n 3 '$T/syscalls' | grep -q 'mntroot ro'"
check "existing khome build accepted without going online" sh -c "echo \"$out\" | grep -q 'khome v0.1.0 is ready'"
check "six numbered steps shown" sh -c "echo \"$out\" | grep -c '^\[[1-6]/6\]' | grep -q '^6\$'"
sleep 4; check "restarts into khome" sys_has "^reboot"
: >"$T/syscalls"; out="$(run_ctl install --no-restart)"
check "running it again changes nothing on the system partition" sh -c "! grep -q mntroot '$T/syscalls'"
check "says so" sh -c "echo \"$out\" | grep -q 'Already there'"
sleep 4; check "--no-restart doesn't restart" sh -c "! grep -q '^reboot' '$T/syscalls'"
touch "$T/us/KHOME_OFF" "$T/us/KHOME_RECOVERY"; mkdir -p "$T/varlocal/khome"; echo 3 >"$T/varlocal/khome/fails"; run_ctl install --no-restart >/dev/null
check "install clears KHOME_OFF, a Recovery request and the failure counter" sh -c "[ ! -e '$T/us/KHOME_OFF' ] && [ ! -e '$T/us/KHOME_RECOVERY' ] && [ ! -f '$T/varlocal/khome/fails' ]"
echo "broken" >"$T/etc_upstart/khome.conf"; run_ctl install --no-restart >/dev/null
check "a damaged boot job is repaired" cmp -s "$T/us/khome/khome.conf" "$T/etc_upstart/khome.conf"

echo "31. start / off / on / recovery / status / uninstall"
echo "start/running" >"$T/gui"; : >"$T/syscalls"
run_ctl start >/dev/null
check "start -> start -n khome (doesn't wait for the session)" sys_has "start -n khome"
check "start leaves the manual flag for the job" [ -f "$T/vartmp/khome.manual" ]
printf '#!/bin/sh\necho "start: Job is already running: khome"\nexit 1\n' >"$T/stubs/start"
rm -f "$T/vartmp/khome.manual"; run_ctl start >"$T/out"
check "start failure reported" grep -q "already running" "$T/out"
check "manual flag cleaned up" [ ! -f "$T/vartmp/khome.manual" ]
run_ctl off >/dev/null; check "off creates KHOME_OFF" [ -e "$T/us/KHOME_OFF" ]
run_ctl on >/dev/null; check "on removes KHOME_OFF" [ ! -e "$T/us/KHOME_OFF" ]
run_ctl recovery >/dev/null; check "recovery leaves a request for the next start" [ -e "$T/us/KHOME_RECOVERY" ]
run_ctl status | sed 's/^/     | /'
echo book >"$T/us/documents.epub"
run_ctl uninstall >/dev/null
check "boot job removed" [ ! -f "$T/etc_upstart/khome.conf" ]
check "state removed" [ ! -d "$T/varlocal/khome" ]
check "no stray requests left on the drive" [ ! -e "$T/us/KHOME_RECOVERY" ]
check "khome's files and the books left alone" sh -c "[ -f '$T/us/koreader/koreader.sh' ] && [ -f '$T/us/khome/bin/khome.sh' ] && [ -f '$T/us/documents.epub' ]"
: >"$T/syscalls"; run_ctl uninstall >/dev/null
check "uninstalling twice is harmless" sh -c "! grep -q mntroot '$T/syscalls'"

echo "32. Install refuses cleanly"
setup rootless; echo "console=ttyS0 androidboot.veritymode=enforcing" >"$T/cmdline"
run_ctl install >"$T/out"; check "locked ('rootless') Kindles refused" grep -q rootless "$T/out"; check "  (no boot job written)" [ ! -f "$T/etc_upstart/khome.conf" ]
setup nokor2; rm -rf "$T/us/koreader"
run_ctl install >"$T/out"; check "no khome build + offline: clear error" sh -c "grep -q \"Turn Wi-Fi on\" '$T/out' && grep -q \"couldn't be set up\" '$T/out'"
setup notroot; FAKE_UID=1000 run_ctl install >"$T/out"
check "not root: refused" sh -c "grep -q 'jailbroken' '$T/out' && [ ! -f '$T/etc_upstart/khome.conf' ]"
setup oldfw; rmdir "$T/etc_upstart"; run_ctl install >"$T/out"
check "firmware without upstart: refused" grep -q "too old" "$T/out"
setup missing; rm -f "$T/us/khome/bin/khomerecovery.sh"; run_ctl install >"$T/out"
check "incomplete copy: refused, names the file" sh -c "grep -q 'khomerecovery.sh' '$T/out' && [ ! -f '$T/etc_upstart/khome.conf' ]"
setup full; printf '#!/bin/sh\necho "Filesystem 1K-blocks Used Available Use%% Mounted on"\necho "fuse 6000000 5990000 10000 99%% /mnt/us"\n' >"$T/stubs/df"; chmod +x "$T/stubs/df"
run_ctl install >"$T/out"; check "drive almost full: refused before touching anything" sh -c "grep -q 'almost full' '$T/out' && [ ! -f '$T/etc_upstart/khome.conf' ]"
setup lockedfs; printf '#!/bin/sh\nexit 1\n' >"$T/stubs/mntroot"
run_ctl install >"$T/out"; check "system partition won't open: refused" grep -q "mntroot rw failed" "$T/out"

echo "33. Blocking Amazon's own software updates (same renames as Jobman)"
setup ota; mkdir -p "$T/usrbin"; echo a >"$T/usrbin/otaupd"; echo b >"$T/usrbin/otav3"
printf '#!/bin/sh\necho "chattr $*" >>"$FAKE_T/syscalls"\n' >"$T/stubs/chattr"; chmod +x "$T/stubs/chattr"
run_ctl ota status >"$T/out"
check "  reports state=allowed" grep -qx "state=allowed" "$T/out"
run_ctl ota block >"$T/out"
check "both programs renamed out of the way, nothing deleted" sh -c "[ ! -e '$T/usrbin/otaupd' ] && [ ! -e '$T/usrbin/otav3' ] && grep -q a '$T/usrbin/otaupd.bck' && grep -q b '$T/usrbin/otav3.bck'"
check "their jobs stopped first; system opened and closed again" sh -c "grep -q 'stop otaupd' '$T/syscalls' && grep -q 'stop otav3' '$T/syscalls' && grep -q 'mntroot rw' '$T/syscalls' && grep -q 'mntroot ro' '$T/syscalls'"
run_ctl ota status >"$T/out"; check "status: blocked, by khome" sh -c "grep -qx 'state=blocked' '$T/out' && grep -qx 'by=khome' '$T/out'"
: >"$T/syscalls"; run_ctl ota block >"$T/out"
check "blocking twice changes nothing" sh -c "grep -q 'already blocked' '$T/out' && ! grep -q mntroot '$T/syscalls'"
run_ctl ota allow >"$T/out"
check "allow puts both back" sh -c "grep -q a '$T/usrbin/otaupd' && grep -q b '$T/usrbin/otav3' && [ ! -e '$T/usrbin/otav3.bck' ]"
check "and starts their jobs again" sys_has "start -n otav3"
run_ctl ota block >/dev/null; touch "$T/etc_upstart/khome.conf"; run_ctl uninstall >"$T/out"
check "Uninstall undoes khome's own block (stock means stock) and says so" sh -c "[ -f '$T/usrbin/otav3' ] && grep -q 'allowed again' '$T/out'"
setup otajobman; mkdir -p "$T/usrbin"; echo a >"$T/usrbin/otaupd.bck"; echo b >"$T/usrbin/otav3.bck"; touch "$T/etc_upstart/khome.conf"
run_ctl ota status >"$T/out"; check "a block made by Jobman is seen, and not claimed" sh -c "grep -qx 'state=blocked' '$T/out' && grep -qx 'by=other' '$T/out'"
run_ctl uninstall >/dev/null
check "Uninstall leaves someone else's block alone" sh -c "[ -f '$T/usrbin/otav3.bck' ] && [ ! -e '$T/usrbin/otav3' ]"
setup otanone; mkdir -p "$T/usrbin"; run_ctl ota block >"$T/out"
check "no updater on this Kindle: clear refusal" grep -q "wasn't found" "$T/out"

echo
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
