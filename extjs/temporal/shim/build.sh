#!/usr/bin/env bash
# Build the vendored Temporal polyfill bundle -> ../vendor/temporal-shim.js (commit the
# result). Same pipeline as extjs/firebase/shim/build.sh, for the same reason: the bundle is
# embedded into main.bc.js via (js_of_ocaml (javascript_files ...)), and js_of_ocaml's
# embedded-JS printer mangles ES2015 generators into invalid strict-mode code, so the
# output MUST be generator-free ES5.
#   1. esbuild bundles the polyfill entry into one es2015 IIFE.
#   2. babel transpiles it to ES5 (any regenerator helper it needs is inlined).
#   3. esbuild minifies it with the target pinned to ES5, so the minifier cannot rewrite
#      babel's output back into newer syntax and fails on anything it cannot lower.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$PWD/node_modules/.bin:$PATH"
out=../vendor/temporal-shim.js
mkdir -p .build
esbuild entry.mjs --bundle --format=iife --target=es2015 --outfile=.build/step1.js \
  --metafile=.build/meta.json
babel --config-file ./.babelrc.json .build/step1.js -o .build/step2.js
esbuild .build/step2.js --minify --target=es5 --outfile="$out"
# Same guard as extjs/firebase/shim/build.sh: nothing provides a regeneratorRuntime global,
# and a surviving generator would break the embedded bundle.
if grep -qE 'regeneratorRuntime|function ?\*' "$out"; then
  echo "error: $out references regeneratorRuntime or contains a generator function" >&2
  exit 1
fi
echo "built extjs/temporal/vendor/temporal-shim.js ($(wc -c < "$out") bytes)"
# The licence notices of everything bundled above (commit the result too); see
# extjs/third-party-notices.mjs.
node ../../third-party-notices.mjs .build/meta.json .build/step1.js .build/step2.js \
  ../vendor/temporal-shim.LICENSES.txt
