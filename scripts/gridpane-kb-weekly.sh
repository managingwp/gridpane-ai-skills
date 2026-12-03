#!/usr/bin/env bash
#
# gridpane-kb-weekly.sh - report-only weekly check of the GridPane Knowledge Base.
#
# Indexes the public KB into an isolated cache, compares the result with the
# baseline this job last acknowledged, and emails the articles that need a human
# to look at them. It never edits a skill, commits, pushes, releases, publishes
# the committed manifest or prunes a snapshot: a person decides what to do with
# the report, using the gridpane-kb-refresh skill.
#
# The recipient is never an argument. Mail goes through the configured
# send-email transport, so a scheduled run cannot address anyone but the mailbox
# that transport already owns.
#
# Changelog: the same run checks the GridPane changelog through
# scripts/gridpane-changelog.sh, against its own baseline, and adds the new
# entries and the skill files their topics touch to the same report. A
# changelog failure is reported, never fatal to the KB half.
#
# Diffs: the run also writes one changed-hunk diff per article under
# state/diffs/<date>/ so the history renderer can commit it later. The ledger
# keeps hashes, not bodies, so capturing here is what survives a snapshot prune.
#
# Isolation: snapshots, the baseline, the last report and the run metadata live
# under out/gridpane-kb-weekly/, which is gitignored. A scheduled run therefore
# cannot race a manual refresh or move skills/gridpane-tooling/references/
# docs-manifest.json.
#
# Exit status: 0 ran and reported, or nothing to report; 1 scrape, guard or
# delivery failure; 2 usage or configuration error, including an overlapping run;
# 3 changes found but delivery suppressed with --no-email.

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

SCRAPER="$ROOT/skills/gridpane-tooling/scripts/scrape-docs.sh"
SEED_MANIFEST="$ROOT/skills/gridpane-tooling/references/docs-manifest.json"
CLI="$ROOT/scripts/gridpane-kb-docs.sh"
SKILLS_DIR="$ROOT/skills"
CACHE="$ROOT/out/gridpane-kb-weekly/cache"
STATE="$ROOT/out/gridpane-kb-weekly/state"
EMAIL_SCRIPT="${GRIDPANE_KB_WEEKLY_EMAIL_SCRIPT:-${XDG_CONFIG_HOME:-$HOME/.config}/opencode/skills/send-email/send-email.sh}"
CHANGELOG_CLI="$ROOT/scripts/gridpane-changelog.sh"
CHANGELOG_SEED="$ROOT/skills/gridpane-tooling/references/changelog-manifest.json"
CHANGELOG_CACHE="$ROOT/out/gridpane-kb-weekly/changelog-cache"
TIMEOUT=1800
NO_CHANGELOG=0

DRY_RUN=0
JSON_OUT=0
NO_EMAIL=0

usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME} [options]

Report-only weekly check of the GridPane Knowledge Base. Indexes the KB into an
isolated cache, compares it with the baseline the last run acknowledged, and
emails the articles a person should review. Changes nothing in the repository.

Options:
  --dry-run            Print the decision and exit. No network, no lock, no
                       writes, no mail.
  --json               Print one JSON object instead of plain lines.
  --cache DIR          Snapshot cache (default out/gridpane-kb-weekly/cache)
  --state DIR          Baseline, last report and run metadata
                       (default out/gridpane-kb-weekly/state)
  --scraper PATH       Index command to run instead of the bundled scraper. It
                       must write a dated snapshot with manifest.json into --cache
  --seed-manifest FILE Baseline manifest for the first run (default: the
                       committed skills/gridpane-tooling/references/docs-manifest.json)
  --email-script PATH  send-email transport to use (default:
                       ~/.config/opencode/skills/send-email/send-email.sh, or
                       \$GRIDPANE_KB_WEEKLY_EMAIL_SCRIPT)
  --no-email           Build and store the report, deliver nothing; exits 3 when
                       there is something to report
  --timeout SECS       Maximum seconds for the index run (default 1800)
  --no-changelog       Skip the GridPane changelog half of the report
  --changelog-cli PATH Changelog command to run instead of
                       scripts/gridpane-changelog.sh (tests use a fixture)
  --changelog-cache DIR
                       Changelog snapshots (default
                       out/gridpane-kb-weekly/changelog-cache)
  -h, --help           Show this help and exit

