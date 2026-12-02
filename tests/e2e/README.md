# End-to-end tests

Playwright-driven multiplayer tests that exercise the full game against the **live**
backend (Firebase + the `https://api.avalon.onl/api` REST server).

> For fast, offline, CI-friendly coverage of the pure game logic (role sizing, game-state
> derivation, the achievement/badge engine) see the native unit tests in `test/` — run
> `dune runtest`. Those need no network. The Playwright tests below are integration tests
> and DO hit the live backend (the REST server holds the actual game rules, so they can't
> run fully offline without reimplementing it).

## Files

- `serve.cjs` — serves `_build/default/bin` on `http://localhost:8123` (`PORT` and `HOST`
  override the port and the bind address). The client POSTs straight to
  `https://api.avalon.onl/api` (no proxy); that host serves CORS headers for localhost
  origins, so no browser flags are needed.
- `play.cjs` — spawns 5 anonymous players, creates/joins a lobby, starts a game, and plays
  it to completion. Reads each player's secret role and either succeeds every mission
  (`MODE=good`) or has evil players sabotage (`MODE=evil`), then checks that the expected
  side won.

## Running

```sh
# build the optimized bundle
eval $(opam env --switch=5.4.0+ox)
dune build --profile release bin/main.bc.js bin/index.html

# 1. start the static server
node tests/e2e/serve.cjs        # listens on :8123

# 2. drive a game (uses Playwright's bundled browser; or set BROWSER_PATH=/path/to/binary)
PLAYWRIGHT=/path/to/node_modules/playwright \
BROWSER=chromium \
SHOTS_DIR=/tmp/avalon-e2e \
MODE=good \
node tests/e2e/play.cjs
```

`BROWSER` picks the engine: `chromium` (the default), `webkit` or `firefox`; anything else
exits 2. Run `webkit` as well as `chromium` before trusting a change to the vendored shims
or the jsoo link flags: Chromium and Firefox have a native `Temporal`, so only WebKit goes
through the bundled polyfill the way Safari does, and a missing or broken polyfill shows
up only there, as a blank page (the run fails at the login screen and lists the
`"unknown zone"` page error). `play.cjs` is only ever run by hand, against production, so
it is no regression guard for the polyfill: the automated WebKit check is the hermetic
`offline.cjs` run with `BROWSER=webkit`, which loads the same release bundle with no
backend at all. `BROWSER_PATH` launches a specific executable instead of the
one Playwright bundles for that engine (`CHROME` is still honoured for Chromium).

Playwright is not a dependency of this repository and nothing here pins a version. Install
it once outside the tree (for example `npm install playwright && npx playwright install
chromium webkit firefox` in a scratch directory) and point `PLAYWRIGHT` at that install's
`node_modules/playwright`; it can be left unset when `playwright` is resolvable from
`tests/e2e` (a parent `node_modules`, or `NODE_PATH`). `URL` overrides the page `play.cjs`
loads (default `http://localhost:8123/index.html`).

A full-page screenshot of the end-game dialog is written to `$SHOTS_DIR/endgame.png`
(default `/tmp/avalon-e2e`). A run that fails also writes `fail-<NAME>.png` for each of
the five pages, taken before any cleanup.

## Notes

- These create real lobbies/games on the production server, so they have side effects.
  On the way out — pass or fail — `play.cjs` has every player leave the lobby, canceling
  the game first if one is still running, so the lobby document is deleted. The
  anonymous Firebase users, and the log and stats of a game that finished, stay behind.
  A player that could not be got out is reported as a `cleanup: WARNING` line. The
  browser is always closed. This holds for a run stopped with Ctrl-C (SIGINT) or
  SIGTERM too: the first signal ends the run as a failure and cleans up (which can take
  some seconds); a second one exits at once and leaves the lobby, and any running game,
  behind on the server.
- 5 contexts each load the JS bundle; use the `--profile release` build (≈2.1 MB) rather
  than the dev build (≈55 MB).
- `play.cjs` covers a full all-approve game (`MODE=good`: three successful missions, then
  the assassin deliberately targets the other evil player, so the game must end with
  "Good wins!") and evil sabotage (`MODE=evil`: every team carries both evil players, who
  fail three missions, so it must end with "Evil wins!"; Mission Failed rendering). It
  always approves proposals, so proposal rejection, re-proposal and the hammer are not
  automated, and nothing asserts the achievements list.
- Setup (page load, login, create/join lobby, start, reading the roles) waits for the app
  state it needs instead of sleeping, and a step that does not happen ends the run at
  once with `step failed: <player>: <step>` — for example a 404 from `serve.cjs`, or the
  server's own message when it rejects a join.
- The exit status is 0 only when the expected side won and no app-level failure was seen.
  "Game Canceled", the other side winning, a failed setup step, an exhausted tick
  budget or an interruption exit 1; an unknown `MODE` or `BROWSER` exits 2 before anything is launched.
- App-level failures are uncaught page errors, anything the app logs with
  `console.error` (it reports malformed server data that way rather than throwing), an
  API response with status 400 or above, and an API request that fails outright. They are
  listed under `errors:` at the end of the run. Console lines from the Firebase SDK and
  the browser's own "Failed to load resource" and (WebKit) "Failed to preconnect to"
  lines are treated as noise and only counted; `VERBOSE=1` prints them. The noise list in
  `play.cjs` is a starting point — extend it if a healthy run turns up SDK chatter it
  does not know.
