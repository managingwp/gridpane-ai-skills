#!/usr/bin/env bash
#
# scrape-changelog.sh - read-only digest of the GridPane changelog (Upvoty).
#
# The changelog at https://roadmap.gridpane.com/changelog is a JavaScript SPA,
# but it reads a public JSON API. This script resolves the portal, pages through
# that API, and writes a digest manifest of id/title/published_at/tags. It uses
# curl + jq only - no browser, no Node.
#
# The portal endpoint is public and issues a per-session access token; the
# script fetches that token at runtime and never stores it.
#
# Usage: scrape-changelog.sh [options]

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
PORTAL_HOST="roadmap.gridpane.com"
API_BASE="https://core-api.upvotyfeedback.com"
PORTAL_CONFIG=""
CHANGELOG_JSON=""
OUT=""
PER_PAGE=100
MAX_PAGES=0
LIMIT=0
BODIES=""
STRICT=0
UA="gridpane-ai-skills-changelog-scraper/1.0 (+https://github.com/managingwp/gridpane-ai-skills)"

usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME} [options]

Read-only digest of the GridPane changelog. Resolves the public portal, pages
through the changelog API, and writes a JSON digest of
id/title/published_at/tags.

Options:
  --portal-host HOST   Portal host (default ${PORTAL_HOST})
  --api-base URL       API base (default ${API_BASE})
  --portal-config SRC  Portal config JSON: a file path or URL (default derived)
  --changelog-json F   Offline: read a single changelog page from this file
  --out FILE           Write the digest here (default stdout)
  --per-page N         Items per API page (default ${PER_PAGE})
  --max-pages N        Stop after N pages (default: all)
  --limit N            Keep only the first N entries (default: all)
  --strict             Fail instead of warning when a page cannot be fetched,
                       and when a full run (no --max-pages or --limit) ends
                       with fewer entries than the API's reported total. Use
                       it whenever the output replaces an earlier digest
  --bodies DIR         Also write each entry's text, tags stripped, to
                       DIR/<id>.txt. Keep DIR in a gitignored cache: entry text
                       is GridPane's prose and is never committed
  -h, --help           Show this help and exit

Exit status: 0 on success, 2 on usage error, 1 on failure.
EOF
}

log() { printf '%s\n' "$*" >&2; }
have() { command -v "$1" >/dev/null 2>&1; }
die() { log "error: $*"; exit 1; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --portal-host)   PORTAL_HOST="${2:?--portal-host needs a value}"; shift 2 ;;
        --api-base)      API_BASE="${2:?--api-base needs a value}"; shift 2 ;;
        --portal-config) PORTAL_CONFIG="${2:?--portal-config needs a value}"; shift 2 ;;
        --changelog-json) CHANGELOG_JSON="${2:?--changelog-json needs a value}"; shift 2 ;;
        --out)           OUT="${2:?--out needs a value}"; shift 2 ;;
        --per-page)      PER_PAGE="${2:?--per-page needs a value}"; shift 2 ;;
        --max-pages)     MAX_PAGES="${2:?--max-pages needs a value}"; shift 2 ;;
        --limit)         LIMIT="${2:?--limit needs a value}"; shift 2 ;;
        --bodies)        BODIES="${2:?--bodies needs a value}"; shift 2 ;;
        --strict)        STRICT=1; shift ;;
        -h|--help)       usage; exit 0 ;;
        *) log "error: unknown option: $1"; usage >&2; exit 2 ;;
    esac
done

have curl || die "curl is required"
have jq || die "jq is required"

append_page() {
    jq -c '.items[] | {id, title, published_at: .publishedAt, tags: ([.tags[]?.label])}'
}

# Plain text of every entry on one page, one JSON line per entry, for --bodies.
# Block tags become line breaks, the rest is dropped, and the common entities are
# decoded. Good enough to match keywords against; not meant for display.
page_bodies() {
    jq -c '.items[] | {id, text: ("# " + (.title // "") + "\n\n" + ((.content // "")
        | gsub("<(br|/p|/li|/h[1-6]|/div)[^>]*>"; "\n"; "i")
        | gsub("<[^>]+>"; "")
        | gsub("&nbsp;"; " ") | gsub("&amp;"; "&") | gsub("&lt;"; "<")
        | gsub("&gt;"; ">") | gsub("&quot;"; "\"") | gsub("&#0?39;"; "\u0027")
        | gsub("\n[ \t]+"; "\n") | gsub("\n{3,}"; "\n\n")))}'
}

write_bodies() {
    [[ -n "$BODIES" ]] || return 0
    local line id
    while IFS= read -r line; do
        id="$(jq -r '.id' <<<"$line")"
        [[ "$id" =~ ^[A-Za-z0-9-]+$ ]] || { log "warning: skipped body with odd id: $id"; continue; }
        [[ -f "$BODIES/$id.txt" ]] && continue
        jq -r '.text' <<<"$line" > "$BODIES/$id.txt"
    done < <(page_bodies)
}

