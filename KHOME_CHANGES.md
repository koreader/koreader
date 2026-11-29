# Changes to upstream KOReader files

khome keeps its own code in its own places (see `CLAUDE.md`). This file lists every
edit to a file that comes from upstream KOReader, so merges stay easy: when a merge
conflicts, this is the list of what must survive. Every hunk is marked `khome:` in
the source. Keep this file current.

| File | Change | Why |
|---|---|---|
| `.gitignore` | Un-ignore `platform/kindle/khome/bin/` and `tools/khome-tests/emu/` | Upstream ignores every `bin/` and `emu*`; these two hold khome sources |
| `platform/kindle/koreader.sh` | With `KHOME=1`: don't `stop lab126_gui` before starting, don't `start lab126_gui` on exit | The khome supervisor owns the Kindle UI (held back at boot); restarting it after every exit would flash Amazon's interface and fight the supervisor |
| `platform/kindle/koreader.sh` | With `KHOME_USB=mtp`: don't SIGSTOP `volumd` | On Kindles that serve files over MTP nothing is taken away from us, and stopping `volumd` may stop file transfer |
| `frontend/device/kindle/device.lua` | `isKhomeSession`; `canReboot`/`canPowerOff` and `Kindle:reboot()`/`powerOff()` in a khome session (replaces the old `2-khome-power.lua` user patch) | With the Kindle UI gone there is no other way to restart or power off; the action is announced to the supervisor through `/var/tmp/khome.action` |
| `frontend/device/kindle/device.lua` | `canToggleMassStorage` when `KHOME_USB=storage`; offer it on plug-in (`khome_usb_ask_on_plug`), withdraw on unplug | Lets KOReader's own "USB storage" flow (quit with exit code 86) work on Kindles; the supervisor lends the drive |
| `frontend/device/kindle/device.lua` | `Kindle:khomeRequestRecovery()` | "Open Recovery" from the UI |
| `frontend/pluginloader.lua` | khome's plugins are on the built-in list; `KHOME_SAFE=1` loads built-in plugins only | Safe mode from Recovery, for one session, without touching settings |
| `frontend/userpatch.lua` | `KHOME_SAFE=1` skips user patches | Same |
