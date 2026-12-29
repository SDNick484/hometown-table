# Hometown Table

A private, phone-first Flask + SQLite app that answers "where tonight?" from the family's list of small,
independently owned restaurants in eight East Bay towns. Spec: `docs/superpowers/specs/2026-11-14-hometown-table-design.md`.
Plan: `docs/superpowers/plans/2026-11-14-hometown-table.md` (each task is one PR; the plan's task block is the contract
for names, signatures, routes and messages; where the plan and the spec disagree, the plan wins).

## Commands (the gate: run all of it before every commit)

```
python -m pytest -q
HOMETOWN_NO_SKIP=1 python -m pytest -q tests/ui tests/mcp   # needs Playwright + Chromium and requirements-mcp.txt
node --test tests/*.test.mjs
for f in static/js/*.js; do node --check "$f"; done
ruff check
shellcheck -s sh installer/*.sh installer/init-* ops/* deploy/*.sh deploy/*.initd
sh installer/build.sh && sh -n dist/setup-hometown.sh   # from Task 14 on
python3 app.py                                           # dev server on 127.0.0.1:8782 (LAN_EDIT=1 to sign in)
python3 manage.py --help                                 # host chores, one per commands/<name>.py
```

Tools: `pip install -r requirements-dev.txt`; Node 20 or newer; `shellcheck`. For `tests/ui/`:
`pip install playwright && python -m playwright install chromium`. For `tests/mcp/`: `pip install -r requirements-mcp.txt`.
Without them those tests skip locally; CI's `ui` and `mcp` jobs set `HOMETOWN_NO_SKIP=1`, which turns a skip into a
failure. `tests/test_hygiene.py` walks `git ls-files`, so `git add` new files before running it.

