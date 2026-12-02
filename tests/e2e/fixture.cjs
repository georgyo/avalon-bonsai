// Offline walk through every screen and dialog of the client, on the scene harness.
//
// The harness (harness/, built to _build/default/harness) is the real UI mounted on
// fabricated models, with Firebase and fetch replaced by offline fakes. This script opens
// each scene in a real browser, drives the states that live in components (tabs, dialogs,
// selections), and asserts what is on screen and which backend calls the UI attempted. It
// needs no network and no backend, and fails if the page tries to reach one.
//
// Usage:
//   dune build --profile release harness/main.bc.js harness/index.html
//   PLAYWRIGHT=/path/to/playwright node tests/e2e/fixture.cjs
//
// Environment (plus PLAYWRIGHT, BROWSER, BROWSER_PATH, CDN: see hermetic.cjs):
//   HARNESS_DIR  the built harness (default: ../../_build/default/harness)
//   VIEWPORTS    comma-separated subset of: desktop (1280x800), phone (390x844, touch)
//   ONLY         regular expression; run only the views whose name matches
//   SHOTS_DIR    write <browser>-<viewport>-<view>.png there, one per view
//
// Exits non-zero if any view fails. A view fails when an assertion does not hold, when
// the page throws or logs a console error, or when it attempts a request to anything but
// this script's own server.
//
// Adding coverage: add the scene to harness/scenes.ml, then a view below. A view names a
// scene, brings it into the state under test and asserts it in [check] (the screenshot is
// taken right after), and may go on to interact with it in [then]. Every scene must be
// used by at least one view.

const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const { isDeepStrictEqual } = require('util');
const { launch, watchErrors, runTests, until, CDN_ALLOWED } = require('./hermetic.cjs');

const HARNESS_DIR = process.env.HARNESS_DIR || path.join(__dirname, '../../_build/default/harness');
const WEB_DIR = path.join(__dirname, '../../web');
const SHOTS_DIR = process.env.SHOTS_DIR;
const ONLY = process.env.ONLY ? new RegExp(process.env.ONLY) : null;
const VIEWPORTS = {
  desktop: { viewport: { width: 1280, height: 800 } },
  phone: { viewport: { width: 390, height: 844 }, hasTouch: true },
};
const TIMEOUT = 5000;
const LOBBY = 'XKQ';   // the lobby code every lobby scene uses (harness/scenes.ml)
// A screenshot. Playwright's WebKit takes one by adding a <style> element to the page,
// which index.html's Content-Security-Policy refuses: that complaint is the test's, not
// the page's, so it does not count while the screenshot is taken.
async function screenshot(page, options) {
  page.screenshotting = true;
  try { return await page.screenshot(options); } finally { page.screenshotting = false; }
}
const screenshotNoise = (page, text) => page.screenshotting && /style-src|stylesheet because its hash/.test(text);
const sleep = ms => new Promise(resolve => setTimeout(resolve, Math.max(0, ms)));

// ---- what a view can do ----

class View {
  constructor(page, touch) { this.page = page; this.touch = touch; }

  // Locators. Text and button lookups only match what is actually displayed.
  text(text, scope = this.page) { return scope.getByText(text).locator('visible=true'); }
  exact(text, scope = this.page) { return scope.getByText(text, { exact: true }).locator('visible=true'); }
  button(name, scope = this.page) { return scope.getByRole('button', { name }).locator('visible=true'); }
  checkbox(name, scope = this.page) { return scope.getByRole('checkbox', { name }); }
  // the open top-layer boxes: dialogs and the bottom sheet (the toast strip is one too)
  get dialog() { return this.page.locator('[popover]:popover-open:not(#toast-container)'); }
  get sheet() { return this.page.locator('.bottom-sheet'); }
  get toast() { return this.page.locator('.toast'); }
  get spinner() { return this.page.locator('[class*="spinner"]'); }
  get inlineError() { return this.page.locator('[class*="field_error"]').locator('visible=true'); }
  get userButton() { return this.page.locator('button:has(.fa-user)'); }                 // toolbar: role / stats sheet
  get quitButton() { return this.page.locator('button:has(.fa-right-from-bracket)'); }   // toolbar: quit / logout
  get missionTabs() { return this.page.locator('button[class*="tab_mission"]'); }
  // a player's row in the in-game list, and its checkbox when it can be ticked (the
  // selectors play.cjs uses)
  playerRow(name) { return this.page.locator('.v-list-item', { hasText: name }); }
  playerBox(name) { return this.playerRow(name).locator('input[type="checkbox"]:not([disabled])'); }
  get tickableBoxes() { return this.page.locator('.v-list input[type="checkbox"]:not([disabled])'); }

  // Actions: a tap on the touch viewport, a click otherwise.
  async press(locator) {
    const target = locator.first();
    await (this.touch ? target.tap({ timeout: TIMEOUT }) : target.click({ timeout: TIMEOUT }));
  }
  // A tap (or click) on the dimmed page above an open dialog or sheet, near the top
  // edge, where no dialog reaches.
  async pressOutside() {
    const { width } = this.page.viewportSize();
    await (this.touch ? this.page.touchscreen.tap(width / 2, 8) : this.page.mouse.click(width / 2, 8));
  }
  async fill(selector, value) { await this.page.locator(selector).fill(value, { timeout: TIMEOUT }); }
  async key(name) { await this.page.keyboard.press(name); }
  // Enter as a person presses it: held for a moment, so its keyup comes after whatever
  // its keydown set off (a button that mounts and focuses a field) has happened.
  // [keyboard.press] is too quick to show that.
  async holdEnter() { await this.page.keyboard.down('Enter'); await sleep(120); await this.page.keyboard.up('Enter'); }
  // Script the fake backend: [handler] runs in the page for each call the UI attempts
  // (see harness/fake_backend.js).
  async respond(handler) { await this.page.evaluate(`__harness.respond = ${handler.toString()}`); }

  // Assertions; each waits up to TIMEOUT for the page to get there.
  async sees(texts, scope = this.page) {
    for (const t of [].concat(texts)) await this.shown(this.text(t, scope), `text ${t}`);
  }
  async lacks(texts, scope = this.page) {
    for (const t of [].concat(texts)) await this.gone(this.text(t, scope), `text ${t}`);
  }
  async shown(locator, what) {
    await locator.first().waitFor({ state: 'visible', timeout: TIMEOUT })
      .catch(() => { throw new Error(`expected ${what} to be visible`); });
  }
  async gone(locator, what) {
    await until(`${what} to be gone`, async () => (await locator.locator('visible=true').count()) === 0, TIMEOUT);
  }
  async count(locator, n, what) {
    let got;
    await until(`${n} x ${what}`, async () => (got = await locator.count()) === n, TIMEOUT)
      .catch(() => { throw new Error(`expected ${n} x ${what}, found ${got}`); });
  }
  // The open dialog is announced as a dialog named [name], and has the focus.
  async dialogNamed(name) {
    await this.shown(this.page.getByRole('dialog', { name, exact: true }), `a dialog named ${name}`);
    await until(`the focus in the dialog ${name}`, () => this.page.evaluate(name => {
      const dialog = document.activeElement && document.activeElement.closest('[role="dialog"]');
      return dialog && dialog.getAttribute('aria-label') === name;
    }, name), TIMEOUT);
  }
  // The tablist [list] has exactly the tabs [names], in order, and [selected] is the
  // selected one.
  async tabs(list, names, selected) {
    const tablist = this.page.getByRole('tablist', { name: list, exact: true });
    await this.shown(tablist, `the tab list ${list}`);
    let got;
    await until(`the tabs of ${list}`, async () => {
      got = await tablist.getByRole('tab').evaluateAll(tabs => tabs.map(t => [t.getAttribute('aria-label') || t.textContent.trim(), t.getAttribute('aria-selected')]));
      return JSON.stringify(got) === JSON.stringify(names.map(n => [n, String(n === selected)]));
    }, TIMEOUT).catch(() => { throw new Error(`expected the tabs ${JSON.stringify(names)} of ${list} with ${selected} selected, got ${JSON.stringify(got)}`); });
  }
  // The keyboard focus is on the element [selector] matches.
  async focused(selector, what) {
    await until(`the focus on ${what}`, () => this.page.evaluate(selector => document.activeElement === document.querySelector(selector), selector), TIMEOUT);
  }
  async enabled(locator, what) { await until(`${what} to be enabled`, () => locator.first().isEnabled(), TIMEOUT); }
  async disabled(locator, what) { await until(`${what} to be disabled`, () => locator.first().isDisabled(), TIMEOUT); }
  async value(selector, expected) {
    let got;
    await until(`${selector} to hold ${JSON.stringify(expected)}`, async () => (got = await this.page.locator(selector).inputValue()) === expected, TIMEOUT)
      .catch(() => { throw new Error(`expected ${selector} to hold ${JSON.stringify(expected)}, got ${JSON.stringify(got)}`); });
  }
  // The backend calls recorded since the scene was opened, optionally only those [name]d.
  async calls(name) {
    const all = await this.page.evaluate(() => JSON.parse(JSON.stringify(__harness.calls)));
    return name ? all.filter(c => c.name === name) : all;
  }
  // The UI attempted exactly one call [name]; for a REST call its JSON body equals [body].
  async called(name, body) {
    let got;
    await until(`a ${name} call`, async () => (got = await this.calls(name)).length === 1, TIMEOUT)
      .catch(() => { throw new Error(`expected exactly one ${name} call, got ${JSON.stringify(got)}`); });
    if (body !== undefined && !isDeepStrictEqual(got[0].body, body)) {
      throw new Error(`${name} was called with ${JSON.stringify(got[0].body)}, expected ${JSON.stringify(body)}`);
    }
    return got[0];
  }
  async notCalled(name) {
    const got = await this.calls(name);
    if (got.length) throw new Error(`expected no ${name} call, got ${JSON.stringify(got)}`);
  }
}

// ---- the views ----

// The colour of one screen pixel, as [r, g, b]: a 1x1 screenshot, decoded. (A one-pixel
// PNG's only scanline reads the same whatever filter the encoder picked.)
async function pixel(page, x, y) {
  const png = await screenshot(page, { clip: { x, y, width: 1, height: 1 } });
  const idat = [];
  for (let at = 8; at < png.length;) {
    const length = png.readUInt32BE(at), type = png.toString('latin1', at + 4, at + 8);
    if (type === 'IDAT') idat.push(png.subarray(at + 8, at + 8 + length));
    at += 12 + length;
  }
  return [...zlib.inflateSync(Buffer.concat(idat)).subarray(1, 4)];
}

// The toast saying [text] is painted above every dialog and its backdrop: its background
// shows in its true colour (#323232), not dimmed. (Hit testing cannot tell: a ::backdrop
// is not an element.)
async function toastOnTop(v, text) {
  const toast = v.toast.filter({ hasText: text });
  await v.shown(toast, `the toast ${text}`);
  let got;
  await until(`the toast ${text} on top`, async () => {
    const box = await toast.boundingBox();
    got = await pixel(v.page, Math.round(box.x + 4), Math.round(box.y + box.height / 2));
    return got.every(c => Math.abs(c - 0x32) <= 3);
  }, TIMEOUT).catch(() => { throw new Error(`the toast ${text} is covered: its background is rgb(${got})`); });
}

// Every icon-font glyph is either hidden from assistive tech (decoration) or an image
// with a name: the font's private-use characters must not end up in accessible names.
async function iconsAccessible(page) {
  const bad = await page.evaluate(() => [...document.querySelectorAll('i[class*="fa-"]')]
    .filter(i => i.getAttribute('aria-hidden') !== 'true' && !(i.getAttribute('role') === 'img' && i.getAttribute('aria-label')))
    .map(i => i.className));
  if (bad.length) throw new Error(`icons exposed to assistive tech without a name: ${[...new Set(bad)].join(', ')}`);
}

// The page does not scroll sideways, and every element of [locator] is within the viewport.
async function fitsViewport(v, locator, what) {
  const page = await v.page.evaluate(() => [document.documentElement.scrollWidth, document.documentElement.clientWidth]);
  if (page[0] > page[1]) throw new Error(`the page is ${page[0]} px wide in a ${page[1]} px viewport`);
  const outside = await locator.evaluateAll(els => els.map(e => e.getBoundingClientRect()).filter(r => r.left < 0 || r.right > document.documentElement.clientWidth).map(r => `${Math.round(r.left)}..${Math.round(r.right)}`));
  if (outside.length) throw new Error(`${what} outside the viewport: ${outside.join(', ')}`);
}

// The bottom sheet spans the whole width of the page, and reads as one surface: its
// Close row is painted the colour of the card above it, not left on the sheet's own.
async function sheetSpansViewport(v) {
  const got = await v.page.evaluate(() => [document.querySelector('.bottom-sheet').getBoundingClientRect().width, document.documentElement.clientWidth]);
  if (Math.abs(got[0] - got[1]) > 1) throw new Error(`the sheet is ${got[0]} px wide in a ${got[1]} px page`);
  const colours = await v.button('Close', v.sheet).first().evaluate(close => {
    const sheet = close.closest('.bottom-sheet');
    return [getComputedStyle(sheet.firstElementChild).backgroundColor, getComputedStyle(close.parentElement).backgroundColor];
  });
  if (colours[0] !== colours[1]) throw new Error(`the sheet's card is ${colours[0]}, its Close row ${colours[1]}`);
}

