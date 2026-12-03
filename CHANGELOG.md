# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## Unreleased

### Added

- `scripts/gridpane-changelog.sh`: the GridPane changelog half of the refresh
  loop. `check` (exit 3 on new entries), `refresh` (dated snapshot with entry
  text in the gitignored `out/gridpane-changelog-cache/`, count guard, publishes
  the committed digest only when the entry set changed), `new`, `affected` (each
  new entry mapped to the densest skill files for the topics its text matches,
  with the release date read from the entry), `show`, `status` and `prune`.
  Topics live in `skills/gridpane-tooling/references/changelog-topics.tsv`.
  Offline test: `tests/scripts/test_changelog_cli.sh` (run in CI).
- `scrape-changelog.sh --bodies DIR`: entry text, markup stripped, one file per
  entry, for keyword matching. The committed digest is unchanged.
- `scrape-changelog.sh --strict`: a failed page, or a full run that fetches fewer
  items than the API's `total`, is an error instead of a warning. The changelog
  CLI always uses it, so a lost page cannot pass the count guard just because the
  changelog grew.
- `gridpane-kb-weekly.sh` adds a "GridPane changelog" section to the weekly
  report, with its own baseline (`state/changelog-baseline.json`, seeded from the
  committed digest). It lists every new entry, with no cap, and a `show` command
  naming the weekly cache and snapshot. New entries alone send the report; a changelog failure is
  reported, never fatal, and keeps its baseline. `--no-changelog`,
  `--changelog-cli` and `--changelog-cache` options.
- `gridpane-kb-refresh` covers the changelog: §"The changelog" workflow,
  pipeline reference, gotchas (posted date is not release date; topic matches are
  hints) and trigger prompts.

- `kb-changes/`: one diff file per article per interval, linked from
  `KB-CHANGES.md`. A changed article gets the hunks that moved, a hash-only change
  says so, and a new article is a stub — no article body is ever committed. The
  weekly job captures the diffs into its gitignored `state/diffs/<date>/` so a
  snapshot prune cannot lose them, and `scripts/gridpane-kb-history.sh --check`
  now compares the whole tree. `scrape-docs.sh --no-pandoc` keeps the extraction
  byte-identical across machines.
- `KB-CHANGES.md` plus `scripts/gridpane-kb-history.sh`: the weekly report now
  appends one record per completed comparison to a gitignored ledger, and this
  renderer turns it into a committed, human-readable history grouped by year and
  month — every added, removed, body-changed and title-only article with the
  `file:line` that cites it. `--backfill` seeds from the retained snapshots,
  `--check` fails when the committed file is stale, `--json` prints the month
  aggregate.
- `scripts/gridpane-kb-weekly.sh`: a report-only weekly KB check — isolated cache, a
  comparison against the baseline the last delivered report acknowledged, a plain-text
  review report (cited `file:line`, uncited articles, the body-hash caveat), and delivery
  through the configured `send-email` transport. No recipient option, no tracked-file
  writes, no automatic skill edits.
- `scripts/install-kb-weekly-timer.sh` with `templates/systemd/*.in`: install the check as
  a systemd user timer (Monday 08:00 UTC by default, `Persistent=true`), rendering the
  checkout path at install time so the tracked units carry nothing machine-specific.
- `scripts/gridpane-kb-docs.sh affected --prev-manifest FILE`: compare the newest snapshot
  with a stored baseline manifest instead of an earlier snapshot.
- `gridpane-citation-audit`: the citation soundness check as its own skill —
  dead or renamed links, cited slugs the manifest does not list, new articles
  nothing cites, and articles modified after the file that cites them — with
  `references/checks.md` carrying the four checks, the probe cost model, exit
  codes and the JSON shape. Trigger boundary with `gridpane-kb-refresh` is drawn
  on verbs: refresh owns scrape/index/diff, the audit owns audit/dead/uncited/stale.
- `scripts/gridpane-kb-docs.sh audit`: four offline checks over the committed
  manifest and `skills/**/*.md` (`unknown`, `uncited-new`, `stale`, `coverage`),
  `--probe` for redirects and 404s on the unknown URLs only (one request each,
  ten seconds apart), `--probe-file` for offline fixtures, `--ignore URL` for a
  deliberate exception, and `--json`. Fenced code blocks are skipped.
