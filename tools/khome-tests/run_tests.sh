#!/bin/sh
# Off-device tests for khome: runs the real scripts under busybox sh
# against a fake Kindle filesystem, a fake koreader.sh and stubbed system tools.
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO/platform/kindle/khome"
BASE=/tmp/khome-sim
PASS=0
FAIL=0

check() { # description, command...
    desc="$1"; shift
    if "$@"; then PASS=$((PASS + 1)); echo "  ok   $desc"; else FAIL=$((FAIL + 1)); echo "  FAIL $desc"; fi
}
count_calls() { [ -f "$T/calls" ] && wc -l <"$T/calls" | tr -d ' ' || echo 0; }
fails_val() { cat "$T/varlocal/khome/fails" 2>/dev/null || echo none; }

setup() { # plan lines...
    T="$BASE/$1"; shift
    rm -rf "$T"; mkdir -p "$T/us/koreader" "$T/varlocal" "$T/vartmp" "$T/etc_upstart" "$T/stubs"
    cp -r "$SRC" "$T/us/khome"
    printf 'BOOT_DELAY=0\nMAX_FAILS=3\nHEALTHY_AFTER=2\nRESTART_DELAY=0\n' >"$T/us/khome/khome.cfg"
    mkdir -p "$T/input"; : >"$T/input/event0"; : >"$T/input/event1"
    : >"$T/plan"
    for l in "$@"; do echo "$l" >>"$T/plan"; done
    # Fake koreader.sh. Plan line: "<exit code> <seconds to run> <none|reboot|devreboot>"
    cat >"$T/us/koreader/koreader.sh" <<'EOF'
#!/bin/sh
echo "args=$* KHOME=$KHOME" >>"$FAKE_T/calls"
line="$(head -n 1 "$FAKE_T/plan")"; sed -i 1d "$FAKE_T/plan"
set -- $line
touch "$FAKE_T/vartmp/fake_running"
sleep "${2:-0}"
rm -f "$FAKE_T/vartmp/fake_running"
case "${3:-none}" in
    reboot) echo reboot >"$FAKE_T/vartmp/khome.action" ;;
    handoff=*) echo "${3#handoff=}" >"$FAKE_T/vartmp/khome.handoff" ;;
    devreboot) kill -9 "$PPID"; exit 0 ;;  # whole device "reboots": supervisor dies too
esac
exit "${1:-0}"
EOF
    for s in mntroot eips; do printf '#!/bin/sh\necho "%s $*" >>"$FAKE_T/syscalls"\n' "$s" >"$T/stubs/$s"; done
    printf '#!/bin/sh\necho "initctl $*" >>"$FAKE_T/syscalls"\n[ -f "$FAKE_T/initctl_fail" ] && { echo "initctl: Job is already running: khome"; exit 1; }\nexit 0\n' >"$T/stubs/initctl"
    printf '#!/bin/sh\n[ "$1" = reader.lua ] && [ -f "$FAKE_T/vartmp/fake_running" ]\n' >"$T/stubs/pidof"
    printf '#!/bin/sh\nexit 6\n' >"$T/stubs/curl"
    # The scripts insist on root; pretend, so the suite also runs as a normal user.
    printf '#!/bin/sh\n[ "$1" = -u ] && { echo "${FAKE_UID:-0}"; exit 0; }\nexec /usr/bin/id "$@"\n' >"$T/stubs/id"
    printf '#!/bin/sh\necho "kpm $*" >>"$FAKE_T/kpmcalls"\nsleep "$(cat "$FAKE_T/kpm_sleep" 2>/dev/null || echo 0)"\n' >"$T/stubs/kpm"
    chmod +x "$T/stubs/"*
    echo "BOOT_IMAGE=/boot quiet" >"$T/cmdline"
    mkdir -p "$T/lib"; touch "$T/lib/ld-linux-armhf.so.3"
    echo "v2026.07.1" >"$T/us/koreader/git-rev"; echo "x /lib/ld-linux-armhf.so.3 x" >"$T/us/koreader/luajit"
}

run_sup() {
    env PATH="$T/stubs:$PATH" FAKE_T="$T" KHOME_US="$T/us" KHOME_VAR_LOCAL="$T/varlocal" \
        KHOME_VAR_TMP="$T/vartmp" KHOME_INPUT_GLOB="$T/input/event*" KHOME_KPM="$T/stubs/kpm" busybox sh "$T/us/khome/bin/khome.sh"
}
run_ctl() {
    env PATH="$T/stubs:$PATH" FAKE_T="$T" KHOME_US="$T/us" KHOME_VAR_LOCAL="$T/varlocal" \
        KHOME_VAR_TMP="$T/vartmp" KHOME_ETC_UPSTART="$T/etc_upstart" KHOME_CMDLINE="$T/cmdline" \
        KHOME_LIB_DIR="$T/lib" KHOME_CPUINFO=/dev/null KHOME_PRETTYVERSION=/dev/null \
        busybox sh "$T/us/khome/bin/khomectl.sh" "$@"
}

