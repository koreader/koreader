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
| `frontend/device/kindle/device.lua` | `Kindle:khomeRequest(action)` | "Open Recovery" and "Update khome" from the UI: leaves the request for the supervisor |
| `frontend/device/kindle/device.lua` | `hasOTAUpdates = no` | Upstream KOReader builds must never be offered or installed over khome; khome's updater (Settings > Updates) is the only one |
| `frontend/pluginloader.lua` | khome's plugins are on the built-in list; `KHOME_SAFE=1` loads built-in plugins only | Safe mode from Recovery, for one session, without touching settings |
| `frontend/userpatch.lua` | `KHOME_SAFE=1` skips user patches | Same |
| `tools/describe.sh` | Only upstream-style tags (`vYYYY.MM`) name the engine; fall back to `ENGINE_BASE` from `khome.version` | khome's own tags (`v1.2.3`) would otherwise be taken for KOReader versions and break `Version:getNormalizedVersion` |
| `Makefile` | `KHOME_VERSION`, `KHOME_RELEASE_REPO`; write `koreader/khome-version` next to `git-rev` | khome has its own version; `git-rev` stays the engine's so nothing that parses it changes |
| `make/kindle.mk` | Package is `khome-<build>-v<version>.zip` and also contains `khome/`, `documents/`, `extensions/khome` | A khome release is the whole thing in one zip |
| `platform/kindle/extensions/khome` | New symlink to `../khome/kual-extension` | Puts khome's KUAL menu in the release without copying it |
| `.github/workflows/release.yml`, `stable_to_ota.yml`, `doc_and_l10n_update.yml`, `push_or_pr.yml` | First job only runs when `github.repository == 'koreader/koreader'` | Upstream's release, OTA upload, translation and all-platform builds must not run (or publish) from this fork; khome has its own workflow, `.github/workflows/khome.yml` |
| `reader.lua` | In a khome session, skip the one-time "Documents will be rendered in color" notice (the setting is still turned on) | Jargon at the very first start, and a Kindle's screen type is known |
| `plugins/opds.koplugin/opdsbrowser.lua` | `OPDSBrowser:onReturn`: when `khome_single_catalog` is set, Back at a catalog's first page closes the browser | A free library opened from khome's Store tab returns to the Store, not to KOReader's list of catalogs |
