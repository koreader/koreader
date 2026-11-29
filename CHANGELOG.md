# khome changelog

What changed for someone using khome. One section per release; the release workflow
copies a version's section into its release notes.

## 0.1.0 (not released yet)

First version. Nothing in it has run on a real Kindle yet.

- khome starts in place of the Kindle's own interface, without it ever appearing.
- Recovery opens by itself when khome can't start three times in a row. It can also be
  opened by pressing the power button five times quickly, from Settings, or by putting a
  file named `KHOME_RECOVERY` on the Kindle's drive. From there: start khome, start it
  without add-ons, connect to a computer, show the Kindle's own screen, uninstall,
  open Jobman, or restart.
- Connect to a computer over USB without the Kindle's interface.
- Send books to the Kindle over Wi-Fi by scanning a code with a phone.
- Restart and Power off from inside khome.
- Terminal with an on-screen keyboard, a row of extra keys, and scrollback.
- Updates are khome releases, checked by checksum and resumed if the download stops.
  KOReader's own updater is switched off so it can't replace khome.
- Install and Uninstall from the Kindle's Library; Uninstall leaves the Kindle exactly
  as it was and keeps your books.
