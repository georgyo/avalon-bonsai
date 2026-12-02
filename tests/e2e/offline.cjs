// Offline tests of the real client bundle's sign-in and pre-lobby flows.
//
// Unlike fixture.cjs (the scene harness, with a faked SDK), this drives the bundle that
// gets deployed, with the real Firebase SDK inside it, and mocks the network underneath:
// the Firebase Auth REST endpoints, the game server's REST API, the mailcheck lookup and
// Firestore's Listen stream (firestore.cjs) are answered per scenario. That covers what
// neither the unit tests nor the live play.cjs run can: error surfacing, spinners being
// released, the loading and connection-problem screens, and the exact requests the
// client sends. Nothing reaches a real service, and the run fails if the page tries (see
// hermetic.cjs).
//
// The Firestore stand-in serves the user and global-stats documents a scenario sets up;
// a lobby document it never answers. So everything past "create/join a lobby" (the lobby
// itself, a game) is out of reach here: the scene harness covers how those screens
// render, play.cjs how they behave end to end.
//
// Usage:
//   dune build --profile release bin/main.bc.js bin/index.html
//   PLAYWRIGHT=/path/to/playwright node tests/e2e/offline.cjs
//
// Environment (plus PLAYWRIGHT, BROWSER, BROWSER_PATH: see hermetic.cjs):
//   BUNDLE_DIR  the built client (default: ../../_build/default/bin); `nix build` users
//               can point it at ./result
//   ONLY        regular expression; run only the scenarios whose name matches
//   VERBOSE=1   log every Firestore request and the stand-in's answers
//
// The mocks speak Firebase Auth's private REST protocol (identitytoolkit v1), handing the
// SDK unsigned tokens, and Firestore's WebChannel framing. An SDK upgrade can therefore
// break this suite without the app being wrong; when that happens, fix the mocks in
// [answerAuth] or firestore.cjs.

const path = require('path');
const { isDeepStrictEqual } = require('util');
const { launch, watchErrors, runTests, until } = require('./hermetic.cjs');
const { firestore } = require('./firestore.cjs');

const BUNDLE_DIR = process.env.BUNDLE_DIR || path.join(__dirname, '../../_build/default/bin');
const WEB_DIR = path.join(__dirname, '../../web');
const ONLY = process.env.ONLY ? new RegExp(process.env.ONLY) : null;
const TIMEOUT = 5000;
// Signing in takes a few round trips through the Auth, game server and Firestore mocks;
// the first in a fresh browser context also has the SDKs start up.
const SIGN_IN_TIMEOUT = 15000;
// How long the client waits for its user document before it gives up and says so:
// State.connect_grace_ms, plus State.connect_get_doc_deadline_ms when Firestore takes the
// stalled stream for a live one, and some slack.
const PROFILE_GIVE_UP = 15000;
const PROFILE_GIVE_UP_STALLED = 25000;
const WATCHDOG_SLACK = 5000;
// How long the loading screen is up before it offers a way out (View.loading_patience).
const LOADING_PATIENCE = 5000;
const API = 'api.avalon.onl';
const AUTH = 'identitytoolkit.googleapis.com';
const MAILCHECK = 'api.mailcheck.ai';
const FIRESTORE = 'firestore.googleapis.com';
const CORS = { 'access-control-allow-origin': '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' };

// ---- the mocked backend ----

const b64 = o => Buffer.from(JSON.stringify(o)).toString('base64url');
// An ID token the SDK accepts: it only decodes the payload, the signature is the server's
// business.
function idToken(uid, provider) {
  const now = Math.floor(Date.now() / 1000);
  return `${b64({ alg: 'none', typ: 'JWT' })}.${b64({ iat: now, exp: now + 3600, auth_time: now, sub: uid, user_id: uid, firebase: { sign_in_provider: provider } })}.unsigned`;
}
const uidOf = token => JSON.parse(Buffer.from(token.split('.')[1], 'base64url')).sub;
const EMAIL_UID = 'uid-email';
const EMAIL = 'alice@example.com';

// What Firestore holds unless a scenario says otherwise: no user documents (a first-time
// player, before /api/login has created one), no global stats, and lobbies that are never
// answered (see the header).
const defaultDoc = path => (/^users\/[^/]+$/.test(path) || path === 'stats/global' ? null : undefined);
// A [docs] value: the document stays pending until the scenario calls release(path, doc).
const HELD = Symbol('held');

