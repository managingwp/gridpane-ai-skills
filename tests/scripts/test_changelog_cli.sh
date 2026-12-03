#!/usr/bin/env bash
#
# test_changelog_cli.sh - offline test for scripts/gridpane-changelog.sh.
#
# Drives check, refresh, new, affected, show, status and prune against a fixture
# changelog page, a fixture topic map and a fixture skills tree. Never touches
# the network and never writes into the checkout.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CLI="$REPO_ROOT/scripts/gridpane-changelog.sh"

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
ok() { printf 'ok: %s\n' "$1"; }

[[ -x "$CLI" ]] || fail "not executable: $CLI"
command -v jq >/dev/null 2>&1 || fail "jq is required"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
before_status="$(git -C "$REPO_ROOT" status --porcelain 2>/dev/null || true)"

# --- fixtures ----------------------------------------------------------------

# Page: one entry the baseline knows, two new ones (one WP-CLI, one unmapped).
cat > "$WORK/page.json" <<'JSON'
{
  "items": [
    {"id": "old-1", "title": "Scripts v.1.0", "content": "<p>Old news</p>",
     "publishedAt": "2026-01-01T00:00:00.000+00:00", "tags": [{"label": "Fixed"}]},
    {"id": "new-wpcli", "title": "Scripts v.1.1",
     "content": "<p>November 29th 2026</p><h3>Fixed - WP-CLI</h3><p>WP-CLI&#39;s doctor &amp; profile work again.</p>",
     "publishedAt": "2026-12-03T00:00:00.000+00:00", "tags": [{"label": "Fixed"}, {"label": "Security"}]},
    {"id": "new-other", "title": "Platform",
     "content": "<p>December 3rd 2026</p><p>Dropdowns stay open on tablets.</p>",
     "publishedAt": "2026-12-03T00:00:01.000+00:00", "tags": []}
  ],
  "total": 3, "perPage": 100, "page": 1, "pages": 1
}
JSON

jq -n '{source: "fixture", fetched_at: "2026-01-01T00:00:00Z", count: 1,
    entries: [{id: "old-1", title: "Scripts v.1.0", published_at: "2026-01-01T00:00:00.000+00:00", tags: ["Fixed"]}]}' \
    > "$WORK/baseline.json"

printf '# fixture\nwp-cli\twp-cli|wp doctor\t\\bwp-cli\\b\nnever\tzzz-no-match\t-\n' > "$WORK/topics.tsv"

mkdir -p "$WORK/skills/gridpane-a/references" "$WORK/skills/gridpane-b" "$WORK/skills/gridpane-core/references"
printf 'line one\nRun wp-cli as the site user.\nwp-cli again\n' > "$WORK/skills/gridpane-a/references/wp.md"
printf 'nothing\nwp-cli once\n' > "$WORK/skills/gridpane-b/SKILL.md"
printf 'wp-cli wp-cli wp-cli\n' > "$WORK/skills/gridpane-core/references/sources.md"

CACHE="$WORK/cache"
common=(--cache "$CACHE" --prev-manifest "$WORK/baseline.json" --topics "$WORK/topics.tsv"
        --skills "$WORK/skills" --scraper-arg --changelog-json --scraper-arg "$WORK/page.json")

# --- help and usage ----------------------------------------------------------

"$CLI" --help | grep -q 'affected' || fail "--help does not list affected"
set +e
"$CLI" bogus >/dev/null 2>&1; rc=$?
set -e
[[ "$rc" -eq 2 ]] || fail "an unknown command exited $rc, expected 2"
ok "--help documents the commands; unknown commands exit 2"

# --- check -------------------------------------------------------------------

set +e
out="$("$CLI" check "${common[@]}" 2>/dev/null)"; rc=$?
set -e
[[ "$rc" -eq 3 ]] || fail "check with new entries exited $rc, expected 3"
grep -q '2 new entries' <<<"$out" || fail "check did not count the new entries: $out"
ok "check exits 3 and lists the new entries"

jq '.entries += [{id: "new-wpcli"}, {id: "new-other"}]' "$WORK/baseline.json" > "$WORK/full.json"
"$CLI" check --cache "$CACHE" --prev-manifest "$WORK/full.json" \
    --scraper-arg --changelog-json --scraper-arg "$WORK/page.json" >/dev/null 2>&1 \
    || fail "check with nothing new did not exit 0"
ok "check exits 0 when the baseline has every entry"

# --- refresh -----------------------------------------------------------------

out="$("$CLI" refresh --no-publish "${common[@]}" 2>/dev/null)" || fail "refresh failed"
grep -q 'against baseline: 2 new, 0 removed' <<<"$out" || fail "refresh summary is wrong: $out"
grep -q 'publish: skipped' <<<"$out" || fail "--no-publish still published: $out"
snap="$(find "$CACHE" -mindepth 1 -maxdepth 1 -type d -name '20*' | head -1)"
[[ -f "$snap/manifest.json" ]] || fail "refresh wrote no snapshot manifest"
[[ -f "$snap/entries/new-wpcli.txt" ]] || fail "refresh wrote no entry text"
grep -q "WP-CLI's doctor & profile" "$snap/entries/new-wpcli.txt" \
    || fail "entry text was not stripped and decoded: $(cat "$snap/entries/new-wpcli.txt")"
grep -q '<' "$snap/entries/new-wpcli.txt" && fail "entry text still carries markup"
ok "refresh indexes a snapshot with plain entry text and honours --no-publish"