- `gridpane-kb-refresh`: the Knowledge Base refresh loop as its own skill — drift
  check, dated snapshot, `affected` to name the files a changed article touches,
  the edit, and the gate — with `references/pipeline.md` carrying the command
  table, exit codes, snapshot layout, change set and guards it depends on.
- `scripts/gridpane-kb-docs.sh affected`: joins a snapshot diff to the KB URLs
  the skills cite and prints `status`, `url` and `file:line` per citation, so a
  KB refresh names the files to edit instead of a manual grep. Read-only,
  offline; `--all`, `--skills DIR` and `--json`.
- `tests/scripts/test_kb_docs.sh`: 20 offline cases over fixture snapshots and a
  fixture skills tree, including the proof that `affected` and `audit` write
  nothing, that a fenced example is not a citation, and that `--probe-file`
  reports a redirect and a 404 without a network request.

### Changed

- Four KB citations re-pointed at their current URLs after the KB renamed the
  articles: the Cloudflare guide, the 6G WAF guide and the two Nginx page-caching
  guides, in ten references across six files, with the rename recorded in
  `sources.md` and a new 6G WAF row traced there.
- Two new KB articles on Ubuntu 26.04 are now cited: the Percona/MariaDB
  split and the same-engine rule in `gridpane-core/references/stack-overview.md`,
  and the per-family mydumper builds in `gridpane-gp-cli/references/backups.md`,
  with both URLs traced in `sources.md`.
- `gridpane-kb-refresh` records that the diff hash covers the rendered HTML, so
  image markup changes report as a body change; compare the extracted text
  before editing a citation.
- KB manifest refreshed to 389 articles (fetched 2026-11-06): 2 added, 9
  body-changed, 0 removed since 2026-10-21. The two cited articles differ only in
  image markup, so no reference file needed editing.
- The KB refresh trigger moved out of `gridpane-tooling`, which goes back to
  server tooling only; `gridpane-tooling/references/docs.md` keeps the CLI
  contract and points at the new skill for the procedure. `AGENTS.md`
  §"Refreshing KB facts" routes the same way.
- `refresh` is labelled `[WRITE]` in `gridpane-tooling` and `AGENTS.md`: it
  republishes the tracked `references/docs-manifest.json`. The label was `[READ]`
  in both places.

### Fixed

- `gridpane-kb-docs.sh extract --snapshot SNAPSHOT` now works: the scraper's
  "live run" guard no longer rejects `--snapshot` when the run is an extraction,
  which is a read. A snapshot is named against the cache (`--snapshot 2026-10-21-3`),
  so an older article can be compared with a current one.

## v0.6.0 - 2026-11-06

### Added

- Database engine coverage across the stack: `gridpane-core/references/stack-overview.md`
  records the engine and version each OS stack runs, and
  `gridpane-server-diagnostics/references/mysql.md` adds an engine/version check
  and a read-only `information_schema` probe for vector columns.
- `gridpane-gp-cli/references/backups.md`: the two mydumper/myloader generations,
  the `.gp-dump-version` manifest and the `/root/mydumper.timeout` and
  `/root/myloader.timeout` limits.
- `gridpane-incident-triage`: routes a refused clone or restore, including the
  `Clone Refused -- …` and `Restore Issue` notifications.
- `gridpane-gp-cli/references/command-reference.md`: a `gp stack nginx` section
  covering the `worker`, `server-name`, `limits`, `open-file-cache`, `fastcgi`,
  `proxy`, `redis` and `geoip` groups, including the per-site `-site-cache-valid`
  TTL flags with their directives, files and defaults.
- `gridpane-wordpress/references/caching.md`: how to change a site's page-cache
  TTL without re-enabling the cache.

### Fixed

- `.github/workflows/claude-packaging.yml`: the release job now requests
  `contents: write`, so a `v*` tag run can create the GitHub Release and attach
  the archives. The workflow-level default stays read-only.

## v0.5.0 - 2026-11-05

### Added

- claude.ai packaging: `.claude-plugin/marketplace.json` and
  `.claude-plugin/plugin.json` publish one `gridpane` plugin that exposes all
  nine skills, so users can add the repository as a marketplace in claude.ai or
  with `/plugin marketplace add managingwp/gridpane-ai-skills` in Claude Code.
- `scripts/build-zips.sh` builds `dist/<skill-name>.zip` for each skill and
  `dist/gridpane-skills-all.zip`. Standalone archives bundle the core and sibling
  references they cite, rewrite only the staged copies, exclude tests/evals and
  editor noise, and fail on a name/folder mismatch or an oversized archive.
