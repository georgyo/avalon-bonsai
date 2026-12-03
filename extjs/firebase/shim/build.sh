#!/usr/bin/env bash
# Build the vendored Firebase SDK bundle -> ../vendor/firebase-shim.js (commit the result).
#
# Pipeline (the local node_modules/.bin is prepended to PATH below, so direct invocation
# uses the pinned esbuild/babel from package-lock.json, never global versions):
#   1. esbuild bundles the modular SDK entry into one es2015 IIFE.
#   2. babel transpiles it to ES5 — js_of_ocaml's embedded-JS printer mangles ES2015
#      generators (function*/yield) into invalid strict-mode code, so the bundle that gets
#      baked into main.bc.js via (js_of_ocaml (javascript_files ...)) MUST be generator-free.
#      Babel 8 inlines the regenerator helper its lowered generators call, so the output is
#      self-contained: there is no regenerator-runtime global to provide.
#   3. esbuild minifies it with the target pinned to ES5. Without --target the minifier
#      assumes esnext and rewrites babel's ES5 back into newer syntax (`??`, `?.`,
#      `catch {`, template literals); with it, esbuild keeps the output ES5 and fails on
#      anything it cannot lower.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$PWD/node_modules/.bin:$PATH"
out=../vendor/firebase-shim.js
mkdir -p .build
esbuild entry.mjs --bundle --format=iife --target=es2015 --outfile=.build/step1.js \
  --metafile=.build/meta.json
babel --config-file ./.babelrc.json .build/step1.js -o .build/step2.js
esbuild .build/step2.js --minify --target=es5 --outfile="$out"
# Nothing provides a regeneratorRuntime global, so a babel that went back to calling one
# would only fail in the browser, the first time an async SDK path ran. A generator that
# survived would break the embedded bundle outright (see step 2). Fail here instead.
if grep -qE 'regeneratorRuntime|function ?\*' "$out"; then
  echo "error: $out references regeneratorRuntime or contains a generator function" >&2
  exit 1
fi
echo "built extjs/firebase/vendor/firebase-shim.js ($(wc -c < "$out") bytes)"
# The licence notices of everything bundled above (commit the result too). The metafile
# from step 1 says which packages those are; see extjs/third-party-notices.mjs.
node ../../third-party-notices.mjs .build/meta.json .build/step1.js .build/step2.js \
  ../vendor/firebase-shim.LICENSES.txt
