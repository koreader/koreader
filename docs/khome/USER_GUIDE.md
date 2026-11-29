# Using khome

khome is the whole interface of your Kindle: a home screen, your library, free books,
apps and settings. This guide covers everything in it.

> khome has not been released or tested on real Kindles yet. Screens may still change.

## The basics

- The **bar at the bottom** is always there: **Home · Library · Store · Apps · Settings**.
- The **bar at the top** shows the time, the light, Wi-Fi and the battery. Tap it for
  **Quick settings**: light, warmth, Wi-Fi, dark mode and Sleep.
- Every screen that opens on top of a tab has a **Back** button at its top left.
  Swiping in from the left edge goes back too.
- Long lists turn pages: swipe, or tap **Previous** and **Next**.

## Home

- **Continue reading**: the book you were in, with how far you are. Tap it to carry on.
- **Recent**: books you opened lately.
- **New**: books you added and haven't opened yet.
- **Collections**: your own groups of books. Tap one to see what's in it.
- **Reading**: how long you read today and this week, and how many books you finished.

With no books yet, Home offers the two quickest ways to get some.

## Library

Every book on the Kindle.

- **Search** looks in titles, authors and file names.
- **Show as list / Show as covers** switches between the two views.
- **Sort and filter**: sort by recently read, title, author or date added; show all,
  unread, reading or finished; group by author, series or collection.
- **Tap** a book to open it. **Hold** a book for more: details, add to or remove from a
  collection, mark as finished or unread, delete.

Deleting asks first, and removes the book from the Kindle for good.

## Reading

- Tap the right side of the page to go forward, the left side to go back. Swiping works too.
- Tap the **top** of the page for the book's menu: text size and font, margins, line
  spacing, bookmarks, search, the dictionary and more.
- The menu has **Home**, which closes the book and takes you back.

## Store

The Store has **free libraries**: collections of books that cost nothing and have no
copy protection, such as Project Gutenberg. You need Wi-Fi.

Tap a library, browse or search it, and tap a book to download it. It is added to your
library.

Some libraries ask you to sign in; the Store says so under their name. There are
libraries in Polish, Spanish and French as well as English. Going back from a
library's first page returns to the Store.

## Getting your own books onto the Kindle

**Over Wi-Fi (easiest from a phone):** open **Send books over Wi-Fi** (in the Store tab,
or Settings → Storage). Scan the code with your phone's camera, or type the address and
code into a web browser on a computer. Both must be on the same Wi-Fi as the Kindle.
Choose your books; they appear in the list on the Kindle as they arrive. Tap **Done**
when finished.

**With a cable:** plug the Kindle into a computer.

- On newer Kindles the computer sees the Kindle right away, and khome keeps running.
  Copy books into the `documents` folder.
- On older Kindles, khome asks whether to connect. It then steps aside while the
  computer uses the Kindle's storage. Copy books into `documents`, eject the Kindle on
  the computer, and khome comes back.

**From Calibre:** Settings → Storage → **Connect to Calibre** links to the Calibre
program on a computer over Wi-Fi.

Books khome can open: EPUB, PDF, MOBI, FB2, DjVu, CBZ, TXT, HTML, DOCX and more. It
cannot open books with copy protection (DRM).

### Books you bought from the Kindle Store

Those are copy-protected, and khome can't open them. They are not lost: they open in
the Kindle's own interface, as before. khome tells you how many there are (in the
Library's count line and under Settings → Storage), and Settings → Storage →
**Books from the Kindle Store** switches to the Kindle's own screen.

## Apps

- **Terminal**: a command line. It has its own row of keys (Esc, Tab, Ctrl, Alt,
  arrows) above the keyboard, and a Menu for everything else. Swipe to look back.
- **Jobman**: a separate tool by KindleTweaks for looking after a jailbroken Kindle
  (remote access, battery health and more). khome closes while Jobman is open and
  returns when you leave it. It appears here whether or not it is installed, and tells
  you if it isn't.
- **Add-ons**: turn extra features on or off. Changes apply when khome restarts.
- **More apps**: apps from the Kindle's app manager (KPM), if your jailbreak has it.
  Tap an app to install, update, open or remove it.

## Settings

| Section | What's there |
|---|---|
| **Wi-Fi** | On/off, the current network, choosing a network. In the list, tap to join, hold to forget. |
| **Display** | Light, warmth, dark mode, the size of khome's menus, how often the screen clears fully, time zone, setting the time automatically, 12-hour clock. |
| **Reading** | Text size for books, whether khome starts in your last book, and downloading dictionaries (then hold a word in a book to look it up). |
| **Sleep screen** | What shows while the Kindle sleeps: your book's cover, your progress, or the page you were on. |
| **Storage** | Free space, number of books, and the ways to add books. |
| **Battery** | Charge left. |
| **About this Kindle** | Model, serial number, software versions, Wi-Fi address. Also **Show the welcome again**. |
| **Updates** | khome's version, checking for and installing updates, and blocking Amazon's own updates. |
| **Backup and restore** | Save your settings and reading history, or put a backup back. |
| **Apps and tools** | Terminal, Jobman, add-ons, starting khome at boot, Recovery, the activity log, and KOReader's own screens. |
| **Restart and power** | Sleep, restart khome, restart the Kindle, power off, or show the Kindle's own screen. |

### The clock

khome sets the time from the internet whenever Wi-Fi connects. You choose the time
zone (Settings → Display); khome doesn't change it for summer or winter time, so move
it by an hour when the clocks change. **Set the time now** does it on the spot.

### Updates

khome looks for a new version once a day when Wi-Fi is on, and marks **Updates** with
"New" when there is one. Installing asks first. khome closes, updates and starts again;
your books and settings stay. If the download stops, trying again carries on where it
left off.

**Block Amazon's software updates** stops the Kindle from installing Amazon's own
updates, which can remove khome and the jailbreak. Turn it off again any time.

### Backups

A backup holds your settings and reading history, not your books. It is saved in the
`khome-backups` folder on the Kindle; copy that folder to a computer to keep it safe.

## The Kindle's own interface

It is still there. **Settings → Restart and power → Show the Kindle's own screen**
switches to it until the next restart. To come back sooner, open **khome** in the
Kindle's Library.

## If something goes wrong

Press the power button **five times quickly**. A simple menu called **Recovery** opens.
It can start khome again, start it without add-ons, connect to a computer, show the
Kindle's own screen, or uninstall khome. Recovery also opens by itself if khome fails
to start three times in a row.

More in `TROUBLESHOOTING.md`.
