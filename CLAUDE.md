# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A port of the Vue 3 + Vuetify + Firebase Avalon game **client** (original at `../avalon`)
to an OxCaml [Bonsai](https://github.com/janestreet/bonsai) web app (cont API), compiled
with js_of_ocaml. It talks to the real production backend: Firebase Auth/Firestore and the
REST server at `https://api.avalon.onl/api`.

## Commands

Every dune command needs the OxCaml switch in the environment first:

```sh
eval $(opam env --switch=5.4.0+ox)

dune build                                              # everything
dune build --profile release bin/main.bc.js bin/index.html  # optimized bundle (~1.7 MB vs ~70 MB dev)
dune runtest test                                       # unit tests (inline_test over avalon_core)
dune fmt                                                # format (applies via promotion)

# hermetic browser tests (offline; see tests/e2e/README.md)
dune build --profile release bin/main.bc.js bin/index.html harness/main.bc.js harness/index.html
node tests/e2e/fixture.cjs && node tests/e2e/offline.cjs
```

Output lands in `_build/default/bin/` (`index.html` + `main.bc.js`). The client is fully
static; serve that directory with anything (`node tests/e2e/serve.cjs` serves it on :8123).

Hermetic Nix build: `nix build .#default`; dev shell: `nix develop` (intentionally has no
ocamlformat/ocaml-lsp — use the opam switch for those). opam-nix is the
`georgyo/opam-nix` fork (branch `dev`). After bumping the opam repo flake inputs,
re-materialize the opam resolution with `nix run .#update-package-defs` (CI fails on
drift otherwise — it re-derives `package-defs.lock` from `flake.lock` and diffs). The
maintenance commands are flake apps, not scripts in the tree: `nix flake show` lists them.

E2E tests (Playwright, see `tests/e2e/README.md`; they need the release bundle):
`play.cjs` hits the live production backend and creates real lobbies/games;
`fixture.cjs` (every screen, on the scene harness) and `offline.cjs` (the real bundle on a
mocked network) run fully offline.

Deployment: every push to `master` publishes the Nix-built bundle to GitHub Pages at
`https://ocaml.avalon.onl` (the `deploy-pages` job in `.github/workflows/nix.yml`).

## Hard build rules

- **Warning 70 is a hard error everywhere** (`-w +70 -warn-error +70` in every dune file):
  every new `.ml` module must have a matching `.mli`.
- **`web/index.html` carries a Content-Security-Policy.** Its inline style element and
  startup script are allowed by sha256: after editing either, put the new hash in the
  meta (`dune runtest test` fails and prints it). A new network host or asset type must
  be added to the policy too, or browsers block it; the hermetic e2e suites fail on any
  violation.
- **The `extjs/firebase/` library is deliberately Core-free** (Stdlib only, `js_of_ocaml` its
  only dependency). `open! Core` would shadow its `Error` module. Watch the Stdlib
  differences: `List.map f list` argument order, no `String.is_empty`.
- The vendored JS bundles `extjs/firebase/vendor/firebase-shim.js` and
  `extjs/temporal/vendor/temporal-shim.js` are committed and CI verifies them: after any change
  under `extjs/firebase/shim/` or `extjs/temporal/shim/`, run `npm ci && npm run build` in that shim
  directory and commit the result (comment-only `entry.mjs` changes are a no-op — esbuild
  strips comments — but rebuild anyway to be sure). Embedded bundles must stay
  generator-free ES5 (the build pipelines handle this); jsoo's embedded-JS printer mangles
  ES2015 generators.
- `dune fmt` reflows files via promotion — accept its output.

## Architecture

Seven dune units, layered bottom-up (plus the `test/` unit tests):

- `extjs/firebase/` — typed bindings to the Firebase v13 **modular** SDK, one file per upstream
  module (`app`, `auth`, `firestore`, `error`), mirroring the upstream API shapes; mli docs
  quote the upstream reference. `firebase.ml` is the wrapped library's main module and the
  only external surface — it re-exports the submodules and hides `internal.ml` (shared
  js_of_ocaml plumbing). Cross-module abstract-type converters (`App.to_any`,
  `Error.of_any`) exist but are hidden from odoc with `(**/**)`. The SDK itself is not
  fetched at runtime: an ES5 bundle built by `extjs/firebase/shim/build.sh` is embedded into the
  executable via the `javascript_files` stanza and exposes its exports on
  `globalThis.__fb`.
- `src/core/` (`avalon_core`) — pure, JS-free game logic (roles, derived game state,
  achievements). This is the only unit-tested layer (`test/`).
- `src/` (`avalon`) — the client runtime, **unwrapped** library so components refer to
  `State`, `Api`, etc. by bare name: `ffi` (fetch/promise/window helpers), `parse`
  (Firestore JS objects → typed model), `api` (REST client), `state` (the reactive store),
  `toast`, `email_auth`.
- `src/components/` (`avalon_components`) — all UI as Vdom, using `ppx_css` (co-located
  styles, no stylesheet files) and `ppx_html`. Replaces Vuetify by hand-rolled components
  in `ui.ml`.
- `extjs/temporal/` — a module-less carrier library embedding a vendored Temporal polyfill
  (same shim/vendor pattern as `extjs/firebase/`). core's jsoo timezone loader drives the JS
  Temporal API; Safari has no native `globalThis.Temporal`, and without the
  `globalThis.TemporalPolyfill` fallback this provides, the app crashes at startup on
  iOS with `"unknown zone" <local zone>` (blank page).
- `bin/` — entry point; jsoo compiled with `--effects cps`.
- `harness/` — the offline scene harness, a test-only second jsoo executable: the real UI
  on fabricated models, with Firebase and `fetch` faked (`State.For_testing`). Never
  deployed, but a plain `dune build` builds it too (another ~70 MB dev bundle).

**Browser floor**: Safari/iOS 17, Chrome/Edge 114, Firefox 125, because toplayer's
dialogs and tooltips need the Popover API. The ES5 startup script at the end of
`web/index.html` checks for it (and for ppx_css's constructable stylesheets) before it
inserts `main.bc.js`, shows a spinner in `#app` until Bonsai replaces that element, and
a failure card if the app does not mount.

Data flow: `State.init` initializes Firebase once (app/auth/firestore handles live in a
`services` ref inside `state.ml`; access via `State.auth ()` etc., which raise before
init). Firestore `on_snapshot` listeners push into a single `Bonsai.Expert.Var` holding
the whole `Model`; the entire UI derives from that var. User actions call `Api.*`, which
POST to `https://api.avalon.onl/api/<endpoint>` with a Firebase ID token in
`X-Avalon-Auth` — `Api` and `Email_auth` take `~auth:Firebase.Auth.t` explicitly (they
cannot read from `State`: state depends on api, not the reverse).

**CORS**: `api.avalon.onl` answers preflights and reflects allowed origins only
(`ocaml.avalon.onl`, `avalon.onl`, `localhost`, `127.0.0.1` — the nginx map in
georgyo/nix-conf `hosts/hydra/containers/avalon/default.nix`), and its allow-headers
include `X-Avalon-Auth`. So the API works from local serving and the production Pages
site alike; an origin outside that list gets its calls blocked by the browser.

The Firebase web API key in `src/state.ml` is public by design (standard for Firebase web
apps), not a leaked secret.
