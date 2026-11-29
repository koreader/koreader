# khome on-device checklist

Nothing in khome has run on a real Kindle yet. This is everything that can only be
proven on hardware, in the order to try it. Tick a line with the model, firmware and
date; write down anything that differs.

**Before starting**

- The Kindle is jailbroken and its Library items (scriptlets) or KUAL work.
- Know the way out: delete the `khome` folder over USB, or create a file named
  `KHOME_OFF` on the drive, and the Kindle boots as stock. If USB is not reachable,
  Jobman's own recovery or a serial console are the last resorts: read
  `TROUBLESHOOTING.md` first.
- Nothing below is destructive on its own, but the first boot test is the risky one.
  Do it with Jobman's recovery installed if possible.
- If SSH is available, `tail -f /mnt/us/khome/khome.log` and `/mnt/us/koreader/crash.log`
  while testing.

Commands marked `ssh$` are for a root shell on the Kindle.

## A. Before installing anything (read-only)

- [ ] `ssh$ initctl version` reports upstart 0.6.x.
- [ ] `ssh$ grep "start on" /etc/upstart/lab126_gui.conf`: note the line. (khome relies
      on the job existing, not on its condition.)
- [ ] `ssh$ status lab126_gui` prints `lab126_gui start/running` in the Kindle UI.
- [ ] `ssh$ ls /etc/upstart | grep -i mtp`: does this model have an `mtp` job? (khome's
      MTP detection.)
- [ ] `ssh$ grep -c androidboot.veritymode /proc/cmdline` is 0 (not a locked system).
- [ ] `ssh$ which od awk dd usleep mkfifo sha256sum unzip curl lipc-wait-event`: all
      present (Recovery and the updater need them).
- [ ] `ssh$ lipc-wait-event -m -s 0 com.lab126.powerd goingToScreenSaver,outOfScreenSaver`
      prints one line per power-button press.
- [ ] `ssh$ od -v -x /dev/input/eventN | head` while tapping: 16-byte events (8 words per
      event); note which device is the touch screen and whether X/Y are screen pixels.

## B. Install

- [ ] Copy the release zip's contents to the Kindle. `khome`, `koreader`, `documents`
      and `extensions` land at the top of the drive.
- [ ] Open **khome - Check Versions**: firmware, the right build, installed version.
- [ ] Open **khome - Install**: six numbered steps, all OK, then the Kindle restarts.
- [ ] `ssh$ ls -l /etc/upstart/khome.conf` exists; `mntroot` left the system read-only.
- [ ] Running Install again says "Already there" and changes nothing.

## C. Boot (the main risk)

- [ ] After the restart, khome appears **without the Kindle home screen showing first**.
- [ ] Time from power-on to khome home, and the same for stock (after `khomectl off`).
      khome must not be slower.
- [ ] `ssh$ status lab126_gui` says `start/starting` (held back) while khome runs.
- [ ] Leave khome running for an hour, and asleep overnight: no reboot, no repair
      screen, no Kindle UI appearing. (Watch `/var/local/upstart/*.restarts`.)
- [ ] The boot splash or spinner does not keep drawing over khome.
- [ ] Power button: sleep and wake work; the sleep screen shows; frontlight returns.
- [ ] Wi-Fi: turn on, scan, join a new network, reconnect after sleep.
- [ ] Time and time zone are right.
- [ ] Colorsoft/Scribe only: nothing from the stock UI draws over khome.

## D. Ways back

- [ ] In khome: **Exit to the Kindle UI** → the Kindle home screen appears; khome stays
      away until restart; the **khome** Library item brings it back.
- [ ] Restart and Power off from khome work.
- [ ] `ssh$ killall -9 reader.lua` three times, a few seconds apart → **Recovery** appears.
- [ ] In Recovery, each button responds to a tap on *that* button (touch mapping).
      Try all: Start khome, Safe mode, Connect to a computer, Kindle screen, Restart.
