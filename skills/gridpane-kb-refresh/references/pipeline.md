# Pipeline reference

The facts the refresh loop depends on: commands, exit codes, what a snapshot is,
what counts as a change, and what the guards refuse. The deeper internals — REST
endpoints, manifest schema, category mapping, the date model — live in
`skills/gridpane-tooling/references/docs.md`; this file restates only what the loop
needs, so the skill stands alone when it is installed without its sibling.

## Commands

`scripts/gridpane-kb-docs.sh` is the entry point. It wraps
`skills/gridpane-tooling/scripts/scrape-docs.sh`, which does the fetching, diffing
and extraction; no URL or snapshot logic is duplicated in the wrapper.

| Command | Network | What it does |
|---|---|---|
| `status` | no (`--remote`: one request) | Ingested, cached, extracted and drift counts, the newest article, the snapshot list |
| `check` | one request | Exit `0` unchanged, `3` changed; built for automation |
| `refresh` | probe + up to six requests when it indexes | Probe, index a dated snapshot, diff it, publish the manifest |
| `affected [PREV]` | no | The `file:line` in `skills/` that cites each changed article |
| `list` | no | Articles in the newest snapshot (`--filter TEXT`, `--limit N`) |
| `search QUERY` | one request | Live KB lookup, relevance-ordered; never touches the cache |
| `diff [PREV]` | no | Added, removed, changed and title-only rows between two snapshots |
| `extract` | no | One article or all of them as text or Markdown (`--slug`, `--all`, `--format`) |
| `prune` | no | Remove old snapshots (`--keep N`); dry run unless `--yes` |

Flags that matter to the loop: `--json` (`status`, `check`, `refresh`, `list`,
`search`, `diff`, `affected`, `prune`), `--offline` (`refresh` rebuilds from the
newest snapshot), `--all` (`affected` also lists changed articles nothing cites),
`--skills DIR` (`affected` scans another tree, used by its test), `--force`
(`refresh` accepts a count drop; do not use it to get past a guard you have not
explained).

## Exit codes

| Code | Meaning |
|---|---|
| `0` | Done, or nothing to do |
| `3` | `check` only: the KB moved |
| `2` | Usage error |
| `1` | Failure: unreachable KB, a guard fired, no snapshots to read |

A bare invocation prints usage and exits `2`.

## Snapshots

`out/gridpane-docs-cache/<YYYY-MM-DD>[-N]/` — one directory per completed run,
suffixed `-N` when a day gets several. The cache is gitignored; it is history, not
an artefact.

Inside a snapshot:

| File | Contents |
|---|---|
| `manifest.json` | The run's index: `count`, `fetched_at`, and one entry per article (url, slug, title, `sha256`, `modified`, `published`, categories) |
| `api-page-N.json` | Raw REST pages (the `api` source) |
| `api-kbcategories-N.json` | Raw category terms, so entries carry names rather than ids |
| `<slug>.md` | Extracted article text, written only by `extract` |

Also in the cache root: `latest`, a pointer to the published snapshot, and
`last-run.json`, the cursor `--since-last` and the probe compare against.

A directory with no `manifest.json` is an aborted run. It is ignored by every
command that reads snapshots and is safe to delete.

## What counts as a change

The diff compares two snapshots entry by entry and reports four statuses:

| Status | Condition |
|---|---|
| `added` | In the new snapshot, not in the old |
| `removed` | In the old snapshot, not in the new |
| `changed` | Present in both, different `sha256` (the body differs) |
| `title` | Present in both, same body hash, different title |

A change to `modified` alone is **not** reported: a timestamp edit with identical
text is not worth re-reading an article for. That is why "the KB moved" and "an
article changed" are different questions, answered by `check` and `diff`.

`changed` means the `sha256` differs, and that hash is taken over the article's
rendered HTML. Image attributes, wrapper markup or an editor re-render change the
hash without changing a word — so `changed` is a candidate, not a verdict. The
committed diff under `kb-changes/` settles it: a file that says "no text change"
means the wording is identical, and a file with hunks is what you read before
editing a citation. The diff is over extracted text, so open the article when a
hunk is ambiguous.

## The counts

| Count | Means |
|---|---|
| `ingested` | Articles in the committed manifest — what the skills actually carry |
| `cached` | Articles in the newest completed snapshot |
| `extracted` | `.md` files in that snapshot |
| `drift` | Manifest versus snapshot: added, removed, changed, title-only |

`drift 0 0 0 0` after a `refresh` is the proof that the published manifest matches
the snapshot that was just indexed.

## Guards

- **Politeness.** Ten seconds between live requests by default. `refresh` is a few
  minutes by design; `--allow-fast` exists for fixtures only.
- **Count guard.** A drop against the previous snapshot aborts the run unless
  `--force`, so a truncated crawl cannot replace a good manifest.
- **Hard failure on disagreement.** The REST feed's `X-WP-Total` is compared with
  the entry count; a mismatch fails the run rather than publishing a partial index.
- **Publish only on change.** The manifest keeps an entry's `fetched_at` when its
  `sha256` and title are unchanged, so the committed file moves only where the KB
  actually moved.
- **`prune` is the only destructive command.** It skips the newest snapshot and the
  one `latest` points at, refuses `--keep 0`, and deletes nothing without `--yes`.

## `affected` output

Plain: one TSV row per citation, `status<TAB>url<TAB>file:line`, sorted by status
then URL; a summary goes to stderr (`1 changed, 0 cited, 0 references in 0 files
(prev..curr)`).

