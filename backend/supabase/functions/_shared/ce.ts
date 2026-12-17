// Shared by check-engine (the app's API) and check-engine-poll (the cron job).
import { createClient } from 'npm:@supabase/supabase-js@2';

export type Db = ReturnType<typeof admin>;
export const admin = () =>
  createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
export const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

// Who we say we are to Chess.com and Lichess. Both ask API clients to identify themselves.
export const UA = 'CheckEngine/0.1 (+https://github.com/conorhorkan/check-engine)';

export async function sha256(s: string) {
  const d = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, '0')).join('');
}
export function randomSecret() {
  const b = crypto.getRandomValues(new Uint8Array(32));
  return 'ce_' + [...b].map((x) => x.toString(16).padStart(2, '0')).join('');
}

// ---------- preferences ----------
// Mirrors the app's Settings. Anything missing falls back to these defaults.
export type Prefs = {
  report: boolean;          // post-game report notification
  reportSpeeds: string[];   // which time classes get a report
  best: boolean;            // "new best rating" notification
  bestSpeed: string;        // the speed goals follow
};
export const DEFAULT_PREFS: Prefs = { report: true, reportSpeeds: ['rapid', 'blitz'], best: true, bestSpeed: 'rapid' };
const SPEEDS = ['bullet', 'blitz', 'rapid', 'daily'];
export function cleanPrefs(input: unknown, base: Partial<Prefs> = {}): Prefs {
  const p = { ...DEFAULT_PREFS, ...base };
  if (input && typeof input === 'object') {
    const i = input as Record<string, unknown>;
    if (typeof i.report === 'boolean') p.report = i.report;
    if (typeof i.best === 'boolean') p.best = i.best;
    if (Array.isArray(i.reportSpeeds)) p.reportSpeeds = i.reportSpeeds.filter((s) => SPEEDS.includes(s as string)) as string[];
    if (typeof i.bestSpeed === 'string' && SPEEDS.includes(i.bestSpeed)) p.bestSpeed = i.bestSpeed;
  }
  return p;
}

// ---------- Chess.com ----------
export const cleanUsername = (u: unknown) =>
  typeof u === 'string' && /^[A-Za-z0-9_-]{3,25}$/.test(u.trim()) ? u.trim().toLowerCase() : null;

export async function chesscomPlayer(username: string) {
  const r = await fetch(`https://api.chess.com/pub/player/${username}`, { headers: { 'User-Agent': UA } });
  if (r.status === 404 || r.status === 410) return { found: false as const };
  if (!r.ok) throw new Error(`chess.com ${r.status}`);
  const p = await r.json();
  return { found: true as const, username: (p.username as string) ?? username, avatar: p.avatar as string | undefined };
}

export type CcGame = {
  url: string; end_time: number; time_class: string; rated: boolean; rules: string;
  white: { username: string; rating: number; result: string };
  black: { username: string; rating: number; result: string };
};

// ---------- APNs ----------
// Needs four function secrets: APNS_KEY_P8 (the .p8 file's text), APNS_KEY_ID,
// APNS_TEAM_ID and APNS_TOPIC (the app's bundle id). Without them nothing is
// sent and the poller logs what it would have sent as status 'no_apns_key'.
let jwtCache: { token: string; at: number } | null = null;