// A scenario's world. [api] and [mailcheck] decide how the game server and the mailcheck
// lookup answer: return { status, json } or { status, body } to respond, 'abort' for a
// network failure ([api] may also return a promise of one, to answer late). [emailLink] is the Auth error code for a refused sign-in link. [docs]
// maps document paths to what Firestore holds there (see firestore.cjs: the fields, null
// for none, undefined to never answer, or HELD), over [defaultDoc]; with [firestore]
// 'down' it cannot be reached at all. [origin] is the page's.
function world({ api = {}, mailcheck, emailLink, docs = {}, firestore: firestoreState } = {}, origin) {
  const requests = [];   // every request to a mocked or blocked host: { host, name, method, body, headers }
  let anonymous = 0;
  const held = new Map();   // path -> resolve, for HELD documents
  const store = firestore({
    origin,
    lookup: path => {
      const doc = path in docs ? docs[path] : defaultDoc(path);
      return doc === HELD ? new Promise(resolve => held.set(path, resolve)) : doc;
    },
  });
  const reply = (route, r) => {
    if (r === 'abort') return route.abort('connectionfailed');
    const json = r.json !== undefined;
    return route.fulfill({ status: r.status || 200, headers: CORS, contentType: json ? 'application/json' : 'text/plain', body: json ? JSON.stringify(r.json) : (r.body || '') });
  };
  const answerAuth = (route, name, body) => {
    const session = (uid, provider, extra) => ({ kind: 'identitytoolkit#response', idToken: idToken(uid, provider), refreshToken: 'refresh-' + uid, expiresIn: '3600', localId: uid, ...extra });
    switch (name) {
      case 'accounts:signUp': return reply(route, { json: session('uid-anon-' + (++anonymous), 'anonymous') });
      case 'accounts:signInWithEmailLink':
        if (emailLink) return reply(route, { status: 400, json: { error: { code: 400, message: emailLink } } });
        return reply(route, { json: session(EMAIL_UID, 'password', { email: EMAIL }) });
      case 'accounts:lookup': {
        const uid = uidOf(body.idToken);
        const now = String(Date.now());
        return reply(route, { json: { users: [{ localId: uid, email: uid === EMAIL_UID ? EMAIL : undefined, emailVerified: uid === EMAIL_UID, lastLoginAt: now, createdAt: now, providerUserInfo: [] }] } });
      }
      case 'accounts:sendOobCode': return reply(route, { json: { email: body.email } });
      default: return false;   // an endpoint these tests do not expect: reported as a leak
    }
  };
  // The request interceptor handed to hermetic.cjs: true once the request is dealt with.
  const intercept = async (route, url) => {
    const request = route.request();
    const name = url.pathname.split('/').pop();
    let body = request.postData();
    try { body = JSON.parse(body); } catch { /* not JSON */ }
    const seen = { host: url.hostname, name, method: request.method(), body, headers: request.headers() };
    const mocked = [AUTH, API, MAILCHECK].includes(url.hostname);
    let done;
    if (mocked && request.method() === 'OPTIONS') {
      done = route.fulfill({ status: 204, headers: CORS });   // a CORS preflight, where the browser shows it
    } else if (url.hostname === AUTH) {
      done = answerAuth(route, name, body);
    } else if (url.hostname === API && url.pathname.startsWith('/api/')) {
      // login is called on every sign-in; scenarios only care about it when they say so
      const handler = api[name] || (name === 'login' ? () => ({ json: {} }) : null);
      done = handler ? Promise.resolve(handler(body)).then(r => reply(route, r)) : false;
    } else if (url.hostname === MAILCHECK && mailcheck) {
      done = reply(route, mailcheck(name));
    } else if (url.hostname === FIRESTORE && firestoreState !== 'down') {
      seen.name = url.pathname.split('/')[2] || name;   // the RPC, e.g. Listen
      done = store.handle(route, url);
    } else if (url.hostname === FIRESTORE || url.href.startsWith('https://www.google.com/images/cleardot.gif')) {
      // Firestore out of reach: listeners never deliver. (The second URL is the
      // connectivity probe the SDK's transport makes when its stream fails.)
      done = route.abort('connectionfailed');
    } else {
      return false;
    }
    if (done === false) return false;
    requests.push(seen);   // before the answer: a held one may take a while
    // A handler may also decline asynchronously (the Firestore stand-in's is async, so
    // it declines with a promise of false); such a request is a leak too.
    if ((await done) !== false) return true;
    requests.splice(requests.indexOf(seen), 1);
    return false;
  };
  return {
    intercept,
    requests,
    firestore: store,
    sent: (host, name) => requests.filter(r => r.host === host && r.name === name && r.method !== 'OPTIONS'),
    // answer a HELD document, once the client has asked for it
    release: async (path, doc) => {
      await until(`a listen to ${path}`, () => held.has(path), TIMEOUT);
      held.get(path)(doc);
    },
  };
}

// ---- driving the page ----

