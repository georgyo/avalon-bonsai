// End-to-end multiplayer driver for the Avalon Bonsai client.
//
// Spawns 5 headless browser contexts, logs each in anonymously, creates/joins a lobby on
// the live backend (the client POSTs straight to https://api.avalon.onl/api; serve.cjs
// only serves the static bundle), starts a game, and plays it to completion. It reads each
// player's secret role from the role sheet and:
//   MODE=good (default) -> everyone succeeds missions, and the assassin deliberately
//                          targets the other evil player (never Merlin)
//                                                     -> asserts "Good wins!"
//   MODE=evil           -> every team carries both evil players, who sabotage
//                                                     -> asserts "Evil wins!"
//
// Every setup step (load, login, create/join lobby, start, read roles) waits for the state
// it needs and fails at once, naming itself, if that state does not arrive.
//
// Exit status: 0 only if the expected side won and no app-level failure was seen (uncaught
// page errors, console.error output from the app, failed or 4xx/5xx API calls); 1 for
// anything else ("Game Canceled", the wrong winner, a setup step failing, the tick budget
// running out); 2 for a bad MODE value.
//
// Usage:
//   node tests/e2e/serve.cjs &              # in one terminal (serves _build/default/bin)
//   PLAYWRIGHT=/path/to/playwright \
//   CHROME=/path/to/chrome \
//   MODE=good node tests/e2e/play.cjs
//
// PLAYWRIGHT defaults to the playwright package resolvable from this script's directory
// (or NODE_PATH); CHROME, if unset, uses Playwright's bundled browser. VERBOSE=1 also
// prints the console lines that were filtered out as noise.

const MODE = process.env.MODE || 'good';
// Checked before Playwright is even loaded: a typo must not start a run against production.
function usage(msg) { console.error(msg); process.exit(2); }
if (!['good', 'evil'].includes(MODE)) usage(`MODE must be "good" or "evil", got "${MODE}"`);

const PW = process.env.PLAYWRIGHT || 'playwright';
const { chromium } = require(PW);
const CHROME = process.env.CHROME || undefined;
const URL = process.env.URL || 'http://localhost:8123/index.html';
const API = 'https://api.avalon.onl/api/'; // src/api.ml [api_base]
const SHOTS = process.env.SHOTS_DIR || '/tmp/avalon-e2e';
const VERBOSE = !!process.env.VERBOSE;
const NAMES = ['ALICE', 'BOB', 'CARL', 'DAVE', 'EVE'];
const NUM_EVIL = 2; // a 5-player game
const EXPECTED = MODE === 'evil' ? 'Evil wins!' : 'Good wins!';
const END_TITLE = /^(Good wins!|Evil wins!|Game Canceled)$/; // src/components/modals.ml [end_node]
const TICKS = 80;