- `.github/workflows/claude-packaging.yml` runs lint, ShellCheck, every script
  test, and the archive build on pull requests, and attaches the archives to the
  GitHub Release on a `v*` tag.
- `scripts/git-squash-release.sh` and `tests/scripts/test_git_squash_release.sh`,
  vendored from the canonical release helper. A release now updates `VERSION`,
  both Claude manifests, and promotes `CHANGELOG.md`'s `## Unreleased` section.
- `scripts/lint-skills.sh` now enforces the claude.ai rules: name grammar and
  folder match, a 1-200 character description, no absolute package links or
  workstation paths, and equal `VERSION`, plugin, and marketplace versions.

### Changed

- `skills/_template` moved to `templates/skill/`, outside the `skills/`
  discovery root. `scripts/install.sh` enumerates `skills/gridpane-*`, and the
  obsolete `metadata.internal` lint rule is gone.
- All nine skill descriptions shortened to 200 characters or fewer for claude.ai
  upload compatibility. Skill bodies, commands, and behaviour are unchanged.
- `README.md` documents both claude.ai install routes, the chat sandbox
  limitation, the new repository layout, and Python 3 as a packaging requirement.
- `dist/` is gitignored; archives are release artifacts, not tracked files.

## v0.4.2 - 2026-11-04

### Added

- `gridpane-gp-cli`: how to tell a backup is queued or running, from the
  task-spooler socket `/tmp/ts-socket-backups.$(id -u)`: the header-only listing
  that means the wrong socket, `-L` as a label rather than a selector, the
  `gp backup` process title in `ps`, socket discovery from
  `/proc/{pid}/environ`, and the hung-versus-busy checks before `tsp -k`.
- `VERSION` file at the repository root, seeded with the release version
  (`0.4.1` when it was added), so the release gate and `git-squash-release.sh`
  have a writable version source alongside the tag. The release helper is still
  the only thing that writes it.

## v0.4.1 - 2026-10-28

### Fixed

- `gridpane-api`: corrected the `/domain` list contract after a live probe on
  2026-10-28. The domain array is at `data.domains` (`data` also carries
  `constants`, and `meta` is a top-level sibling of `data`), while `/site` and
  `/system-user` stay flat, so the documented unwrap is
  `(.data.domains // .data // [])` and `.data.domains?` when one expression
  serves both. Added the `.type` trap — observed values are `primary` and
  `alias` only, staging and canary domains report `primary`, and the URL prefix
  `^(staging|canary)\.` is the only discriminator; bulk staging discovery from
  one `/domain?per_page=500` request (149 staging domains, 149 site ids absent
  from `/site`); the 422 semantics for staging site ids and the null staging
  fields on hydrated parents; and the observed 429 body and pagination
  metadata. `gridpane-core` records the probe as evidence and points at the API
  contract, and `gridpane-wordpress` cross-links bulk staging discovery.

## v0.4.0 - 2026-10-25

### Added

- `gridpane-gp-cli`: missing-backup discovery after accidental deletion and
  recreation, based on anonymized maintainer-supplied evidence: distinguish
  initialization from completion, read historical disabled-state checks with
  context, select storage-specific snapshot IDs, inspect alternate buckets, and
  bound empty-list conclusions. Includes safe preference summaries, local
  cache/keyring safeguards for Duplicacy listing, incident routing and trigger
  prompts; restore execution remains in the separate backup/restore plan.
- `gridpane-gp-cli`: documented the backup entry points the KB omits, traced to
  `lib/gpbup.sh` in the script snapshot — `gpbup {site} -run-single-site
  {storage}` (the `/etc/cron.d/backup-*` path: queues `-single-site` in the
  task-spooler `backups` socket and returns), `-single-site` as its executor, and
  the `local` arm's conditions: `Local-Backups:ON`, the per-site lock, the
  `backup-max-disk-usage` threshold, the `gp-automated` revision tag, and no
  prune. `sources.md` now traces `gpbup`, `gpbup2` and `lib/gpbup.sh`.
- `gridpane-gp-cli`: added `gpbup {site} -local-bup-on` / `-local-bup-off` (the
  toggle also writes the local schedule cron and syncs the panel) and the
  observable signature of a skipped local run: about a second, exit 0, and
  `active.backups.monitoring.log` stopping at `Local backups are NOT enabled`
  with no `Done!` line.
