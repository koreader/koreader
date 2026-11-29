# Build khome in this KOReader fork: replace the Kindle interface entirely

> Paste this file into Claude Code, run from the root of this KOReader fork. The khome
> starter files are already unzipped into it (see §2). The product is called **khome**.

## 1. Mission

Turn a **jailbroken** Kindle into a device that never shows Amazon's interface. It
boots straight into khome: this KOReader fork, reshaped into a complete,
easy-to-use e-reader system with a home screen, library, ebook store (eBooks.com),
apps, terminal, and settings.

**One interface for everyone.** There are no beginner or advanced modes. Every feature
is available by default, and every feature is simple enough for someone who has never
used KOReader:
- Plain words, never jargon or file paths in the normal UI.
- One obvious way to do each thing, and big touch targets.
- Every screen has a clear back/close, and every setting has a one-line explanation.
- Powerful features (terminal, SSH, apps, plugins, Jobman, logs) are right there in
  the menus, organised so they never get in the way of reading.

Assume the user's Kindle is **already jailbroken**. khome's installer checks for root
and explains clearly if it's missing, but doesn't walk through jailbreaking.

## 2. What's already here

The khome starter files are unzipped into this repo. They come from an earlier
prototype that has **not** run on a real Kindle yet. All tests run off-device and pass.

