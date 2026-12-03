// A stand-in for the Firestore backend, for the hermetic suites: answers the Listen
// stream of the real Firebase SDK in the bundle, so that its document listeners and
// getDoc calls see server-sourced snapshots without anything leaving the machine.
//
// The SDK runs Listen over WebChannel (closure-library's webchannel, embedded in
// extjs/firebase/vendor/firebase-shim.js): XHRs to
// https://firestore.googleapis.com/google.firestore.v1.Firestore/Listen/channel?..., told
// apart by their URL parameters:
//   - The handshake: a POST without SID. Its form body carries the stream's first
//     messages (`count=N&ofs=0&req0___data__=<JSON>...`, plus `headers=`); the answer
//     opens the session: array 0, `["c", <SID>, <host prefix>, <version 8>, <server
//     version>, <keep-alive ms>]`.
//   - Forward POSTs (SID=<SID>, RID=<n>): further messages, same body format. Answered
//     with `[1, <last array id sent>, <bytes outstanding>]` (a leading 0 would mean "your
//     back channel is missing").
//   - The back channel: a GET with RID=rpc, SID, AID (the last array id the client has)
//     and CI (0: streaming, 1: long-polling). The server's messages come down here as
//     arrays `[<id>, [<message>]]`.
//   - TYPE=terminate (a beacon) when the client closes the session.
// Every response body is a sequence of chunks, each `<length>\n<JSON>` with the length
// counted in UTF-16 units. A route can only answer a request in one piece, so the back
// channel is held until there is something to send (or a keep-alive is due) and then
// completed; the client simply opens the next one, as it does after a long poll (and
// should the SDK's buffering-proxy detection switch it to long-polling, nothing changes
// here). Arrays the client has not acknowledged (through AID) are sent again on its next
// back channel, so a back channel the client abandoned loses nothing.
//
// The messages are the google.firestore.v1 ListenRequest / ListenResponse protos in their
// proto3 JSON form. Per target added (only document targets are understood: the client
// never queries a collection) the backend answers, once [lookup] has settled the
// document: ADD; the document (documentChange) if there is one; CURRENT; and a global
// NO_CHANGE with a read time, which is what makes the SDK raise a snapshot (a CURRENT
// document target without a document is a server-confirmed miss). A removed target gets
// REMOVE. Anything else on the stream, or a request this does not recognise, is declined
// and so fails the run as a leak.
//
// VERBOSE=1 logs every Firestore request and what was sent back.

const CHANNEL = /^\/google\.firestore\.v1\.Firestore\/(\w+)\/channel$/;
// How long an idle back channel is held before a keep-alive (noop) completes it; well
// under the client's back channel timeout (1.5 x the keep-alive interval announced in the
// handshake).
const HOLD_MS = 10000;
const KEEPALIVE_MS = 30000;
const VERBOSE = Boolean(process.env.VERBOSE);

const chunks = arrays => arrays.map(a => { const s = JSON.stringify(a); return `${s.length}\n${s}`; }).join('');

// A JavaScript value as a Firestore Value, in proto3 JSON.
function toValue(v) {
  if (v === null || v === undefined) return { nullValue: null };
  if (typeof v === 'boolean') return { booleanValue: v };
  if (typeof v === 'number') return Number.isInteger(v) ? { integerValue: String(v) } : { doubleValue: v };
  if (typeof v === 'string') return { stringValue: v };
  if (Array.isArray(v)) return { arrayValue: { values: v.map(toValue) } };
  return { mapValue: { fields: toFields(v) } };
}
const toFields = o => Object.fromEntries(Object.entries(o).map(([k, v]) => [k, toValue(v)]));