class App {
  constructor(page, backend) { this.page = page; this.backend = backend; }
  text(text) { return this.page.getByText(text).locator('visible=true'); }
  exact(text) { return this.page.getByText(text, { exact: true }).locator('visible=true'); }
  button(name) { return this.page.getByRole('button', { name }).locator('visible=true'); }
  get inlineError() { return this.page.locator('[class*="field_error"]').locator('visible=true'); }
  get nameField() { return this.page.locator('input[placeholder="Your Name"]'); }
  get emailField() { return this.page.locator('input[type="email"]'); }
  get loading() { return this.page.getByRole('progressbar', { name: 'Loading Avalon' }).locator('visible=true'); }

  async shown(locator, what, timeout = TIMEOUT) {
    await locator.first().waitFor({ state: 'visible', timeout }).catch(() => { throw new Error(`expected ${what} to be visible`); });
  }
  async sees(text, timeout = TIMEOUT) { await this.shown(this.text(text), `text "${text}"`, timeout); }
  // exactly [n] requests [name] reached [host], and it stays that way for a moment
  async sent(host, name, n = 1) {
    const count = () => this.backend.sent(host, name).length;
    await until(`${n} x ${name} request`, () => count() >= n, TIMEOUT).catch(e => { throw new Error(`${e.message} (saw ${count()})`); });
    await this.page.waitForTimeout(300);
    if (count() !== n) throw new Error(`expected ${n} x ${name} request, saw ${count()}`);
    return this.backend.sent(host, name);
  }
  notSent(host, name) {
    const got = this.backend.sent(host, name);
    if (got.length) throw new Error(`expected no ${name} request, saw ${got.length}`);
  }

  // Sign in as a guest; by default, wait for the lobby selection screen.
  async signInAnonymously({ landing = true } = {}) {
    await this.shown(this.exact('Anonymous'), 'the login screen', SIGN_IN_TIMEOUT);
    await this.exact('Anonymous').click();
    await this.exact('Login').click();
    if (landing) await this.shown(this.button('Create Lobby'), 'the lobby selection screen', SIGN_IN_TIMEOUT);
  }
  // The lobby selection screen is not up, nor the login screen.
  async notLanded(where) {
    if (await this.button('Create Lobby').count()) throw new Error(`${where}: the lobby selection screen is shown`);
    if (await this.exact('Anonymous').count()) throw new Error(`${where}: the login screen is shown`);
  }
  // Firestore has been asked to listen to [path].
  async listening(path) {
    await until(`a listen to ${path}`, () => this.backend.firestore.paths().includes(path), TIMEOUT)
      .catch(e => { throw new Error(`${e.message} (listened to: ${this.backend.firestore.paths().join(', ') || 'nothing'})`); });
  }
  async submitEmail(address) {
    await this.shown(this.emailField, 'the login screen', SIGN_IN_TIMEOUT);
    await this.emailField.fill(address);
    await this.exact('Login').click();
  }
  // Fill in a name and press Create Lobby; resolves once the request has been answered.
  async createLobby(name) {
    await this.nameField.fill(name);
    await this.button('Create Lobby').click();
    await this.sent(API, 'createLobby');
  }
}

// ---- the scenarios ----

// A scenario is { name, run(app) } plus, optionally: [world] (see above), [path] (the URL
// to open), [waitUntil] (the page.goto option), [context] (browser context options),
// [setup(page)] (runs before the page is opened) and [expectErrors] (a regular
// expression: page errors it provokes on purpose).

// Serve [body] (or [status]) as the bundle, in place of the real one.
const fakeBundle = ({ status = 200, body = '' }) => page =>
  page.route(url => url.pathname === '/main.bc.js', route => route.fulfill({ status, contentType: 'application/javascript', body }));
const BOOT_FAILED = 'Avalon failed to start';

