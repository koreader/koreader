# khome architecture

How khome is put together, and the device facts it relies on. Facts marked *verified*
were checked against sources in November 2026; facts marked *unproven* are assumptions
that `DEVICE_TEST.md` must settle on real hardware.

## The pieces

```
upstart ── khome.conf (task, "start on starting lab126_gui")
             └─ khome.sh  the supervisor, runs from /var/tmp/khome
                  ├─ koreader.sh --framework_stop   (KHOME=1)  →  reader.lua + plugins
                  ├─ khomerecovery.sh   Recovery menu (FBInk)
                  ├─ khomeupdate.sh     the one updater
                  ├─ USB lending        (exit code 86)
                  └─ app hand-off       (fb:<id>, ui:<id>, Jobman)
```

| On the Kindle | From | What |
|---|---|---|
| `/etc/upstart/khome.conf` | `platform/kindle/khome/khome.conf` | The only file khome adds outside the user storage. Removed by Uninstall. |
| `/mnt/us/khome/bin/*.sh` | `platform/kindle/khome/bin/` | Supervisor, library, Recovery, installer, updater |
| `/mnt/us/khome/release.cfg` | written by the build | Update channel. Replaced by every update. |
| `/mnt/us/khome/khome.cfg` | copied once from `khome.cfg.sample` | The user's settings. Never shipped, never replaced. |
| `/mnt/us/khome/khome.log` | | Supervisor, installer and updater log (trimmed to 300 lines) |
| `/mnt/us/koreader/` | this fork | The reading engine and khome's plugins. `git-rev` is the engine version, `khome-version` is khome's. |
| `/mnt/us/documents/khome*.sh` | `platform/kindle/khome/documents/` | Library items (scriptlets): khome, Install, Update, Check Versions, Uninstall |
| `/mnt/us/extensions/khome/` | `platform/kindle/khome/kual-extension/` | The same for KUAL on older jailbreaks |
| `/var/local/khome/` | | State that must survive reboots: the failed-start counter, store session (mode 600) |
| `/var/tmp/khome/`, `/var/tmp/khome.*` | | Script copies, FBInk copy, flags for this boot (tmpfs: gone after a reboot) |

## Boot

