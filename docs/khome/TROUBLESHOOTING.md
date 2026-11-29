# khome troubleshooting

Every way to get a Kindle running khome back to a working state, from gentlest to
most drastic. None of them loses your books.

## Quick answers

| What you see | What to do |
|---|---|
| A menu titled **khome Recovery** | khome couldn't start. Tap **Start khome** to try again, or **Safe mode** to start it without add-ons. See [Recovery](#recovery). |
| khome is on screen but doesn't respond | Press the power button five times quickly. Recovery opens. |
| The Kindle's own home screen instead of khome | khome stepped aside. Open **khome** in the Library to switch back. If it happens at every start, see [khome doesn't start at boot](#khome-doesnt-start-at-boot). |
| "Connect to your computer" but the computer shows nothing | Unplug the cable and plug it in again. Use a data cable, not a charge-only one. Tap the screen to go back to khome and use **Send books over Wi-Fi** instead. |
| An update stopped half-way | Open Updates again: the download carries on where it stopped. Nothing is changed until the whole download has been checked. |
| You want the Kindle exactly as it was | [Uninstall](#uninstall). |

## Recovery

Recovery is a simple menu that works even when khome itself can't start. It opens:

- by itself, after khome fails to start three times in a row;
- when you press the power button five times within eight seconds while khome runs;
- from khome's settings (**Open Recovery**);
- at the next start, if the Kindle's drive has a file or folder named `KHOME_RECOVERY`
  (make an empty one from a computer).

| Button | What it does |
|---|---|
| **Start khome** | Tries again, normally. |
| **Safe mode (khome without add-ons)** | Starts khome once without add-on plugins and patches. If khome works this way, an add-on is the cause: remove the one you added last. |
| **Connect to a computer** | Lends the Kindle's storage to a computer over USB, so you can copy files or fix things. |
| **Kindle screen, just this once** | Shows the Kindle's own interface until the next restart. |
| **Uninstall khome** | Asks first, then removes khome from the Kindle's startup. Books and files stay. |
| **Jobman recovery** | Opens Jobman, if it is installed. |
| **Restart the Kindle** | Restarts. |

If taps land on the wrong button, wait: when the menu is left alone for five minutes
the Kindle's own interface starts, and you can uninstall or update from the Library.

If the highlight moves down the list by itself, tap anywhere (or press any button)
when the one you want is highlighted.

## khome doesn't start at boot

1. Connect the Kindle to a computer and look at the top of its drive.
   - A file or folder named `KHOME_OFF` means starting at boot is switched off. Delete it.
   - If the `khome` or `koreader` folder is missing, copy the khome download to the
     Kindle again.
2. Open **khome - Install** in the Library. It is safe to run again; it repairs
   whatever is missing and tells you what it found.
3. Still nothing? Open `khome/khome.log` on the drive in a text editor. The last lines
   say what the supervisor decided and why.

## Getting the stock Kindle back without khome working

Any one of these is enough, and none needs khome to run:

- **From the Kindle:** Recovery → **Kindle screen, just this once**, then
  **khome - Uninstall** in the Library.
- **From a computer:** create an empty file named `KHOME_OFF` at the top of the
  Kindle's drive. The Kindle starts the normal way from then on.
- **From a computer:** delete (or rename) the `khome` folder. Without it, khome's
  startup entry does nothing at all.

If the computer can't see the Kindle because khome is on screen: press the power
button five times quickly, then choose **Connect to a computer** in Recovery.

## If even Recovery doesn't appear

This should not be possible short of a damaged system, but in order:

1. Hold the power button for 40 seconds to force a restart. After three failed starts
   Recovery opens; if it can't be drawn, the Kindle's own interface starts instead.
2. Wait ten minutes on whatever screen is showing. Every waiting state in khome ends
   with the Kindle's own interface.
3. If Jobman is installed, its own recovery runs earlier in the boot than khome and is
   independent of it: tap the screen during the first seconds of the boot.
4. Last resort: Amazon's own recovery (a factory reset from the Kindle's settings, or
   reinstalling the firmware) removes the jailbreak and khome's startup entry with it.
   khome never touches the bootloader, kernel or partitions, so these always remain.

## Uninstall

Open **khome - Uninstall** in the Library (or use **Uninstall khome** in Recovery),
then restart. This removes the one file khome added to the Kindle's system. Your
books, settings and khome's own files stay on the drive; to remove them too, delete
the `khome` and `koreader` folders and the `khome` items in `documents` from a
computer.

## What to send when asking for help

- `khome/khome.log` and `koreader/crash.log` from the Kindle's drive.
- The output of **khome - Check Versions**.
- The Kindle model, and what you did just before the problem.