Configuration:
  Mail settings come from the send-email transport (environment first, then its
  config file). This script has no recipient option, by design.

Files written, all under --state unless noted:
  baseline-manifest.json   the manifest the last delivered report acknowledged
  changelog-baseline.json  the changelog digest the last delivered report
                           acknowledged (seeded from the committed
                           changelog-manifest.json)
  last-report.txt          the report as delivered (or the one held back)
  last-run.json            status, counts, snapshot, baseline, mail result
  history.jsonl            one record per completed comparison, for
                           scripts/gridpane-kb-history.sh
  diffs/<date>/            one changed-hunk diff per article, which
                           scripts/gridpane-kb-history.sh copies into kb-changes/
                           when a person renders the history
  run.lock                 held while a run is in progress

Exit status: 0 success, 1 scrape/guard/delivery failure, 2 usage or
configuration error, 3 changes found but not delivered.
EOF
}

log() { printf '%s\n' "$*" >&2; }
die() { log "error: $*"; exit 2; }
have() { command -v "$1" >/dev/null 2>&1; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)  DRY_RUN=1; shift ;;
        --json)     JSON_OUT=1; shift ;;
        --no-email) NO_EMAIL=1; shift ;;
        --cache)    CACHE="${2:?--cache needs a value}"; shift 2 ;;
        --cache=*)  CACHE="${1#--cache=}"; shift ;;
        --state)    STATE="${2:?--state needs a value}"; shift 2 ;;
        --state=*)  STATE="${1#--state=}"; shift ;;
        --scraper)  SCRAPER="${2:?--scraper needs a value}"; shift 2 ;;
        --scraper=*) SCRAPER="${1#--scraper=}"; shift ;;
        --seed-manifest) SEED_MANIFEST="${2:?--seed-manifest needs a value}"; shift 2 ;;
        --seed-manifest=*) SEED_MANIFEST="${1#--seed-manifest=}"; shift ;;
        --email-script) EMAIL_SCRIPT="${2:?--email-script needs a value}"; shift 2 ;;
        --email-script=*) EMAIL_SCRIPT="${1#--email-script=}"; shift ;;
        --timeout)  TIMEOUT="${2:?--timeout needs a value}"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#--timeout=}"; shift ;;
        --no-changelog) NO_CHANGELOG=1; shift ;;
        --changelog-cli) CHANGELOG_CLI="${2:?--changelog-cli needs a value}"; shift 2 ;;
        --changelog-cli=*) CHANGELOG_CLI="${1#--changelog-cli=}"; shift ;;
        --changelog-cache) CHANGELOG_CACHE="${2:?--changelog-cache needs a value}"; shift 2 ;;
        --changelog-cache=*) CHANGELOG_CACHE="${1#--changelog-cache=}"; shift ;;
        -h|--help)  usage; exit 0 ;;
        -*) log "error: unknown option: $1"; usage >&2; exit 2 ;;
        *)  log "error: unexpected argument: $1 (there is no recipient option)"; exit 2 ;;
    esac
done

have jq || die "jq is required"
[[ "$TIMEOUT" =~ ^[0-9]+$ ]] && [[ "$TIMEOUT" -gt 0 ]] || die "--timeout must be a positive integer"
[[ -x "$SCRAPER" ]] || die "index command not found or not executable: $SCRAPER"
[[ -x "$CLI" ]] || die "not executable: $CLI"