- [ ] Recovery left alone for five minutes → the Kindle home screen appears.
- [ ] Five quick power-button presses while khome runs → Recovery. Normal single
      presses never trigger it.
- [ ] A file named `KHOME_RECOVERY` on the drive → Recovery at the next start, file gone.
- [ ] A file named `KHOME_OFF` → stock boot. Delete it → khome boots again.
- [ ] Rename the `khome` folder over USB → stock boot. Rename it back → khome boots.
- [ ] Safe mode: add-on plugins and patches are not loaded; khome's own are.
- [ ] Jobman from Recovery opens and returns (if Jobman is installed).

## E. USB

Mass-storage Kindles:

- [ ] Plug into a computer while khome runs: khome offers to connect. Accept.
- [ ] **Does the drive appear on the computer?** This is the unproven step: it relies
      on `volumd` exporting the drive with the Kindle UI stopped. If nothing appears,
      unplug and replug once. Record the result either way.
- [ ] Copy a book, eject: khome returns and the book is in the library.
- [ ] Unplug without ejecting: khome still returns.
- [ ] Tap to cancel before the computer sees the drive: khome returns.

MTP Kindles:

- [ ] `ssh$ grep USB /mnt/us/khome/khome.log` shows `mtp` was detected.
- [ ] Plug in while khome runs: the Kindle appears on the computer and files copy.
- [ ] The copied book shows up in the library (may need leaving and re-entering it).

Wi-Fi transfer:

- [ ] Open **Send books over Wi-Fi**: the QR code scans from a phone on the same Wi-Fi.
- [ ] Upload a small EPUB and a 100 MB PDF: both arrive intact and are listed.
- [ ] The Kindle stays awake while the screen is open; the page stops working after
      Done (`ssh$ iptables -S INPUT | grep 8080` shows the rule only while open).

## F. Updates

- [ ] **khome - Check Versions** with Wi-Fi on names the latest release.
- [ ] Updates in khome: "up to date", or offers the release with its notes.
- [ ] Install an update from khome: progress lines on screen, khome restarts as the new
      version, settings and books intact.
- [ ] Turn Wi-Fi off mid-download: a clear message; trying again carries on.
- [ ] KOReader's own "Update" entry is nowhere to be found.

## G. Terminal

- [ ] Opens; `ls`, `top`, `vi` usable; typing echoes quickly without heavy ghosting.
- [ ] Key row targets are comfortably tappable; arrows, Ctrl+C, Tab work.
- [ ] Text size 12 is legible; scrollback by swipe works; closing ends the shell.

## H. Small things

- [ ] "khome / Starting..." shows over the boot picture before khome appears, and
      after a crash; it doesn't flash or linger.
- [ ] With Kindle Store books on the device: the Library's count line and
      Settings → Storage say how many, and the number is right. (Which file types
      Amazon uses on this model: check that none are missed or wrongly counted.)
- [ ] Store → a library → Back at its first page returns to the Store tab.
- [ ] Settings → Reading → Dictionaries: a dictionary downloads, and holding a word
      in a book looks it up.
- [ ] Settings → Storage → Connect to Calibre finds Calibre on the same Wi-Fi.
- [ ] `ssh$ which ntpdate ntpd`: one of them exists (automatic time needs it).
- [ ] Set the clock wrong (`ssh$ date -s 2020-01-01`), turn Wi-Fi off and on: within a
      minute the status bar shows the right time. Settings → Display → **Set the time
      now** also works, and says so plainly when Wi-Fi is off.
- [ ] The logo on the welcome and About screens is crisp, not blurred or clipped.

## I. Uninstall

- [ ] **khome - Uninstall**, restart: the Kindle is stock. `ssh$ ls /etc/upstart/khome.conf`
      is gone. Books are untouched.
- [ ] Uninstall from Recovery does the same.

## Results

| Date | Model | Firmware | Build | Sections passed | Notes |
|---|---|---|---|---|---|
| | | | | | |
