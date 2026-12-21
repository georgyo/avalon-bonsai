# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A port of the Vue 3 + Vuetify + Firebase Avalon game **client** (original at `../avalon`)
to an OxCaml [Bonsai](https://github.com/janestreet/bonsai) web app (cont API), compiled
with js_of_ocaml. It talks to the real production backend: Firebase Auth/Firestore and the
REST server at `https://api.avalon.onl/api`.

## Commands

Every dune command needs the OxCaml toolchain (5.4.0+ox, dune >= 3.24.2) in the
environment first — the opam switch, or the Nix dev shell:

```sh
eval $(opam env --switch=5.4.0+ox)   # or: nix develop  (one-off: nix develop --command dune build)

dune build                                              # everything
dune build --profile release bin/main.bc.js bin/index.html  # optimized bundle (~2.1 MB vs ~55 MB dev)
dune runtest test                                       # unit tests (avalon_core, and index.html's CSP hashes)
dune fmt                                                # format (applies via promotion)
node tests/smoke/bundle.cjs _build/default/bin/main.bc.js   # network-free bundle smoke test

# hermetic browser tests (offline; see tests/e2e/README.md)
dune build --profile release bin/main.bc.js bin/index.html harness/main.bc.js harness/index.html
node tests/e2e/fixture.cjs && node tests/e2e/offline.cjs
```

Output lands in `_build/default/bin/` (`index.html`, `favicon.ico` and `main.bc.js`). The client is fully
static; serve that directory with anything (`node tests/e2e/serve.cjs` serves it on :8123).

**In a git worktree nested inside another checkout (Claude Code's
`.claude/worktrees/<name>`), run dune from the worktree root and pass `--root .` to every
command** (`dune build --root .`, `dune build --root . --profile release bin/main.bc.js
bin/index.html`, `dune runtest --root . test`, `dune fmt --root .`), or `export
DUNE_ROOT=.` once. Dune takes the outermost ancestor `dune-project` as the workspace root
and skips dot-directories, so a bare command prints `Entering directory '<main
checkout>'`, fails (`No rule found for alias .claude/worktrees/<name>/default`,
`".claude/worktrees/<name>/test" does not match any known test`, `Don't know how to build
…`), and uses the main checkout's `_build` and build lock, leaving the worktree's own
`_build/` empty or stale for `tests/e2e/serve.cjs`. Both `--root .` and `DUNE_ROOT=.` are
relative to the current directory, so only use them from the worktree root.

**`nix develop` is the supported way to get the toolchain when there is no `5.4.0+ox`
opam switch** (check `opam switch list`; an older switch such as `5.2.0+ox` cannot build
this tree). The dev shell has the compiler, dune, js_of_ocaml, every library the dune
files reference, and Node, but intentionally no ocamlformat/ocaml-lsp — use an opam switch
for those.

Hermetic Nix build: `nix build .#default`. The toolchain comes from dune's lock:
`dune-workspace.pkg` + `dune-pkg.lock/` (solved by `dune pkg lock`), which `nix/dune-lock/`
turns into one derivation per package (docs/dune-lock-nix.md). `dune-project` declares
three packages (`avalon-bonsai`, `avalon-bonsai-harness`, `helloworld`); the flake builds
each with `buildDuneProject` (`dune build -p`, `dune runtest -p`, `dune install`), so what
the site ships is exactly what the `install` stanza in `bin/dune` lists: a new `web/`
asset goes into that stanza and into the copy rule there. After `nix flake update`
(the `oxcaml-opam`/`opam-repository` inputs) or a change to `depends` in `dune-project`,
re-solve with `nix run .#update-dune-lock` and commit the result; CI runs the same and
fails on drift, and the build refuses to evaluate if the lock's repository revs differ
from flake.lock's. The lock deliberately does not live at dune's default `dune.lock/`:
there, every plain `dune build` would switch to dune's package manager and try to fetch
and build the compiler (fatal in the Nix sandbox). The maintenance commands are flake
apps, not scripts in the tree: `nix flake show` lists them.

E2E tests (Playwright, see `tests/e2e/README.md`; they need the release bundle):
`play.cjs` hits the live production backend and creates real lobbies/games;
`fixture.cjs` (every screen, on the scene harness: 89 views, plus a check that every
scene has one, each on a desktop and a phone viewport, about 2 min) and `offline.cjs`
(the real bundle on a mocked network, Firestore's Listen stream included: 27 scenarios,
about 85 s) run fully offline. CI runs
both in Chromium and WebKit (the `e2e` flake check, `nix build .#checks.x86_64-linux.e2e`).

Deployment: every push to `master` publishes the Nix-built bundle to GitHub Pages at
`https://ocaml.avalon.onl` (the `deploy-pages` job in `.github/workflows/nix.yml`, once
the `nix-build` and `e2e` jobs have passed).

## Hard build rules

- **Warning 70 and the unused-code warnings are hard errors everywhere** (`-w
  +26+27+32..39+60+69+70` with the same `-warn-error` set in every dune file, release
  profile included): every new `.ml` module must have a matching `.mli`, and an unused
  value, open, variable, field, constructor or module fails the build (prefix a
  deliberately ignored parameter with `_`). `test/` is the exception: inline test bodies
  are dropped in the release profile, so there the unused-code set applies in the dev
  profile only (an `env` stanza in `test/dune`).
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
  ES2015 generators. It can also print other post-ES5 syntax into invalid JavaScript and
  still exit 0, so the Nix build runs `node --check` and `tests/smoke/bundle.cjs` on the
  installed bundle: it must parse and both shims must publish their globals. That script
  hardcodes the `globalThis.__fb` export names — update it when `entry.mjs` gains or
  loses an export.
- Each shim build also regenerates `vendor/<name>-shim.LICENSES.txt`, the third-party
  licence notices for that bundle: commit it together with the `.js` (CI fails on anything
  modified or untracked under the two `vendor/` directories). The build itself fails, naming
  the package, when a newly bundled npm package ships no licence file and
  `extjs/licenses/` has no `<SPDX id>.txt` for it.
- After changing the import list in `extjs/firebase/shim/entry.mjs` or adding an
  `Internal.call "<name>"` binding, `npm run check` in `extjs/firebase/shim` must pass (CI
  runs it): bindings are looked up by name at run time, so a missing export is otherwise
  only found in the browser.
- The Nix build (not a local dune build) also writes `THIRD_PARTY_NOTICES.txt` next to
  `main.bc.js` (`extjs/third-party-notices.sh`). Third-party code that reaches the bundle
  without a licence file the script can collect needs a stanza in
  `extjs/licenses/EXTRA_NOTICES.txt`.
- `dune fmt` reflows files via promotion — accept its output.

## Architecture

Seven dune units, layered bottom-up (plus the `test/` inline-test library):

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
  achievements). This is the only unit-tested library (`test/`, which also checks the CSP
  hashes in `web/index.html`), so pure logic the client runtime needs tested lives here
  too: connection problems, the ways off a stuck screen and the document title
  (`session`), what a lobby snapshot changed (`transition`), user-facing error text
  (`api_error`, `auth_error`), the email shape check (`email`), stats formatting
  (`stats_format`), the total float-to-int conversion (`numeric`).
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
- `bin/` — entry point. The release profile adds `--opt 3` to the jsoo flags (the `env`
  stanza in `bin/dune`). Linked in js_of_ocaml's default direct style (no `--effects`
  flag): nothing linked uses OCaml effect handlers (Bonsai's `Effect.t` is unrelated). If
  a dependency ever starts performing effects, it fails only at runtime with `Failure
  "Effect handlers are not supported"`, so the Nix build greps the release bundle for
  that message and fails; the fix is then `(js_of_ocaml (flags (:standard --effects cps)))`
  on the executable in `bin/dune` (and in `harness/dune`).
- `harness/` — the offline scene harness, a test-only second jsoo executable: the real UI
  on fabricated models, with Firebase and `fetch` faked (`State.For_testing`). Never
  deployed, but a plain `dune build` builds it too (another ~55 MB dev bundle).

**Browser floor**: Chrome/Edge 114, Safari/iOS 17.0, Firefox 125. The Temporal polyfill
above is a Safari workaround; this is a hard requirement. Every dialog, the bottom sheet
and the tooltips (`Ui.modal`, which the toolbar's role sheet and confirmation dialog also
use, and `Ui.tooltip_text`) go through
Bonsai's toplayer (`bonsai_web_components.toplayer`), which renders into the browser's top
layer with the Popover API (`showPopover`, `:popover-open`) and has no fallback, so on an
older engine the first dialog cannot open. (The toast strip, `src/toast.ml`, is a
`popover=manual` element raised with `showPopover` too, but it falls back to rendering
below the dialogs when the API is missing.) Keep the floor in mind when testing (use a
browser at or above it) and do not describe older browsers as supported.

Data flow: `State.init` initializes Firebase once (the auth/firestore handles live in a
`services` ref inside `state.ml`; `State.auth ()` is the only exported accessor and raises
before init). Firestore `on_snapshot` listeners push into a single `Bonsai.Expert.Var` holding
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
