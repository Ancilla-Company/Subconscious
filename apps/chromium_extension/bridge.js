// Background engine bridge (MV3 service worker module).
//
// Connects to the paired engine on its own, so an agent can drive the browser while the side
// panel is closed. It registers the `browser` tool group and answers `client.tool.request`
// frames with the same handlers the panel used to run (tools/browser.js). Pairing still happens
// in the panel (it needs the account session); this only reuses the stored connection.
//
// Lifetime: a service worker is stopped when idle. An open WebSocket that sends or receives a
// frame at least every 30 s keeps it alive (Chrome 116+, our minimum), so we ping every 20 s, and a
// `chrome.alarms` tick revives the worker and reconnects after any suspension or engine restart.
import { callBrowserTool } from './tools/browser.js';
import { BROWSER_IDS, browserGroupData } from './tools/wire.js';
import { bound, sanitizeResult, scrubText } from './tools/redact.js';
import { withTimeout } from './tools/common.js';

const STORAGE_KEY = 'connection';
const STATUS_KEY = 'bridge';
const ALARM = 'subconscious-bridge';
const PING_MS = 20000;
const REQUEST_TIMEOUT_MS = 50000; // the engine waits 60 s
const BACKOFF_MS = [1000, 2000, 5000, 10000, 30000];
const CLIENT_NAME = 'Chromium extension (background)';

let socket = null;
let wanted = null; // the endpoint we are connected (or connecting) to
let pingTimer = null;
let retryTimer = null;
let attempt = 0;
let connecting = false;

const errText = (e) => scrubText(String((e && e.message) || e)).slice(0, 1000);

async function setStatus(state) {
  try {
    await chrome.storage.session.set({ [STATUS_KEY]: { connected: state === 'connected', state, at: Date.now() } });
  } catch {
    /* status is advisory */
  }
  try {
    const on = state === 'connected';
    await chrome.action.setBadgeText({ text: state === 'unauthorized' ? '!' : '' });
    if (state === 'unauthorized') await chrome.action.setBadgeBackgroundColor({ color: '#B3261E' });
    await chrome.action.setTitle({
      title: on
        ? 'Subconscious (agent connected)'
        : state === 'unauthorized'
          ? 'Subconscious: pairing expired. Open the panel to pair again.'
          : 'Open Subconscious (side panel)',
    });
  } catch {
    /* action API unavailable */
  }
}

async function readConnection() {
  try {
    const r = await chrome.storage.local.get(STORAGE_KEY);
    const c = r[STORAGE_KEY];
    if (c && typeof c.engineUrl === 'string' && c.engineUrl && typeof c.engineToken === 'string' && c.engineToken) {
      return c;
    }
  } catch {
    /* fall through */
  }
  return null;
}

function endpointFor(connection) {
  const engine = new URL(connection.engineUrl);
  const url = new URL('/api/v1/events', engine);
  url.protocol = engine.protocol === 'https:' ? 'wss:' : 'ws:';
  url.searchParams.set('token', connection.engineToken);
  url.searchParams.set('client_type', 'browser_extension');
  url.searchParams.set('client_name', CLIENT_NAME);
  url.searchParams.set('client_version', chrome.runtime.getManifest().version);
  return url.toString();
}

function send(type, data, id) {
  if (!socket || socket.readyState !== WebSocket.OPEN) return;
  const frame = { v: 1, type, data: data === undefined ? null : data };
  if (id) frame.id = id;
  socket.send(JSON.stringify(frame));
}

async function runTool(group, id, args) {
  if (group !== 'browser' || !BROWSER_IDS.has(id)) throw new Error(`Unknown tool ${group}/${id}`);
  return bound(sanitizeResult(await callBrowserTool(id, args)));
}

async function answerToolRequest(frame) {
  const data = frame.data || {};
  const reply = (ok, body) =>
    send('client.tool.result', { request_id: data.request_id, ok, ...(ok ? { result: body } : { error: body }) }, frame.id);
  try {
    const args = data.arguments && typeof data.arguments === 'object' ? data.arguments : {};
    const result = await withTimeout(
      runTool(String(data.group || 'browser'), String(data.tool_name), args),
      REQUEST_TIMEOUT_MS,
      'Tool timed out',
    );
    reply(true, result === undefined ? null : result);
  } catch (e) {
    reply(false, errText(e));
  }
}

function stopTimers() {
  if (pingTimer) clearInterval(pingTimer);
  pingTimer = null;
  if (retryTimer) clearTimeout(retryTimer);
  retryTimer = null;
}

