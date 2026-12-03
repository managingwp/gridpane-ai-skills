#!/usr/bin/env bash
#
# gridpane-changelog.sh - the GridPane changelog half of the refresh loop.
#
# The KB says how GridPane works; the changelog says when that changed, often
# before the KB article is edited. This wrapper drives
# skills/gridpane-tooling/scripts/scrape-changelog.sh the way gridpane-kb-docs.sh
# drives the KB scraper: check for new entries, index a dated snapshot, list what
# is new against a baseline, and map each new entry to the skill files whose
# topic it touches.
#
# Snapshots (digest + entry text) live in the gitignored
# out/gridpane-changelog-cache/<date>/. The only tracked artifact is the digest,
# skills/gridpane-tooling/references/changelog-manifest.json, which carries
# metadata only (id, title, published_at, tags), never entry text.
#
# Exit status: 0 success / nothing new; 1 failure; 2 usage error; 3 check found
# new entries (work, not failure).

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

SCRAPER="$ROOT/skills/gridpane-tooling/scripts/scrape-changelog.sh"
MANIFEST="$ROOT/skills/gridpane-tooling/references/changelog-manifest.json"
MANIFEST_REL="skills/gridpane-tooling/references/changelog-manifest.json"
TOPICS="$ROOT/skills/gridpane-tooling/references/changelog-topics.tsv"
SKILLS_DIR="$ROOT/skills"
CACHE="${GRIDPANE_CHANGELOG_CACHE:-$ROOT/out/gridpane-changelog-cache}"

PREV_MANIFEST=""
SNAPSHOT=""
JSON_OUT=0
NO_PUBLISH=0
CHECK_PAGE=25
KEEP=0
YES=0
TOP=3
SCRAPER_ARGS=()

usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME} <command> [options]

The GridPane changelog half of the refresh loop: find new changelog entries and
the skill files they may make stale.

Commands:
  status             [READ] Committed digest, newest snapshot, entries pending
                     against the baseline. Local state only, no network.
  check              [READ] One request: are there entries the baseline lacks?
                     Exit 0 = nothing new, 3 = new entries.
  refresh            [WRITE] Index every page into a dated snapshot (digest +
                     entry text), then publish the tracked digest if the set of
                     entries changed. Rollback:
                       git checkout -- ${MANIFEST_REL}
  new                [READ] Entries in the snapshot that the baseline lacks.
  affected           [READ] Each new entry, the topics its text matches, and the
                     skill files (file:line) that cover those topics.
  show ID            [READ] Print one entry's text from the snapshot.
  prune --keep N     [DESTRUCTIVE with --yes] Remove all but the newest N
                     snapshots. Prints what it would delete without --yes.

Options:
  --prev-manifest F  Baseline digest for check/new/affected/status. Default: the
                     committed digest at git HEAD (so a refresh you have not
                     committed yet still shows its new entries), else the
                     working-tree digest.
  --snapshot NAME    Snapshot to read (default: the newest in the cache)
  --cache DIR        Snapshot cache (default out/gridpane-changelog-cache, or
                     \$GRIDPANE_CHANGELOG_CACHE)
  --topics FILE      Topic map (default ${TOPICS#"$ROOT"/})
  --skills DIR       Skills tree to scan (default skills/)
  --scraper PATH     Scraper to run (default: the bundled scrape-changelog.sh)
  --scraper-arg ARG  Extra argument passed to the scraper (repeatable; tests use
                     --changelog-json)
  --no-publish       refresh: index the snapshot but leave the tracked digest
  --top N            affected: skill files kept per topic, densest first
                     (default 3; 0 = all)
  --json             new/affected/status: one JSON object on stdout
  --keep N           prune: snapshots to keep
  --yes              prune: actually delete
  -h, --help         Show this help and exit

Exit status: 0 ok or nothing new, 1 failure, 2 usage error, 3 check found new
entries.
EOF
}

log() { printf '%s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
usage_error() { log "error: $*"; usage >&2; exit 2; }
have() { command -v "$1" >/dev/null 2>&1; }

CMD="${1:-}"
[[ -n "$CMD" ]] || { usage >&2; exit 2; }
shift
SHOW_ID=""
case "$CMD" in
    -h|--help) usage; exit 0 ;;
    status|check|refresh|new|affected|prune) ;;
    show) SHOW_ID="${1:-}"; [[ -n "$SHOW_ID" ]] || usage_error "show needs an entry id"; shift ;;
    *) usage_error "unknown command: $CMD" ;;