- `gridpane-gp-cli`: added the stuck-backup-spinner runbook — only the manual
  paths post `/backups/backup`, so a scheduled-form run never re-enables the
  panel and a manual `-local-single-site` is the fix; the two per-site lock files
  and what a refusal looks like; the single shared task-spooler slot with its
  20-minute wait and one-hour stuck thresholds; and the trap that
  `-set-backup-schedule` writes a cron for a storage whose toggle is off, so a
  local cron can exist with `Local-Backups:OFF`.
- `gridpane-gp-cli`: added the callback-only unlock — `gp -function-run
  'gpbup::callback::manual_backup_status 1 {site} local'` posts
  `/backups/backup` with `status=failed` and re-enables the panel without taking
  a backup, plus the raw `gp callback /backups/backup …` form and its server-key
  warning; recorded what a completed manual local run looks like; and noted that
  the panel's local button arrives as a scheduled-form run, so it needs the local
  toggle `ON` while CLI one-offs do not.
- `scripts/gridpane-kb-docs.sh`: one command to scrape and manage the KB cache.
  `status` reports how many articles are ingested (the committed manifest),
  cached (the newest snapshot) and extracted, plus the drift between them, the
  newest article and the snapshot list — without touching the network, and with
  `--json` and an optional one-request `--remote` check; `check` answers "did
  anything change?" in one request (exit 3 when it did); `refresh` probes,
  indexes a new dated snapshot, diffs it against the previous one, and publishes
  `references/docs-manifest.json` only when its content changed. `list` browses
  the cached articles, `search` queries the live KB, `diff` compares snapshots,
  `extract` converts a body to text or markdown, and `prune` removes old
  snapshots (dry run unless `--yes`).
- `gridpane-tooling/scripts/scrape-docs.sh --search`: one-request KB lookup
  against the WordPress REST feed (`--json` for the raw array); a query refuses
  `--out`/`--offline` and reports `no matches` without failing.
- `scrape-docs.sh --slug/--all --format text|markdown`: convert a cached KB body
  to text in the gitignored cache, with pandoc when available and a built-in
  awk/sed converter otherwise (no inline CSS, entities decoded once).

### Changed

- `gridpane-gp-cli`: backup behaviour moved out of the command table into
  `references/backups.md` (entry points and tags, toggles and schedules, disk
  threshold, both lock files, the shared task-spooler queue, the completion
  callback, the one-off local recipe, and the log files); `command-reference.md`
  keeps the labelled table and links to it. `gridpane-incident-triage` routes
  backup failures and the spinning-button symptom there, `tests/safety-review.md`
  inventories the backup-state writes, and `OPEN-QUESTIONS.md` records the
  unverified parts plus a proposal for restore coverage.
- Install path: the repository is a `npx skills` package. `npx skills add
  managingwp/gridpane-ai-skills` installs the nine production skills into an
  agent (Claude Code, Codex, OpenCode, …), with `update`/`remove`/`list` handled
  by the CLI; the README leads with it and keeps `scripts/install.sh` as the
  offline fallback.
- `skills/_template`: the scaffold now carries `metadata.internal: true`, so the
  CLI no longer offers it as an installable `gridpane-example` skill.
  `scripts/lint-skills.sh` requires the marker on `_`-prefixed folders and
  rejects it on real skills; `scripts/install.sh` reports the number it actually
  installed.
- `gridpane-tooling/scripts/scrape-docs.sh` + `references/docs-manifest.json`:
  index the KB from the public WordPress REST feed for the `kb` post type — four
  requests for 387 posts, `X-WP-Total` cross-checked — instead of 387 page
  fetches. Adds `--source api|sitemap`, `--since` (`modified_after` incremental
  refresh), category names from `kbcategories`, and a
  `{source, fetched_at, count, entries}` manifest envelope with per-entry
  `modified`/`categories`/`source`.
- `scrape-docs.sh` dates: the manifest `modified` is now UTC (`modified_gmt`)
  with a new `published` from `date_gmt` and `schema: 2`, because the REST
  `modified` field is site-local (UTC-4). Adds `--probe` (one request returns

  the newest `modified_gmt`; the site sends no `Last-Modified`/`ETag`) and
  `--since-last`; search prints UTC dates too.
