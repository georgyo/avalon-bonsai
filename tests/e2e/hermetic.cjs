// Shared plumbing for the hermetic browser suites (fixture.cjs, offline.cjs): a static
// server for a build directory, a browser that cannot reach anything but that server, and
// a small test runner. Nothing here talks to the production backend; play.cjs, which
// does, deliberately does not use this file.
//
// Environment (same conventions as play.cjs where they overlap):
//   PLAYWRIGHT    module path of the playwright package (default: resolvable 'playwright')
//   BROWSER       chromium (default) | webkit | firefox
//   BROWSER_PATH  browser executable, instead of the one Playwright bundles (CHROME is
//                 honoured too when BROWSER=chromium)
//   CDN=allow     let the page's icon/font stylesheets load from their CDNs (see below)
//
// Two independent guards keep a run on this machine:
//   1. Every request a page makes is routed (context.route). Requests to the local server
//      continue; a suite may mock or abort others on purpose; whatever is left is aborted
//      and reported as a leak, which fails the run.
//   2. The browser is given this process as its proxy for every non-loopback host, so
//      traffic that never reaches a route handler (preconnects, WebSockets, a worker) ends
//      here too: it is refused, and reported as a leak. Except that a tunnel (CONNECT) to
//      a host the suite mocks is refused without being reported: browsers open those on
//      their own, ahead of or after requests they then send through the routes (WebKit
//      and Firefox do for Firestore's long-held Listen requests), and a refused tunnel
//      carries nothing. A mocked host's requests are caught by guard 1, and with
//      VERBOSE=1 those tunnels are logged.
// The one exception is the static assets index.html links from public CDNs (the Roboto
// and Font Awesome stylesheets and their font files). By default they are answered with
// an empty stylesheet (which fails Font Awesome's integrity check, to the same effect),
// so pages render without icon glyphs; with CDN=allow exactly those hosts are let
// through, which is what you want for screenshots.

const http = require('http');
const net = require('net');
const fs = require('fs');
const path = require('path');

const PW = process.env.PLAYWRIGHT || 'playwright';
const ENGINE = process.env.BROWSER || 'chromium';
const CDN_ALLOWED = process.env.CDN === 'allow';
const ASSET_HOSTS = ['fonts.googleapis.com', 'fonts.gstatic.com', 'cdnjs.cloudflare.com'];
// Traffic of the browser itself, not of a page: about half a minute after it starts,
// Firefox asks its update service (aus5.mozilla.org) for component updates. The proxy
// refuses these like anything else, but does not blame the page under test for them.
const BROWSER_OWN_HOSTS = /(^|\.)mozilla\.(org|com|net)$/;
const MIME = { '.html': 'text/html', '.js': 'application/javascript', '.css': 'text/css', '.map': 'application/json', '.ico': 'image/x-icon' };

const sleep = ms => new Promise(r => setTimeout(r, ms));

// Poll until [fn] returns a truthy value (returned) or the timeout passes (throws [what]).
async function until(what, fn, timeout = 5000) {
  const deadline = Date.now() + timeout;
  let last;
  for (;;) {
    try { const v = await fn(); if (v) return v; last = undefined; } catch (e) { last = e; }
    if (Date.now() > deadline) throw new Error(`timed out waiting for ${what}${last ? ': ' + String(last.message || last).split('\n')[0] : ''}`);
    await sleep(50);
  }
}

// Serve the first of [roots] that has the requested file, on an ephemeral loopback port
// (the build directory, then web/: the layout of the deployed site). The same server is
// the browser's proxy: anything addressed to another host lands in [onForeign], which
// says whether to let it through (asset hosts with CDN=allow) or refuse it.
function serve(roots, onForeign) {
  const server = http.createServer((req, res) => {
    let url;
    try { url = new URL(req.url, 'http://' + req.headers.host); } catch { res.writeHead(400); res.end(); return; }
    const own = url.hostname === '127.0.0.1' && Number(url.port) === server.address().port;
    if (!own) {   // a plain-http request sent to us as a proxy
      onForeign(url.hostname, `${req.method} ${url.href}`);
      res.writeHead(502); res.end('hermetic test run: no network'); return;
    }
    let file;
    try { file = decodeURIComponent(url.pathname); } catch { res.writeHead(400); res.end(); return; }
    if (file === '/') file = '/index.html';
    if (file.includes('\0')) { res.writeHead(400); res.end(); return; }
    const candidates = roots.map(root => path.join(root, file)).filter((full, i) => full.startsWith(roots[i] + path.sep));
    const full = candidates.find(f => fs.existsSync(f) && fs.statSync(f).isFile());
    if (!full) { res.writeHead(404); res.end('not found'); return; }
    res.writeHead(200, { 'content-type': MIME[path.extname(full)] || 'application/octet-stream', 'cache-control': 'no-store' });
    fs.createReadStream(full).pipe(res);
  });
  server.on('connect', (req, socket, head) => {   // an https (or WebSocket) tunnel request
    const [host, port] = req.url.split(':');
    socket.on('error', () => {});
    if (!onForeign(host, `CONNECT ${req.url}`)) { socket.end('HTTP/1.1 502 Bad Gateway\r\n\r\n'); return; }
    const upstream = net.connect(Number(port) || 443, host, () => {
      socket.write('HTTP/1.1 200 Connection Established\r\n\r\n');
      upstream.write(head); upstream.pipe(socket); socket.pipe(upstream);
    });
    upstream.on('error', () => socket.destroy());
  });
  return new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => resolve(server));
  });
}

