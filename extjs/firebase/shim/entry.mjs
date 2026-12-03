// Entry point for the vendored Firebase v13 modular SDK bundle.
//
// esbuild bundles exactly these imports (plus their transitive deps) into one minified IIFE
// and we expose them on globalThis.__fb, which the js_of_ocaml bindings (../app.ml,
// ../auth.ml, ../firestore.ml) dispatch through (see `call`/`on_ready` in ../internal.ml).
// The built artifact (../vendor/firebase-shim.js) is embedded directly into main.bc.js via
// `(js_of_ocaml (javascript_files ...))` in ../dune, so the SDK is present synchronously at
// startup — no gstatic CDN, no runtime `import()`.
//
// This list must match the free functions the binding modules pass to `call`, in both
// directions; `npm run check` (check-exports.cjs, also run by CI) fails on a binding with no
// export here or an export no binding uses. Methods on handles (e.g. user.getIdToken,
// snapshot.exists/data) need no import. Rebuild after changing it:
// `npm ci && npm run build && npm run check`.
import { initializeApp } from "firebase/app";
import {
  initializeAuth,
  indexedDBLocalPersistence,
  browserLocalPersistence,
  onAuthStateChanged,
  signInAnonymously,
  signInWithEmailLink,
  sendSignInLinkToEmail,
  signOut,
} from "firebase/auth";
import { getFirestore, doc, onSnapshot, getDoc } from "firebase/firestore";

// The app only uses anonymous + email-link sign-in, so use initializeAuth with
// popupRedirectResolver undefined instead of getAuth: tree-shakes the popup/redirect
// machinery out of the bundle. The reCAPTCHA Enterprise code stays: sign-in and
// sendSignInLinkToEmail go through it, and should the Firebase project ever enforce
// reCAPTCHA, it loads Google's reCAPTCHA script at run time (see the note on the
// Content-Security-Policy in web/index.html). Exposed under the name "getAuth" with
// the same (app) -> Auth signature so the OCaml bindings need no changes; lazily
// initializes once per app and returns the cached instance thereafter.
const authByApp = new Map();
function getAuth(app) {
  let auth = authByApp.get(app);
  if (auth === undefined) {
    auth = initializeAuth(app, {
      persistence: [indexedDBLocalPersistence, browserLocalPersistence],
      popupRedirectResolver: undefined,
    });
    authByApp.set(app, auth);
  }
  return auth;
}

globalThis.__fb = {
  initializeApp,
  getAuth,
  onAuthStateChanged,
  signInAnonymously,
  signInWithEmailLink,
  sendSignInLinkToEmail,
  signOut,
  getFirestore,
  doc,
  onSnapshot,
  getDoc,
};
