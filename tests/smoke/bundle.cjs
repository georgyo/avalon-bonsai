// Network-free smoke test for the built client bundle. Plain Node, no dependencies.
//
//   node --check <main.bc.js> && node tests/smoke/bundle.cjs <main.bc.js>
//
// js_of_ocaml parses and re-prints the JS it embeds (the vendored Firebase and Temporal
// shims), and it can print a construct it does not understand into invalid JavaScript
// while still exiting 0. The whole bundle then fails to load and the deployed page is
// blank. This loads the bundle the way a browser would get as far as running it: the
// embedded shims execute first and publish their globals, then every OCaml module
// initializer runs, and finally the entry point dies on the first DOM access (there is
// no `document` here). So this proves the bundle parses and the shims survived the jsoo
// printer; it does not exercise the UI, and it will not catch a browser-specific failure.
//
// The flake runs it against the installed bundle (installCheckPhase in flake.nix), so CI
// refuses to build, and therefore to deploy, a bundle that fails it.
'use strict';

const path = require('path');

const bundle = process.argv[2];
if (!bundle) {
  console.error('usage: node tests/smoke/bundle.cjs <path/to/main.bc.js>');
  process.exit(2);
}

const failures = [];
const fail = (msg) => failures.push(msg);

// The free functions extjs/firebase/shim/entry.mjs publishes on globalThis.__fb and the
// OCaml bindings dispatch to by name. Update this list when entry.mjs gains or loses an
// export; extra exports are not an error here.
const FIREBASE_EXPORTS = [
  'doc',
  'getAuth',
  'getDoc',
  'getFirestore',
  'initializeApp',
  'onAuthStateChanged',
  'onSnapshot',
  'sendSignInLinkToEmail',
  'signInAnonymously',
  'signInWithEmailLink',
  'signOut',
];

// Load the bundle. The jsoo runtime may call process.exit from its fatal-exception path;
// turn that into a throw so it can neither kill this script nor make it pass by accident.
const realExit = process.exit;
let loadError;
process.exit = (code) => {
  throw new Error('the bundle called process.exit(' + code + ') while loading');
};
try {
  require(path.resolve(bundle));
} catch (e) {
  loadError = e;
} finally {
  process.exit = realExit;
}

// Any other error is expected: the entry point needs a DOM. Its text depends on the
// Bonsai and jsoo versions, so it is deliberately not matched.
if (loadError instanceof SyntaxError) {
  fail('the bundle does not parse: ' + loadError.message);
}

const fb = globalThis.__fb;
if (fb === null || typeof fb !== 'object') {
  fail('globalThis.__fb is missing: the embedded Firebase shim did not run');
} else {
  for (const name of FIREBASE_EXPORTS) {
    if (typeof fb[name] !== 'function') {
      fail('globalThis.__fb.' + name + ' is not a function (see extjs/firebase/shim/entry.mjs)');
    }
  }
}

const polyfill = globalThis.TemporalPolyfill;
if (polyfill === null || typeof polyfill !== 'object' || typeof polyfill.Temporal !== 'object') {
  fail('globalThis.TemporalPolyfill.Temporal is missing: the embedded Temporal shim did not run');
}

// Exercise a few local-only SDK paths, including a lowered async function (signOut): none
// of these touch the network. Bounded, because a broken promise chain would otherwise hang.
async function exerciseShims() {
  const app = fb.initializeApp(
    { projectId: 'smoke-test', apiKey: 'smoke-test', appId: 'smoke-test' },
    'smoke-test',
  );
  const ref = fb.doc(fb.getFirestore(app), 'a/b');
  if (ref.path !== 'a/b') fail('doc(db, "a/b").path is ' + JSON.stringify(ref.path));
  await fb.signOut(fb.getAuth(app));
  const { Temporal } = polyfill;
  const days = Temporal.PlainDate.from('2024-02-28').until('2024-03-01').days;
  if (days !== 2) fail('Temporal date arithmetic is wrong: got ' + days + ' days, expected 2');
}

function finish() {
  if (failures.length > 0) {
    for (const f of failures) console.error('FAIL: ' + f);
    if (loadError && !(loadError instanceof SyntaxError)) {
      console.error('(the bundle stopped loading with: ' + String(loadError).split('\n')[0] + ')');
    }
    // Explicit exit: Firebase leaves handles open.
    process.exit(1);
  }
  console.log('bundle smoke test passed: ' + bundle);
  process.exit(0);
}

if (failures.length > 0) {
  finish();
} else {
  const timeout = setTimeout(() => {
    fail('the embedded shims did not finish their local-only calls within 10 s');
    finish();
  }, 10000);
  exerciseShims()
    .catch((e) => fail('the embedded shims threw: ' + (e && e.stack ? e.stack : String(e))))
    .then(() => {
      clearTimeout(timeout);
      finish();
    });
}