// console.error lines that are SDK/transport chatter rather than an app failure. The
// browser's own "Failed to load resource" lines are dropped because the response and
// requestfailed listeners report API failures with their URL instead.
const NOISE = [/@firebase\//, /Firestore \(\d/, /WebChannelConnection/, /Failed to load resource/, /net::ERR_/];
const isNoise = t => NOISE.some(re => re.test(t));

const sleep = ms => new Promise(r => setTimeout(r, ms));
const log = (...a) => console.log(`[${new Date().toISOString().slice(11, 19)}]`, ...a);
const team = {};
let evilNames = [];

const btn = (page, text) => page.locator(`button:has-text("${text}")`);
const endTitle = page => page.getByText(END_TITLE).first();

// ---- tolerant helpers: for the polling loop only, where "not there (yet)" is normal.
// They never wait long and never throw. ----
async function vis(loc) { try { return await loc.first().isVisible(); } catch { return false; } }
async function click(loc) {
  try {
    const el = loc.first();
    if (await el.isVisible() && await el.isEnabled({ timeout: 1000 })) {
      await el.click({ timeout: 5000 });
      return true;
    }
  } catch { /* element raced away / disabled; the next tick retries */ }
  return false;
}

// ---- strict helpers: for setup, where a step that does not happen is a failure that must
// name itself instead of surfacing minutes later as a stalled game. ----
async function must(what, promise) {
  try { return await promise; } catch (e) { throw new Error(`step failed: ${what}: ${String((e && e.message) || e).split('\n')[0]}`); }
}
const mustClick = (loc, what, timeout = 15000) => must(what, loc.first().click({ timeout }));

// Click [loc] and wait for the API call it triggers; a 4xx/5xx answer fails the step with
// the server's message rather than leaving the next wait to time out.
async function clickAndPost(page, loc, endpoint, what) {
  const posted = page.waitForResponse(r => r.url() === API + endpoint && r.request().method() === 'POST', { timeout: 30000 });
  posted.catch(() => {}); // reported through [must] below, or moot if the click itself fails
  await mustClick(loc, what);
  const resp = await must(`${what}: POST /api/${endpoint}`, posted);
  if (resp.status() >= 400) {
    const body = await resp.text().catch(() => '');
    throw new Error(`step failed: ${what}: /api/${endpoint} answered HTTP ${resp.status()} ${body}`);
  }
}

async function loginAnon(page, who) {
  const resp = await must(`${who}: load ${URL} (is serve.cjs running?)`, page.goto(URL, { waitUntil: 'load', timeout: 60000 }));
  if (resp && !resp.ok()) {
    throw new Error(`step failed: ${who}: GET ${URL} returned HTTP ${resp.status()}: build bin/main.bc.js and bin/index.html, then start serve.cjs`);
  }
  // the login screen appears once Firebase auth has initialized
  await mustClick(page.getByText('Anonymous', { exact: true }), `${who}: open the Anonymous tab`, 30000);
  // /api/login creates the user doc; until it has answered, createLobby/joinLobby get a 404
  await clickAndPost(page, page.getByText('Login', { exact: true }), 'login', `${who}: anonymous Login`);
  await must(`${who}: lobby-select screen`, page.locator('input[placeholder="Your Name"]').waitFor({ timeout: 30000 }));
}

// Close the view-role bottom sheet: Escape, falling back to a click on the backdrop above
// the bottom-anchored sheet in case the key press went to no focused element.
async function closeRoleSheet(page, who) {
  const sheet = page.locator('.bottom-sheet').first();
  await page.keyboard.press('Escape');
  if (await sheet.waitFor({ state: 'hidden', timeout: 5000 }).then(() => true, () => false)) return;
  const v = page.viewportSize() || { width: 1280, height: 720 };
  await page.mouse.click(v.width / 2, 10);
  await must(`${who}: close the role sheet`, sheet.waitFor({ state: 'hidden', timeout: 5000 }));
}

async function readRole(page, who) {
  await mustClick(btn(page, 'View Role'), `${who}: View Role`);
  // the sheet opens at once but shows the role only when the role doc has arrived
  const sheet = page.locator('.bottom-sheet', { hasText: /on the (good|evil) team/ }).first();
  await must(`${who}: role sheet shows a team`, sheet.waitFor({ timeout: 15000 }));
  const txt = (await sheet.textContent()) || '';
  team[who] = txt.match(/on the (good|evil) team/)[1];
  const role = (txt.match(/Your role is ([A-Z ]+)\./) || [])[1] || '?';
  log(`${who} = ${team[who]} (${role})`);
  await closeRoleSheet(page, who);
}

// Mission-result dialogs cover the board until closed. (The end-game dialog has a Close
// button too; leave that one up so every page still shows the outcome.)
async function dismissResult(page) {
  if (await vis(endTitle(page))) return false;
  if (await click(btn(page, 'Close'))) { await sleep(300); return true; }
  return false;
}

async function checkPlayer(page, name) {
  // exact match on the name: the assassin's target decides the outcome
  const row = page.locator('.v-list-item').filter({ has: page.getByText(name, { exact: true }) }).first();
  const cb = row.locator('input[type="checkbox"]:not([disabled])').first();
  try { if ((await cb.count()) && !(await cb.isChecked({ timeout: 1000 }))) await cb.click({ timeout: 4000 }); } catch {}
}

async function act(page, i) {
  const who = NAMES[i];
  if (await vis(btn(page, 'Propose Team'))) {
    const t = await page.locator('text=/Propose a team of/').first().textContent({ timeout: 1000 }).catch(() => '');
    const mm = t && t.match(/of\s+(\d+)/); const size = mm ? parseInt(mm[1]) : 2;
    const order = MODE === 'evil' ? [...evilNames, ...NAMES.filter(n => !evilNames.includes(n))] : NAMES;
    let picked = 0;
    for (const name of order) { if (picked >= size) break; await checkPlayer(page, name); picked++; await sleep(150); }
    await sleep(300);
    if (await click(btn(page, 'Propose Team'))) return 'proposed';
    return null;
  }
  if (await click(btn(page, 'Approve'))) return 'approved';
  if (await vis(btn(page, 'SUCCESS'))) {
    if (MODE === 'evil' && team[who] === 'evil') { if (await click(btn(page, 'FAIL'))) return 'FAIL'; }
    if (await click(btn(page, 'SUCCESS'))) return 'success';
  }
  // Only the assassin gets this button ("Select target", then "Assassinate <name>"). Miss on
  // purpose: the other evil player is never Merlin, so a MODE=good game ends in a Good win
  // instead of an Evil win whenever the first seat happens to be Merlin.
  if (await vis(btn(page, 'Select target')) || await vis(btn(page, 'Assassinate'))) {
    const target = evilNames.find(n => n !== who);
    if (!target) return null;
    if (await click(page.locator('button', { hasText: new RegExp(`^\\s*Assassinate ${target}\\s*$`) }))) return `assassinated ${target}`;
    await checkPlayer(page, target);
    return `picked-target ${target}`;
  }
  return null;
}

// What a stalled page is showing, for the "did NOT reach endgame" report.
async function describe(page) {
  try {
    const labels = await page.locator('button:visible').allTextContents();
    return labels.map(s => s.trim()).filter(Boolean).join(' | ') || '(no buttons)';
  } catch { return '(page unreadable)'; }
}

(async () => {
  const fs = require('fs'); fs.mkdirSync(SHOTS, { recursive: true });
  const browser = await chromium.launch({
    headless: true,
    executablePath: CHROME,
  });
  const pages = []; const errs = []; const noise = [];
  for (let i = 0; i < NAMES.length; i++) {
    const ctx = await browser.newContext(); const p = await ctx.newPage(); const who = NAMES[i];
    p.setDefaultTimeout(5000); // no stray probe may hang for Playwright's default 30 s
    // The client turns its worst failures into non-exceptions (a console.error plus a
    // toast for malformed server data, a toast for a rejected API call), so an uncaught
    // exception is not the only failure signal.
    p.on('pageerror', e => errs.push(`[${who}] pageerror: ${e.message}`));
    p.on('console', m => {
      if (m.type() !== 'error') return;
      const t = m.text();
      (isNoise(t) ? noise : errs).push(`[${who}] console.error: ${t}`);
    });
    p.on('response', r => {
      if (r.url().startsWith(API) && r.status() >= 400) errs.push(`[${who}] HTTP ${r.status()} ${r.request().method()} ${r.url()}`);
    });
    p.on('requestfailed', r => {
      if (r.url().startsWith(API)) errs.push(`[${who}] request failed: ${r.method()} ${r.url()} (${(r.failure() || {}).errorText || '?'})`);
    });
    pages.push(p);
  }
  for (let i = 0; i < NAMES.length; i++) { await loginAnon(pages[i], NAMES[i]); log(`${NAMES[i]} logged in`); }

  await pages[0].locator('input[placeholder="Your Name"]').fill(NAMES[0]);
  await clickAndPost(pages[0], pages[0].getByText('Create Lobby', { exact: true }), 'createLobby', `${NAMES[0]}: Create Lobby`);
  const lobbyName = pages[0].locator('.lobby-name').first();
  await must(`${NAMES[0]}: enter the new lobby`, lobbyName.waitFor({ timeout: 30000 }));
  const code = ((await lobbyName.textContent()) || '').trim();
  if (!code) throw new Error(`step failed: ${NAMES[0]}: the toolbar shows no lobby code`);
  log('lobby', code);
  for (let i = 1; i < NAMES.length; i++) {
    const p = pages[i]; const who = NAMES[i];
    await p.locator('input[placeholder="Your Name"]').fill(who);
    await mustClick(p.getByText('Join Lobby', { exact: true }), `${who}: open the join form`);
    await must(`${who}: lobby code field`, p.locator('input[placeholder="Lobby"]').fill(code));
    await clickAndPost(p, p.getByText('Join Lobby', { exact: true }), 'joinLobby', `${who}: Join Lobby ${code}`);
    await must(`${who}: enter lobby ${code}`, p.locator('.lobby-name', { hasText: code }).first().waitFor({ timeout: 30000 }));
    log(`${who} joined`);
  }
  // The button only exists for the admin once 5-10 players are in their copy of the lobby.
  await clickAndPost(pages[0], btn(pages[0], 'Start Game'), 'startGame', `${NAMES[0]}: Start Game (needs all ${NAMES.length} players in the lobby)`);
  await Promise.all(pages.map((p, i) => must(`${NAMES[i]}: game-started dialog`, btn(p, 'View Role').first().waitFor({ timeout: 30000 }))));
  log('game started');
  for (let i = 0; i < NAMES.length; i++) await readRole(pages[i], NAMES[i]);
  evilNames = NAMES.filter(n => team[n] === 'evil');
  log('evil:', evilNames.join(', '));
  if (evilNames.length !== NUM_EVIL) throw new Error(`step failed: expected ${NUM_EVIL} evil players, read ${evilNames.length}`);

  let ended = false; let outcome = '';
  for (let tick = 0; tick < TICKS && !ended; tick++) {
    for (let i = 0; i < NAMES.length; i++) {
      const p = pages[i];
      if (await vis(endTitle(p))) {
        ended = true;
        outcome = ((await endTitle(p).textContent().catch(() => '')) || '').trim();
        await p.screenshot({ path: `${SHOTS}/endgame.png`, fullPage: true, timeout: 15000 }).catch(() => {});
        log('ENDGAME: ' + outcome);
        break;
      }
      if (await vis(p.getByText('Connection problem', { exact: true }))) throw new Error(`${NAMES[i]}: the app shows its "Connection problem" screen`);
      if (await dismissResult(p)) continue;
      const a = await act(p, i); if (a) log(`${NAMES[i]}: ${a}`);
    }
    if (!ended) await sleep(1500);
  }
  if (!ended) {
    log(`did NOT reach endgame within ${TICKS} ticks`);
    for (let i = 0; i < NAMES.length; i++) log(`${NAMES[i]} shows: ${await describe(pages[i])}`);
  }
  const won = ended && outcome === EXPECTED;
  if (ended && !won) log(`expected "${EXPECTED}" for MODE=${MODE}, got "${outcome}"`);
  log('errors: ' + (errs.length ? '\n' + errs.join('\n') : 'none'));
  log(`ignored console noise: ${noise.length} line(s)` + (VERBOSE && noise.length ? '\n' + noise.join('\n') : ''));
  await browser.close();
  process.exit(won && errs.length === 0 ? 0 : 1);
})().catch(e => { console.error('FATAL', e); process.exit(1); });