`--json`:

```json
{"prev":"2026-01-01","curr":"2026-01-02",
 "counts":{"changed":4,"cited":3,"references":4,"files":1},
 "rows":[{"status":"changed","url":"https://gridpane.com/kb/a","file":"skills/x/SKILL.md","line":1}]}
```

`counts.changed` is every article in the diff (all four statuses), `cited` the
distinct ones at least one skill references, `references` the number of
`file:line` rows, and `files` the distinct files. With `--all`, uncited articles
appear with `"file": null, "line": null` and a `-` in the plain output.

The scan covers `skills/**/*.md`, which is the whole citation set: `README.md` and
`AGENTS.md` link the KB home rather than an article, and `CHANGELOG.md` links no
KB page at all.

`affected` can only speak about articles in two snapshots. A citation that rotted
before the oldest snapshot — a renamed URL, a slug the manifest no longer lists —
is invisible here; `gridpane-citation-audit` checks the citation graph itself and
is the command for that question.

## The history ledger

The weekly report job (`scripts/gridpane-kb-weekly.sh`) appends one JSON record
per completed comparison to `out/gridpane-kb-weekly/state/history.jsonl` — its
own gitignored state, so a scheduled run still writes nothing tracked. Each
record carries the run date, snapshot and baseline, the result (`sent`,
`no-change`, `held`, `delivery-failed` or `backfilled`), per-status counts, and
one entry per article with its `file:line` citations.

`scripts/gridpane-kb-history.sh` renders that ledger into `KB-CHANGES.md`,
grouped by year and month and newest first. Records are deduplicated by
baseline, so the run that finally delivers an interval replaces an earlier held
attempt. `--backfill` diffs the retained snapshots and appends any interval the
ledger lacks; `--check` exits `3` when the committed file no longer matches;
`--json` prints the month aggregate.

| Command | Network | What it does |
|---|---|---|
| `gridpane-kb-history.sh` | no | Render the ledger to `KB-CHANGES.md` |
| `gridpane-kb-history.sh --backfill` | no | Add missing intervals from the snapshot caches, then render |
| `gridpane-kb-history.sh --check` | no | Exit `0` current, `3` stale; writes nothing |

## Changelog

`scripts/gridpane-changelog.sh` is the changelog entry point. It wraps
`skills/gridpane-tooling/scripts/scrape-changelog.sh`, which reads Upvoty's public
JSON API (no browser needed), and mirrors the KB wrapper's shape and exit codes:
`0` nothing new or done, `3` `check` found new entries, `2` usage error, `1`
failure.

| Command | Network | What it does |
|---|---|---|
| `status` | no | Baseline count and date, newest snapshot, entries pending against the baseline |
| `check` | one page | Exit `0` nothing new, `3` new entries (lists them; first page only, so "at least N") |
| `refresh` | every page, 1 s apart | Index a dated snapshot (digest + entry text), publish the tracked digest if the entry set changed (`--no-publish` to skip) |
| `new` | no | Entries in the snapshot the baseline lacks (`--json`) |
| `affected` | no | Each new entry, its matched topics, and the densest skill files per topic |
| `show ID` | no | One entry's text from the snapshot |
| `prune --keep N` | no | Remove old snapshots; dry run unless `--yes` |

**Baseline.** `--prev-manifest FILE` when given; otherwise the digest committed at
`HEAD`, so an uncommitted refresh still shows its new entries; otherwise the
working-tree digest. Commit the refreshed digest to move the baseline.

**Snapshots.** `out/gridpane-changelog-cache/<YYYY-MM-DD>/manifest.json` (the
digest) and `entries/<id>.txt` (entry text, markup stripped). Gitignored and
regenerable. Two guards protect the digest. The scraper runs with `--strict`, so a
page that fails to fetch, or a run that fetches fewer items than the API's reported
`total`, is an error rather than a smaller digest; this catches a lost page even
when the changelog has grown past the old count. The count guard then refuses a
refresh with fewer entries than the newest snapshot (or the baseline), in case the
API under-reports its own total.

**`affected` output.** TSV `entry_id<TAB>topic<TAB>file:line<TAB>hits`, one row per
topic and file, densest file first, at most `--top N` files per topic (default 3,
`0` for all). An entry whose text matched no topic prints one `unmapped` row with an
empty location. `--json` adds `title`, `tags`, `published_at`, `released` (the
release date read from the entry text) and `counts {entries, mapped, unmapped,
references, files}`. `skills/gridpane-core/references/sources.md` is never a
match: it lists every source, so it matches every topic.

**Topic map.** `skills/gridpane-tooling/references/changelog-topics.tsv`: one row
per topic, `topic<TAB>entry_regex<TAB>skill_regex` (case-insensitive ERE; `-`
reuses the entry pattern). An entry that should have matched and landed in
`unmapped` is fixed here, not by grepping by hand.

**Weekly.** `scripts/gridpane-kb-weekly.sh` runs `refresh --no-publish` and
`affected --json` into its own cache (`out/gridpane-kb-weekly/changelog-cache/`)
against its own baseline (`state/changelog-baseline.json`, seeded from the
committed digest), and adds a "GridPane changelog" section to the same email that
lists every new entry (no cap: the baseline moves past all of them) and a `show`
command naming the weekly cache and snapshot. New entries alone are enough to send
it. A changelog failure is reported in the
subject and body, never fatal to the KB half, and keeps the changelog baseline.
`--no-changelog` skips it.
