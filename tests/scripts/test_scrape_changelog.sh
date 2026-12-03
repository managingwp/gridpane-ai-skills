#!/usr/bin/env bash
#
# test_scrape_changelog.sh - offline test for
# gridpane-tooling/scripts/scrape-changelog.sh.
#
# Feeds a fixture changelog page via --changelog-json and checks the digest
# fields, deduplication, ordering and --help. Never touches the network.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SCRAPER="$REPO_ROOT/skills/gridpane-tooling/scripts/scrape-changelog.sh"

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
ok() { printf 'ok: %s\n' "$1"; }

[[ -x "$SCRAPER" ]] || fail "scraper not executable: $SCRAPER"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/page.json" <<'JSON'
{
  "items": [
    {"id": "aaa", "title": "Older entry", "content": "<p>x</p>", "publishedAt": "2026-01-01T00:00:00.000+00:00", "tags": [{"label": "Fixed"}]},
    {"id": "bbb", "title": "Newer entry", "content": "<p>y</p>", "publishedAt": "2026-05-01T00:00:00.000+00:00", "tags": []},
    {"id": "aaa", "title": "Older entry (dup)", "content": "<p>z</p>", "publishedAt": "2026-01-01T00:00:00.000+00:00", "tags": [{"label": "Fixed"}]}
  ],
  "total": 3,
  "perPage": 100,
  "page": 1,
  "pages": 1
}
JSON

"$SCRAPER" --changelog-json "$WORK/page.json" --out "$WORK/manifest.json" 2>"$WORK/stderr"
M="$WORK/manifest.json"
[[ -s "$M" ]] || fail "manifest is empty"

for field in '"source"' '"fetched_at"' '"count"' '"entries"' '"id"' '"title"' '"published_at"' '"tags"'; do
    grep -q "$field" "$M" || fail "manifest missing $field"
done
ok "manifest has the expected fields"

count="$(jq '.count' "$M")"
[[ "$count" -eq 2 ]] || fail "expected 2 entries after dedupe, got $count"
ok "dedupe by id works (3 -> 2)"

first="$(jq -r '.entries[0].id' "$M")"
[[ "$first" == "bbb" ]] || fail "entries not sorted newest first (got $first)"
ok "entries sorted newest first"

# The duplicate should keep the first occurrence's title.
dup_title="$(jq -r '.entries[] | select(.id=="aaa") | .title' "$M")"
[[ "$dup_title" == "Older entry" ]] || fail "dedupe kept the wrong occurrence: $dup_title"
ok "dedupe keeps the first occurrence"

# An entry with no tags should serialize tags as [].
notags="$(jq -c '.entries[] | select(.id=="bbb") | .tags' "$M")"
[[ "$notags" == "[]" ]] || fail "empty tags should be [], got $notags"
ok "empty tags serialize as []"

"$SCRAPER" --help >/dev/null || fail "--help did not exit 0"
ok "--help exits 0"

# --bodies writes one plain-text file per entry, markup stripped.
"$SCRAPER" --changelog-json "$WORK/page.json" --out "$WORK/m2.json" --bodies "$WORK/bodies" 2>/dev/null
[[ -f "$WORK/bodies/aaa.txt" && -f "$WORK/bodies/bbb.txt" ]] || fail "--bodies wrote no entry files"
grep -q '^# Newer entry' "$WORK/bodies/bbb.txt" || fail "entry text lacks its title"
grep -q '<p>' "$WORK/bodies/bbb.txt" && fail "entry text still carries markup"
cmp -s <(jq -S 'del(.fetched_at)' "$M") <(jq -S 'del(.fetched_at)' "$WORK/m2.json") \
    || fail "--bodies changed the digest"
ok "--bodies writes stripped entry text and leaves the digest unchanged"

# --strict refuses a full run short of the API's reported total.
jq '.total = 99' "$WORK/page.json" > "$WORK/short-total.json"
"$SCRAPER" --changelog-json "$WORK/short-total.json" --out "$WORK/m3.json" 2>/dev/null \
    || fail "without --strict a short run should still succeed"
if "$SCRAPER" --strict --changelog-json "$WORK/short-total.json" --out "$WORK/m4.json" 2>"$WORK/strict.err"; then
    fail "--strict accepted fewer entries than the API total"
fi
grep -q 'API reports 99' "$WORK/strict.err" || fail "--strict did not explain the refusal"
[[ ! -s "$WORK/m4.json" ]] || fail "--strict wrote a partial digest"
"$SCRAPER" --strict --changelog-json "$WORK/page.json" --out "$WORK/m5.json" 2>/dev/null \
    || fail "--strict refused a complete run"
ok "--strict refuses a run short of the API total and accepts a complete one"

printf 'All scrape-changelog tests passed.\n'