echo "1. Boot, user chooses Exit"
setup exit "0 0 none"; run_sup
check "KOReader launched once" [ "$(count_calls)" = 1 ]
check "launched in no-framework mode with KHOME=1" grep -q "args=--framework_stop KHOME=1" "$T/calls"
check "Kindle UI kept for this boot (stock flag)" [ -f "$T/vartmp/khome.stock" ]
check "failure counter back to 0" [ "$(fails_val)" = 0 ]

echo "2. framework_ready fires again after Exit (Kindle UI restarted)"
run_sup
check "no second launch" [ "$(count_calls)" = 1 ]

echo "3. Kill switch present at boot"
setup killsw "0 0 none"; touch "$T/us/KHOME_OFF"; run_sup
check "no launch" [ "$(count_calls)" = 0 ]

echo "4. Kill switch can be a folder (made from KOReader's file browser)"
setup killdir "0 0 none"; mkdir "$T/us/KHOME_OFF"; run_sup
check "no launch" [ "$(count_calls)" = 0 ]

echo "5. KOReader missing"
setup nokor; rm -f "$T/us/koreader/koreader.sh"; run_sup
check "exits quietly" grep -q "KOReader not found" "$T/us/khome/khome.log"

echo "6. Crash loop (3 quick crashes)"
setup crash "139 0 none" "139 0 none" "139 0 none" "0 0 none"; run_sup
check "exactly 3 launches" [ "$(count_calls)" = 3 ]
check "autostart switched off" [ -e "$T/us/KHOME_OFF" ]
check "message shown on screen" grep -q "^eips" "$T/syscalls"
check "next boot does nothing" sh -c "true"; run_sup; check "  (still 3 launches)" [ "$(count_calls)" = 3 ]

echo "7. One crash, then fine, then Exit"
setup onecrash "1 0 none" "0 0 none"; run_sup
check "2 launches" [ "$(count_calls)" = 2 ]
check "autostart still on" [ ! -e "$T/us/KHOME_OFF" ]
check "counter 0" [ "$(fails_val)" = 0 ]

echo "8. Crashes spread out by healthy runs don't trip"
setup spread "139 3 none" "139 3 none" "139 3 none" "139 3 none" "0 0 none"; run_sup
check "5 launches (healthy runs reset counter)" [ "$(count_calls)" = 5 ]
check "autostart still on" [ ! -e "$T/us/KHOME_OFF" ]

echo "9. Boot loop: device reboots while KOReader starts, 3 boots in a row"
setup bootloop "0 0 devreboot" "0 0 devreboot" "0 0 devreboot" "0 0 none"
run_sup; run_sup; run_sup
check "3 launches" [ "$(count_calls)" = 3 ]
check "counter persisted at 3" [ "$(fails_val)" = 3 ]
run_sup
check "4th boot: no launch" [ "$(count_calls)" = 3 ]
check "4th boot: autostart switched off" [ -e "$T/us/KHOME_OFF" ]

echo "10. Reboot from KOReader's menu"
setup reboot "0 0 reboot"; run_sup
check "not treated as 'go to Kindle UI'" [ ! -f "$T/vartmp/khome.stock" ]
check "counter 0" [ "$(fails_val)" = 0 ]
check "logged" grep -q "Leaving the reboot to the device" "$T/us/khome/khome.log"

echo "11. Manual start from the Kindle UI ignores KHOME_OFF and the stock flag"
setup manual "0 0 none"; touch "$T/us/KHOME_OFF" "$T/vartmp/khome.stock" "$T/vartmp/khome.manual"; run_sup
check "launched" [ "$(count_calls)" = 1 ]
check "manual flag consumed" [ ! -f "$T/vartmp/khome.manual" ]

echo "12. Already running"
setup running "0 0 none"; touch "$T/vartmp/fake_running"; run_sup
check "no second copy" [ "$(count_calls)" = 0 ]

echo "13. Bad values in khome.cfg fall back to defaults"
setup badcfg "0 0 none"; printf 'BOOT_DELAY=abc\nMAX_FAILS=0\nHEALTHY_AFTER=\nRESTART_DELAY=x\n' >"$T/us/khome/khome.cfg"; run_sup
check "still runs" [ "$(count_calls)" = 1 ]

echo "13b. Boot delay with no input: KOReader starts"
setup notap "0 0 none"; printf 'BOOT_DELAY=2\nHEALTHY_AFTER=2\n' >"$T/us/khome/khome.cfg"; run_sup
check "launched after the delay" [ "$(count_calls)" = 1 ]
check "countdown shown on screen" grep -q "switching to KOReader" "$T/syscalls"

echo "13c. Tap during the boot delay keeps the Kindle UI"
setup tap "0 0 none"; printf 'BOOT_DELAY=2\n' >"$T/us/khome/khome.cfg"
printf '0123456789abcdef' >"$T/input/event1"; run_sup
check "no launch" [ "$(count_calls)" = 0 ]
check "Kindle UI kept for this boot" [ -f "$T/vartmp/khome.stock" ]
check "logged which device" grep -q "Input on event1" "$T/us/khome/khome.log"
check "counter untouched" [ "$(fails_val)" = none ]