BASELINE="$STATE/baseline-manifest.json"
REPORT="$STATE/last-report.txt"
RUN_LOG="$STATE/last-run.json"
HISTORY="$STATE/history.jsonl"
HISTORY_CLI="$ROOT/scripts/gridpane-kb-history.sh"
CL_BASELINE="$STATE/changelog-baseline.json"
CL_STATUS="skipped"   # skipped | ok | failed
CL_DETAIL=""
CL_JSON=""
CL_NEW=0
DIFF_JSON=""
WORK=""

# shellcheck disable=SC2329  # invoked indirectly by the EXIT trap below
cleanup() {
    [[ -n "$WORK" && -d "$WORK" ]] && rm -rf "$WORK"
    return 0
}
trap cleanup EXIT

today() { date -u +%Y-%m-%d; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# --- decisions ---------------------------------------------------------------

# The newest completed snapshot in the cache: the one the diff treats as current.
newest_snapshot() {
    local name="" dir=""
    if [[ -L "$CACHE/latest" ]]; then
        name="$(readlink "$CACHE/latest")"
    elif [[ -f "$CACHE/latest" ]]; then
        name="$(head -1 "$CACHE/latest")"
    fi
    if [[ -n "$name" && -f "$CACHE/$name/manifest.json" ]]; then
        printf '%s' "$name"
        return 0
    fi
    dir="$(find "$CACHE" -maxdepth 1 -type d -name '20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]*' \
        2>/dev/null | sort | while IFS= read -r d; do
            [[ -f "$d/manifest.json" ]] && basename "$d"
        done | tail -1)"
    [[ -n "$dir" ]] || return 1
    printf '%s' "$dir"
}

manifest_count() {
    jq -r '.count // 0' "$1" 2>/dev/null || printf '0'
}

# The baseline's own date, used only to describe the comparison in the report.
manifest_date() {
    local fetched
    fetched="$(jq -r '.fetched_at // ""' "$1" 2>/dev/null || true)"
    if [[ -n "$fetched" ]]; then
        printf '%s' "${fetched%%T*}"
    else
        printf 'unknown'
    fi
}

print_decision() {
    local decision="ready" seeded="no"
    [[ -f "$BASELINE" ]] || { decision="first-run"; seeded="yes"; }
    if [[ "$JSON_OUT" -eq 1 ]]; then
        jq -n --arg decision "$decision" --arg baseline "$BASELINE" \
            --arg cache "$CACHE" --arg state "$STATE" --arg scraper "$SCRAPER" \
            --arg seed "$SEED_MANIFEST" --arg email "$EMAIL_SCRIPT" \
            --argjson seeded "$([[ "$seeded" == yes ]] && printf true || printf false)" \
            --argjson email_ready "$([[ -x "$EMAIL_SCRIPT" ]] && printf true || printf false)" \
            '{decision: $decision, dry_run: true, baseline_exists: ($decision == "ready"),
              seed_manifest: $seed, seed_pending: $seeded,
              cache: $cache, state: $state, scraper: $scraper,
              email_script: $email, email_ready: $email_ready}'
    else
        printf 'decision: %s\n' "$decision"
        printf 'baseline: %s (%s)\n' "$BASELINE" \
            "$([[ "$seeded" == yes ]] && printf 'seeded from the committed manifest on this run' || printf 'present')"
        printf 'cache:    %s\n' "$CACHE"
        printf 'state:    %s\n' "$STATE"
        printf 'index:    %s\n' "$SCRAPER"
        printf 'email:    %s (%s)\n' "$EMAIL_SCRIPT" \
            "$([[ -x "$EMAIL_SCRIPT" ]] && printf 'executable' || printf 'not executable: delivery would fail')"
        printf 'dry run:  no network, no lock, no writes, no mail\n'
    fi
}

# --- reporting ---------------------------------------------------------------

# Titles keyed by URL without its trailing slash, which is how the citation rows
# carry them.
title_map() {
    jq -c '[.entries[] | {key: (.url | sub("/$"; "")), value: .title}] | from_entries' "$1"
}