function pemToDer(pem: string) {
  const b64 = pem.replace(/-----[^-]+-----/g, '').replace(/\s+/g, '');
  return Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
}
const b64url = (b: Uint8Array | string) =>
  btoa(typeof b === 'string' ? b : String.fromCharCode(...b)).replace(/=+$/, '').replace(/\+/g, '-').replace(/\//g, '_');

async function apnsJwt() {
  if (jwtCache && Date.now() - jwtCache.at < 45 * 60_000) return jwtCache.token;
  const keyId = Deno.env.get('APNS_KEY_ID')!, teamId = Deno.env.get('APNS_TEAM_ID')!;
  const key = await crypto.subtle.importKey('pkcs8', pemToDer(Deno.env.get('APNS_KEY_P8')!),
    { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const head = b64url(JSON.stringify({ alg: 'ES256', kid: keyId }));
  const claims = b64url(JSON.stringify({ iss: teamId, iat: Math.floor(Date.now() / 1000) }));
  const sig = new Uint8Array(await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, new TextEncoder().encode(`${head}.${claims}`)));
  const token = `${head}.${claims}.${b64url(sig)}`;
  jwtCache = { token, at: Date.now() };
  return token;
}
export const apnsReady = () =>
  ['APNS_KEY_P8', 'APNS_KEY_ID', 'APNS_TEAM_ID', 'APNS_TOPIC'].every((k) => !!Deno.env.get(k));

export type PushResult = { status: 'sent' | 'no_apns_key' | 'no_token' | 'failed'; dropToken?: boolean; detail?: unknown };

export async function sendApns(
  device: { apns_token: string | null; apns_env: string },
  msg: { title: string; body: string; route: string; thread: string },
): Promise<PushResult> {
  if (!device.apns_token) return { status: 'no_token' };
  if (!apnsReady()) return { status: 'no_apns_key' };
  const host = device.apns_env === 'sandbox' ? 'api.sandbox.push.apple.com' : 'api.push.apple.com';
  const r = await fetch(`https://${host}/3/device/${device.apns_token}`, {
    method: 'POST',
    headers: {
      authorization: `bearer ${await apnsJwt()}`,
      'apns-topic': Deno.env.get('APNS_TOPIC')!,
      'apns-push-type': 'alert',
      'apns-priority': '10',
      'content-type': 'application/json',
    },
    body: JSON.stringify({
      aps: { alert: { title: msg.title, body: msg.body }, sound: 'default', 'thread-id': msg.thread, 'mutable-content': 1 },
      route: msg.route,
    }),
  });
  if (r.ok) return { status: 'sent' };
  const detail = await r.json().catch(() => ({}));
  const reason = (detail as { reason?: string }).reason ?? '';
  return { status: 'failed', detail: { http: r.status, reason }, dropToken: r.status === 410 || reason === 'BadDeviceToken' || reason === 'Unregistered' };
}

// ---------- Lichess opening data, cached for everyone ----------
export const epdOf = (fen: string) => fen.trim().split(/\s+/).slice(0, 4).join(' ');
export const validEpd = (s: string) =>
  /^([pnbrqkPNBRQK1-8]{1,8}\/){7}[pnbrqkPNBRQK1-8]{1,8} [wb] (-|K?Q?k?q?) (-|[a-h][36])$/.test(s);

async function lichess(url: string) {
  const r = await fetch(url, { headers: { 'User-Agent': UA, Accept: 'application/json' } });
  if (r.status === 404) return null;              // cloud-eval has no analysis for this position
  if (r.status === 429) throw new Error('lichess rate limit');
  if (!r.ok) throw new Error(`lichess ${r.status}`);
  return await r.json();
}
export async function fetchMasters(epd: string) {
  const u = new URL('https://explorer.lichess.ovh/masters');
  u.searchParams.set('fen', `${epd} 0 1`); u.searchParams.set('moves', '12'); u.searchParams.set('topGames', '0');
  const d = await lichess(u.toString());
  if (!d) return null;
  const moves = (d.moves ?? []).map((m: Record<string, unknown>) => ({
    uci: m.uci, san: m.san, white: m.white, draws: m.draws, black: m.black,
    opening: (m.opening as { name?: string } | null)?.name ?? null,
  }));
  return { white: d.white, draws: d.draws, black: d.black, moves, opening: d.opening?.name ?? null };
}
export async function fetchCloudEval(epd: string) {
  const u = new URL('https://lichess.org/api/cloud-eval');
  u.searchParams.set('fen', `${epd} 0 1`); u.searchParams.set('multiPv', '5');
  const d = await lichess(u.toString());
  if (!d) return { pvs: [] };
  return { depth: d.depth, pvs: (d.pvs ?? []).map((p: Record<string, unknown>) => ({ moves: String(p.moves ?? '').split(' ').slice(0, 8).join(' '), cp: p.cp ?? null, mate: p.mate ?? null })) };
}
