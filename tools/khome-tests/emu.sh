#!/bin/sh
# Drive the SDL emulator without a display: run a script of taps and screenshots.
#
#   tools/khome-tests/emu.sh [-W width] [-H height] [-D dpi] [-o outdir] [-k home] [-e VAR=value]... <script.lua> [reader args]
#
# The script language is described in emu/2-khome-emu-driver.lua. Each run gets a
# fresh, private KOReader data folder (so parallel runs don't fight over settings),
# unless -k names one to keep and reuse. Screenshots go to the output folder
# (default: /tmp/khome-emu-out). Defaults mimic a 6.8" Paperwhite: 1236x1648 @ 300 dpi.
#
# Needs an emulator build (./kodev build). Exit code: the emulator's.
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="$(cd "$(dirname "$0")" && pwd)"
W=1236 H=1648 DPI=300 OUT=/tmp/khome-emu-out HOME_DIR="" EXTRA_ENV=""
while getopts "W:H:D:o:k:e:" opt; do
    case "$opt" in
        W) W="$OPTARG" ;; H) H="$OPTARG" ;; D) DPI="$OPTARG" ;; o) OUT="$OPTARG" ;;
        k) HOME_DIR="$OPTARG" ;; e) EXTRA_ENV="$EXTRA_ENV $OPTARG" ;;
        *) echo "usage: $0 [-W w] [-H h] [-D dpi] [-o outdir] [-k home] [-e VAR=value] script.lua [reader args]"; exit 2 ;;
    esac
done
shift $((OPTIND - 1))
SCRIPT="${1:?script.lua missing}"; shift
SCRIPT="$(cd "$(dirname "$SCRIPT")" && pwd)/$(basename "$SCRIPT")"
EMU="$(ls -d "$REPO"/koreader-emulator-*/koreader 2>/dev/null | head -n 1)"
[ -x "$EMU/reader.lua" ] || { echo "No emulator build found. Run ./kodev build first."; exit 1; }

if [ -z "$HOME_DIR" ]; then
    HOME_DIR="$(mktemp -d /tmp/khome-emu-home.XXXXXX)"
    trap 'rm -rf "$HOME_DIR"' EXIT
fi
mkdir -p "$HOME_DIR/patches" "$OUT"
cp -f "$HERE/emu/2-khome-emu-driver.lua" "$HOME_DIR/patches/"

cd "$EMU" || exit 1
# shellcheck disable=SC2086
env $EXTRA_ENV KO_HOME="$HOME_DIR" SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy \
    EMULATE_READER_W="$W" EMULATE_READER_H="$H" EMULATE_READER_DPI="$DPI" \
    KHOME_EMU_SCRIPT="$SCRIPT" KHOME_EMU_OUT="$OUT" \
    ./reader.lua "$@"