write_report() {
    local snap="$1" manifest="$2" affected="$3" out="$4" date="$5"
    local titles base_date base_count curr_count refs files
    titles="$(title_map "$manifest")"
    base_date="$(manifest_date "$BASELINE")"
    base_count="$(manifest_count "$BASELINE")"
    curr_count="$(manifest_count "$manifest")"
    refs="$(jq -r '.counts.references' "$affected")"
    files="$(jq -r '.counts.files' "$affected")"

    {
        printf 'GridPane KB weekly report — %s\n' "$date"
        printf 'Baseline %s (%s articles) -> snapshot %s (%s articles)\n' \
            "$base_date" "$base_count" "$snap" "$curr_count"
        printf 'Changes: %s\n\n' "$(status_summary "$affected")"
        printf 'Review candidates — cited by a skill: %s references in %s files\n' \
            "$refs" "$files"
        if [[ "$refs" -eq 0 ]]; then
            printf '  (none)\n'
        fi
        jq -r --argjson titles "$titles" '
            [.rows[] | select(.file != null)]
            | sort_by(.file, .line) | .[0:60]
            | .[] | "  \(.file):\(.line)\n    \(.status)  \($titles[.url] // "(title unavailable)")\n    \(.url)"' \
            "$affected"
        jq -r '[.rows[] | select(.file != null)] | length' "$affected" \
            | awk -v n=60 '$1 > n { printf "  (+%d more references)\n", $1 - n }'
        printf '\nNot cited by any skill\n'
        jq -r --argjson titles "$titles" '
            [.rows[] | select(.file == null)] | sort_by(.status, .url)
            | if length == 0 then "  (none)"
              else (.[0:40] | .[] | "  \(.status)  \($titles[.url] // "(title unavailable)")\n    \(.url)") end' \
            "$affected"
        jq -r '[.rows[] | select(.file == null)] | length' "$affected" \
            | awk -v n=40 '$1 > n { printf "  (+%d more articles)\n", $1 - n }'
        write_changelog_section
        printf '\nNotes\n'
        printf '  "changed" means the rendered body hash differs; the wording may be\n'
        printf '  identical. Read the article before editing a citation.\n'
        printf '  Act with the gridpane-kb-refresh skill: scripts/gridpane-kb-docs.sh\n'
        printf '  refresh, then affected. This report changed nothing on its own.\n'
        printf '  An uncited article may deserve a citation, or may be irrelevant.\n'
    } > "$out"
}

# The changelog half of the report: one block per new entry, newest first, with
# its release date, tags, matched topics and the densest skill files per topic.
# Every new entry is listed: the baseline advances past all of them once the
# report is delivered, so an entry left out here would never be reported.
write_changelog_section() {
    printf '\nGridPane changelog\n'
    case "$CL_STATUS" in
        skipped) printf '  (not checked: --no-changelog)\n'; return 0 ;;
        failed)
            printf '  The changelog check FAILED; its baseline was not advanced.\n'
            [[ -n "$CL_DETAIL" ]] && while IFS= read -r l; do printf '    %s\n' "$l"; done <<<"$CL_DETAIL"
            return 0 ;;
    esac
    jq -r '
        "  \(.counts.entries) new entries since \(.baseline[0:10]) (\(.counts.mapped) mapped to skill topics, \(.counts.unmapped) unmapped)",
        (if .counts.entries == 0 then "  (none)" else empty end),
        (.entries[] |
            "  \(if .released != "" then .released else .published_at[0:10] end)  \(.title)  [\(.tags | join(", "))]",
            "    id \(.id)",
            (if (.topics | length) == 0 then "    topics: (none matched: read it, then extend changelog-topics.tsv if it matters)"
             else "    topics: \(.topics | join(", "))" end),
            (.refs | group_by(.topic)[] | "      \(.[0].topic): \(map("\(.file):\(.line)") | join(", "))"))' "$CL_JSON"
    # The entry text lives in this run's cache and snapshot, not in the manual
    # refresh cache, so the command names both.
    local cache_arg snap
    cache_arg="${CHANGELOG_CACHE#"$ROOT"/}"
    snap="$(jq -r '.snapshot // ""' "$CL_JSON")"
    printf '  Read an entry (from the checkout):\n'
    printf '    scripts/gridpane-changelog.sh show ID --cache %q --snapshot %q\n' "$cache_arg" "$snap"
    printf '  Topic matches are keyword hints, not proof a skill is wrong: confirm\n'
    printf '  against the KB or a server before editing a fact.\n'
}