- `scrape-docs.sh` snapshots and guards: every live run writes
  `out/gridpane-docs-cache/<YYYY-MM-DD>[-N]/` and points `latest` at it, never
  overwriting an existing snapshot. The request delay defaults to 10 s and is a
  floor for live runs (`--allow-fast` for fixtures only). Aborts on a >10% entry
  count drop (`--force`), an `X-WP-Total` mismatch (`--partial`), a non-array or
  >8 MB response, or a concurrent run (`flock`). `--diff` reports
  added/removed/changed/title-only between two snapshots.
- `AGENTS.md` and `gridpane-tooling/references/docs.md`: add the "Refreshing KB
  facts" workflow, the snapshot/guard reference and the five-surface date model
  (which value is UTC and which is site-local).
- `gridpane-tooling/references/docs.md` and
  `gridpane-core/references/sources.md`: document the REST endpoints, the
  manifest schema, search and extraction, and the measured request/payload
  numbers; record the KB text-snapshot policy question in `OPEN-QUESTIONS.md`.

### Removed

- `PLAN.md`: the build plan is complete (58 of 58 items, v0.3.0 tagged), so it is
  retired rather than left as a stale roadmap. Ongoing work is tracked in the
  external PGFs under `plans/`; `AGENTS.md` now describes that workflow, and the
  deliberate scope boundaries it carried are recorded in the
  `20261021-scope-boundaries` plan.

## v0.3.0 - 2026-10-20

### Changed

- Resolve the snapshot-verifiable items in `OPEN-QUESTIONS.md`: the Nginx
  PHP-context include (`/etc/nginx/extra.d/*-php-context.conf`), the `/tmp`
  fstab line, the MySQL slow-log path (`/var/log/mysql/slow.log`), the split
  Redis config paths, `gpupdate` as [WRITE], the ModSecurity paranoia default,
  and `/root/gridenv` `chattr +i`.
- `gridpane-tooling/references/gp-command-reference.md`: add the dispatcher's
  `gp site` flag set, grouped, and reconcile the KB reference's 117 flags against
  the dispatcher (all present).
- `gridpane-security/references/cloudflare.md`: document the verified real-IP
  chain (`gridpane-realip.conf` → `*cloudflare-realip.conf`, `CF-Connecting-IP`,
  ranges staged at `/opt/gridpane/cf_*.ip`).
- `gridpane-tooling/scripts/scrape-changelog.sh` +
  `references/changelog-manifest.json`: capture the GridPane changelog from its
  public Upvoty JSON API (curl + jq, no browser), with an offline test; the
  changelog is no longer deferred.
- `gridpane-api`: verify the endpoint catalogue and server summary fields from
  the Postman collection, default `gp-inventory.sh` to `/server?summary=true`
  and `/site`, and add a `servers.csv` export; update the fixtures and tests.
- `gridpane-core/references/site-env.md`: resolve the `cache-type` values from
  the deployed scripts — `redis`/`fastcgi`/`off` for Nginx and
  `redis-page`/`page-only`/`redis-only`/`off` for OpenLiteSpeed — and note them
  in `gridpane-wordpress/references/caching.md`.
- License confirmed as MIT (README wording updated); full OpenLiteSpeed parity
  accepted as in scope and tracked in the follow-up PGF `20261019-ols-parity`.
- `gridpane-core/references/ols.md`: the OpenLiteSpeed model — config tree,
  `gpols` commands, logs, LSCache, security and PHP (LSAPI) — with 10 KB sources
  recorded and the open items noted in `OPEN-QUESTIONS.md`.
- `gridpane-core`: treat OLS as a first-class stack — expanded `paths.md` (config
  tree, per-site vhost/rewrites, logs), `stack-overview.md` (LSAPI, LSCache,
  `lshttpd`) and `gp-conventions.md` (`gpols` read/write split and scope).
- `gridpane-nginx-config`: add the OLS configuration workflow and snippets —
  per-site `ols/headers.conf`, `ols/rewrites.conf`, and IP allow/deny files,
  with `gpols test`/`gpols site`/`gpols httpd` and rollbacks — and list the
  Nginx features with no OLS equivalent.
- `gridpane-wordpress/references/caching.md`: add the OLS/LSCache branch —
  `X-LiteSpeed-Cache`/`X-LiteSpeed-Cache-Control` verification, the
  `ols-page-cache`/`ols-redis-cache`/`cache-type` env keys, `wp litespeed-purge`
  purging, and OLS-specific failure causes.