// The mission panel's header reads [text] as text (to a screen reader, in a copy), not
// only with the chip's spacing.
async function missionHeader(v, text) {
  let got;
  await until(`the mission header ${text}`, async () => (got = await v.page.locator('[class*="panel_header"]').evaluate(h => h.textContent)) === text, TIMEOUT)
    .catch(() => { throw new Error(`the mission header reads ${JSON.stringify(got)}, expected ${JSON.stringify(text)}`); });
}

const endGame = (scene, { title, message, players, sees = [], lacks = [], cells = [] }) => ({
  name: scene, scene,
  check: async v => {
    await v.sees([title, message, ...sees], v.dialog);
    await v.lacks(lacks, v.dialog);
    await v.dialogNamed('Game over');
    // the summary cannot be reopened: a tap beside it must not throw it away
    await v.pressOutside();
    await sleep(300);
    await v.sees(title, v.dialog);
    // the summary table: one row per player, each with the role that was revealed
    await v.count(v.dialog.locator('table tr'), players, 'summary table rows');
    await v.sees(['MERLIN', 'MORGANA'], v.dialog.locator('table'));
    // read by assistive tech as a table: each row headed by its player, and the icon
    // cells named by what they show
    const table = v.page.getByRole('table', { name: 'Mission summary', exact: true });
    await v.count(table.getByRole('rowheader'), players, 'row headers');
    await v.count(table.getByRole('rowheader', { name: 'ALICE', exact: true }), 1, 'the row header ALICE');
    for (const [name, n] of cells) await v.count(table.getByRole('img', { name, exact: true }), n, `cells named ${name}`);
    // the achievements are a section a screen reader can jump to
    if (sees.includes('Achievements')) await v.count(v.dialog.getByRole('heading', { name: 'Achievements', level: 4 }), 1, 'the heading Achievements');
  },
  then: async v => {
    await v.press(v.button('Close', v.dialog));
    await v.gone(v.dialog, 'the end-game dialog');
    await v.sees('Players');   // back in the lobby, ready for the next game
  },
});