// Start the server (see [serve] for [roots]) and the browser. [mockedHosts] are the hosts
// the suite's intercept answers (see guard 2 above). Returns
//   origin            http://127.0.0.1:<port>
//   leaks             every attempt to reach a host the run did not expect, as strings
//   newContext(options, intercept)
//                     a browser context whose pages can only load [origin]. [intercept],
//                     if given, is called as intercept(route, url) for each request to
//                     another host and returns true once it has fulfilled or aborted it
//                     on purpose; requests it declines are aborted and added to [leaks].
//   close()
async function launch(roots, { mockedHosts = [] } = {}) {
  roots = [].concat(roots).map(r => path.resolve(r));
  if (!fs.existsSync(path.join(roots[0], 'main.bc.js'))) {
    throw new Error(`${roots[0]} has no main.bc.js; build it first (see tests/e2e/README.md)`);
  }
  const playwright = require(PW);
  if (!playwright[ENGINE] || typeof playwright[ENGINE].launch !== 'function') throw new Error(`BROWSER=${ENGINE}: expected chromium, webkit or firefox`);
  const leaks = [];
  const server = await serve(roots, (host, what) => {
    if (BROWSER_OWN_HOSTS.test(host)) return false;
    if (mockedHosts.includes(host) && what.startsWith('CONNECT ')) {
      if (process.env.VERBOSE) console.log(`      [proxy] refused ${what}, a host the suite mocks`);
      return false;
    }
    const asset = ASSET_HOSTS.includes(host);
    if (!asset) leaks.push(`${what} (bypassed request routing)`);
    return asset && CDN_ALLOWED;
  });
  const origin = `http://127.0.0.1:${server.address().port}`;
  const browser = await playwright[ENGINE].launch({
    headless: true,
    executablePath: process.env.BROWSER_PATH || (ENGINE === 'chromium' ? process.env.CHROME : undefined) || undefined,
    proxy: { server: origin, bypass: '127.0.0.1' },
  }).catch(e => { server.close(); throw e; });

  async function newContext(options = {}, intercept) {
    const context = await browser.newContext({ serviceWorkers: 'block', ...options });
    await context.route('**/*', async route => {
      const request = route.request();
      const url = new URL(request.url());
      if (url.origin === origin || !/^https?:$/.test(url.protocol)) return route.continue();
      if (ASSET_HOSTS.includes(url.hostname) && ['stylesheet', 'font'].includes(request.resourceType())) {
        return CDN_ALLOWED ? route.continue() : route.fulfill({ status: 200, contentType: 'text/css', headers: { 'access-control-allow-origin': '*' }, body: '' });
      }
      if (intercept && await intercept(route, url)) return;
      leaks.push(`${request.method()} ${url.href}`);
      return route.abort();
    });
    // Report every violation of index.html's Content-Security-Policy as a console error,
    // which fails the test (browsers log most of them, but not all, nor in the same words).
    await context.addInitScript(() => document.addEventListener('securitypolicyviolation', e =>
      console.error(`CSP violation: ${e.violatedDirective} blocked ${e.blockedURI || 'an inline source'}${e.sample ? ` (${e.sample})` : ''}`)));
    return context;
  }

  const close = async () => { await browser.close().catch(() => {}); server.close(); };
  return { browser, engine: ENGINE, version: browser.version(), origin, leaks, newContext, close };
}

// Collect what a page reports as broken: uncaught exceptions and console.error output.
// [ignore] filters console errors a suite provokes on purpose (e.g. an aborted request);
// complaints about the stubbed CDN stylesheets are always ignored, but not a CSP
// violation that blocks one.
function watchErrors(page, ignore = () => false) {
  const errors = [];
  const aboutAssets = m => !m.text().startsWith('CSP violation') && ASSET_HOSTS.some(host => m.text().includes(host) || String(m.location().url).includes(host));
  page.on('pageerror', e => errors.push(`uncaught exception: ${String(e && e.message || e).split('\n')[0]}`));
  page.on('console', m => { if (m.type() === 'error' && !aboutAssets(m) && !ignore(m.text(), m)) errors.push(`console.error: ${m.text().slice(0, 300)}`); });
  return errors;
}

// Run named async test functions in order, print one line each, and return the number
// that failed. A test fails by throwing.
async function runTests(tests) {
  let failed = 0;
  for (const { name, fn } of tests) {
    const t0 = Date.now();
    try {
      await fn();
      console.log(`ok    ${name} (${Date.now() - t0} ms)`);
    } catch (e) {
      failed++;
      // (Playwright appends the whole browser log to some errors; the first lines say it)
      console.log(`FAIL  ${name}\n      ${String(e && e.message || e).split('\n').slice(0, 12).join('\n      ')}`);
    }
  }
  return failed;
}

module.exports = { launch, watchErrors, runTests, until, CDN_ALLOWED };
