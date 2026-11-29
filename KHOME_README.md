# khome starter files for this KOReader fork

Unzip this into the **root of the KOReader fork**. It only adds new paths; no upstream
file is overwritten:

    KHOME_PROMPT.md               the Claude Code prompt (paste it, or say "read KHOME_PROMPT.md")
    KHOME_README.md               this file
    plugins/khome.koplugin/       Kindle menu: Wi-Fi, device info, KPM apps, power, settings
    plugins/inkterm.koplugin/     terminal engine (vt.lua, pty.lua); UI not built yet (disabled stub)
    platform/kindle/khome/        boot job, supervisor, installer/updater, scriptlets, KUAL menu
    tools/khome-tests/            off-device tests (tools/ is already excluded from release zips)

Nothing here has run on a real Kindle yet. Off-device tests:

    sh tools/khome-tests/run_tests.sh                       # boot supervisor + installer (busybox)
    sh tools/khome-tests/run_plugin_tests.sh                # Kindle menu plugin (luajit, python3)
    sh tools/khome-tests/run_update_tests.sh <zips dir>     # updater, with KOReader v2026.07.1 kindlehf/kindlepw2 zips
    python3 tools/khome-tests/vt_compare.py plugins/inkterm.koplugin   # terminal engine vs pyte
    luajit tools/khome-tests/test_vt.lua plugins/inkterm.koplugin
    luajit tools/khome-tests/test_pty.lua plugins/inkterm.koplugin
    luajit tools/khome-tests/test_patch.lua platform/kindle/khome/patches/2-khome-power.lua