const VIEWS = [
  // -- startup and errors --
  { name: 'loading', scene: 'loading',
    check: async v => {
      await v.shown(v.spinner, 'the spinner');
      await v.shown(v.page.getByRole('progressbar', { name: 'Loading Avalon' }), 'the spinner, named for assistive tech');
      await v.count(v.page.getByRole('main'), 1, 'the main landmark');
      await v.lacks(['Login', 'Create Lobby', 'Connection problem']);
    },
    then: async v => {
      // with the OS asking for reduced motion, the loader slows down and the small
      // "waiting for someone" spinner and the toasts stand still
      await v.page.emulateMedia({ reducedMotion: 'reduce' });
      const animation = selector => v.page.evaluate(selector => { const s = getComputedStyle(document.querySelector(selector)); return `${s.animationName} ${s.animationDuration}`; }, selector);
      const loader = await animation('[class*="spinner_lg"]');
      await v.page.evaluate(() => __scene('game-proposal-other'));
      await v.sees('Waiting for ALICE to propose a team of 2');
      const waiting = await animation('[class*="spinner_hash"]');
      await v.page.evaluate(() => __harness.toast('BOB joined the lobby'));
      await v.shown(v.toast, 'the toast');
      const toast = await animation('.toast');
      if (!/ 2\.4s$/.test(loader) || !/^none /.test(waiting) || !/^none /.test(toast)) throw new Error(`with reduced motion: loader ${loader}, waiting spinner ${waiting}, toast ${toast}`);
    } },
  { name: 'loading-lobby', scene: 'loading-lobby',
    check: async v => {
      await v.shown(v.spinner, 'the spinner');
      await v.lacks(['Login', 'Create Lobby', 'Players', 'Connection problem']);
    } },
  { name: 'connection-problem', scene: 'connection-problem',
    check: async v => {
      await v.sees(['Connection problem', 'Lost connection to the lobby. Please reload.']);
      await v.shown(v.button('Reload'), 'the Reload button');
      await v.count(v.page.getByRole('main'), 1, 'the main landmark');
    } },

  // -- login --
  { name: 'login', scene: 'login',
    check: async v => {
      await v.sees(['Avalon: The Resistance', 'A game of social deduction for 5 to 10 people', 'Send feedback']);
      // landmarks and a heading to navigate by: the title is the page's level-1 heading
      await v.count(v.page.getByRole('heading', { name: 'Avalon: The Resistance Online', level: 1, exact: true }), 1, 'the level-1 heading');
      await v.count(v.page.getByRole('main'), 1, 'the main landmark');
      await v.count(v.page.getByRole('banner'), 0, 'a toolbar banner (signed out)');
      await v.shown(v.exact('Email'), 'the Email tab');
      await v.shown(v.exact('Anonymous'), 'the Anonymous tab');
      await v.shown(v.page.locator('input[type="email"][placeholder="Email Address"]'), 'the email field');
      // named by a visible label, and offered the saved address
      await v.shown(v.page.getByLabel('Email Address', { exact: true }).and(v.page.locator('[autocomplete="email"]')), 'the email field, by its label');
      await v.shown(v.exact('Login'), 'the Login button');
      await v.lacks('Please try logging in again');
      await v.focused('input[type="email"]', 'the email field');   // ready to type
      // the keyboard focus ring has a band that reads on the light card (navy) and one
      // that reads on the indigo page (white)
      await v.page.locator('input[type="email"]').focus();
      await v.key('Tab');
      let ring;
      await until('the focus ring', async () => {
        ring = await v.page.evaluate(() => { const s = getComputedStyle(document.activeElement); return `${document.activeElement.textContent} ${s.outlineColor} ${s.boxShadow}`; });
        return ring === 'Login rgb(255, 255, 255) rgb(26, 35, 126) 0px 0px 0px 2px';
      }, TIMEOUT).catch(() => { throw new Error(`unexpected focus ring: ${ring}`); });
    } },
  { name: 'login-email-invalid', scene: 'login',
    check: async v => {
      await v.fill('input[type="email"]', 'not-an-email');
      await v.press(v.exact('Login'));
      await v.sees('Not a valid email address');
      await v.shown(v.page.getByRole('alert').filter({ hasText: 'Not a valid email address' }), 'the error, as an alert');
    },
    then: async v => { await v.notCalled('sendSignInLinkToEmail'); } },
  { name: 'login-email-sent', scene: 'login',
    check: async v => {
      await v.respond(call => (call.name === 'sendSignInLinkToEmail' ? {} : undefined));
      await v.fill('input[type="email"]', 'alice@gmail.com');   // a domain that skips the mailcheck lookup
      await v.press(v.exact('Login'));
      await v.sees('Check your email for the verification link');
      await v.shown(v.button('Try Again'), 'the Try Again button');
    },
    then: async v => {
      const call = await v.called('sendSignInLinkToEmail');
      if (call.args.email !== 'alice@gmail.com' || !/[?]confirmEmail=alice%40gmail\.com$/.test(call.args.settings.url)) {
        throw new Error(`unexpected sign-in link request: ${JSON.stringify(call.args)}`);
      }
      await v.press(v.button('Try Again'));
      await v.shown(v.page.locator('input[type="email"]'), 'the email field');
    } },
  { name: 'login-email-offline', scene: 'login',
    check: async v => {
      await v.fill('input[type="email"]', 'alice@gmail.com');
      await v.press(v.exact('Login'));
      await v.shown(v.inlineError, 'an inline error');
      await v.enabled(v.exact('Login'), 'the Login button');
    } },
  { name: 'login-anonymous', scene: 'login',
    check: async v => {
      await v.tabs('Sign-in method', ['Email', 'Anonymous'], 'Email');
      await v.press(v.exact('Anonymous'));
      await v.gone(v.page.locator('input[type="email"]'), 'the email field');
      await v.shown(v.exact('Login'), 'the Login button');
      await v.tabs('Sign-in method', ['Email', 'Anonymous'], 'Anonymous');
    },
    then: async v => {
      await v.press(v.exact('Email'));
      await v.focused('input[type="email"]', 'the email field');
    } },
  { name: 'login-errors-per-tab', scene: 'login',
    check: async v => {
      // an error stays with the tab it came from, and typing clears the email one
      await v.fill('input[type="email"]', 'not-an-email');
      await v.press(v.exact('Login'));
      await v.sees('Not a valid email address');
      await v.press(v.exact('Anonymous'));
      await v.shown(v.exact('Login'), 'the anonymous Login button');
      await v.count(v.inlineError, 0, 'inline errors on the Anonymous tab');
      await v.press(v.exact('Login'));
      await v.shown(v.inlineError, 'the anonymous sign-in error');
      await v.press(v.exact('Email'));
      await v.sees('Not a valid email address');
      await v.count(v.inlineError, 1, 'inline errors on the Email tab');
    },
    then: async v => {
      await v.page.locator('input[type="email"]').press('m');
      await v.count(v.inlineError, 0, 'inline errors once typing');
    } },
  { name: 'login-in-flight', scene: 'login',
    check: async v => {
      // a sign-in that is under way is not started again, not even from Enter in the
      // field (which stays enabled)
      await v.respond(() => new Promise(() => {}));
      await v.fill('input[type="email"]', 'alice@gmail.com');
      await sleep(100);
      await v.key('Enter');
      await v.disabled(v.exact('Login'), 'the Login button');
      await v.key('Enter');
      await sleep(300);
      await v.called('sendSignInLinkToEmail');
      await v.press(v.exact('Anonymous'));
      await v.press(v.exact('Login'));
      await v.disabled(v.exact('Login'), 'the anonymous Login button');
      await v.shown(v.spinner, 'its spinner');
      await v.called('signInAnonymously');
    } },
  { name: 'login-keyboard', scene: 'login',
    check: async v => {
      // the Enter that chose a button is not also an Enter in the field it focuses: the
      // Email tab picked from the keyboard neither sends nor checks the address
      await v.fill('input[type="email"]', 'alice@gmail.com');
      await v.press(v.exact('Anonymous'));
      await v.gone(v.page.locator('input[type="email"]'), 'the email field');
      await v.page.getByRole('tab', { name: 'Email', exact: true }).focus();
      await v.holdEnter();
      await v.focused('input[type="email"]', 'the email field');
      await sleep(300);
      await v.count(v.inlineError, 0, 'inline errors');
      await v.notCalled('sendSignInLinkToEmail');
    },
    then: async v => {
      // nor does Try Again from the keyboard send a second link before the address can
      // be edited
      await v.respond(call => (call.name === 'sendSignInLinkToEmail' ? {} : undefined));
      await v.press(v.exact('Login'));
      await v.sees('Check your email for the verification link');
      await v.called('sendSignInLinkToEmail');
      await v.button('Try Again').focus();
      await v.holdEnter();
      await v.focused('input[type="email"]', 'the email field');
      await sleep(300);
      await v.called('sendSignInLinkToEmail');
      await v.lacks('Check your email for the verification link');
    } },
  { name: 'login-anonymous-settled', scene: 'login',
    check: async v => {
      // the spinner goes once the sign-in has settled: the login card outlives it, and a
      // later logout must not find the button stuck
      await v.respond(call => (call.name === 'signInAnonymously' ? {} : undefined));
      await v.press(v.exact('Anonymous'));
      await v.press(v.exact('Login'));
      await v.called('signInAnonymously');
      await v.enabled(v.exact('Login'), 'the anonymous Login button');
      await v.count(v.inlineError, 0, 'inline errors');
    } },
  { name: 'login-anonymous-error', scene: 'login',
    check: async v => {
      await v.press(v.exact('Anonymous'));
      await v.press(v.exact('Login'));
      await v.shown(v.inlineError, 'an inline error');
      await v.enabled(v.exact('Login'), 'the Login button');   // free to try again
    },
    then: async v => { await v.called('signInAnonymously'); } },
  { name: 'login-link-error', scene: 'login-link-error',
    check: async v => {
      await v.sees('Please try logging in again.');
      await v.shown(v.page.getByRole('alert').filter({ hasText: 'Please try logging in again.' }), 'the banner, as an alert');
      await v.shown(v.exact('Login'), 'the Login button');
    },
    then: async v => {
      // asking for a new link takes the old one's error down
      await v.respond(call => (call.name === 'sendSignInLinkToEmail' ? {} : undefined));
      await v.fill('input[type="email"]', 'alice@gmail.com');
      await v.press(v.exact('Login'));
      await v.sees('Check your email for the verification link');
      await v.lacks('Please try logging in again.');
    } },

  // -- choosing a lobby --
  { name: 'login-fresh-after-a-session', scene: 'login',
    check: async v => {
      // the login card starts afresh after a session, not on the "check your email" of
      // the sign-in before it
      await v.respond(call => (call.name === 'sendSignInLinkToEmail' ? {} : undefined));
      await v.fill('input[type="email"]', 'alice@gmail.com');
      await v.press(v.exact('Login'));
      await v.sees('Check your email for the verification link');
      await v.page.evaluate(() => __scene('lobby-select'));   // signed in (by the link, in another tab)
      await v.shown(v.button('Create Lobby'), 'Create Lobby');
      await v.page.evaluate(() => __scene('login'));          // and signed out again
      await v.shown(v.page.locator('input[type="email"]'), 'the email field');
      await v.lacks('Check your email');
    } },
  { name: 'lobby-select', scene: 'lobby-select',
    check: async v => {
      await v.sees(['alice@example.com', 'Logout', 'Win Rate', 'All Users', 'Total Playtime: 17.0 hours']);
      await v.count(v.page.getByRole('main'), 1, 'the main landmark');
      await v.count(v.page.getByRole('banner').filter({ hasText: 'alice@example.com' }), 1, 'the toolbar, as the banner landmark');
      await v.count(v.page.getByRole('banner'), 1, 'banner landmarks');
      // each number is read with its column and row
      for (const name of ['Good', 'Evil', 'Total']) await v.count(v.page.getByRole('columnheader', { name, exact: true }), 1, `the column header ${name}`);
      for (const name of ['Games', 'Wins', 'Losses', 'Win Rate', 'All Users']) await v.count(v.page.getByRole('rowheader', { name, exact: true }), 1, `the row header ${name}`);
      await v.value('input[placeholder="Your Name"]', 'ALICE');   // pre-filled from the user document
      await v.focused('input[placeholder="Your Name"]', 'the name field');
      await v.enabled(v.button('Create Lobby'), 'Create Lobby');
      await v.enabled(v.button('Join Lobby'), 'Join Lobby');
    },
    then: async v => {
      await v.press(v.quitButton);
      await v.called('signOut');
    } },
  { name: 'lobby-select-create-offline', scene: 'lobby-select',
    check: async v => {
      await v.press(v.button('Create Lobby'));
      await v.called('createLobby', { name: 'ALICE' });
      await v.shown(v.inlineError, 'an inline error');
      await v.enabled(v.button('Create Lobby'), 'Create Lobby');
    } },
  { name: 'lobby-select-join', scene: 'lobby-select',
    check: async v => {
      await v.press(v.button('Join Lobby'));
      await v.shown(v.page.locator('input[placeholder="Lobby"]'), 'the lobby code field');
      await v.focused('input[placeholder="Lobby"]', 'the lobby code field');   // the focus follows
      await v.shown(v.page.getByLabel('Lobby code', { exact: true }), 'the lobby code field, by its label');
      await v.shown(v.button('Cancel'), 'Cancel');
      await v.disabled(v.button('Join Lobby'), 'Join Lobby');
    },
    then: async v => {
      await v.fill('input[placeholder="Lobby"]', LOBBY.toLowerCase());
      await v.value('input[placeholder="Lobby"]', LOBBY);   // upper-cased as typed
      await v.press(v.button('Join Lobby'));
      await v.called('joinLobby', { name: 'ALICE', lobby: LOBBY });
      await v.shown(v.inlineError, 'an inline error');
      await v.press(v.button('Cancel'));
      await v.shown(v.button('Create Lobby'), 'Create Lobby');
      await v.focused('input[placeholder="Your Name"]', 'the name field');
    } },
  { name: 'lobby-select-join-keyboard', scene: 'lobby-select',
    check: async v => {
      // Join Lobby from the keyboard opens the code field; the same Enter does not send
      // the code left in it from before Cancel
      await v.press(v.button('Join Lobby'));
      await v.fill('input[placeholder="Lobby"]', LOBBY);
      await v.press(v.button('Cancel'));
      await v.focused('input[placeholder="Your Name"]', 'the name field');
      await v.button('Join Lobby').focus();
      await v.holdEnter();
      await v.focused('input[placeholder="Lobby"]', 'the lobby code field');
      await sleep(300);
      await v.notCalled('joinLobby');
    },
    then: async v => {
      // a real Enter in the field still joins
      await v.key('Enter');
      await v.called('joinLobby', { name: 'ALICE', lobby: LOBBY });
    } },
  { name: 'lobby-select-new', scene: 'lobby-select-new',
    check: async v => {
      await v.value('input[placeholder="Your Name"]', '');
      await v.disabled(v.button('Create Lobby'), 'Create Lobby');
      await v.disabled(v.button('Join Lobby'), 'Join Lobby');
      await v.sees(['Win Rate', 'Total Playtime: Less than a minute']);
      await v.lacks('All Users');
    },
    then: async v => {
      await v.fill('input[placeholder="Your Name"]', 'zoe');
      await v.value('input[placeholder="Your Name"]', 'ZOE');
      await v.enabled(v.button('Create Lobby'), 'Create Lobby');
      // the field still says what it is for once it has text
      await v.shown(v.exact('Your Name'), 'the label of the name field');
      // upper-casing what is typed does not move the caret: an edit in the middle stays there
      const name = v.page.locator('input[placeholder="Your Name"]');
      await name.fill('');
      await name.focus();
      await v.page.keyboard.type('bob');
      await v.key('Home');
      await v.page.keyboard.type('al');
      await v.value('input[placeholder="Your Name"]', 'ALBOB');
      const caret = await name.evaluate(input => input.selectionStart);
      if (caret !== 2) throw new Error(`the caret is at ${caret} after typing "al" at the start, expected 2`);
      // An IME composition (Android keyboards compose ordinary typing) is left alone while
      // it lasts, and upper-cased when it ends, with the caret where it was.
      const compose = text => name.evaluate((input, text) => {
        const at = input.selectionStart;
        input.value = input.value.slice(0, at) + text + input.value.slice(input.selectionEnd);
        input.setSelectionRange(at + text.length, at + text.length);
        input.dispatchEvent(new InputEvent('input', { bubbles: true, isComposing: true, inputType: 'insertCompositionText', data: text }));
      }, text);
      const caretAt = async (expected, when) => {
        const at = await name.evaluate(input => input.selectionStart);
        if (at !== expected) throw new Error(`the caret is at ${at} ${when}, expected ${expected}`);
      };
      await compose('x');
      await sleep(200);   // a re-render that rewrote the field would have happened by now
      await v.value('input[placeholder="Your Name"]', 'ALxBOB');
      await caretAt(3, 'while composing');
      await name.evaluate(input => input.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true, data: 'x' })));
      await v.value('input[placeholder="Your Name"]', 'ALXBOB');
      await caretAt(3, 'after the composition');
      // a submit that races the end of a composition still sends upper case
      await compose('y');
      await v.value('input[placeholder="Your Name"]', 'ALXyBOB');
      await v.press(v.button('Create Lobby'));
      await v.called('createLobby', { name: 'ALXYBOB' });
    } },
  { name: 'lobby-select-name-rules', scene: 'lobby-select-new',
    check: async v => {
      // the server's name rules are checked before asking it, and said in words
      const name = 'input[placeholder="Your Name"]';
      for (const [typed, rule] of [['bob2', 'Name must contain only letters (A-Z)'], ['mary ann', 'Name must contain only letters (A-Z)'], ['merlin', 'Name cannot be a role name']]) {
        await v.fill(name, typed);
        await v.shown(v.page.getByRole('alert').filter({ hasText: rule }), `the rule "${rule}" for ${typed}`);
        await v.disabled(v.button('Create Lobby'), `Create Lobby for ${typed}`);
        await v.disabled(v.button('Join Lobby'), `Join Lobby for ${typed}`);
      }
    },
    then: async v => {
      // the space a phone keyboard leaves after a suggested word is not sent
      await v.fill('input[placeholder="Your Name"]', 'zoe ');
      await v.count(v.inlineError, 0, 'inline errors');
      await v.press(v.button('Create Lobby'));
      await v.called('createLobby', { name: 'ZOE' });
    } },
  { name: 'lobby-select-join-in-flight', scene: 'lobby-select',
    check: async v => {
      // a join that is under way is not sent again by Enter in the code field
      await v.respond(call => (call.name === 'joinLobby' ? new Promise(() => {}) : undefined));
      await v.press(v.button('Join Lobby'));
      await v.fill('input[placeholder="Lobby"]', LOBBY);
      await sleep(100);
      await v.key('Enter');
      await v.disabled(v.button('Join Lobby'), 'Join Lobby');
      await v.disabled(v.button('Cancel'), 'Cancel');
      await v.key('Enter');
      await sleep(300);
      await v.called('joinLobby', { name: 'ALICE', lobby: LOBBY });
    } },
  { name: 'lobby-select-display-name', scene: 'lobby-select-display-name',
    check: async v => {
      // a name the server would refuse is not put in the field to look like a valid one
      await v.value('input[placeholder="Your Name"]', '');
      await v.disabled(v.button('Create Lobby'), 'Create Lobby');
      await v.count(v.inlineError, 0, 'inline errors');
    } },
  { name: 'lobby-select-account-switch', scene: 'lobby-select-new',
    check: async v => {
      // the picker is one component for whoever signs in: when another account takes
      // over without a reload, the form starts over with that player's name
      await v.fill('input[placeholder="Your Name"]', 'zoe');
      await v.press(v.button('Join Lobby'));
      await v.fill('input[placeholder="Lobby"]', 'x1');
      await v.sees('Lobby code is 3 letters (A-Z)');
      await v.page.evaluate(() => __scene('lobby-select'));
      await v.value('input[placeholder="Your Name"]', 'ALICE');
      await v.count(v.inlineError, 0, 'inline errors');
      await v.enabled(v.button('Create Lobby'), 'Create Lobby');
    },
    then: async v => {
      await v.page.evaluate(() => __scene('lobby-select-new'));
      await v.value('input[placeholder="Your Name"]', '');
      await v.disabled(v.button('Create Lobby'), 'Create Lobby');
    } },
  { name: 'lobby-select-link-ignored', scene: 'lobby-select-link-ignored',
    check: async v => {
      // a sign-in link the session left unused is not left unsaid
      const notice = 'This browser was already signed in as a guest, so the sign-in link for zoe@example.com was not used.';
      await v.shown(v.page.getByRole('alert').filter({ hasText: notice }), 'the notice');
      await v.sees('log out and open the link again');
      await v.shown(v.button('Create Lobby'), 'the lobby picker');
    },
    then: async v => {
      await v.press(v.button('Dismiss'));
      await v.lacks('was not used');
    } },
  { name: 'lobby-select-code-rules', scene: 'lobby-select',
    check: async v => {
      await v.press(v.button('Join Lobby'));
      const code = 'input[placeholder="Lobby"]';
      // a code on its way is no error, one that cannot become a code is
      await v.fill(code, 'xk');
      await v.count(v.inlineError, 0, 'inline errors');
      await v.disabled(v.button('Join Lobby'), 'Join Lobby for XK');
      await v.key('Enter');
      await v.fill(code, 'x1');
      await v.sees('Lobby code is 3 letters (A-Z)');
      await v.disabled(v.button('Join Lobby'), 'Join Lobby for X1');
      await v.key('Enter');
      await sleep(300);
      await v.notCalled('joinLobby');
    },
    then: async v => {
      // a pasted code with spaces around it is sent without them, also from the keyboard
      await v.fill('input[placeholder="Lobby"]', ` ${LOBBY.toLowerCase()} `);
      await v.count(v.inlineError, 0, 'inline errors');
      await v.enabled(v.button('Join Lobby'), 'Join Lobby');
      await v.key('Enter');
      await v.called('joinLobby', { name: 'ALICE', lobby: LOBBY });
    } },

  // -- the lobby --
  { name: 'lobby-select-afresh', scene: 'lobby-select',
    check: async v => {
      // back from a lobby, the picker shows its name form again, not the join form it
      // was left on
      await v.press(v.button('Join Lobby'));
      await v.shown(v.page.locator('input[placeholder="Lobby"]'), 'the lobby code field');
      await v.page.evaluate(() => __scene('lobby-member-5'));
      await v.sees('Waiting for ALICE to start game...');
      await v.page.evaluate(() => __scene('lobby-select'));
      await v.shown(v.button('Create Lobby'), 'Create Lobby');
      await v.gone(v.page.locator('input[placeholder="Lobby"]'), 'the lobby code field');
      // the next account to sign in on this tab gets its own name, not the last one's
      await v.page.evaluate(() => __scene('login'));
      await v.shown(v.exact('Login'), 'the login card');
      await v.page.evaluate(() => __scene('lobby-select-new'));
      await v.value('input[placeholder="Your Name"]', '');
    } },
  { name: 'lobby-admin-1', scene: 'lobby-admin-1',
    check: async v => {
      await v.sees(['Players', 'Need at least 5 players']);
      await v.count(v.exact(LOBBY), 2, 'lobby code (toolbar and invitation)');
      await v.shown(v.page.locator('.lobby-name', { hasText: LOBBY }), 'the toolbar lobby name');
      await v.count(v.page.getByRole('banner').locator('.lobby-name'), 1, 'the toolbar, as the banner landmark');
      await v.count(v.page.getByRole('main'), 1, 'the main landmark');
      await v.lacks('Special Roles Available');
      await v.count(v.button('Start Game'), 0, 'Start Game button');
      // the start option can be set while the lobby fills
      await v.count(v.checkbox('In-game log'), 1, 'the In-game log option');
    } },
  { name: 'lobby-admin-5', scene: 'lobby-admin-5',
    check: async v => {
      await v.sees(['Players', 'Special Roles Available', '5 players: 3 good, 2 evil']);
      await v.count(v.page.locator('.v-list').first().locator('.v-list-item'), 5, 'player rows');
      await v.count(v.button(/^Kick /), 4, 'kick buttons (everyone but the admin)');
      await v.disabled(v.button('Move ALICE up'), 'Move ALICE up');
      await v.enabled(v.button('Move ALICE down'), 'Move ALICE down');
      for (const [role, on] of [['MERLIN', true], ['PERCIVAL', true], ['MORGANA', true], ['MORDRED', false], ['OBERON', false], ['ASSASSIN', false]]) {
        await until(`role ${role} ${on ? 'ticked' : 'unticked'}`, async () => (await v.checkbox(role).isChecked()) === on, TIMEOUT);
      }
      await v.enabled(v.button('Start Game'), 'Start Game');
      // the team icon is the only good/evil cue of a role
      await v.count(v.page.getByRole('img', { name: 'Good team' }), 2, 'good team icons (MERLIN, PERCIVAL)');
      await v.count(v.page.getByRole('img', { name: 'Evil team' }), 4, 'evil team icons');
    },
    then: async v => {
      // seating and role changes are local until the game is started with them
      await v.press(v.button('Move BOB up'));
      await until('BOB in the first seat', async () => /BOB/.test(await v.page.locator('.v-list-item').first().innerText()), TIMEOUT);
      await v.press(v.checkbox('MORDRED'));
      await v.press(v.checkbox('In-game log'));
      await v.press(v.button('Start Game'));
      await v.called('startGame', {
        lobby: LOBBY,
        playerList: ['BOB', 'ALICE', 'CARL', 'DAVE', 'EVE'],
        roles: ['MERLIN', 'PERCIVAL', 'MORGANA', 'MORDRED'],
        options: { inGameLog: true },
      });
      await v.enabled(v.button('Start Game'), 'Start Game');   // the offline failure released it
    } },
  { name: 'lobby-roles-overflow', scene: 'lobby-admin-5',
    check: async v => {
      // more special evil roles than evil seats: the admin is told which the server will
      // leave out (the last in the catalog, ASSASSIN first), and may start anyway
      await v.press(v.checkbox('MORDRED'));
      await v.lacks('will be left out');   // MORGANA and MORDRED: two for two seats
      await v.press(v.checkbox('ASSASSIN'));
      const warning = 'ASSASSIN will be left out: a 5-player game has only 2 evil seats.';
      await v.shown(v.page.getByRole('alert').filter({ hasText: warning }), 'the warning');
      await v.press(v.checkbox('OBERON'));
      await v.sees('OBERON and ASSASSIN will be left out');
      await v.enabled(v.button('Start Game'), 'Start Game');
    },
    then: async v => {
      await v.press(v.checkbox('OBERON'));
      await v.press(v.checkbox('MORDRED'));
      await v.lacks('will be left out');
    } },
  { name: 'lobby-seat-keyboard', scene: 'lobby-admin-5',
    check: async v => {
      // the focus stays with the player being moved: pressing on walks them down the
      // table, and at the end it passes to their other arrow
      const order = () => v.page.locator('.v-list').first().locator('.v-list-item').evaluateAll(rows => rows.map(r => r.innerText.trim()).join(','));
      const expect = async (seats, focus) => {
        let got;
        await until(`seating ${seats} with the focus on ${focus}`, async () => {
          got = [await order(), await v.page.evaluate(() => document.activeElement && document.activeElement.getAttribute('aria-label'))];
          return got[0] === seats && got[1] === focus;
        }, TIMEOUT).catch(() => { throw new Error(`expected seating ${seats} with the focus on ${focus}, got ${JSON.stringify(got)}`); });
      };
      await v.page.getByRole('button', { name: 'Move BOB down' }).focus();
      await v.key('Enter');
      await expect('ALICE,CARL,BOB,DAVE,EVE', 'Move BOB down');
      await v.key('Enter');
      await expect('ALICE,CARL,DAVE,BOB,EVE', 'Move BOB down');
      await v.key('Enter');
      await expect('ALICE,CARL,DAVE,EVE,BOB', 'Move BOB up');
      await v.key('Enter');
      await expect('ALICE,CARL,DAVE,BOB,EVE', 'Move BOB up');
      await v.page.getByRole('button', { name: 'Move CARL up' }).focus();
      await v.key('Enter');
      await expect('CARL,ALICE,DAVE,BOB,EVE', 'Move CARL down');
    } },
  { name: 'lobby-seat-drag', scene: 'lobby-admin-5',
    check: async v => {
      // dragging BOB's handle onto DAVE's row seats BOB there, with a mouse and with a
      // finger, and leaves no drag ghost behind
      const rows = v.page.locator('.v-list').first().locator('.v-list-item');
      const order = () => rows.evaluateAll(rs => rs.map(r => r.innerText.trim()).join(','));
      const handle = v.page.locator('[class*="drag_handle"]').nth(1);
      // the icon fonts are stubbed here, so give the grip icons the size of their glyph
      await v.page.locator('[class*="drag_handle"] i').evaluateAll(icons => icons.forEach(i => Object.assign(i.style, { display: 'inline-block', width: '16px', height: '16px' })));
      const from = await handle.boundingBox(), to = await rows.nth(3).boundingBox();
      const [x0, y0, y1] = [from.x + from.width / 2, from.y + from.height / 2, to.y + to.height / 2];
      const engine = v.page.context().browser().browserType().name();
      if (!v.touch) {
        await v.page.mouse.move(x0, y0);
        await v.page.mouse.down();
        for (let i = 1; i <= 8; i++) await v.page.mouse.move(x0, y0 + (y1 - y0) * i / 8);
        await v.page.mouse.up();
      } else {
        // a touch that starts on the handle is the drag's, not the page's to pan
        const action = await handle.evaluate(h => getComputedStyle(h).touchAction);
        if (action !== 'none') throw new Error(`the drag handle has touch-action ${action}`);
        // and the handle takes a finger anywhere up and down its row
        const hit = await v.page.evaluate(([x, y]) => [-10, 10].every(dy => { const e = document.elementFromPoint(x, y + dy); return e && e.closest('[class*="drag_handle"]'); }), [x0, y0]);
        if (!hit) throw new Error('the drag handle does not take a touch just above or below it');
        if (engine !== 'chromium') {
          // Playwright can only tap on this engine: a tap leaves the seats as they are
          await v.page.touchscreen.tap(x0, y0);
          await sleep(300);
          await v.count(v.page.locator('[class*="drag_ghost"]'), 0, 'drag ghosts after a tap');
          if (await order() !== 'ALICE,BOB,CARL,DAVE,EVE') throw new Error(`a tap on the handle reseated: ${await order()}`);
          return;
        }
        const cdp = await v.page.context().newCDPSession(v.page);
        const touch = (type, y) => cdp.send('Input.dispatchTouchEvent', { type, touchPoints: type === 'touchEnd' ? [] : [{ x: x0, y, id: 1 }] });
        await touch('touchStart', y0);
        for (let i = 1; i <= 8; i++) { await touch('touchMove', y0 + (y1 - y0) * i / 8); await sleep(20); }
        await touch('touchEnd');
      }
      let got;
      await until('BOB in DAVE\'s seat', async () => (got = await order()) === 'ALICE,CARL,DAVE,BOB,EVE', TIMEOUT)
        .catch(() => { throw new Error(`expected the seating ALICE,CARL,DAVE,BOB,EVE, got ${got}`); });
      await v.count(v.page.locator('[class*="drag_ghost"]'), 0, 'drag ghosts');
    } },
  { name: 'lobby-seat-arrow-race', scene: 'lobby-admin-5',
    check: async v => {
      // a seat arrow pressed before the page has caught up with a join moves the seat in
      // the lobby as it now is, without dropping the newcomer
      await v.page.evaluate(() => {
        __scene('lobby-admin-10');   // the five, and five more who have joined
        document.querySelector('[aria-label="Move BOB down"]').click();
      });
      await v.count(v.page.locator('.v-list').first().locator('.v-list-item'), 10, 'player rows');
      await v.sees('10 players: 6 good, 4 evil');
      await v.press(v.button('Start Game'));
      await v.called('startGame', {
        lobby: LOBBY,
        playerList: ['ALICE', 'CARL', 'BOB', 'DAVE', 'EVE', 'FRANK', 'GRACE', 'HEIDI', 'IVAN', 'JUDY'],
        roles: ['MERLIN', 'PERCIVAL', 'MORGANA'],
        options: { inGameLog: false },
      });
    } },
  { name: 'lobby-kick-dialog', scene: 'lobby-admin-5',
    check: async v => {
      await v.press(v.button('Kick BOB'));
      await v.sees(['Kick BOB?', 'Do you wish to kick BOB from the lobby?'], v.dialog);
      await v.dialogNamed('Kick BOB?');
      await v.shown(v.button('Cancel', v.dialog), 'Cancel');
    },
    then: async v => {
      await v.press(v.button('Cancel', v.dialog));
      await v.gone(v.dialog, 'the kick dialog');
      await v.notCalled('kickPlayer');
      await v.press(v.button('Kick CARL'));
      await v.press(v.button('Kick CARL', v.dialog));
      await v.called('kickPlayer', { lobby: LOBBY, name: 'CARL' });
      await v.gone(v.dialog, 'the kick dialog');
      // the offline failure is told, and CARL can be kicked again
      await v.shown(v.page.locator('.toast.toast-error'), 'the error toast');
      await v.enabled(v.button('Kick CARL'), 'Kick CARL');
    } },
  { name: 'lobby-kick-follows-roster', scene: 'lobby-admin-10',
    check: async v => {
      // the confirmation stays up while others come and go...
      await v.press(v.button('Kick BOB'));
      await v.dialogNamed('Kick BOB?');
      await v.page.evaluate(() => __scene('lobby-admin-5'));
      await sleep(300);
      await v.sees('Do you wish to kick BOB from the lobby?', v.dialog);
      await v.press(v.button('Cancel', v.dialog));
      await v.gone(v.dialog, 'the kick dialog');
      // ... and goes once its player has left
      await v.page.evaluate(() => __scene('lobby-admin-10'));
      await v.press(v.button('Kick FRANK'));
      await v.dialogNamed('Kick FRANK?');
      await v.page.evaluate(() => __scene('lobby-admin-5'));
      await v.gone(v.dialog, 'the kick dialog');
      // and does not come back with the name
      await v.page.evaluate(() => __scene('lobby-admin-10'));
      await sleep(300);
      await v.count(v.dialog, 0, 'open dialogs');
      await v.notCalled('kickPlayer');
    } },
  { name: 'lobby-kick-in-flight', scene: 'lobby-admin-5',
    check: async v => {
      // a kick under way cannot be sent again (the second would fail: "No such user")
      await v.respond(call => (call.name === 'kickPlayer' ? new Promise(() => {}) : undefined));
      // by keyboard, which the dialog's close returns to the row's button: that waits,
      // but stays focusable (a disabled one would leave the focus on the page root)
      const kickCarl = 'ul.v-list button[aria-label="Kick CARL"]';
      await v.page.locator(kickCarl).focus();
      await v.key('Enter');
      await v.dialogNamed('Kick CARL?');
      await v.button('Kick CARL', v.dialog).first().focus();
      await v.key('Enter');
      await v.gone(v.dialog, 'the kick dialog');
      await v.disabled(v.button('Kick CARL'), 'Kick CARL');
      await v.shown(v.page.locator('button[aria-busy="true"][aria-disabled="true"][aria-label="Kick CARL"]'), 'Kick CARL, busy');
      await v.focused(kickCarl, 'Kick CARL');
      await v.enabled(v.button('Kick BOB'), 'Kick BOB');
      // and pressing it again does nothing
      await v.key('Enter');
      await sleep(300);
      await v.count(v.dialog, 0, 'open dialogs');
      await v.called('kickPlayer', { lobby: LOBBY, name: 'CARL' });
    } },
  { name: 'lobby-role-info-dialog', scene: 'lobby-admin-5',
    check: async v => {
      await v.press(v.button('About MERLIN'));
      await v.sees(['MERLIN', 'Merlin sees all evil people'], v.dialog);
      await v.dialogNamed('MERLIN');
      await v.shown(v.button('Close', v.dialog), 'the Close button');
    },
    then: async v => {
      await v.key('Escape');
      await v.gone(v.dialog, 'the role dialog');
      // a tap inside leaves it open, a tap on the dimmed page closes it (WebKit on touch
      // only does that through the dialog's own scrim)
      await v.press(v.button('About MERLIN'));
      await v.press(v.text('Merlin sees all evil people', v.dialog));
      await sleep(300);
      await v.sees('Merlin sees all evil people', v.dialog);
      await v.pressOutside();
      await v.gone(v.dialog, 'the role dialog');
      await v.press(v.button('About MERLIN'));
      await v.press(v.button('Close', v.dialog));
      await v.gone(v.dialog, 'the role dialog');
      await v.press(v.checkbox('MORDRED'));   // the page is usable again
      await until('MORDRED ticked', () => v.checkbox('MORDRED').isChecked(), TIMEOUT);
    } },
  { name: 'lobby-dialog-gone-with-the-lobby', scene: 'lobby-member-5',
    check: async v => {
      // a role dialog left open when the game starts goes with the lobby, instead of
      // staying up over the board, where it could pass for the player's own role
      await v.press(v.button('About MORGANA'));
      await v.dialogNamed('MORGANA');
      await v.page.evaluate(() => __scene('game-start-dialog'));
      await v.dialogNamed('Game started');
      await v.count(v.dialog, 1, 'open dialog');
      await v.press(v.button('View Role', v.dialog));
      await v.sees('Your role is MERLIN.', v.sheet);
      await v.press(v.button('Close', v.sheet));
      await v.count(v.dialog, 0, 'open dialogs');
      await v.lacks('Morgana appears');
      // nor does it come back with the lobby
      await v.page.evaluate(() => __scene('lobby-member-5'));
      await v.sees('Waiting for ALICE to start game...');
      await sleep(300);
      await v.count(v.dialog, 0, 'open dialogs');
    } },
  { name: 'lobby-quit-dialog', scene: 'lobby-admin-5',
    check: async v => {
      await v.press(v.quitButton);
      await v.sees(['Leave Lobby?', 'Are you sure you want to proceed?'], v.dialog);
      await v.dialogNamed('Leave Lobby?');
      await v.count(v.page.getByRole('button', { name: 'Quit', exact: true }), 1, 'button named Quit (also with its label hidden on a phone)');
      await v.lacks('The current game will be canceled', v.dialog);
    },
    then: async v => {
      await v.press(v.button('Nevermind', v.dialog));
      await v.gone(v.dialog, 'the quit dialog');
      await v.press(v.quitButton);
      await v.press(v.button('Leave Lobby', v.dialog));
      await v.called('leaveLobby', { lobby: LOBBY });
    } },
  { name: 'lobby-quit-dialog-kicked', scene: 'lobby-member-5',
    check: async v => {
      // kicked (or the lobby deleted) with the Quit dialog open: the dialog goes with the
      // lobby's toolbar, rather than offer to leave a lobby the player is no longer in
      await v.press(v.quitButton);
      await v.dialogNamed('Leave Lobby?');
      await v.page.evaluate(() => __scene('lobby-select'));
      await v.shown(v.button('Create Lobby'), 'Create Lobby');
      await v.count(v.dialog, 0, 'open dialogs');
      // and the next lobby's Quit starts closed
      await v.page.evaluate(() => __scene('lobby-member-5'));
      await v.shown(v.quitButton, 'the Quit button');
      await sleep(300);
      await v.count(v.dialog, 0, 'open dialogs');
    } },
  { name: 'lobby-quit-in-flight', scene: 'lobby-member-5',
    check: async v => {
      // until the server answers, Quit waits for it: on a slow connection a second press
      // would send the request again, and its "You are not in that lobby" would report a
      // failure of what had worked
      await v.respond(call => (call.name === 'leaveLobby' ? new Promise(() => {}) : undefined));
      // by keyboard: the dialog's close returns the focus to Quit, which waits but stays
      // focusable
      await v.quitButton.first().focus();
      await v.key('Enter');
      await v.dialogNamed('Leave Lobby?');
      await v.button('Leave Lobby', v.dialog).first().focus();
      await v.key('Enter');
      await v.gone(v.dialog, 'the quit dialog');
      await v.disabled(v.quitButton, 'the Quit button');
      await v.shown(v.quitButton.locator('[class*="spinner"]'), 'its spinner');
      await v.focused('header button[aria-label="Quit"]', 'the Quit button');
      await v.key('Enter');
      await sleep(300);
      await v.count(v.dialog, 0, 'open dialogs');
      await v.called('leaveLobby', { lobby: LOBBY });
    } },
  { name: 'lobby-toast', scene: 'lobby-admin-5',
    check: async v => {
      await v.page.evaluate(() => __harness.toast('FRANK joined the lobby'));
      await v.shown(v.toast.filter({ hasText: 'FRANK joined the lobby' }), 'the toast');
      // a long one may use the whole width of a phone (it used to wrap at half of it)
      const long = "Couldn't reach the game server. Some actions may fail — try reloading.";
      await v.page.evaluate(text => __harness.toast(text), long);
      await v.shown(v.toast.filter({ hasText: long }), 'the long toast');
      const width = await v.page.evaluate(text => {
        const toast = [...document.querySelectorAll('.toast')].find(t => t.textContent === text);
        return { toast: toast.getBoundingClientRect().width, page: document.documentElement.clientWidth };
      }, long);
      if (width.toast > width.page - 24 + 0.5) throw new Error(`the long toast is ${width.toast} px wide in a ${width.page} px page`);
      if (width.page < 600 && width.toast < width.page - 24 - 1) throw new Error(`the long toast wraps at ${width.toast} px in a ${width.page} px page`);
      // a notice takes no taps: whatever is under it, or beside it in its row, gets them
      const catchers = await v.page.evaluate(() => [...document.querySelectorAll('.toast')].flatMap(t => {
        const r = t.getBoundingClientRect(), y = r.top + r.height / 2;
        return [[r.left + r.width / 2, y], [4, y], [document.documentElement.clientWidth - 4, y]]
          .map(([x, y]) => document.elementFromPoint(x, y))
          .filter(e => e && e.closest('#toast-container'))
          .map(e => e.className || e.id);
      }));
      if (catchers.length) throw new Error(`the toasts catch taps: ${catchers.join(', ')}`);
      // screen readers announce them: they go into a live region that was there before them
      const region = await v.page.evaluate(() => {
        const c = document.getElementById('toast-container');
        return c && { role: c.getAttribute('role'), live: c.getAttribute('aria-live'), toasts: c.querySelectorAll('.toast').length };
      });
      if (!region || region.role !== 'status' || region.live !== 'polite' || region.toasts !== 2) throw new Error(`the toasts are not in the live region: ${JSON.stringify(region)}`);
    } },
  { name: 'lobby-toast-error', scene: 'lobby-admin-5',
    check: async v => {
      const error = v.page.locator('.toast.toast-error');
      const shownAt = Date.now();
      await v.page.evaluate(() => __harness.toast('Network error', 'error'));
      await v.shown(error.filter({ hasText: 'Network error' }), 'the error toast');
      // at most three toasts, and a burst of notices pushes out notices, not the error
      await v.page.evaluate(() => ['ALICE', 'BOB', 'CARL'].forEach(p => __harness.toast(`${p} joined the lobby`)));
      await v.count(v.toast, 3, 'toasts');
      await v.count(error, 1, 'error toasts');
      await v.lacks('ALICE joined the lobby');
      // it outlives the 2.5 s of a notice...
      await sleep(3000 - (Date.now() - shownAt));
      await v.lacks('CARL joined the lobby');
      await v.shown(error, 'the error toast after 3 s');
      // ... unless it is dismissed
      await v.press(error);
      await until('the error toast to be dismissed', async () => (await error.count()) === 0, 500);
    },
    then: async v => {
      // dismissing an error toast shown over a dialog leaves the dialog open
      await v.press(v.quitButton);
      await v.sees('Leave Lobby?', v.dialog);
      const text = "Couldn't reach the game server. Some actions may fail — try reloading.";
      await v.page.evaluate(text => __harness.toast(text, 'error'), text);
      await toastOnTop(v, text);
      await v.press(v.toast.filter({ hasText: text }));
      await v.gone(v.toast, 'the error toast');
      await sleep(300);
      await v.sees('Leave Lobby?', v.dialog);
      await v.notCalled('leaveLobby');
    } },
  { name: 'lobby-toast-over-dialog', scene: 'lobby-admin-5',
    check: async v => {
      // a toast shown while a dialog is open paints above the dialog and its backdrop,
      // without taking the focus or closing the dialog
      await v.press(v.quitButton);
      await v.sees('Leave Lobby?', v.dialog);
      const focus = () => v.page.evaluate(() => document.activeElement && document.activeElement.outerHTML.slice(0, 120));
      const focused = await focus();
      await v.page.evaluate(() => __harness.toast('ALICE has proposed a team'));
      await toastOnTop(v, 'ALICE has proposed a team');
      if (await focus() !== focused) throw new Error(`the toast moved the focus to ${await focus()}`);
      await v.sees('Leave Lobby?', v.dialog);
    },
    then: async v => {
      // a dialog opened while a toast is showing does not cover it either, and raising
      // the toast above it does not replay its entry animation
      await v.press(v.button('Nevermind', v.dialog));
      await v.gone(v.dialog, 'the quit dialog');
      await v.page.evaluate(() => __harness.toast('BOB left the lobby'));
      await until('the toast to settle', () => v.page.evaluate(() => [...document.querySelectorAll('.toast')].every(t => t.getAnimations().length === 0)), TIMEOUT);
      await v.page.evaluate(() => {
        window.restarts = 0;
        document.getElementById('toast-container').addEventListener('animationstart', () => window.restarts++);
      });
      await v.press(v.quitButton);
      await v.sees('Leave Lobby?', v.dialog);
      await toastOnTop(v, 'BOB left the lobby');
      if (await v.page.evaluate(() => window.restarts)) throw new Error('raising the toasts restarted their animation');
    } },
  { name: 'lobby-admin-10', scene: 'lobby-admin-10',
    check: async v => {
      await v.sees(['10 players: 6 good, 4 evil', 'JUDY']);
      await v.count(v.button(/^Kick /), 9, 'kick buttons');
      await v.enabled(v.button('Start Game'), 'Start Game');
    } },
  { name: 'lobby-admin-11', scene: 'lobby-admin-11',
    check: async v => {
      await v.sees(['Cannot start game with more than 10 players', 'KEVIN']);
      await v.lacks('Special Roles Available');
      await v.count(v.button('Start Game'), 0, 'Start Game button');
    } },
  { name: 'lobby-admin-long-names', scene: 'lobby-admin-long-names',
    check: async v => {
      await v.sees(['MAXIMILIANALEXANDRIA', 'WWWWWWWWWWWWWWWWWWWW', 'BARTHOLOMEWTHEBOLDER']);
      await v.count(v.button(/^Kick /), 4, 'kick buttons');
      // long names are cut short with an ellipsis rather than pushing the kick buttons
      // off a phone screen
      await fitsViewport(v, v.button(/^Kick /), 'kick buttons');
      // and only the name gives up room: the seat arrows and the seat icon before it keep
      // theirs, rather than slide under it. (The icon font is stubbed without CDN=allow,
      // so the icons get the size of their glyphs here.)
      const overlaps = await v.page.evaluate(() => {
        for (const i of document.querySelectorAll('.v-list i')) { i.style.display = 'inline-block'; i.style.width = '1.25em'; }
        return [...document.querySelectorAll('ul.v-list > li')].flatMap(li => {
          const prepend = li.querySelector('[class*="li_prepend"]'), title = li.querySelector('[class*="li_title"]');
          const last = prepend.lastElementChild.getBoundingClientRect().right, left = title.getBoundingClientRect().left;
          return last > left + 0.5 ? [`${title.textContent}: ${Math.round(last)} > ${Math.round(left)}`] : [];
        });
      });
      if (overlaps.length) throw new Error(`the name runs over the icons before it: ${overlaps.join(', ')}`);
    } },
  { name: 'lobby-member-long-name', scene: 'lobby-member-long-name',
    check: async v => {
      await v.sees('Waiting for ALICE to start game...');
      // the toolbar's name button is capped (the name ellipsized) and the Quit button
      // stays on screen
      await fitsViewport(v, v.quitButton, 'the Quit button');
      await fitsViewport(v, v.userButton, 'the name button');
      const width = (await v.userButton.boundingBox()).width;
      const cap = v.page.viewportSize().width < 600 ? 120 : 160;
      if (width > cap + 0.5) throw new Error(`the name button is ${width} px wide, more than ${cap}`);
      await v.press(v.userButton);
      await v.sees('Your Stats', v.sheet);
    } },
  { name: 'lobby-member-5', scene: 'lobby-member-5',
    check: async v => {
      await v.sees(['Players', 'Special Roles Available', '5 players: 3 good, 2 evil', 'Waiting for ALICE to start game...']);
      await v.count(v.button(/^(Start Game|Kick |Move )/), 0, 'admin-only buttons');
      await v.count(v.checkbox('MERLIN'), 0, 'role checkboxes');
      await v.count(v.checkbox('In-game log'), 0, 'the In-game log option (a start option)');
      await v.count(v.button(/^About /), 6, 'role info buttons');
    } },
  { name: 'lobby-member-10', scene: 'lobby-member-10',
    check: async v => {
      await v.sees(['10 players: 6 good, 4 evil', 'Waiting for ALICE to start game...']);
      await v.count(v.button(/^(Kick|Move) /), 0, 'admin-only buttons');
    } },
  { name: 'lobby-stats-sheet', scene: 'lobby-stats-sheet',
    check: async v => {
      await v.sees(['When the game starts, you will see your role here.', 'Your Stats', 'Win Rate'], v.sheet);
      await v.dialogNamed('Your stats');
      await sheetSpansViewport(v);
    },
    then: async v => {
      await v.key('Escape');
      await v.gone(v.sheet, 'the sheet');
      await v.press(v.userButton);
      await v.sees('Your Stats', v.sheet);
      await v.pressOutside();
      await v.gone(v.sheet, 'the sheet');
      await v.press(v.userButton);
      await v.press(v.button('Close', v.sheet));
      await v.gone(v.sheet, 'the sheet');
    } },
  { name: 'lobby-spectator', scene: 'lobby-spectator',
    check: async v => {
      await v.sees(['Players', 'FRANK', 'Waiting for ALICE to start game...']);
      await v.lacks(['Team Proposal', 'Approve']);
    } },

  // -- a game: start and roles --
  { name: 'game-start-dialog', scene: 'game-start-dialog',
    check: async v => {
      await v.sees(['Game Started', 'A new game has started.'], v.dialog);
      await v.dialogNamed('Game started');
      await v.shown(v.button('View Role', v.dialog), 'View Role');
      await v.pressOutside();   // persistent: only View Role (or Esc) gets past it
      await sleep(300);
      await v.sees('Game Started', v.dialog);
    },
    then: async v => {
      await v.press(v.button('View Role', v.dialog));
      await v.sees('Your role is MERLIN.', v.sheet);
      await v.lacks('Game Started');
    } },
  { name: 'game-restarted', scene: 'game-restarted',
    check: async v => {
      await v.sees(['Game Started', 'A new game has started.'], v.dialog);
      await v.dialogNamed('Game started');
    },
    then: async v => {
      await v.press(v.button('View Role', v.dialog));
      await v.sees('Your role is MERLIN.', v.sheet);
    } },
  { name: 'game-role-merlin', scene: 'game-role-merlin',
    check: async v => {
      await v.sees(['Your role is MERLIN.', 'You are on the good team.', 'Merlin sees all evil people', 'You see BOB and DAVE.'], v.sheet);
      await v.dialogNamed('Your role');
      await v.lacks('You are also the ASSASSIN', v.sheet);
      await v.shown(v.button('Close', v.sheet), 'the Close button');
      await sheetSpansViewport(v);
    },
    then: async v => {
      await v.key('Escape');
      await v.gone(v.sheet, 'the role sheet');
      await v.press(v.userButton);
      await v.sees('Your role is MERLIN.', v.sheet);
      // a tap inside leaves it open, a tap on the dimmed page closes it, and the board is
      // usable afterwards (iOS used to keep the sheet up and the page inert)
      await v.press(v.text('You see BOB and DAVE.', v.sheet));
      await sleep(300);
      await v.sees('Your role is MERLIN.', v.sheet);
      await v.pressOutside();
      await v.gone(v.sheet, 'the role sheet');
      await v.press(v.exact('Roles'));
      await v.sees('PERCIVAL');
      await v.press(v.userButton);
      await v.press(v.button('Close', v.sheet));
      await v.gone(v.sheet, 'the role sheet');
    } },
  { name: 'game-role-assassin', scene: 'game-role-assassin',
    check: async v => {
      await v.sees(['Your role is EVIL MINION.', 'You are on the evil team.', 'You are also the ASSASSIN! It will be up to you to identify MERLIN', 'You see BOB.'], v.sheet);
      // the description is a full sentence among sentences
      await v.sees('He can see other evil people (except Oberon).', v.sheet);
    } },
  { name: 'game-role-assassin-role', scene: 'game-role-assassin-role',
    check: async v => {
      await v.sees(['Your role is ASSASSIN.', 'guaranteed to be the Assassin', 'It will be up to you to identify MERLIN'], v.sheet);
      // not told they are "also" the role they were just told they have
      await v.lacks('You are also the ASSASSIN', v.sheet);
    } },
  { name: 'game-role-loyal', scene: 'game-role-loyal',
    check: async v => {
      await v.sees(['Your role is LOYAL FOLLOWER.', 'You are on the good team.', 'You do not see anyone.'], v.sheet);
    } },

  // -- a game: team proposal --
  { name: 'game-proposal-proposer', scene: 'game-proposal-proposer',
    check: async v => {
      await v.sees(['Mission 1', 'CURRENT', 'Team Size: 2', 'Team Proposal (1/5)', 'Propose a team of 2']);
      await v.count(v.missionTabs, 5, 'mission tabs');
      await v.count(v.tickableBoxes, 5, 'selectable players');
      await v.disabled(v.button('Propose Team'), 'Propose Team');
      // the team sizes on the mission tabs and the proposal number on the crown are read
      // at a glance: not in 8 px type, and the crown fits its column
      const sizes = await v.page.evaluate(() => {
        const crown = document.querySelector('.fa-layers:has(.fa-crown)');
        return {
          tabs: [...document.querySelectorAll('button[class*="tab_mission"] .fa-layers > span[class*="layers_text"]')].map(n => parseFloat(getComputedStyle(n).fontSize)),
          crown: parseFloat(getComputedStyle(crown.querySelector('span')).fontSize),
          crownBox: crown.getBoundingClientRect().width,
          column: crown.parentElement.getBoundingClientRect().width,
        };
      });
      if (sizes.tabs.length !== 5 || sizes.tabs.some(f => f < 12) || sizes.crown < 12 || sizes.crownBox > sizes.column + 0.5) throw new Error(`numerals and crown: ${JSON.stringify(sizes)}`);
    },
    then: async v => {
      // each box is named by the player's name alone (not "1 ALICE": the crown's numeral
      // stays out of it), and the crown and the hammer say what they mean
      for (const name of ['ALICE', 'BOB', 'EVE']) await v.count(v.page.getByRole('checkbox', { name, exact: true }), 1, `the checkbox named ${name}`);
      await v.count(v.page.getByRole('img', { name: 'ALICE is proposing the next team (proposal 1 of 5)', exact: true }), 1, 'the named crown');
      await v.count(v.page.getByRole('img', { name: /^EVE has the hammer: / }), 1, 'the named hammer');
      // a tap on the crown explains it on a touch screen (where its tooltip cannot
      // open), and leaves the box alone
      await v.press(v.page.getByRole('img', { name: /^ALICE is proposing/ }));
      if (v.touch) await v.shown(v.toast.filter({ hasText: 'ALICE is proposing the next team' }), 'the crown explained in a toast');
      else await v.sees('ALICE is proposing the next team');   // the tooltip of the hovered crown
      await sleep(300);
      if (!v.touch) await v.count(v.toast, 0, 'toasts after a click with a mouse');
      if (await v.playerBox('ALICE').isChecked()) throw new Error('a tap on the crown ticked ALICE');
      // a tap on a name ticks that player
      await v.press(v.exact('CARL'));
      await until('CARL ticked', () => v.playerBox('CARL').isChecked(), TIMEOUT);
      await v.press(v.exact('CARL'));
      await until('CARL unticked', async () => !(await v.playerBox('CARL').isChecked()), TIMEOUT);
      await v.press(v.playerBox('ALICE'));
      await v.press(v.playerBox('BOB'));
      await v.enabled(v.button('Propose Team'), 'Propose Team');
      await v.press(v.button('Propose Team'));
      await v.called('proposeTeam', { lobby: LOBBY, name: 'ALICE', mission: 0, proposal: 0, team: ['ALICE', 'BOB'] });
    } },
  { name: 'game-proposal-other', scene: 'game-proposal-other',
    check: async v => {
      await v.sees(['Team Proposal (1/5)', 'Waiting for ALICE to propose a team of 2']);
      await v.count(v.tickableBoxes, 0, 'selectable players');
      await v.count(v.button('Propose Team'), 0, 'Propose Team button');
    } },
  { name: 'game-roles-tab', scene: 'game-proposal-other',
    check: async v => {
      await v.tabs('Participants', ['Players', 'Roles'], 'Players');
      await v.press(v.exact('Roles'));
      await v.tabs('Participants', ['Players', 'Roles'], 'Roles');
      await v.sees(['MERLIN', 'PERCIVAL', 'LOYAL FOLLOWER', 'MORGANA', 'EVIL MINION']);
      await v.lacks(['MORDRED', 'OBERON']);
      // in catalogue order, good first, although the game document lists evil first
      const order = ['MERLIN', 'PERCIVAL', 'LOYAL FOLLOWER', 'MORGANA', 'EVIL MINION'];
      let rows;
      await until('the roles in catalogue order', async () => JSON.stringify(rows = await v.page.locator('.v-list-item').evaluateAll(items => items.map(i => i.textContent.trim()))) === JSON.stringify(order), TIMEOUT)
        .catch(() => { throw new Error(`the Roles tab lists ${JSON.stringify(rows)}, expected ${JSON.stringify(order)}`); });
      // each role's description is a tap away, as in the lobby (a hover tooltip was the
      // only way, out of reach on touch and keyboard)
      await v.count(v.button(/^About /), 5, 'role info buttons');
    },
    then: async v => {
      await v.press(v.button('About MORGANA'));
      await v.sees('Morgana appears indistinguishable from Merlin to Percival.', v.dialog);
      await v.dialogNamed('MORGANA');
      await v.pressOutside();
      await v.gone(v.dialog, 'the role dialog');
      // and a key press away
      await v.page.getByRole('button', { name: 'About PERCIVAL', exact: true }).focus();
      await v.key('Enter');
      await v.dialogNamed('PERCIVAL');
      await v.key('Escape');
      await v.gone(v.dialog, 'the role dialog');
      await v.press(v.exact('Players'));
      await v.sees(['CARL', 'DAVE']);
      // a role dialog open when the game ends goes with the board
      await v.press(v.exact('Roles'));
      await v.press(v.button('About MERLIN'));
      await v.dialogNamed('MERLIN');
      await v.page.evaluate(() => __scene('end-canceled'));
      await v.dialogNamed('Game over');
      await v.count(v.dialog, 1, 'open dialog');
      await v.lacks('Merlin sees all evil people');
    } },
  { name: 'game-proposal-after-rejection', scene: 'game-proposal-after-rejection',
    check: async v => {
      await v.sees(['Mission 2', 'Team Size: 3', 'Team Proposal (2/5)', 'Propose a team of 3']);
      await v.count(v.tickableBoxes, 5, 'selectable players');
      // the ring around the vote of those on the last team (BOB, DAVE, EVE) is drawn
      // larger than the vote icon, which stays painted above it
      const layers = await v.page.locator('.v-list [class*="li_append"] .fa-layers').evaluateAll(ls => ls.map(l => [...l.children].map(i => `${i.classList.contains('fa-circle') ? 'ring' : 'vote'}:${getComputedStyle(i).transform !== 'none' ? 'grown' : getComputedStyle(i).position}`).join(' ')));
      const expected = ['vote:relative', 'ring:grown vote:relative', 'vote:relative', 'ring:grown vote:relative', 'ring:grown vote:relative'];
      if (JSON.stringify(layers) !== JSON.stringify(expected)) throw new Error(`status layers ${JSON.stringify(layers)}, expected ${JSON.stringify(expected)}`);
    },
    then: async v => {
      // three ticks before the next frame (a stalled phone, queued taps) all count, and
      // the boxes stay in step with the selection
      await v.page.evaluate(() => { const b = [...document.querySelectorAll('.v-list input[type="checkbox"]:not([disabled])')]; b[0].click(); b[2].click(); b[3].click(); });
      await v.enabled(v.button('Propose Team'), 'Propose Team');
      const ticks = () => v.tickableBoxes.evaluateAll(b => b.map(x => x.checked));
      let got;
      await until('the ticked boxes', async () => JSON.stringify(got = await ticks()) === JSON.stringify([true, false, true, true, false]), TIMEOUT)
        .catch(() => { throw new Error(`ticked: ${JSON.stringify(got)}`); });
      // a fourth drops the oldest
      await v.press(v.tickableBoxes.nth(4));
      await until('the oldest tick dropped', async () => JSON.stringify(got = await ticks()) === JSON.stringify([false, false, true, true, true]), TIMEOUT)
        .catch(() => { throw new Error(`ticked after a fourth: ${JSON.stringify(got)}`); });
      await v.press(v.button('Propose Team'));
      await v.called('proposeTeam', { lobby: LOBBY, name: 'CARL', mission: 1, proposal: 1, team: ['CARL', 'DAVE', 'EVE'] });
    } },
  { name: 'game-proposal-hammer', scene: 'game-proposal-hammer',
    check: async v => {
      await v.sees(['Mission 3', 'Team Proposal (5/5)', 'Propose a team of 2']);
      await v.count(v.page.getByRole('checkbox', { name: 'CARL', exact: true }), 1, 'the checkbox named CARL');
      await v.count(v.page.getByRole('img', { name: 'CARL is proposing the next team (proposal 5 of 5)', exact: true }), 1, 'the named crown');
    } },

  // -- a game: proposal vote --
  { name: 'game-vote', scene: 'game-vote',
    check: async v => {
      await v.sees(['Team Proposal Vote (1/5)', "Voting for ALICE's team of ALICE and BOB"]);
      await v.count(v.page.getByRole('main').getByRole('button', { name: 'Approve' }), 1, 'the board, in the main landmark');
      await v.count(v.page.getByRole('banner').locator('.lobby-name'), 1, 'the toolbar, as the banner landmark');
      await v.enabled(v.button('Approve'), 'Approve');
      await v.enabled(v.button('Reject'), 'Reject');
      await v.count(v.tickableBoxes, 0, 'selectable players');
      // the proposed team is ticked with a coloured mark, not a grey disabled checkbox
      await v.count(v.page.locator('.v-list input[type="checkbox"]'), 0, 'checkboxes');
      await v.count(v.playerRow('ALICE').getByRole('img', { name: 'On the proposed team' }), 1, 'team mark on ALICE');
      await v.count(v.playerRow('BOB').getByRole('img', { name: 'On the proposed team' }), 1, 'team mark on BOB');
      await v.count(v.page.getByRole('img', { name: 'On the proposed team' }), 2, 'team marks');
      // (the inner height: the last row has no bottom rule)
      const heights = await v.page.locator('.v-list-item').evaluateAll(rows => rows.map(r => Math.round(r.clientHeight)));
      if (new Set(heights).size !== 1) throw new Error(`the player rows differ in height: ${heights}`);
    },
    then: async v => {
      await v.press(v.button('Approve'));
      await v.called('voteTeam', { lobby: LOBBY, name: 'CARL', mission: 0, proposal: 0, vote: true });
    } },
  { name: 'game-vote-own-team', scene: 'game-vote-own-team',
    check: async v => { await v.sees('Voting for your team of ALICE and BOB'); },
    then: async v => {
      await v.press(v.button('Reject'));
      await v.called('voteTeam', { lobby: LOBBY, name: 'ALICE', mission: 0, proposal: 0, vote: false });
    } },
  { name: 'game-vote-cast', scene: 'game-vote-cast',
    check: async v => {
      await v.sees(['Team Proposal Vote (1/5)', "Voting for ALICE's team of ALICE and BOB"]);
      await v.shown(v.button('Approve'), 'Approve');
      // opened with the vote already cast (a reload): which way is not known, so both
      // stay disabled, as in the Vue client
      await v.disabled(v.button('Approve'), 'Approve');
      await v.disabled(v.button('Reject'), 'Reject');
    } },
  { name: 'game-player-status', scene: 'game-vote-cast',
    check: async v => {
      // who has voted is told in words, not only by icons
      const status = {
        ALICE: 'ALICE was on the last proposed team and has submitted a vote for the proposed team',
        BOB: 'BOB was on the last proposed team and is currently voting on the proposal',
        EVE: 'EVE is currently voting on the proposal',
      };
      for (const [name, text] of Object.entries(status)) await v.count(v.playerRow(name).getByRole('img', { name: text, exact: true }), 1, `the status of ${name}`);
    },
    then: async v => {
      // a tap explains the icons on a touch screen; a mouse gets the tooltip instead
      const bob = 'BOB was on the last proposed team and is currently voting on the proposal';
      await v.press(v.playerRow('BOB').getByRole('img', { name: bob }));
      if (v.touch) {
        await v.shown(v.toast.filter({ hasText: bob }), 'the status explained in a toast');
      } else {
        await v.shown(v.exact(bob), 'the tooltip');
        await sleep(300);
        await v.count(v.toast, 0, 'toasts after a click with a mouse');
      }
    } },
  { name: 'game-vote-change', scene: 'game-vote',
    check: async v => {
      // the vote is in flight: both buttons hold, the chosen one spins
      await v.respond(call => (call.name === 'voteTeam' ? new Promise(resolve => { window.ackVote = () => resolve({ status: 200, body: {} }); }) : undefined));
      await v.press(v.button('Approve'));
      await v.called('voteTeam', { lobby: LOBBY, name: 'CARL', mission: 0, proposal: 0, vote: true });
      await v.disabled(v.button('Approve'), 'Approve');
      await v.disabled(v.button('Reject'), 'Reject');
      await v.shown(v.button('Approve').locator('[class*="spinner"]'), 'the spinner on Approve');
      // the snapshot with the vote arrives, then the answer (icons are counted, not looked
      // at: without CDN=allow the icon font is stubbed and they have no size)
      await v.page.evaluate(() => __scene('game-vote-cast'));
      await sleep(200);
      await v.disabled(v.button('Reject'), 'Reject (still in flight)');
      await v.page.evaluate(() => window.ackVote());
      await v.enabled(v.button('Reject'), 'Reject');
      await v.disabled(v.button('Approve'), 'Approve');
      await v.count(v.button('Approve').locator('.fa-vote-yea'), 1, 'the cast-vote icon on Approve');
    },
    then: async v => {
      // the vote can be changed until the last one is in (the server overwrites it)
      await v.respond(call => (call.name === 'voteTeam' ? { status: 200, body: {} } : undefined));
      await v.press(v.button('Reject'));
      await v.called('voteTeam', { lobby: LOBBY, name: 'CARL', mission: 0, proposal: 0, vote: false });
      await v.enabled(v.button('Approve'), 'Approve');
      await v.disabled(v.button('Reject'), 'Reject');
      await v.count(v.button('Reject').locator('.fa-vote-yea'), 1, 'the cast-vote icon on Reject');
      await v.count(v.button('Approve').locator('.fa-vote-yea'), 0, 'cast-vote icons on Approve');
      // a change that fails keeps the vote the server still holds
      await v.respond(() => undefined);
      await v.press(v.button('Approve'));
      await v.shown(v.toast, 'the error toast');
      await v.enabled(v.button('Approve'), 'Approve');
      await v.disabled(v.button('Reject'), 'Reject');
      await v.count(v.button('Reject').locator('.fa-vote-yea'), 1, 'the cast-vote icon on Reject');
    } },
  { name: 'game-quit-dialog', scene: 'game-vote',
    check: async v => {
      await v.press(v.quitButton);
      await v.sees(['Cancel Game?', 'The current game will be canceled!'], v.dialog);
      await v.dialogNamed('Cancel Game?');
    },
    then: async v => {
      await v.press(v.button('Cancel Game', v.dialog));
      await v.called('cancelGame', { lobby: LOBBY, name: 'CARL' });
      // the request failed (offline): said once, and Quit is back for another try
      await v.count(v.page.locator('.toast.toast-error'), 1, 'error toast');
      await v.enabled(v.quitButton, 'the Quit button');
    } },

  // -- a game: mission --
  { name: 'game-mission-good', scene: 'game-mission-good',
    check: async v => {
      await v.sees('Mission in Progress');
      await v.enabled(v.button('SUCCESS'), 'SUCCESS');
      await v.enabled(v.button('FAIL'), 'FAIL');
    },
    then: async v => {
      await v.press(v.button('SUCCESS'));
      await v.called('doMission', { lobby: LOBBY, name: 'ALICE', mission: 0, proposal: 0, vote: true });
      await v.enabled(v.button('SUCCESS'), 'SUCCESS');   // the offline failure brought the cards back
      // with a sentence that says what to do, not the transport's error
      await v.shown(v.page.getByRole('alert').filter({ hasText: 'Vote failed, please try again' }), 'the vote failure, as an alert');
      await v.lacks('Network error');
    } },
  { name: 'game-mission-evil', scene: 'game-mission-evil',
    check: async v => {
      await v.sees('Mission in Progress');
      await v.enabled(v.button('FAIL'), 'FAIL');
    },
    then: async v => {
      // a refusal by the server shows the same sentence, not the server's validation text
      await v.respond(call => (call.name === 'doMission' ? { status: 400, body: { message: 'game.phase should be MISSION_VOTE but was TEAM_PROPOSAL' } } : undefined));
      await v.press(v.button('FAIL'));
      await v.called('doMission', { lobby: LOBBY, name: 'BOB', mission: 0, proposal: 0, vote: false });
      await v.sees('Vote failed, please try again');
      await v.lacks('game.phase');
      await v.enabled(v.button('FAIL'), 'FAIL');
    } },
  { name: 'game-mission-waiting', scene: 'game-mission-waiting',
    check: async v => {
      await v.sees(['Mission in Progress', 'Waiting for ALICE and BOB to play their mission card']);
      await v.count(v.button('SUCCESS'), 0, 'SUCCESS button');
    } },
  { name: 'game-mission-played', scene: 'game-mission-played',
    check: async v => {
      await v.sees('Waiting for BOB to play their mission card');
      await v.count(v.button('SUCCESS'), 0, 'SUCCESS button');
    } },
  { name: 'game-mission-succeeded-dialog', scene: 'game-mission-succeeded-dialog',
    check: async v => {
      await v.sees(['Mission Succeeded!', 'ALICE and BOB had no failure votes.'], v.dialog);
      await v.dialogNamed('Mission result');
    },
    then: async v => {
      await v.press(v.button('Close', v.dialog));
      await v.gone(v.dialog, 'the mission dialog');
      await v.sees(['Mission 2', 'Waiting for BOB to propose a team of 3']);
      await v.page.evaluate(() => __scene('game-mission-succeeded-dialog'));
      await v.sees('Mission Succeeded!', v.dialog);
      await v.pressOutside();   // not persistent
      await v.gone(v.dialog, 'the mission dialog');
    } },
  { name: 'game-mission-failed-dialog', scene: 'game-mission-failed-dialog',
    check: async v => { await v.sees(['Mission Failed!', 'ALICE, BOB and CARL had 1 failure vote.'], v.dialog); },
    then: async v => {
      // the game ends while the mission result is up: the same dialog turns into the
      // end-game summary, which a tap outside no longer closes; Esc still does
      await v.page.evaluate(() => __scene('end-evil-missions'));
      await v.sees('Evil wins!', v.dialog);
      await v.pressOutside();
      await sleep(300);
      await v.sees('Evil wins!', v.dialog);
      await v.key('Escape');
      await v.gone(v.dialog, 'the end-game dialog');
    } },
  { name: 'game-log', scene: 'game-log',
    check: async v => {
      await v.sees(['Mission 3', 'Team Size: 2', 'Waiting for DAVE to propose a team of 2']);
      await v.count(v.page.locator('table tr'), 5, 'in-game log rows');
      // the icon-only mission tabs are named by what they show
      const missions = ['Mission 1: succeeded', 'Mission 2: failed', 'Mission 3: current, team of 2', 'Mission 4: team of 3', 'Mission 5: team of 3'];
      await v.tabs('Missions', missions, missions[2]);
      await missionHeader(v, 'Mission 3: CURRENT');
    },
    then: async v => {
      // earlier missions stay reachable from the mission tabs
      await v.press(v.missionTabs.nth(0));
      await v.tabs('Missions', ['Mission 1: succeeded', 'Mission 2: failed', 'Mission 3: current, team of 2', 'Mission 4: team of 3', 'Mission 5: team of 3'], 'Mission 1: succeeded');
      // the tapped (on a phone) or hovered tab keeps its light-blue fill
      const expected = v.touch ? 'rgb(179, 229, 252)' : 'rgb(172, 220, 242)';
      let fill;
      await until('the mission tab fill', async () => (fill = await v.missionTabs.nth(0).evaluate(tab => getComputedStyle(tab).backgroundColor)) === expected, TIMEOUT)
        .catch(() => { throw new Error(`the pressed mission tab is ${fill}, expected ${expected}`); });
      await v.sees(['Mission 1', 'SUCCESS', 'Team: ALICE and BOB']);
      await v.press(v.missionTabs.nth(1));
      await v.sees(['Mission 2', 'FAIL', 'Team: ALICE, BOB and CARL']);
      await missionHeader(v, 'Mission 2: FAIL (1 fail)');
      await v.press(v.missionTabs.nth(3));
      await missionHeader(v, 'Mission 4: PENDING');
      // white on the PENDING chip is readable (5.4:1)
      const chip = await v.page.locator('[class*="chip_pending"]').evaluate(c => getComputedStyle(c).backgroundColor);
      if (chip !== 'rgb(84, 110, 122)') throw new Error(`the PENDING chip is ${chip}`);
    } },

  // -- a game: assassination --
  { name: 'game-board-afresh-next-game', scene: 'game-log',
    check: async v => {
      // a game ends with the Roles tab and an earlier mission up: the next one starts on
      // the Players tab and its first mission, so its first proposer sees the checkboxes
      const missions = ['Mission 1: current, team of 2', 'Mission 2: team of 3', 'Mission 3: team of 2', 'Mission 4: team of 3', 'Mission 5: team of 3'];
      await v.press(v.exact('Roles'));
      await v.press(v.missionTabs.nth(0));
      await v.tabs('Participants', ['Players', 'Roles'], 'Roles');
      await v.page.evaluate(() => __scene('end-canceled'));
      await v.sees('Game Canceled', v.dialog);
      await v.page.evaluate(() => __scene('game-proposal-proposer'));
      await v.tabs('Participants', ['Players', 'Roles'], 'Players');
      await v.tabs('Missions', missions, missions[0]);
      await v.count(v.tickableBoxes, 5, 'selectable players');
    },
    then: async v => {
      // within a game, both stay where the player put them...
      await v.page.evaluate(() => __scene('game-log'));
      await v.press(v.exact('Roles'));
      await v.press(v.missionTabs.nth(0));
      await v.page.evaluate(() => __scene('game-log'));
      await v.sees('Team: ALICE and BOB');
      await v.tabs('Participants', ['Players', 'Roles'], 'Roles');
      // ... but not into a game that replaced it within one snapshot (the board stayed up)
      await v.page.evaluate(() => __scene('game-restarted'));
      await v.press(v.button('View Role', v.dialog));
      await v.press(v.button('Close', v.sheet));
      await v.gone(v.sheet, 'the role sheet');
      await v.tabs('Participants', ['Players', 'Roles'], 'Players');
      await v.tabs('Missions', ['Mission 1: current, team of 2', 'Mission 2: team of 3', 'Mission 3: team of 2', 'Mission 4: team of 3', 'Mission 5: team of 3'], 'Mission 1: current, team of 2');
      await v.count(v.tickableBoxes, 5, 'selectable players');
    } },
  { name: 'game-mission-tab-afresh-next-game', scene: 'game-proposal-proposer',
    check: async v => {
      // a mission picked in a game that is still on its first mission: the next game is
      // on its first mission too, so following the current mission does not move the
      // tab, and only starting the board afresh brings it back to Mission 1
      const missions = ['Mission 1: current, team of 2', 'Mission 2: team of 3', 'Mission 3: team of 2', 'Mission 4: team of 3', 'Mission 5: team of 3'];
      await v.press(v.missionTabs.nth(3));
      await v.tabs('Missions', missions, missions[3]);
      await v.page.evaluate(() => __scene('end-canceled'));
      await v.sees('Game Canceled', v.dialog);
      await v.page.evaluate(() => __scene('game-proposal-proposer'));
      await v.tabs('Missions', missions, missions[0]);
    },
    then: async v => {
      // and the same across a cancel and restart within one snapshot (the board stayed up)
      const missions = ['Mission 1: current, team of 2', 'Mission 2: team of 3', 'Mission 3: team of 2', 'Mission 4: team of 3', 'Mission 5: team of 3'];
      await v.press(v.missionTabs.nth(3));
      await v.tabs('Missions', missions, missions[3]);
      await v.page.evaluate(() => __scene('game-restarted'));
      await v.press(v.button('View Role', v.dialog));
      await v.press(v.button('Close', v.sheet));
      await v.gone(v.sheet, 'the role sheet');
      await v.tabs('Missions', missions, missions[0]);
    } },
  { name: 'game-assassination-assassin', scene: 'game-assassination-assassin',
    check: async v => {
      await v.sees('Assassination Attempt');
      await v.disabled(v.button('Select target'), 'Select target');
      await v.count(v.tickableBoxes, 4, 'selectable targets (everyone but the assassin)');
    },
    then: async v => {
      await v.press(v.playerBox('ALICE'));
      await v.press(v.button('Assassinate ALICE'));
      await v.called('assassinate', { lobby: LOBBY, name: 'DAVE', target: 'ALICE' });
    } },
  { name: 'game-assassination-other', scene: 'game-assassination-other',
    check: async v => {
      await v.sees(['Assassination Attempt', 'Waiting for the assassin to pick a target']);
      await v.count(v.tickableBoxes, 0, 'selectable targets');
    } },

  // -- a bigger table --
  { name: 'game-10-players', scene: 'game-10-players',
    check: async v => {
      await v.sees(['Mission 4', 'Team Size: 5', '2 fails required', 'Propose a team of 5', 'JUDY']);
      await v.count(v.tickableBoxes, 10, 'selectable players');
      await v.count(v.page.locator('table tr'), 10, 'in-game log rows');
      const tab = v.page.getByRole('tab', { name: 'Mission 4: current, team of 5, 2 fails required', exact: true, selected: true });
      await v.shown(tab, 'the selected tab Mission 4 (two fails required)');
    } },

  // -- the end of a game --
  endGame('end-good-win', { title: 'Good wins!', message: 'Three successful missions', players: 5, sees: ['CARL was assassinated by DAVE', 'Achievements'],
    cells: [['proposer, on the team, approved', 5], ['on the team, rejected', 1], ['rejected', 3], ['played success', 9], ['played fail', 1]] }),
  endGame('end-good-win-10', { title: 'Good wins!', message: 'Three successful missions', players: 10, sees: ['CARL was assassinated by DAVE', 'Achievements', 'OBERON'] }),
  { name: 'end-table-scrolled', scene: 'end-good-win-10',
    check: async v => {
      await v.sees('Good wins!', v.dialog);
      const table = v.dialog.locator('table');
      const wrap = table.locator('xpath=..');
      const phone = v.page.viewportSize().width < 600;
      // compact on a phone (Vue's small-screen rules): narrower cells, shorter names
      const sizes = await table.evaluate(t => {
        const name = t.querySelector('th'), cell = t.querySelector('td:not([class])');
        return { name: name.getBoundingClientRect().width, nameFont: parseFloat(getComputedStyle(name).fontSize), cell: cell.getBoundingClientRect().width };
      });
      const [cellMax, nameMax, font] = phone ? [25.5, 80.5, 12] : [32, 120.5, 14];
      if (sizes.cell > cellMax || sizes.name > nameMax || Math.abs(sizes.nameFont - font) > 0.2) throw new Error(`summary cells ${JSON.stringify(sizes)}, expected a cell of at most ${cellMax} px and a name of at most ${nameMax} px in ${font} px type`);
      // scrolled sideways, the names stay at the left edge, painted over what slides under
      // (the wrapper is narrowed to make it scroll whatever the width of the icon glyphs,
      // which are stubbed without CDN=allow)
      await wrap.evaluate(w => { w.style.width = '200px'; w.scrollLeft = 150; });
      const got = await wrap.evaluate(w => {
        const name = w.querySelector('th');
        const r = name.getBoundingClientRect(), wr = w.getBoundingClientRect();
        const hit = document.elementFromPoint(r.left + 4, r.top + r.height / 2);
        return { scrolled: w.scrollLeft, offset: r.left - wr.left, onTop: !!hit && name.contains(hit), background: getComputedStyle(name).backgroundColor };
      });
      if (got.scrolled < 100 || Math.abs(got.offset) > 1 || !got.onTop || got.background === 'rgba(0, 0, 0, 0)') throw new Error(`the scrolled name column: ${JSON.stringify(got)}`);
    } },
  endGame('end-evil-missions', { title: 'Evil wins!', message: 'Three failed missions', players: 5, sees: ['Achievements'], lacks: ['was assassinated'] }),
  endGame('end-evil-assassination', { title: 'Evil wins!', message: 'Merlin assassinated', players: 5, sees: ['ALICE was assassinated by DAVE', 'Achievements'] }),
  endGame('end-evil-rejections', { title: 'Evil wins!', message: 'Five team proposals in a row rejected', players: 5, lacks: ['was assassinated'] }),
  endGame('end-canceled', { title: 'Game Canceled', message: 'Canceled by ALICE', players: 5, lacks: ['Achievements', 'was assassinated'] }),

  // -- the harness itself --
  { name: 'harness-scene-switch', scene: 'login',
    check: async v => {
      await v.page.evaluate(() => __scene('lobby-member-5'));
      await v.sees('Waiting for ALICE to start game...');
      await v.page.evaluate(() => __scene('game-vote'));
      await v.sees("Voting for ALICE's team of ALICE and BOB");
      const refused = await v.page.evaluate(() => { try { __scene('no-such-scene'); return null; } catch (e) { return String(e.message); } });
      if (!/unknown scene "no-such-scene"/.test(refused || '')) throw new Error(`__scene accepted an unknown scene (${refused})`);
    } },
];

