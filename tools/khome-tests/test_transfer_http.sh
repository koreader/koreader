#!/bin/sh
# End-to-end check of "Send books over Wi-Fi": the real screen in the emulator, real
# HTTP over loopback, curl playing the browser.
#
#   toolbox run -c khome-dev sh tools/khome-tests/test_transfer_http.sh [outdir]
#
# Starts tools/khome-tests/emu/transfer_screen.lua, waits for the server, uploads real
# books, tries the things that must be refused, then lets the emulator take its
# "received" screenshot and checks that closing the screen closed the port.
# Screenshots and the fetched page land in outdir (default /tmp/transfer-shots).
# Needs an emulator build and curl. Exit code: 0 if every check passed.
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-/tmp/transfer-shots}"
PORT="${KHOME_TRANSFER_PORT:-8080}"
WORK="$(mktemp -d /tmp/khome-transfer-test.XXXXXX)"
BOOKS="$WORK/books"
DATA="$REPO/spec/unit/data"
mkdir -p "$OUT" "$BOOKS" "$WORK/outside"
rm -f "$OUT/transfer_info.txt" "$OUT/transfer_done"

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { # check "what" expected actual
    if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected '$2', got '$3')"; fi
}
sum() { [ -f "$1" ] && sha256sum "$1" | cut -d' ' -f1 || echo "missing:$1"; }
[ -f "$DATA/juliet.epub" ] && [ -f "$DATA/sample.pdf" ] && [ -f "$DATA/sample.txt" ] || { echo "Sample books not found in $DATA"; exit 1; }

sh "$HERE/emu.sh" -o "$OUT" -e "KHOME_TRANSFER_DIR=$BOOKS" -e "KHOME_TRANSFER_WAIT=120" \
    -e "KHOME_TRANSFER_PORT=$PORT" "$HERE/emu/transfer_screen.lua" >"$WORK/emu.log" 2>&1 &
EMU_PID=$!
cleanup() {
    kill "$EMU_PID" 2>/dev/null
    rm -rf "$WORK"
}
trap cleanup EXIT

i=0
while [ ! -f "$OUT/transfer_info.txt" ]; do
    i=$((i + 1))
    if [ "$i" -gt 120 ] || ! kill -0 "$EMU_PID" 2>/dev/null; then
        echo "The emulator did not start the transfer screen:"; tail -n 20 "$WORK/emu.log"; exit 1
    fi
    sleep 0.5
done
BASE="$(sed -n 's/^local=//p' "$OUT/transfer_info.txt")"
URL="$(sed -n 's/^url=//p' "$OUT/transfer_info.txt")"
TOKEN="${URL##*#}"
echo "# server at $BASE, saving to $BOOKS"

status() { curl -s -o /dev/null -w '%{http_code}' --max-time 20 "$@"; }

# --- the page
curl -s -D "$WORK/page.headers" -o "$OUT/transfer_page.html" --max-time 10 "$BASE/"
check "page: 200" "200" "$(sed -n '1s/^HTTP\/1.1 \([0-9]*\).*/\1/p' "$WORK/page.headers")"
grep -qi '^X-Content-Type-Options: nosniff' "$WORK/page.headers" && ok "page: nosniff" || bad "page: nosniff"
grep -qi "^Content-Security-Policy: default-src 'none'; script-src 'nonce-" "$WORK/page.headers" && ok "page: strict CSP" || bad "page: strict CSP"
grep -qi 'unsafe-inline' "$WORK/page.headers" && bad "page: CSP has no unsafe-inline" || ok "page: CSP has no unsafe-inline"
grep -q '<title>Send books to this Kindle</title>' "$OUT/transfer_page.html" && ok "page: title" || bad "page: title"
grep -q 'type="file" multiple accept="\.epub,\.pdf' "$OUT/transfer_page.html" && ok "page: file picker for many books" || bad "page: file picker for many books"
grep -q "$TOKEN" "$OUT/transfer_page.html" && bad "page: does not contain the code" || ok "page: does not contain the code"
grep -Eq '(src|href)="(https?:)?//' "$OUT/transfer_page.html" && bad "page: nothing loaded from elsewhere" || ok "page: nothing loaded from elsewhere"
tail -n 1 "$OUT/transfer_page.html" | grep -q '</html>' && ok "page: complete" || bad "page: complete"

