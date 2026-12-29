#!/usr/bin/env node
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';

const execFileAsync = promisify(execFile);

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const WAITING_HTML_PATH = path.join(__dirname, 'waiting.html');

// --- Configuration ---
const HOST = process.env.BIND_HOST || '0.0.0.0';
const PORT = Number(process.env.PORT || 28672);
const WATCHER_ENABLED = process.env.PORT_WATCHER !== 'false';
const WATCH_INTERVAL_MS = Number(process.env.WATCH_INTERVAL_MS || 1000);
const MISS_THRESHOLD = Number(process.env.MISS_THRESHOLD || 1800);
const MIN_PORT = Number(process.env.MIN_PORT || 1);
const MAX_PORT = Number(process.env.MAX_PORT || 32767);
const SERVICE_NAME = process.env.SERVICE_NAME || 'localhost-proxy';
const SERVICE_PREFIX = 'localhost-';
const PROXY_ROUTE_PREFIX = `/${SERVICE_NAME}/`;

// Infrastructure ports to ignore in the background watcher
const EXCLUDED_PORTS = new Set(
  (process.env.EXCLUDED_PORTS ?? '')
    .split(',')
    .map((p) => Number(p.trim()))
    .filter((p) => Number.isInteger(p) && p > 0)
);

const isPortTracked = (port) =>
  (port >= MIN_PORT) && (port <= MAX_PORT) && !EXCLUDED_PORTS.has(port);

// --- Helpers ---
let cachedIdentity = null;

