// The Check Engine app's API. One endpoint, POST JSON with an `action`.
// There is no sign-in: `register` returns a device secret the app keeps in the
// Keychain and sends as `Authorization: Bearer ce_…` on every other call.
//
//   register {username, apnsToken?, apnsEnv?, prefs?}  -> {deviceId, secret, username}
//   status   {}                                         -> {username, usernameMissing, prefs, lastCheckedAt}
//   update   {username?, apnsToken?, apnsEnv?, prefs?}  -> {ok, username}
//   delete   {}                                         -> {ok}   removes everything stored for the device
//   book     {positions: [epd, …]}                      -> {positions: {epd: {masters}}, pending: [epd], wait?: seconds}
//   content  {key}                                      -> {key, version, body}
//
// Deployed with verify_jwt off: the device secret is the credential.
import {
  admin, chesscomPlayer, cleanPrefs, cleanUsername, Db, fetchMasters, json, RateLimited, randomSecret, sha256, validEpd,
} from '../_shared/ce.ts';

const MAX_DEVICES = 500;        // a friends test, not a public service
const BOOK_MAX_ASK = 60;        // positions per book call
const BOOK_MAX_FETCH = 12;      // uncached positions fetched from Lichess per call

type Device = { id: string; username: string; username_missing: boolean; prefs: Record<string, unknown>; last_checked_at: string | null };

async function deviceFor(db: Db, req: Request): Promise<Device | null> {
  const secret = (req.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '');
  if (!secret.startsWith('ce_')) return null;
  const { data } = await db.from('ce_devices').select('id, username, username_missing, prefs, last_checked_at')
    .eq('secret_hash', await sha256(secret)).maybeSingle();
  return (data as Device | null) ?? null;
}

const cleanToken = (t: unknown) => (typeof t === 'string' && /^[0-9a-fA-F]{32,200}$/.test(t) ? t.toLowerCase() : null);
const cleanEnv = (e: unknown) => (e === 'sandbox' ? 'sandbox' : 'production');

// One phone, one registration: a second one with the same push token would mean every alert twice.
async function dropTwins(db: Db, id: string, token: unknown) {
  if (typeof token !== 'string') return;
  const { error } = await db.from('ce_devices').delete().eq('apns_token', token).neq('id', id);
  if (error) console.warn('dropTwins', error.message);
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'use POST' }, 405);
  let input: Record<string, unknown>;
  try { input = await req.json(); } catch { return json({ error: 'body must be JSON' }, 400); }
  const db = admin();
  const action = input.action;

  try {
    if (action === 'register') {
      const u = cleanUsername(input.username);
      if (!u) return json({ error: 'username looks wrong' }, 400);
      const { count } = await db.from('ce_devices').select('id', { count: 'exact', head: true });
      if ((count ?? 0) >= MAX_DEVICES) return json({ error: 'test is full' }, 503);
      const player = await chesscomPlayer(u);
      if (!player.found) return json({ error: 'not found on Chess.com', code: 'username_not_found' }, 404);
      const secret = randomSecret();
      const { data, error } = await db.from('ce_devices').insert({
        secret_hash: await sha256(secret), username: u,
        apns_token: cleanToken(input.apnsToken), apns_env: cleanEnv(input.apnsEnv),
        prefs: cleanPrefs(input.prefs),
      }).select('id').single();
      if (error) throw error;
      await dropTwins(db, data.id, cleanToken(input.apnsToken));
      return json({ deviceId: data.id, secret, username: player.username });
    }

    if (action === 'book') {
      const dev = await deviceFor(db, req);
      if (!dev) return json({ error: 'unknown device' }, 401);
      const asked = Array.isArray(input.positions) ? [...new Set(input.positions.filter((p) => typeof p === 'string' && validEpd(p as string)))] as string[] : [];
      if (!asked.length) return json({ error: 'positions must be a list of FEN positions (first four fields)' }, 400);
      if (asked.length > BOOK_MAX_ASK) return json({ error: `at most ${BOOK_MAX_ASK} positions per call` }, 400);
      const { data: hit } = await db.from('ce_book_cache').select('epd, masters').in('epd', asked);
      const out: Record<string, unknown> = {};
      for (const r of hit ?? []) out[r.epd] = { masters: r.masters };
      const missing = asked.filter((e) => !(e in out));
      const pending: string[] = [];
      let wait = 0, tried = 0;
      for (const epd of missing) {
        if (wait || tried >= BOOK_MAX_FETCH) { pending.push(epd); continue; }
        tried++;
        try {
          const masters = await fetchMasters(epd);
          await db.from('ce_book_cache').upsert({ epd, masters, fetched_at: new Date().toISOString() });
          out[epd] = { masters };
        } catch (e) {   // the app asks again later
          pending.push(epd);
          if (e instanceof RateLimited) wait = e.seconds;   // stop asking: Lichess wants a pause
          console.warn('book', String(e));
        }
      }
      return json({ positions: out, pending, ...(wait ? { wait } : {}) });
    }

    if (action === 'content') {
      const key = typeof input.key === 'string' ? input.key : '';
      const { data } = await db.from('ce_content').select('key, version, body').eq('key', key).maybeSingle();
      return data ? json(data) : json({ error: 'no such content' }, 404);
    }

    const dev = await deviceFor(db, req);
    if (!dev) return json({ error: 'unknown device' }, 401);

    if (action === 'status') {
      return json({ username: dev.username, usernameMissing: dev.username_missing, prefs: cleanPrefs(dev.prefs), lastCheckedAt: dev.last_checked_at });
    }

    if (action === 'update') {
      const patch: Record<string, unknown> = { updated_at: new Date().toISOString() };
      let username = dev.username;
      if (input.username !== undefined) {
        const u = cleanUsername(input.username);
        if (!u) return json({ error: 'username looks wrong' }, 400);
        if (u !== dev.username || dev.username_missing) {
          const player = await chesscomPlayer(u);
          if (!player.found) return json({ error: 'not found on Chess.com', code: 'username_not_found' }, 404);
          Object.assign(patch, { username: u, username_missing: false, last_game_end: null, archive_etag: null, archive_month: null, bests: {} });
          username = u;
        }
      }
      if (input.apnsToken !== undefined) patch.apns_token = input.apnsToken === null ? null : cleanToken(input.apnsToken);
      if (input.apnsEnv !== undefined) patch.apns_env = cleanEnv(input.apnsEnv);
      if (input.prefs !== undefined) patch.prefs = cleanPrefs(input.prefs, cleanPrefs(dev.prefs));
      const { error } = await db.from('ce_devices').update(patch).eq('id', dev.id);
      if (error) throw error;
      await dropTwins(db, dev.id, patch.apns_token);
      return json({ ok: true, username });
    }

    if (action === 'delete') {
      const { error } = await db.from('ce_devices').delete().eq('id', dev.id);
      if (error) throw error;
      return json({ ok: true });
    }

    return json({ error: 'unknown action' }, 400);
  } catch (e) {
    console.error('check-engine', action, e);
    return json({ error: 'server error' }, 500);
  }
});