CI (`.github/workflows/ci.yml`) runs `pytest` (3.12 and 3.x), `alpine` (Alpine's `py3-*` packages), `lint`,
`shellcheck` (and the installer build), `release` (`deploy/rehearse.sh`: a real ha-deploy adopt, deploy and rollback),
`ui` and `mcp`. Every step uses globs; a glob with no files yet is a no-op that says so. No task needs to edit the
workflow. The host's registry names the `release` check, so don't rename that job.

## Rules that must keep holding

- Python 3.12. Runtime dependencies are only Alpine packages `py3-flask py3-gunicorn py3-jwt py3-cryptography`, plus
  `tzdata` (ZoneInfo needs it; a bare Alpine has none) and `sqlite` (the backup's `sqlite3`). Everything else is the
  standard library. App modules never import `mcp`, `uvicorn` or anything from the MCP venv.
- No frontend framework, bundler or npm step: native ES modules in `static/js/`, `static/js/package.json` =
  `{"type": "module"}`.
- No network in any test. Google and OSM go through `common.http_json`, which tests replace with `fake_http`; the
  test setup fails any other socket connect outside loopback.
- No personal data in the repo: invented people (Alex, Sam, Jordan, Riley, Casey), invented restaurants
  ("Casa Ejemplo", "Pho Example", "Chain Burger Example"), `example.com` hosts, RFC 5737 addresses, coordinates inside
  the town boxes. Never commit real visits, ratings, lists, names, emails, addresses, the Google key, `CF_AUD`, the team
  domain, the bearer keys, `deploy/deploy.env`, `.env`, `data/` or `tests/hygiene_denylist.txt`.
- Every route except `/healthz` needs a verified editor (`access.py`); routes still carry `@editor_required`. Every
  mutation (non-GET under `/api/`) needs `X-Hometown: 1`, a JSON object body, and a same-host `Origin` (bearer-key
  requests are exempt from Origin): otherwise 400, or 403 for a foreign Origin. A read key on a non-GET is 403
  `{"error": "The read key can only read."}`.
- Bodies via `common.json_body()`, strings via `common.text(data, key, max_len)`; over-length text is 400, never cut.
  Errors are `raise ApiError(status, message, **extra)` -> `{"error": message, **extra}`.
- Everything typed goes through `esc()` before `innerHTML`; `tests/test_frontend.py` scans every module. Markup
  interpolations are one `esc(...)` or `render*(...)` call. No `confirm(`/`alert(`, no inline handlers, styles or
  scripts, no `document.title`.
- CSP `default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'`,
  `X-Robots-Tag: noindex, nofollow`, `Referrer-Policy: no-referrer` on everything; `Cache-Control: no-store` on `/api/`.
  `<title>` and the manifest use `APP_NAME` (default `Hometown Table`).
- Schema changes only through idempotent `db.migrate()` with `SCHEMA_VERSION`. Task 1 created the whole v1 schema and
  every setting; no other task changes `db.py`, `settings.py` or `.env.example`. A task that finds it needs a schema
  or settings change stops and asks the owner.
- Timestamps are integer epoch seconds (`common.now()`); dates are `YYYY-MM-DD` in America/Los_Angeles
  (`common.today()`); months are `common.month_key()`. Call them through the module (`common.now()`), never
  `from common import now`, so the `clock` fixture reaches them. The same goes for `common.http_json`.
- Commits: Conventional Commits, one logical change each, author `SDNick484 <SDNick484@users.noreply.github.com>`.
  Docs use OpenRC commands and say `vim`.
- Ports: app 8782 (`HOMETOWN_PORT`), MCP 8783 (`MCP_HTTP_PORT`).

## Layout

```
app.py              Flask object, hooks (sign-in, mutation guard, security headers), error handlers, the shell
                    routes (/, /manifest.json, /sw.js, /robots.txt, /healthz), db(), INIT_HOOKS, init_db(),
                    register_routes() (every routes/ module's bp, sorted by name)
settings.py         every setting, read once at import (ENV_KEYS lists the environment keys); Town, parse_towns
db.py               V1 schema, SCHEMA_VERSION (PRAGMA user_version), connect(), transaction(), migrate()
common.py           ApiError, UpstreamError, json_body, text, int_arg, fold, names_match, km_between, now, today,
                    month_key, town_for, http_json (the only outbound HTTP)
access.py           Identity, identity(), require(), editor_required, who(), me_email(), me_person_id()
health.py           problems(con) and deployed_commit() for /healthz
manage.py           `python3 manage.py <command>`: runs commands/<name>.py
routes/             one module per feature with `bp`; ping.py (GET/POST /api/ping)
commands/           one module per host chore: NAME, HELP, add_arguments(p), run(args) -> int
static/             index.html (GET / fills __APP_NAME__), style.css (Graphite Red), fonts/ (Archivo + OFL),
                    manifest.json, icon.svg, sw.js (served at /sw.js), robots.txt
static/js/          core.js (esc, fmtDate, ago, stars, townLabel, todayLA, renderError, toast), api.js (get, send),
                    router.js (register, start), main.js (entry), screens.js (one import block per screen task)
tests/              conftest.py (fixtures and factories), test_<module>.py, test_frontend.py, test_hygiene.py,
                    test_slots.py (shared-file shape), frontend.test.mjs, plugins/ (per-task pytest plugins),
                    fixtures/<service>/ (hand-written JSON), ui/ (Playwright), mcp/ (Task 13)
.github/workflows/  ci.yml
installer/          setup-head.sh + build.sh (the one-file installer), init-hometown-mcp
ops/                the cron jobs the installer copies to /etc/periodic
deploy/             app.toml (ha-deploy's manifest), build.sh (the one list of what ships, both install paths),
                    hometown.initd (the app's init script, both install paths), rehearse.sh (CI's `release` job),
                    deploy.env.example (deploy.env is git-ignored)
```

## How to add to it (Task 1 conventions)

- **A route module**: `routes/<name>.py` with `bp = Blueprint("<name>", __name__)`; every view `@editor_required`;
  use `from app import db` for the request's connection (defined before routes are imported). Something to run at
  start: `import app; app.INIT_HOOKS.append(fn)` where `fn(con)` is idempotent and writes inside `db.transaction`
  (two gunicorn workers run it at once).
- **A command**: `commands/<name>.py` with `NAME`, `HELP`, `add_arguments(p)`, `run(args) -> int`. It opens the
  database itself: `con = db.connect(settings.DB_PATH); db.migrate(con)`.
- **A screen**: `static/js/<screen>.js` calls `register(pattern, {label, nav, render})` from `router.js` at import;
  add `import "./<screen>.js";` in your own block of `screens.js`. `nav` orders the header links: Tonight 10,
  Inbox 20, Lists 30, Past places 40, Settings 50; omit it for screens reached by links. `render(ctx)` gets
  `{view, params, query, path, alive, rerender}`; check `ctx.alive()` after every `await`.
- **Access in code**: `access.who()` for `added_by`/`by` (the email, `lan`, or `mcp`); `access.me_person_id(con)` for
  "me" (the Access email, or `X-Hometown-As` sent with a valid key from loopback and listed in `ADMIN_EMAILS`).
- **Tests**: fixtures `con`, `client` (anonymous), `editor` (alex@example.com, mutation headers set), `editor2`
  (sam@example.com), `keyed(kind, as_email=None)` (bearer key from 127.0.0.1, no `X-Hometown` header), `clock`
  (`set(local_iso)`, `set_utc(utc_iso)`, `advance(s)`), `jwt_for(email, **claims)`, `fake_http`
  (`on(substring_or_predicate, dict | "service/file.json" | exception | callable | [one per call])`, `.calls`; the
  newest matching rule answers; an unmatched call fails the test). Import factories from conftest:
  `from conftest import mk_place, mk_person, mk_tag, mk_visit, mk_candidate, mk_list, fixture_json`.
  `tests/conftest.py` is never edited after Task 1: a task's fixtures and helpers go in `tests/plugins/<task>.py`
  (loaded as a plugin; import helpers with `from plugins.<task> import ...`). Recorded responses go in
  `tests/fixtures/<service>/`, hand-written in the real response shapes.
- **tests/mcp/** is deliberately not a package: a `tests/mcp/__init__.py` would make `import mcp` find the test
  directory instead of the MCP library. Test file names there must not repeat a name used elsewhere under `tests/`.
  `pytest tests/mcp` with no test files in it exits 0 and says so (see `pytest_sessionfinish` in conftest).
- **Schema notes**: the plan's columns plus `place.want_since` (epoch seconds when want_to_try was last turned on:
  "want" mode is oldest starred first; set it with want_to_try, clear it when the star goes) and
  `place.closure_dismissed` (the Google status an editor dismissed; the scan doesn't flag that status again, and
  `OPERATIONAL` clears it). `meta.created_at` is when the database was made (health's grace period); `meta.baseline_at`
  is Task 9's. `place_event.by` and `visit.added_by` hold `access.who()`. Visits keep places: `visit.place_id` has no
  cascade, so a place with visits can't be deleted; a place's events, tags and list entries go with it.
- **Shared files**: `CLAUDE.md` (Status, Modules), `README.md` and `static/js/screens.js` hold one slot per task. Edit
  only the inside of your own slot (your Status item's `planned` -> `done`; your Modules heading's `Not built yet.`
  line; your README heading's `_Lands with Task N._` line; your screens.js block's `// (not built yet)` line). Never
  edit a heading or marker line, another slot, or the end of a file. `tests/test_slots.py` checks the shape.

## Status

- Task 1 (Scaffold, schema, access, gate and shared files): done

- Task 2 (Places, ownership, standing and Past places): done

- Task 3 (People, tags, export and Settings): done

- Task 4 (Visits and ratings): done

- Task 5 (Opening-hours parser): done

- Task 6 (The decider, "Tonight"): done

- Task 7 (Google Places client and the monthly cap): done

- Task 8 (OpenStreetMap client): done

- Task 9 (The weekly scan): done

- Task 10 (Inbox, flags and Add place): done

- Task 11 (Curated lists): done

- Task 12 (Import from Where to Eat): done

- Task 13 (MCP server, stdio and remote): done

- Task 14 (Installer, services, backups and health checks): done

- Task 15 (Visit sync): done

## Modules

### Task 2: Places, ownership, standing and Past places
- `places.py` (route-free, takes a `Connection`): `create`, `get`, `update`, `set_ownership`, `set_standing`, `delete`,
  `search`, `past`, `set_tags`, `set_want_to_try`; the plan's signatures. `routes/places.py` is the thin layer.
- Ownership and standing change only through `set_ownership` / `set_standing` (a reason is required: 400 "Give a
  reason."; `on` is an optional past date, default today). Each real change writes a `place_event` and bumps `version`;
  `set_standing` also stamps `standing_since` and clears `closure_flag`. Setting the value a place already has writes no
  event (ownership still updates its reason). `update` refuses `ownership`, `standing` and `ownership_reason` (400).
- A place creation writes no `place_event`: history is changes. `past()` therefore dates a place that arrived closed or
  not counting by its own `standing_since` / `created_at` and `ownership_reason`.
- `get()` returns every column plus `tags`, `lists`, `history` (newest first: `{kind, old, new, reason, on, by}`),
  `last_visit` and `visit_count`. Lists are `{"places": [...]}`: `GET /api/places?q=&past=1&limit=` (folded over name,
  cuisine, town, address, notes, every word must match) and `GET /api/past` (adds `kind` "closed"|"ownership", `since`,
  `reason`, `visit_count`).
- Bodies: `PATCH /api/places/<id>` needs `version`; `POST .../ownership|standing` `{value, reason, on?}`;
  `PUT .../tags` `{tag_ids}`; `PUT .../want` `{on}` (`want_to_try` also accepted); `DELETE` answers 204 with no body, which
  `api.js` reports as an `ApiError` with status 204 (place.js treats that as success).
- Duplicate guard: 150 m and `common.names_match`, 409 `{duplicate_of}`, `add_anyway` overrides. A place's `google_place_id`
  collision is 409.
- Screens: `place.js` (`#/p/:id`, exports label maps and `eventTitle`), `place-edit.js` (`#/p/:id/edit`; tag boxes appear
  only if `GET /api/tags` answers), `past.js` (`#/past`, nav 40, exports `pastLine`).

### Task 3: People, tags, export and Settings
- `people.py` (`list`, `get`, `create`, `update`, `deactivate`): names are unique folded (inactive people included), at most
  40 characters, not `everyone`/`adults`/`kids` ("That name is reserved."), no comma, not all digits. `email` is lowercased,
  must be in `ADMIN_EMAILS` ("That email isn't an editor.") and unique (409). `deactivate` deletes a person with no visits
  and otherwise sets `active = 0`; it returns `"deleted"` or `"deactivated"`.
- `tags.py` (`SEED`, `seed`, `list`, `get`, `create`, `rename`, `update`, `reorder`, `delete`): labels unique folded, at most
  40 characters; `list` rows carry `places` (how many places have the tag); `delete` returns that count. `reorder(ids)`
  needs every tag id exactly once. The module defines `list`, so it never calls the builtin. `seed` runs from
  `routes/settings.py` via `app.INIT_HOOKS` and only when the table is empty.
- `export.py`: `to_json` (every table but `meta`, keyed by table name, under `tables`) and `to_csv` (one row per visit
  person; the `note` column is the person's own note; text cells starting `= + - @` get a leading quote).
- `routes/settings.py`: `/api/people`, `/api/tags` (`PUT /api/tags/order` takes `{"ids": [...]}`), `/api/export.json`,
  `/api/export.csv`, `GET /api/settings/status` (never any key text: `google_key_set` is a boolean).
- `static/js/settings.js`: `#/settings`, one screen redrawn from state; delete-tag and remove-person confirm inline.

### Task 4: Visits and ratings
`visits.py` (no routes): `log(con, place_id, data, by, me_person_id) -> id`, `update(con, id, data, version, by,
me_person_id=None)`, `delete`, `get`, `history(...)`, and the scores Task 6 uses: `latest_ratings`, `score`,
`liked_by_all`. Rules: `visited_on` defaults to `common.today()` and is never in the future; at least one active
person, matched by id or folded name, or `"me"` (the `me_person_id` the route passes; none is 400 "Link your email to
a person in Settings."); a rating is `None` or a whole 1 to 5; everything is checked before anything is written, and
logging clears `want_to_try` and `want_since` in the same transaction (it doesn't bump the place's `version`), unless
the visit is dated before `common.day_of(want_since)` (LA day): a back-dated visit leaves a later star. A
person's rating is the one on their latest rated visit (same day: the later-logged visit wins). `routes/visits.py`:
visit CRUD, `GET /api/visits` (also returns `place`), `GET /api/me`, and `GET /api/visits/people` (the active people
the form offers). `static/js/visits.js` is `#/p/<id>/visits`.

### Task 5: Opening-hours parser
`hours.py`, standard library only. `open_at(spec, when) -> bool|None`, `closes_at(spec, when) -> str|None` ("9 pm",
"9:30 pm"; None unless open now and it closes within a week) and `parse(spec) -> [(weekday 0=Mo, start_min, end_min)]|None`.
`when` is a naive datetime in LA local time. Subset: day ranges/lists, several time ranges, past-midnight (split onto
the next day), `off`, `24/7`, `;`-separated rules where a later rule replaces earlier ones for its days. Anything else
(`PH`, months, week numbers, `sunrise`) makes the whole spec unknown (None), never a guess. `parse` returns `[]` for a
spec that is valid but never open.

### Task 6: The decider ("Tonight")
`decide.py` is the one ranking function (page, `GET /api/decide`, and Task 13's `suggest_places`). `MODES`,
`parse_params(args) -> dict` (a MultiDict, MCP kwargs, or its own output; unknown keys ignored; raises `ParamError`, an
`ApiError` 400), `decide(con, params, me_person_id=None, now=None) -> {mode, total, places}` (raw params are parsed
again; `now` is epoch seconds or a datetime, naive = LA local), `audience_ids(con, audience, me_person_id)`, `choices(con)`.
- Eligible is `ownership IN (counts, unsure) AND standing = 'open'`, applied in SQL before anything else: no mode or
  filter can reach a sold, closed or temporarily closed place. A `closure_flag` alone doesn't hide a place.
- Audiences are active people only: `everyone`, `adults`, `kids`, `me` (400 "Link your email to a person in Settings."),
  or one active person's folded name (400 "No one called <name>."). "Visited" and "last visit" mean a visit with anyone in
  the audience on it; the score is `visits.score` over the audience. `new_in_town` alone uses "never visited by anyone".
- `not_lately`: score >= 4 and the audience's last visit more than `REST_DAYS` days before today (LA). `new_in_town`:
  `origin = 'scan'` and `place.first_seen_at > meta.baseline_at` (epoch seconds as text, as `meta.created_at`); no
  baseline means nothing is new. `tag` and `list` take ids or folded names, repeat, and every one must match; `list` reads
  `list_entry.place_id`. `town` must be one of `TOWNS` (any case). `open_now`: `true` keeps unknown hours, `strict` doesn't.
- Order: the mode's order (name, then id, breaks ties), then distance for `any`/`never_been` with `near` (no pin last),
  then `random.Random(seed).shuffle` (a digit-string seed is an int, so `"7"` and `7` agree), then `offset`/`limit`.
- A card's `last_visit` is `{on, people: [{name, rating}]}` for the audience's newest visit (everyone on that visit, with
  that visit's ratings); `tags` are `[{id, label}]`; `score` is rounded to 2 places; `distance_km` (km, 2 places, None
  without a pin) is present only with `near`; `closes_at` only when open.
- `GET /api/decide/choices` (not in the plan): modes, towns, cuisines of eligible places (one spelling per folded value),
  tags, lists (read straight from `source_list`), active people. Feeds the filter row.
- `static/js/tonight.js` is `#/` (nav "Tonight" 10). Its state lives in the address (`#/?mode=any&seed=7`, written with
  `history.replaceState`, so no re-render) and the mode and audience also in `localStorage` (`hometown.tonight.mode`,
  `.audience`; every access in try/catch). Changing mode drops the seed. `tests/tonight.test.mjs` covers its helpers.

### Task 7: Google Places client and the monthly cap
`google.py` (the only Google caller; everything goes through `common.http_json`, key in the `X-Goog-Api-Key` header,
never the URL). `enabled()` is "key set"; without a key `search_ids` returns `([], {})` and `details` returns None,
with no call, so callers check `enabled()` to tell "off" from "not found".
- `search_ids(con, *, text, rect=None, included_type=None) -> (ids, {old: new})`: Text Search under the IDs-only mask
  `places.id,places.movedPlaceId,nextPageToken`, at most 3 pages (Google returns 60 results at most). A moved id stays in
  `ids`; the move is in the dict. Counts `id_calls`; never capped.
- `details(con, place_id) -> {name, address, lat, lng, status, type} | None`: Pro tier. One `google_usage.pro_calls` counter
  per month (`common.month_key()`) covers every Pro call. The check and the increment are one `UPDATE ... WHERE pro_calls < cap`
  inside `db.transaction`, before the request, so two workers can't pass the cap together. Raises `CapReached` (no request
  made). A call that errors or answers 404 stays counted (Google may have billed it). None for 404.
- Callers must not hold a `db.transaction` open when they call `search_ids` or `details` (the counter opens its own).
- `usage(con) -> {month, pro_calls, id_calls, cap}`; `tidy(con, now=None) -> int` clears the `g_*` columns of candidates
  whose `g_fetched_at` is 30 days old or more (OSM columns stay). `python3 manage.py tidy` runs it; `ops/hometown-tidy` is
  the daily cron entry (`su` to `hometown`), which Task 14 installs only if the file exists.
- Test helpers: `tests/plugins/google.py` (`g_ids_page`, `g_details`); fixtures in `tests/fixtures/google/`.

### Task 8: OpenStreetMap client
`osm.py` (no key; credit "© OpenStreetMap contributors" wherever OSM data shows). A box is `(south, west, north, east)`.
A place dict is `{ref "node/123", name, address, lat, lng, cuisine, phone, website, opening_hours, is_chain}`;
`is_chain` is `brand` or `brand:wikidata` set.
- `food_places(bbox)`: one Overpass POST (`out center tags`); elements with no name or pin are dropped.
- `match(name, lat, lng, elements)`: nearest within 100 m whose name `common.names_match`es, else None.
- `search(name, bbox)`: Nominatim, `bounded=1` to the box, same shape (add-by-hand).
- `geocode(address, town)`: Nominatim, then Photon (also when Nominatim errors); None if neither knows it.
- A failed call raises `common.UpstreamError`, never an empty list; callers decide. All calls send
  `User-Agent: HometownTable/1 (+https://github.com/SDNick484/hometown-table)`.
- Tests: `overpass_el(ref, name, lat, lng, **tags)` in `tests/plugins/osm.py`; fixtures in `tests/fixtures/osm/`.

### Task 9: The weekly scan
`scan.py` (`box`, `tiles`, `split`, `side_km`, `run`, `place_closure_flag`); `commands/scan.py` (`scan`, exit 1 on error,
0 with a message when there is no key); `ops/hometown-scan` (weekly, root sources `/etc/conf.d/hometown` with `set -a`
and `su`s to `hometown`, so the key travels in the environment; output to `/var/log/ct210-ops.log`).
- `run(con, now=None)` returns the `scan_run` row, or None without a key (no row, no call). Order: search every tile x
  `SCAN_TYPES` (`textQuery` is the type with `_` as a space); a tile returning 60 is split while a quarter is at least
  `SCAN_MIN_TILE_KM`; moves; unknown ids become `pending`; pending rows newest first get `google.details` until
  `CapReached`, then OSM match, then attach, else `chain_hidden` / `backlog` / `new`; then the closure check.
- Candidate statuses: `pending` (found, no details yet: the inbox must hide it), `backlog` (`first_seen_at` <=
  `meta.baseline_at`, or no baseline yet), `new`, `chain_hidden` (the OSM match has `brand`/`brand:wikidata`). A
  pending row that already has `g_*` (a run failed after buying them) is sorted without a new call. A 404 deletes it.
- Stored on a sorted candidate: `g_*` + `g_fetched_at`; `osm_ref`, `osm_name`, `osm_address`, `osm_lat`, `osm_lng`,
  `osm_extra` (JSON `{cuisine, phone, website, opening_hours}`), `chain_hint`.
- Attach (within 150 m, `common.names_match`, nearest): an id-less place with a pin gets `google_place_id`, `osm_ref`
  if it had none, `closure_checked_at` and the closure flag from the same details; else an id-less, not `accepted`
  `where_to_eat` candidate (pin from `wte_json`) gets the id, `g_*` and OSM fields and keeps its status. The pending
  row is deleted.
- `meta.baseline_at` (epoch seconds, text) is set once, by the first run that finishes; a run hitting the cap still
  finishes. `scan_run`: `tiles` (searches of a tile x type), `search_calls` (Text Search pages, from `id_calls`),
  `detail_calls` (Pro calls made, closure checks included), `new_candidates` (ids first seen and still candidates).
  An error is stored (max 500 characters; `finished_at` set too) and re-raised; work done before it stays.
- Overpass: at most one `osm.food_places` per town box per run, only for boxes a pending candidate falls in (100 m
  margin); `OSM_PAUSE_S` between queries; one retry after `OSM_RETRY_S`. `scan.sleep` is what tests replace.
- `place_closure_flag(con, place_id, status)`: one `UPDATE`, no transaction of its own, no `version` bump. A closed
  status sets `closure_flag` unless `closure_dismissed` is that status or the standing already says it (`closed`; or
  `temp_closed` for a temporary closure). `OPERATIONAL` clears `closure_dismissed` and an unconfirmed flag.
- Closure check: places with an id whose `closure_checked_at` is null or older than `CLOSURE_CHECK_DAYS` (12 h slack
  so weekly runs keep 28 days at 4 weeks), never-checked first; `closure_checked_at` is the run's start.

### Task 10: Inbox, flags and Add place
`inbox.py` (route-free): `rows`, `counts`, `accept`, `dismiss`, `unhide`, `confirm_flag`, `dismiss_flag`, `lookup`, plus
`town_box(town)` / `area_box()` (a town's centre +- its radius, as `(south, west, north, east)`) and `find_town(name)`.
- `rows(con, tab, offset, limit)`: tabs `new|backlog|chain_hidden` (candidates, `first_seen_at` newest first) and
  `flags` (places with `closure_flag`); `pending`, `dismissed`, `accepted` never show. A row carries `osm`, `wte` and
  `google` parts plus display `name`/`address` with `name_from`/`address_from` (`osm`, `where_to_eat`, `google`: the UI
  labels Google values "Google Maps"). Only a row on the page with a `google_place_id`, no `osm_ref`, and an empty or
  30-day-old cache re-fetches `google.details` (and re-caches it, a 404 too); at the cap its `note` is
  `inbox.CAP_NOTE`. `GET /api/inbox?tab=&offset=&limit=` (limit 0..50, 0 = counts only, which the nav uses) adds
  `google` and `prefill`.
- `accept(con, id, data, by)`: base fields from OSM (`osm_extra` keys `cuisine`, `phone`, `website`, `opening_hours`),
  a `where_to_eat` candidate's `wte_json` first; never `g_*`. A field override is a value or `{"from_google": true}`,
  allowed only for `name` and `address` and only with `GOOGLE_PREFILL` (else 400); the value is the fresh cache or a
  live counted `details` call. The pin is never Google's: no pin -> `osm.geocode` of the confirmed address (a failure
  saves without one). The candidate is claimed (`status` -> `accepted`) before `places.create` and restored if that
  fails; then `place_id` is set and `list_entry.place_id` follows. `tags` or `tag_ids`, `want_to_try`, `add_anyway`.
- `confirm_flag` -> `places.set_standing` (`CLOSED_PERMANENTLY` -> `closed`, `CLOSED_TEMPORARILY` -> `temp_closed`,
  reason "Google lists it as closed"); `dismiss_flag` moves `closure_flag` into `closure_dismissed`. 409 with no flag.
- `lookup(con, name, town)`: one `osm.search` in the town's (or the whole area's) box, then with a key
  `google.search_ids` + `details` for the top three; a Google result within 100 m of an OSM one with a matching name
  adds its id to it. Results carry `source`, `in_list` (place id), `in_inbox` (candidate id), `inbox_status`; failures
  and the cap become `notes`, never an error.
- `routes/inbox.py` also has `GET /api/geocode?address=&town=` (Add place's pin for a typed address; not in the plan).
- Screens: `inbox.js` (`#/inbox?tab=`, nav 20, `refreshNavCount()`), `add.js` (`#/add`, `?name=` runs the lookup; it
  exports the place form `renderPlaceForm`/`readPlaceForm`/`wireGoogleHints` that the inbox reuses). A pick that is
  already a candidate saves through `/api/inbox/<id>/accept`; others through `POST /api/places` (origin `hand`).

### Task 11: Curated lists
`lists.py` (route-free; the module defines `all`, so it never calls the builtin) and `routes/lists.py`; the plan's
signatures. `clean_line` strips bullets and numbering and cuts at the first ` - `, ` – `, ` — ` or `: ` after a name.
- `import_lines` (up to 200 cleaned lines, 400 over; a line over 200 characters is 400): a line repeated in another
  case counts once. Google is called first for every line with no folded-name hit, with no transaction open
  (google.py's rule), then everything is written in one transaction. A line resolves to: a place or candidate whose
  name has the same `common.name_words` set (equal, not a subset: "Taco" must not match every taqueria) -> else
  `google.search_ids(text=line, rect=<bounding box of every town box>)`, first id (a moved id is followed) -> a place
  with that `google_place_id`, else a candidate with it, else a new candidate (`origin list`, status `new`, only the id:
  no Pro call is spent, so the inbox shows the pasted line until details arrive).
- A found candidate: `backlog` or `dismissed` goes back to `new` (`decided_at` cleared); `chain_hidden` stays hidden;
  `accepted` links its place; `new` and `pending` are left alone. A Google failure keeps that line and the rest
  unmatched (no more calls that import); no key, no results and a failure are all "unmatched".
- Counts: `matched_places` (a place, directly or through an accepted candidate), `new_candidates`, `linked_candidates`,
  `unmatched`, `unmatched_lines` (strings). A line already on the list is counted but not added twice.
- `get()` returns `{list, places, candidates, unmatched}`: a candidate entry that was later accepted shows under places
  (the entry reaches the place through `candidate.place_id`); `unmatched` is `[{id, line}]` (`id` is the entry id).
  `all()` rows carry `places`, `candidates`, `unmatched` counts. `retry(con, entry_id, text)` answers like an import (409
  if the entry is already matched); `drop` deletes the entry; `delete` removes the list and its entries only.
- Routes: `POST /api/lists` `{name, url, get_or_create}` (201, or 200 for an existing list with `get_or_create`);
  `DELETE` answers 204. Screens: `lists.js` (`#/lists` nav 30, `#/lists/:id`), exports `importSummary`.

### Task 12: Import from Where to Eat
`wte_import.run(con, export) -> {"created", "skipped_closed", "skipped_outside", "skipped_existing"}` (one transaction);
`commands/import_where_to_eat.py` (`import-where-to-eat <path>`) prints the counts. Per place, in order: `closed` ->
skipped_closed; pin not within a town's radius and `area` not a town name -> skipped_outside; same `wte_id` in
`place` or `candidate` (any status, so a dismissed one stays dismissed), or within 150 m of a place or candidate with
`common.names_match` -> skipped_existing; else a `where_to_eat` candidate, status `new`, `wte_id`, and `wte_json`
holding only name, address, cuisine, phone, website, hours, lat, lng. Dishes, photos, notes and private notes are never
read into the database. Fixture: `tests/fixtures/where_to_eat/export.json` (invented).

### Task 13: MCP server (stdio and remote)
`mcp_server.py` (tools), `mcp_http.py` (the `hometown-mcp` service), `mcp_remote.py` (verbatim copy of
mcp-server-shared's `remote.py`: never edit it here; change it upstream, re-copy, update the two header lines;
`tests/mcp/test_remote_copy.py` checks the sha). Only these three import `mcp`, `uvicorn`, `starlette` or `anyio`, and
they never import the app's modules (`mcp_server._fold` is a copy of `common.fold`). They use mcp 2.x's `MCPServer`.
- `Api(base_url, key, as_email=None)`: urllib to `/api/`; `Authorization: Bearer`, `X-Hometown: 1` on non-GET,
  `X-Hometown-As` when `as_email` is set. `_send(method, path, data, headers) -> (status, body)` is the one network
  call (tests replace it). App errors become `AppError` (a `ToolError`) with the app's message plus its extras
  ("... (duplicate_of: 3)"); 401 is `BAD_KEY`; no connection is `UNREACHABLE`. `healthy()` is the service's
  `/healthz`: the app answers 200 or 503.
- `build_server(api, level)`: `READ_TOOLS` always, `WRITE_TOOLS[level]` (`log`: log_visit, set_want_to_try; `all`:
  also import_places, sort_candidate, set_ownership, set_standing); unknown level is `ValueError`. Every result goes
  through `scrub()`: keys `added_by`, `by`, `email` dropped and any value that is just an email shown as `(hidden)`
  (`list_people` turns `email` into `linked`). `place_id_for`: `place_id`, else `GET /api/places?q=&past=1`, an exact
  folded name beats longer ones, several is refused listing "Name (town, id N)".
- "Me" over HTTP: `mcp_http.AccessEmail` (outermost ASGI layer) verifies the Access assertion with the same verifier
  `mcp_remote.AccessMiddleware` uses and puts its email in `scope["hometown.access_email"]`; each tool takes a
  `Context` and `_api_for` copies the Api with that email. A client's `X-Hometown-As` is never read. Over stdio,
  `--as EMAIL`.
- `mcp_http`: `write_level(env) -> (level, warnings)`, `service_key(env, level)` (first of comma-separated keys),
  `refusal(env, level)` (the write key at `none`; an empty key), `build_http_app(env, verifier=None, api=None)`,
  `main(env=None)` (2 on a refusal or `mcp_remote.ConfigError`). It runs uvicorn with `mcp_remote.uvicorn_settings`
  itself rather than `serve_http`, because of `AccessEmail`. With `CF_ACCESS_TEAM_DOMAIN` set and no `MCP_HTTP_BIND`
  (the init script exports none) it binds `0.0.0.0`, so the tunnel on another host reaches it; else `127.0.0.1`.
- Tests: `tests/plugins/mcp_api.py` (`flask_api(key, as_email)` runs the Api against the Flask app; fixtures `api`
  (read key), `api_as_alex`, `api_all`; `tool_names`, `call`, `call_error`). Setup: `docs/mcp-setup.md`.

### Task 14: Installer, services, backups and health checks
`installer/build.sh` writes `dist/setup-hometown.sh` (git-ignored): `installer/setup-head.sh` plus a base64 tarball of
what `deploy/build.sh` ships (every top-level `*.py`, `routes/`, `commands/`, `static/`, `requirements-mcp.txt`), `ops/`,
the two init scripts and, from a clean checkout, `COMMIT`. A new module or ops job needs no edit; a new top-level folder
goes in `deploy/build.sh` only. The head is plain `sh` (BusyBox): no bashisms, no GNU-only flags.
- `setup-head.sh`: safe to re-run; `--uninstall` removes `/opt/hometown`, `/opt/hometown-mcp`, the services and the
  cron files but keeps `/var/lib/hometown`, `/etc/conf.d/hometown` and the backups. `/opt/hometown` is replaced each
  run. `add_setting` only adds a missing key and writes `KEY="value"` (quoted: the init script sources the file). A new
  setting means a new `add_setting` line (`tests/test_installer_static.py` checks every `settings.ENV_KEYS` and
  `.env.example` key has one). The two bearer keys are generated once with `genkey` and never printed. The config is
  `0600 root`. `LAN_EDIT` is added as `0` (the app default), not the `.env.example` development `1`.
- Packages: `python3 py3-flask py3-gunicorn py3-jwt py3-cryptography sqlite tzdata py3-virtualenv`. The MCP venv
  (`/opt/hometown-mcp/venv`, from `requirements-mcp.txt`) failing only skips `hometown-mcp`.
- Cron files are installed only if present in the build (`[ -f ]`): `ops/hometown-backup` daily, `ops/hometown-tidy`
  daily (Task 7), `ops/hometown-scan` weekly (Task 9). They run as root from `/etc/periodic/`.
- `deploy/hometown.initd` (gunicorn, 2 workers, no `--preload`, `${HOMETOWN_BIND:-0.0.0.0}:${HOMETOWN_PORT:-8782}`)
  and `installer/init-hometown-mcp` are OpenRC runscripts under `supervise-daemon`, and `export` every key their
  service reads. The MCP script unsets `HOMETOWN_API_KEY` unless `HOMETOWN_MCP_WRITES` is `log` or `all`, because at
  `none` the service refuses to start when it can see the write key. A new setting the app reads goes in the `export`
  line of `hometown.initd`.
- `ops/hometown-backup`: `sqlite3 .backup` + `integrity_check`, gzip, to `$LOCAL_DIR/<date>/hometown.db.gz` (mode 0600),
  `KEEP_DAYS` pruning, optional copy to `$BACKUP_TARGET/db/<date>/`, log and `ct210-notify` as the other CT 210 jobs.
  It puts the WAL files back to the database's owner if running as root created them.
- `HEALTH_CHECKS` in `/etc/conf.d/ct210-ops`: `add_health_check` (between the `add_health_check begin/end` markers;
  `tests/test_installer_static.py` runs it on sample files) appends inside the quoted value and keeps `.bak`. The app's
  line is added always; the MCP's only once the service answers, so an unconfigured MCP is not reported down.
- Continuous deployment (ha-deploy's release mode, README): `/opt/hometown/current` -> `releases/<sha>`. Both init scripts
  and the three `manage.py` cron jobs use `current` when it exists and `/opt/hometown` otherwise. `setup-head.sh` then
  sets `RELEASE=1` and leaves the app, its init script and the running service alone.
- Changes together (`tests/test_release_static.py`): an app package goes in the head's `apk add` and in `apk_packages` of
  `deploy/app.toml`; a new top-level file or folder that no release needs goes in its `ignore_paths`. A manifest `[[cron]]`
  job runs as `hometown`, which can't read `/etc/conf.d/hometown`, so jobs stay in `ops/`.
- `/healthz` is `{ok, status, commit}` plus `problems` on a 503; `commit` is `health.deployed_commit()`, left out without a
  valid `COMMIT`. It answers without a login: add nothing to it.

### Task 15: Visit sync
`visit_sync.py` (route-free): `run(con) -> {source: {status, new, logged, duplicate, unmatched}}` (status `off`,
`no_people`, `ok`, `failed`), `match`, `people`/`set_people`, `status`, `dismiss`, `configured`, `failing`,
`run_errors`; `SyncError`. Sources `dinner_log` (`/api/restaurant-visits`) and `where_to_eat` (`/feed/visits`), each
`GET <base><path>?after=<cursor>&limit=200` with a bearer token through `common.http_json`; a source with no URL or no
token is off. `commands/sync_visits.py` (`sync-visits`, exit 1 on error) and `ops/hometown-sync` (daily, loads
`/etc/conf.d/hometown` like the scan job).
- Schema v2 (owner-approved, the first migration): `sync_seen`, keyed `(source, ref)`, statuses `logged`, `duplicate`,
  `unmatched`, `dismissed`; `extra` is JSON (dish; WTE place_id, address, lat, lng). A ref in it is never logged again,
  even after its visit is deleted (`visit_id` goes NULL). Settings `DINNER_LOG_URL`, `DINNER_LOG_TOKEN`, `WTE_URL`,
  `WTE_TOKEN` are read after `ENV_KEYS` is taken and listed in `settings.SYNC_KEYS` instead (conftest asserts it covers
  every `ENV_KEYS` key and is never edited); `tests/plugins/visit_sync.py` blanks them for every test.
- A run: one at a time (`meta.sync_running`, stale after an hour); no people in the group (`meta.sync_people`, active
  only) fetches nothing. Per source: re-try `unmatched` rows, then each page after `meta.sync_cursor_<source>`; each new
  ref is settled (not a past date or no single place -> `unmatched`; a visit at that place that day -> `duplicate`,
  linked; else `visits.log` with the group, no ratings, note `Dinner Log: <dish>`, `by` `sync:<source>` -> `logged`),
  and the cursor moves only after the page is stored. The visit is written before its ledger row, so a crash between
  them is a same-day duplicate next time, never a second visit. No transaction is held across HTTP.
- Matching (any standing): Where to Eat by `place.wte_id` (exactly one), else with a pin by `common.names_match` within
  150 m (a pinless place here by name and town), else by name and town (the address's town, else the area's). Dinner
  Log by name and `common.town_for(location)`'s town; a location it can't place is elsewhere (`unmatched`), and name
  alone is used only with no location. Exactly one candidate.
- A failing source doesn't stop the other; its message goes into `meta.sync_error` (`{source: message}`), the run raises
  `SyncError`, and `health.problems` adds "visit sync failed" while a configured source's last run failed.
  `meta.sync_last_<source>` holds the last run's `at`, `status` and counts. 401 and 404 get messages naming the setting.
- API in `routes/settings.py`: `GET /api/sync`, `GET`/`PUT /api/sync/people` (`{"people": [ids]}`),
  `POST /api/sync/<source>/<ref>/dismiss` (404 unknown, 409 not unmatched). `settings.js` draws the "Synced visits"
  section (`data-section="sync"`) and exports `syncSourceLine`, `unmatchedLine` (`tests/settings.test.mjs`).
- Later edits or deletions in the other apps are not propagated: feeds are read forward only.
