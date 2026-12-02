# extjs/firebase/shim — vendored Firebase SDK bundle

`entry.mjs` imports the Firebase v13 modular functions that the OCaml binding modules
(`../app.ml`, `../auth.ml`, `../firestore.ml`) dispatch to by name through `Internal.call`
(`../internal.ml`), and exposes them on `globalThis.__fb`. One entry is not a plain re-export:
`getAuth` is a small wrapper around `initializeAuth` (IndexedDB then localStorage persistence, no
popup/redirect resolver), so the popup and redirect code is tree-shaken out. The build produces
`../vendor/firebase-shim.js` (committed), which `../dune` embeds into `main.bc.js` via
`(js_of_ocaml (javascript_files ...))` — the same way the bonsai_web_components bindings ship
their JS. The result: the SDK is present synchronously at startup, with **no gstatic CDN and no
runtime `import()`** (`Firebase.on_ready` just snapshots `globalThis.__fb`).

## Rebuild

```sh
cd extjs/firebase/shim
npm ci               # exactly what package-lock.json pins; this is what CI runs
npm run build        # -> ../vendor/firebase-shim.js  (commit the result)
```

Use `npm install` instead of `npm ci` only when you have changed `package.json` (for example to
bump `firebase`): `npm ci` refuses to run when the lock file is out of sync, while `npm install`
on an unchanged `package.json` may move the caret-ranged build tools and produce a bundle CI's
drift check cannot reproduce. Commit the updated `package-lock.json` with the rebuilt bundle.

Built with firebase 13.2.0, esbuild 0.28.2, @babel/preset-env 8.0.

## Why the build is more than `esbuild --bundle` (important)

js_of_ocaml parses and re-prints every file it embeds via `(javascript_files ...)`, and its
printer **mangles ES2015 generators** (`function*`/`yield`) into code that throws
`Unexpected strict mode reserved word` at runtime — the whole bundle then fails to load and the
page is blank. Firestore's realtime code is full of generators (esbuild also lowers `async` to
generators at its es2015 floor), so the embedded bundle must be **generator-free ES5**. esbuild
cannot target ES5, so `build.sh` does: esbuild bundle (es2015) → **babel → ES5** → prepend
`regenerator-runtime` (defines the global babel's lowered generators call) → esbuild minify.

This is the same shape as the Jane Street bindings' pre-babelled `for_ocaml_bindings.js`.

## When to rebuild

Whenever you change the import list in `entry.mjs` (i.e. you start calling a new free Firebase
function from `app.ml` / `auth.ml` / `firestore.ml` via `Internal.call`) or bump the pinned
`firebase` version in `package.json`. Methods on handles (`user.getIdToken`,
`snapshot.exists()`/`.data()`, the `onSnapshot` unsubscribe) need no import.

Dependabot opens monthly PRs for this directory and `extjs/temporal/shim` (grouped as
`shim-runtime` and `shim-build-tools` in `.github/dependabot.yml`). It only edits `package.json`
and `package-lock.json`, so a PR that changes the bundle fails the CI drift check until you check
out the PR branch, rebuild as above and commit `../vendor/firebase-shim.js`. When you re-vendor,
update the "Built with" line above; on a Firebase major bump also update the "Firebase v13"
strings in `CLAUDE.md`, `README.md`, `web/index.html`, `../firebase.mli`, `entry.mjs` and
`package.json`. CI only proves that the bundle matches the lock file and still loads, not that
auth and Firestore still behave — try sign-in and a lobby by hand before merging a runtime bump.
