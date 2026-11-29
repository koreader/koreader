# khome

khome is this KOReader fork reshaped into a complete e-reader system for **jailbroken
Kindles**: it boots instead of Amazon's interface and provides a home screen, library,
store, apps, terminal and settings. The full brief is `KHOME_PROMPT.md`; milestones and
their state are in `PLAN.md`; every edit to upstream KOReader files is listed in
`KHOME_CHANGES.md`.

## Where things live

| Path | What |
|---|---|
| `platform/kindle/khome/` | Device side, POSIX sh: upstart job, supervisor (`bin/khome.sh`), Recovery, installer (`khomectl.sh`), updater (`khomeupdate.sh`), scriptlets, KUAL menu |
| `plugins/khome.koplugin/` | System features: device info, Wi-Fi, KPM apps, power, updates, file transfer |
| `plugins/khomeui.koplugin/` | The interface: home, library, bottom bar, quick settings, Settings, first run. Also the shared UI kit (`khomekit.lua`) |
| `plugins/khomestore.koplugin/` | Store data: free catalogs (the only thing the Store tab shows today), plus a provider interface, DRM-free gate and mock provider kept for a future shop |
| `plugins/inkterm.koplugin/` | Terminal: `vt.lua` (engine), `pty.lua` (shell), UI |
| `resources/khome/` | Logo, icons |
| `tools/khome-tests/` | Off-device test suites and the emulator driver (never shipped) |
| `spec/unit/khome_*_spec.lua`, `inkterm_*_spec.lua` | busted specs against the real KOReader modules |
| `docs/khome/` | INSTALL, USER_GUIDE, TROUBLESHOOTING, ARCHITECTURE, DEVICE_TEST |

Everything else is upstream KOReader. **Keep it mergeable**: put khome code in the
places above; when a core file must change, keep the change small, mark each hunk with
a `-- khome:` (Lua) or `# khome:` (sh/make) comment, and add a line to
`KHOME_CHANGES.md`. Prefer hooks, events and settings over rewrites.

## Rules that are not negotiable

- **Never brick, never strand.** Every boot path has an automatic way back to a
  working device. Every `/etc/upstart` change is undone by Uninstall. Never touch the
  bootloader, kernel or partitions. Refuse on "rootless" Kindles
  (`androidboot.veritymode` in `/proc/cmdline`).
- **DRM and store terms.** Never strip, bypass or decrypt DRM; no DeACSM/DeDRM. Never
  scrape or automate a site whose terms forbid it. The store shows DRM-free titles only.
- **Security.** Credentials live in `/var/local/khome/` with mode 600, never in logs.
  HTTPS with certificate checks. Downloads are verified with sha256.
- Nothing in this repo has run on a real Kindle yet. Anything that touches the device
  is written defensively and listed in `docs/khome/DEVICE_TEST.md`.

## One interface for everyone

No beginner/advanced modes. Every string a user reads is plain language: no jargon, no
file paths, no package ids in the normal UI. One obvious way to do each thing. Every
screen has a clear back/close. Every setting has a one-line explanation. Errors are one
sentence: what happened and what to do. E-ink rules: touch targets at least 9 mm
(`khomekit.touch_size()`), high contrast, no animation, partial refresh for small
changes and a full refresh periodically, and everything scales with the UI font size.

## Conventions

- **Shell** is POSIX `sh` that must run under the Kindle's busybox ash: no bashisms, no
  GNU-only flags. Every device path is overridable by a `KHOME_*` environment variable
  so the script can run against a fake Kindle in tests.
- **Lua** follows KOReader style (4 spaces, `local X = require(...)` at file top,
  `_()` for every user-visible string, `T()` templates, no globals). A plugin's folder
  is only on `package.path` while that plugin loads, and is appended for good once all
  plugins have loaded, so: require a plugin's own modules at file top, and require
  another khome plugin's modules lazily inside functions. Module file names carry the
  plugin prefix (`khome_*.lua`, `khomeui_*.lua`, `khomestore_*.lua`, `inkterm_*.lua`)
  so they never collide.
- A khome session is `os.getenv("KHOME") == "1"` (set by the supervisor). Outside it
  (emulator, plain KOReader) every khome feature must degrade politely instead of
  failing: no Kindle-only calls without a check.
- Device facts (paths, lipc services) are in `KHOME_PROMPT.md` §5 and
  `docs/khome/ARCHITECTURE.md`.

## Build and test

The host has no build tools; everything runs in the `khome-dev` toolbox container:

```sh
toolbox run -c khome-dev sh -c 'cd <repo> && <command>'
```

| Command | What |
|---|---|
| `./kodev build` | Build the SDL emulator (needed for specs and screenshots) |
| `./kodev test -b front <name>` | Run `spec/unit/<name>_spec.lua` (name without `_spec.lua`) |
| `sh tools/khome-tests/run_all.sh` | Every off-device khome suite below, in one go |
| `sh tools/khome-tests/run_tests.sh` | Supervisor, Recovery, installer under busybox against a fake Kindle |
| `sh tools/khome-tests/run_plugin_tests.sh` | `khome.koplugin` with mocked KOReader APIs |
| `sh tools/khome-tests/run_update_tests.sh <zips>` | Updater against real release zips |
| `python3 tools/khome-tests/vt_compare.py plugins/inkterm.koplugin` | Terminal engine vs `pyte` |
| `luajit tools/khome-tests/test_vt.lua plugins/inkterm.koplugin` (also `test_pty.lua`) | Terminal engine and PTY |
| `sh tools/khome-tests/emu.sh [-o outdir] script.lua` | Drive the emulator headless: taps and screenshots (script helpers are documented in `tools/khome-tests/emu/2-khome-emu-driver.lua`) |
| `sh tools/khome-tests/emu.sh -e KHOME_LIBRARY_DIR=<dir> tools/khome-tests/emu/khomeui_tour.lua <dir>` | Walk the whole interface with assertions (also `khomeui_sections.lua`, and `khomeui_firstrun.lua` with `-e KHOME_FIRST_RUN=1`) |
| `./kodev release kindlehf` (also `kindlepw2`, `kindle`) | Kindle release zip. Needs the cross toolchain, which the owner does not want used locally: CI builds these. Check a zip with `tools/khome-tests/check_release_zip.sh` |

Every change comes with tests: a busted spec for Lua logic, a `tools/khome-tests` case
for shell, an emulator screenshot for UI. Every bug fixed gets a test. Look at the
screenshots: a UI change is not done until its screenshot has been read.

## Working agreements

- Work happens on the `khome` branch; `master` tracks upstream KOReader.
- Small commits with clear messages. User-visible changes go in `CHANGELOG.md`.
- Ask before running third-party binaries downloaded from the internet, and before
  anything destructive on a real device.
