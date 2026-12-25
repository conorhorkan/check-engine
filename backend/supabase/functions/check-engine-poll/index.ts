// Every 5 minutes pg_cron POSTs here (migration 0002) with the Vault secret in
// `x-ce-secret`. For each registered player it reads their Chess.com games for
// this month, finds games that finished since the last check, and notifies:
//   report  "Lost to a 1328 · −8"   (per speed, Settings → post-game report)
//   best    "New best: 1403 rapid"  (the speed goals follow)
// The full report (accuracy, key moment, blunders) is built on the phone by
// Stockfish when the notification arrives; the server never analyses games.
// Daily reminders and the weekly summary are local notifications on the phone.
//
// Deployed with verify_jwt off because the Vault secret is the credential.
import { admin, CcGame, cleanPrefs, Db, json, sendApns, UA } from '../_shared/ce.ts';

const PER_RUN = 25;          // players checked per run
const MAX_REPORTS = 2;       // up to this many new games: one notification each; more: one summary
const DRAWS = new Set(['agreed', 'repetition', 'stalemate', 'insufficient', '50move', 'timevsinsufficient']);

type Device = {
  id: string; username: string; apns_token: string | null; apns_env: string; prefs: Record<string, unknown>;
  bests: Record<string, number>; last_game_end: number | null; archive_etag: string | null; archive_month: string | null;
};

const monthKey = (d: Date) => `${d.getUTCFullYear()}/${String(d.getUTCMonth() + 1).padStart(2, '0')}`;
const article = (n: number) => (String(n)[0] === '8' || (n >= 1100 && n < 1200) || (n >= 1800 && n < 1900) ? 'an' : 'a');
const signed = (n: number) => (n > 0 ? `+${n}` : n < 0 ? `−${-n}` : '±0');
const speedName = (tc: string) => tc[0].toUpperCase() + tc.slice(1);

async function getMonth(username: string, month: string, etag: string | null) {
  const r = await fetch(`https://api.chess.com/pub/player/${username}/games/${month}`, {
    headers: { 'User-Agent': UA, ...(etag ? { 'If-None-Match': etag } : {}) },
  });
  if (r.status === 304) return { notModified: true as const };
  if (r.status === 404 || r.status === 410) return { missing: true as const };
  if (!r.ok) throw new Error(`chess.com ${r.status}`);
  const body = await r.json();
  return { games: (body.games ?? []) as CcGame[], etag: r.headers.get('etag') };
}

async function playerGone(username: string) {
  const r = await fetch(`https://api.chess.com/pub/player/${username}`, { headers: { 'User-Agent': UA } });
  return r.status === 404 || r.status === 410;
}

// Highest rated-game rating per speed over the past 12 months of games. Not
// Chess.com's own "best", which often comes from the first, provisional games.
async function startingBests(username: string) {
  const r = await fetch(`https://api.chess.com/pub/player/${username}/games/archives`, { headers: { 'User-Agent': UA } });
  if (!r.ok) return {};
  const urls = ((await r.json()).archives ?? []) as string[];
  const me = username.toLowerCase();
  const out: Record<string, number> = {};
  for (const url of urls.slice(-12)) {
    const m = await fetch(url, { headers: { 'User-Agent': UA } });
    if (!m.ok) continue;
    for (const g of ((await m.json()).games ?? []) as CcGame[]) {
      if (!g.rated || g.rules !== 'chess') continue;
      const rating = (g.white.username.toLowerCase() === me ? g.white : g.black).rating;
      if (rating > (out[g.time_class] ?? 0)) out[g.time_class] = rating;
    }
  }
  return out;
}

async function log(db: Db, deviceId: string, kind: string, status: string, title?: string, body?: string, detail?: unknown) {
  await db.from('ce_events').insert({ device_id: deviceId, kind, status, title, body, detail: detail ?? null });
}

async function notify(db: Db, d: Device, kind: string, title: string, body: string, route: string) {
  const r = await sendApns(d, { title, body, route, thread: kind });
  if (r.dropToken) {
    // Apple says the app is gone from that phone: forget the player entirely (privacy policy).
    await db.from('ce_devices').delete().eq('id', d.id);
    throw new DeviceGone();
  }
  await log(db, d.id, kind, r.status, title, body, r.detail);
}
class DeviceGone extends Error {}

