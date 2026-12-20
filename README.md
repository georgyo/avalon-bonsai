# Avalon — OxCaml Bonsai client

A port of the [avalon](../avalon) Vue 3 + Vuetify + Firebase **client** into an
[OxCaml](https://oxcaml.org) [Bonsai](https://github.com/janestreet/bonsai) web app
(client side only). It talks to the same real backend: Firebase Auth (anonymous +
email-link), Firestore real-time listeners, and the REST server at
`https://api.avalon.onl/api`.

## Browser support

Chrome/Edge 114, Safari/iOS 17.0, Firefox 125, or newer. The app needs the
[Popover API](https://developer.mozilla.org/en-US/docs/Web/API/Popover_API): every dialog,
the bottom sheet and the tooltips are rendered by Bonsai's toplayer
(`bonsai_web_components.toplayer`), which puts them in the browser's top layer with
`showPopover()` and has no fallback. Older browsers are not supported — without the API
the first dialog cannot open — although the Vue original ran on them.

## Layout

```
src/core/        avalon_core — pure, JS-free game logic (util, types, avalonlib, game,
                 analysis, session, transition, api_error, auth_error, email,
                 stats_format, numeric): roles, derived state, achievements, connection
                 problems, snapshot transitions, error text. This is the unit-tested library.
src/             avalon — the client runtime (an unwrapped library):
  ffi              low-level js_of_ocaml helpers (fetch, promises, window/location)
  parse            Firestore JS objects -> typed model
  api              REST client (POST https://api.avalon.onl/api/*)
  toast            imperative toast (replaces vue-toastification)
  email_auth       email-link sign-in (screens the address, then Firebase emails the link)
  state            reactive store: Model in a Bonsai.Expert.Var; Firebase listeners + actions
src/components/  avalon_components — all UI as Vdom (replaces the Vuetify components); each
                 module co-locates its CSS via ppx_css and its markup via ppx_html:
  ui               shared node helpers and the hand-rolled Vuetify replacements
  view             application root (screen switch) and the run_app entry point
  login, lobby, role_list, toolbar, game_board, missions, player_list, actions,
  modals, summary_table, achievements, stats
extjs/firebase/  firebase — typed bindings to the Firebase v13 modular SDK
extjs/temporal/  temporal_shim — vendored Temporal polyfill (core's jsoo timezone loader
                 needs it on browsers without native Temporal, i.e. Safari/iOS)
test/            avalon_tests — inline_test suites over avalon_core, plus the CSP hash
                 check of web/index.html
tests/smoke/     network-free Node smoke test of the built bundle
tests/e2e/       Playwright tests: against the live backend, and two hermetic suites (the
                 scene harness, the bundle on a mocked network); a static file server
bin/
  main.ml          entry point
harness/         offline scene harness: the real UI on fabricated models (test-only)
web/
  index.html       loads the Roboto and FontAwesome fonts, the global CSS, and the bundle
  favicon.ico      the tab icon (bin/dune copies both next to the bundle)
```

## Prerequisites

The OxCaml toolchain (compiler `5.4.0+ox`, dune >= 3.24.2, js_of_ocaml and the Jane Street
preview libraries), from either of:

- **The Nix dev shell**: `nix develop` (see [Building with Nix](#building-with-nix)). This
  is the toolchain CI builds with, and the supported way to get one on a machine that has
  no `5.4.0+ox` opam switch — an older switch such as `5.2.0+ox` cannot build this tree.
  It also provides Node for the smoke test, but deliberately no `ocamlformat` or
  `ocaml-lsp`. Run a single command with `nix develop --command dune build`.
- **An opam switch** on the OxCaml opam repository (the form
  [oxcaml.org](https://oxcaml.org/get-oxcaml/) gives, with this project's compiler
  version):
  ```
  opam switch create 5.4.0+ox --repos ox=git+https://github.com/oxcaml/opam-repository.git,default
  eval $(opam env --switch=5.4.0+ox)
  opam install bonsai_web bonsai_web_components ppx_html ocamlformat
  ```
  `bonsai_web_components` (toplayer, drag_and_drop, reorderable_list) and `ppx_html` are
  not dependencies of `bonsai_web` and must be named. Everything else the dune files
  reference (core, bonsai, virtual_dom, js_of_ocaml, js_of_ocaml-ppx, ppx_jane, ppx_css,
  ppx_inline_test, dune) comes in transitively. `ocamlformat` is only needed for
  `dune fmt`. The full list, with the versions CI resolves, is the `query` in `flake.nix`
  and `package-defs.json`; a switch follows the head of the oxcaml repository instead.

## Build

```
eval $(opam env --switch=5.4.0+ox)        # or: nix develop
dune build                                # everything, or:
dune build bin/main.bc.js bin/index.html  # just the client bundle and its page
```

In a git worktree nested under another checkout of this repo (e.g.
`.claude/worktrees/<name>`), add `--root .` to every dune command and run it from the
worktree root: dune otherwise takes the outer checkout's `dune-project` as the workspace
root, prints `Entering directory '<outer checkout>'` and fails.

Outputs to `_build/default/bin/`: `index.html`, `favicon.ico` and `main.bc.js`. The styles are injected
at runtime by ppx_css (no separate stylesheet) plus the small global block in `index.html`;
the Firebase SDK is vendored (`extjs/firebase/vendor/firebase-shim.js`, an ES5 bundle built by
`extjs/firebase/shim/build.sh`) and embedded into `main.bc.js` via the js_of_ocaml
`javascript_files` stanza in `extjs/firebase/dune`, exposed as `globalThis.__fb`.

## Building with Nix

The flake builds the whole toolchain (OxCaml compiler + Jane Street packages) hermetically
via opam-nix:

```
nix build .#default   # hermetic client-bundle build; output in result/
nix develop           # dev shell with the toolchain
```

A second, independent toolchain builds the same bundle from dune's own lock file
(`dune-pkg.lock/`, one Nix derivation per locked package, the compiler included):
`nix build .#dune-lock`, or `nix develop .#dune-lock`. It is not what CI deploys; see
[docs/dune-lock-nix.md](docs/dune-lock-nix.md).

Besides `index.html` and `main.bc.js`, the Nix output contains `THIRD_PARTY_NOTICES.txt`:
the licence notices of the third-party code inside `main.bc.js` (the vendored JS bundles,
the OCaml packages), generated by `extjs/third-party-notices.sh`, with a one-line pointer
to it prepended to `main.bc.js`. A local dune build produces neither.

The flake's `nixConfig` adds the binary cache CI pushes to (`https://cache.fu.io`, the read
side of the `niks3.fu.io` server named in the workflow). Nix asks before using a flake's
substituters and only honours them for a trusted user; accepting lets `nix build` and
`nix develop` download the prebuilt OxCaml toolchain instead of compiling the compiler and
the Jane Street packages from source, which is a very slow first build.

The opam solver's resolution is materialized into the committed `package-defs.json`. After
bumping the opam repo flake inputs, regenerate it (this re-runs the solver and re-pins the
git sources of the result):

```
nix run .#update-package-defs
```

That also refreshes `package-defs.lock`, which records the opam repo revs the resolution
was generated against; CI fails if `flake.lock` moved them without a re-materialization.

CI (`.github/workflows/nix.yml`) builds the flake with upstream Nix, after fast drift
checks (the vendored Firebase and Temporal shims with their `vendor/*-shim.LICENSES.txt`
notices, the Firebase shim's `npm run check`, `package-defs.lock`) and a `nix fmt` no-op
check. The build itself runs the unit tests, a dev-profile type-check and the bundle smoke
test. Rebuilding a shim and what to commit afterwards is described in
`extjs/firebase/shim/README.md`; the Temporal shim follows the same steps.

Notes on the flake:

- opam-nix is the `georgyo/opam-nix` fork (branch `dev`, pinned by rev in `flake.lock`).
  It adds what this build needs over upstream: batched opam2json conversion (a much
  faster re-materialization), a `resolveArgs.solver-timeout` knob, and the
  `opam-nix-pin-git-refs` script, which pins any git source naming a
  branch instead of a commit — pure evaluation cannot fetch those. Nothing needs it today,
  so it runs as a guard: an opam repo bump that reintroduces such a source is caught by
  CI's `--check` rather than breaking the build. It also records which repositories a
  resolution was materialized against, but that check is disabled: opam-nix compares
  store paths, and Determinate Nix and upstream Nix produce different ones for identical
  content. (That broke CI when it still installed Determinate Nix. CI installs upstream
  Nix now, but anyone evaluating with Determinate Nix would still trip the check.) So
  `package-defs.lock` remains the staleness guard.
- The nix devShell intentionally does **not** include `ocamlformat` or `ocaml-lsp`: they
  would require re-materializing the resolution with OxCaml-patched versions. Use the
  opam switch for those tools.
- `aarch64-linux` is declared in the flake but not built in CI: the workflow only has an
  x86_64 runner, so nothing verifies that system or populates the binary cache for it.
  Add an arm runner job to `.github/workflows/nix.yml` if needed.

## Test

The pure game logic (`avalon_core`) is covered by inline tests:

```
dune runtest test     # or `dune runtest` for everything
```

A network-free smoke test loads a built bundle in Node far enough to prove that it parses
and that both embedded shims (Firebase, Temporal) ran — js_of_ocaml can print an embedded
shim into invalid JavaScript without failing the build. The Nix build runs it on the
bundle CI deploys:

```
node --check _build/default/bin/main.bc.js
node tests/smoke/bundle.cjs _build/default/bin/main.bc.js
```

Two Playwright suites drive every screen in a real browser without leaving the machine
(see `tests/e2e/README.md`; CI runs both in Chromium and WebKit):

```
dune build --profile release bin/main.bc.js bin/index.html harness/main.bc.js harness/index.html
node tests/e2e/fixture.cjs   # the scene harness: 89 views (and a check that every scene has one) x desktop and phone, ~2 min
node tests/e2e/offline.cjs   # the real bundle on a mocked network: 27 scenarios, ~85 s
```

## Run

The client is fully static and calls the Avalon REST server directly at
`https://api.avalon.onl/api` (no same-origin `/api` proxy needed), so any static file
server works:

```
node tests/e2e/serve.cjs   # serves _build/default/bin on :8123
```

Then open `http://localhost:8123/`. Anonymous login and the Firestore listeners (the user,
lobby and role documents, which carry the live game and the stats) work directly against
the production Firebase project, and `api.avalon.onl` serves CORS
headers for allowed origins (`ocaml.avalon.onl`, `avalon.onl`, `localhost`,
`127.0.0.1` — the nginx map in georgyo/nix-conf), so the lobby/game REST calls work from
localhost too. Serving from an origin outside that list gets no
`Access-Control-Allow-Origin` back and the authenticated calls are blocked.

## Deploy

Every push to `master` publishes the Nix-built release bundle to GitHub Pages at
**https://ocaml.avalon.onl** (the `deploy-pages` job in `.github/workflows/nix.yml`; the
custom domain is configured in the repo's Pages settings). The REST API at
`api.avalon.onl` allows that origin in its CORS config (see georgyo/nix-conf,
`hosts/hydra/containers/avalon/default.nix`).

## Notes

- Built with the cont Bonsai API; the imperative Firebase listeners push snapshots into a
  single `Bonsai.Expert.Var` that drives the whole UI.
- The Firebase v13 modular SDK is not fetched at runtime: a vendored ES5 bundle
  (`extjs/firebase/vendor/firebase-shim.js`, rebuilt with `extjs/firebase/shim/build.sh`) is embedded
  ahead of the OCaml code in `main.bc.js` and exposes its exports on `globalThis.__fb`;
  if that global is missing the app shows an error instead of hanging on a spinner (it
  indicates a broken build, not a blocked CDN).
- Icons use the FontAwesome 6 web font (loaded via CDN in `index.html`, pinned with
  Subresource Integrity) instead of Vuetify's bundled icon sets; the original's few
  Material Design Icons are drawn with their FontAwesome counterparts.
- Browser support: Safari/iOS 17, Chrome/Edge 114, Firefox 125 or later. Every dialog
  and tooltip is a toplayer popover, so the Popover API sets the floor (ppx_css's
  constructable stylesheets need less). The startup script in `web/index.html` checks
  for both before it loads `main.bc.js`, and tells an older browser so instead of
  letting it freeze at the first dialog.
- The dev bundle is large and unminified; pass `--profile release` (e.g. `dune build
  --profile release bin/main.bc.js bin/index.html`) for an optimized build.