*Verified* (PW4 5.13.2 rootfs dump, the KindleModding PW6 diagram, Jobman's source):

- Kindles run **upstart 0.6.6**. There are no `.override` files and no `manual` stanza,
  and a job cannot be shadowed: the job name is the file name in `/etc/upstart`.
- `lab126` starts the daemons KOReader needs (`powerd`, `deviced`, `wifid`, `cmd`,
  `volumd`, and `mtp` on newer models). X and `blanket` come later, then `lab126_gui`,
  which is a collapse point: `kb`, `pillow`, `framework` (the Java UI), and on newer
  firmware the home app, all hang off it. `stop lab126_gui` stops those and nothing else.
- Jobman's recovery hooks much earlier (`mounted_userstore and display_ready and
  loaded_touch`) by deleting the `start on` line of `system_setup_after_shpm.conf`, and
  restarts the boot chain itself afterwards.

khome's hook is different, and edits no stock file: `khome.conf` is a **task** that
starts on **`starting lab126_gui`**. Upstart blocks the job that emitted `starting`
until every task started by that event has finished. So:

- While the supervisor runs, the Kindle's interface is held back: it has not started,
  so it never flashes on screen. Everything KOReader needs is already up.
- The moment the supervisor ends (khome's files are gone, `KHOME_OFF` exists, "Kindle
  screen" was chosen, Recovery timed out), the stock boot simply continues.
- `stop lab126_gui` while it is held back would wait on us while we wait on it. The
  supervisor therefore only stops it when `status lab126_gui` says `start/running`
  (the case after a manual start from the Kindle's interface), and the tests fail on
  any attempt to stop it while held.
- An app that needs the Kindle's interface, asked for while it is held back, makes the
  supervisor exit and leave a helper behind (`khome.sh --resume-app`), which opens the
  app and then asks upstart for khome again.

*Unproven:* that nothing in newer firmware reboots or shows a repair screen because
`lab126_gui` sits in `starting` for hours (the 5.13.2 monitors only fire on failed
stops); that the boot splash stops drawing; behaviour on the Colorsoft, where X and
`blanket` are reported to keep writing to the screen.

Inside KOReader, `STOP_FRAMEWORK=yes` makes `frameworkStopped()` register
`com.lab126.kaf frameworkStarted=1` and unload blanket's `splash` and `screensaver`
modules. *Verified:* without that, `powerd` ignores the power button.

## Never strand: the ways back

| Situation | What happens |
|---|---|
| khome crashes | Started again after `RESTART_DELAY` seconds |
| `MAX_FAILS` failed starts in a row, counted across reboots in `/var/local/khome/fails` | Recovery |
| khome is up but unusable | Five power-button presses in eight seconds (counted from `powerd`'s `goingToScreenSaver`/`outOfScreenSaver` events) stop it and open Recovery |
| Recovery ignored for `RECOVERY_TIMEOUT` seconds, or it cannot be drawn | The Kindle's interface starts |
| A file or folder `KHOME_RECOVERY` (or `RECOVERY`) on the drive | Recovery at the next start |
| A file or folder `KHOME_OFF` on the drive | The Kindle boots stock; khome only from its Library item |
| The `khome` or `koreader` folder is deleted | The boot job does nothing: stock boot |
| khome's own shell library is missing | The supervisor asks for the Kindle's interface and exits |

A start counts as healthy after `HEALTHY_AFTER` seconds; that resets the counter.

Recovery (`khomerecovery.sh`) draws with FBInk's built-in font, in text rows, so it
needs no fonts or images. With FBInk's grid known it uses tap zones; otherwise (only
`eips`) the highlight moves down the list and any tap or button chooses. Touches are
read by `dd` from every `/dev/input/event*` and decoded with `od` and `awk`: only real
presses count, so a chattering sensor cannot choose anything.

*Unproven:* that touch coordinates equal screen pixels on every model (KOReader lists
quirks for some); that 16-byte input events are right for every kernel
(`KHOME_EVENT_SIZE` overrides it).

## Safe mode

`KHOME_SAFE=1` for one session: only built-in plugins load (khome's own are on the
built-in list) and user patches are skipped. Nothing is written to settings.

## USB

- **Mass-storage Kindles** cannot export the drive while KOReader runs from it.
  KOReader's own flow is reused: `Device:canToggleMassStorage()` is true in a khome
  session with `KHOME_USB=storage`, `MassStorage:start()` quits with **exit code 86**,
  and the supervisor wakes `volumd` (`SIGCONT`), explains on screen, and waits for the
  drive to leave `/proc/mounts` and come back.
  *Unproven and the biggest open risk:* that `volumd` exports the drive by itself with
  the framework stopped. KOReader SIGSTOPs it precisely because it does (issue #3220),
  but one report from a Kindle with X removed says it does nothing. If it does not, the
  fallback is to show the Kindle's interface for the duration.
- **MTP Kindles** serve files while the drive stays mounted. The supervisor detects
  them by an `mtp` job in `/etc/upstart` (or `USB_MODE=mtp`), tells KOReader
  (`KHOME_USB=mtp`), and `koreader.sh` then leaves `volumd` alone.
  *Unproven:* the detection, and that MTP keeps serving without the framework.
- **Wi-Fi:** `khome_transfer.lua` is a small non-blocking HTTP server polled from
  KOReader's event loop, alive only while its screen is open. Uploads stream to disk.
  Every request that changes anything needs the session's 80-bit token (in the QR code
  as a URL fragment). File names are sanitised and limited to book types; nothing is
  overwritten; the firewall port is opened for the session only.

## Versions and updates

- khome's version is `khome.version` plus tags `vMAJOR.MINOR.PATCH`
  (`tools/khome-version.sh`). The engine version stays KOReader's (`tools/describe.sh`
  matches only `vYYYY.MM` tags), so nothing that parses `git-rev` changes.
- A release is `khome-<build>-v<version>.zip` for `kindlehf`, `kindlepw2` and `kindle`,
  plus `sha256sums.txt`, published by `.github/workflows/khome.yml` on a tag.
- `khomeupdate.sh` is the only updater. It picks the build like `Kindle:otaModel`,
  refuses tags that are not khome releases and zips that are not khome packages,
  requires a published sha256, resumes partial downloads, unpacks over the existing
  folders and removes files the new version no longer ships. KOReader's OTA is off on
  Kindle.
- From the UI, `Device:khomeRequest("update")` leaves a request and quits; the
  supervisor runs the updater with progress on screen, then re-executes itself from the
  new version's scripts.

## The clock

Without the Kindle's interface nothing keeps the time right. `khome_time.lua` runs the
device's NTP tool (`ntpdate` on Kindles, busybox `ntpd` elsewhere) in the background
when Wi-Fi connects, at most every six hours, with a 30-second watchdog; on success it
writes the hardware clock and calls the Kindle's `setdate`. The time zone is a fixed
offset the user picks (`khome_utc_offset`), applied to the process through `TZ` at
every start: there is no time zone database to use, so no daylight-saving rules.

## Interface and plugins

| Plugin | Role |
|---|---|
| `khome.koplugin` | System features and their logic: device info, Wi-Fi, KPM, power, versions and updates, Wi-Fi transfer |
| `khomeui.koplugin` | The interface: UI kit, shell (status bar, bottom bar), Home, Library, Settings, first run |
| `khomestore.koplugin` | Store data layer: providers behind a facade that only ever returns provably DRM-free titles |
| `inkterm.koplugin` | Terminal: VT engine, PTY, screen and keys |

Plugins talk through KOReader events (`KhomeLibraryChanged`, `KhomeShowTab`,
`KhomeHome`, `khomeWifiTransfer`, `InkTermOpen`) and through `ui.<plugin name>`.

## Store

The Store offers **free sources only** (the owner's decision): the Store tab lists free
libraries from `khomestore_opds.lua` and opens them in KOReader's catalog browser.
No shop is connected and nothing is bought. The provider interface, the DRM-free gate
and the mock provider remain for a future shop; the eBooks.com placeholder was removed.

## Store facts (verified November 2026, from search excerpts; re-read before relying on them)

These are kept for the day a shop is connected.

- eBooks.com uses Readium LCP and Adobe DRM; publishers default to DRM. It also sells
  DRM-free EPUB/PDF (`/en-us/drm-free/`), shown on a book page as "drm free" or
  "drm free, digitally watermarked".
- No public catalog, purchase or library API, and no OPDS feed. Affiliates are offered
  an undocumented API for cover, description and price.
- The affiliate program is run in-house. ISBN link form:
  `https://www.ebooks.com/aff.asp?AID=<id>&term=<ISBN>`. No add-to-cart link form.
- Terms of Use allow links to the home page only; anything else needs permission or an
  affiliate account. The customer licence forbids circumventing protection.
- `robots.txt` is an allow-list ending in `Disallow: /` for everyone else: a
  device-side fetcher is not allowed without an agreed channel.
- Standard Ebooks' OPDS feed needs a Patrons Circle login (HTTP Basic); only its
  new-releases Atom/RSS feeds are public. Project Gutenberg's OPDS start is
  `https://www.gutenberg.org/ebooks/search.opds/`; it asks apps for a proper user-agent
  and says the XML feeds are to be retired in 2027.

## Homebrew facts (from the brief; not re-verified)

Scriptlets are `.sh` files in `documents/` with `# Name:` and `# Author:` headers,
their output shown on screen. KPM is `/var/local/kmc/bin/kpm`, with its database at
`/mnt/us/kmc/kpm/kpm.db`. Jobman lives in `/mnt/us/jobman`; its own boot job copies it
to `/tmp/jobman` and runs `./jobman --recovery "<reason>"`, which khome's Recovery does
too. Jobman blocks Amazon updates by renaming `/usr/bin/otaupd` and `/usr/bin/otav3`
(*verified* from its source); khome does not do this itself yet.