esac

while [[ $# -gt 0 ]]; do
    case "$1" in
        --prev-manifest) PREV_MANIFEST="${2:?--prev-manifest needs a value}"; shift 2 ;;
        --snapshot)      SNAPSHOT="${2:?--snapshot needs a value}"; shift 2 ;;
        --cache)         CACHE="${2:?--cache needs a value}"; shift 2 ;;
        --topics)        TOPICS="${2:?--topics needs a value}"; shift 2 ;;
        --skills)        SKILLS_DIR="${2:?--skills needs a value}"; shift 2 ;;
        --scraper)       SCRAPER="${2:?--scraper needs a value}"; shift 2 ;;
        --scraper-arg)   SCRAPER_ARGS+=("${2:?--scraper-arg needs a value}"); shift 2 ;;
        --no-publish)    NO_PUBLISH=1; shift ;;
        --json)          JSON_OUT=1; shift ;;
        --top)           TOP="${2:?--top needs a value}"; shift 2 ;;
        --keep)          KEEP="${2:?--keep needs a value}"; shift 2 ;;
        --yes)           YES=1; shift ;;
        -h|--help)       usage; exit 0 ;;
        *) usage_error "unknown option: $1" ;;
    esac
done

have jq || die "jq is required"
[[ "$TOP" =~ ^[0-9]+$ ]] || usage_error "--top must be a number"

WORK="$(mktemp -d)"
# shellcheck disable=SC2329  # invoked indirectly by the EXIT trap below
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

# --- helpers ------------------------------------------------------------------

newest_snapshot() {
    local d
    d="$(find "$CACHE" -mindepth 1 -maxdepth 1 -type d -name '20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]*' \
        2>/dev/null | sort | while IFS= read -r x; do
            [[ -f "$x/manifest.json" ]] && basename "$x"
        done | tail -1)"
    [[ -n "$d" ]] || return 1
    printf '%s' "$d"
}

resolve_snapshot() {
    if [[ -z "$SNAPSHOT" ]]; then
        SNAPSHOT="$(newest_snapshot)" \
            || die "no snapshot in $CACHE: run '$SCRIPT_NAME refresh' first"
    fi
    [[ -f "$CACHE/$SNAPSHOT/manifest.json" ]] || die "snapshot not found: $CACHE/$SNAPSHOT"
}

# The baseline digest: --prev-manifest, else HEAD's committed digest, else the
# working tree's. Printed as a path.
resolve_baseline() {
    if [[ -n "$PREV_MANIFEST" ]]; then
        [[ -f "$PREV_MANIFEST" ]] || die "baseline not found: $PREV_MANIFEST"
        printf '%s' "$PREV_MANIFEST"
        return 0
    fi
    if have git && git -C "$ROOT" cat-file -e "HEAD:$MANIFEST_REL" 2>/dev/null; then
        git -C "$ROOT" show "HEAD:$MANIFEST_REL" > "$WORK/baseline.json"
        printf '%s' "$WORK/baseline.json"
        return 0
    fi
    [[ -f "$MANIFEST" ]] || die "no baseline: pass --prev-manifest"
    printf '%s' "$MANIFEST"
}

# Entries in $2 whose id is not in $1, as a JSON array (newest first).
new_entries() {
    jq -n --slurpfile b "$1" --slurpfile c "$2" '
        ($b[0].entries | map(.id) | map({key: ., value: true}) | from_entries) as $seen
        | [$c[0].entries[] | select($seen[.id] | not)]'
}

removed_entries() {
    jq -n --slurpfile b "$1" --slurpfile c "$2" '
        ($c[0].entries | map(.id) | map({key: ., value: true}) | from_entries) as $have
        | [$b[0].entries[] | select($have[.id] | not)]'
}

run_scraper() {
    [[ -x "$SCRAPER" ]] || die "scraper not executable: $SCRAPER"
    "$SCRAPER" "$@" "${SCRAPER_ARGS[@]+"${SCRAPER_ARGS[@]}"}"
}

# The release date as the entry text states it ("December 2nd 2026", "13th June
# 2023"). published_at is when the entry was posted, and GridPane sometimes posts
# a backlog at once, so the text is the better date. Empty when none is found.
release_date() {
    grep -m1 -Eio '([0-9]{1,2}(st|nd|rd|th)? )?(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]* ([0-9]{1,2}(st|nd|rd|th)?,? )?[0-9]{4}' \
        "$1" 2>/dev/null || true
}