const SCENARIOS = [
  { name: 'anonymous sign-in reaches lobby selection with a single /api/login',
    run: async app => {
      await app.signInAnonymously();
      const [login] = await app.sent(API, 'login');
      if (!isDeepStrictEqual(login.body, { email: null })) throw new Error(`unexpected /api/login body ${JSON.stringify(login.body)}`);
      const [signUp] = await app.sent('identitytoolkit.googleapis.com', 'accounts:signUp');
      if (uidOf(login.headers['x-avalon-auth']) !== 'uid-anon-1' || !signUp) throw new Error('/api/login did not carry the signed-in user\'s ID token in X-Avalon-Auth');
      await app.shown(app.button('Logout'), 'the Logout button');
    } },

  { name: 'logout returns to the login screen',
    run: async app => {
      await app.signInAnonymously();
      await app.button('Logout').click();
      await app.shown(app.exact('Anonymous'), 'the login screen');
      await app.shown(app.exact('Login'), 'the Login button');
      if (await app.button('Create Lobby').count()) throw new Error('the lobby selection screen is still shown');
    } },

  { name: 'create lobby: a server refusal is shown and the form recovers',
    world: { api: { createLobby: () => ({ status: 400, json: { message: 'Invalid username' } }) } },
    run: async app => {
      await app.signInAnonymously();
      await app.createLobby('ALICE');
      await app.sees('Invalid username');
      await until('Create Lobby to be enabled again', () => app.button('Create Lobby').isEnabled());
      await until('Join Lobby to be enabled again', () => app.button('Join Lobby').isEnabled());
      const [request] = app.backend.sent(API, 'createLobby');
      if (!isDeepStrictEqual(request.body, { name: 'ALICE' })) throw new Error(`unexpected /api/createLobby body ${JSON.stringify(request.body)}`);
    } },

  { name: 'create lobby: an error without a message still shows one',
    world: { api: { createLobby: () => ({ status: 500, json: {} }) } },
    run: async app => {
      await app.signInAnonymously();
      await app.createLobby('ALICE');
      await app.shown(app.inlineError, 'an inline error');
      if (!(await app.inlineError.first().innerText()).trim()) throw new Error('the inline error is empty');
      await until('Create Lobby to be enabled again', () => app.button('Create Lobby').isEnabled());
    } },

  { name: 'create lobby: a non-JSON error response still shows a message',
    world: { api: { createLobby: () => ({ status: 502, body: '<html>Bad Gateway</html>' }) } },
    run: async app => {
      await app.signInAnonymously();
      await app.createLobby('ALICE');
      await app.shown(app.inlineError, 'an inline error');
      if (!(await app.inlineError.first().innerText()).trim()) throw new Error('the inline error is empty');
      await until('Create Lobby to be enabled again', () => app.button('Create Lobby').isEnabled());
    } },

  { name: 'create lobby: a network failure is shown and the form recovers',
    world: { api: { createLobby: () => 'abort' } },
    run: async app => {
      await app.signInAnonymously();
      await app.createLobby('ALICE');
      await app.shown(app.inlineError, 'an inline error');
      await until('Create Lobby to be enabled again', () => app.button('Create Lobby').isEnabled());
    } },

  { name: 'create lobby: success releases the button',
    world: { api: { createLobby: body => ({ json: { lobby: 'XKQ', name: body.name } }) } },
    run: async app => {
      await app.signInAnonymously();
      await app.createLobby('ALICE');
      // Whatever the client shows while it waits for the lobby document (which never
      // arrives here), it must not be a Create Lobby button stuck on its spinner.
      const create = app.button('Create Lobby');
      await until('the Create Lobby spinner to clear', async () => (await create.count()) === 0 || create.first().isEnabled());
      await app.page.waitForTimeout(500);
      app.notSent(API, 'joinLobby');
      if (app.backend.sent(API, 'createLobby').length !== 1) throw new Error('createLobby was sent more than once');
    } },

  { name: 'join lobby: a server refusal is shown and the form recovers',
    world: { api: { joinLobby: () => ({ status: 404, json: { message: 'No such lobby' } }) } },
    run: async app => {
      await app.signInAnonymously();
      await app.nameField.fill('BOB');
      await app.button('Join Lobby').click();
      await app.page.locator('input[placeholder="Lobby"]').fill('xkq');
      await app.button('Join Lobby').click();
      const [request] = await app.sent(API, 'joinLobby');
      if (!isDeepStrictEqual(request.body, { name: 'BOB', lobby: 'XKQ' })) throw new Error(`unexpected /api/joinLobby body ${JSON.stringify(request.body)}`);
      await app.sees('No such lobby');
      await until('Join Lobby to be enabled again', () => app.button('Join Lobby').isEnabled());
      await app.button('Cancel').click();
      await app.shown(app.button('Create Lobby'), 'the name form');
    } },

  { name: 'email sign-in: a malformed address is refused without a request',
    run: async app => {
      await app.submitEmail('not-an-email');
      await app.sees('Not a valid email address');
      if (app.backend.requests.length) throw new Error(`unexpected requests: ${app.backend.requests.map(r => r.host + ' ' + r.name).join(', ')}`);
    } },

  { name: 'email sign-in: a well-known domain skips the mailcheck lookup',
    run: async app => {
      await app.submitEmail('alice@gmail.com');
      await app.sees('Check your email for the verification link');
      const [request] = await app.sent('identitytoolkit.googleapis.com', 'accounts:sendOobCode');
      const { requestType, email, continueUrl } = request.body;
      if (requestType !== 'EMAIL_SIGNIN' || email !== 'alice@gmail.com' || !/\/\?confirmEmail=alice%40gmail\.com$/.test(continueUrl)) {
        throw new Error(`unexpected sendOobCode body ${JSON.stringify(request.body)}`);
      }
      if (app.backend.requests.some(r => r.host === 'api.mailcheck.ai')) throw new Error('mailcheck was consulted for gmail.com');
    } },

  { name: 'email sign-in: an unreachable mailcheck fails open',
    world: { mailcheck: () => 'abort' },
    run: async app => {
      await app.submitEmail('me@custom-domain.dev');
      await app.sees('Check your email for the verification link');
      await app.sent('api.mailcheck.ai', 'custom-domain.dev');
      await app.sent('identitytoolkit.googleapis.com', 'accounts:sendOobCode');
    } },

  { name: 'email sign-in: a mailcheck server error fails open',
    world: { mailcheck: () => ({ status: 500, body: 'oops' }) },
    run: async app => {
      await app.submitEmail('me@custom-domain.dev');
      await app.sees('Check your email for the verification link');
      await app.sent('identitytoolkit.googleapis.com', 'accounts:sendOobCode');
    } },

  { name: 'email sign-in: a disposable domain is refused',
    world: { mailcheck: () => ({ json: { status: 200, domain: 'mailinator.com', mx: true, disposable: true } }) },
    run: async app => {
      await app.submitEmail('me@mailinator.com');
      await app.sees('This email address appears to be invalid or disposable');
      await until('Login to be enabled again', () => app.exact('Login').isEnabled());
      app.notSent('identitytoolkit.googleapis.com', 'accounts:sendOobCode');
    } },

  { name: 'email link: a valid link signs in and is removed from the address bar',
    path: `/?confirmEmail=${encodeURIComponent(EMAIL)}&apiKey=k&oobCode=CODE&mode=signIn`,
    run: async app => {
      await app.shown(app.button('Create Lobby'), 'the lobby selection screen', SIGN_IN_TIMEOUT);
      await app.sees(EMAIL);   // the toolbar shows who is signed in
      const [request] = await app.sent('identitytoolkit.googleapis.com', 'accounts:signInWithEmailLink');
      if (request.body.email !== EMAIL || request.body.oobCode !== 'CODE') throw new Error(`unexpected signInWithEmailLink body ${JSON.stringify(request.body)}`);
      const [login] = await app.sent(API, 'login');
      if (login.body.email !== EMAIL) throw new Error(`unexpected /api/login body ${JSON.stringify(login.body)}`);
      const url = new URL(app.page.url());
      if (url.search) throw new Error(`the sign-in link is still in the address bar: ${url.search}`);
    } },

  { name: 'email link: a refused link shows the error above the login form',
    world: { emailLink: 'INVALID_OOB_CODE' },
    path: `/?confirmEmail=${encodeURIComponent(EMAIL)}&apiKey=k&oobCode=USED&mode=signIn`,
    run: async app => {
      await app.sees('Please try logging in again.', SIGN_IN_TIMEOUT);
      await app.shown(app.emailField, 'the login form');
      app.notSent(API, 'login');
      const url = new URL(app.page.url());
      if (url.search) throw new Error(`the sign-in link is still in the address bar: ${url.search}`);
    } },

  // -- the user document: who the player is, as Firestore says --
  { name: 'sign-in: the loading screen stays up until the user document arrives',
    world: { docs: { 'users/uid-anon-1': HELD } },
    run: async app => {
      await app.signInAnonymously({ landing: false });
      await app.shown(app.loading, 'the loading screen', SIGN_IN_TIMEOUT);
      await app.listening('users/uid-anon-1');
      await app.page.waitForTimeout(1000);
      await app.shown(app.loading, 'the loading screen');
      await app.notLanded('before the user document');
      await app.backend.release('users/uid-anon-1', null);   // a first-time player: no document yet
      await app.shown(app.button('Create Lobby'), 'the lobby selection screen');
      if (await app.loading.count()) throw new Error('the loading screen is still up');
    } },

  { name: 'sign-in: a returning player gets their name and stats from their user document',
    world: { docs: {
      [`users/${EMAIL_UID}`]: { uid: EMAIL_UID, name: 'GWEN', email: EMAIL, lobby: null, stats: { games: 5, good: 3, wins: 2, good_wins: 1, playtimeSeconds: 5400 } },
      'stats/global': { games: 10, good: 10, wins: 4, good_wins: 4, playtimeSeconds: 0 },
    } },
    path: `/?confirmEmail=${encodeURIComponent(EMAIL)}&apiKey=k&oobCode=CODE&mode=signIn`,
    run: async app => {
      await app.shown(app.button('Create Lobby'), 'the lobby selection screen', SIGN_IN_TIMEOUT);
      await until('the name field to be filled in from the user document', async () => (await app.nameField.inputValue()) === 'GWEN')
        .catch(async e => { throw new Error(`${e.message} (it says "${await app.nameField.inputValue()}")`); });
      const row = async label => (await app.page.locator('tr', { hasText: label }).first().innerText()).trim().split(/\s+/).join(' ');
      // good, evil, total
      if (await row('Games') !== 'Games 3 2 5') throw new Error(`the stats say "${await row('Games')}"`);
      if (await row('Wins') !== 'Wins 1 1 2') throw new Error(`the stats say "${await row('Wins')}"`);
      // the global stats: 4 good wins in 10 games
      if (await row('All Users') !== 'All Users 40% 60%') throw new Error(`the global stats say "${await row('All Users')}"`);
    } },

  { name: 'sign-in: a returning player whose user document names a lobby is taken to it',
    world: { docs: { [`users/${EMAIL_UID}`]: { uid: EMAIL_UID, name: 'GWEN', email: EMAIL, lobby: 'XKQ', stats: null } } },
    path: `/?confirmEmail=${encodeURIComponent(EMAIL)}&apiKey=k&oobCode=CODE&mode=signIn`,
    run: async app => {
      await app.listening('lobbies/XKQ');
      await app.listening(`lobbies/XKQ/roles/${EMAIL_UID}`);
      // the lobby document never comes here: it is the loading screen, then a way out
      await app.shown(app.loading, 'the loading screen');
      await app.notLanded('while the lobby loads');
      await app.shown(app.button('Leave Lobby'), 'a way out of the loading screen', LOADING_PATIENCE + WATCHDOG_SLACK);
      app.notSent(API, 'createLobby');
      app.notSent(API, 'joinLobby');
    } },

  { name: 'sign-in: leaving the lobby from the loading screen waits for the answer, and is sent once',
    world: {
      docs: { [`users/${EMAIL_UID}`]: { uid: EMAIL_UID, name: 'GWEN', email: EMAIL, lobby: 'XKQ', stats: null } },
      // a slow first leave; a second would be refused, the first having worked
      api: { leaveLobby: (() => {
        let calls = 0;
        return () => (calls++ === 0
          ? new Promise(resolve => setTimeout(() => resolve({ json: {} }), 2000))
          : { status: 404, json: { message: 'You are not in that lobby' } });
      })() },
    },
    path: `/?confirmEmail=${encodeURIComponent(EMAIL)}&apiKey=k&oobCode=CODE&mode=signIn`,
    run: async app => {
      await app.shown(app.button('Leave Lobby'), 'a way out of the loading screen', SIGN_IN_TIMEOUT + LOADING_PATIENCE);
      await app.button('Leave Lobby').click();
      const confirm = app.page.getByRole('dialog', { name: 'Leave XKQ?', exact: true });
      await app.shown(confirm, 'the leave confirmation');
      await confirm.getByRole('button', { name: 'Leave Lobby' }).click();
      // the way out waits for the answer, and another press opens nothing
      const waiting = app.page.locator('button[aria-busy="true"][aria-disabled="true"]', { hasText: 'Leave Lobby' });
      await app.shown(waiting, 'the Leave Lobby button, waiting');
      await waiting.first().click({ force: true });
      await app.page.waitForTimeout(300);
      if (await confirm.count()) throw new Error('the waiting Leave Lobby button opened its dialog again');
      await app.shown(app.button('Create Lobby'), 'the lobby selection screen');
      const [request] = await app.sent(API, 'leaveLobby');
      if (!isDeepStrictEqual(request.body, { lobby: 'XKQ' })) throw new Error(`unexpected /api/leaveLobby body ${JSON.stringify(request.body)}`);
      const toasts = await app.page.locator('.toast').allInnerTexts();
      if (toasts.length) throw new Error(`toasts after a leave that worked: ${JSON.stringify(toasts)}`);
    } },

  { name: 'sign-in: with the user document withheld, the connection problem is reported, and heals when it comes',
    world: { docs: { 'users/uid-anon-1': HELD } },
    run: async app => {
      await app.signInAnonymously({ landing: false });
      await app.listening('users/uid-anon-1');
      await app.shown(app.loading, 'the loading screen');
      await app.page.waitForTimeout(PROFILE_GIVE_UP - WATCHDOG_SLACK);
      if (await app.text('Connection problem').count()) throw new Error('gave up on the user document within the grace period');
      await app.shown(app.loading, 'the loading screen');
      // Firestore takes the silent stream for a live one, so the watchdog's own read of the
      // document runs into its deadline as well
      await app.sees('Couldn\'t load your profile. Still trying', PROFILE_GIVE_UP_STALLED - PROFILE_GIVE_UP + 2 * WATCHDOG_SLACK);
      await app.sees('Connection problem');
      await app.shown(app.button('Reload'), 'the Reload button');
      await app.shown(app.button('Logout'), 'the Logout button');
      await app.backend.release('users/uid-anon-1', null);
      await app.shown(app.button('Create Lobby'), 'the lobby selection screen');
      if (await app.text('Connection problem').count()) throw new Error('the connection problem is still shown');
    } },

  { name: 'sign-in: with Firestore out of reach, the connection problem is reported with a way out',
    world: { firestore: 'down' },
    // the SDK saying so
    expectErrors: /@firebase\/firestore|Could not reach Cloud Firestore/,
    run: async app => {
      await app.signInAnonymously({ landing: false });
      await app.shown(app.loading, 'the loading screen');
      await app.sees('Couldn\'t load your profile. Still trying', PROFILE_GIVE_UP + WATCHDOG_SLACK);
      await app.notLanded('with Firestore out of reach');
      await app.shown(app.button('Reload'), 'the Reload button');
      await app.button('Logout').click();
      const confirm = app.page.getByRole('dialog', { name: 'Logout?', exact: true });
      await app.shown(confirm, 'the logout confirmation');
      await confirm.getByRole('button', { name: 'Logout' }).click();
      await app.shown(app.exact('Anonymous'), 'the login screen');
    } },

  // -- starting up: what index.html shows before the app runs, or instead of it --
  { name: 'startup: a spinner shows while the bundle loads, then the app replaces it',
    setup: async page => {
      page.bundleRequests = 0;
      page.on('request', r => { if (new URL(r.url()).pathname === '/main.bc.js') page.bundleRequests++; });
      page.preloadWarnings = [];
      page.on('console', m => { if (/preload/i.test(m.text())) page.preloadWarnings.push(m.text()); });
      await page.route(url => url.pathname === '/main.bc.js', async route => {
        await new Promise(resolve => setTimeout(resolve, 1500));   // a slow connection
        await route.continue();
      });
    },
    waitUntil: 'commit',
    run: async app => {
      await app.shown(app.page.locator('.boot-spinner'), 'the startup spinner');
      await app.shown(app.exact('Anonymous'), 'the login screen', SIGN_IN_TIMEOUT);
      if (await app.page.locator('#app, .boot-spinner').count()) throw new Error('the startup placeholder is still there');
      // the startup script's request for the bundle is served by the <link rel=preload>
      if (app.page.bundleRequests !== 1) throw new Error(`main.bc.js was requested ${app.page.bundleRequests} times`);
      await app.page.waitForTimeout(6000);   // past the startup watchdog
      if (await app.text(BOOT_FAILED).count()) throw new Error('the startup watchdog fired on a running app');
      if (app.page.preloadWarnings.length) throw new Error(app.page.preloadWarnings.join('\n'));
    } },

  { name: 'startup: a bundle that fails to load says so and offers to reload',
    setup: fakeBundle({ status: 404, body: 'not found' }),
    expectErrors: /Loading failed for the <script>|main\.bc\.js/,
    run: async app => {
      await app.sees(BOOT_FAILED);
      const reloaded = app.page.waitForEvent('load');
      await app.button('Reload').click();
      await reloaded;
      await app.sees(BOOT_FAILED);
    } },

  { name: 'startup: a bundle that throws says so',
    setup: fakeBundle({ body: 'throw new Error("startup failed")' }),
    expectErrors: /startup failed/,
    run: async app => { await app.sees(BOOT_FAILED); } },

  { name: 'startup: a bundle that never mounts says so 5 s after the page loaded',
    setup: fakeBundle({ body: '/* runs, and mounts nothing */' }),
    run: async app => {
      await app.shown(app.page.locator('.boot-spinner'), 'the startup spinner');
      await app.page.waitForTimeout(4000);
      if (await app.text(BOOT_FAILED).count()) throw new Error('gave up within 4 s');
      await app.sees(BOOT_FAILED);
    } },

  { name: 'startup: a browser without the Popover API is told it is too old, and the bundle is not run',
    // what Safari 16, Firefox 115 ESR or Chrome 109 look like to the page
    setup: page => page.addInitScript(() => {
      for (const name of ['showPopover', 'hidePopover', 'togglePopover', 'popover']) delete HTMLElement.prototype[name];
    }),
    run: async app => {
      await app.sees('This browser is too old for Avalon.');
      await app.sees('Firefox 125');
      await app.page.waitForTimeout(1000);
      const state = await app.page.evaluate(() => ({ app: Boolean(document.getElementById('app')), bundle: document.querySelectorAll('script[src]').length }));
      if (!state.app || state.bundle) throw new Error(`the app was started anyway: ${JSON.stringify(state)}`);
    } },

  { name: 'startup: with JavaScript off, the page asks for it',
    context: { javaScriptEnabled: false },
    run: async app => {
      // (Playwright's text search skips <noscript>, so look the message up by its card)
      const card = app.page.locator('#app .boot-card');
      await app.shown(card, 'the no-JavaScript message');
      if (!/Please enable JavaScript to continue/.test(await card.innerText())) throw new Error(`the card says ${await card.innerText()}`);
      if (await app.page.locator('.boot-spinner').count()) throw new Error('a spinner shows with JavaScript off');
    } },
];

