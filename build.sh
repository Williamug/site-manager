#!/bin/bash
# Join src/*.sh into the single file that is released: site-manager.sh
# Usage: ./build.sh          write site-manager.sh
#        ./build.sh --check  fail if site-manager.sh is out of date
set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp)
trap 'rm -f "$out"' EXIT
{
    echo '#!/bin/bash'
    echo '# site-manager: https://github.com/Williamug/site-manager (MIT)'
    echo '# Built from src/ by build.sh. Change the files in src/, not this one.'
    for f in src/*.sh; do echo; cat "$f"; done
} > "$out"
bash -n "$out"
if [ "${1:-}" = --check ]; then
    cmp -s "$out" site-manager.sh || { echo "site-manager.sh is out of date: run ./build.sh" >&2; exit 1; }
    exit 0
fi
cat "$out" > site-manager.sh
chmod +x site-manager.sh
echo "Built site-manager.sh ($(wc -l < site-manager.sh | tr -d ' ') lines)"