# --- topics -------------------------------------------------------------------

# topic<TAB>entry_regex<TAB>skill_regex, comments and blanks dropped.
load_topics() {
    [[ -f "$TOPICS" ]] || die "topic map not found: $TOPICS"
    awk -F'\t' '!/^#/ && NF >= 2 && $1 != "" {
        s = (NF >= 3 && $3 != "" && $3 != "-") ? $3 : $2
        printf "%s\t%s\t%s\n", $1, $2, s }' "$TOPICS"
}

# Skill references for one topic, cached per run: file<TAB>first_line<TAB>hits,
# densest file first, at most --top rows. sources.md is left out: it is the
# bibliography, so it matches every topic and says nothing about which skill
# text a change makes stale (it still needs a line when a fact changes).
topic_refs() {
    local topic="$1" re="$2" out="$WORK/topic-$1.tsv" f first hits
    local SKILLS_PARENT
    SKILLS_PARENT="$(cd "$SKILLS_DIR/.." && pwd)"
    if [[ ! -f "$out" ]]; then
        while IFS= read -r f; do
            first="$(grep -Ein -m1 -e "$re" "$f" | cut -d: -f1)"
            hits="$(grep -Eic -e "$re" "$f" || true)"
            printf '%s\t%s\t%s\n' "${f#"$SKILLS_PARENT"/}" "$first" "$hits"
        done < <(grep -rEil --include='*.md' --exclude='sources.md' -e "$re" "$SKILLS_DIR" 2>/dev/null | sort) \
            | sort -t$'\t' -k3,3nr -k1,1 > "$out.all"
        if [[ "$TOP" -gt 0 ]]; then
            head -n "$TOP" "$out.all" > "$out"
        else
            cp "$out.all" "$out"
        fi
    fi
    cat "$out"
}

# --- commands -----------------------------------------------------------------

cmd_status() {
    local base snap="" snap_count=0 pending=0 base_count base_date
    base="$(resolve_baseline)"
    base_count="$(jq -r '.count // 0' "$base")"
    base_date="$(jq -r '.fetched_at // "unknown"' "$base")"
    if snap="$(newest_snapshot)"; then
        snap_count="$(jq -r '.count // 0' "$CACHE/$snap/manifest.json")"
        pending="$(new_entries "$base" "$CACHE/$snap/manifest.json" | jq 'length')"
    fi
    if [[ "$JSON_OUT" -eq 1 ]]; then
        jq -n --arg bd "$base_date" --argjson bc "$base_count" --arg snap "$snap" \
            --argjson sc "$snap_count" --argjson pending "$pending" \
            '{baseline: {fetched_at: $bd, count: $bc},
              snapshot: (if $snap == "" then null else {name: $snap, count: $sc} end),
              pending: $pending}'
    else
        printf 'baseline: %s entries, fetched %s\n' "$base_count" "$base_date"
        if [[ -n "$snap" ]]; then
            printf 'snapshot: %s (%s entries)\n' "$snap" "$snap_count"
            printf 'pending:  %s new entries since the baseline\n' "$pending"
        else
            printf 'snapshot: none (run refresh)\n'
        fi
    fi
}

cmd_check() {
    local base n
    base="$(resolve_baseline)"
    run_scraper --strict --max-pages 1 --per-page "$CHECK_PAGE" --out "$WORK/head.json" 2>"$WORK/scrape.err" \
        || { cat "$WORK/scrape.err" >&2; die "changelog request failed"; }
    jq -e '.entries | length > 0' "$WORK/head.json" >/dev/null \
        || die "the changelog returned no entries: refusing to report 'nothing new'"
    new_entries "$base" "$WORK/head.json" > "$WORK/new.json"
    n="$(jq 'length' "$WORK/new.json")"
    if [[ "$n" -eq 0 ]]; then
        printf 'nothing new (newest: %s)\n' "$(jq -r '.entries[0].title' "$WORK/head.json")"
        return 0
    fi
    printf '%s new entr%s since the baseline%s\n' "$n" "$([[ "$n" -eq 1 ]] && printf y || printf ies)" \
        "$([[ "$n" -ge "$CHECK_PAGE" ]] && printf ' (at least; first page only)')"
    jq -r '.[] | "  \(.published_at[0:10])  \(.title)  [\(.tags | join(", "))]"' "$WORK/new.json"
    exit 3
}

