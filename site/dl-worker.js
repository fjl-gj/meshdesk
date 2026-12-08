// Cloudflare Worker for https://dl.meshdeskai.com
// Strict whitelist proxy for github.com/fjl-gj/meshdesk release artifacts only.

const REPO = 'fjl-gj/meshdesk';
const ALLOWED_PREFIXES = [
  `https://github.com/${REPO}/releases/`,
  `https://raw.githubusercontent.com/${REPO}/`,
];

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, HEAD, OPTIONS',
};

export default {
  async fetch(request) {
    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: CORS });
    }
    if (request.method !== 'GET' && request.method !== 'HEAD') {
      return new Response('Method Not Allowed', { status: 405, headers: CORS });
    }

    const url = new URL(request.url);
    const path = url.pathname;

    if (path === '/health' || path === '/') {
      return new Response(JSON.stringify({ ok: true, service: 'meshdesk-dl', repo: REPO }), {
        status: 200,
        headers: { ...CORS, 'Content-Type': 'application/json', 'Cache-Control': 'public, max-age=60' },
      });
    }

    let upstream = '';
    if (path.startsWith('/latest/')) {
      const asset = path.slice('/latest/'.length);
      if (!asset || asset.includes('..') || asset.includes('/')) {
        return new Response('Invalid asset name', { status: 400, headers: CORS });
      }
      upstream = `https://github.com/${REPO}/releases/latest/download/${asset}`;
    } else if (path.startsWith('/https://')) {
      // Compatible with gh-proxy style prefix: https://dl.meshdeskai.com/https://github.com/fjl-gj/meshdesk/...
      const candidate = path.slice(1);
      if (!ALLOWED_PREFIXES.some((p) => candidate.startsWith(p))) {
        return new Response('Forbidden upstream (whitelist: fjl-gj/meshdesk only)', { status: 403, headers: CORS });
      }
      upstream = candidate;
    } else {
      return new Response('Not Found', { status: 404, headers: CORS });
    }

    const upstreamHeaders = { 'User-Agent': 'MeshDesk-DL-Worker/1.0' };
    const reqRange = request.headers.get('Range');
    if (reqRange) upstreamHeaders['Range'] = reqRange;

    const res = await fetch(upstream, {
      method: request.method,
      redirect: 'follow',
      headers: upstreamHeaders,
    });

    const headers = new Headers(res.headers);
    Object.entries(CORS).forEach(([k, v]) => headers.set(k, v));
    headers.set('Access-Control-Expose-Headers', 'Content-Length, Content-Range, Accept-Ranges');
    if (path.endsWith('.json')) {
      headers.set('Cache-Control', 'public, max-age=120');
    } else if (res.ok || res.status === 206) {
      headers.set('Cache-Control', 'public, max-age=3600');
    }

    return new Response(res.body, { status: res.status, headers });
  },
};
