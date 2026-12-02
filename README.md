# Avalon — OxCaml Bonsai client

A port of the [avalon](../avalon) Vue 3 + Vuetify + Firebase **client** into an
[OxCaml](https://oxcaml.org) [Bonsai](https://github.com/janestreet/bonsai) web app
(client side only). It talks to the same real backend: Firebase Auth (anonymous +
email-link), Firestore real-time listeners, and the REST server at
`https://api.avalon.onl/api`.

## Layout

```
src/core/    avalon_core — pure, JS-free game logic (util, types, avalonlib, game,
             analysis): roles, derived state, achievements. This is the unit-tested library.
src/         avalon — the js_of_ocaml / Bonsai client:
  ffi          low-level js_of_ocaml helpers (fetch, promises, window/location)
  parse        Firestore JS objects -> typed model
  api          REST client (POST /api/*)
  toast        imperative toast (replaces vue-toastification)
  state        reactive store: Model in a Bonsai.Expert.Var; Firebase listeners + actions
  style        co-located component CSS via ppx_css (replaces Vuetify's styles)
  view         all UI components in Vdom (replaces the Vuetify components)
extjs/firebase/  firebase — typed bindings to the Firebase v13 modular SDK
extjs/temporal/  temporal_shim — vendored Temporal polyfill (core's jsoo timezone loader
               needs it on browsers without native Temporal, i.e. Safari/iOS)
test/        avalon_tests — inline_test suites over avalon_core
bin/
  main.ml             entry point
web/
  index.html          loads the Roboto and FontAwesome fonts, the global CSS, and the bundle
```

## Prerequisites

- opam switch `5.4.0+ox` (the OxCaml compiler) with `bonsai_web` installed:
  ```
  opam install bonsai_web
  ```

## Build

```
eval $(opam env --switch=5.4.0+ox)
dune build                 # everything, or:
dune build bin/main.bc.js  # just the client bundle
```

Outputs to `_build/default/bin/`: `index.html` and `main.bc.js`. The styles are injected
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

The opam solver's resolution is materialized into the committed `package-defs.json`. After
bumping the opam repo flake inputs, regenerate it (this re-runs the solver and re-pins the
git sources of the result):

```
nix run .#update-package-defs
```

That also refreshes `package-defs.lock`, which records the opam repo revs the resolution
was generated against; CI fails if `flake.lock` moved them without a re-materialization.

CI (`.github/workflows/nix.yml`) builds the flake, after fast drift checks (the vendored
Firebase and Temporal shims, `package-defs.lock`) and a `nix fmt` no-op check.

Notes on the flake:

- opam-nix is the `georgyo/opam-nix` fork (branch `dev`, pinned by rev in `flake.lock`).
  It adds what this build needs over upstream: batched opam2json conversion (a much
  faster re-materialization), a `resolveArgs.solver-timeout` knob, and the
  `opam-nix-pin-git-refs` script, which pins any git source naming a
  branch instead of a commit — pure evaluation cannot fetch those. Nothing needs it today,
  so it runs as a guard: an opam repo bump that reintroduces such a source is caught by
  CI's `--check` rather than breaking the build. It also records which repositories a
  resolution was materialized against, but that check is disabled: opam-nix compares
  store paths, and Determinate Nix (CI) and upstream Nix (local) produce different ones
  for identical content, so `package-defs.lock` remains the staleness guard.
- The nix devShell intentionally does **not** include `ocamlformat` or `ocaml-lsp`: they
  would require re-materializing the resolution with OxCaml-patched versions. Use the
  opam switch for those tools.
- `aarch64-linux` is declared in the flake but not built in CI — a second cold OxCaml
  build would not fit the 10 GB Actions cache. Use an arm runner plus a real binary cache
  (e.g. Cachix) if needed.

## Test

The pure game logic (`avalon_core`) is covered by inline tests:

```
dune runtest test     # or `dune runtest` for everything
```

## Run

The client is fully static and calls the Avalon REST server directly at
`https://api.avalon.onl/api` (no same-origin `/api` proxy needed), so any static file
server works:

```
node tests/e2e/serve.cjs   # serves _build/default/bin on :8123
```

Then open `http://localhost:8123/`. Anonymous login, the lobby list, and live stats work
directly against the production Firebase project, and `api.avalon.onl` serves CORS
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