cmd_refresh() {
    local date name dir tmp prev_count new_count base added removed
    mkdir -p "$CACHE"
    date="$(date -u +%Y-%m-%d)"
    name="$date"
    if [[ -e "$CACHE/$name" ]]; then
        name="$date-$(date -u +%H%M%S)"
    fi
    tmp="$CACHE/.tmp-$name"
    rm -rf "$tmp"
    mkdir -p "$tmp/entries"
    log "indexing the changelog into $CACHE/$name"
    # --strict: a page that fails, or a run short of the API's total, is an
    # error rather than a smaller digest. The count guard below is the second
    # line of defence, for an API that under-reports its own total.
    if ! run_scraper --strict --out "$tmp/manifest.json" --bodies "$tmp/entries" 2>"$WORK/scrape.err"; then
        cat "$WORK/scrape.err" >&2
        rm -rf "$tmp"
        die "scrape failed; nothing published"
    fi
    new_count="$(jq -r '.count // 0' "$tmp/manifest.json")"
    # Guard: a truncated run (a failed page is only a warning in the scraper)
    # must not replace a good digest.
    # Compare with the newest snapshot, else with the baseline.
    base="$(resolve_baseline)"
    if dir="$(newest_snapshot)"; then
        prev_count="$(jq -r '.count // 0' "$CACHE/$dir/manifest.json")"
    else
        prev_count="$(jq -r '.count // 0' "$base")"
    fi
    if [[ "$new_count" -lt "$prev_count" ]]; then
        tail -5 "$WORK/scrape.err" >&2 || true
        rm -rf "$tmp"
        die "count guard: $new_count entries < $prev_count last time; nothing published"
    fi
    mv "$tmp" "$CACHE/$name"
    log "snapshot $name: $new_count entries"

    added="$(new_entries "$base" "$CACHE/$name/manifest.json" | jq 'length')"
    removed="$(removed_entries "$base" "$CACHE/$name/manifest.json" | jq 'length')"
    printf 'snapshot: %s (%s entries)\n' "$name" "$new_count"
    printf 'against baseline: %s new, %s removed\n' "$added" "$removed"

    if [[ "$NO_PUBLISH" -eq 1 ]]; then
        printf 'publish: skipped (--no-publish)\n'
        return 0
    fi
    if [[ -f "$MANIFEST" ]] && diff -q \
            <(jq -S '[.entries[] | {id, title, tags}]' "$MANIFEST") \
            <(jq -S '[.entries[] | {id, title, tags}]' "$CACHE/$name/manifest.json") >/dev/null; then
        printf 'publish: digest unchanged; %s left alone\n' "$MANIFEST_REL"
        return 0
    fi
    cp "$CACHE/$name/manifest.json" "$MANIFEST"
    printf 'publish: wrote %s\n' "$MANIFEST_REL"
}

# JSON array of new entries with their matched topics and skill references.
build_affected() {
    local base snap_manifest body topic ere sre entry_json id text_file
    base="$(resolve_baseline)"
    resolve_snapshot
    snap_manifest="$CACHE/$SNAPSHOT/manifest.json"
    new_entries "$base" "$snap_manifest" > "$WORK/new.json"
    load_topics > "$WORK/topics.tsv"
    : > "$WORK/rows.jsonl"
    while IFS= read -r entry_json; do
        id="$(jq -r '.id' <<<"$entry_json")"
        text_file="$CACHE/$SNAPSHOT/entries/$id.txt"
        if [[ -f "$text_file" ]]; then
            body="$(cat "$text_file")"
        else
            body="$(jq -r '.title' <<<"$entry_json")"
        fi
        : > "$WORK/refs.jsonl"
        : > "$WORK/hit-topics"
        while IFS=$'\t' read -r topic ere sre; do
            grep -Eiq -e "$ere" <<<"$body" || continue
            printf '%s\n' "$topic" >> "$WORK/hit-topics"
            topic_refs "$topic" "$sre" | while IFS=$'\t' read -r f line hits; do
                jq -cn --arg t "$topic" --arg f "$f" --argjson l "${line:-0}" --argjson h "${hits:-0}" \
                    '{topic: $t, file: $f, line: $l, hits: $h}'
            done >> "$WORK/refs.jsonl"
        done < "$WORK/topics.tsv"
        jq -c --argjson has_text "$([[ -f "$text_file" ]] && printf true || printf false)" \
            --arg released "$(release_date "$text_file")" \
            --slurpfile refs "$WORK/refs.jsonl" \
            --rawfile topics "$WORK/hit-topics" \
            '. + {has_text: $has_text, released: $released,
                  topics: ($topics | split("\n") | map(select(. != ""))),
                  refs: $refs}' <<<"$entry_json" >> "$WORK/rows.jsonl"
    done < <(jq -c '.[]' "$WORK/new.json")
    jq -s --arg snap "$SNAPSHOT" --arg prev "$(jq -r '.fetched_at // "unknown"' "$base")" '
        {baseline: $prev, snapshot: $snap,
         counts: {entries: length,
                  mapped: ([.[] | select(.topics | length > 0)] | length),
                  unmapped: ([.[] | select(.topics | length == 0)] | length),
                  references: ([.[].refs[]] | length),
                  files: ([.[].refs[].file] | unique | length)},
         entries: .}' "$WORK/rows.jsonl"
}