# --- things that must be refused
check "hello without code: 403" "403" "$(status "$BASE/api/hello")"
check "hello with wrong code: 403" "403" "$(status -H 'X-Khome-Token: 0000000000000000' "$BASE/api/hello")"
check "hello with code: 200" "200" "$(status -H "X-Khome-Token: $TOKEN" "$BASE/api/hello")"
check "upload without code: 403" "403" "$(status -T "$DATA/juliet.epub" "$BASE/upload?name=nocode.epub")"
check "upload with wrong code: 403" "403" "$(status -T "$DATA/juliet.epub" "$BASE/upload?name=wrong.epub&t=AAAAAAAAAAAAAAAA")"
check "upload from another site: 403" "403" "$(status -H 'Origin: http://evil.example' -T "$DATA/juliet.epub" "$BASE/upload?name=csrf.epub&t=$TOKEN")"
check "unknown path: 404" "404" "$(status "$BASE/nope")"
check "no listing: 404" "404" "$(status -H "X-Khome-Token: $TOKEN" "$BASE/upload/")"
check "wrong method: 405" "405" "$(status -X DELETE "$BASE/")"
check "GET on upload: 405" "405" "$(status "$BASE/upload?name=x.epub&t=$TOKEN")"
check "script refused: 400" "400" "$(status -T "$DATA/sample.txt" "$BASE/upload?name=x.sh&t=$TOKEN")"
check "climbing name refused: 400" "400" "$(status -T "$DATA/sample.txt" "$BASE/upload?name=..%2F..%2Foutside%2Fevil.txt&t=$TOKEN")"
check "hidden name refused: 400" "400" "$(status -T "$DATA/sample.txt" "$BASE/upload?name=.hidden.txt&t=$TOKEN")"
truncate -s 501M "$WORK/huge.pdf"
check "over 500 MB refused: 413" "413" "$(status -T "$WORK/huge.pdf" "$BASE/upload?name=huge.pdf&t=$TOKEN")"
check "nothing saved so far" "" "$(ls -A "$BOOKS")"
check "nothing written outside" "" "$(ls -A "$WORK/outside")"

# --- real uploads
reply="$(curl -s --max-time 30 -T "$DATA/juliet.epub" "$BASE/upload?name=Romeo%20and%20Juliet.epub&t=$TOKEN")"
check "upload epub: answer" '{"name":"Romeo and Juliet.epub","ok":true}' "$reply"
check "upload epub: intact" "$(sum "$DATA/juliet.epub")" "$(sum "$BOOKS/Romeo and Juliet.epub" 2>/dev/null)"

reply="$(curl -s --max-time 30 -H "X-Khome-Token: $TOKEN" -T "$DATA/juliet.epub" "$BASE/upload?name=Romeo%20and%20Juliet.epub")"
check "same name again: numbered, not overwritten" '{"name":"Romeo and Juliet (2).epub","ok":true}' "$reply"

reply="$(curl -s --max-time 30 -T "$DATA/sample.pdf" "$BASE/upload?name=folder%2F%E4%B8%89%E4%BD%93.pdf&t=$TOKEN")"
check "unicode name, folder dropped" '{"name":"三体.pdf","ok":true}' "$reply"
check "upload pdf: intact" "$(sum "$DATA/sample.pdf")" "$(sum "$BOOKS/三体.pdf" 2>/dev/null)"

# A big one (48 MB of random bytes): streamed, and the emulator stays responsive.
head -c 50331648 /dev/urandom >"$WORK/big.cbz"
start="$(date +%s)"
reply="$(curl -s --max-time 120 -T "$WORK/big.cbz" "$BASE/upload?name=Big%20comic.cbz&t=$TOKEN")"
check "upload 48 MB: answer" '{"name":"Big comic.cbz","ok":true}' "$reply"
check "upload 48 MB: intact" "$(sum "$WORK/big.cbz")" "$(sum "$BOOKS/Big comic.cbz" 2>/dev/null)"
echo "# 48 MB took $(( $(date +%s) - start )) s"

# Browser-style POST works too.
reply="$(curl -s --max-time 30 -X POST -H "X-Khome-Token: $TOKEN" -H 'Content-Type: application/octet-stream' --data-binary "@$DATA/sample.txt" "$BASE/upload?name=notes.txt")"
check "POST upload" '{"name":"notes.txt","ok":true}' "$reply"

# An upload that is cut off leaves nothing behind.
curl -s -o /dev/null --max-time 2 --limit-rate 200k -T "$WORK/big.cbz" "$BASE/upload?name=Cut%20off.cbz&t=$TOKEN"
sleep 1.5
check "cut-off upload leaves no file" "" "$(ls -A "$BOOKS" | grep -i 'cut off')"
check "no partial files left" "" "$(ls -A "$BOOKS" | grep '\.part$')"
check "books in the folder" "Big comic.cbz|Romeo and Juliet (2).epub|Romeo and Juliet.epub|notes.txt|三体.pdf" "$(ls -A "$BOOKS" | LC_ALL=C sort | tr '\n' '|' | sed 's/|$//')"

# --- let the emulator finish: screenshot, close the screen, check the port is closed
touch "$OUT/transfer_done"
wait "$EMU_PID"
check "emulator script (screenshots, Done closes the screen and the port)" "0" "$?"
grep -E 'khome-emu: (wrote|script error)' "$WORK/emu.log"
check "server is gone after closing" "000" "$(status --max-time 3 "$BASE/")"
grep -q "$TOKEN" "$WORK/emu.log" && bad "the code never appears in the log" || ok "the code never appears in the log"
[ -s "$OUT/transfer_received.png" ] && ok "screenshot of the received list" || bad "screenshot of the received list"

echo "# $pass passed, $fail failed"
[ "$fail" -eq 0 ]