// [lookup(path)] says what the backend holds at [path] (e.g. 'users/uid-1'): an object
// (the document's fields), null (no such document) or undefined (the backend never
// answers: the listener stays pending, as on a stalled stream), or a promise of one of
// these (the answer comes when it settles). [origin] is the page's origin, for CORS.
function firestore({ lookup, origin, log = VERBOSE ? (...a) => console.log('      [firestore]', ...a) : () => {} }) {
  const sessions = new Map();
  let nextSession = 0;
  let clock = Date.parse('2026-01-01T00:00:00Z');
  // read times only move forward, or the SDK ignores the snapshot
  const readTime = () => new Date(clock += 1000).toISOString();
  const resumeToken = () => Buffer.from(`t${clock}`).toString('base64');
  const listens = [];   // every target added: { targetId, path }
  const pending = new Set();   // held back channels: { finish }

  const cors = {
    'access-control-allow-origin': origin,
    'access-control-allow-credentials': 'true',
    'access-control-allow-headers': '*',
    'access-control-allow-methods': 'GET, POST, OPTIONS',
    'access-control-expose-headers': 'X-HTTP-Session-Id, X-HTTP-Initial-Response',
  };
  const send = (route, body, headers = {}) =>
    route.fulfill({ status: 200, headers: { ...cors, ...headers }, contentType: 'application/javascript; charset=utf-8', body })
      .catch(() => { /* the client dropped the request, or the context is closing */ });

  // queue [payload] ([message], or ['noop']) on [session]'s back channel, and deliver
  // it if one is waiting
  function queue(session, payload) {
    session.arrays.push([++session.lastId, payload]);
    if (session.waiting) session.waiting.finish();
  }
  const push = (session, message) => queue(session, [message]);

  // Answer what the client sent on the stream.
  function receive(session, message) {
    if (message.addTarget) {
      const { targetId, documents } = message.addTarget;
      const names = documents && documents.documents;
      if (!names || names.length !== 1) return false;
      const name = names[0];
      const path = name.split('/documents/')[1];
      listens.push({ targetId, path });
      session.targets.add(targetId);
      push(session, { targetChange: { targetChangeType: 'ADD', targetIds: [targetId] } });
      Promise.resolve(lookup(path)).then(doc => {
        if (doc === undefined || !session.targets.has(targetId) || session.closed) return;
        log(`answer ${path} (target ${targetId}): ${doc === null ? 'no such document' : JSON.stringify(doc)}`);
        if (doc !== null) {
          const time = readTime();
          push(session, { documentChange: { document: { name, fields: toFields(doc), createTime: time, updateTime: time }, targetIds: [targetId] } });
        }
        push(session, { targetChange: { targetChangeType: 'CURRENT', targetIds: [targetId], resumeToken: resumeToken(), readTime: readTime() } });
        push(session, { targetChange: { targetChangeType: 'NO_CHANGE', resumeToken: resumeToken(), readTime: readTime() } });
      });
      return true;
    }
    if (message.removeTarget !== undefined) {
      session.targets.delete(message.removeTarget);
      push(session, { targetChange: { targetChangeType: 'REMOVE', targetIds: [message.removeTarget] } });
      return true;
    }
    return false;
  }

  // The messages in a forward request's form body, in order.
  function messages(body) {
    const form = new URLSearchParams(body || '');
    const out = [];
    for (const [key, value] of form) {
      const m = /^req(\d+)___data__$/.exec(key);
      if (m) out[Number(m[1])] = JSON.parse(value);
    }
    return out.filter(Boolean);
  }

  // Deal with a request to the Firestore host; false if it is not one this understands.
  async function handle(route, url) {
    const request = route.request();
    const method = request.method();
    const q = url.searchParams;
    const rpc = (CHANNEL.exec(url.pathname) || [])[1];
    log(`${method} ${rpc || url.pathname} ${['SID', 'RID', 'AID', 'CI', 'TYPE'].filter(k => q.has(k)).map(k => `${k}=${q.get(k)}`).join(' ')}`);
    if (method === 'OPTIONS') return send(route, '');
    if (rpc !== 'Listen') return false;

    if (q.get('TYPE') === 'terminate') {
      const session = sessions.get(q.get('SID'));
      if (session) { session.closed = true; sessions.delete(q.get('SID')); if (session.waiting) session.waiting.finish(); }
      return send(route, '');
    }

    if (method === 'POST') {
      let sent;
      try { sent = messages(request.postData()); } catch (e) { log(`unreadable request body: ${e.message}`); return false; }
      let session;
      if (!q.has('SID')) {
        const sid = `session-${++nextSession}`;
        session = { sid, arrays: [], lastId: 0, delivered: 0, targets: new Set(), waiting: null, closed: false };
        sessions.set(sid, session);
      } else {
        session = sessions.get(q.get('SID'));
        if (!session) { log(`unknown SID ${q.get('SID')}`); return false; }
      }
      for (const message of sent) {
        log(`  <- ${JSON.stringify(message)}`);
        if (!receive(session, message)) { log('  (not understood)'); return false; }
      }
      if (!q.has('SID')) {
        const body = chunks([[[0, ['c', session.sid, '', 8, 14, KEEPALIVE_MS]]]]);
        log(`  -> ${body.split('\n')[1]}`);
        return send(route, body, { 'x-http-session-id': `gsession-${session.sid}` });
      }
      return send(route, chunks([[1, session.delivered, 0]]));
    }

    if (method === 'GET' && q.get('RID') === 'rpc') {
      const session = sessions.get(q.get('SID'));
      if (!session) { log(`unknown SID ${q.get('SID')}`); return false; }
      // what the client has is acknowledged; what it has not, it gets again
      const acknowledged = Number(q.get('AID'));
      session.arrays = session.arrays.filter(([id]) => id > acknowledged);
      if (session.waiting) session.waiting.finish(true);   // superseded: the client gave up on it
      if (!session.arrays.length && !session.closed) {
        let superseded = false;
        await new Promise(resolve => {
          const waiting = { finish: dropped => { superseded = Boolean(dropped); clearTimeout(timer); pending.delete(waiting); if (session.waiting === waiting) session.waiting = null; resolve(); } };
          const timer = setTimeout(() => { if (!session.arrays.length) queue(session, ['noop']); else waiting.finish(); }, HOLD_MS);
          session.waiting = waiting;
          pending.add(waiting);
        });
        if (superseded) return route.abort().catch(() => {});
      }
      const arrays = session.arrays.slice();
      if (arrays.length) session.delivered = arrays[arrays.length - 1][0];
      log(`  -> ${arrays.map(a => JSON.stringify(a)).join(' ') || '(nothing: session closed)'}`);
      return send(route, chunks([arrays]));
    }
    return false;
  }

  return {
    handle,
    listens,
    // the paths listened to so far
    paths: () => listens.map(l => l.path),
    // let every held back channel go, at the end of a test
    dispose: () => { for (const s of sessions.values()) s.closed = true; for (const w of [...pending]) w.finish(); },
  };
}

module.exports = { firestore };