cmd_new() {
    local base
    base="$(resolve_baseline)"
    resolve_snapshot
    new_entries "$base" "$CACHE/$SNAPSHOT/manifest.json" > "$WORK/new.json"
    if [[ "$JSON_OUT" -eq 1 ]]; then
        jq --arg snap "$SNAPSHOT" '{snapshot: $snap, count: length, entries: .}' "$WORK/new.json"
        return 0
    fi
    jq -r '.[] | "\(.id)\t\(.published_at[0:10])\t\(.title)\t\(.tags | join(","))"' "$WORK/new.json"
    log "$(jq 'length' "$WORK/new.json") new entries in snapshot $SNAPSHOT"
}

cmd_affected() {
    build_affected > "$WORK/affected.json"
    if [[ "$JSON_OUT" -eq 1 ]]; then
        cat "$WORK/affected.json"
        return 0
    fi
    # entry_id<TAB>topic<TAB>file:line<TAB>hits ; unmapped entries get one row
    # with topic "unmapped" and an empty location.
    jq -r '.entries[] as $e
        | if ($e.refs | length) > 0 then
            $e.refs[] | "\($e.id)\t\(.topic)\t\(.file):\(.line)\t\(.hits)"
          elif ($e.topics | length) > 0 then
            $e.topics[] | "\($e.id)\t\(.)\t\t0"
          else "\($e.id)\tunmapped\t\t0" end' "$WORK/affected.json"
    jq -r '"\(.counts.entries) new entries (\(.counts.mapped) mapped, \(.counts.unmapped) unmapped); \(.counts.references) references in \(.counts.files) files"' \
        "$WORK/affected.json" >&2
}

cmd_show() {
    resolve_snapshot
    [[ "$SHOW_ID" =~ ^[A-Za-z0-9-]+$ ]] || usage_error "bad entry id: $SHOW_ID"
    local f="$CACHE/$SNAPSHOT/entries/$SHOW_ID.txt"
    [[ -f "$f" ]] || die "no text for $SHOW_ID in snapshot $SNAPSHOT"
    cat "$f"
}

cmd_prune() {
    [[ "$KEEP" =~ ^[0-9]+$ ]] && [[ "$KEEP" -ge 1 ]] || usage_error "prune needs --keep N (N >= 1)"
    local victims
    victims="$(find "$CACHE" -mindepth 1 -maxdepth 1 -type d -name '20[0-9][0-9]-*' 2>/dev/null \
        | sort | head -n "-$KEEP")"
    if [[ -z "$victims" ]]; then
        printf 'nothing to prune\n'
        return 0
    fi
    printf '%s\n' "$victims"
    if [[ "$YES" -ne 1 ]]; then
        log "dry run: pass --yes to delete the snapshots above"
        return 0
    fi
    while IFS= read -r d; do rm -rf -- "$d"; done <<<"$victims"
    log "pruned $(wc -l <<<"$victims" | tr -d ' ') snapshots"
}

case "$CMD" in
    status)   cmd_status ;;
    check)    cmd_check ;;
    refresh)  cmd_refresh ;;
    new)      cmd_new ;;
    affected) cmd_affected ;;
    show)     cmd_show ;;
    prune)    cmd_prune ;;
esac
