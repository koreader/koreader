# Install khome

khome replaces the Kindle's own interface with a reading system that has a home
screen, library, store, apps and settings. You need a Kindle that is **already
jailbroken**. This guide does not cover jailbreaking.

It takes about five minutes. Your books stay where they are, and Uninstall puts the
Kindle back exactly as it was.

> **Not released yet.** khome has not been tested on real Kindles. Until the first
> release, treat everything here as a preview. Pictures will be added with it.

## 1. Check your Kindle

- It is jailbroken, and extra items you add to the Library (or KUAL) work.
- It has at least 250 MB free.
- Its battery is above 30%.

One kind of Kindle can't start khome at boot: those whose system is locked
("rootless"). The installer checks and tells you; nothing is changed if so.

## 2. Download

Get **one** file from the latest release, the one that matches your Kindle:

| Your Kindle | File |
|---|---|
| Kindle software 5.16.3 or newer (most Kindles from 2018 on, once updated) | `khome-kindlehf-…zip` |
| Paperwhite 2 or newer, Voyage, Oasis, Basic 2014 or newer, on software older than 5.16.3 | `khome-kindlepw2-…zip` |
| Kindle Touch, Paperwhite 1 | `khome-kindle-…zip` |

Not sure? Pick `kindlehf`. If it is the wrong one, the installer notices and fetches
the right one over Wi-Fi.

## 3. Copy it to the Kindle

Unzip the file. Inside are four folders: `khome`, `koreader`, `documents` and
`extensions`. Copy all four to the Kindle, merging with the folders already there.

- **Windows:** plug the Kindle in. It appears as a drive or a device named Kindle.
  Drag the four folders onto it and choose "merge" if asked.
- **Mac:** newer Kindles need a transfer app such as OpenMTP. Older ones appear as a
  drive in Finder. Drag the four folders across.
- **Linux:** the Kindle appears in your file manager. Copy the four folders across.

Eject the Kindle and unplug it.

## 4. Install

On the Kindle, open the Library and tap **khome - Install**.

It checks the Kindle, checks khome's files, and adds khome to the Kindle's startup.
You see six numbered steps. If one fails, it says what to do, and nothing is left
half-done: fix the cause and tap **khome - Install** again.

The Kindle then restarts into khome.

## 5. First start

khome walks you through language, Wi-Fi, time zone and reading size, then shows a
short tour. After that you are on khome's home screen.

## Good to know

- **Getting books on:** plug into a computer, or use **Send books over Wi-Fi** and scan
  the code with your phone.
- **The Kindle's own interface** is still there. khome can show it until the next
  restart (**Exit to the Kindle UI**), and **khome** in the Library switches back.
- **If khome can't start**, a menu called Recovery opens by itself. Pressing the power
  button five times quickly also opens it. See `TROUBLESHOOTING.md`.
- **Updates** are in khome's settings. They are checked before anything is replaced.
- **Uninstall:** tap **khome - Uninstall** in the Library and restart.

## Older jailbreaks (KUAL)

If your Kindle uses KUAL instead of Library items, the same actions are in KUAL's
menu under **khome**.
