# extjs/firebase/shim — vendored Firebase SDK bundle

`entry.mjs` imports the exact Firebase v13 modular functions the OCaml bindings in
`../firebase.ml` call and re-exports them on `globalThis.__fb`. The build produces
`../vendor/firebase-shim.js` (committed), which `../dune` embeds into `main.bc.js` via
`(js_of_ocaml (javascript_files ...))` — the same way the bonsai_web_components bindings ship
their JS. The result: the SDK is present synchronously at startup, with **no gstatic CDN and no
runtime `import()`** (`Firebase.on_ready` just snapshots `globalThis.__fb`).

## Rebuild

```sh
cd extjs/firebase/shim
npm ci               # the pinned toolchain from package-lock.json, as CI uses
npm run build        # -> ../vendor/firebase-shim.js  (commit the result)
```

Built with firebase 13.2.0, esbuild 0.28.2, @babel/preset-env 8.0.

## Why the build is more than `esbuild --bundle` (important)

js_of_ocaml parses and re-prints every file it embeds via `(javascript_files ...)`, and its
printer **mangles ES2015 generators** (`function*`/`yield`) into code that throws
`Unexpected strict mode reserved word` at runtime — the whole bundle then fails to load and the
page is blank. Firestore's realtime code is full of generators (esbuild also lowers `async` to
generators at its es2015 floor), so the embedded bundle must be **generator-free ES5**. esbuild
cannot lower generators (or classes, or `let`/`const`) to ES5, so `build.sh` does: esbuild
bundle (es2015) → **babel → ES5** → `esbuild --minify --target=es5`.

Two details keep that true:

- Babel 8 inlines the regenerator helper that its lowered generators call, so the bundle is
  self-contained. Nothing provides a `regeneratorRuntime` global, and `build.sh` fails if the
  output mentions one (or still contains a `function*`).
- The minify step pins `--target=es5`. Left at esbuild's default (esnext), the minifier rewrites
  babel's ES5 back into newer syntax (`??`, `?.`, `catch {`, template literals); with the target
  pinned it keeps the output ES5 and errors on anything it cannot lower.

This is the same shape as the Jane Street bindings' pre-babelled `for_ocaml_bindings.js`.

## When to rebuild

Whenever you change the import list in `entry.mjs` (i.e. you start calling a new free Firebase
function from `firebase.ml`) or bump the pinned `firebase` version in `package.json`. Methods on
handles (`user.getIdToken`, `snapshot.exists()`/`.data()`, the `onSnapshot` unsubscribe) need no
import.

The bindings look each function up by name at run time (`Internal.call "signOut"`), so the
compiler cannot tell when a binding has no matching export. `npm run check`
(`check-exports.cjs`) can: it loads the built bundle and fails if a name passed to
`Internal.call` in `../*.ml` is not a function on `globalThis.__fb`, or if `entry.mjs` exports
something no binding calls. CI runs it after the re-vendoring check.
