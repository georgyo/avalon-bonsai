# End-to-end tests

Playwright-driven browser tests, in two kinds:

- `play.cjs` plays the full multiplayer game against the **live** backend (Firebase + the
  `https://api.avalon.onl/api` REST server). The REST server holds the actual game rules,
  so this one cannot run offline; it creates real lobbies and games.
- `fixture.cjs` and `offline.cjs` run fully offline: every screen of the client on a
  scene harness, and the real bundle's sign-in and pre-lobby flows on a mocked network.
  See [Hermetic tests](#hermetic-tests-no-backend) below.

> The pure game logic (role sizing, game-state derivation, the achievement/badge engine)
> is covered by the native unit tests in `test/` — run `dune runtest`. Those need no
> browser and no network.

## Files

- `serve.cjs` — serves `_build/default/bin`. The client POSTs straight to
  `https://api.avalon.onl/api` (no proxy); that host serves CORS headers for localhost
  origins, so no browser flags are needed.
- `play.cjs` — spawns 5 anonymous players, creates/joins a lobby, starts a game, and plays
  it to completion. Reads each player's secret role and either succeeds every mission
  (`MODE=good`) or has evil players sabotage (`MODE=evil`).

## Running

```sh
# build the optimized bundle
eval $(opam env --switch=5.4.0+ox)
dune build --profile release bin/main.bc.js

# 1. start the static server
node tests/e2e/serve.cjs        # listens on :8123

# 2. drive a game (uses Playwright's bundled Chromium; or set CHROME=/path/to/chrome)
PLAYWRIGHT=$(node -e "console.log(require.resolve('playwright'))") \
SHOTS_DIR=/tmp/avalon-e2e \
MODE=good \
node tests/e2e/play.cjs
```

Screenshots of the board / end-game are written to `SHOTS_DIR` (default `/tmp/avalon-e2e`).

## Notes

- These create real lobbies/games on the production server, so they have side effects.
- 5 contexts each load the JS bundle; use the `--profile release` build (≈1.7 MB) rather
  than the dev build (≈70 MB).
- Verified flows: happy-path game (Good wins + achievements), proposal rejection +
  re-proposal, and evil sabotage (Mission Failed rendering).

## Hermetic tests (no backend)

Two further suites run in a real browser but never leave the machine, so they are safe to
run anywhere and as often as you like: they create nothing on the production server.

- `fixture.cjs` walks every screen and dialog of the client on the **scene harness**
  (`harness/`): the real UI, mounted on fabricated models.
- `offline.cjs` drives the **real bundle** through its sign-in and pre-lobby flows with
  the network mocked underneath.
- `hermetic.cjs` is what they share: the static server, the browser launch and the
  guards that keep a run offline.

```sh
dune build --profile release bin/main.bc.js bin/index.html harness/main.bc.js harness/index.html

export PLAYWRIGHT=$(node -e "console.log(require.resolve('playwright'))")
node tests/e2e/fixture.cjs      # ~1 min: 60 views x desktop and phone viewports
node tests/e2e/offline.cjs      # ~20 s: 15 scenarios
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
`offline.cjs` takes `BUNDLE_DIR` (e.g. `./result` after `nix build`).

### Staying offline

A run is confined by two independent guards, and fails if either is hit:

1. Every request a page makes is intercepted. Only requests to the suite's own server on
   `127.0.0.1` go through; `offline.cjs` answers the endpoints it mocks; anything else is
   aborted and reported.
2. The browser's proxy for every other host is the test process itself, which refuses the
   connection and reports it. That catches what request interception does not see
   (WebSockets, preconnects). Firefox's own update check to `mozilla.org` is refused the
   same way, but is not held against the page.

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
email-link sign-in, account lookup, sending the sign-in email), `api.avalon.onl` and
`api.mailcheck.ai`, as each scenario dictates. Firestore is cut off. It covers what
needs neither a lobby document nor a second player: signing in and out, the requests
sent to `/api/login`, `/api/createLobby` and `/api/joinLobby`, how their failures are
surfaced and that buttons are released afterwards, and the email checks.

Because Firestore never delivers a document, everything after joining a lobby is out of
its reach (use the scene harness for how those screens render, `play.cjs` for the real
thing). The mocks also depend on the Auth SDK's private REST protocol and on it
accepting an unsigned token, so a Firebase upgrade can break the suite without the
client being wrong.

Both suites were written against Playwright 1.61 and pass in its Chromium, WebKit and
Firefox.