// Parse a Sprites public host of the form:
//   <service>--<sprite>--<cluster>--<org>.sprites.app
function parseSpritesAppHost(rawUrlOrHost) {
  const host = String(rawUrlOrHost)
    .replace(/^https?:\/\//i, '')
    .split('/')[0]
    .split(':')[0]
    .toLowerCase();
  const match = host.match(/^[^.]+--([^.]+)--([^.]+)--([^.]+)\.sprites\.app$/);
  if (match) {
    return { sprite: match[1], cluster: match[2], org: match[3] };
  }
  const legacyMatch = host.match(/^[^.]+--([^.]+)--([^.]+)\.sprites\.app$/);
  if (legacyMatch) {
    return { sprite: legacyMatch[1], cluster: 'default', org: legacyMatch[2] };
  }
  return null;
}

async function getSpriteIdentity(reqHost) {
  if (cachedIdentity) return cachedIdentity;

  // 1. Explicit env vars take priority
  if (process.env.SPRITE_NAME && process.env.SPRITE_ORG) {
    cachedIdentity = {
      sprite: process.env.SPRITE_NAME,
      cluster: process.env.SPRITE_CLUSTER || 'default',
      org: process.env.SPRITE_ORG,
    };
    return cachedIdentity;
  }

  // 2. Try `sprite-env info`
  try {
    const { stdout } = await execFileAsync('sprite-env', ['info'], { timeout: 5000 });
    const trimmed = stdout.trim();
    if (trimmed.startsWith('{')) {
      const info = JSON.parse(trimmed);
      const sprite = info.sprite || info.name || info.sprite_name || info.hostname;
      const cluster = info.cluster_id || info.cluster || 'default';
      let org = info.org || info.organization || info.org_slug;

      // `sprite-env info` exposes org_id (numeric) but not the org slug, so
      // derive it from an existing service's public_url when available.
      if (!org && info.services && typeof info.services === 'object') {
        for (const svc of Object.values(info.services)) {
          const parsed =
            svc && typeof svc.public_url === 'string' ? parseSpritesAppHost(svc.public_url) : null;
          if (parsed) {
            org = parsed.org;
            break;
          }
        }
      }

      if (sprite && org) {
        cachedIdentity = { sprite, cluster, org };
        return cachedIdentity;
      }
    }
  } catch {
    // Fall through to Host header parsing
  }

  // 3. Parse from incoming request Host header:
  //    localhost-proxy--<sprite>--<cluster>--<org>.sprites.app
  if (reqHost) {
    const parsed = parseSpritesAppHost(reqHost);
    if (parsed) return parsed;
  }

  return null;
}

function buildServiceUrl(port, identity) {
  if (!identity) return null;
  const cluster = identity.cluster || 'default';
  return `https://${SERVICE_PREFIX}${port}--${identity.sprite}--${cluster}--${identity.org}.sprites.app`;
}

function isValidPort(raw) {
  const n = Number(raw);
  return Number.isInteger(n) && n >= 1 && n <= 65535;
}

async function listManagedServices() {
  try {
    const { stdout } = await execFileAsync('sprite-env', ['service', 'list'], {
      timeout: 5000,
    });
    const trimmed = stdout.trim();
    if (!trimmed) return [];

    // Handle JSON output if returned
    if (trimmed.startsWith('[') || trimmed.startsWith('{')) {
      const parsed = JSON.parse(trimmed);
      let items;
      if (Array.isArray(parsed)) {
        items = parsed;
      } else if (Array.isArray(parsed.services)) {
        items = parsed.services;
      } else if (parsed.services && typeof parsed.services === 'object') {
        // `sprite-env service list` returns { services: { "<name>": {...} } }
        items = Object.keys(parsed.services);
      } else {
        items = [];
      }
      return items
        .map((svc) => (typeof svc === 'string' ? svc : svc?.name ?? svc?.service))
        .filter(
          (name) =>
            typeof name === 'string' &&
            name.startsWith(SERVICE_PREFIX) &&
            name !== SERVICE_NAME
        )
        .map((name) => ({
          service: name,
          port: Number(name.slice(SERVICE_PREFIX.length)),
        }))
        .filter((item) => isValidPort(item.port));
    }

    // Fallback: parse plain-text output for `localhost-<port>` tokens
    const found = new Set();
    for (const match of trimmed.matchAll(/\blocalhost-(\d+)\b/g)) {
      const port = Number(match[1]);
      if (isValidPort(port)) found.add(port);
    }
    return [...found].map((port) => ({ service: `${SERVICE_PREFIX}${port}`, port }));
  } catch (err) {
    console.error(`[${SERVICE_NAME}] failed to list services:`, err.message);
    return [];
  }
}

async function ensureService(port, identity) {
  const service = `${SERVICE_PREFIX}${port}`;
  const existing = await listManagedServices();
  const alreadyExists = existing.some((s) => s.service === service);

  let created = false;
  if (!alreadyExists) {
    try {
      await execFileAsync(
        'sprite-env',
        ['service', 'register', service, '--port', String(port), '--protocol', 'http'],
        { timeout: 10000 }
      );
      created = true;
      console.log(`[${SERVICE_NAME}] registered service ${service} -> port ${port}`);
    } catch (err) {
      // If a concurrent call already registered it, treat as idempotent success
      const msg = (err.stderr || err.message || '').toLowerCase();
      if (!msg.includes('already exists') && !msg.includes('already registered')) {
        throw err;
      }
    }
  }

  return {
    port,
    service,
    url: buildServiceUrl(port, identity),
    created,
  };
}

async function deleteService(port) {
  const service = `${SERVICE_PREFIX}${port}`;
  try {
    await execFileAsync('sprite-env', ['service', 'unregister', service], {
      timeout: 10000,
    });
    console.log(`[${SERVICE_NAME}] unregistered service ${service}`);
    return { port, service, deleted: true };
  } catch (err) {
    const msg = (err.stderr || err.message || '').toLowerCase();
    if (
      msg.includes('not found') ||
      msg.includes('does not exist') ||
      msg.includes('not registered')
    ) {
      return { port, service, deleted: false };
    }
    throw err;
  }
}

// --- ss Port Watcher ---
async function getListeningPorts() {
  const ports = new Set();

  let stdout;
  try {
    // -H: no header, -l: listening only, -t: TCP (includes IPv6), -n: numeric ports
    ({ stdout } = await execFileAsync('ss', ['-Hltn'], { timeout: 5000 }));
  } catch (err) {
    console.error(`[${SERVICE_NAME}] failed to list listening ports via ss:`, err.message);
    return ports;
  }

  for (const line of stdout.split('\n')) {
    const parts = line.trim().split(/\s+/);
    if (parts.length < 4) continue;

    // Columns are [State Recv-Q Send-Q] Local Address:Port Peer Address:Port,
    // so the local address is second-to-last (e.g. "0.0.0.0:8080" or "[::1]:8080")
    const localAddr = parts[parts.length - 2];
    const lastColon = localAddr.lastIndexOf(':');
    if (lastColon === -1) continue;

    const port = Number(localAddr.slice(lastColon + 1));
    if (Number.isInteger(port)) {
      ports.add(port);
    }
  }
  return ports;
}

const missCounts = new Map();
let watchInFlight = false;

async function runWatcherTick() {
  if (watchInFlight) return;
  watchInFlight = true;
  try {
    const listening = await getListeningPorts();
    const active = await listManagedServices();
    const activeSet = new Set(active.map((s) => s.port));
    const identity = await getSpriteIdentity();

    // Auto-register newly listening ports
    for (const port of listening) {
      if (!isPortTracked(port)) {
        continue;
      }
      missCounts.delete(port);
      if (!activeSet.has(port)) {
        try {
          await ensureService(port, identity);
        } catch (err) {
          console.error(`[watcher] register ${port} failed:`, err.message);
        }
      }
    }

    // Track missing ports and remove after MISS_THRESHOLD consecutive misses
    for (const { port } of active) {
      const next = (missCounts.get(port) ?? 0) + 1;
      if (!isPortTracked(port) || next > MISS_THRESHOLD) {
        missCounts.delete(port);
        try {
          await deleteService(port);
        } catch (err) {
          console.error(`[watcher] unregister ${port} failed:`, err.message);
        }
      } else {
        missCounts.set(port, next);
      }
    }
  } finally {
    watchInFlight = false;
  }
}

// --- HTTP Server ---
function sendJson(res, status, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
  });
  res.end(body);
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);
  const { pathname } = url;

  try {
    // Health check
    if (req.method === 'GET' && pathname === '/healthz') {
      return sendJson(res, 200, { ok: true, service: SERVICE_NAME, port: PORT, watcher: WATCHER_ENABLED });
    }

    // Frontend waiting / redirect page
    if (req.method === 'GET' && pathname.startsWith(PROXY_ROUTE_PREFIX)) {
      try {
        const html = await fs.promises.readFile(WAITING_HTML_PATH, 'utf8');
        res.writeHead(200, {
          'Content-Type': 'text/html; charset=utf-8',
          'Cache-Control': 'no-store',
        });
        res.end(html);
      } catch (err) {
        console.error(`[${SERVICE_NAME}] failed to read waiting.html:`, err.message);
        sendJson(res, 500, { error: 'waiting.html missing or unreadable' });
      }
      return;
    }

    // GET /api/proxies
    if (req.method === 'GET' && pathname === '/api/proxies') {
      const identity = await getSpriteIdentity(req.headers.host);
      const services = await listManagedServices();
      return sendJson(
        res,
        200,
        services.map((s) => ({
          ...s,
          url: buildServiceUrl(s.port, identity),
        }))
      );
    }

    // POST /api/proxies/:port | DELETE /api/proxies/:port
    const apiMatch = pathname.match(/^\/api\/proxies\/(\d+)$/);
    if (apiMatch) {
      const port = Number(apiMatch[1]);
      if (!isValidPort(port)) {
        return sendJson(res, 400, { error: 'Invalid port number' });
      }

      if (req.method === 'POST') {
        const identity = await getSpriteIdentity(req.headers.host);
        const result = await ensureService(port, identity);
        return sendJson(res, result.created ? 201 : 200, result);
      }

      if (req.method === 'DELETE') {
        const result = await deleteService(port);
        return sendJson(res, 200, result);
      }

      return sendJson(res, 405, { error: 'Method not allowed' });
    }

    return sendJson(res, 404, { error: 'Not found' });
  } catch (err) {
    console.error(`[${SERVICE_NAME}] request error:`, err);
    return sendJson(res, 500, { error: err.message || 'Internal error' });
  }
});

server.listen(PORT, HOST, () => {
  console.log(`[${SERVICE_NAME}] listening on http://${HOST}:${PORT}`);
  if (WATCHER_ENABLED) {
    console.log(
      `[${SERVICE_NAME}] port watcher active (${MIN_PORT}-${MAX_PORT}, every ${WATCH_INTERVAL_MS}ms, excluding [${[...EXCLUDED_PORTS].join(',')}])`
    );
    setInterval(runWatcherTick, WATCH_INTERVAL_MS).unref();
  }
});