// ---- running ----

async function settle(page) {
  await page.evaluate(() => Promise.all([
    document.fonts.ready,
    new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))),
  ]));
}

(async () => {
  const viewports = (process.env.VIEWPORTS || 'desktop,phone').split(',').map(s => s.trim()).filter(Boolean);
  for (const name of viewports) if (!VIEWPORTS[name]) throw new Error(`VIEWPORTS: unknown viewport "${name}" (have: ${Object.keys(VIEWPORTS).join(', ')})`);
  // a filter that matches nothing (a typo, a renamed view) must not pass for a green run
  const selected = VIEWS.filter(v => !ONLY || ONLY.test(v.name));
  if (ONLY && selected.length === 0) {
    console.error(`ONLY=${process.env.ONLY} matches no view`);
    process.exit(1);
  }
  if (ONLY) console.log(`ONLY=${process.env.ONLY}: ${selected.length} of ${VIEWS.length} views`);
  const h = await launch([HARNESS_DIR, WEB_DIR]);
  console.log(`scene harness on ${h.engine} ${h.version}: ${h.origin}`);
  if (SHOTS_DIR) {
    fs.mkdirSync(SHOTS_DIR, { recursive: true });
    if (!CDN_ALLOWED) console.log('note: icon fonts are stubbed, so the screenshots will have no icons; set CDN=allow to load them');
  }
  let failed = 0;
  try {
    for (const viewport of viewports) {
      const context = await h.newContext(VIEWPORTS[viewport]);
      const touch = Boolean(VIEWPORTS[viewport].hasTouch);
      const open = async (scene, fn) => {
        const page = await context.newPage();
        page.setDefaultTimeout(TIMEOUT);
        const errors = watchErrors(page, text => screenshotNoise(page, text));
        const leaksBefore = h.leaks.length;
        try {
          await page.goto(`${h.origin}/index.html?scene=${encodeURIComponent(scene)}`);
          // Bonsai replaces the #app placeholder with the application root when it mounts
          await page.waitForFunction(() => typeof __scene === 'function' && !document.getElementById('app'));
          await fn(page);
          const leaks = h.leaks.slice(leaksBefore);
          if (leaks.length) throw new Error(`the page tried to reach the network:\n${leaks.join('\n')}`);
          if (errors.length) throw new Error(errors.join('\n'));
        } catch (e) {
          // an assertion that failed because the page crashed should say so
          if (errors.length && !errors.some(x => String(e.message).includes(x))) e.message += `\n${errors.join('\n')}`;
          throw e;
        } finally {
          await page.close();
        }
      };

      const tests = [];
      tests.push({ name: `${viewport}  (every scene has a view)`, fn: () => open('loading', async page => {
        const scenes = await page.evaluate(() => __scenes());
        const described = await page.evaluate(() => __harness.scenes.map(s => s.name));
        if (JSON.stringify(scenes) !== JSON.stringify(described)) throw new Error('__scenes() and __harness.scenes disagree');
        const unused = scenes.filter(s => !VIEWS.some(v => v.scene === s));
        const unknown = VIEWS.filter(v => !scenes.includes(v.scene)).map(v => v.name);
        if (unused.length) throw new Error(`scenes without a view in fixture.cjs: ${unused.join(', ')}`);
        if (unknown.length) throw new Error(`views naming a scene the harness does not have: ${unknown.join(', ')}`);
      }) });
      for (const view of selected) {
        tests.push({ name: `${viewport}  ${view.name}`, fn: () => open(view.scene, async page => {
          const v = new View(page, touch);
          await view.check(v);
          await iconsAccessible(page);
          if (SHOTS_DIR) {
            await settle(page);
            // the whole page, unless a dialog or sheet is pinned over the viewport
            const fullPage = (await v.dialog.count()) === 0;
            await screenshot(page, { path: path.join(SHOTS_DIR, `${h.engine}-${viewport}-${view.name}.png`), fullPage });
          }
          if (view.then) await view.then(v);
        }) });
      }
      failed += await runTests(tests);
      await context.close();
    }
  } finally {
    await h.close();
  }
  console.log(failed ? `\n${failed} view(s) FAILED` : '\nall views passed');
  process.exit(failed ? 1 : 0);
})().catch(e => { console.error('FATAL', e); process.exit(1); });