async function checkDevice(db: Db, d: Device) {
  const prefs = cleanPrefs(d.prefs);
  const now = new Date();
  const month = monthKey(now);
  const sameMonth = d.archive_month === month;
  const res = await getMonth(d.username, month, sameMonth ? d.archive_etag : null);
  if ('notModified' in res) return 'unchanged';
  if ('missing' in res) {
    if (await playerGone(d.username)) {
      await db.from('ce_devices').update({ username_missing: true }).eq('id', d.id);
      await log(db, d.id, 'skip', 'username_missing');
      return 'username_missing';
    }
    await db.from('ce_devices').update({ archive_month: month, archive_etag: null }).eq('id', d.id);
    return 'no_games_this_month';
  }
  let games = res.games.filter((g) => g.rules === 'chess');
  // Month just rolled over: last month's final games could still be unseen.
  if (!sameMonth && d.last_game_end) {
    const prev = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() - 1, 1));
    const old = await getMonth(d.username, monthKey(prev), null);
    if ('games' in old && old.games) games = [...old.games.filter((g) => g.rules === 'chess'), ...games];
  }
  games.sort((a, b) => a.end_time - b.end_time);
  const newest = games.length ? games[games.length - 1].end_time : d.last_game_end;

  // First check for this player: remember where we are, don't notify about history.
  if (d.last_game_end === null) {
    await db.from('ce_devices').update({
      last_game_end: newest ?? Math.floor(Date.now() / 1000), archive_month: month, archive_etag: res.etag,
      bests: await startingBests(d.username),
    }).eq('id', d.id);
    return 'baseline';
  }

  const me = d.username.toLowerCase();
  const fresh = games.filter((g) => g.end_time > d.last_game_end!);
  const bests = { ...d.bests };
  const lastRating: Record<string, number> = {};
  for (const g of games.filter((g) => g.end_time <= d.last_game_end!)) {
    const side = g.white.username.toLowerCase() === me ? g.white : g.black;
    if (g.rated) lastRating[g.time_class] = side.rating;
  }

  const reports: { title: string; body: string; route: string; result: string }[] = [];
  const bestFrom: Record<string, number | undefined> = {};
  for (const g of fresh) {
    const white = g.white.username.toLowerCase() === me;
    const mine = white ? g.white : g.black, theirs = white ? g.black : g.white;
    const verb = mine.result === 'win' ? 'Beat' : DRAWS.has(mine.result) ? 'Drew with' : 'Lost to';
    const prev = lastRating[g.time_class];
    const diff = g.rated && prev !== undefined ? ` · ${signed(mine.rating - prev)}` : '';
    if (g.rated) lastRating[g.time_class] = mine.rating;
    if (prefs.report && prefs.reportSpeeds.includes(g.time_class)) {
      reports.push({
        title: `${verb} ${article(theirs.rating)} ${theirs.rating}${diff}`,
        body: `${speedName(g.time_class)}${g.rated ? '' : ' · unrated'}. Tap to see where it turned.`,
        route: `/report?game=${encodeURIComponent(g.url)}`,
        result: verb,
      });
    }
    if (g.rated && (bests[g.time_class] ?? 0) < mine.rating) {
      if (!(g.time_class in bestFrom)) bestFrom[g.time_class] = bests[g.time_class];
      bests[g.time_class] = mine.rating;
    }
  }
  // Mark these games as handled before sending anything. If this fails nothing is sent and the next run tries again;
  // the other way round, a failed update would send the same alerts every five minutes.
  const { error } = await db.from('ce_devices').update({
    last_game_end: newest, archive_month: month, archive_etag: res.etag, bests, updated_at: new Date().toISOString(),
  }).eq('id', d.id);
  if (error) throw new Error(`could not save progress: ${error.message}`);

  // Up to MAX_REPORTS games: one notification each. More (a bullet binge): one summary.
  if (reports.length > MAX_REPORTS) {
    const won = reports.filter((r) => r.result === 'Beat').length, lost = reports.filter((r) => r.result === 'Lost to').length;
    const drawn = reports.length - won - lost;
    const tally = [`${won} won`, `${lost} lost`, ...(drawn ? [`${drawn} drawn`] : [])].join(', ');
    const last = reports[reports.length - 1];
    await notify(db, d, 'report', `${reports.length} new games · ${tally}`, `Latest: ${last.title}. Tap for Recent games.`, '/today');
  } else {
    for (const r of reports) await notify(db, d, 'report', r.title, r.body, r.route);
  }
  // One "new best" per run, with the final rating, only for the speed goals follow.
  const tc = prefs.bestSpeed;
  if (prefs.best && tc in bestFrom && bestFrom[tc] !== undefined) {
    await notify(db, d, 'best', `New best: ${bests[tc]} ${tc}`, `Your highest ${tc} rating in the past year, up from ${bestFrom[tc]}.`, '/stats');
  }

  return `${fresh.length} new`;
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'use POST' }, 405);
  const db = admin();
  const { data: ok } = await db.rpc('ce_secret_ok', { p_secret: req.headers.get('x-ce-secret') ?? '' });
  if (!ok) return json({ error: 'forbidden' }, 403);

  const { data: devices, error } = await db.rpc('ce_claim', { p_limit: PER_RUN });
  if (error) return json({ error: error.message }, 500);
  const results: Record<string, string> = {};
  for (const d of (devices ?? []) as Device[]) {
    try {
      results[d.id] = await checkDevice(db, d);
    } catch (e) {
      if (e instanceof DeviceGone) { results[d.id] = 'deleted: app removed'; continue; }
      results[d.id] = 'error';
      await log(db, d.id, 'error', 'failed', undefined, undefined, { message: String(e) });
    }
  }
  return json({ checked: Object.keys(results).length, results });
});