- `gridpane-security`: add the OLS security branches — 7G on OLS (error page,
  `7g.log`, `ols/7g-*.conf` allow/deny, `gpols site`), ModSec paths on OLS,
  OLS logs for Fail2ban investigations, and the OLS Cloudflare real-IP path
  (`cf_ols.ip` → `allow ALL, <ranges>T`).
- `gridpane-server-diagnostics`: OLS-aware diagnostics — `lshttpd` checks, OLS
  log one-liners, a note that OLS uses LSAPI (no PHP-FPM pools), and
  `gp-healthcheck.sh` now reads OLS per-site access logs for 5xx counts.
- `gridpane-tooling`: add the OLS tooling paths (`gpols`/`ols`,
  `/usr/local/lsws/conf`, OLS logs) to the server layout and architecture.
- OLS parity wire-up: add OLS prompts to the trigger evals, and update the README
  skill table and PLAN milestone to reflect full OpenLiteSpeed coverage.

## v0.2.0 - 2026-10-16

### Added

- `gridpane-tooling`: the developer view of GridPane servers.
  `references/server-layout.md` maps the deployed tooling (`/usr/local/bin/gp`,
  `gp<cmd>` wrappers, `lib/`, `monit-scripts/`, `gridpane.ver`), `/etc/monit`,
  GridPane state and credentials (`/opt/gridpane`, `/root/gridcreds`,
  `/root/gridenv`), config and log locations, schedules, and the paths an update
  overwrites. Sourced from a maintainer-supplied snapshot of the deployed scripts
  (`tmp/gpcli`).
- `gridpane-tooling/references/gp-architecture.md` and
  `references/gp-command-reference.md`: the `gp` dispatcher/wrapper/`lib` model,
  versioning and update flow, monit integration, and the complete top-level
  command tree (including internal commands such as `audit`, `conf` and
  `function-run`) mapped to the functions they call.
- `gridpane-tooling/references/developing-tools.md`: where custom tooling may
  live, config I/O via the env files, logging and redaction, callbacks and
  notifications, the monit → `gpmonitor` → Slack worked example, and the
  testing/deploy conventions.
- `gridpane-tooling/scripts/scrape-docs.sh` and
  `references/docs-manifest.json`: a read-only KB indexer (sitemap → manifest of
  url/title/lastmod/fetched_at/sha256, optional Markdown via pandoc) plus
  `references/docs.md` documenting the pipeline and the deferred Upvoty-backed
  changelog. Offline test in `tests/scripts/test_scrape_docs.sh`, wired into CI.
- `tests/triggers/gridpane-tooling.yaml` (8 should / 5 should-not) and a README
  skill-table row for `gridpane-tooling`; `gridpane-core` and `gridpane-gp-cli`
  cross-link the new references.

- `gridpane-core/references/gridenv.md`: the `/root/gridenv` server-state files
  (active-sites, promethean, nginx, php{VERSION}, mysql, redis*, monit, backups,
  sys-upgrades, ACME), with a key reference, secret-key list and safe read
  patterns. Sourced from a maintainer-supplied server capture (redacted) plus KB
  pages.
- `gridpane-core/references/site-env.md`: the per-site
  `/var/www/{site.url}/logs/{site.url}.env` state file — the recorded page-cache
  method (`cache-type`), Redis object cache, PHP/pool, WAF and cron keys, and the
  secret keys to redact. Sourced from a maintainer-supplied site `logs/` capture
  (secrets redacted) plus the WP-Cron KB page.
- `gridpane-server-diagnostics/scripts/gp-healthcheck.sh` now reports the GridPane
  environment (server version/build, active-site count, Redis page/object cache
  configured), checks `redis-page`/`redis-object` service states, and with
  `--site` reports the site's recorded page-cache method (`cache-type`) and
  object-cache state from its per-site env (falling back to its Nginx config).

### Changed

- `scripts/lint-skills.sh` excludes the generated `docs-manifest.json` from the
  prose domain/secret/IP scans (it is machine-generated metadata whose page
  titles mention third-party domains).
