#!/bin/sh
# Builds a fake Kindle tree + a real SQLite KPM database (KPM's own schema),
# checks the plugin's SQL against it, then runs test_plugin.lua with mocks.
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO/platform/kindle/khome"
HERE="$(cd "$(dirname "$0")" && pwd)"
PLUGIN="$REPO/plugins/khome.koplugin"
T=/tmp/khome-plugin-sim
rm -rf "$T"
mkdir -p "$T/us/khome/bin" "$T/us/kmc/kpm/packages/kterm" "$T/vartmp" "$T/varlocal/khome" "$T/etc_upstart" "$T/bin"

echo "G000XXXX12345678" >"$T/usid"
echo "Kindle 5.18.6 (4612440021)" >"$T/prettyversion"
touch "$T/etc_upstart/khome.conf" "$T/us/kmc/kpm/packages/kterm/launch.sh"
echo "2026-11-28 17:00:00 ---- khome started (boot)" >"$T/us/khome/khome.log"
printf '#!/bin/sh\necho "fake khomeupdate $*"\n' >"$T/us/khome/bin/khomeupdate.sh"
cat >"$T/bin/kpm" <<EOF
#!/bin/sh
echo "\$*" >>"$T/vartmp/kpm-calls"
printf '\033[32mKindle Package Manager v0.2.4\033[0m\n'
[ -f "$T/vartmp/kpm-fail" ] && { echo "Failed to install all packages"; exit 3; }
echo "Installed 1 package(s) succesfully."
EOF
chmod +x "$T/bin/kpm"

python3 - "$PLUGIN/khome_kpm.lua" "$T/us/kmc/kpm/kpm.db" <<'EOF' || exit 1
import re, sqlite3, sys
src = open(sys.argv[1]).read()
sql = re.search(r'local LIST_SQL = \[\[(.*?)\]\]', src, re.S).group(1)
db = sqlite3.connect(sys.argv[2])
# Schema copied from KPM's src/kpm.c
db.executescript("""
CREATE TABLE repositories (id TEXT PRIMARY KEY NOT NULL, url TEXT NOT NULL, name TEXT NOT NULL, description TEXT NOT NULL) STRICT;
CREATE TABLE packages (repository TEXT NOT NULL REFERENCES repositories(id) ON DELETE CASCADE, id TEXT NOT NULL, name TEXT NOT NULL, author TEXT NOT NULL, description TEXT NOT NULL, PRIMARY KEY (repository, id)) STRICT;
CREATE TABLE artifacts (repository TEXT NOT NULL, id TEXT NOT NULL, url TEXT NOT NULL, version_major INTEGER NOT NULL, version_minor INTEGER NOT NULL, version_patch INTEGER NOT NULL, PRIMARY KEY (repository, id, url)) STRICT;
CREATE TABLE installed_packages (id TEXT PRIMARY KEY NOT NULL, repository TEXT NOT NULL, name TEXT NOT NULL, author TEXT NOT NULL, description TEXT NOT NULL, version_major INTEGER NOT NULL, version_minor INTEGER NOT NULL, version_patch INTEGER NOT NULL, installed_as_dependency INTEGER NOT NULL) STRICT;
INSERT INTO repositories VALUES ('kindlemodding','https://repo.kindlemodding.org/manifest.v2.json','Official KMC Repo','The official KMC repo');
INSERT INTO packages VALUES ('kindlemodding','kterm','kTerm','B. Fabiszewski','Terminal emulator');
INSERT INTO packages VALUES ('kindlemodding','koreader','KOReader','KOReader Team','Ebook reader');
INSERT INTO packages VALUES ('kindlemodding','jobman','Jobman','KindleTweaks','Jailbreak manager');
INSERT INTO artifacts VALUES ('kindlemodding','kterm','a/kterm_2.6.0.kpkg',2,6,0);
INSERT INTO artifacts VALUES ('kindlemodding','kterm','a/kterm_2.6.1.kpkg',2,6,1);
INSERT INTO artifacts VALUES ('kindlemodding','koreader','a/koreader_2026.7.1.kpkg',2026,7,1);
INSERT INTO artifacts VALUES ('kindlemodding','jobman','a/jobman_1.3.0.kpkg',1,3,0);
INSERT INTO installed_packages VALUES ('kterm','kindlemodding','kTerm','B. Fabiszewski','Terminal emulator',2,6,0,0);
INSERT INTO installed_packages VALUES ('koreader','kindlemodding','KOReader','KOReader Team','Ebook reader',2026,7,1,0);
INSERT INTO installed_packages VALUES ('mytool','local','MyTool','me','Local package',0,1,0,0);
""")
rows = db.execute(sql).fetchall()
assert len(rows) == 4, rows
def lua(v):
    return "nil" if v is None else '"%s"' % str(v).replace('"', '\\"')
with open(sys.argv[2] + ".rows.lua", "w") as f:
    f.write("return {\n" + "".join("  {" + ", ".join(lua(v) for v in r) + "},\n" for r in rows) + "}\n")
print("  ok   plugin SQL runs against KPM's schema:", [(r[0], r[5], r[6]) for r in rows])
EOF

run() {
    env KHOME_US="$T/us" KHOME_VAR_TMP="$T/vartmp" KHOME_VAR_LOCAL="$T/varlocal" \
        KHOME_ETC_UPSTART="$T/etc_upstart" KHOME_KPM="$T/bin/kpm" KHOME_USID="$T/usid" \
        KHOME_PRETTYVERSION="$T/prettyversion" "$@"
}
echo "== normal KOReader session"
run luajit "$HERE/test_plugin.lua" "$PLUGIN" 0 || exit 1
echo "== khome session (KHOME=1)"
run env KHOME=1 luajit "$HERE/test_plugin.lua" "$PLUGIN" 1