| Path | What it is | Tests |
|---|---|---|
| `platform/kindle/khome/khome.conf` | upstart job (currently `start on framework_ready`) that runs the supervisor | |
| `platform/kindle/khome/bin/khome.sh` | supervisor: runs `koreader.sh --framework_stop` with `KHOME=1`; relaunches after crashes; boot-loop counter in `/var/local/khome`; kill switch `/mnt/us/KHOME_OFF`; app hand-off; update lock. Boot delay already set to 0. | `tools/khome-tests/run_tests.sh` (61) |
| `platform/kindle/khome/bin/khomectl.sh` | install / uninstall / start / on / off / update / check | (same) |
| `platform/kindle/khome/bin/khomeupdate.sh` | picks the Kindle build (kindlehf / kindlepw2 / kindle, same rules as `Kindle:otaModel`); installs/updates **khome releases** from `RELEASE_REPO`/`ASSET_PREFIX` (set in `khome.cfg`) with sha256 check, keeping settings and removing stale files. Version comparison still assumes KOReader-style tags (vYYYY.MM.P); change it with the versioning scheme (§4.7). | `run_update_tests.sh` (39; upstream KOReader v2026.07.1 zips stand in for khome builds) |
| `platform/kindle/khome/patches/2-khome-power.lua` | user patch: Reboot / Power off when `KHOME=1`. **Fold into core** (§4.7). | `test_patch.lua` (10) |
| `platform/kindle/khome/documents/*.sh` | Library scriptlets: khome, Install, Update, Check Versions, Uninstall | |
| `platform/kindle/khome/kual-extension/` | the same actions for KUAL on older jailbreaks | |
| `plugins/khome.koplugin` | "Kindle" menu: Wi-Fi, device info (model, serial, firmware, battery, storage, network), KPM app browser (reads KPM's sqlite db, runs `kpm -y …` in the background), terminal, khome settings, power, a "Kindle quick panel" Dispatcher action | `run_plugin_tests.sh` (50 ×2, mocked KOReader APIs) |
| `plugins/inkterm.koplugin/vt.lua`, `pty.lua` | terminal engine (VT100/xterm subset, pure Lua) and PTY via FFI. The UI isn't built yet, and `main.lua` is a disabled stub. | `vt_compare.py` (108 vs `pyte` incl. real vim/nano/less/vi sessions), `test_vt.lua` (26), `test_pty.lua` (10) |

Keep these tests green. Port the mocked plugin tests to real busted specs in
`spec/unit/` where possible, since this repo has the real KOReader modules.

## 3. Non-negotiables

1. **Never brick, never strand.**
   - Every boot path has an automatic way back.
   - All `/etc/upstart` changes are undone by Uninstall.
   - Never touch the bootloader, kernel or partitions.
   - Detect "rootless" Kindles (`androidboot.veritymode` in `/proc/cmdline`) and
     refuse cleanly.
2. **Respect DRM and store terms.**
   - Never strip, bypass or decrypt DRM.
   - Never integrate DeACSM, DeDRM or similar.
   - Don't scrape or automate a site whose terms forbid it (see §4.3).
3. **Fork hygiene, so upstream KOReader stays mergeable.**
   - khome code lives in its own places: `plugins/khome*.koplugin`,
     `plugins/inkterm.koplugin`, `platform/kindle/khome/`, `tools/khome-tests/`,
     `resources/khome/`.
   - Changes to KOReader core files are small and marked `-- khome:`. Prefer hooks
     and settings over rewrites.
   - Merge upstream regularly, and keep a `KHOME_CHANGES.md` listing every core
     change and why.
   - khome has its own version numbers (§4.7). Keep the upstream KOReader version
     visible as the "engine" version in About.
4. **Security.**
   - Store credentials with mode 600 outside the USB-visible area (e.g.
     `/var/local/khome/`), and never log them.
   - Use HTTPS with certificate checks.
   - Verify downloads with sha256.
5. Build and run anything from this repo freely. Ask me before running third-party
   binaries downloaded from the internet.

## 4. Workstreams

### 4.1 Boot straight into khome

- No countdown, and no Kindle home screen flashing. The boot delay default is already 0.
- Today the hook is `framework_ready`, so the Kindle UI starts and then gets stopped.
  Research the upstart graph (KindleModding wiki diagram from a PW6; `/etc/upstart`)
  and start khome **instead of** `lab126_gui`, keeping the services KOReader needs:
  powerd, wifid, cmd, deviced, lipc daemons, volumd/mtp. Jobman's
  `jobman_recovery.conf` is prior art: it starts on `mounted_userstore and
  display_ready and loaded_touch` and reorders `system_setup_after_shpm`.
- Safety without a visible delay:
  - After 3 failed boots the counter opens **Recovery**, a large-button FBInk menu:
    Start khome, Safe mode (no third-party plugins), USB file transfer, Kindle UI
    once, Uninstall khome, Jobman recovery.
  - Add a deliberate trigger that doesn't slow normal boots, e.g. a power-button
    pattern read from `/dev/input`, or a `RECOVERY` file on the drive.
- Acceptance:
  - A cold boot lands on khome home in no more time than the stock boot.
  - Killing KOReader 3 times brings up Recovery.
  - Deleting khome's files over USB brings back the stock UI.

### 4.2 USB transfer without the Kindle interface

- **MTP Kindles** (2024+ basic Kindle, 12th-gen Paperwhite, Colorsoft; Scribe since
  5.16.3) serve files while `/mnt/us` stays mounted. Make sure the `mtp` service
  keeps running under khome (`koreader.sh` SIGSTOPs `volumd`; check whether MTP needs
  it), and refresh the library when files change.
- **USB mass storage Kindles** can't export the drive while KOReader runs from it.
  Reuse KOReader's own pattern:
  - On Kobo, `MassStorage:start()` quits with **exit code 86**. Enable
    `canToggleMassStorage` for these Kindles (core change, `frontend/device/kindle/device.lua`).
  - Have the supervisor (running from `/var/tmp`) handle code 86: show an FBInk
    "Connected to computer: eject when done" screen, let `volumd` (or the gadget
    directly) export the drive, wait for eject/unplug, remount, relaunch, rescan.
- **Wi-Fi transfer:** a "Send books to this Kindle" page served from the device, with a
  QR code, for phones and for Macs without MTP software.
- Acceptance: on both kinds, plug in → copy → eject → the book is in the library, with no
  Kindle UI.

### 4.3 Store: eBooks.com, native-feeling

Verify these facts first; they may have changed:
- Most eBooks.com titles use **Readium LCP or Adobe DRM**, which KOReader can't open.
  eBooks.com also sells **DRM-free EPUB/PDF**, and has a DRM-free section.
- There's no public catalog/purchase API that I could find, only an **affiliate
  program** (deep links, ISBN lookup, add-to-cart links). Their Terms of Use require
  permission for other linking. The customer license forbids software that
  interferes with the site. Automated fetches are blocked by robots.txt.

So:
1. **Ask me first** whether we have, or should request, partner/API access. Draft the
   request email if not.
2. Build against a **provider interface**: `search`, `browse`, `book`,
   `purchaseHandoff`, `library`, `download`. Include a realistic mock provider for
   development and tests. Wire in eBooks.com only through an approved channel.
3. UX:
   - Store home (featured, new, bestsellers), search, categories.
   - **DRM-free only.** The store shows and sells only DRM-free titles; DRM titles never
     appear, since they can't be read here. If a title's DRM status is unclear, leave
     it out.
   - Book page with cover, blurb, price and format (EPUB/PDF, DRM-free).
   - **Buy** via a QR code that opens the exact book or checkout page on the user's phone
     (with our affiliate code if any). Never handle card details.
   - **My eBooks:** if permitted, sign in, list DRM-free purchases, and download them
     straight into the library with progress, then open them. Skip DRM purchases
     with a one-line note.
4. Until access is approved: curated DRM-free picks with QR purchase plus the Wi-Fi
   transfer page. Also preload DRM-free OPDS catalogs (Standard Ebooks, Project
   Gutenberg) so the Store is useful on day one.

### 4.4 Interface

- **khome's own interface.** No SimpleUI or other third-party UI plugins. Build it as
  khome plugins (e.g. `plugins/khome.koplugin` for system features and a
  `plugins/khomeui.koplugin` for home/navigation), using KOReader's widget toolkit and
  CoverBrowser's book-info cache for covers.
- It replaces KOReader's top menu and file manager as the main way around. Keep
  KOReader's reader menus inside a book, simplified where needed.
- It includes a home screen (continue reading, recent, new, collections, reading
  stats), a library (covers/list, sort, filter, series/author/collections, search), a
  status bar (time, Wi-Fi, battery, frontlight), and quick settings (frontlight,
  warmth, Wi-Fi, sleep).
- Bottom bar: **Home · Library · Store · Apps · Settings**.
- **First run:** language, Wi-Fi, time zone, reading font size, then a 3-screen tour.
  Under 2 minutes.
- **Settings** sections, in plain language:
  - Wi-Fi (scan, join, forget)
  - Display (frontlight, warmth, dark mode, refresh)
  - Reading
  - Sleep screen
  - Storage
  - Battery
  - **About this Kindle** (model, serial, firmware, khome/KOReader versions, Wi-Fi MAC/IP)
  - Updates
  - Backup & restore
  - **Apps & tools** (terminal, SSH, plugins, Jobman, logs)
  - Restart / Power off
- **Apps tab:** KPM apps (install, update, open, remove; icons and descriptions), the
  terminal, Jobman, and a plugin manager. All visible by default.
- e-ink design rules:
  - touch targets ≥ 9 mm, high contrast, no animation
  - partial refresh for small changes, full refresh periodically
  - errors are one sentence: what happened and what to do
  - font scaling across the whole UI
- Iterate with the SDL emulator (`./kodev build`, `./kodev run`) and screenshots
  before testing on hardware.

### 4.5 Apps, plugins, Jobman

- **Apps** (KPM) exists in `plugins/khome.koplugin`. Polish it. The `koreader`
  package is "managed by khome updates", so don't let KPM replace the running
  KOReader.
- **Plugin manager:** enable/disable, mark third-party plugins, install from a
  curated list (release zip + sha256), and safe mode.
- **Launch apps without the Kindle UI:**
  - Framebuffer apps (FBInk, SDL/fbdev, Slint) run directly from the supervisor while
    KOReader is stopped, and khome returns when they exit. Extend the existing
    hand-off from "Kindle UI" to "bare framebuffer".
  - For X11/GTK apps, research a minimal X session without the Kindle home screen.
    If that's not feasible, label them unsupported.
- **Jobman** (KindleTweaks; Rust/Slint; update blocking, environment update, battery
  health, SSH over USB/Wi-Fi, recovery) draws straight to the framebuffer, and its
  recovery mode runs before the Kindle UI exists. Launch it that way from khome, and
  surface its key functions in Settings with native khome screens where simple
  (e.g. update blocking via the `otaupd`/`otav3` renames). Credit Jobman.

### 4.6 Terminal (InkTerm), replacing kTerm

Build the UI on top of the finished `vt.lua` and `pty.lua`:
- **Rendering:** a full-screen widget that draws each cell with
  `RenderText:getGlyph` + `colorblitFrom` (keeps fallback glyphs on the grid), using
  DroidSansMono (`Font:getFace("infont", size)`). An off-screen `Blitbuffer`
  redraws dirty rows only.
- **Refresh:** debounced e-ink refresh ("fast" for echoes, "ui" for larger changes,
  periodic "full").
- **Keyboard:** `VirtualKeyboard` with the widget as its `inputbox` (`addChars`,
  `delChar`, `leftChar` … mapped to bytes). Add a key row: Esc, Tab, sticky Ctrl/Alt,
  arrows, keyboard toggle, and a menu (PgUp/PgDn/Home/End, F-keys, ^C ^D ^Z ^L, paste,
  font ±, restart shell, close). Physical keyboards work too.
- **Behaviour:** swipe for scrollback; colours as greys; `TERM=xterm` if terminfo has
  it, else `vt100`; `/bin/bash` if present, else `/bin/sh`; `HOME=/mnt/us`; `PATH`
  includes `/var/local/kmc/bin`. Add a Dispatcher action.

### 4.7 Build, package, install, update

- **Packaging:** extend `make/kindle.mk` so the Kindle release zip also contains:
  - `khome/` (from `platform/kindle/khome`, minus `documents/` and `kual-extension/`)
  - `documents/` with the scriptlets
  - `extensions/khome/` (from `kual-extension/`)

  Today `update-zip` runs `mkupdate … extensions`. Add `khome documents` and the
  symlinks in `update-prepare`. Keep `tools/` excluded, as it is today.
- **Fold** `2-khome-power.lua` into `frontend/device/kindle/device.lua`, gated on the
  khome session.
- **Brand:** logo/icons in `resources/khome/`, the name in About and the welcome
  screen, and the release asset names.
- **Updates are about khome, not KOReader.** A khome release is the whole thing:
  the KOReader engine from this fork plus khome's UI, plugins, scripts and assets.
  - **Versioning:** pick a khome scheme (recommended `vMAJOR.MINOR.PATCH`).
    - Tag releases with it.
    - Make `git-rev`/About show "khome 1.2.0 (engine: KOReader 2026.07)".
    - Update `khomeupdate.sh`'s version comparison and anything relying on
      `Version:getNormalizedVersion` (it expects vYYYY.MM).
    - Test the ordering.
  - **Release assets** are named `khome-<build>-<version>.zip` (`ASSET_PREFIX=khome`),
    built for kindlehf, kindlepw2 and kindle.
  - **One updater.** Repoint KOReader's OTA (`frontend/ui/otamanager.lua`) to
    khome's release channel, or replace it with khome's own updater. Upstream
    KOReader builds must never be offered or able to overwrite khome. Remove or
    redirect any "KOReader update" wording.
  - The build sets `RELEASE_REPO` and `ASSET_PREFIX` in `khome.cfg`.
  - **Updates screen:** "khome is up to date / Update to 1.3.0" with release
    notes, plus KPM app updates underneath. Checks happen in the background on
    Wi-Fi, with a gentle badge. Updates never run while a book is open without
    asking, and are resumable.
- **CI** (GitHub Actions):
  - build kindlehf, kindlepw2 and kindle
  - run busted specs and the `tools/khome-tests` suites
  - publish releases with sha256 sums and the OTA files
- **Install (jailbroken user):**
  1. Download one zip and copy its contents to the Kindle (Windows, Mac via OpenMTP,
     or Wi-Fi).
  2. Tap **Install khome** in the Library. A full-screen FBInk progress screen checks
     root, space and firmware, sets up the boot hook, and reboots into the welcome
     screen.
  3. The installer is idempotent and resumable.

  **Uninstall** restores the stock Kindle UI exactly and keeps the books.
- **Docs:** `docs/khome/INSTALL.md` (phone-friendly, with pictures, starting from a
  jailbroken Kindle), `USER_GUIDE.md`, `TROUBLESHOOTING.md` (every recovery path), and
  `ARCHITECTURE.md`.

## 5. Facts to rely on (Nov 2026; re-verify anything risky)

- **KOReader** latest stable is v2026.07.1. Kindle builds: `./kodev release
  kindlehf|kindlepw2|kindle|kindle-legacy` (`make/kindle*.mk`). Firmware 5.16.3+
  needs `kindlehf`.
- **`koreader.sh --framework_stop`** stops `lab126_gui` and SIGSTOPs `volumd`. Exit
  codes: 0 Exit, 85 restart (looped inside `koreader.sh`), 86 USB mass storage request
  (Kobo).
- **Plugins** get their own dir on `package.path` only while loading, so require local
  modules at file top.
- **User patches** go in `koreader/patches/` (`1-` early, `2-` after UIManager).
- **Homebrew:** current jailbreaks use **scriptlets** (`.sh` in `documents/`, headers
  `# Name:`, `# Author:`, `# Icon:`; stdout goes to FBInk) and **KPM**. KUAL doesn't
  run on firmware 5.19.3+.
- **KPM:**
  - CLI: `/var/local/kmc/bin/kpm [-y] {update|search|install|uninstall|upgrade|launch}`
  - DB: `/mnt/us/kmc/kpm/kpm.db` (tables `packages`, `artifacts`, `installed_packages`)
  - packages: `/mnt/us/kmc/kpm/packages/<id>/{install,launch,uninstall}.sh`
  - repo: `https://repo.kindlemodding.org/manifest.v2.json`
- **Device data:** serial in `/proc/usid`, firmware in `/etc/prettyversion.txt`. Key
  lipc services are `com.lab126.powerd` (`preventScreenSaver`, `battLevel`),
  `com.lab126.wifid` and `com.lab126.cmd` (`wirelessEnable`). See the KindleModding
  wiki.

## 6. How to work

1. Start by asking me, in one message:
   - the product name
   - which Kindles I'll test on
   - eBooks.com access status
   - whether I'll enable SSH on the Kindle (Jobman → SSH over USB/Wi-Fi) so you can
     test on real hardware
2. Write `CLAUDE.md` (architecture, conventions, build/test commands) and `PLAN.md`
   (milestones with acceptance criteria). Keep them current.
3. Milestones:
   1. Boot + Recovery + USB/MTP + Wi-Fi transfer.
   2. Packaging/CI + installer.
   3. Interface + Settings + welcome.
   4. Store (mock provider, then the real one once approved).
   5. Apps/plugins/Jobman/terminal.
   6. Polish, docs, release.
4. Tests in every change: busted specs (`./kodev test front`), the
   `tools/khome-tests` harnesses, and emulator screenshots for UI. Add a test for
   every bug fixed.
5. Keep an on-device checklist in `docs/khome/DEVICE_TEST.md`. If SSH is available, run
   it on the Kindle at each milestone. Never run destructive commands on the device
   without asking.
6. Small commits, clear messages, `CHANGELOG.md`, and `KHOME_CHANGES.md` for core edits.

## 7. Done means

On a jailbroken Kindle, a first-time user can:
1. Copy one folder and tap Install.
2. Land on khome's home screen without ever seeing Amazon's UI.
3. Join Wi-Fi, then find, buy (DRM-free) and read a book.
4. Move books over USB or Wi-Fi.
5. Update everything from one screen.
6. Recover from any failure without a computer.

The same user can also open the terminal, SSH in, manage apps and plugins, and launch
Jobman, all from the normal menus.