# Distinct articles per status, for the header line.
status_summary() {
    jq -r '
        [.rows[]] | group_by(.url) | map(.[0].status)
        | group_by(.) | map({key: .[0], value: length}) | from_entries
        | "\(.added // 0) added, \(.removed // 0) removed, \(.changed // 0) changed, \(.title // 0) title-only"' \
        "$1"
}

changed_articles() {
    jq -r '[.rows[].url] | unique | length' "$1"
}

subject_for() {
    local count="$1" date="$2" parts=()
    [[ "$count" -gt 0 ]] && parts+=("$count article(s) need review")
    [[ "$CL_NEW" -gt 0 ]] && parts+=("$CL_NEW changelog entr$([[ "$CL_NEW" -eq 1 ]] && printf y || printf ies)")
    [[ "$CL_STATUS" == failed ]] && parts+=("changelog check failed")
    [[ ${#parts[@]} -gt 0 ]] || parts=("$count article(s) need review")
    local joined
    joined="$(printf '%s, ' "${parts[@]}")"
    printf 'GridPane KB weekly: %s (%s)' "${joined%, }" "$date"
}

# --- delivery ----------------------------------------------------------------

send_mail() {
    local subject="$1" body="$2"
    if [[ ! -x "$EMAIL_SCRIPT" ]]; then
        log "error: mail transport not executable: $EMAIL_SCRIPT"
        return 1
    fi
    if timeout 180 "$EMAIL_SCRIPT" "$subject" < "$body"; then
        return 0
    fi
    log "error: mail transport failed for: $subject"
    return 1
}

record_run() {
    local status="$1" email="$2" snap="$3" affected="$4" date="$5"
    local counts="{}"
    if [[ -n "$affected" && -f "$affected" ]]; then
        counts="$(jq -c '.counts' "$affected")"
    fi
    jq -n --arg status "$status" --arg at "$(now)" --arg date "$date" \
        --arg snapshot "$snap" --arg baseline "$BASELINE" \
        --arg report "$REPORT" --argjson counts "$counts" --arg email "$email" \
        --arg cl_status "$CL_STATUS" --argjson cl_new "$CL_NEW" \
        '{status: $status, at: $at, date: $date, snapshot: $snapshot,
          baseline: $baseline, counts: $counts, email: $email, report: $report,
          changelog: {status: $cl_status, new: $cl_new}}' \
        > "$RUN_LOG"
}

# --- history -----------------------------------------------------------------

# One JSON line per completed comparison, in the job's own state directory. The
# ledger stays gitignored: scripts/gridpane-kb-history.sh renders it into the
# committed KB-CHANGES.md, so a scheduled run still writes nothing tracked.
record_history() {
    local result="$1" snap="$2" manifest="$3" affected="$4" date="$5"
    local baseline_date baseline_snap titles diffs diff_dir
    baseline_date="$(manifest_date "$BASELINE")"
    titles="$(jq -c -n --slurpfile b "$BASELINE" --slurpfile c "$manifest" '
        (($b[0].entries // []) + ($c[0].entries // []))
        | map({key: (.url | sub("/$"; "")), value: .title})
        | from_entries')"
    if [[ -n "$DIFF_JSON" && -f "$DIFF_JSON" ]]; then
        baseline_snap="$(jq -r '.baseline // ""' "$DIFF_JSON")"
        diff_dir="$(jq -r '.dir // ""' "$DIFF_JSON")"
        diffs="$(jq -c '[.articles[] | {key: .url, value: {file, kind}}] | from_entries' \
            "$DIFF_JSON")"
    else
        baseline_snap=""
        diff_dir=""
        diffs='{}'
    fi
    jq -c --arg date "$date" --arg snap "$snap" --arg baseline "$baseline_date" \
        --arg baseline_snap "$baseline_snap" --arg diff_dir "$diff_dir" \
        --arg result "$result" --argjson titles "$titles" --argjson diffs "$diffs" '
        .rows as $rows
        | ( $rows
            | group_by(.url)
            | map(.[0] as $row
                | {status: $row.status,
                   url: $row.url,
                   title: ($titles[$row.url] // ""),
                   citations: ([ .[] | select(.file != null)
                                 | "\(.file | sub("^.*/skills/"; "skills/")):\(.line)" ] | unique),
                   diff: ($diffs[$row.url].file // ""),
                   diff_kind: ($diffs[$row.url].kind // "unavailable")})
          ) as $articles
        | {schema: 2, date: $date, snapshot: $snap, baseline: $baseline,
           baseline_snapshot: $baseline_snap, diff_dir: $diff_dir,
           result: $result,
           counts: {
               added: ([$articles[] | select(.status == "added")] | length),
               removed: ([$articles[] | select(.status == "removed")] | length),
               changed: ([$articles[] | select(.status == "changed")] | length),
               title_only: ([$articles[] | select(.status == "title")] | length),
               references: (.counts.references // 0),
               files: (.counts.files // 0)},
           articles: $articles}' "$affected" >> "$HISTORY"
}

advance_baseline() {
    local manifest="$1" tmp
    tmp="$(mktemp "$STATE/.baseline.XXXXXX")"
    cp "$manifest" "$tmp"
    mv "$tmp" "$BASELINE"
    advance_changelog_baseline
}

# Only an ok changelog run moves its baseline, so a failed check recomputes the
# same entries next week instead of losing them.
advance_changelog_baseline() {
    [[ "$CL_STATUS" == ok && -n "$CL_JSON" ]] || return 0
    local snap manifest tmp
    snap="$(jq -r '.snapshot // ""' "$CL_JSON")"
    manifest="$CHANGELOG_CACHE/$snap/manifest.json"
    [[ -n "$snap" && -f "$manifest" ]] || { log "warning: changelog snapshot missing; baseline kept"; return 0; }
    tmp="$(mktemp "$STATE/.cl-baseline.XXXXXX")"
    cp "$manifest" "$tmp"
    mv "$tmp" "$CL_BASELINE"
}

# Index the changelog and map new entries to skills. Sets CL_STATUS, CL_JSON,
# CL_NEW and CL_DETAIL; never exits.
run_changelog() {
    if [[ "$NO_CHANGELOG" -eq 1 ]]; then
        CL_STATUS="skipped"
        return 0
    fi
    if [[ ! -x "$CHANGELOG_CLI" ]]; then
        CL_STATUS="failed"; CL_DETAIL="not executable: $CHANGELOG_CLI"
        return 0
    fi
    if [[ ! -f "$CL_BASELINE" ]]; then
        if [[ -f "$CHANGELOG_SEED" ]]; then
            cp "$CHANGELOG_SEED" "$CL_BASELINE"
            log "first changelog run: seeded its baseline from $CHANGELOG_SEED"
        else
            CL_STATUS="failed"; CL_DETAIL="no changelog seed: $CHANGELOG_SEED"
            return 0
        fi
    fi
    mkdir -p "$CHANGELOG_CACHE"
    if ! timeout 600 "$CHANGELOG_CLI" refresh --no-publish --cache "$CHANGELOG_CACHE" \
            --prev-manifest "$CL_BASELINE" >"$WORK/cl-refresh.log" 2>&1; then
        CL_STATUS="failed"; CL_DETAIL="$(tail -6 "$WORK/cl-refresh.log")"
        return 0
    fi
    CL_JSON="$WORK/changelog.json"
    if ! timeout 600 "$CHANGELOG_CLI" affected --json --cache "$CHANGELOG_CACHE" \
            --prev-manifest "$CL_BASELINE" --skills "$SKILLS_DIR" \
            >"$CL_JSON" 2>"$WORK/cl-affected.err" \
        || ! jq -e '.entries | type == "array"' "$CL_JSON" >/dev/null 2>&1; then
        CL_STATUS="failed"; CL_DETAIL="$(tail -6 "$WORK/cl-affected.err")"; CL_JSON=""
        return 0
    fi
    CL_STATUS="ok"
    CL_NEW="$(jq -r '.counts.entries' "$CL_JSON")"
}

fail_run() {
    local reason="$1" detail="$2" snap="${3:-unknown}" affected="${4:-}"
    local date body
    date="$(today)"
    body="$(mktemp)"
    {
        printf 'GridPane KB weekly run failed — %s\n\n' "$date"
        printf '%s\n\n' "$reason"
        if [[ -n "$detail" ]]; then
            printf 'Details\n%s\n\n' "$detail"
        fi
        printf 'The baseline was not advanced, so the next run recomputes these changes.\n'
        printf 'Baseline: %s\nState:    %s\n' "$BASELINE" "$STATE"
    } > "$body"
    cp "$body" "$REPORT"
    log "error: $reason"
    mail_result="not-sent"
    if [[ "$NO_EMAIL" -eq 0 ]]; then
        if send_mail "GridPane KB weekly: FAILED ($date)" "$body"; then
            mail_result="ok"
        else
            mail_result="failed"
            log "error: the failure notification could not be sent either"
        fi
    fi
    record_run "failed" "$mail_result" "$snap" "$affected" "$date"
    rm -f "$body"
    exit 1
}

# --- run ---------------------------------------------------------------------

if [[ "$DRY_RUN" -eq 1 ]]; then
    print_decision
    exit 0
fi

mkdir -p "$STATE"
exec 9>"$STATE/run.lock"
if ! flock -n 9; then
    die "already running: another $SCRIPT_NAME holds $STATE/run.lock"
fi

mkdir -p "$CACHE"

if [[ ! -f "$BASELINE" ]]; then
    [[ -f "$SEED_MANIFEST" ]] \
        || fail_run "first run has no seed manifest" "missing: $SEED_MANIFEST"
    cp "$SEED_MANIFEST" "$BASELINE"
    log "first run: seeded the baseline from $SEED_MANIFEST"
fi

date_today="$(today)"
WORK="$(mktemp -d)"
scrape_log="$WORK/index.log"

if ! timeout "$TIMEOUT" "$SCRAPER" --cache "$CACHE" >"$scrape_log" 2>&1; then
    fail_run "the index run failed" "$(tail -12 "$scrape_log")"
fi

snap="$(newest_snapshot)" \
    || fail_run "the index run produced no completed snapshot" "$(tail -5 "$scrape_log")"
manifest="$CACHE/$snap/manifest.json"
affected="$WORK/affected.json"

if ! "$CLI" affected --prev-manifest "$BASELINE" --all --json \
        --cache "$CACHE" --skills "$SKILLS_DIR" >"$affected" 2>"$WORK/affected.err"; then
    fail_run "the comparison against the baseline failed" \
        "$(tail -5 "$WORK/affected.err")" "$snap"
fi
jq -e '.rows | type == "array"' "$affected" >/dev/null 2>&1 \
    || fail_run "the comparison produced no usable JSON" "$(head -3 "$affected")" "$snap"

changed="$(changed_articles "$affected")"
refs="$(jq -r '.counts.references' "$affected")"

run_changelog
[[ "$CL_STATUS" == failed ]] && log "warning: changelog check failed: ${CL_DETAIL%%$'\n'*}"

if [[ "$changed" -eq 0 && "$CL_NEW" -eq 0 && "$CL_STATUS" != failed ]]; then
    record_history "no-change" "$snap" "$manifest" "$affected" "$date_today"
    advance_baseline "$manifest"
    record_run "no-change" "not-sent" "$snap" "$affected" "$date_today"
    log "no article changes or changelog entries since the baseline; nothing to send"
    if [[ "$JSON_OUT" -eq 1 ]]; then
        jq -n --arg snapshot "$snap" --arg date "$date_today" \
            '{result: "no-change", changed: 0, snapshot: $snapshot, date: $date}'
    else
        printf 'result: no-change (0 articles)\nsnapshot: %s\n' "$snap"
    fi
    exit 0
fi

# Diffs are captured now, while both bodies exist: the ledger keeps only hashes,
# so a diff rendered after a prune would be lost. A failure here costs the diffs,
# never the report.
DIFF_JSON="$WORK/diffs.json"
if [[ "$changed" -eq 0 ]]; then
    DIFF_JSON=""
elif ! timeout 600 "$HISTORY_CLI" --emit-diffs --json --affected "$affected" \
        --date "$date_today" --snapshot "$CACHE/$snap" \
        --baseline-manifest "$BASELINE" --state "$STATE" \
        >"$DIFF_JSON" 2>"$WORK/diffs.log"; then
    log "warning: could not extract diffs; the interval is recorded without them"
    tail -3 "$WORK/diffs.log" >&2 || true
    DIFF_JSON=""
fi

tmp_report="$STATE/.report.XXXXXX"
tmp_report="$(mktemp "$tmp_report")"
write_report "$snap" "$manifest" "$affected" "$tmp_report" "$date_today"
mv "$tmp_report" "$REPORT"

subject="$(subject_for "$changed" "$date_today")"

if [[ "$NO_EMAIL" -eq 1 ]]; then
    record_history "held" "$snap" "$manifest" "$affected" "$date_today"
    record_run "held" "suppressed" "$snap" "$affected" "$date_today"
    log "$changed article(s) changed; report held at $REPORT (--no-email)"
    if [[ "$JSON_OUT" -eq 1 ]]; then
        jq -n --arg snapshot "$snap" --arg report "$REPORT" --argjson changed "$changed" \
            --argjson changelog "$CL_NEW" \
            '{result: "held", changed: $changed, changelog: $changelog, snapshot: $snapshot, report: $report}'
    else
        printf 'result: held (%s articles, not sent)\nreport: %s\n' "$changed" "$REPORT"
    fi
    exit 3
fi

if send_mail "$subject" "$REPORT"; then
    record_history "sent" "$snap" "$manifest" "$affected" "$date_today"
    advance_baseline "$manifest"
    record_run "sent" "ok" "$snap" "$affected" "$date_today"
    log "sent: $subject ($refs references)"
    if [[ "$JSON_OUT" -eq 1 ]]; then
        jq -n --arg snapshot "$snap" --arg report "$REPORT" --argjson changed "$changed" \
            --argjson refs "$refs" --arg subject "$subject" --argjson changelog "$CL_NEW" \
            '{result: "sent", changed: $changed, references: $refs, changelog: $changelog,
              snapshot: $snapshot, report: $report, subject: $subject}'
    else
        printf 'result: sent (%s articles, %s references)\nsnapshot: %s\n' \
            "$changed" "$refs" "$snap"
    fi
    exit 0
fi

record_history "delivery-failed" "$snap" "$manifest" "$affected" "$date_today"
record_run "delivery-failed" "failed" "$snap" "$affected" "$date_today"
log "error: the report was built but not delivered; it stays at $REPORT"
log "error: the baseline was not advanced, so the next run retries these changes"
exit 1
