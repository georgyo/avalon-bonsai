// The scene harness's offline stand-in for everything the client talks to: the Firebase
// SDK exports the bindings in extjs/firebase dispatch through (globalThis.__fb) and the
// global fetch that src/api.ml and src/email_auth.ml call. Linked into the harness
// executable only (harness/dune), never into bin/main.bc.js.
//
// Nothing here opens a connection. Every call the UI attempts is appended to
// __harness.calls as { kind, name, ... } and then fails the way it would on a machine
// with no network, unless a test installs __harness.respond to answer it:
//
//   __harness.respond = function (call) {
//     if (call.name === "voteTeam") return { status: 200, body: {} };  // REST: an HTTP response
//     if (call.name === "signInAnonymously") return { error: "auth/too-many-requests" };
//     if (call.name === "sendSignInLinkToEmail") return {};            // SDK call: resolve
//   };                                                                 // undefined: offline
//
// The handler may also return a promise, e.g. one that never settles to hold a button in
// its in-flight state. A successful sign-in or REST call changes nothing on screen by
// itself: what is displayed is whatever model the current scene set.
//
// Keep this file to ES5 syntax (js_of_ocaml re-prints embedded JavaScript).

//Provides: avalon_harness_state
var avalon_harness_state = { calls: [], respond: null, auth: { currentUser: null } };

//Provides: avalon_harness_install
//Requires: avalon_harness_state
function avalon_harness_install(_unit) {
  var g = globalThis;
  var h = avalon_harness_state;

  // Record the call, then ask the test's handler (if any) what should happen.
  function attempt(call) {
    h.calls.push(call);
    return new Promise(function (resolve) {
      resolve(h.respond ? h.respond(call) : undefined);
    });
  }

  function firebaseError(code, message) {
    var e = new Error(message || "Firebase: Error (" + code + ").");
    e.name = "FirebaseError";
    e.code = code;
    return e;
  }

  function authCall(name, args, offline) {
    return attempt({ kind: "auth", name: name, args: args }).then(function (r) {
      if (r === undefined) r = offline;
      if (r && r.error) throw firebaseError(r.error, r.message);
      return {};
    });
  }

  var offline = { error: "auth/network-request-failed" };
  var sdk = {
    initializeApp: function (options) { return { options: options }; },
    getAuth: function () { return h.auth; },
    // The harness never signs anybody in or out: scenes set the model directly.
    onAuthStateChanged: function () { return function () {}; },
    signInAnonymously: function () { return authCall("signInAnonymously", {}, offline); },
    signInWithEmailLink: function (_auth, email, link) {
      return authCall("signInWithEmailLink", { email: email, link: link }, offline);
    },
    sendSignInLinkToEmail: function (_auth, email, settings) {
      return authCall("sendSignInLinkToEmail", { email: email, settings: settings }, offline);
    },
    // Signing out is local in the real SDK, so it succeeds offline too.
    signOut: function () { return authCall("signOut", {}, {}); },
    getFirestore: function () { return {}; },
    doc: function (_db) {
      return { path: Array.prototype.slice.call(arguments, 1).join("/") };
    },
    // Listeners never fire and one-shot reads fail as they do offline.
    onSnapshot: function (ref) {
      h.calls.push({ kind: "firestore", name: "onSnapshot", path: ref.path });
      return function () {};
    },
    getDoc: function (ref) {
      h.calls.push({ kind: "firestore", name: "getDoc", path: ref.path });
      return Promise.reject(
        firebaseError("unavailable", "Failed to get document because the client is offline."));
    }
  };
  // A binding added to extjs/firebase without a fake here should fail by name, not as
  // "undefined is not a function" somewhere inside the bindings.
  g.__fb = new g.Proxy(sdk, {
    get: function (target, name) {
      if (name in target || typeof name !== "string") return target[name];
      throw new Error(
        "harness/fake_backend.js has no fake for the Firebase SDK function \"" + name + "\"");
    }
  });

  g.fetch = function (input, init) {
    var url = String(input && input.url ? input.url : input);
    var body = init && init.body !== undefined ? init.body : null;
    if (typeof body === "string") {
      try { body = JSON.parse(body); } catch (e) { /* keep the raw string */ }
    }
    var call = {
      kind: "fetch",
      name: url.split(/[?#]/)[0].split("/").pop(),
      url: url,
      method: (init && init.method) || "GET",
      body: body
    };
    return attempt(call).then(function (r) {
      if (r === undefined) throw new TypeError("Failed to fetch (the scene harness is offline)");
      return new g.Response(r.body === undefined ? "" : JSON.stringify(r.body), {
        status: r.status || 200,
        statusText: r.statusText || "",
        headers: { "content-type": "application/json" }
      });
    });
  };

  g.__harness = h;
  return 0;
}

// Called on every scene change: forget the previous scene's calls and handler, and set
// the signed-in user (null uid: signed out; uid and email arrive as JS strings or null).
// With a user, REST actions get as far as fetch; without one src/api.ml stops at
// "Not signed in".
//Provides: avalon_harness_reset
//Requires: avalon_harness_state
function avalon_harness_reset(uid, email) {
  var h = avalon_harness_state;
  h.calls.length = 0;
  h.respond = null;
  h.auth.currentUser =
    uid === null
      ? null
      : {
          uid: uid,
          email: email,
          displayName: null,
          getIdToken: function () { return Promise.resolve("harness-id-token"); }
        };
  return 0;
}
