# khome plan

Milestones from `KHOME_PROMPT.md` §6, with acceptance criteria and where each stands.
"Off-device" means proven by the test suites and the emulator. **Nothing has run on a
real Kindle yet**; every device-only check is listed in `docs/khome/DEVICE_TEST.md` and
a milestone is only *done* once its section there has been ticked on hardware.

Status words: **done** (on a device), **built** (code and off-device tests complete),
**partly** (some of it built), **not started**.

## Open questions for the owner

1. Which Kindles will be used for testing? (Decides which USB path and which build to
   prove first. Default so far: `kindlehf`, firmware 5.16.3+.)
2. eBooks.com: is there partner or affiliate access, or should the request in
   `docs/khome/EBOOKS_COM_REQUEST.md` be sent? Until then the Store shows the free
   catalogs and an empty curated list.
3. Will SSH be enabled on the test Kindle (Jobman, SSH over USB/Wi-Fi), so the device
   checklist can be run directly?
4. The Kindle cross-toolchain and KOReader's build container are third-party
   downloads: may they be used locally to build a real package? (CI already uses the
   container.)

## 1. Boot, Recovery, USB/MTP, Wi-Fi transfer: built

| Acceptance | State |
|---|---|
| A cold boot lands on khome home in no more time than stock | Built: the boot job holds `lab126_gui` back, so Amazon's interface never starts. Timing is a device check. |
| Killing khome 3 times brings up Recovery | Built and tested off-device (crash loop, reboot loop, counter across reboots). |
| Deleting khome's files over USB brings back the stock UI | Built and tested off-device. |
| Recovery: start, safe mode, USB, Kindle UI once, uninstall, Jobman | Built; tap zones and a scanning fallback. Touch mapping per model is a device check. |
| Deliberate trigger that doesn't slow boot | Built: five quick power-button presses, a `KHOME_RECOVERY` file, or Settings. |
| USB, mass-storage Kindles: plug in, copy, eject, book is in the library, no Kindle UI | Built: exit code 86, supervisor lends the drive through `volumd`. **Whether `volumd` exports without the framework is unproven** (research found conflicting reports); see DEVICE_TEST. |
| USB, MTP Kindles | Partly: `volumd` is left running and the session is flagged MTP. Detection and whether MTP keeps serving are device checks. Library refresh after an MTP copy is not wired yet. |
| Wi-Fi transfer page with QR code | Built and tested end to end in the emulator (curl and a real browser). |

## 2. Packaging, CI, installer: built

| Acceptance | State |
|---|---|
| Release zip contains `khome/`, `documents/`, `extensions/khome/` | Built; the packaging recipe was run on a mock tree and the result checked by `check_release_zip.sh`. A real cross-build has only been set up in CI. |
| Reboot/power-off patch folded into core | Built. |
| Own version, shown as "khome 1.2.0 (engine: KOReader 2026.07)" | Built (`khome.version`, `tools/khome-version.sh`, `khome_version.lua`). |
| One updater; upstream builds never offered | Built: KOReader's OTA is off on Kindle; `khomeupdate.sh` refuses anything that is not a khome release; sha256 mandatory; resumable. |
| Updates screen with release notes and a gentle badge | Partly: the logic (`khome_updates.lua`) and a plain menu entry exist; the designed screen comes with Settings (milestone 3). KPM app updates underneath: not started. |
| CI builds three Kindle targets, runs specs and suites, publishes releases with sha256 sums | Written (`.github/workflows/khome.yml`), **never run**: it needs a push. |
| Install: copy, tap Install, progress, reboot into welcome; idempotent | Built and tested off-device. The progress is the Library item's text output, not a custom full-screen drawing. |
| Uninstall restores stock exactly, keeps books | Built and tested off-device (only `/etc/upstart/khome.conf` is ever added). |

## 3. Interface, Settings, welcome: partly

| Acceptance | State |
|---|---|
| Own interface, no third-party UI plugins | In progress: UI kit, shell (status bar, five-tab bottom bar), Home, Library, quick settings. |
| Settings sections in plain language | Not started (waits for the UI kit). |
| First run: language, Wi-Fi, time zone, font size, 3-screen tour, under 2 minutes | Not started. |
| E-ink rules (9 mm targets, no animation, refresh policy, font scaling) | Part of the kit. |

## 4. Store: partly

| Acceptance | State |
|---|---|
| Provider interface, realistic mock, DRM-free only | Built and tested (135 specs). The DRM-free gate cannot be bypassed from the UI layer. |
| Store screens (home, search, categories, book page, QR buy, My eBooks) | Not started (waits for the UI kit). |
| eBooks.com through an approved channel | Blocked on question 2. Facts verified in Nov 2026 are in `docs/khome/ARCHITECTURE.md`. |
| Free catalogs preloaded | Built (presets); nothing calls `ensurePresets` until the Store tab exists. |

## 5. Apps, plugins, Jobman, terminal: partly

| Acceptance | State |
|---|---|
| Terminal (InkTerm) | Built and tested in the emulator (169 specs, scripted sessions with `vi` and `less`). |
| KPM apps | Starter code works behind the old menu; needs the Apps tab. |
| Plugin manager with curated list and safe mode | Safe mode built (Recovery). Manager screen and curated installs not started. |
| Framebuffer apps without the Kindle UI | Built in the supervisor (`fb:` requests). Nothing in the UI sends them yet. |
| X11/GTK apps | Built as a hand-off to the Kindle UI (`ui:` requests). A minimal X session is not researched further. |
| Jobman | Launch built (Recovery and `fb:jobman`). Native screens for its functions (update blocking, SSH) not started. |

## 6. Polish, docs, release: partly

| Item | State |
|---|---|
| `docs/khome/` INSTALL, TROUBLESHOOTING, ARCHITECTURE, DEVICE_TEST | Written for what exists. INSTALL has no pictures yet. |
| USER_GUIDE | Not started (waits for the interface). |
| Brand: logo and icons in `resources/khome/` | Not started. |
| Mocked plugin tests ported to busted | Not started (new code has busted specs; the starter's mocked suite still runs). |
| First release | Not started. |

## What "done" means (§7)

On a jailbroken Kindle a first-time user can: copy one folder and tap Install; land on
khome's home without ever seeing Amazon's UI; join Wi-Fi, then find, buy (DRM-free)
and read a book; move books over USB or Wi-Fi; update everything from one screen;
recover from any failure without a computer; and open the terminal, SSH in, manage
apps and plugins, and launch Jobman from the normal menus.