# Count guard: a smaller second run must not become a snapshot.
jq '.items = .items[0:1] | .total = 1' "$WORK/page.json" > "$WORK/short.json"
set +e
"$CLI" refresh --no-publish --cache "$CACHE" --prev-manifest "$WORK/baseline.json" \
    --scraper-arg --changelog-json --scraper-arg "$WORK/short.json" >/dev/null 2>"$WORK/err"; rc=$?
set -e
[[ "$rc" -eq 1 ]] || fail "a truncated refresh exited $rc, expected 1"
grep -q 'count guard' "$WORK/err" || fail "the count guard did not explain itself"
[[ "$(find "$CACHE" -mindepth 1 -maxdepth 1 -type d -name '20*' | wc -l)" -eq 1 ]] \
    || fail "a truncated refresh left a snapshot behind"
ok "the count guard refuses a truncated refresh"

# A run short of the API's total is refused even when it beats the old count:
# a page lost mid-scrape must not pass because the changelog grew.
jq '.total = 10' "$WORK/page.json" > "$WORK/partial.json"
set +e
"$CLI" refresh --no-publish --cache "$CACHE" --prev-manifest "$WORK/baseline.json" \
    --scraper-arg --changelog-json --scraper-arg "$WORK/partial.json" >/dev/null 2>"$WORK/err"; rc=$?
set -e
[[ "$rc" -eq 1 ]] || fail "a partial refresh exited $rc, expected 1"
grep -q 'API reports 10' "$WORK/err" || fail "the partial refresh did not name the API total"
[[ "$(find "$CACHE" -mindepth 1 -maxdepth 1 -type d -name '20*' | wc -l)" -eq 1 ]] \
    || fail "a partial refresh left a snapshot behind"
ok "refresh refuses a scrape short of the API total even when the count grew"

# --- new ---------------------------------------------------------------------

out="$("$CLI" new --json "${common[@]}" 2>/dev/null)"
jq -e '.count == 2 and ([.entries[].id] | sort) == ["new-other", "new-wpcli"]' <<<"$out" >/dev/null \
    || fail "new listed the wrong entries: $out"
ok "new lists exactly the entries the baseline lacks"

# --- affected ----------------------------------------------------------------

out="$("$CLI" affected --json "${common[@]}" 2>/dev/null)"
jq -e '.counts.entries == 2 and .counts.mapped == 1 and .counts.unmapped == 1' <<<"$out" >/dev/null \
    || fail "affected counts are wrong: $(jq -c .counts <<<"$out")"
jq -e '.entries[] | select(.id == "new-wpcli") | .topics == ["wp-cli"]
        and .released == "November 29th 2026"
        and (.refs | map(.file)) == ["skills/gridpane-a/references/wp.md", "skills/gridpane-b/SKILL.md"]
        and .refs[0].line == 2 and .refs[0].hits == 2' <<<"$out" >/dev/null \
    || fail "the WP-CLI entry is mapped wrongly: $(jq -c '.entries[] | select(.id=="new-wpcli")' <<<"$out")"
jq -e '[.entries[].refs[].file] | all(test("sources\\.md") | not)' <<<"$out" >/dev/null \
    || fail "affected cited sources.md"
ok "affected maps topics to files densest first, skips sources.md and reads the release date"

out="$("$CLI" affected --json --top 1 "${common[@]}" 2>/dev/null)"
jq -e '[.entries[] | select(.id == "new-wpcli") | .refs[]] | length == 1' <<<"$out" >/dev/null \
    || fail "--top 1 kept more than one file"
ok "--top limits the files per topic"

tsv="$("$CLI" affected "${common[@]}" 2>/dev/null)"
grep -qP '^new-other\tunmapped\t\t0$' <<<"$tsv" || fail "TSV does not flag the unmapped entry: $tsv"
grep -qP '^new-wpcli\twp-cli\tskills/gridpane-a/references/wp.md:2\t2$' <<<"$tsv" \
    || fail "TSV row for the mapped entry is wrong: $tsv"
ok "TSV output carries id, topic, file:line and hits"

# --- show, status, prune -----------------------------------------------------

"$CLI" show new-wpcli --cache "$CACHE" | grep -q 'Fixed - WP-CLI' || fail "show did not print the entry"
set +e
"$CLI" show '../etc' --cache "$CACHE" >/dev/null 2>&1; rc=$?
set -e
[[ "$rc" -eq 2 ]] || fail "show accepted a path-like id (exit $rc)"
ok "show prints one entry and rejects path-like ids"

"$CLI" status --json --cache "$CACHE" --prev-manifest "$WORK/baseline.json" \
    | jq -e '.pending == 2 and .snapshot.count == 3' >/dev/null || fail "status is wrong"
ok "status reports the snapshot and pending entries"

mkdir -p "$CACHE/2020-01-01"
: > "$CACHE/2020-01-01/manifest.json"
"$CLI" prune --keep 1 --cache "$CACHE" >/dev/null 2>&1
[[ -d "$CACHE/2020-01-01" ]] || fail "prune deleted without --yes"
"$CLI" prune --keep 1 --yes --cache "$CACHE" >/dev/null 2>&1
[[ ! -d "$CACHE/2020-01-01" && -d "$snap" ]] || fail "prune --yes removed the wrong snapshot"
ok "prune is a dry run without --yes and keeps the newest snapshots"

# --- the checkout is untouched ------------------------------------------------

after_status="$(git -C "$REPO_ROOT" status --porcelain 2>/dev/null || true)"
[[ "$before_status" == "$after_status" ]] || fail "the test wrote into the checkout"
ok "nothing in the checkout changed"

if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -x "$CLI" || fail "shellcheck failed on the CLI"
    ok "shellcheck passes"
fi

printf 'All gridpane-changelog tests passed.\n'