echo "13d. TAP_TO_SKIP=0 ignores input"
setup notapcfg "0 0 none"; printf 'BOOT_DELAY=1\nTAP_TO_SKIP=0\n' >"$T/us/khome/khome.cfg"
printf '0123456789abcdef' >"$T/input/event1"; run_sup
check "launched" [ "$(count_calls)" = 1 ]

echo "13e. Open an app from KOReader (hand-off); app runs in the foreground, then back to KOReader"
setup handoff_fg "0 0 handoff=kterm" "0 0 none"; printf 'BOOT_DELAY=0\nHANDOFF_DELAY=0\n' >"$T/us/khome/khome.cfg"
echo 6 >"$T/kpm_sleep"; run_sup
check "kpm launch kterm" grep -q "kpm launch kterm" "$T/kpmcalls"
check "KOReader relaunched after kTerm closed" [ "$(count_calls)" = 2 ]
check "hand-off file consumed" [ ! -f "$T/vartmp/khome.handoff" ]

echo "13f. Hand-off to an app that detaches: stay on the Kindle UI"
setup handoff_bg "0 0 handoff=kterm" "0 0 none"; printf 'BOOT_DELAY=0\nHANDOFF_DELAY=0\n' >"$T/us/khome/khome.cfg"
run_sup
check "launched once, then stayed on the Kindle UI" sh -c "[ \$(wc -l <'$T/calls') = 1 ] && [ -f '$T/vartmp/khome.stock' ]"

echo "13g. Malformed hand-off request is ignored"
setup handoff_bad "0 0 handoff=kterm;reboot" "0 0 none"; printf 'BOOT_DELAY=0\nHANDOFF_DELAY=0\n' >"$T/us/khome/khome.cfg"
run_sup
check "nothing launched" [ ! -f "$T/kpmcalls" ]
check "treated as a normal exit" [ -f "$T/vartmp/khome.stock" ]

echo "13h. KOReader update in progress: don't start"
setup locked "0 0 none"; touch "$T/vartmp/khome.updating"; run_sup
check "no launch" [ "$(count_calls)" = 0 ]

echo "14. khomectl install / start / off / on / status / uninstall"
setup ctl
out="$(run_ctl install)"; echo "$out" | sed 's/^/     | /'
echo "$out" >"$T/install_out"
check "boot job copied" cmp -s "$T/us/khome/khome.conf" "$T/etc_upstart/khome.conf"
check "rootfs remounted rw then ro" sh -c "grep -q 'mntroot rw' '$T/syscalls' && grep -q 'mntroot ro' '$T/syscalls'"
check "KOReader patch copied" cmp -s "$T/us/khome/patches/2-khome-power.lua" "$T/us/koreader/patches/2-khome-power.lua"
check "existing KOReader kept when offline" grep -q "offline" "$T/us/khome/khome.log"
run_ctl start >/dev/null
check "start -> initctl start khome" grep -q "initctl start khome" "$T/syscalls"
check "start leaves manual flag for the job" [ -f "$T/vartmp/khome.manual" ]
touch "$T/initctl_fail"; rm -f "$T/vartmp/khome.manual"; run_ctl start >"$T/out"
check "start failure reported" grep -q "already running" "$T/out"
check "manual flag cleaned up" [ ! -f "$T/vartmp/khome.manual" ]
rm -f "$T/initctl_fail"
run_ctl off >/dev/null; check "off creates KHOME_OFF" [ -e "$T/us/KHOME_OFF" ]
run_ctl on >/dev/null; check "on removes KHOME_OFF" [ ! -e "$T/us/KHOME_OFF" ]
run_ctl status | sed 's/^/     | /'
mkdir -p "$T/us/koreader/plugins/khome.koplugin"; echo bundled >"$T/us/koreader/plugins/khome.koplugin/main.lua"
echo "-- edited patch" >>"$T/us/koreader/patches/2-khome-power.lua"
run_ctl uninstall >/dev/null
check "boot job removed" [ ! -f "$T/etc_upstart/khome.conf" ]
check "user-edited patch left alone" [ -f "$T/us/koreader/patches/2-khome-power.lua" ]
check "state removed" [ ! -d "$T/varlocal/khome" ]
check "bundled plugin left alone" [ -f "$T/us/koreader/plugins/khome.koplugin/main.lua" ]
check "KOReader itself left installed" [ -f "$T/us/koreader/koreader.sh" ]

echo "15. Install refuses on rootless Kindles and without KOReader"
setup rootless; echo "console=ttyS0 androidboot.veritymode=enforcing" >"$T/cmdline"
run_ctl install >"$T/out"; check "rootless refused" grep -q rootless "$T/out"; check "  (no boot job written)" [ ! -f "$T/etc_upstart/khome.conf" ]
setup nokor2; rm -rf "$T/us/koreader"
run_ctl install >"$T/out"; check "no KOReader + offline: clear error" sh -c "grep -q \"Turn Wi-Fi on\" '$T/out' && grep -q \"couldn't be set up\" '$T/out'"

echo
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