ENTRIES="$(mktemp)"
DEDUP="$(mktemp)"
LIMITED="$(mktemp)"
FINAL="$(mktemp)"
trap 'rm -f "$ENTRIES" "$DEDUP" "$LIMITED" "$FINAL"' EXIT

FETCH_FAILED=0
API_TOTAL=""

if [[ -n "$BODIES" ]]; then
    mkdir -p "$BODIES" || die "cannot create --bodies directory: $BODIES"
fi

if [[ -n "$CHANGELOG_JSON" ]]; then
    [[ -f "$CHANGELOG_JSON" ]] || die "changelog file not found: $CHANGELOG_JSON"
    append_page < "$CHANGELOG_JSON" >> "$ENTRIES"
    API_TOTAL="$(jq -r '.total // empty' "$CHANGELOG_JSON")"
    write_bodies < "$CHANGELOG_JSON"
else
    if [[ -n "$PORTAL_CONFIG" && -f "$PORTAL_CONFIG" ]]; then
        portal_json="$(cat "$PORTAL_CONFIG")"
    else
        portal_url="${PORTAL_CONFIG:-$API_BASE/public/projects/$PORTAL_HOST}"
        portal_json="$(curl -fsSL --retry 3 --max-time 30 -A "$UA" "$portal_url")" \
            || die "could not fetch portal config: $portal_url"
    fi

    owner="$(jq -r '.owner // empty' <<<"$portal_json")"
    project="$(jq -r '.id // empty' <<<"$portal_json")"
    token="$(jq -r '.accountSession.accessToken // empty' <<<"$portal_json")"
    [[ -n "$owner" && -n "$project" ]] || die "portal config missing owner/id"

    auth=()
    [[ -n "$token" ]] && auth=(-H "Authorization: Bearer portal_$token")

    page=1
    while :; do
        url="$API_BASE/$owner/projects/$project/changelog?perPage=$PER_PAGE&page=$page"
        if ! page_json="$(curl -fsSL --retry 3 --max-time 30 -A "$UA" "${auth[@]}" "$url")"; then
            log "warning: fetch failed: $url"
            FETCH_FAILED=1
            break
        fi
        count="$(jq '.items | length' <<<"$page_json")"
        [[ "$page" -eq 1 ]] && API_TOTAL="$(jq -r '.total // empty' <<<"$page_json")"
        [[ "$count" -eq 0 ]] && break
        append_page <<<"$page_json" >> "$ENTRIES"
        write_bodies <<<"$page_json"
        pages="$(jq -r '.pages // 1' <<<"$page_json")"
        [[ "$MAX_PAGES" -gt 0 && "$page" -ge "$MAX_PAGES" ]] && break
        [[ "$page" -ge "$pages" ]] && break
        page=$((page + 1))
        sleep 1
    done
fi

# Deduplicate by id (keep first), apply the limit, sort newest first.
jq -s 'reduce .[] as $x ([]; if (map(.id) | index($x.id)) then . else . + [$x] end)' \
    "$ENTRIES" > "$DEDUP"
if [[ "$LIMIT" -gt 0 ]]; then
    jq ".[0:$LIMIT]" "$DEDUP" > "$LIMITED"
else
    cp "$DEDUP" "$LIMITED"
fi
jq 'sort_by(.published_at) | reverse' "$LIMITED" > "$FINAL"

# --strict: a partial run must not look like a complete one. A page that failed
# and a full run short of the API's total both stop here, before any output.
if [[ "$STRICT" -eq 1 ]]; then
    [[ "$FETCH_FAILED" -eq 0 ]] || die "strict: a page failed to fetch; refusing a partial digest"
    if [[ "$MAX_PAGES" -eq 0 && "$LIMIT" -eq 0 && "$API_TOTAL" =~ ^[0-9]+$ ]]; then
        # Items fetched before de-duplication: a duplicate is not a lost page.
        got="$(wc -l < "$ENTRIES" | tr -d ' ')"
        [[ "$got" -ge "$API_TOTAL" ]] \
            || die "strict: fetched $got items but the API reports $API_TOTAL; refusing a partial digest"
    fi
fi

emit() {
    jq -n \
        --arg source "https://$PORTAL_HOST/changelog" \
        --arg fetched "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --slurpfile e "$FINAL" \
        '{source: $source, fetched_at: $fetched, count: ($e[0] | length), entries: $e[0]}'
}

if [[ -n "$OUT" ]]; then
    emit > "$OUT"
    log "wrote $(jq 'length' "$FINAL") entries to $OUT"
else
    emit
    log "wrote $(jq 'length' "$FINAL") entries to stdout"
fi
