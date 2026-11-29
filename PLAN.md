# khome plan

Milestones from `KHOME_PROMPT.md` §6, with acceptance criteria and where each stands.
"Off-device" means proven by the test suites and the emulator. **Nothing has run on a
real Kindle yet**; every device-only check is listed in `docs/khome/DEVICE_TEST.md` and
a milestone is only *done* once its section there has been ticked on hardware.

Status words: **done** (on a device), **built** (code and off-device tests complete),
**partly** (some of it built), **not started**.

## Decisions from the owner (2026-11-28)

1. Test target: the default, `kindlehf` (firmware 5.16.3+) first; `kindlepw2` and
   `kindle` are kept building.
2. eBooks.com is **left out for now**: the Store offers free sources only (the owner's
   decision later the same day). The provider interface and the mock stay for a future
   shop; the unsent request draft is kept in `docs/khome/EBOOKS_COM_REQUEST.md`.
3. No SSH on the test Kindle: everything is tested off-device, and the owner runs
   `docs/khome/DEVICE_TEST.md` by hand.
4. The Kindle cross-toolchain and KOReader's build container are **not** to be used
   locally. Real packages are built by CI only.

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
| Updates screen with release notes and a gentle badge | Built (Settings, Updates; "New" badge on the Settings row). KPM app updates are in the Apps tab, not underneath. |
| CI builds three Kindle targets, runs specs and suites, publishes releases with sha256 sums | Written (`.github/workflows/khome.yml`), **never run**: it needs a push. |
| Install: copy, tap Install, progress, reboot into welcome; idempotent | Built and tested off-device. The progress is the Library item's text output, not a custom full-screen drawing. |
| Uninstall restores stock exactly, keeps books | Built and tested off-device (only `/etc/upstart/khome.conf` is ever added). |

## 3. Interface, Settings, welcome: built

| Acceptance | State |
|---|---|
| Own interface, no third-party UI plugins | Built: UI kit, shell (status bar, five-tab bar, page stack), Home, Library, quick settings. Walked through in the emulator by `khomeui_tour.lua`. |
| Settings sections in plain language | Built: all eleven sections, every row with a one-line explanation (`khomeui_sections.lua`). Few reading settings are surfaced; the rest stay in the book's own menu. |
| First run: language, Wi-Fi, time zone, font size, 3-screen tour | Built (`khomeui_firstrun.lua`). Time zone is a fixed offset the user picks, with no daylight-saving rules. khome's own strings are English only, so the language step changes KOReader's strings. |
| E-ink rules (9 mm targets, no animation, refresh policy, font scaling) | Built into the kit; real refresh behaviour is a device check. |
| Tests | Specs cover the screens' logic (`khomeui_logic`) and the list maths, library scanner, sort, filter, search and groups (`khomeui_books`); the three emulator walkthroughs cover the screens themselves. |

## 4. Store: built, free sources only

| Acceptance | State |
|---|---|
| Free catalogs preloaded and useful on day one | Built: the Store tab lists the free libraries and opens them in the catalog browser; Wi-Fi and USB transfer are one tap away. |
| Provider interface, realistic mock, DRM-free gate | Built and tested, unused by the Store tab for now (no shop is connected). |
| Shop screens (search, book page, QR buy, My eBooks) | Not built: there is no shop. They return with a shop. |
| Catalogs | Project Gutenberg, Standard Ebooks (needs a patron login), and libraries in Polish, Spanish and French. The last three answered when checked on 2026-11-28; Project Gutenberg was down for maintenance then, so its address is unverified. |
| Back from a library | Returns to the Store tab (a marked hook in the catalog browser). Covered by a spec, not yet tried against a live catalog. |
| Kindle Store books | Counted during the library scan and explained (Home when empty, Library's count line, Settings, Storage) instead of silently missing. They are not listed one by one. |

## 5. Apps, plugins, Jobman, terminal: mostly built

| Acceptance | State |
|---|---|
| Terminal (InkTerm) | Built and tested in the emulator. |
| KPM apps | Built: Apps tab lists, installs, updates, opens and removes; `koreader` is "Part of khome". The actions still use the starter's plain result dialogs. |
| Plugin manager | Partly: add-ons on/off and safe mode are built. Marking third-party add-ons and installing from a curated list are not. |
| Framebuffer apps without the Kindle UI | Built in the supervisor; only Jobman uses it from the UI. KPM apps still open through the Kindle UI. |
| X11/GTK apps | Hand-off to the Kindle UI. No minimal X session. |
| Jobman | Launch built (Apps, Settings, Recovery). Native screen for update blocking built (Settings, Updates). SSH is left to Jobman. |

## 6. Polish, docs, release: partly

| Item | State |
|---|---|
| `docs/khome/` INSTALL, USER_GUIDE, TROUBLESHOOTING, ARCHITECTURE, DEVICE_TEST | Written. No pictures yet. |
| Brand: logo and icons in `resources/khome/` | Logo (`logo.svg`, a house with an open book) on the welcome and About screens, plus tab icons. The text-only boot message and Recovery don't show it. |
| Small extras | Dictionary download and "Connect to Calibre" are one tap away in Settings; both open the reading engine's own screens. |
| Automatic time | Built (`khome_time.lua`): set from the internet whenever Wi-Fi connects, at most every six hours, with a toggle and "Set the time now" in Settings, Display. Untested for real: it needs root and the Kindle's `ntpdate`, so off-device only the command choice, the schedule and the failure path are covered. |
| Mocked plugin tests ported to busted | Partly (KPM, versions, system). The starter's mocked suite still runs. |
| CI | Written, never run (nothing has been pushed). |
| First release | Not started. Needs a device pass of `DEVICE_TEST.md` first. |

## What "done" means (§7)

On a jailbroken Kindle a first-time user can: copy one folder and tap Install; land on
khome's home without ever seeing Amazon's UI; join Wi-Fi, then find, buy (DRM-free)
and read a book; move books over USB or Wi-Fi; update everything from one screen;
recover from any failure without a computer; and open the terminal, SSH in, manage
apps and plugins, and launch Jobman from the normal menus.