// ---- running ----

// The noise of running without a backend: the browser reporting each request a scenario
// failed on purpose. (The Firestore SDK reporting that it cannot connect is not noise:
// only the scenario that cuts Firestore off expects it, see its [expectErrors].)
const expectedConsoleError = text =>
  /Failed to load resource|net::ERR_|Cross-Origin Request Blocked|due to access control checks|XMLHttpRequest cannot load|Fetch API cannot load/i.test(text);

// A request the mocks decline must come back as declined (hermetic.cjs then aborts it
// and reports a leak), also when the Firestore stand-in declines it asynchronously.
async function checkDeclines() {
  const route = { request: () => ({ method: () => 'POST', postData: () => '', headers: () => ({}) }),
    fulfill: async () => { throw new Error('fulfilled'); }, abort: async () => { throw new Error('aborted'); } };
  for (const url of [`https://${FIRESTORE}/google.firestore.v1.Firestore/Write/channel?VER=8`, `https://${AUTH}/v1/accounts:delete`]) {
    if (await world({}, 'http://127.0.0.1').intercept(route, new URL(url)) !== false) throw new Error(`the mocks do not decline ${url}`);
  }
}

(async () => {
  await checkDeclines();
  // a filter that matches nothing (a typo, a renamed scenario) must not pass for a green run
  const selected = SCENARIOS.filter(s => !ONLY || ONLY.test(s.name));
  if (ONLY && selected.length === 0) {
    console.error(`ONLY=${process.env.ONLY} matches no scenario`);
    process.exit(1);
  }
  if (ONLY) console.log(`ONLY=${process.env.ONLY}: ${selected.length} of ${SCENARIOS.length} scenarios`);
  const h = await launch([BUNDLE_DIR, WEB_DIR], { mockedHosts: [FIRESTORE] });
  console.log(`client bundle on ${h.engine} ${h.version}: ${h.origin}`);
  const tests = selected.map(scenario => ({
    name: scenario.name,
    fn: async () => {
      const backend = world(scenario.world, h.origin);
      const leaksBefore = h.leaks.length;
      // a fresh context per scenario: no sign-in state carries over
      const context = await h.newContext({ viewport: { width: 1280, height: 800 }, ...scenario.context }, backend.intercept);
      // The production API is served over HTTP/2, where a response has no status text.
      // Mocked responses arrive as HTTP/1.1 with one, so blank it to match what the client
      // really sees (it must not rely on it for its error messages).
      await context.addInitScript(() => {
        const realFetch = window.fetch;
        window.fetch = function (...args) {
          return realFetch.apply(this, args).then(response => {
            Object.defineProperty(response, 'statusText', { value: '' });
            return response;
          });
        };
      });
      const page = await context.newPage();
      page.setDefaultTimeout(TIMEOUT);
      const errors = watchErrors(page, expectedConsoleError);
      try {
        if (scenario.setup) await scenario.setup(page);
        await page.goto(h.origin + (scenario.path || '/'), { waitUntil: scenario.waitUntil || 'load' });
        await scenario.run(new App(page, backend));
        const leaks = h.leaks.slice(leaksBefore);
        if (leaks.length) throw new Error(`the page tried to reach a host that is not mocked:\n${leaks.join('\n')}`);
        const unexpected = errors.filter(e => !(scenario.expectErrors && scenario.expectErrors.test(e)));
        if (unexpected.length) throw new Error(unexpected.join('\n'));
      } catch (e) {
        if (errors.length && !errors.some(x => String(e.message).includes(x))) e.message += `\n${errors.join('\n')}`;
        throw e;
      } finally {
        backend.firestore.dispose();
        await context.close();
      }
    },
  }));
  let failed;
  try { failed = await runTests(tests); } finally { await h.close(); }
  console.log(failed ? `\n${failed} scenario(s) FAILED` : '\nall scenarios passed');
  process.exit(failed ? 1 : 0);
})().catch(e => { console.error('FATAL', e); process.exit(1); });