function scheduleRetry() {
  if (retryTimer || !wanted) return;
  const wait = BACKOFF_MS[Math.min(attempt, BACKOFF_MS.length - 1)];
  attempt += 1;
  retryTimer = setTimeout(() => {
    retryTimer = null;
    void connect();
  }, wait);
}

/** True when the engine answers 401 to the stored token. A refused WebSocket upgrade shows up in
 * the browser only as a plain failure, so the token is checked with one authenticated request. */
async function tokenRejected() {
  const connection = await readConnection();
  if (!connection) return false;
  try {
    const url = new URL('/api/v1/workspaces', connection.engineUrl);
    const res = await withTimeout(
      fetch(url, { headers: { Authorization: `Bearer ${connection.engineToken}` } }),
      5000,
      'timeout',
    );
    return res.status === 401;
  } catch {
    return false; // engine not running (yet)
  }
}

async function afterDrop() {
  if (await tokenRejected()) {
    // Revoked or expired: stop retrying until the user pairs again (storage change restarts us).
    wanted = null;
    await setStatus('unauthorized');
    return;
  }
  await setStatus('offline');
  scheduleRetry();
}

function open(endpoint) {
  return new Promise((resolve) => {
    let ws;
    try {
      ws = new WebSocket(endpoint);
    } catch {
      resolve(null);
      return;
    }
    let settled = false;
    const done = (value) => {
      if (!settled) {
        settled = true;
        resolve(value);
      }
    };
    ws.onopen = () => {
      socket = ws;
      // The identity travels in the query string; the hello also names a per-install client id
      // so the panel's own connection (a different id) is never rejected as a duplicate.
      send('client.hello', { clientType: 'browser_extension', clientName: CLIENT_NAME, clientId: clientIdFor() });
    };
    ws.onmessage = (event) => {
      let frame;
      try {
        frame = JSON.parse(event.data);
      } catch {
        return;
      }
      switch (frame.type) {
        case 'client.hello.ack':
          attempt = 0;
          send('tool.register', browserGroupData());
          void setStatus('connected');
          done(ws);
          break;
        case 'client.hello.reject':
          // Another worker instance (a second profile window) already holds the id: stay quiet.
          void setStatus('rejected');
          ws.close();
          break;
        case 'client.tool.request':
          void answerToolRequest(frame);
          break;
        default:
          break; // pong, chat frames, clients.changed: not for us
      }
    };
    ws.onclose = () => {
      if (socket === ws) {
        socket = null;
        if (pingTimer) clearInterval(pingTimer);
        pingTimer = null;
      }
      done(null);
      if (wanted !== endpoint) return; // we closed it ourselves, or the connection changed
      void afterDrop();
    };
    ws.onerror = () => done(null);
  });
}

// One stable id per browser profile, kept in memory only; it is regenerated after a worker restart,
// which is fine because the old socket is gone by then.
let cachedClientId = null;
function clientIdFor() {
  if (!cachedClientId) cachedClientId = `bg-${crypto.randomUUID().replace(/-/g, '').slice(0, 24)}`;
  return cachedClientId;
}

export async function connect() {
  if (connecting) return;
  if (socket && (socket.readyState === WebSocket.OPEN || socket.readyState === WebSocket.CONNECTING)) return;
  connecting = true;
  try {
    const connection = await readConnection();
    if (!connection) {
      wanted = null;
      await setStatus('unpaired');
      return;
    }
    let endpoint;
    try {
      endpoint = endpointFor(connection);
    } catch {
      return;
    }
    wanted = endpoint;
    const ws = await open(endpoint);
    if (ws) {
      stopTimers();
      pingTimer = setInterval(() => send('ping', null), PING_MS);
    }
  } finally {
    connecting = false;
  }
}

function disconnect() {
  wanted = null;
  stopTimers();
  if (socket) {
    try {
      socket.close();
    } catch {
      /* already closed */
    }
    socket = null;
  }
}

/** Starts the bridge. Call once at the top level of the service worker. */
export function startBridge() {
  chrome.alarms.create(ALARM, { periodInMinutes: 0.5 });
  chrome.alarms.onAlarm.addListener((alarm) => {
    if (alarm.name === ALARM) void connect();
  });
  chrome.runtime.onStartup.addListener(() => void connect());
  chrome.runtime.onInstalled.addListener(() => void connect());
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area !== 'local' || !changes[STORAGE_KEY]) return;
    // Paired, re-paired or unpaired: drop the old socket and follow the new connection.
    disconnect();
    attempt = 0;
    void connect();
  });
  void connect();
}
