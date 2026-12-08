#!/usr/bin/env bash
# Check every apt package referenced by the infijar-ansible collection
# against the CURRENT apt index of whatever Debian this runs on.
# Run INSIDE debian:testing (e.g. your build container or:
#   podman run --rm -v /path/to/infijar-ansible:/c:ro debian:testing-slim \
#     bash /c/scripts/check-apt-packages.sh
# ). Needs no network beyond apt (apt-get update) and no tools beyond
# bash + coreutils + apt.
set -euo pipefail

COLLECTION_DIR="${1:-/c}"
cd "$COLLECTION_DIR"

echo "== Refreshing apt index =="
apt-get update -qq

echo "== Collecting package names from the collection =="
# Every name: scalar under an apt task, list items under name:, and
# defaults lists (filtered to plausible package names).
mapfile -t CANDIDATES < <(python3 - <<'PY'
import re, sys
from pathlib import Path
names = {}
def add(n):
    n = n.strip().strip('"').strip("'").split('=')[0]
    if n and not n.startswith("{{"):
        names.setdefault(n, True)
for f in Path("roles").glob("**/tasks/*.yml"):
    t = f.read_text()
    for m in re.finditer(r"ansible\.builtin\.apt:\s*\n\s*name:\s*\n((?:\s+- .*\n)+)", t):
        for line in m.group(1).splitlines():
            add(line.split("-", 1)[1])
    for m in re.finditer(r"ansible\.builtin\.apt:\s*\n\s*name:\s*([^\n{]+)\n", t):
        add(m.group(1))
    for m in re.finditer(r"ansible\.builtin\.apt:\s*\n\s*name:\s*\[([^\]]+)\]", t):
        for part in m.group(1).split(","):
            add(part)
print("\n".join(sorted(names)))
PY
)

echo "== ${#CANDIDATES[@]} package names found =="
MISSING=0
for pkg in "${CANDIDATES[@]}"; do
    if apt-cache show "$pkg" >/dev/null 2>&1; then
        echo "OK        $pkg"
    else
        echo "MISSING   $pkg"
        MISSING=$((MISSING+1))
    fi
done

echo
echo "== Result: $MISSING missing of ${#CANDIDATES[@]} =="
exit $MISSING