- `gridpane-wordpress/references/caching.md`: document both page-cache header
  families — `X-Grid-SRCache-Fetch`/`X-Grid-SRCache-TTL`/`x-grid-srcache-skip`
  for Redis page caching and `X-Grid-Cache`/`X-Grid-Cache-TTL`/`x-grid-cache-skip`
  for FastCGI — and warn that a missing `X-Grid-Cache` does not mean a site is
  uncached. Add server-side cross-checks: the per-site Nginx cache config
  filenames and directives, the per-site `logs/{site.url}.env` state file, the
  per-site skip includes, and the server-wide `/root/gridenv/nginx.env` cache
  keys, so header and config can be confirmed against each other.
- `gridpane-core/references/gridenv.md`: correct the single-vs-split Redis rule.
  On a real capture `redis.env`, `redis-page.env` and `redis-object.env` all
  coexisted (and `redis-server:true` alongside `redis-page:true` /
  `redis-object:true`), so use the `promethean.env` flags and `monit.env` service
  prefixes, not `redis.env` presence. Add a worked cache example from the
  capture.
- `gridpane-core/references/paths.md`: add the `/root/gridenv` state files, the
  per-site Nginx cache config files, and the per-site `logs/{site.url}.env`.
- Phase 6 evaluation: trigger evals for `gridpane-core`, the five scenario
  walkthroughs in `tests/scenarios/` and `tests/safety-review.md`.
- Broader trigger evals and a `gridpane-core` trigger file.

## v0.1.0 - 2026-10-07

First release. Eight Agent Skills for operating GridPane-managed WordPress
servers, plus packaging and lint tooling.

### Added

- `gridpane-core`: orientation skill. Server stack layout, verified filesystem
  paths (`references/paths.md`), `gp` command conventions
  (`references/gp-conventions.md`), the full safety protocol and confirmation
  template (`references/safety.md`), a request-flow overview
  (`references/stack-overview.md`) and the source log
  (`references/sources.md`).
- `gridpane-server-diagnostics`: read-only server diagnosis with references for
  PHP-FPM (`max_children`, slow log), MySQL/MariaDB (processlist, table locks,
  slow log, connections), and logs (one-liners for top IPs, 5xx and bots), plus
  `scripts/gp-healthcheck.sh` (read-only; `--json`, `--site`).
- `gridpane-incident-triage`: symptom-based decision tree (down/timeout, 502/503/
  504, 500/white screen, slow, high load, disk full, SSL, redirect loop, DB
  connection) with handoffs, and `references/rca-template.md`.
- `gridpane-gp-cli`: `references/command-reference.md` with the verified `gp`
  command set, each labelled [READ]/[WRITE]/[DESTRUCTIVE], plus scope gotchas.
- `gridpane-nginx-config`: supported Nginx include locations and a
  backup-validate-reload workflow, with `references/snippets.md` (block xmlrpc,
  rate-limit wp-login, headers, redirects, allow/deny, cache exclusions) and OLS
  notes.
- `gridpane-wordpress`: WP-CLI as the correct system user, `references/caching.md`
  (FastCGI vs Redis page cache vs object cache, `X-Grid-Cache` headers, purge,
  "cache isn't working" causes), GP-Cron, staging, migrations and WP_DEBUG.
- `gridpane-security`: `references/waf.md` (6G/7G/ModSecurity enable, logs,
  whitelisting), `references/fail2ban.md`, `references/cloudflare.md` and
  `references/compromise-first-response.md`.
- `gridpane-api`: `references/endpoints.md`, `scripts/gp-api.sh` (token from
  `GRIDPANE_API_TOKEN`, `--yes` for mutating calls, 429 back-off) and
  `scripts/gp-inventory.sh`.
- Packaging: `scripts/install.sh` (copy/symlink, always installs
  `gridpane-core`, idempotent) and `scripts/lint-skills.sh` (frontmatter, command
  labels, relative links, secrets, IPs, domains), plus a GitHub Actions workflow.
- Tests: `tests/triggers/*.yaml` for every skill and a fixture-based
  `tests/scripts/test_gp_api.sh` that never calls the live API.

### Changed

- Phase 0 scaffold, `LICENSE` (MIT, pending maintainer confirmation),
  `.editorconfig`, `.gitignore`, `OPEN-QUESTIONS.md` and a `skills/_template`.

### Known gaps

- Some GridPane specifics remain unverified and are listed in
  `OPEN-QUESTIONS.md` (notably the API servers/sites endpoints and a few
  config filenames). They are marked as unverified in the relevant references.
