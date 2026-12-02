// Offline tests of the real client bundle's sign-in and pre-lobby flows.
//
// Unlike fixture.cjs (the scene harness, with a faked SDK), this drives the bundle that
// gets deployed, with the real Firebase SDK inside it, and mocks the network underneath:
// the Firebase Auth REST endpoints, the game server's REST API and the mailcheck lookup
// are answered per scenario, and Firestore is cut off. That covers what neither the unit
// tests nor the live play.cjs run can: error surfacing, spinners being released, and the
// exact requests the client sends. Nothing reaches a real service, and the run fails if
// the page tries (see hermetic.cjs).
//
// With Firestore unreachable the client never receives a document, so everything past
// "create/join a lobby" (the lobby itself, a game) is out of reach here: the scene
// harness covers how those screens render, play.cjs how they behave end to end.
//
// Usage:
//   dune build --profile release bin/main.bc.js bin/index.html
//   PLAYWRIGHT=/path/to/playwright node tests/e2e/offline.cjs
//
// Environment (plus PLAYWRIGHT, BROWSER, BROWSER_PATH: see hermetic.cjs):
//   BUNDLE_DIR  the built client (default: ../../_build/default/bin); `nix build` users
//               can point it at ./result
//   ONLY        regular expression; run only the scenarios whose name matches
//
// The mocks speak Firebase Auth's private REST protocol (identitytoolkit v1) and hand the
// SDK unsigned tokens. An SDK upgrade can therefore break this suite without the app
// being wrong; when that happens, fix the mocks in [answerAuth].

const path = require('path');
const { isDeepStrictEqual } = require('util');
const { launch, watchErrors, runTests, until } = require('./hermetic.cjs');

const BUNDLE_DIR = process.env.BUNDLE_DIR || path.join(__dirname, '../../_build/default/bin');
const WEB_DIR = path.join(__dirname, '../../web');
const ONLY = process.env.ONLY ? new RegExp(process.env.ONLY) : null;
const TIMEOUT = 5000;
// Signing in ends with the user-document listener giving up on the unreachable Firestore
// backend, which takes the SDK several seconds.
const SIGN_IN_TIMEOUT = 30000;
const API = 'api.avalon.onl';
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

// A scenario's world. [api] and [mailcheck] decide how the game server and the mailcheck
// lookup answer: return { status, json } or { status, body } to respond, 'abort' for a
// network failure. [emailLink] is the Auth error code for a refused sign-in link.
function world({ api = {}, mailcheck, emailLink } = {}) {
  const requests = [];   // every request to a mocked or blocked host: { host, name, method, body, headers }
  let anonymous = 0;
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
    const mocked = ['identitytoolkit.googleapis.com', API, 'api.mailcheck.ai'].includes(url.hostname);
    let done;
    if (mocked && request.method() === 'OPTIONS') {
      done = route.fulfill({ status: 204, headers: CORS });   // a CORS preflight, where the browser shows it
    } else if (url.hostname === 'identitytoolkit.googleapis.com') {
      done = answerAuth(route, name, body);
    } else if (url.hostname === API && url.pathname.startsWith('/api/')) {
      // login is called on every sign-in; scenarios only care about it when they say so
      const handler = api[name] || (name === 'login' ? () => ({ json: {} }) : null);
      done = handler ? reply(route, handler(body)) : false;
    } else if (url.hostname === 'api.mailcheck.ai' && mailcheck) {
      done = reply(route, mailcheck(name));
    } else if (url.hostname === 'firestore.googleapis.com' || url.href.startsWith('https://www.google.com/images/cleardot.gif')) {
      // No Firestore: listeners never deliver. (The second URL is the connectivity probe
      // the SDK's transport makes when its stream fails.)
      done = route.abort('connectionfailed');
    } else {
      return false;
    }
    if (done === false) return false;
    requests.push(seen);
    await done;
    return true;
  };
  return {
    intercept,
    requests,
    sent: (host, name) => requests.filter(r => r.host === host && r.name === name && r.method !== 'OPTIONS'),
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

  async signInAnonymously() {
    await this.shown(this.exact('Anonymous'), 'the login screen', SIGN_IN_TIMEOUT);
    await this.exact('Anonymous').click();
    await this.exact('Login').click();
    await this.shown(this.button('Create Lobby'), 'the lobby selection screen', SIGN_IN_TIMEOUT);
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
// failed on purpose, and the Firestore SDK reporting that it cannot connect.
const expectedConsoleError = text =>
  /Failed to load resource|net::ERR_|@firebase\/firestore|Could not reach Cloud Firestore|Cross-Origin Request Blocked|due to access control checks|XMLHttpRequest cannot load|Fetch API cannot load/i.test(text);

(async () => {
  const h = await launch([BUNDLE_DIR, WEB_DIR]);
  console.log(`client bundle on ${h.engine} ${h.version}: ${h.origin}`);
  const tests = SCENARIOS.filter(s => !ONLY || ONLY.test(s.name)).map(scenario => ({
    name: scenario.name,
    fn: async () => {
      const backend = world(scenario.world);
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
        await context.close();
      }
    },
  }));
  let failed;
  try { failed = await runTests(tests); } finally { await h.close(); }
  console.log(failed ? `\n${failed} scenario(s) FAILED` : '\nall scenarios passed');
  process.exit(failed ? 1 : 0);
})().catch(e => { console.error('FATAL', e); process.exit(1); });
