// Checks that the vendored bundle and the OCaml bindings agree on the SDK functions.
//
// The bindings dispatch by string: `Internal.call "<name>" args` looks `<name>` up on
// globalThis.__fb, which entry.mjs populates. Nothing in the OCaml build ties the two
// lists together, so a binding without a matching export compiles fine and only throws
// "undefined is not a function" the first time that code path runs in a browser. This
// script fails instead, for either direction of drift:
//   - a name some ../*.ml passes to Internal.call that is not a function on __fb;
//   - an __fb export that no binding calls (dead weight in the bundle).
//
// Run with `npm run check` (CI does, right after proving ../vendor/firebase-shim.js is
// what entry.mjs builds to). It loads the built bundle, so rebuild first if you changed
// entry.mjs.
"use strict";
const fs = require("fs");
const path = require("path");

const bindingsDir = path.join(__dirname, "..");
const bundle = path.join(bindingsDir, "vendor", "firebase-shim.js");

const errors = [];

// The bundle is a browser IIFE, but evaluating it only defines things and assigns
// globalThis.__fb, so it loads in plain Node.
require(bundle);
const exported = globalThis.__fb;
if (exported == null) {
  console.error("error: vendor/firebase-shim.js did not set globalThis.__fb");
  process.exit(1);
}

// name -> the binding files that call it. internal.ml defines `call`; it is not a caller.
const used = new Map();
const bindingFiles = fs
  .readdirSync(bindingsDir)
  .filter((f) => f.endsWith(".ml") && f !== "internal.ml")
  .sort();
for (const file of bindingFiles) {
  const source = fs.readFileSync(path.join(bindingsDir, file), "utf8");
  // \s+ spans newlines: ocamlformat puts the name on the line after `Internal.call` when
  // the argument array is long.
  const literal = [...source.matchAll(/\bInternal\.call\s+"([^"]+)"/g)];
  const any = [...source.matchAll(/\bInternal\.call\b/g)];
  if (any.length !== literal.length) {
    errors.push(
      `${file}: ${any.length - literal.length} use(s) of Internal.call without a ` +
        "string-literal name right after it; this check cannot see which export they need",
    );
  }
  for (const match of literal) {
    used.set(match[1], [...(used.get(match[1]) ?? []), file]);
  }
}

// Guards against the check going vacuous, e.g. after an `open Internal` refactor.
if (used.size === 0) {
  errors.push("found no Internal.call sites in ../*.ml; has the binding layout changed?");
}

for (const [name, files] of [...used].sort()) {
  if (typeof exported[name] !== "function") {
    errors.push(
      `${[...new Set(files)].join(", ")} calls "${name}", which is not a function on ` +
        "globalThis.__fb; add it to shim/entry.mjs and rebuild",
    );
  }
}
for (const name of Object.keys(exported).sort()) {
  if (!used.has(name)) {
    errors.push(
      `shim/entry.mjs exports "${name}", which no binding calls; remove it and rebuild`,
    );
  }
}

if (errors.length > 0) {
  for (const error of errors) console.error(`error: ${error}`);
  process.exit(1);
}
console.log(`ok: ${used.size} Firebase SDK functions; bindings and bundle agree`);
