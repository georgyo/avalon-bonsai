# End-to-end tests

Playwright-driven browser tests, in two kinds:

- `play.cjs` plays the full multiplayer game against the **live** backend (Firebase + the
  `https://api.avalon.onl/api` REST server). The REST server holds the actual game rules,
  so this one cannot run offline; it creates real lobbies and games.
- `fixture.cjs` and `offline.cjs` run fully offline: every screen of the client on a
  scene harness, and the real bundle's sign-in and pre-lobby flows on a mocked network.
  See [Hermetic tests](#hermetic-tests-no-backend) below.

> The pure logic in `src/core/` (role sizing, game-state derivation, the
> achievement/badge engine, the snapshot transitions and session problems, error texts)
> is covered by the native unit tests in `test/`, which also check the
> Content-Security-Policy hashes in `web/index.html` — run `dune runtest test`. Those
> need no browser and no network.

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
backend at all, and which CI runs on every push ([In CI](#in-ci)). `BROWSER_PATH`
launches a specific executable instead of the one Playwright bundles for that engine
(`CHROME` is still honoured for Chromium).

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

## Hermetic tests (no backend)

Two further suites run in a real browser but never leave the machine, so they are safe to
run anywhere and as often as you like: they create nothing on the production server.

- `fixture.cjs` walks every screen and dialog of the client on the **scene harness**
  (`harness/`): the real UI, mounted on fabricated models.
- `offline.cjs` drives the **real bundle** through its sign-in and pre-lobby flows with
  the network mocked underneath; `firestore.cjs` is its stand-in for Firestore.
- `hermetic.cjs` is what they share: the static server, the browser launch and the
  guards that keep a run offline.

```sh
dune build --profile release bin/main.bc.js bin/index.html harness/main.bc.js harness/index.html

export PLAYWRIGHT=$(node -e "console.log(require.resolve('playwright'))")
node tests/e2e/fixture.cjs      # ~2 min: 89 views (plus a check that every scene has one) x desktop and phone viewports
node tests/e2e/offline.cjs      # ~85 s: 27 scenarios, most of it waiting out the client's watchdogs and timers
```

Both exit non-zero on any failure (a violation of `index.html`'s Content-Security-Policy
counts as one), and both take:

| Variable | Meaning |
| --- | --- |
| `PLAYWRIGHT` | module path of the `playwright` package, as for `play.cjs` |
| `BROWSER` | `chromium` (default), `webkit` or `firefox` |
| `BROWSER_PATH` | browser executable to use instead of Playwright's (`CHROME` also works for Chromium) |
| `ONLY` | regular expression: run only the views / scenarios whose name matches |

`fixture.cjs` also takes `VIEWPORTS` (`desktop`, `phone` or both, comma-separated;
`phone` is 390 px wide with touch input, so its interactions are taps), `SHOTS_DIR` (write
one screenshot per view and viewport there), `HARNESS_DIR` and `CDN` (below);
`offline.cjs` takes `BUNDLE_DIR` (e.g. `./result` after `nix build`) and `VERBOSE=1`
(log every Firestore request and what the stand-in answered).

### Staying offline

A run is confined by two independent guards, and fails if either is hit:

1. Every request a page makes is intercepted. Only requests to the suite's own server on
   `127.0.0.1` go through; `offline.cjs` answers the endpoints it mocks; anything else is
   aborted and reported.
2. The browser's proxy for every other host is the test process itself, which refuses the
   connection and reports it. That catches what request interception does not see
   (WebSockets, preconnects). Firefox's own update check to `mozilla.org` is refused the
   same way, but is not held against the page. Nor are connections the browser opens on
   its own to the Firestore host `offline.cjs` mocks (WebKit and Firefox do, around its
   long-held requests): a refused connection carries nothing, and the requests
   themselves are held to guard 1. `VERBOSE=1` lists them.

The stylesheets `index.html` links from public CDNs (Roboto, Font Awesome) are the one
exception: they are answered with an empty stylesheet, so by default pages render without
icon glyphs. For screenshots worth looking at, run
`CDN=allow SHOTS_DIR=/tmp/avalon-shots node tests/e2e/fixture.cjs`, which lets exactly
those stylesheet and font requests through.

### The scene harness

`harness/` is a second js_of_ocaml executable (never deployed: only `bin/main.bc.js` is)
that starts the application exactly like `bin/main.ml`, after replacing the Firebase SDK
and `fetch` with offline fakes (`harness/fake_backend.js`). No listener ever fires, so
the model is whatever a **scene** sets through `State.For_testing.set_model`. Serve
`_build/default/harness` with any static server to look around by hand:

- `index.html?scene=NAME` opens a scene; `__scene("NAME")` switches on a loaded page;
  `__scenes()` lists the names and `__harness.scenes` adds a description of each.
- `__harness.calls` lists the backend calls the UI has attempted in the current scene
  (`{ kind: "fetch", name: "voteTeam", body: {...} }`, `{ kind: "auth", name:
  "signInAnonymously" }`, ...). Each fails as it would with no network unless a test
  installs `__harness.respond` to answer it; `fake_backend.js` documents the protocol.
- `__harness.toast("text")` shows a toast, `__harness.toast("text", "error")` an error
  toast.

Scenes live in `harness/scenes.ml`. They are built from typed records: a lobby scene
makes a `Types.lobby_data` and derives the game with `Game.create`, as the snapshot
listener does, and the game inside it is scripted step by step with `harness/sim.ml`, a
miniature of the server's rules (`Sim.start`, `propose`, `vote`, `mission`,
`assassinate`, ...). A change to the model types therefore breaks the scenes at compile
time, and a mis-scripted game fails when the harness starts.

To cover something new, add a scene (if no existing one has the model you need) and a
view in `fixture.cjs`: the scene to open, a `check` that brings it into the state under
test and asserts it, and optionally a `then` that goes on interacting. State that lives
in a component rather than in the model (the selected tab, an open kick dialog, ticked
players) is reached by clicking in `check`. `fixture.cjs` fails if a scene has no view.

What this does not tell you:

- Scenes set the model directly, so the path from a Firestore document to the model
  (`Parse`, and the transition logic in `State` that raises the dialogs and toasts) is
  not exercised.
- `Sim` is a hand-written reading of the server. It keeps scenes self-consistent, not
  necessarily identical to what production writes.
- No backend action completes. The views check which request a button sends, not what
  the server does with it.

So this complements the live `play.cjs` run; it does not replace it.

### The offline suite

`offline.cjs` loads the bundle that gets deployed, with the real Firebase SDK, and
answers its network calls itself: the Firebase Auth REST endpoints (anonymous sign-up,
email-link sign-in, account lookup, sending the sign-in email), `api.avalon.onl`,
`api.mailcheck.ai` and Firestore, as each scenario dictates. It covers what needs
neither a lobby document nor a second player: signing in and out, the requests sent to
`/api/login`, `/api/createLobby` and `/api/joinLobby`, how their failures are surfaced
and that buttons are released afterwards, the email checks, and what the client does
with its user document: the loading screen until it arrives, the name and stats it
carries, the lobby it points to, and the connection-problem screen (and its recovery)
when it does not come or Firestore is out of reach.

`firestore.cjs` answers the SDK's Listen stream, the WebChannel protocol its document
listeners and `getDoc` calls run over, with the documents a scenario sets up: by default
no user document (a first-time player) and no global stats. A lobby document it never
answers, so everything after joining a lobby is out of reach (use the scene harness for
how those screens render, `play.cjs` for the real thing). The mocks depend on private
protocols, the Auth SDK's REST calls (and it accepting an unsigned token) and
Firestore's WebChannel framing, so a Firebase upgrade can break the suite without the
client being wrong; `VERBOSE=1` shows the Firestore side of a run.

Both suites were written against Playwright 1.61 and pass in its Chromium, WebKit and
Firefox, and in the Playwright 1.64 that nixpkgs carries (below).

### In CI

The `e2e` flake check runs both suites, in Chromium and in WebKit, against the bundle
`nix build` makes and a release build of the harness, inside the Nix build sandbox
(which has no network either). Playwright and its browsers come from nixpkgs
(`playwright-driver` and `playwright-driver.browsers`), so nothing needs installing:

```sh
nix build -L .#checks.x86_64-linux.e2e     # or: nix flake check
```

The `e2e` job in `.github/workflows/nix.yml` runs it after `nix-build`, and
`deploy-pages` waits for both. To reproduce a CI failure outside the sandbox, point the
suites at the same pieces (from the repository root; `--inputs-from .` takes the
nixpkgs that `flake.lock` pins):

```sh
export PLAYWRIGHT=$(nix build --no-link --print-out-paths --inputs-from . nixpkgs#playwright-driver)
export PLAYWRIGHT_BROWSERS_PATH=$(nix build --no-link --print-out-paths --inputs-from . nixpkgs#playwright-driver.browsers)
export BUNDLE_DIR=$(nix build --no-link --print-out-paths) HARNESS_DIR=$(nix build --no-link --print-out-paths .#harness)
BROWSER=webkit node tests/e2e/offline.cjs
```

That WebKit build also needs an EGL driver: unless the host provides one where Nix
programs look (`/run/opengl-driver` on NixOS), export the Mesa variables the check sets
in `flake.nix` (`__EGL_VENDOR_LIBRARY_FILENAMES` and the three after it) as well, or it
closes as soon as a page opens. The check's `FONTCONFIG_FILE` (Roboto and DejaVu) is what
makes text measure the same as in CI.
