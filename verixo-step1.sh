#!/usr/bin/env bash
# Verixo Dev AI, step 1: accounts, saved projects, files, versions, live preview.
#   bash verixo-step1.sh         install (backs up first, undoes itself on failure)
#   bash verixo-step1.sh key     set a new OpenAI key (hidden while you paste)
#   bash verixo-step1.sh email   connect email (Resend)
#   bash verixo-step1.sh stripe  connect payments (Stripe); use a test key first
#   bash verixo-step1.sh model NAME   choose the AI model, for example gpt-6-luna or gpt-6.2-sol
#   bash verixo-step1.sh undo    go back to how things were before the install
set -Eeuo pipefail
REPO="$HOME/Verixo-dev"; BACK="$HOME/verixo-backend"; WEB="${VERIXO_WEB:-/var/www/verixo/dist}"; SAFE="$HOME/verixo-backups"; CADDY="${VERIXO_CADDYFILE:-/etc/caddy/Caddyfile}"; DOMAIN="${VERIXO_DOMAIN:-verixo.dev}"
say() { printf '\n>> %s\n' "$*"; }
die() { printf '\nSTOPPED: %s\n' "$*" >&2; exit 1; }

find_service() {
  PID=$(ss -tlnpH 'sport = :3000' | grep -oE 'pid=[0-9]+' | head -1 | cut -d= -f2 || true)
  [ -n "$PID" ] || die "Nothing is running on port 3000. Send Claude a screenshot."
  KIND=""; NAME=""
  if command -v pm2 >/dev/null; then
    NAME=$(pm2 jlist 2>/dev/null | node -e '
      let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const p=JSON.parse(s.slice(s.indexOf("[{"))).find(p=>p.pid==process.argv[1]&&p.pm2_env.pm_exec_path==process.argv[2]);if(p)console.log(p.pm_id)})' "$PID" "$BACK/server.js" 2>/dev/null || true)
    [ -z "$NAME" ] || KIND=pm2
  fi
  if [ -z "$KIND" ]; then
    NAME=$(grep -oE '[^/]+\.service' "/proc/$PID/cgroup" | tail -1 || true)
    if [ -n "$NAME" ] && [[ "$NAME" != pm2-* ]] && systemctl cat "$NAME" 2>/dev/null | grep -q 'verixo-backend'; then KIND=systemd; fi
  fi
  [ -n "$KIND" ] || die "I could not tell how the backend is started, so nothing was changed. Send Claude a screenshot of:  ps -fp $PID; pm2 ls"
}
restart() { if [ "$KIND" = pm2 ]; then pm2 restart "$NAME" >/dev/null; else systemctl restart "$NAME"; fi; }
healthy() { for _ in $(seq 20); do sleep 1; curl -fsS -m 3 http://127.0.0.1:3000/api/health 2>/dev/null | grep -q "${1:-\"ok\":true}" && return 0; done; return 1; }
restore() {
  cp -a "$1/server.js" "$BACK/server.js"; [ ! -f "$1/engine.mjs" ] || cp -a "$1/engine.mjs" "$BACK/engine.mjs"
  rm -rf "$REPO/src"; cp -a "$1/src" "$REPO/src"
  rm -rf "$WEB"; cp -a "$1/dist" "$WEB"
  if [ -f "$1/Caddyfile" ] && ! cmp -s "$1/Caddyfile" "$CADDY"; then cp "$1/Caddyfile" "$CADDY"; systemctl reload caddy; fi
  restart
}
set_env() { # name value
  touch "$BACK/.env"; chmod 600 "$BACK/.env"
  local rest; rest=$(grep -vE "^[[:space:]]*(export[[:space:]]+)?$1[[:space:]]*=" "$BACK/.env" || true)
  printf '%s\n%s=%s\n' "$rest" "$1" "$2" | sed '/^$/d' > "$BACK/.env.new"
  chmod 600 "$BACK/.env.new"; mv "$BACK/.env.new" "$BACK/.env"
}

[ -f "$BACK/server.js" ] && [ -d "$REPO/src" ] && [ -d "$WEB" ] && [ -f "$CADDY" ] || die "The Verixo folders were not found where I expected."

case "${1:-install}" in
key)
  find_service
  read -rsp "Paste your NEW OpenAI key, then press Enter (it stays hidden): " KEY; echo
  KEY=$(printf %s "$KEY" | tr -d '[:space:]')
  [[ "$KEY" =~ ^sk-[A-Za-z0-9_-]{20,}$ ]] || die "That does not look like an OpenAI key. Nothing was changed."
  set_env OPENAI_API_KEY "$KEY"; restart
  healthy || die "The key was saved but the backend did not restart. Send Claude a screenshot."
  say "New key saved."; exit 0 ;;
email)
  find_service
  read -rsp "Paste your Resend API key, then press Enter (it stays hidden): " KEY; echo
  KEY=$(printf %s "$KEY" | tr -d '[:space:]')
  [[ "$KEY" =~ ^re_[A-Za-z0-9_-]{15,}$ ]] || die "That does not look like a Resend key (it starts with re_). Nothing was changed."
  set_env RESEND_API_KEY "$KEY"; restart
  healthy '"email":true' || die "The key was saved but the backend did not restart. Send Claude a screenshot."
  say "Email is connected. In Verixo, tap your name, then 'Send me a test email'."; exit 0 ;;
stripe)
  find_service
  read -rsp "Paste your Stripe SECRET key, then press Enter (it stays hidden): " KEY; echo
  KEY=$(printf %s "$KEY" | tr -d '[:space:]')
  [[ "$KEY" =~ ^(sk|rk)_(test|live)_[A-Za-z0-9]{16,}$ ]] || die "That does not look like a Stripe secret key (it starts with sk_test_ or sk_live_). Nothing was changed."
  if [[ "$KEY" == *_live_* ]]; then read -rp "This is a LIVE key, so customers will pay real money. Type LIVE to continue: " SURE; [ "$SURE" = LIVE ] || die "Nothing was changed."; fi
  say "Setting up your £${VERIXO_PRO_PRICE:-19} a month plan in Stripe"
  OUT=$(STRIPE_KEY="$KEY" SITE="https://$DOMAIN" AMOUNT="${VERIXO_PRO_PRICE:-19}" node --input-type=commonjs - <<'NODE'
const base = process.env.STRIPE_BASE_URL || 'https://api.stripe.com', { STRIPE_KEY, SITE, AMOUNT } = process.env;
async function call(method, path, params) {
  const r = await fetch(base + '/v1/' + path, { method, headers: { Authorization: 'Bearer ' + STRIPE_KEY, 'Stripe-Version': '2024-06-20', 'Content-Type': 'application/x-www-form-urlencoded' }, body: params ? new URLSearchParams(params).toString() : undefined });
  const d = await r.json();
  if (!r.ok) throw new Error((d.error && d.error.message || 'Stripe error ' + r.status).replace(/(sk|rk)_\w+/g, 'key'));
  return d;
}
(async () => {
  const cents = Math.round(Number(AMOUNT) * 100), hook = SITE + '/api/stripe';
  let price = (await call('GET', 'prices?active=true&limit=1&lookup_keys[]=verixo_pro_monthly')).data[0];
  if (!price || price.unit_amount !== cents || price.currency !== 'gbp') {
    price = await call('POST', 'prices', { currency: 'gbp', unit_amount: String(cents), 'recurring[interval]': 'month', lookup_key: 'verixo_pro_monthly', transfer_lookup_key: 'true', ...(price ? { product: price.product } : { 'product_data[name]': 'Verixo Pro' }) });
  }
  const portal = await call('POST', 'billing_portal/configurations', { 'business_profile[headline]': 'Manage your Verixo subscription', 'features[invoice_history][enabled]': 'true', 'features[payment_method_update][enabled]': 'true', 'features[subscription_cancel][enabled]': 'true', 'features[subscription_cancel][mode]': 'at_period_end' });
  const old = (await call('GET', 'webhook_endpoints?limit=100')).data.filter((w) => w.url === hook);
  const events = ['checkout.session.completed', 'customer.subscription.created', 'customer.subscription.updated', 'customer.subscription.deleted'];
  const made = await call('POST', 'webhook_endpoints', { url: hook, api_version: '2024-06-20', ...Object.fromEntries(events.map((e, i) => [`enabled_events[${i}]`, e])) });
  for (const w of old) await call('DELETE', 'webhook_endpoints/' + w.id);
  console.log(price.id + ' ' + portal.id + ' ' + made.secret);
})().catch((e) => { console.error('Stripe said: ' + e.message); process.exit(1); });
NODE
  ) || die "Stripe did not accept the setup, so Verixo was not changed."
  read -r PRICE_ID PORTAL_ID HOOK_SECRET <<< "$OUT"
  [ -n "$HOOK_SECRET" ] || die "Stripe did not return everything needed. Nothing was changed in Verixo."
  set_env STRIPE_SECRET_KEY "$KEY"; set_env STRIPE_PRICE_ID "$PRICE_ID"; set_env STRIPE_PORTAL_ID "$PORTAL_ID"; set_env STRIPE_WEBHOOK_SECRET "$HOOK_SECRET"
  restart
  healthy '"payments":true' || die "The settings were saved but the backend did not restart. Send Claude a screenshot."
  if [[ "$KEY" == *_test_* ]]; then say "Payments are connected in TEST mode. In Verixo, tap your name, then 'Try the test checkout'."; else say "Payments are LIVE."; fi
  exit 0 ;;
model)
  [[ "${2:-}" =~ ^[A-Za-z0-9._:-]{3,60}$ ]] || die "Give a model name, for example:  bash verixo-step1.sh model gpt-6.2-sol"
  find_service; set_env VERIXO_MODEL "$2"; restart
  healthy || die "The backend did not restart. Send Claude a screenshot."
  say "Verixo now uses $2."; exit 0 ;;
undo)
  LAST=$(cat "$SAFE/latest" 2>/dev/null) || die "There is no backup to go back to."
  find_service; restore "$LAST"; say "Verixo is back to how it was. Accounts and projects are kept in ~/verixo-data."; exit 0 ;;
install) ;;
*) die "Unknown option: $1" ;;
esac

say "Checking the server"
find_service
echo "Node $(node -v), backend runs under $KIND"
if ! node -e "require('node:sqlite')" 2>/dev/null && ! (cd "$BACK" && node -e "require('better-sqlite3')" 2>/dev/null); then
  say "Adding database support"; (cd "$BACK" && npm install better-sqlite3 --no-audit --no-fund)
  (cd "$BACK" && node -e "require('better-sqlite3')") || die "The database add-on did not install. Nothing was changed."
fi

say "Backing up"
B="$SAFE/$(date +%Y%m%d-%H%M%S)"; mkdir -p "$B"; chmod 700 "$SAFE"
cp -a "$BACK/server.js" "$B/server.js"; [ ! -f "$BACK/engine.mjs" ] || cp -a "$BACK/engine.mjs" "$B/engine.mjs"; cp -a "$REPO/src" "$B/src"; cp -a "$WEB" "$B/dist"; cp "$CADDY" "$B/Caddyfile"
CHANGED=0
failed() { trap - ERR; [ "$CHANGED" = 1 ] && { say "Something failed. Putting everything back."; restore "$B"; }; die "The install did not finish. Your old version is still in place. Send Claude a screenshot."; }
trap failed ERR
CHANGED=1

say "Building the new screens"
mkdir -p "$REPO/server"
cat > "$REPO/server/index.js" <<'VERIXO_FILE'
'use strict';
// Verixo Dev AI backend: accounts, projects, files, versions and AI builds.
// Uses only Node's built-in modules (better-sqlite3 is a fallback for older Node).
const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const vm = require('vm');
const { checkManifest, handle: handleApp, AppError, SDK } = require('./engine.mjs');
const { AsyncLocalStorage } = require('async_hooks');

// ---------- settings ----------
function loadEnv(file) {
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch { return; }
  for (const line of text.split(/\r?\n/)) {
    const m = line.match(/^\s*(?:export\s+)?([A-Za-z_]\w*)\s*=\s*(.*?)\s*$/);
    if (m) process.env[m[1]] = m[2].replace(/^(['"])(.*)\1$/, '$2');
  }
}
if (process.cwd() !== __dirname) loadEnv(path.join(process.cwd(), '.env'));
loadEnv(path.join(__dirname, '.env'));

const num = (v, d) => (Number(v) > 0 ? Number(v) : d);
const PORT = num(process.env.PORT, 3000);
const VERSION = '1.11';
const DATA = process.env.VERIXO_DATA || path.join(os.homedir(), 'verixo-data');
const MODEL = process.env.VERIXO_MODEL || 'gpt-6-luna';
const AI_URL = (process.env.OPENAI_BASE_URL || 'https://api.openai.com/v1').replace(/\/$/, '');
// AI builds each account may use in a calendar month.
const LIMITS = { free: num(process.env.VERIXO_FREE_MONTHLY, 5), pro: num(process.env.VERIXO_PRO_MONTHLY, 60), owner: num(process.env.VERIXO_OWNER_MONTHLY, 300) };
const SITE_LIMITS = { free: 1, pro: 10, owner: 1000 };
const PRICE = num(process.env.VERIXO_PRO_PRICE, 19);
const TOTAL_LIMIT = num(process.env.VERIXO_TOTAL_DAILY, 200);
const SECURE = process.env.VERIXO_INSECURE_COOKIE !== '1';
const DOMAIN = (process.env.VERIXO_DOMAIN || 'verixo.dev').toLowerCase();
const COOKIE = SECURE ? '__Host-vx' : 'vx'; // the __Host- prefix stops published sites from setting it
const SESSION_MS = 30 * 864e5;
const MAX_FILES = 200, MAX_FILE = 400000, MAX_PROJECT = 3000000, CONTEXT = 300000, KEEP_VERSIONS = 30;

// ---------- database ----------
fs.mkdirSync(DATA, { recursive: true, mode: 0o700 });
const dbFile = path.join(DATA, 'verixo.db');
let db;
try { const { DatabaseSync } = require('node:sqlite'); db = new DatabaseSync(dbFile); }
catch { db = new (require('better-sqlite3'))(dbFile); }
fs.chmodSync(dbFile, 0o600);
db.exec(`
PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;
CREATE TABLE IF NOT EXISTS users(id INTEGER PRIMARY KEY, email TEXT UNIQUE NOT NULL, name TEXT NOT NULL, pass TEXT NOT NULL, created INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS sessions(token TEXT PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE, expires INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS projects(id TEXT PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE, name TEXT NOT NULL, created INTEGER NOT NULL, updated INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS files(project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE, path TEXT NOT NULL, content TEXT NOT NULL, PRIMARY KEY(project_id, path));
CREATE TABLE IF NOT EXISTS messages(id INTEGER PRIMARY KEY, project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE, role TEXT NOT NULL, content TEXT NOT NULL, created INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS versions(id INTEGER PRIMARY KEY, project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE, label TEXT NOT NULL, files TEXT NOT NULL, created INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS usage(day TEXT NOT NULL, user_id INTEGER NOT NULL, n INTEGER NOT NULL, PRIMARY KEY(day, user_id));
CREATE TABLE IF NOT EXISTS sites(project_id TEXT PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE, slug TEXT UNIQUE NOT NULL, files TEXT NOT NULL, published INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS enquiries(id INTEGER PRIMARY KEY, project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE, fields TEXT NOT NULL, page TEXT NOT NULL, created INTEGER NOT NULL, seen INTEGER NOT NULL DEFAULT 0);
CREATE INDEX IF NOT EXISTS enquiries_project ON enquiries(project_id, created);
`);
db.exec(`
CREATE TABLE IF NOT EXISTS resets(token TEXT PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE, expires INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS plans(project_id TEXT PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE, goal TEXT NOT NULL, summary TEXT NOT NULL, tasks TEXT NOT NULL, note TEXT NOT NULL DEFAULT '', created INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS ai_calls(id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL, created INTEGER NOT NULL, model TEXT NOT NULL, input INTEGER NOT NULL, output INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS mail_log(id INTEGER PRIMARY KEY, project_id TEXT, created INTEGER NOT NULL);
`);
db.exec(`
CREATE TABLE IF NOT EXISTS app_users(id TEXT PRIMARY KEY, project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE, email TEXT NOT NULL, name TEXT NOT NULL, pass TEXT NOT NULL, role TEXT NOT NULL, created INTEGER NOT NULL, UNIQUE(project_id, email));
CREATE TABLE IF NOT EXISTS app_sessions(token TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES app_users(id) ON DELETE CASCADE, expires INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS app_resets(token TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES app_users(id) ON DELETE CASCADE, expires INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS app_records(id TEXT PRIMARY KEY, project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE, collection TEXT NOT NULL, owner TEXT, data TEXT NOT NULL, created INTEGER NOT NULL, updated INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS app_records_list ON app_records(project_id, collection, created);
CREATE INDEX IF NOT EXISTS app_sessions_user ON app_sessions(user_id);
`);
db.exec(`
CREATE TABLE IF NOT EXISTS app_log(id INTEGER PRIMARY KEY AUTOINCREMENT, project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE, at INTEGER NOT NULL, actor TEXT, role TEXT, action TEXT NOT NULL, area TEXT NOT NULL, target TEXT, detail TEXT NOT NULL, hash TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS app_log_project ON app_log(project_id, id);
CREATE TRIGGER IF NOT EXISTS app_log_fixed BEFORE UPDATE ON app_log BEGIN SELECT RAISE(ABORT, 'The activity log cannot be changed'); END;
CREATE TABLE IF NOT EXISTS app_files(id TEXT PRIMARY KEY, project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE, owner TEXT, record TEXT, name TEXT NOT NULL, type TEXT NOT NULL, size INTEGER NOT NULL, created INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS app_files_project ON app_files(project_id, owner);
CREATE TABLE IF NOT EXISTS app_twostep(user_id TEXT PRIMARY KEY REFERENCES app_users(id) ON DELETE CASCADE, secret TEXT NOT NULL, active INTEGER NOT NULL, last_step INTEGER NOT NULL, recovery TEXT NOT NULL);
`);
const hasColumn = (table, name) => db.prepare(`PRAGMA table_info(${table})`).all().some((c) => c.name === name);
if (!hasColumn('users', 'stripe_customer')) db.exec('ALTER TABLE users ADD COLUMN stripe_customer TEXT');
if (!hasColumn('users', 'sub_status')) db.exec("ALTER TABLE users ADD COLUMN sub_status TEXT NOT NULL DEFAULT ''");
if (!hasColumn('users', 'sub_until')) db.exec('ALTER TABLE users ADD COLUMN sub_until INTEGER NOT NULL DEFAULT 0');
if (!hasColumn('users', 'sub_ending')) db.exec('ALTER TABLE users ADD COLUMN sub_ending INTEGER NOT NULL DEFAULT 0');
if (!db.prepare('PRAGMA table_info(projects)').all().some((c) => c.name === 'auto')) db.exec('ALTER TABLE projects ADD COLUMN auto INTEGER NOT NULL DEFAULT 0');
const get = (q, ...a) => db.prepare(q).get(...a);
const all = (q, ...a) => db.prepare(q).all(...a);
const run = (q, ...a) => db.prepare(q).run(...a);
function tx(fn) {
  db.exec('BEGIN IMMEDIATE');
  try { const r = fn(); db.exec('COMMIT'); return r; } catch (e) { db.exec('ROLLBACK'); throw e; }
}

// ---------- helpers ----------
class Fail extends Error { constructor(status, msg) { super(msg); this.status = status; } }
const sha = (s) => crypto.createHash('sha256').update(String(s)).digest('hex');
const same = (a, b) => crypto.timingSafeEqual(Buffer.from(sha(a)), Buffer.from(sha(b)));
const scrypt = (pw, salt) => new Promise((ok, no) => crypto.scrypt(pw, salt, 64, (e, k) => (e ? no(e) : ok(k))));
async function hashPass(pw) { const salt = crypto.randomBytes(16); return salt.toString('hex') + ':' + (await scrypt(pw, salt)).toString('hex'); }
async function checkPass(pw, stored) {
  const [salt, key] = stored.split(':');
  return crypto.timingSafeEqual(await scrypt(pw, Buffer.from(salt, 'hex')), Buffer.from(key, 'hex'));
}
const DUMMY = hashPass('not-a-real-password');

const ipOf = (req) => String(req.headers['x-forwarded-for'] || req.socket.remoteAddress).split(',').pop().trim();
const attempts = new Map();
setInterval(() => attempts.clear(), 15 * 60000).unref();
function throttle(req) {
  const ip = ipOf(req);
  const n = (attempts.get(ip) || 0) + 1;
  attempts.set(ip, n);
  if (n > 20) throw new Fail(429, 'Too many attempts. Please wait 15 minutes.');
}

function readBody(req) {
  return new Promise((ok, no) => {
    const parts = []; let size = 0;
    req.on('data', (c) => { size += c.length; if (size <= 2e6) parts.push(c); });
    req.on('error', no);
    req.on('end', () => {
      if (size > 2e6) return no(new Fail(413, 'That request is too large.'));
      if (!size) return ok({});
      req.raw = Buffer.concat(parts);
      try {
        const v = JSON.parse(Buffer.concat(parts).toString('utf8'));
        if (!v || typeof v !== 'object') throw 0;
        ok(v);
      } catch { no(new Fail(400, 'Invalid request.')); }
    });
  });
}
const text = (v, max, what) => {
  if (typeof v !== 'string' || !v.trim()) throw new Fail(400, `${what} is required.`);
  if (v.trim().length > max) throw new Fail(400, `${what} is too long.`);
  return v.trim();
};
function cleanPath(p) {
  if (typeof p !== 'string') throw new Fail(400, 'Invalid file name.');
  p = p.trim().replace(/^(\.?\/)+/, '');
  if (!p || p.length > 200 || !/^[\w .@()\[\]\-/]+$/.test(p) || p.endsWith('/') ||
      p.split('/').some((s) => !s.trim() || s === '.' || s === '..')) throw new Fail(400, 'Invalid file name: ' + p.slice(0, 60));
  return p;
}
const cookieToken = (req) => (new RegExp(`(?:^|;\\s*)${COOKIE}=([a-f0-9]{64})`).exec(req.headers.cookie || '') || [])[1];
const setCookie = (res, v, age) => res.setHeader('Set-Cookie', `${COOKIE}=${v}; Path=/; HttpOnly; SameSite=Lax; Max-Age=${age}${SECURE ? '; Secure' : ''}`);
function startSession(res, userId) {
  run('DELETE FROM sessions WHERE expires < ?', Date.now());
  const t = crypto.randomBytes(32).toString('hex');
  run('INSERT INTO sessions VALUES(?,?,?)', sha(t), userId, Date.now() + SESSION_MS);
  setCookie(res, t, SESSION_MS / 1000);
}
function currentUser(req) {
  const t = cookieToken(req);
  const u = t && get('SELECT u.id, u.email, u.name FROM sessions s JOIN users u ON u.id = s.user_id WHERE s.token = ? AND s.expires > ?', sha(t), Date.now());
  if (!u) throw new Fail(401, 'Please sign in.');
  return u;
}
const today = () => new Date().toISOString().slice(0, 10);
const month = () => today().slice(0, 7);
const usedBy = (id) => get('SELECT COALESCE(SUM(n), 0) n FROM usage WHERE user_id = ? AND day LIKE ?', id, month() + '-%').n;
const isOwner = (id) => get('SELECT MIN(id) id FROM users').id === id;
const PAID = new Set(['active', 'trialing', 'past_due']);
const planOf = (id) => (isOwner(id) ? 'owner' : PAID.has((get('SELECT sub_status FROM users WHERE id = ?', id) || {}).sub_status) ? 'pro' : 'free');
function profile(u) {
  const row = get('SELECT * FROM users WHERE id = ?', u.id), plan = planOf(u.id), b = billing();
  const me = { name: row.name, email: row.email, plan, used: usedBy(u.id), limit: LIMITS[plan], email_ready: mailReady(),
    billing: { ready: b.ready, test: b.test, price: PRICE, builds: LIMITS.pro, sites: SITE_LIMITS.pro, status: row.sub_status, until: row.sub_until, ending: !!row.sub_ending } };
  if (plan === 'owner') me.costs = costs();
  return me;
}
// List prices in US dollars per million tokens, used only for the owner's estimate.
const RATES = { 'gpt-6.3-astra': [8, 40], 'gpt-6.2-sol': [2, 10], 'gpt-6.1-terra': [1, 5], 'gpt-6-luna': [0.1, 0.5] };
function costs() {
  const start = Date.parse(month() + '-01');
  let usd = 0, unknown = false;
  for (const r of all('SELECT model, SUM(input) i, SUM(output) o FROM ai_calls WHERE created >= ? GROUP BY model', start)) {
    const rate = RATES[r.model];
    if (rate) usd += (r.i * rate[0] + r.o * rate[1]) / 1e6; else unknown = true;
  }
  const since = (get('SELECT MIN(created) t FROM ai_calls') || {}).t || 0;
  const builds = all('SELECT created FROM messages WHERE role = ? AND created >= ?', 'user', Math.max(start, since - 600000)).length;
  return { usd: Math.round(usd * 100) / 100, builds, unknown, since };
}

// ---------- email ----------
const mailReady = () => !!process.env.RESEND_API_KEY;
async function sendMail(to, subject, body, replyTo) {
  if (!mailReady()) throw new Fail(503, 'Email is not set up yet.');
  const r = await fetch((process.env.RESEND_BASE_URL || 'https://api.resend.com') + '/emails', {
    method: 'POST', signal: AbortSignal.timeout(20000),
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + process.env.RESEND_API_KEY },
    body: JSON.stringify({ from: process.env.MAIL_FROM || `Verixo <alerts@${DOMAIN}>`, to: [to], subject: subject.replace(/[\r\n]+/g, ' ').slice(0, 200), text: body, ...(replyTo ? { reply_to: replyTo } : {}) }),
  });
  if (!r.ok) {
    const why = await r.text().catch(() => '');
    console.error('Email error', r.status, why.slice(0, 300));
    throw new Fail(502, /domain is not verified|verify a domain/i.test(why) ? `The email service has not verified ${DOMAIN} yet.` : 'The email could not be sent.');
  }
}
function alertOwner(projectId, slug, fields) {
  if (!mailReady()) return;
  const row = get('SELECT u.email, p.name FROM projects p JOIN users u ON u.id = p.user_id WHERE p.id = ?', projectId);
  // At most 20 alerts a day for each site, so a flood of messages cannot use up the email allowance.
  if (!row || get('SELECT COUNT(*) n FROM mail_log WHERE project_id = ? AND created > ?', projectId, Date.now() - 864e5).n >= 20) return;
  run('INSERT INTO mail_log(project_id, created) VALUES(?,?)', projectId, Date.now());
  const reply = (fields.find(([k, v]) => /e-?mail/i.test(k) && /^[^\s@,;<>]+@[^\s@,;<>]+\.[^\s@,;<>]+$/.test(v)) || [])[1];
  sendMail(row.email, `New enquiry from ${slug}.${DOMAIN}`, `Someone filled in the form on ${siteUrl(slug)}\n\n${fields.map(([k, v]) => `${k.replace(/[_-]+/g, ' ')}: ${v}`).join('\n')}\n\n${reply ? 'Reply to this email to answer them.\n' : ''}See all enquiries: https://${DOMAIN}/#${projectId}\n\nThe details above were typed by a visitor. Be careful with links from people you do not know.`, reply)
    .catch((e) => console.error('Alert failed:', e.message));
}

// ---------- payments ----------
const billing = () => {
  const key = process.env.STRIPE_SECRET_KEY || '';
  return { ready: !!(key && process.env.STRIPE_PRICE_ID && process.env.STRIPE_WEBHOOK_SECRET), test: /_test_/.test(key) };
};
async function stripe(method, path_, params) {
  const r = await fetch((process.env.STRIPE_BASE_URL || 'https://api.stripe.com') + '/v1/' + path_, {
    method, signal: AbortSignal.timeout(20000),
    headers: { Authorization: 'Bearer ' + process.env.STRIPE_SECRET_KEY, 'Stripe-Version': '2024-06-20', 'Content-Type': 'application/x-www-form-urlencoded' },
    body: params ? new URLSearchParams(params).toString() : undefined,
  });
  const data = await r.json().catch(() => ({}));
  if (!r.ok) { console.error('Stripe error', r.status, data.error && data.error.message); const e = new Fail(502, 'The payment service could not complete this. Please try again.'); e.noCustomer = /No such customer/i.test((data.error && data.error.message) || ''); throw e; }
  return data;
}
function verifyStripe(req) {
  const parts = String(req.headers['stripe-signature'] || '').split(',').map((x) => x.split('='));
  const t = (parts.find(([k]) => k === 't') || [])[1];
  if (!t || Math.abs(Date.now() / 1000 - Number(t)) > 300) return false;
  const want = crypto.createHmac('sha256', process.env.STRIPE_WEBHOOK_SECRET || crypto.randomBytes(32)).update(t + '.').update(req.raw || '').digest();
  return parts.some(([k, v]) => { if (k !== 'v1' || !/^[a-f0-9]{64}$/.test(v || '')) return false; return crypto.timingSafeEqual(Buffer.from(v, 'hex'), want); });
}
// Always asks Stripe for the current state, so late or repeated notices cannot set an old one.
async function syncCustomer(customer) {
  const u = get('SELECT id FROM users WHERE stripe_customer = ?', customer);
  if (!u) return;
  const list = (await stripe('GET', `subscriptions?customer=${encodeURIComponent(customer)}&status=all&limit=20`)).data || [];
  const sub = list.find((x) => PAID.has(x.status)) || list[0];
  const until = sub ? sub.current_period_end || (((sub.items || {}).data || [])[0] || {}).current_period_end || 0 : 0;
  run('UPDATE users SET sub_status = ?, sub_until = ?, sub_ending = ? WHERE id = ?', sub ? sub.status : '', until * 1000, sub && sub.cancel_at_period_end ? 1 : 0, u.id);
}

// ---------- projects ----------
function ownProject(user, id) {
  const p = get('SELECT * FROM projects WHERE id = ? AND user_id = ?', id, user.id);
  if (!p) throw new Fail(404, 'Project not found.');
  return p;
}
const filesOf = (id) => all('SELECT path, content FROM files WHERE project_id = ? ORDER BY path', id).map((f) => ({ path: f.path, content: f.content }));
const siteUrl = (slug) => `https://${slug}.${DOMAIN}`;
const PLACEHOLDER = /\[\s*(?:placeholder|your |insert|add )|yourcompany|@example\.|\b0?\d{0,5}\s?0{6}\b/i;
function siteOf(id, files) {
  const s = get('SELECT slug, published, files FROM sites WHERE project_id = ?', id);
  return s ? { slug: s.slug, url: siteUrl(s.slug), published: s.published, changed: s.files !== JSON.stringify(files) } : null;
}
const unread = (id) => get('SELECT COUNT(*) n FROM enquiries WHERE project_id = ? AND seen = 0', id).n;
function planFor(id) {
  const r = get('SELECT * FROM plans WHERE project_id = ?', id);
  return r ? { goal: r.goal, summary: r.summary, note: r.note, tasks: JSON.parse(r.tasks) } : null;
}
const view = (p, files = filesOf(p.id)) => ({
  site: siteOf(p.id, files), app: files.some((f) => f.path === 'verixo.json'), plan: planFor(p.id), domain: DOMAIN, unread: unread(p.id),
  unfinished: files.filter((f) => /\.html?$/i.test(f.path) && PLACEHOLDER.test(f.content.replace(/<(style|script|svg)\b[\s\S]*?<\/\1>/gi, '').replace(/<[^>]+>/g, ' '))).map((f) => f.path),
  id: p.id, name: p.name, updated: p.updated, building: building.has(p.id), progress: progressOf(p.id), files,
  messages: all('SELECT id, role, content, created FROM messages WHERE project_id = ? ORDER BY id DESC LIMIT 100', p.id).reverse(),
  versions: all('SELECT id, label, created FROM versions WHERE project_id = ? ORDER BY id DESC', p.id),
});
const touch = (id) => run('UPDATE projects SET updated = ? WHERE id = ?', Date.now(), id);
const say = (id, role, content) => run('INSERT INTO messages(project_id, role, content, created) VALUES(?,?,?,?)', id, role, content, Date.now());
function saveVersion(id, label) {
  const files = filesOf(id);
  if (!files.length) return;
  run('INSERT INTO versions(project_id, label, files, created) VALUES(?,?,?,?)', id, label.slice(0, 120), JSON.stringify(files), Date.now());
  run('DELETE FROM versions WHERE project_id = ? AND id NOT IN (SELECT id FROM versions WHERE project_id = ? ORDER BY id DESC LIMIT ?)', id, id, KEEP_VERSIONS);
}
function putFile(id, p, content) {
  if (typeof content !== 'string') throw new Fail(400, 'Invalid file content.');
  if (content.length > MAX_FILE) throw new Fail(413, `${p} is too large.`);
  run('INSERT INTO files VALUES(?,?,?) ON CONFLICT(project_id, path) DO UPDATE SET content = excluded.content', id, p, content);
}
function checkSize(id) {
  const t = get('SELECT COUNT(*) n, COALESCE(SUM(LENGTH(content)), 0) size FROM files WHERE project_id = ?', id);
  if (t.n > MAX_FILES || t.size > MAX_PROJECT) throw new Fail(413, 'This project has reached its size limit.');
}

// ---------- AI ----------
const SYSTEM = `You are Verixo Dev AI, an expert software builder working on one project made of many files.
Reply with a single JSON object: {"message": string, "files": [{"path": string, "content": string}], "edits": [{"path": string, "find": string, "replace": string}], "delete": [string], "title": string, "next": [{"path": string, "brief": string}]}
Rules:
- "files" holds new files, and files you rewrite, each with its COMPLETE new content. Never abbreviate or leave placeholders.
- "edits" changes part of an existing file. Prefer it for every file longer than about 150 lines, so nothing else in that file is lost. "find" is text copied exactly from the current file, with enough lines around it to occur only once. "replace" is what goes in its place. Use several edits for several places. Never list the same file in both "files" and "edits". Leave "edits" empty when not needed.
- The files you are shown are the real and complete state of the project. There is no other copy, build or snapshot, and nobody else is editing it. If something that should exist is not there, it was never built: build it now. Never reply that work is done, or cannot be checked, instead of doing it. Never write reports, checklists or notes as files unless asked.
- Projects can be real applications with sign-in, roles and a shared database: see "App backend" below. Use it whenever people need accounts, or data must be saved, shared between people or managed. Do not fake these with sample data or localStorage unless asked for a demo.
- Leave unrelated files alone. Use "delete" only when asked to or when a file is replaced.
- Unless asked for something else, build websites and browser apps in plain HTML, CSS and JavaScript with index.html as the entry point, relative links, and separate files for css and js.
- Every page must look professionally designed, never like unstyled HTML. Put the design in one shared stylesheet that you create and that every page links to: a deliberate colour palette and type scale, a header with real navigation, a strong opening section, well-spaced sections and cards, styled buttons and forms, hover and focus states, and a footer.
- Design for phones first, then wider screens. Navigation, forms and text must work at 360px wide without sideways scrolling.
- Write full, specific copy for each page. Mark facts you do not know, such as a phone number, clearly as placeholders. Do not invent customer reviews, statistics or certifications.
- For contact, enquiry, quote or booking forms, use <form data-verixo-form> with a label and a name attribute on every field, a submit button, and no action, method or script of your own. Verixo sends each message to the site owner's inbox once the site is published, so include such a form on contact pages and never say that a page cannot accept enquiries. Do not ask for passwords or payment card details.
- "title" is a short name for the project, 2 to 4 words, such as "Rosewood Bakery".
- Only link to files that exist or that you create in this reply. Do not link to image files; use CSS, inline SVG or gradients.
- "message" is a short plain-language summary of what you did, what does not work yet, and the best next step.
- When several new pages are needed, work in two passes so the person sees something quickly. In "files", return only the shared stylesheet, any shared script, and the home page, all finished. List each remaining new page in "next" (at most 8) with a specific brief of its sections and content. Those pages are written straight afterwards using your home page and stylesheet as the pattern, so make the stylesheet cover what they need, such as forms, card grids and page headings. Link to them already, and write "message" as if they are finished.
- Leave "next" empty for small changes, single pages and questions.
- If the request needs more than that, build the first complete, working part and list the remaining parts in "message".
- If the request is only a question, answer in "message" and leave "files" empty.

App backend
Verixo runs the backend for you. You describe it in verixo.json and call it from the browser. There is no server code to write and no key to add.
verixo.json example:
{"roles":["family","carer","admin"],"managers":["admin"],"signup":{"roles":["family","carer"]},"directory":{"read":["admin"],"emails":["admin"]},
 "collections":{"bookings":{"fields":{"date":{"type":"date","required":true},"carer":{"type":"user"},"notes":{"type":"longtext"},"status":{"type":"choice","options":["requested","confirmed","declined"],"default":"requested","write":["field:carer","admin"]},"internalNote":{"type":"longtext","read":["admin"],"write":["admin"]}},
  "read":["owner","field:carer","admin"],"create":["family"],"update":["owner","field:carer","admin"],"delete":["admin"],"unique":[["carer","date"]]}}}
- "signup.roles" are the roles people may choose when they sign up; the first is the default. Never put a manager role there. Use [] when accounts must not be open to everyone. Managers can change people's roles. The site owner makes the first manager in Verixo, under Data.
- If a role needs approval, such as a carer who must be checked first, let people sign up with a role like "applicant" that can do very little, and let a manager change it.
- Field types: text, longtext, number (min, max), boolean, date, datetime, time, email, phone, url, choice (options), list (of text), user (a member id), users (several member ids), ref (with "to": another collection, stores its record id), file (a PDF or photo up to 10 MB; optional "accept": ["pdf","image"]). Options: required, default, label, read, write.
- Rules are lists of who is allowed: a role, "members" (anyone signed in), "owner" (who created the record), "field:NAME" (the member stored in that user or users field), "public" (anyone, only for read and create), "nobody", or "via:REF.owner" and "via:REF.NAME", which follow a ref field to another record as it is right now: its creator, or the member in its user field NAME. Every collection needs read, create, update and delete. Give the least access that works, and never make personal details public. "unique" stops exact duplicates, such as two reports for one booking. For times, use "noOverlap" instead.
- Records that belong to another record, such as messages or reports about a booking, must use "via:" rules, so access always follows the current booking and ends when the carer changes. Never copy the family or carer into them. Example: "messages":{"fields":{"booking":{"type":"ref","to":"bookings","required":true},"text":{"type":"longtext","required":true}},"read":["via:booking.owner","via:booking.carer","admin"],"create":["via:booking.owner","via:booking.carer","admin"],"update":["nobody"],"delete":["admin"]}. A plan or profile that a family shares with its carer works the same way when it has a booking ref.
- "access" on a collection names people through another matching record, and "access:NAME" then works in any rule of that collection. Use it when the record has no ref to follow. Example: a family keeps one care plan, and only the carer on one of that family's accepted bookings may read it: "carePlans":{"fields":{...},"access":{"bookedCarer":{"collection":"bookings","match":{"owner":"owner"},"member":"carer","equals":{"status":["accepted"]},"until":"date"}},"read":["owner","access:bookedCarer","admin"],...}. "match" pairs a field of the other record with a field of this one; "id" and "owner" work on both sides. "member" is the user field, or "owner", that names the person. "equals" lists the values that count, and access ends by itself when they no longer hold. "until" is an optional date field: access ends after the day following it. Keep one shared record like this and never save copies of it, because copies go out of date.
- To limit a record with a booking ref to an accepted booking, so that a carer who declined sees nothing, use "access" with "match":{"id":"booking"} in place of "via:booking.carer".
- "require":{"booking.status":["accepted"]} on a collection lets a record be created only while the record it points to has one of those values. The server enforces all these rules, so no other server-side checks are needed.
- A field's "write" rule covers creating and changing. Add "change" when fewer people may change it later, such as "change":["admin"] on a booking's date.
- "transitions" on a choice field says exactly who may move it from which value to which, and replaces "write". New records start at the default. Example: "status":{"type":"choice","options":["requested","assigned","accepted","declined","cancelled"],"default":"requested","transitions":[{"from":["requested","assigned"],"to":["cancelled"],"by":["owner"]},{"from":["requested","declined"],"to":["assigned"],"by":["admin"]},{"from":["assigned"],"to":["accepted","declined"],"by":["field:carer"]}]}. Everyone in "by" also needs the collection's "update" rule.
- "noOverlap" on a collection refuses a record whose time overlaps another one, even when two people save at the same moment. Example for bookings: "noOverlap":[{"same":["owner"],"date":"date","start":"startTime","end":"endTime","unless":{"status":["cancelled","declined"]},"message":"You already have a booking at that time."},{"same":["carer"],"date":"date","start":"startTime","end":"endTime","unless":{"status":["cancelled","declined"]},"message":"This carer is already booked at that time."}]. "same" lists what must match: "owner" or fields. "start" is a time field (with "date", and optionally "endDate"), a datetime field or a date field. "end" is the same type as "start", or a number field holding the length in hours. An end time earlier than the start means the next day. "unless" lists the values that no longer count. Always use it for bookings, rotas and rooms, as well as a friendly message on screen.
- A transition can have "needs":["carer"]: those fields must be filled in, and a user field must still pass its role and "needs" checks at that moment. Use it when a booking is assigned and when it is accepted.
- "when":{"status":["requested","declined"]} on a field lets it change only while the record has one of those values, for everyone. Use it so that a carer, date or price cannot change after acceptance.
- On date and datetime fields, "min":"today" refuses past dates and "max":"today" refuses future dates. Add "timeZone":"Europe/London" at the top of verixo.json for the place where the app is used.
- On a user field, "role":["carer"] limits who can be chosen, and "needs" demands approved records: "carer":{"type":"user","write":["admin"],"role":["carer"],"needs":{"collection":"carerChecks","member":"carer","equals":{"status":"approved"},"notExpired":"expires","each":{"field":"kind","values":["dbs","rightToWork"]}}}. The server refuses anyone without them and the error names what is missing.
- A file field reads as null or {id,name,size,type,url}. Put <input type="file" accept="application/pdf,image/jpeg,image/png,image/webp"> in a form and pass the chosen File as the field's value to create or update: it is uploaded automatically. Only people who can read the record and field can open the file. Show it with a button that calls verixo.openFile(record.certificate). Uploading needs sign-in. Give certificates and identity documents a strict "read" rule on the field, normally only the person and the staff who check them. Never let the public read them.
- "security":{"twoStep":["admin","coordinator"]} lists the roles that must use two-step sign-in with an authenticator app. Managers must by default. Add every role that sees other people's private details. Verixo shows the code and setup screens itself. Give signed-in members a "Sign-in security" button that calls verixo.security().
- The server writes an activity log by itself: accounts created, sign-ins, role changes, and every record created, changed or deleted and file opened. Nobody can edit it. Never build your own log collection. Managers read it with verixo.activity({limit:50,before:lastId}), which gives {items:[{id,at,name,role,action,area,target,detail}]}.
- Every record also has id, owner, ownerName, created and updated. Never define these. Times are milliseconds.
In every page that uses the backend, load <script src="/_verixo/sdk.js"></script> before your own script. Functions return promises and reject with an Error whose message can be shown to the person:
verixo.signUp({name,email,password,role}), verixo.signIn({email,password}), verixo.signOut(), verixo.me() (null, or {id,name,email,role}), verixo.forgotPassword(email), verixo.members(), verixo.setRole(memberId, role)
verixo.data("bookings").list({where:{status:"requested",date:{gte:"2027-01-01"}},sort:"-date",limit:50,offset:0}) gives {items,total}. Operators: gte, lte, gt, lt, not, in, has, contains. At most 200 items a call; use total for counts.
.get(id), .create({...}), .update(id,{...}), .remove(id)
verixo.go("dashboard.html?id=5") moves to another page and verixo.params().get("id") reads the address. Always use these instead of location.href, location.assign, location.replace and location.search, which do not work in Preview.
- To put data into HTML, always use the tag verixo.html\`<li>\${item.title}</li>\`, which makes values safe, for example list.innerHTML = verixo.html\`\${items.map(i => verixo.html\`<li>\${i.title}</li>\`)}\`. Never put values into innerHTML with an ordinary template.
- Browser storage such as localStorage is not available in Preview. Avoid it, or wrap it in try and catch.
- Build the whole experience: sign up, sign in, sign out, forgotten password, a page for each role, creating, editing and deleting with confirmation, search or filters for long lists, and clear loading, empty and error states. Send people to sign in when verixo.me() is null. Hiding a button is not security, so the rules in verixo.json must enforce every limit.
- Put verixo.json in the first pass with every collection that the remaining pages need. Keep existing fields when changing it, because live records use them.
- The backend cannot yet take card payments, send custom emails, run scheduled jobs or call other services. Say so plainly in "message" if the request needs them. If an app will hold health, child, safeguarding or financial details, say in "message" that it needs a security review and legal advice before real use.`;

const building = new Map();
const progressOf = (id) => { const b = building.get(id); return b ? { stage: b.stage, task: b.task, stopping: !!b.stop, seconds: Math.round((Date.now() - b.started) / 1000), files: [...b.files].map(([path, done]) => ({ path, done })) } : null; };
function takeCredit(userId) {
  const plan = planOf(userId);
  tx(() => {
    const total = get('SELECT COALESCE(SUM(n), 0) t FROM usage WHERE day = ?', today()).t;
    if (usedBy(userId) >= LIMITS[plan]) throw new Fail(429, plan === 'free' ? `You have used your ${LIMITS.free} free builds this month.${billing().ready ? ' Upgrade on your account page to keep building.' : ''}` : 'You have used all your builds for this month.');
    if (total >= TOTAL_LIMIT) throw new Fail(429, 'Verixo is at its limit for today. Please try again tomorrow.');
    run('INSERT INTO usage VALUES(?,?,1) ON CONFLICT(day, user_id) DO UPDATE SET n = n + 1', today(), userId);
  });
  const day = today();
  return () => run('UPDATE usage SET n = MAX(0, n - 1) WHERE day = ? AND user_id = ?', day, userId);
}
const PICK_SCHEMA = { name: 'files', strict: true, schema: { type: 'object', additionalProperties: false, required: ['files'], properties: { files: { type: 'array', items: { type: 'string' } } } } };
const PLAN_SCHEMA = { name: 'plan', strict: true, schema: { type: 'object', additionalProperties: false, required: ['title', 'summary', 'tasks'], properties: {
  title: { type: 'string' }, summary: { type: 'string' },
  tasks: { type: 'array', items: { type: 'object', additionalProperties: false, required: ['title', 'detail'], properties: { title: { type: 'string' }, detail: { type: 'string' } } } },
} } };
const PLANNER = `You are the planner for Verixo Dev AI. Turn a goal into a short ordered list of build tasks for one project.
Verixo builds websites and full web applications from HTML, CSS and JavaScript files with a built-in backend: accounts, sign-in, roles, and a shared database with rules about who can read, create, change and delete each kind of record, private PDF and photo uploads, two-step sign-in for staff, and an activity log that the server writes. It publishes them and delivers contact form messages to the owner. Verixo cannot yet take card payments, send custom emails, run scheduled jobs, call outside services or build native mobile apps.
Rules:
- 2 to 15 tasks. Each is one build that produces something visible and working, in an order where later tasks rely on earlier ones.
- If the project needs accounts or saved data, the first task defines verixo.json with all roles, collections and access rules for the whole project, together with the shared design, navigation, home page, sign up and sign in. Then build one complete workflow per task, such as requesting a booking and seeing your own bookings, or the manager's dashboard. In each "detail", name the role, the collections and the rules that matter.
- Otherwise the first task builds the shared design, navigation and home page. Later tasks add or extend pages and features. Do not add tasks that only check, test, review or document: Verixo checks every task itself.
- "title" is under 8 words. "detail" is 2 to 5 plain sentences saying exactly what to build, with the content, behaviour and edge cases that matter.
- If files already exist, plan only the work that remains.
- "summary" is 1 to 3 plain sentences saying what the finished project will be. If the goal needs something Verixo cannot build yet, say clearly which parts are left out or simulated, and plan the useful parts it can build.
- The top-level "title" is a short project name of 2 to 4 words.`;

const SCHEMA = { name: 'build', strict: true, schema: { type: 'object', additionalProperties: false, required: ['message', 'files', 'edits', 'delete', 'title', 'next'], properties: {
  edits: { type: 'array', items: { type: 'object', additionalProperties: false, required: ['path', 'find', 'replace'], properties: { path: { type: 'string' }, find: { type: 'string' }, replace: { type: 'string' } } } },
  title: { type: 'string' },
  next: { type: 'array', items: { type: 'object', additionalProperties: false, required: ['path', 'brief'], properties: { path: { type: 'string' }, brief: { type: 'string' } } } },
  message: { type: 'string' }, delete: { type: 'array', items: { type: 'string' } },
  files: { type: 'array', items: { type: 'object', additionalProperties: false, required: ['path', 'content'], properties: { path: { type: 'string' }, content: { type: 'string' } } } },
} } };
const EFFORT = process.env.VERIXO_EFFORT || 'low';
let sendEffort = !/^gpt-4/.test(MODEL);
const who = new AsyncLocalStorage();
const harder = new AsyncLocalStorage();
async function openStream(messages, schema) {
  const payload = { model: MODEL, stream: true, stream_options: { include_usage: true }, response_format: { type: 'json_schema', json_schema: schema }, messages };
  if (!/^gpt-4/.test(MODEL)) payload.max_completion_tokens = 60000;
  if (sendEffort) payload.reasoning_effort = harder.getStore() || EFFORT;
  const r = await fetch(AI_URL + '/chat/completions', {
    method: 'POST', signal: AbortSignal.timeout(600000),
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + process.env.OPENAI_API_KEY },
    body: JSON.stringify(payload),
  });
  if (r.ok) return r;
  const detail = await r.text().catch(() => '');
  if (r.status === 400 && sendEffort && /reasoning/i.test(detail)) { sendEffort = false; return openStream(messages, schema); }
  console.error('AI error', r.status, detail.slice(0, 300).replace(/sk-[\w*-]+/g, 'sk-***'));
  const e = new Fail(502, r.status === 401 ? 'The AI key was rejected. The site owner needs to update it.'
    : r.status === 429 ? 'The AI account is out of credit or too busy. Please try again later.'
    : r.status === 404 || r.status === 403 ? `This AI account cannot use the model ${MODEL}.` : 'The AI could not complete this request.');
  e.refund = true;
  throw e;
}
async function askJson(messages, schema, onFile = () => {}) {
  let raw = '', finish = '', from = 0;
  try {
    const r = await openStream(messages, schema), read = new TextDecoder();
    let rest = '';
    const line = (l) => {
      if (!l.startsWith('data:')) return;
      const data = l.slice(5).trim();
      if (!data || data === '[DONE]') return;
      const part = JSON.parse(data);
      if (part.error) throw new Error(part.error.message || 'stream error');
      if (part.usage) run('INSERT INTO ai_calls(user_id, created, model, input, output) VALUES(?,?,?,?,?)', who.getStore() || 0, Date.now(), MODEL, Number(part.usage.prompt_tokens) || 0, Number(part.usage.completion_tokens) || 0);
      const c = (part.choices || [])[0];
      if (!c) return;
      if (c.finish_reason) finish = c.finish_reason;
      if (c.delta && c.delta.content) {
        raw += c.delta.content;
        // A new file starts in the answer: "path":"about.html","content":
        const seen = /"path"\s*:\s*"([^"\\]{1,200})"\s*,\s*"(?:content|find)"/g; seen.lastIndex = from;
        for (let m; (m = seen.exec(raw));) { from = seen.lastIndex; onFile(m[1]); }
      }
    };
    for await (const chunk of r.body) {
      rest += read.decode(chunk, { stream: true });
      const lines = rest.split('\n'); rest = lines.pop();
      lines.forEach(line);
    }
    line(rest);
  } catch (e) {
    if (e instanceof Fail) throw e;
    console.error('AI request failed:', e.message);
    throw new Fail(504, 'The AI took too long or could not be reached. Please try again.');
  }
  if (finish === 'length') throw new Fail(422, 'That was too much for one build. Ask for one part at a time, for example "build the login page first".');
  try { return JSON.parse(raw); } catch { throw new Fail(502, 'The AI sent an unreadable answer. Please try again.'); }
}
const RULES = SYSTEM.slice(SYSTEM.indexOf('\nApp backend\n'));
const PRIORITY = (f) => (f.path === 'verixo.json' ? 0 : /\.(js|mjs)$/i.test(f.path) ? 1 : /\.html?$/i.test(f.path) ? 2 : /\.css$/i.test(f.path) ? 3 : 4);
const CHECK_SCHEMA = { name: 'check', strict: true, schema: { type: 'object', additionalProperties: false, required: ['tasks'], properties: { tasks: { type: 'array', items: { type: 'object', additionalProperties: false, required: ['number', 'missing', 'limits'], properties: { number: { type: 'integer' }, missing: { type: 'array', items: { type: 'string' } }, limits: { type: 'array', items: { type: 'string' } } } } } } } };
// Reads the real files and says what each task still lacks. Returns Map(task index -> { missing, limits }).
// "limits" are things no file in the project could provide, so building again would never help.
async function missingFrom(p, tasks, numbers, changed = new Set()) {
  const later = tasks.map((t, n) => (!numbers.includes(n) && !t.done && n > Math.min(...numbers) ? `${n + 1}. ${t.title}\n${t.detail}` : '')).filter(Boolean);
  let room = CONTEXT;
  const left = [], shown = filesOf(p.id).sort((a, b) => (changed.has(b.path) - changed.has(a.path)) || PRIORITY(a) - PRIORITY(b)).filter((f) => { if (f.content.length <= room) { room -= f.content.length; return true; } left.push(f.path); return false; });
  const out = await askJson([{ role: 'system', content: `You check whether planned work really exists in a project's code. Judge only from the code shown, never from claims, comments or documents. For each task number asked about, list in "missing" each required behaviour that the code does not contain or that clearly cannot work, such as a page with no code to save its form, a collection that verixo.json does not define, a role that has no screen for its job, or an access rule that is wrong. The server enforces every verixo.json rule described below, so never ask for other server code, and never report as missing something that a rule in the project's verixo.json already enforces. Each item is one short plain sentence saying what is missing. Leave "missing" empty when the task is really built. Ignore style, wording and nice-to-have improvements. Forms marked data-verixo-form, /_verixo/sdk.js, two-step sign-in screens and the activity log are provided by Verixo and count as present. If a file you would need is listed as not shown, do not report it as missing.
Use "limits" only for required behaviour that no page code and no verixo.json rule described below could ever provide, such as sending a custom email. Put it there and not in "missing", in one short plain sentence. If a rule below could provide it, it belongs in "missing", and the sentence must name that rule. When unsure, use "missing".

What Verixo provides:${RULES}` },
    { role: 'user', content: `Files (JSON):\n${JSON.stringify(shown)}${left.length ? `\nNot shown: ${left.join(', ')}` : ''}\n\nTasks:\n${tasks.map((t, n) => (numbers.includes(n) ? `${n + 1}. ${t.title}\n${t.detail}` : '')).filter(Boolean).join('\n\n')}${later.length ? `\n\nPlanned for later, so never report any of this as missing now, even if a task above mentions it:\n${later.join('\n\n')}` : ''}` }], CHECK_SCHEMA);
  const result = new Map(numbers.map((n) => [n, { missing: [], limits: [] }]));
  for (const t of Array.isArray(out.tasks) ? out.tasks : []) if (result.has(t.number - 1)) {
    const clean = (l) => (Array.isArray(l) ? l : []).map((m) => String(m).slice(0, 300)).filter(Boolean).slice(0, 12);
    result.set(t.number - 1, { missing: clean(t.missing), limits: clean(t.limits) });
  }
  return result;
}
async function callAI(messages, onFile) {
  const out = await askJson(messages, SCHEMA, onFile);
  const list = (v) => (Array.isArray(v) ? v : []);
  const files = list(out.files).map((f) => ({ path: cleanPath(f && f.path), content: f.content }));
  if (files.some((f) => typeof f.content !== 'string')) throw new Fail(502, 'The AI sent an unreadable answer. Please try again.');
  const edits = list(out.edits).map((e) => ({ path: cleanPath(e && e.path), find: String(e.find || ''), replace: String(e.replace ?? '') }));
  return { files, edits, title: String(out.title || '').trim().slice(0, 60), remove: list(out.delete).map(cleanPath), message: String(out.message || 'Done.').slice(0, 8000),
    next: list(out.next).slice(0, 8).map((n) => ({ path: cleanPath(n && n.path), brief: String(n.brief || '').slice(0, 3000) })) };
}
// Finds pages without any design and links to files that do not exist.
function appProblems(map, changed) {
  const found = [], source = map.get('verixo.json');
  let manifest = null;
  if (source !== undefined) { const r = checkManifest(source); found.push(...r.errors); manifest = r.manifest; }
  for (const file of changed) {
    const body = map.get(file);
    if (body === undefined || !/\.(html?|js|mjs)$/i.test(file)) continue;
    const html = /\.html?$/i.test(file);
    const scripts = html ? [...body.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)].filter((m) => !/\bsrc\s*=/i.test(m[1]) && !/\btype\s*=\s*["']?(?!text\/javascript|module|application\/javascript)/i.test(m[1])).map((m) => ({ code: m[2], module: /type\s*=\s*["']?module/i.test(m[1]) })) : [{ code: body, module: /\.mjs$/i.test(file) || /^\s*(?:import|export)\b/m.test(body) }];
    for (const { code, module } of scripts) {
      if (!module) { try { new vm.Script(code); } catch (e) { found.push(`${file} has a JavaScript error: ${String(e.message).slice(0, 160)}.`); } }
      if (/(?:innerHTML|outerHTML)\s*\+?=\s*`[^`]*\$\{|insertAdjacentHTML\([^,`]*,\s*`[^`]*\$\{/.test(code)) found.push(`${file} puts values into HTML with an ordinary template, which is unsafe. Use the verixo.html tag.`);
      if (/\bverixo\.\w/.test(code) && /\blocation\s*(?:\.href)?\s*=[^=]|\blocation\.(?:assign|replace)\(|\blocation\.search\b/.test(code)) found.push(`${file} uses location to move or read the address. Use verixo.go() and verixo.params().`);
      for (const m of code.matchAll(/verixo\.data\(\s*["'`]([\w-]+)["'`]\s*\)/g)) if (!manifest || !Object.hasOwn(manifest.collections, m[1])) found.push(`${file} uses the collection ${m[1]}, which verixo.json does not define.`);
    }
    const linked = html ? [...body.matchAll(/<script\b[^>]*\bsrc\s*=\s*["']([^"']+)["']/gi)].map((m) => path.posix.join(m[1].startsWith('/') ? '' : path.posix.dirname(file), m[1].split(/[?#]/)[0]).replace(/^\/+/, '')).map((f) => map.get(f) || '') : [];
    if (html && [...scripts.map((x) => x.code), ...linked].some((code) => /\bverixo\.\w/.test(code)) && !/_verixo\/sdk\.js/.test(body)) found.push(`${file} uses verixo but does not load /_verixo/sdk.js.`);
  }
  return found;
}
function problems(map, changed) {
  changed = [...changed];
  const found = appProblems(map, changed);
  const local = (from, ref) => {
    const clean = ref.split(/[?#]/)[0];
    if (!clean || /^[a-z][a-z0-9+.-]*:|^\/\//i.test(ref) || /[{}$<>]/.test(ref)) return '';
    const at = clean.startsWith('/') ? [] : from.split('/').slice(0, -1);
    for (const part of clean.split('/')) { if (part === '..') at.pop(); else if (part && part !== '.') at.push(part); }
    return at.join('/') + (clean.endsWith('/') && at.length ? '/index.html' : '') || 'index.html';
  };
  for (const file of changed) {
    const body = map.get(file);
    if (body === undefined) continue;
    const html = /\.html?$/i.test(file), css = /\.css$/i.test(file);
    if (!html && !css) continue;
    const markup = html ? body.replace(/<script\b(?![^>]*\bsrc=)[\s\S]*?<\/script>/gi, '') : body;
    const refs = html ? [...markup.matchAll(/<(?:a|link|script|img|source|iframe)\b[^>]*?\b(?:href|src)\s*=\s*["']([^"']+)["']/gi)] : [...body.matchAll(/url\(\s*["']?([^"')]+)["']?\s*\)/gi)];
    for (const m of refs) { const to = local(file, m[1].trim()); if (to && !to.startsWith('_verixo/') && !map.has(to)) found.push(`${file} links to ${to}, which does not exist.`); }
    if (html && !/<style\b/i.test(markup) && !/<link\b[^>]*stylesheet/i.test(markup)) found.push(`${file} has no stylesheet, so it looks unstyled.`);
  }
  return [...new Set(found)].slice(0, 30);
}
// Builds in passes and saves each finished file at once, so the preview fills in as it goes.
async function runBuild(p, prompt, job) {
  let room = CONTEXT;
  const shown = [], hidden = [];
  let current = filesOf(p.id);
  if (current.reduce((n, f) => n + f.content.length, 0) > CONTEXT) {
    // Too big to send whole: first ask which files matter, then put those at the front.
    job.stage = 'reading';
    const picked = await askJson([{ role: 'system', content: 'You choose which files of a project a developer must read in full to do a request safely: files to change, files they depend on, the shared stylesheet, shared scripts and verixo.json. Return their exact paths, most important first.' },
      { role: 'user', content: `Files:\n${current.map((f) => `${f.path} (${f.content.length}) ${f.content.replace(/\s+/g, ' ').slice(0, 160)}`).join('\n')}\n\nRequest: ${prompt}` }], PICK_SCHEMA);
    const order = ['verixo.json', ...(Array.isArray(picked.files) ? picked.files : [])];
    const rank = (f) => { const i = order.indexOf(f.path); return i < 0 ? order.length : i; };
    current = current.sort((a, b) => rank(a) - rank(b));
    job.stage = 'start';
  }
  for (const f of current) {
    if (f.content.length <= room) { room -= f.content.length; shown.push(f); } else hidden.push(f.path);
  }
  const history = job.task !== undefined ? [] : all('SELECT role, content FROM messages WHERE project_id = ? ORDER BY id DESC LIMIT 13', p.id).slice(1).reverse()
    .map((m) => ({ role: m.role, content: m.content.slice(0, 4000) }));
  const head = `Today is ${today()}.\nProject: ${p.name}\n`;
  const state = head + `Current files (JSON):\n${JSON.stringify(shown)}` +
    (hidden.length ? `\nThese files also exist but are too long to show here. Do not change them: ${hidden.join(', ')}` : '');
  const seen = (path) => { if (!job.files.get(path)) job.files.set(path, false); };
  const changed = new Set();
  const save = (files, remove = []) => {
    if (files.some((f) => hidden.includes(f.path))) throw new Fail(422, 'The AI tried to replace a file it could not fully read.');
    if (!files.length && !remove.length) return;
    tx(() => {
      if (!job.saved) saveVersion(p.id, 'Before: ' + (job.label || prompt));
      for (const f of remove) run('DELETE FROM files WHERE project_id = ? AND path = ?', p.id, f);
      for (const f of files) putFile(p.id, f.path, f.content);
      checkSize(p.id); touch(p.id);
    });
    job.saved = true;
    for (const f of files) { changed.add(f.path); job.files.set(f.path, true); }
  };

  // Turns edits into whole files. An edit whose text is not there exactly once is reported and repaired.
  const misses = [];
  const withEdits = (out) => {
    misses.length = 0;
    const now = new Map(filesOf(p.id).map((f) => [f.path, f.content])), whole = new Set(out.files.map((f) => f.path)), done = new Map();
    for (const e of out.edits) {
      if (whole.has(e.path)) continue;
      if (hidden.includes(e.path)) throw new Fail(422, 'The AI tried to change a file it could not fully read.');
      const text = done.has(e.path) ? done.get(e.path) : now.get(e.path), at = text === undefined || !e.find ? -1 : text.indexOf(e.find);
      if (at < 0 || text.indexOf(e.find, at + 1) >= 0) { misses.push(`${e.path} was not fully changed, because this text was ${at < 0 ? 'not found' : 'found more than once'}: ${JSON.stringify(e.find.slice(0, 200))}. It should have become: ${JSON.stringify(e.replace.slice(0, 1500))}.`); continue; }
      done.set(e.path, text.slice(0, at) + e.replace + text.slice(at + e.find.length));
    }
    return [...out.files, ...[...done].map(([path, content]) => ({ path, content }))];
  };
  const talk = [{ role: 'system', content: SYSTEM }, ...history, { role: 'user', content: state + '\n\nRequest: ' + prompt }];
  const out = await callAI(talk, seen);
  const first = withEdits(out), made = new Set(first.map((f) => f.path));
  save(first, out.remove.filter((f) => !made.has(f)));
  if (out.title && first.length) run('UPDATE projects SET name = ?, auto = 0 WHERE id = ? AND auto = 1', out.title, p.id);
  let message = out.message;

  const next = out.next.filter((n, i, l) => !made.has(n.path) && l.findIndex((x) => x.path === n.path) === i);
  if (next.length) {
    job.stage = 'pages';
    next.forEach((n) => seen(n.path));
    // Every page writer sees the new files plus the app settings, shared styles and shared scripts.
    const saved = filesOf(p.id), pages = saved.filter((f) => /\.html?$/i.test(f.path));
    let space = 120000;
    const pattern = JSON.stringify([...saved.filter((f) => f.path === 'verixo.json'), ...saved.filter((f) => made.has(f.path) && f.path !== 'verixo.json'), ...saved.filter((f) => !made.has(f.path) && /\.(css|js)$/i.test(f.path)), ...(first.some((f) => /\.html?$/i.test(f.path)) ? [] : pages.slice(0, 1))]
      .filter((f) => (space -= f.content.length) > 0));
    const site = next.map((n) => n.path).join(', ');
    const failed = [], old = new Map(saved.map((f) => [f.path, f.content]));
    await Promise.all(next.map(async (n) => {
      const ask = `${head}The original request: ${prompt}\n\nFinished files to match (JSON):\n${pattern}\n\nWrite only ${n.path}, complete, reusing the same header, navigation, footer, stylesheet and classes. Other pages being written now: ${site}. If you need extra styles, put them in a <style> element in this page. Return just this one file, with "next", "edits" and "delete" empty.\nBrief: ${n.brief}${old.has(n.path) ? `\n\nThis page already exists. Keep everything in it that works and add what the brief asks. Its current content:\n${old.get(n.path)}` : ''}`;
      try {
        const page = await callAI([{ role: 'system', content: SYSTEM }, { role: 'user', content: ask }]);
        const file = page.files.find((f) => f.path === n.path) || (page.files.length === 1 && { path: n.path, content: page.files[0].content });
        if (!file) throw new Error('no file returned');
        save([file]);
      } catch (e) { console.error('Page failed:', n.path, e.message); failed.push(n.path); job.files.delete(n.path); }
    }));
    if (failed.length) message += `\n\nI could not finish: ${failed.join(', ')}. Ask me to build ${failed.length > 1 ? 'them' : 'it'} again.`;
    for (const f of failed) job.failed.add(f);
  }

  const now = () => new Map(filesOf(p.id).map((f) => [f.path, f.content]));
  const check = () => [...misses, ...problems(now(), changed)].filter((x) => ![...job.failed].some((f) => x.includes(`links to ${f},`)));
  let bad = check();
  for (let round = 0; round < 2 && bad.length; round++) {
    job.stage = 'fixing';
    try {
      const files = now(), names = new Set([...changed, ...[...files.keys()].filter((f) => bad.some((b) => b.startsWith(f + ' '))), ...(files.has('verixo.json') ? ['verixo.json'] : [])]);
      const parts = [...names].filter((path) => files.has(path) && !hidden.includes(path)).map((path) => ({ path, content: files.get(path) }));
      const fix = await callAI([{ role: 'system', content: SYSTEM }, { role: 'user', content: `${head}The original request: ${prompt}\n\nFiles you just wrote (JSON):\n${JSON.stringify(parts)}\n\nAn automatic check found these problems in your work:\n- ${bad.join('\n- ')}\nFix all of them. Return only what you add or change, with "next" empty.` }], seen);
      save(withEdits(fix));
      bad = check();
    } catch (e) { console.error('Repair failed:', e.message); break; }
  }
  job.changed = changed;
  if (bad.length) message += '\n\nStill to fix:\n- ' + bad.slice(0, 5).join('\n- ');
  return message;
}

const newJob = (more) => ({ stage: 'start', started: Date.now(), files: new Map(), failed: new Set(), saved: false, ...more });
const reason = (e) => (e instanceof Fail ? e.message : 'Something went wrong. Please try again.');
// One build: records the request, does the work and records the answer. Returns whether it succeeded.
async function buildOnce(p, prompt, job, refund) {
  say(p.id, 'user', job.label || prompt); touch(p.id);
  try {
    const message = await runBuild(p, prompt, job);
    say(p.id, 'assistant', message); touch(p.id);
    return true;
  } catch (e) {
    if (!(e instanceof Fail)) console.error(e);
    if (e.refund && !job.saved) refund();
    say(p.id, 'assistant', (job.saved ? 'This build stopped part way. You can go back in History. ' : 'Nothing was changed. ') + reason(e));
    return false;
  }
}
const inBackground = (p, userId, work) => { who.run(userId, work).catch(console.error).finally(() => building.delete(p.id)); };
const savePlan = (id, tasks, note = '') => run('UPDATE plans SET tasks = ?, note = ? WHERE project_id = ?', JSON.stringify(tasks), note, id);
async function runPlan(p, userId, only, refund) {
  let first = true;
  for (;;) {
    const plan = planFor(p.id), i = plan ? plan.tasks.findIndex((t) => !t.done) : -1;
    if (i < 0) return;
    if (!first) {
      if (only || building.get(p.id).stop) return savePlan(p.id, plan.tasks, only ? '' : 'Paused. Continue whenever you are ready.');
      try { refund = takeCredit(userId); } catch (e) { return savePlan(p.id, plan.tasks, 'Paused. ' + reason(e)); }
    }
    first = false;
    const task = plan.tasks[i], stop = building.get(p.id).stop;
    const job = newJob({ label: `Task ${i + 1} of ${plan.tasks.length}: ${task.title}`, task: i, stop });
    building.set(p.id, job);
    const prompt = `The overall goal: ${plan.goal}\n\nThe agreed plan:\n${plan.tasks.map((t, n) => `${n + 1}. ${t.title}${n < i ? ' (earlier)' : n === i ? ' (do this now)' : ''}`).join('\n')}\n\nBuild task ${i + 1} now, completely, and keep everything already built working. If it needs something from an earlier task that the files do not contain, build that too.\n${task.title}\n${task.detail}`;
    let ok = await buildOnce(p, prompt, job, refund), missing = [], limits = [], current = job;
    // An answer is not proof: read the files, and go back for anything that is not there.
    for (let round = 0; ok; round++) {
      current.stage = 'checking';
      try { ({ missing, limits } = (await missingFrom(p, plan.tasks, [i], current.changed)).get(i)); }
      catch (e) { console.error('Check failed:', e.message); missing = job.saved ? [] : ['Nothing was built for this task.']; }
      if (!missing.length || round === 3) break;
      current = newJob({ label: `Task ${i + 1}: finishing ${missing.length} missing ${missing.length > 1 ? 'parts' : 'part'}`, task: i, stop: building.get(p.id).stop });
      building.set(p.id, current);
      ok = await harder.run('medium', () => buildOnce(p, `${prompt}\n\nA check of the real files found that this is still missing:\n- ${missing.join('\n- ')}\nBuild all of it now, with its rules in verixo.json and its screens.`, current, () => {}));
    }
    const now = planFor(p.id);
    if (!now) return;
    if (ok && !missing.length) { now.tasks[i].done = true; now.tasks[i].limits = limits; }
    else ok = false;
    savePlan(p.id, now.tasks, ok ? '' : missing.length ? `Paused. Task ${i + 1} is not finished. Still missing: ${missing.slice(0, 4).join(' ')} Continue to try again, or edit the task.` : 'Paused, because the last task did not finish. Try again or edit the task.');
    if (!ok) return;
  }
}

// ---------- zip export ----------
const CRC = Array.from({ length: 256 }, (_, n) => { for (let k = 0; k < 8; k++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1; return n >>> 0; });
const crc32 = (b) => { let c = 0xffffffff; for (const x of b) c = CRC[(c ^ x) & 255] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
function zip(files) {
  const body = [], dir = []; let at = 0, dirSize = 0;
  for (const f of files) {
    const name = Buffer.from(f.path), data = Buffer.from(f.content), head = Buffer.alloc(26);
    head.writeUInt16LE(20, 0); head.writeUInt16LE(0x800, 2); head.writeUInt16LE(0x21, 8);
    head.writeUInt32LE(crc32(data), 10); head.writeUInt32LE(data.length, 14); head.writeUInt32LE(data.length, 18); head.writeUInt16LE(name.length, 22);
    const tail = Buffer.alloc(14); tail.writeUInt32LE(at, 10);
    body.push(Buffer.from('PK\x03\x04', 'latin1'), head, name, data);
    dir.push(Buffer.from('PK\x01\x02\x14\x00', 'latin1'), head, tail.subarray(0, 14), name);
    at += 30 + name.length + data.length; dirSize += 46 + name.length;
  }
  const end = Buffer.alloc(22);
  end.write('PK\x05\x06', 'latin1'); end.writeUInt16LE(files.length, 8); end.writeUInt16LE(files.length, 10);
  end.writeUInt32LE(dirSize, 12); end.writeUInt32LE(at, 16);
  return Buffer.concat([...body, ...dir, end]);
}

// ---------- routes ----------
const routes = {
  'GET health': () => ({ ok: true, version: VERSION, email: mailReady(), payments: billing().ready, model: MODEL, ai: !!process.env.OPENAI_API_KEY }),
  'POST signup': async ({ req, res, body }) => {
    throttle(req);
    const code = process.env.VERIXO_INVITE_CODE;
    if (!code || !same(String(body.code || '').trim(), code)) throw new Fail(403, 'That invite code is not valid.');
    const name = text(body.name, 80, 'Name'), email = text(body.email, 200, 'Email').toLowerCase();
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) throw new Fail(400, 'Please enter a valid email.');
    const pw = String(body.password || '');
    if (pw.length < 10 || pw.length > 200) throw new Fail(400, 'Use a password of at least 10 characters.');
    const hash = await hashPass(pw);
    if (get('SELECT 1 x FROM users WHERE email = ?', email)) throw new Fail(409, 'That email already has an account.');
    const id = Number(run('INSERT INTO users(email, name, pass, created) VALUES(?,?,?,?)', email, name, hash, Date.now()).lastInsertRowid);
    startSession(res, id);
    return profile({ id, name, email });
  },
  'POST login': async ({ req, res, body }) => {
    throttle(req);
    const u = get('SELECT * FROM users WHERE email = ?', String(body.email || '').trim().toLowerCase());
    const ok = await checkPass(String(body.password || '').slice(0, 200), u ? u.pass : await DUMMY);
    if (!u || !ok) throw new Fail(401, 'Wrong email or password.');
    startSession(res, u.id);
    return profile(u);
  },
  'POST forgot': ({ req, body }) => {
    throttle(req);
    if (!mailReady()) throw new Fail(503, 'Password reset by email is not set up yet.');
    const u = get('SELECT id, name, email FROM users WHERE email = ?', String(body.email || '').trim().toLowerCase());
    if (u && get('SELECT COUNT(*) n FROM resets WHERE user_id = ? AND expires > ?', u.id, Date.now()).n < 3) {
      const token = crypto.randomBytes(32).toString('hex');
      run('DELETE FROM resets WHERE expires < ?', Date.now());
      run('INSERT INTO resets VALUES(?,?,?)', sha(token), u.id, Date.now() + 36e5);
      sendMail(u.email, 'Reset your Verixo password', `Hello ${u.name},\n\nOpen this link to choose a new password. It works once and expires in 1 hour.\n\nhttps://${DOMAIN}/#reset=${token}\n\nIf you did not ask for this, ignore this email. Your password has not changed.`).catch((e) => console.error('Reset email failed:', e.message));
    }
    return { ok: true };
  },
  'POST reset': async ({ req, res, body }) => {
    throttle(req);
    const pw = String(body.password || '');
    if (pw.length < 10 || pw.length > 200) throw new Fail(400, 'Use a password of at least 10 characters.');
    const hash = await hashPass(pw);
    const row = tx(() => {
      const r = get('SELECT user_id FROM resets WHERE token = ? AND expires > ?', sha(body.token), Date.now());
      if (!r) throw new Fail(400, 'This link has expired or was already used. Ask for a new one.');
      run('DELETE FROM resets WHERE user_id = ?', r.user_id);
      run('DELETE FROM sessions WHERE user_id = ?', r.user_id);
      run('UPDATE users SET pass = ? WHERE id = ?', hash, r.user_id);
      return r;
    });
    startSession(res, row.user_id);
    return profile({ id: row.user_id });
  },
  'POST test-email': async ({ req, user }) => {
    const u = user(); throttle(req);
    if (!isOwner(u.id)) throw new Fail(404, 'Not found.');
    await sendMail(u.email, 'Verixo email is working', 'This is a test from Verixo. Enquiry alerts and password resets will arrive like this.');
    return { ok: true };
  },
  'POST checkout': async ({ user }) => {
    const u = user(), b = billing();
    if (!b.ready) throw new Fail(503, 'Payments are not set up yet.');
    let { stripe_customer: customer, sub_status: status } = get('SELECT stripe_customer, sub_status FROM users WHERE id = ?', u.id);
    if (PAID.has(status)) throw new Fail(409, 'You already have a subscription.');
    const makeCustomer = async () => {
      customer = (await stripe('POST', 'customers', { email: u.email, name: u.name, 'metadata[verixo_user]': String(u.id) })).id;
      run('UPDATE users SET stripe_customer = ? WHERE id = ?', customer, u.id);
    };
    if (!customer) await makeCustomer();
    const open = () => stripe('POST', 'checkout/sessions', { mode: 'subscription', customer, client_reference_id: String(u.id), 'line_items[0][price]': process.env.STRIPE_PRICE_ID, 'line_items[0][quantity]': '1',
      success_url: `https://${DOMAIN}/#account=paid`, cancel_url: `https://${DOMAIN}/#account` });
    // A customer made in test mode does not exist in live mode, so make a new one and try once more.
    const session = await open().catch(async (e) => { if (!e.noCustomer) throw e; await makeCustomer(); return open(); });
    return { url: session.url };
  },
  'POST portal': async ({ user }) => {
    const { stripe_customer: customer } = get('SELECT stripe_customer FROM users WHERE id = ?', user().id);
    if (!customer || !billing().ready) throw new Fail(404, 'There is no subscription to manage.');
    const s = await stripe('POST', 'billing_portal/sessions', { customer, return_url: `https://${DOMAIN}/#account`, ...(process.env.STRIPE_PORTAL_ID ? { configuration: process.env.STRIPE_PORTAL_ID } : {}) });
    return { url: s.url };
  },
  'POST stripe': async ({ req, body }) => {
    if (!verifyStripe(req)) throw new Fail(400, 'Invalid signature.');
    const o = (body.data || {}).object || {};
    if (/^(checkout\.session\.completed|customer\.subscription\.)/.test(body.type || '') && typeof o.customer === 'string') await syncCustomer(o.customer);
    return { received: true };
  },
  'POST logout': ({ req, res }) => {
    const t = cookieToken(req);
    if (t) run('DELETE FROM sessions WHERE token = ?', sha(t));
    setCookie(res, '', 0);
    return { ok: true };
  },
  'GET me': ({ user }) => profile(user()),
  'GET projects': ({ user }) => all(`SELECT p.id, p.name, p.updated, (SELECT COUNT(*) FROM files f WHERE f.project_id = p.id) files,
    (SELECT COUNT(*) FROM messages m WHERE m.project_id = p.id AND m.role = 'assistant') builds, (SELECT slug FROM sites s WHERE s.project_id = p.id) slug,
    (SELECT COUNT(*) FROM enquiries e WHERE e.project_id = p.id AND e.seen = 0) unread FROM projects p WHERE user_id = ? ORDER BY updated DESC`, user().id).map((p) => ({ ...p, url: p.slug ? siteUrl(p.slug) : null })),
  'POST projects': ({ user, body }) => {
    const u = user(), id = crypto.randomUUID(), now = Date.now();
    if (get('SELECT COUNT(*) n FROM projects WHERE user_id = ?', u.id).n >= 100) throw new Fail(403, 'You have reached 100 projects.');
    const auto = body.name === undefined;
    run('INSERT INTO projects(id, user_id, name, created, updated, auto) VALUES(?,?,?,?,?,?)', id, u.id, auto ? 'New project' : text(body.name, 80, 'Project name'), now, now, auto ? 1 : 0);
    return view(ownProject(u, id));
  },
  'GET projects/:id': ({ project }) => view(project()),
  'PATCH projects/:id': ({ project, body }) => {
    const p = project();
    run('UPDATE projects SET name = ?, auto = 0 WHERE id = ?', text(body.name, 80, 'Project name'), p.id);
    return view(project());
  },
  'DELETE projects/:id': ({ project }) => { const p = project(); idle(p); run('DELETE FROM projects WHERE id = ?', p.id); live.clear(); return { ok: true }; },
  'PUT projects/:id/file': ({ project, body }) => {
    const p = project(), name = cleanPath(body.path); idle(p);
    tx(() => { saveVersion(p.id, 'Before editing ' + name); putFile(p.id, name, body.content); checkSize(p.id); touch(p.id); });
    return view(project());
  },
  'DELETE projects/:id/file': ({ project, body }) => {
    const p = project(), name = cleanPath(body.path); idle(p);
    tx(() => { saveVersion(p.id, 'Before deleting ' + name); run('DELETE FROM files WHERE project_id = ? AND path = ?', p.id, name); touch(p.id); });
    return view(project());
  },
  'POST projects/:id/restore': ({ project, body }) => {
    const p = project(); idle(p);
    const v = get('SELECT * FROM versions WHERE id = ? AND project_id = ?', Number(body.version) || 0, p.id);
    if (!v) throw new Fail(404, 'Version not found.');
    tx(() => {
      saveVersion(p.id, 'Before restoring an earlier version');
      run('DELETE FROM files WHERE project_id = ?', p.id);
      for (const f of JSON.parse(v.files)) putFile(p.id, f.path, f.content);
      touch(p.id);
    });
    return view(project());
  },
  // Caddy asks this before it gets a certificate, so only real sites get one.
  'GET tls-check': ({ query }) => {
    const host = String(query.get('domain') || '').toLowerCase();
    if (host !== DOMAIN && host !== 'www.' + DOMAIN && !findSite(slugOf(host))) throw new Fail(404, 'Not found.');
    return { ok: true };
  },
  'POST projects/:id/publish': ({ project, body }) => {
    const p = project(); idle(p);
    const slug = String(body.slug || '').trim().toLowerCase();
    if (!/^[a-z0-9](?:[a-z0-9-]{1,38})[a-z0-9]$/.test(slug) || slug.includes('--')) throw new Fail(400, 'Use 3 to 40 letters, numbers and single hyphens for the address.');
    if (RESERVED.test(slug)) throw new Fail(400, 'That address is reserved. Please choose another.');
    const files = filesOf(p.id);
    if (!files.some((f) => /\.html?$/i.test(f.path))) throw new Fail(400, 'Build a page before you publish.');
    const manifestFile = files.find((f) => f.path === 'verixo.json');
    if (manifestFile) {
      const { errors } = checkManifest(manifestFile.content);
      if (errors.length) throw new Fail(400, 'The app settings in verixo.json need fixing first: ' + errors[0]);
    }
    const plan = planOf(p.user_id);
    if (!get('SELECT 1 x FROM sites WHERE project_id = ?', p.id) && get('SELECT COUNT(*) n FROM sites s JOIN projects p ON p.id = s.project_id WHERE p.user_id = ?', p.user_id).n >= SITE_LIMITS[plan]) {
      throw new Fail(403, plan === 'free' ? 'The free plan includes 1 live site. Unpublish it or upgrade on your account page.' : 'You have reached the number of live sites in your plan.');
    }
    const taken = get('SELECT project_id FROM sites WHERE slug = ?', slug);
    if (taken && taken.project_id !== p.id) throw new Fail(409, 'That address is already taken. Please choose another.');
    run('INSERT INTO sites VALUES(?,?,?,?) ON CONFLICT(project_id) DO UPDATE SET slug = excluded.slug, files = excluded.files, published = excluded.published', p.id, slug, JSON.stringify(files), Date.now());
    live.clear();
    return view(project());
  },
  'DELETE projects/:id/publish': ({ project }) => { run('DELETE FROM sites WHERE project_id = ?', project().id); live.clear(); return view(project()); },
  'GET projects/:id/enquiries': ({ project }) => all('SELECT id, fields, page, created, seen FROM enquiries WHERE project_id = ? ORDER BY id DESC LIMIT 200', project().id)
    .map((e) => ({ ...e, fields: JSON.parse(e.fields) })),
  'POST projects/:id/seen': ({ project }) => { run('UPDATE enquiries SET seen = 1 WHERE project_id = ?', project().id); return view(project()); },
  'DELETE projects/:id/enquiries': ({ project, body }) => { run('DELETE FROM enquiries WHERE project_id = ? AND id = ?', project().id, Number(body.id) || 0); return view(project()); },
  'GET projects/:id/zip': ({ res, project }) => {
    const p = project(), data = zip(filesOf(p.id));
    res.writeHead(200, { 'Content-Type': 'application/zip', 'Content-Length': data.length,
      'Content-Disposition': `attachment; filename="${p.name.replace(/[^\w-]+/g, '-').slice(0, 60) || 'project'}.zip"` });
    res.end(data);
  },
  'POST projects/:id/build': async ({ user, project, body }) => {
    const u = user(), p = project(), prompt = text(body.prompt, 8000, 'Your request');
    if (!process.env.OPENAI_API_KEY) throw new Fail(503, 'The AI key is not set up yet.');
    idle(p);
    const refund = takeCredit(u.id), job = newJob();
    building.set(p.id, job);
    // The build carries on by itself, so a locked phone or lost signal does not stop it.
    inBackground(p, u.id, () => buildOnce(p, prompt, job, refund));
    return { project: view(project()), me: profile(u) };
  },
  'POST projects/:id/plan': ({ user, project, body }) => {
    const u = user(), p = project(), goal = text(body.prompt, 8000, 'Your goal');
    if (!process.env.OPENAI_API_KEY) throw new Fail(503, 'The AI key is not set up yet.');
    idle(p);
    const refund = takeCredit(u.id);
    building.set(p.id, newJob({ stage: 'planning' }));
    say(p.id, 'user', 'Plan: ' + goal); touch(p.id);
    inBackground(p, u.id, async () => {
      try {
        const files = filesOf(p.id);
        const out = await askJson([{ role: 'system', content: PLANNER }, { role: 'user', content: `Today is ${today()}.\nProject: ${p.name}\nExisting files: ${files.map((f) => `${f.path} (${f.content.length} characters)`).join(', ') || 'none'}\n${files.filter((f) => f.path === 'verixo.json').map((f) => `Current verixo.json:\n${f.content}\n`).join('')}\nGoal: ${goal}` }], PLAN_SCHEMA);
        const tasks = (Array.isArray(out.tasks) ? out.tasks : []).slice(0, 16).map((t) => ({ title: String(t.title || '').trim().slice(0, 120), detail: String(t.detail || '').trim().slice(0, 3000), done: false })).filter((t) => t.title);
        if (!tasks.length) throw new Fail(502, 'The AI did not return a plan. Please try again.');
        run('INSERT INTO plans VALUES(?,?,?,?,?,?) ON CONFLICT(project_id) DO UPDATE SET goal = excluded.goal, summary = excluded.summary, tasks = excluded.tasks, note = excluded.note, created = excluded.created', p.id, goal, String(out.summary || '').slice(0, 2000), JSON.stringify(tasks), '', Date.now());
        const title = String(out.title || '').trim().slice(0, 60);
        if (title) run('UPDATE projects SET name = ?, auto = 0 WHERE id = ? AND auto = 1', title, p.id);
        say(p.id, 'assistant', `I made a plan with ${tasks.length} tasks. Check it below, change anything you like, then start building.`);
      } catch (e) {
        if (!(e instanceof Fail)) console.error(e);
        if (e.refund) refund();
        say(p.id, 'assistant', 'I could not make a plan. ' + reason(e));
      }
    });
    return { project: view(project()), me: profile(u) };
  },
  'POST projects/:id/plan-check': ({ user, project }) => {
    const u = user(), p = project(), plan = planFor(p.id);
    if (!process.env.OPENAI_API_KEY) throw new Fail(503, 'The AI key is not set up yet.');
    if (!plan || !plan.tasks.some((t) => t.done)) throw new Fail(400, 'There are no finished tasks to check.');
    idle(p);
    const refund = takeCredit(u.id);
    building.set(p.id, newJob({ stage: 'checking' }));
    say(p.id, 'user', 'Check the finished tasks'); touch(p.id);
    inBackground(p, u.id, async () => {
      try {
        const found = await missingFrom(p, plan.tasks, plan.tasks.flatMap((t, n) => (t.done ? [n] : [])));
        const open = [...found].filter(([, f]) => f.missing.length);
        // Tasks that are not really built go back on the list, in their original order.
        savePlan(p.id, plan.tasks.map((t, n) => (found.has(n) ? { ...t, done: !found.get(n).missing.length, limits: found.get(n).limits } : t)), '');
        say(p.id, 'assistant', open.length ? `I read the real files. ${open.length} of ${found.size} finished tasks ${open.length > 1 ? 'are' : 'is'} not complete:\n\n${open.map(([n, { missing: m }]) => `${n + 1}. ${plan.tasks[n].title}\n- ${m.slice(0, 4).join('\n- ')}`).join('\n\n')}\n\nThey are back on your plan. Continue the plan to build them.` : 'I read the real files. Every finished task is there. Now try it in Preview.');
      } catch (e) {
        if (!(e instanceof Fail)) console.error(e);
        if (e.refund) refund();
        say(p.id, 'assistant', 'I could not check the plan. ' + reason(e));
      }
    });
    return { project: view(project()), me: profile(u) };
  },
  'PUT projects/:id/plan': ({ project, body }) => {
    const p = project(), plan = planFor(p.id); idle(p);
    if (!plan) throw new Fail(404, 'There is no plan yet.');
    if (!Array.isArray(body.tasks) || body.tasks.length > 20) throw new Fail(400, 'A plan can have up to 20 tasks.');
    const done = plan.tasks.filter((t) => t.done);
    const rest = body.tasks.map((t) => ({ title: text(t && t.title, 120, 'Each task title'), detail: String((t && t.detail) || '').trim().slice(0, 3000), done: false }));
    savePlan(p.id, [...done, ...rest]);
    return view(project());
  },
  'DELETE projects/:id/plan': ({ project }) => { const p = project(); idle(p); run('DELETE FROM plans WHERE project_id = ?', p.id); return view(project()); },
  'POST projects/:id/plan-run': ({ user, project, body }) => {
    const u = user(), p = project(), plan = planFor(p.id); idle(p);
    if (!plan || !plan.tasks.some((t) => !t.done)) throw new Fail(400, 'There are no tasks left to build.');
    if (!process.env.OPENAI_API_KEY) throw new Fail(503, 'The AI key is not set up yet.');
    const refund = takeCredit(u.id);
    building.set(p.id, newJob({ task: plan.tasks.findIndex((t) => !t.done) }));
    savePlan(p.id, plan.tasks);
    inBackground(p, u.id, () => runPlan(p, u.id, body.only === true, refund));
    return { project: view(project()), me: profile(u) };
  },
  // The project owner's view of a live app's members and records.
  'GET projects/:id/app': ({ project }) => {
    const p = project(), file = filesOf(p.id).find((f) => f.path === 'verixo.json');
    if (!file) throw new Fail(404, 'This project has no app backend.');
    const { errors, manifest } = checkManifest(file.content);
    if (!manifest) return { errors, roles: [], collections: [], members: [] };
    return { errors, roles: manifest.roles, managers: manifest.managers, members: appStore(p.id).users().map((u) => ({ ...u, twoStep: twoStepOn(u.id) })),
      collections: Object.entries(manifest.collections).map(([name, c]) => ({ name, fields: Object.entries(c.fields).map(([key, f]) => ({ key, type: f.type })), count: get('SELECT COUNT(*) n FROM app_records WHERE project_id = ? AND collection = ?', p.id, name).n })) };
  },
  'GET projects/:id/records': ({ project, query }) => {
    const p = project(), c = String(query.get('collection') || '');
    return all('SELECT r.*, u.name owner_name FROM app_records r LEFT JOIN app_users u ON u.id = r.owner WHERE r.project_id = ? AND r.collection = ? ORDER BY r.created DESC LIMIT 5000', p.id, c).map((r) => ({ id: r.id, owner: r.owner_name, files: Object.fromEntries(all('SELECT id, name FROM app_files WHERE project_id = ? AND record = ?', p.id, r.id).map((f) => [f.id, f.name])), created: r.created, updated: r.updated, data: JSON.parse(r.data) }));
  },
  'DELETE projects/:id/records': ({ project, body }) => {
    const p = project(), r = get('SELECT * FROM app_records WHERE id = ? AND project_id = ?', String(body.id), p.id);
    if (r) tx(() => {
      for (const f of all('SELECT id FROM app_files WHERE project_id = ? AND record = ?', p.id, r.id)) dropFile(p.id, f.id);
      run('DELETE FROM app_records WHERE id = ?', r.id);
      logApp(p.id, 'owner', 'deleted', r.collection, r.id, '');
    });
    return { ok: true };
  },
  'GET projects/:id/activity': ({ project, query }) => { const p = project(); return { ...appStore(p.id).activity(100, Number(query.get('before')) || 0), intact: checkLog(p.id) }; },
  'GET projects/:id/file': ({ res, project, query }) => {
    const p = project(), f = get('SELECT * FROM app_files WHERE id = ? AND project_id = ?', String(query.get('id')), p.id);
    if (!f) throw new Fail(404, 'File not found.');
    logApp(p.id, 'owner', 'opened file', 'files', f.record, '');
    sendFile(res, f);
  },
  'DELETE projects/:id/twostep': ({ project, body }) => {
    const p = project(), u = get('SELECT id FROM app_users WHERE id = ? AND project_id = ?', String(body.id), p.id);
    if (!u) throw new Fail(404, 'Member not found.');
    tx(() => { run('DELETE FROM app_twostep WHERE user_id = ?', u.id); run('DELETE FROM app_sessions WHERE user_id = ?', u.id); logApp(p.id, 'owner', 'two-step reset', 'members', u.id, ''); });
    return { ok: true };
  },
  'PATCH projects/:id/member': ({ project, body }) => {
    const p = project(), { manifest } = checkManifest((filesOf(p.id).find((f) => f.path === 'verixo.json') || {}).content || '');
    if (!manifest || !manifest.roles.includes(body.role)) throw new Fail(400, 'Unknown role.');
    const was = get('SELECT role FROM app_users WHERE id = ? AND project_id = ?', String(body.id), p.id);
    if (!was) throw new Fail(404, 'Member not found.');
    tx(() => { run('UPDATE app_users SET role = ? WHERE id = ?', body.role, String(body.id)); logApp(p.id, 'owner', 'role changed', 'members', String(body.id), `${was.role} to ${body.role}`); });
    return { ok: true };
  },
  'DELETE projects/:id/member': ({ project, body }) => {
    const p = project();
    tx(() => { if (run('DELETE FROM app_users WHERE id = ? AND project_id = ?', String(body.id), p.id).changes) logApp(p.id, 'owner', 'removed', 'members', String(body.id), ''); });
    return { ok: true };
  },
  'POST projects/:id/plan-stop': ({ project }) => { const p = project(), job = building.get(p.id); if (job) job.stop = true; return view(project()); },
};
function idle(p) { if (building.has(p.id)) throw new Fail(409, 'Verixo is still building this project. Please wait.'); }

// ---------- published sites ----------
const RESERVED = /^(?:www|api|app|admin|mail|email|smtp|imap|pop|ftp|ns\d*|dns|login|signin|account|accounts|auth|secure|security|support|help|billing|pay|payments|status|blog|docs|dev|test|staging|cdn|static|assets|dashboard|internal|root|verixo.*)$/;
const TYPES = { html: 'text/html', htm: 'text/html', css: 'text/css', js: 'text/javascript', mjs: 'text/javascript', json: 'application/json', svg: 'image/svg+xml', txt: 'text/plain', xml: 'application/xml', md: 'text/plain', csv: 'text/csv', webmanifest: 'application/manifest+json' };
const live = new Map();
const slugOf = (host) => (host.endsWith('.' + DOMAIN) ? host.slice(0, -DOMAIN.length - 1) : '');
function findSite(slug) {
  if (!slug || slug === 'www') return null;
  if (live.has(slug)) return live.get(slug);
  const row = get('SELECT project_id, files FROM sites WHERE slug = ?', slug);
  if (!row) return null;
  const site = { id: row.project_id, slug, files: new Map(JSON.parse(row.files).map((f) => [f.path, f.content])) };
  if (site.files.has('verixo.json')) { const r = checkManifest(site.files.get('verixo.json')); if (!r.errors.length) site.app = r.manifest; site.files.delete('verixo.json'); }
  if (live.size > 100) live.clear();
  live.set(slug, site);
  return site;
}
// ---------- apps on published sites ----------
const MAX_MEMBERS = 5000, MAX_RECORDS = 50000;
const APP_COOKIE = SECURE ? '__Host-vxa' : 'vxa';
const memberOf = (u) => u && { id: u.id, name: u.name, email: u.email, role: u.role, created: u.created };
// The activity log. Each line carries a fingerprint of itself and the line before, so a later change shows up.
const logHash = (prev, l) => sha(JSON.stringify([prev, l.project_id, l.at, l.actor, l.role, l.action, l.area, l.target, l.detail]));
function logApp(projectId, user, action, area, target, detail) {
  const last = get('SELECT hash FROM app_log WHERE project_id = ? ORDER BY id DESC LIMIT 1', projectId);
  const l = { project_id: projectId, at: Date.now(), actor: user && user !== 'owner' ? user.id : null, role: user === 'owner' ? 'site owner' : user ? user.role : 'visitor', action, area, target: target || null, detail: String(detail || '').slice(0, 500) };
  run('INSERT INTO app_log(project_id, at, actor, role, action, area, target, detail, hash) VALUES(?,?,?,?,?,?,?,?,?)', l.project_id, l.at, l.actor, l.role, l.action, l.area, l.target, l.detail, logHash(last ? last.hash : '', l));
}
function checkLog(projectId) {
  let prev = '';
  for (const l of db.prepare('SELECT * FROM app_log WHERE project_id = ? ORDER BY id').iterate(projectId)) { if (l.hash !== logHash(prev, l)) return false; prev = l.hash; }
  return true;
}
// Uploaded files and two-step secrets are encrypted, so a copy of the database or files folder alone does not reveal them.
const FILES = path.join(DATA, 'files');
fs.mkdirSync(FILES, { recursive: true, mode: 0o700 });
const APP_KEY = (() => { const f = path.join(DATA, 'app.key'); if (!fs.existsSync(f)) fs.writeFileSync(f, crypto.randomBytes(32), { mode: 0o600, flag: 'wx' }); return fs.readFileSync(f); })();
const lock = (data) => { const iv = crypto.randomBytes(12), c = crypto.createCipheriv('aes-256-gcm', APP_KEY, iv), out = Buffer.concat([c.update(data), c.final()]); return Buffer.concat([iv, c.getAuthTag(), out]); };
const unlock = (b) => { const d = crypto.createDecipheriv('aes-256-gcm', APP_KEY, b.subarray(0, 12)); d.setAuthTag(b.subarray(12, 28)); return Buffer.concat([d.update(b.subarray(28)), d.final()]); };
function dropFile(projectId, id) { if (run('DELETE FROM app_files WHERE id = ? AND project_id = ?', id, projectId).changes) setImmediate(() => { if (!get('SELECT 1 x FROM app_files WHERE id = ?', id)) fs.rm(path.join(FILES, id), { force: true }, () => {}); }); } // after the transaction, in case it was undone
function sweepFiles() {
  try {
    for (const f of all('SELECT id, project_id FROM app_files WHERE record IS NULL AND created < ?', Date.now() - 864e5)) dropFile(f.project_id, f.id);
    for (const f of fs.readdirSync(FILES)) if (!get('SELECT 1 x FROM app_files WHERE id = ?', f) && fs.statSync(path.join(FILES, f)).mtimeMs < Date.now() - 36e5) fs.unlinkSync(path.join(FILES, f));
  } catch (e) { console.error('File clean-up failed:', e.message); }
}
setTimeout(sweepFiles, 8000).unref();
setInterval(sweepFiles, 36e5).unref();
function fileType(b) {
  if (b.subarray(0, 5).toString('latin1') === '%PDF-') return 'application/pdf';
  if (b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return 'image/jpeg';
  if (b.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) return 'image/png';
  if (b.subarray(0, 4).toString('latin1') === 'RIFF' && b.subarray(8, 12).toString('latin1') === 'WEBP') return 'image/webp';
  return '';
}
function sendFile(res, f) {
  let data;
  try { data = unlock(fs.readFileSync(path.join(FILES, f.id))); } catch (e) { console.error('File could not be read:', e.message); throw new Fail(404, 'This file could not be opened.'); }
  res.writeHead(200, { 'Content-Type': f.type, 'Content-Length': data.length, 'X-Content-Type-Options': 'nosniff', 'Cache-Control': 'private, no-store', 'Content-Security-Policy': "default-src 'none'; sandbox", 'Cross-Origin-Resource-Policy': 'same-origin', 'X-Frame-Options': 'DENY',
    'Content-Disposition': `${f.type === 'application/pdf' ? 'attachment' : 'inline'}; filename*=UTF-8''${encodeURIComponent(f.name).replace(/['()*]/g, (c) => '%' + c.charCodeAt(0).toString(16))}` });
  res.end(data);
}
function readRaw(req, max) {
  return new Promise((ok, no) => {
    const parts = []; let size = 0;
    req.on('data', (c) => { size += c.length; if (size > max) { no(new Fail(413, 'That file is too large. The limit is 10 MB.')); req.destroySoon ? req.destroySoon() : req.pause(); } else parts.push(c); });
    req.on('end', () => ok(Buffer.concat(parts))); req.on('error', no);
  });
}
// Two-step sign-in: standard 6-digit codes that change every 30 seconds.
const B32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
const base32 = (b) => { let bits = '', out = ''; for (const x of b) bits += x.toString(2).padStart(8, '0'); for (let i = 0; i < bits.length; i += 5) out += B32[parseInt(bits.slice(i, i + 5).padEnd(5, '0'), 2)]; return out; };
function codeAt(secret, step) {
  const n = Buffer.alloc(8); n.writeBigUInt64BE(BigInt(step));
  const h = crypto.createHmac('sha1', secret).update(n).digest(), o = h[19] & 15;
  return String((h.readUInt32BE(o) & 0x7fffffff) % 1e6).padStart(6, '0');
}
const twoStepOn = (id) => !!get('SELECT 1 x FROM app_twostep WHERE user_id = ? AND active = 1', id);
const codeFails = new Map();
setInterval(() => codeFails.clear(), 15 * 60000).unref();
function useCode(userId, typed) {
  if ((codeFails.get(userId) || 0) >= 10) throw new Fail(429, 'Too many wrong codes. Please wait 15 minutes and try again.');
  const row = get('SELECT * FROM app_twostep WHERE user_id = ?', userId), code = String(typed || '').replace(/[\s-]/g, '').toLowerCase();
  if (row && /^\d{6}$/.test(code)) {
    const secret = unlock(Buffer.from(row.secret, 'base64')), now = Math.floor(Date.now() / 30000);
    for (const step of [now, now - 1, now + 1]) if (step > row.last_step && crypto.timingSafeEqual(Buffer.from(codeAt(secret, step)), Buffer.from(code))) {
      run('UPDATE app_twostep SET last_step = ? WHERE user_id = ?', step, userId); return true; // each code works once
    }
  } else if (row && row.active && /^[a-f0-9]{10}$/.test(code)) {
    const left = JSON.parse(row.recovery), i = left.indexOf(sha(userId + code));
    if (i >= 0) { left.splice(i, 1); run('UPDATE app_twostep SET recovery = ? WHERE user_id = ?', JSON.stringify(left), userId); return true; }
  }
  codeFails.set(userId, (codeFails.get(userId) || 0) + 1);
  return false;
}
const tickets = new Map();
setInterval(() => { for (const [k, t] of tickets) if (t.expires < Date.now()) tickets.delete(k); }, 60000).unref();
function appStore(projectId) {
  const row = (r) => r && { id: r.id, owner: r.owner, created: r.created, updated: r.updated, data: JSON.parse(r.data) };
  const cache = new Map();
  return {
    user: (id) => { if (!cache.has(id)) cache.set(id, memberOf(get('SELECT * FROM app_users WHERE id = ? AND project_id = ?', id, projectId))); return cache.get(id); },
    users: () => all('SELECT * FROM app_users WHERE project_id = ? ORDER BY created DESC', projectId).map(memberOf),
    setRole: (id, role) => run('UPDATE app_users SET role = ? WHERE id = ? AND project_id = ?', role, id, projectId),
    list: (c) => all('SELECT * FROM app_records WHERE project_id = ? AND collection = ?', projectId, c).map(row),
    get: (c, id) => row(get('SELECT * FROM app_records WHERE id = ? AND project_id = ? AND collection = ?', id, projectId, c)),
    insert: (c, owner, data) => {
      const json = JSON.stringify(data), now = Date.now(), id = crypto.randomUUID();
      if (json.length > 60000) throw new Fail(413, 'That is too much text for one record.');
      if (get('SELECT COUNT(*) n FROM app_records WHERE project_id = ?', projectId).n >= MAX_RECORDS) throw new Fail(507, 'This app has reached its storage limit.');
      run('INSERT INTO app_records VALUES(?,?,?,?,?,?,?)', id, projectId, c, owner, json, now, now);
      return { id, owner, created: now, updated: now, data };
    },
    update: (c, id, data) => {
      const json = JSON.stringify(data);
      if (json.length > 60000) throw new Fail(413, 'That is too much text for one record.');
      run('UPDATE app_records SET data = ?, updated = ? WHERE id = ? AND project_id = ? AND collection = ?', json, Date.now(), id, projectId, c);
      return row(get('SELECT * FROM app_records WHERE id = ?', id));
    },
    remove: (c, id) => run('DELETE FROM app_records WHERE id = ? AND project_id = ? AND collection = ?', id, projectId, c),
    file: (id) => get('SELECT * FROM app_files WHERE id = ? AND project_id = ?', id, projectId),
    attach: (id, record) => run('UPDATE app_files SET record = ? WHERE id = ? AND project_id = ?', record, id, projectId),
    dropFile: (id) => dropFile(projectId, id),
    log: (user, action, area, target, detail) => logApp(projectId, user, action, area, target, detail),
    activity: (limit, before) => ({ items: all('SELECT l.*, u.name FROM app_log l LEFT JOIN app_users u ON u.id = l.actor WHERE l.project_id = ? AND l.id < ? ORDER BY l.id DESC LIMIT ?', projectId, before || Number.MAX_SAFE_INTEGER, limit)
      .map((l) => ({ id: l.id, at: l.at, name: l.actor ? l.name || 'Former member' : l.role === 'visitor' ? 'Visitor' : 'Site owner', role: l.role, action: l.action, area: l.area, target: l.target, detail: l.detail })) }),
  };
}
const appHits = new Map();
setInterval(() => appHits.clear(), 10 * 60000).unref();
function limitApp(kind, slug, req, max) {
  const key = `${kind} ${slug} ${ipOf(req)}`, n = (appHits.get(key) || 0) + 1;
  appHits.set(key, n);
  if (n > max) throw new Fail(429, 'Too many requests. Please wait a few minutes and try again.');
}
const appToken = (req) => (new RegExp(`(?:^|;\\s*)${APP_COOKIE}=([a-f0-9]{64})`).exec(req.headers.cookie || '') || [])[1];
const appCookie = (v, age) => ({ 'Set-Cookie': `${APP_COOKIE}=${v}; Path=/; HttpOnly; SameSite=Lax; Max-Age=${age}${SECURE ? '; Secure' : ''}` });
function appSession(userId) {
  run('DELETE FROM app_sessions WHERE expires < ?', Date.now());
  const t = crypto.randomBytes(32).toString('hex');
  run('INSERT INTO app_sessions VALUES(?,?,?)', sha(t), userId, Date.now() + SESSION_MS);
  return appCookie(t, SESSION_MS / 1000);
}
const mainPage = (site) => { for (const f of ['signin.html', 'sign-in.html', 'login.html']) if (site.files.has(f)) return '/' + f; return '/'; };
async function appApi(req, site, parts) {
  const m = site.app;
  if (!m) throw new Fail(404, 'This site has no app backend.');
  let body = {};
  const isUpload = req.method === 'POST' && parts.join('/') === 'files';
  if (req.method === 'GET') {
    const q = new URLSearchParams(req.url.split('?')[1] || '').get('q');
    if (q) { try { body = JSON.parse(q); } catch { throw new Fail(400, 'Invalid request.'); } if (!body || typeof body !== 'object') throw new Fail(400, 'Invalid request.'); }
  } else {
    if (!(isUpload ? /^application\/octet-stream/ : /^application\/json/).test(req.headers['content-type'] || '')) throw new Fail(415, 'Invalid request.');
    if (req.headers['sec-fetch-site'] && req.headers['sec-fetch-site'] !== 'same-origin') throw new Fail(403, 'Request blocked.');
    limitApp('write', site.slug, req, 300);
    if (!isUpload) body = await readBody(req);
  }
  const t = appToken(req);
  const user = (t && memberOf(get('SELECT u.* FROM app_sessions s JOIN app_users u ON u.id = s.user_id WHERE s.token = ? AND s.expires > ? AND u.project_id = ?', sha(t), Date.now(), site.id))) || null;
  const pub = (u) => u && { id: u.id, name: u.name, email: u.email, role: u.role };
  const mustHave = (r) => m.twoStep.includes(r);
  // Staff who must use two-step sign-in can do nothing else until it is set up.
  const ready = () => { if (user && mustHave(user.role) && !twoStepOn(user.id)) throw Object.assign(new Fail(403, 'Please set up two-step sign-in first.'), { code: 'two_step_setup' }); };
  const signedIn = () => { if (!user) throw new Fail(401, 'Please sign in.'); return user; };
  switch (`${req.method} ${parts.join('/')}`) {
    case 'GET me': return { data: { user: pub(user) } };
    case 'GET twostep': return { data: { user: pub(signedIn()), on: twoStepOn(user.id), required: mustHave(user.role) } };
    case 'POST twostep-start': {
      signedIn(); limitApp('twostep', site.slug, req, 30);
      if (twoStepOn(user.id)) throw new Fail(409, 'Two-step sign-in is already on.');
      if (!await checkPass(String(body.password || '').slice(0, 200), get('SELECT pass FROM app_users WHERE id = ?', user.id).pass)) throw new Fail(401, 'Wrong password.');
      const secret = crypto.randomBytes(20), key = base32(secret), label = encodeURIComponent(`${site.slug}:${user.email}`);
      run('INSERT OR REPLACE INTO app_twostep VALUES(?,?,0,0,?)', user.id, lock(secret).toString('base64'), '[]');
      return { data: { key, link: `otpauth://totp/${label}?secret=${key}&issuer=${encodeURIComponent(site.slug)}` } };
    }
    case 'POST twostep-confirm': {
      signedIn(); limitApp('twostep', site.slug, req, 30);
      if (twoStepOn(user.id)) throw new Fail(409, 'Two-step sign-in is already on.');
      if (!useCode(user.id, body.code)) throw new Fail(400, 'That code is not right. Check the newest code in your app.');
      const codes = Array.from({ length: 8 }, () => crypto.randomBytes(5).toString('hex'));
      tx(() => {
        run('UPDATE app_twostep SET active = 1, recovery = ? WHERE user_id = ?', JSON.stringify(codes.map((c) => sha(user.id + c))), user.id);
        run('DELETE FROM app_sessions WHERE user_id = ? AND token != ?', user.id, sha(t));
        logApp(site.id, user, 'two-step turned on', 'members', user.id, '');
      });
      return { data: { recovery: codes.map((c) => c.slice(0, 5) + '-' + c.slice(5)) } };
    }
    case 'POST twostep-off': {
      signedIn(); limitApp('twostep', site.slug, req, 30);
      if (mustHave(user.role)) throw new Fail(403, 'Your role must keep two-step sign-in on.');
      if (!twoStepOn(user.id) || !useCode(user.id, body.code)) throw new Fail(400, 'That code is not right.');
      tx(() => { run('DELETE FROM app_twostep WHERE user_id = ?', user.id); logApp(site.id, user, 'two-step turned off', 'members', user.id, ''); });
      return { data: { ok: true } };
    }
    case 'POST login-code': {
      limitApp('code', site.slug, req, 30);
      const k = sha(body.ticket), ticket = tickets.get(k);
      if (!ticket || ticket.site !== site.id || ticket.expires < Date.now() || ticket.tries >= 5) { tickets.delete(k); throw Object.assign(new Fail(401, 'Please sign in again.'), { code: 'start_again' }); }
      ticket.tries++;
      if (!useCode(ticket.user, body.code)) throw new Fail(400, 'That code is not right. Check the newest code in your app.');
      tickets.delete(k);
      const u = get('SELECT * FROM app_users WHERE id = ? AND project_id = ?', ticket.user, site.id);
      if (!u || u.pass !== ticket.pass) throw Object.assign(new Fail(401, 'Please sign in again.'), { code: 'start_again' });
      logApp(site.id, u, 'signed in', 'members', u.id, 'two-step');
      return { data: { user: pub(u) }, headers: appSession(u.id) };
    }
    case 'POST files': {
      signedIn(); ready();
      if (!Object.values(m.collections).some((c) => Object.values(c.fields).some((f) => f.type === 'file'))) throw new Fail(404, 'This site does not take files.');
      limitApp('file', site.slug, req, 60);
      if (get('SELECT COUNT(*) n FROM app_files WHERE owner = ? AND record IS NULL', user.id).n >= 20) throw new Fail(429, 'Please finish your earlier uploads first.');
      if (Number(req.headers['content-length']) > 10485760) throw new Fail(413, 'That file is too large. The limit is 10 MB.');
      if ((get('SELECT SUM(size) n FROM app_files WHERE project_id = ?', site.id).n || 0) > 2 * 1024 ** 3) throw new Fail(507, 'This site has no room for more files.');
      const data = await readRaw(req, 10485760), type = fileType(data);
      if (!type) throw new Fail(400, 'Please choose a PDF, JPG, PNG or WebP file.');
      let name = 'file';
      try { name = decodeURIComponent(req.headers['x-file-name'] || '').replace(/[\u0000-\u001f\u007f\\/]/g, '').trim().slice(0, 120) || 'file'; } catch { /* keep the plain name */ }
      const id = crypto.randomUUID();
      fs.writeFileSync(path.join(FILES, id), lock(data), { mode: 0o600 });
      run('INSERT INTO app_files VALUES(?,?,?,NULL,?,?,?,?)', id, site.id, user.id, name, type, data.length, Date.now());
      return { data: { id, name, size: data.length, type } };
    }
    case 'POST signup': {
      limitApp('signup', site.slug, req, 10);
      if (!m.signup.roles.length) throw new Fail(403, 'Sign-up is not open on this site.');
      const role = body.role === undefined || body.role === '' ? m.signup.roles[0] : body.role;
      if (!m.signup.roles.includes(role)) throw new Fail(400, 'Please choose a valid account type.');
      const name = text(body.name, 80, 'Name'), email = text(body.email, 200, 'Email').toLowerCase(), pw = String(body.password || '');
      if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) throw new Fail(400, 'Please enter a valid email.');
      if (pw.length < 10 || pw.length > 200) throw new Fail(400, 'Use a password of at least 10 characters.');
      if (get('SELECT COUNT(*) n FROM app_users WHERE project_id = ?', site.id).n >= MAX_MEMBERS) throw new Fail(507, 'This site cannot take more members at the moment.');
      const hash = await hashPass(pw);
      if (get('SELECT 1 x FROM app_users WHERE project_id = ? AND email = ?', site.id, email)) throw new Fail(409, 'That email already has an account. Please sign in.');
      const u = { id: crypto.randomUUID(), name, email, role };
      run('INSERT INTO app_users VALUES(?,?,?,?,?,?,?)', u.id, site.id, email, name, hash, role, Date.now());
      logApp(site.id, u, 'account created', 'members', u.id, role);
      return { data: { user: u }, headers: appSession(u.id) };
    }
    case 'POST login': {
      limitApp('login', site.slug, req, 20);
      const u = get('SELECT * FROM app_users WHERE project_id = ? AND email = ?', site.id, String(body.email || '').trim().toLowerCase());
      const ok = await checkPass(String(body.password || '').slice(0, 200), u ? u.pass : await DUMMY);
      if (!u || !ok) throw new Fail(401, 'Wrong email or password.');
      if (twoStepOn(u.id)) {
        const ticket = crypto.randomBytes(32).toString('hex');
        tickets.set(sha(ticket), { site: site.id, user: u.id, pass: u.pass, tries: 0, expires: Date.now() + 5 * 60000 });
        return { data: { twoStep: true, ticket } };
      }
      logApp(site.id, u, 'signed in', 'members', u.id, '');
      return { data: { user: pub(u) }, headers: appSession(u.id) };
    }
    case 'POST logout': if (t) run('DELETE FROM app_sessions WHERE token = ?', sha(t)); return { data: { ok: true }, headers: appCookie('', 0) };
    case 'POST forgot': {
      limitApp('forgot', site.slug, req, 5);
      if (!mailReady()) throw new Fail(503, 'Password reset by email is not available yet. Please contact the site owner.');
      const u = get('SELECT * FROM app_users WHERE project_id = ? AND email = ?', site.id, String(body.email || '').trim().toLowerCase());
      if (u && get('SELECT COUNT(*) n FROM app_resets WHERE user_id = ? AND expires > ?', u.id, Date.now()).n < 3) {
        const token = crypto.randomBytes(32).toString('hex');
        run('DELETE FROM app_resets WHERE expires < ?', Date.now());
        run('INSERT INTO app_resets VALUES(?,?,?)', sha(token), u.id, Date.now() + 36e5);
        sendMail(u.email, `Reset your password for ${site.slug}.${DOMAIN}`, `Hello ${u.name},\n\nOpen this link to choose a new password. It works once and expires in 1 hour.\n\n${siteUrl(site.slug)}/_verixo/reset#${token}\n\nIf you did not ask for this, ignore this email.`).catch((e) => console.error('Reset email failed:', e.message));
      }
      return { data: { ok: true } };
    }
    case 'POST reset': {
      limitApp('reset', site.slug, req, 20);
      const pw = String(body.password || '');
      if (pw.length < 10 || pw.length > 200) throw new Fail(400, 'Use a password of at least 10 characters.');
      const hash = await hashPass(pw);
      const id = tx(() => {
        const r = get('SELECT r.user_id FROM app_resets r JOIN app_users u ON u.id = r.user_id WHERE r.token = ? AND r.expires > ? AND u.project_id = ?', sha(body.token), Date.now(), site.id);
        if (!r) throw new Fail(400, 'This link has expired or was already used. Ask for a new one.');
        run('DELETE FROM app_resets WHERE user_id = ?', r.user_id); run('DELETE FROM app_sessions WHERE user_id = ?', r.user_id);
        run('UPDATE app_users SET pass = ? WHERE id = ?', hash, r.user_id);
        logApp(site.id, get('SELECT * FROM app_users WHERE id = ?', r.user_id), 'password reset', 'members', r.user_id, '');
        return r.user_id;
      });
      // A reset link alone must not get past two-step sign-in.
      return { data: { next: mainPage(site) }, headers: twoStepOn(id) ? {} : appSession(id) };
    }
    default: {
      ready();
      const data = tx(() => handleApp(appStore(site.id), m, user, req.method, parts, body));
      if (data && data.openFile) return { file: get('SELECT * FROM app_files WHERE id = ? AND project_id = ?', data.openFile, site.id) };
      return { data };
    }
  }
}
const RESET_PAGE = `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="referrer" content="no-referrer"><title>Choose a new password</title><style>body{font:18px/1.5 system-ui;max-width:24rem;margin:12vh auto;padding:0 24px;color:#1b2433}label,input,button{display:block;width:100%;box-sizing:border-box;font:inherit}input,button{padding:12px;margin:8px 0 16px;border:1px solid #8a94a6;border-radius:8px}button{background:#14233d;color:#fff;font-weight:600}</style><h1>Choose a new password</h1><form><label>New password, at least 10 characters<input type="password" minlength="10" required autocomplete="new-password"></label><button>Save and sign in</button><p role="status"></p></form><script>var f=document.querySelector('form'),o=document.querySelector('p'),t=location.hash.slice(1);history.replaceState(null,'',location.pathname);f.onsubmit=function(e){e.preventDefault();o.textContent='Saving…';fetch('/_verixo/api/reset',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({token:t,password:f.querySelector('input').value})}).then(function(r){return r.json().then(function(d){if(!r.ok)throw Error(d.error);location.replace(d.next)})}).catch(function(x){o.textContent=x.message})}</script></html>`;
const SECURITY_PAGE = `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Sign-in security</title><style>body{font:18px/1.55 system-ui;max-width:28rem;margin:6vh auto;padding:0 24px 40px;color:#1b2433;background:#fff}input,button,.btn{display:block;width:100%;box-sizing:border-box;font:inherit;padding:13px;margin:8px 0 16px;border:1px solid #667;border-radius:8px;text-align:center;text-decoration:none}input{text-align:left}button,.btn{background:#14233d;color:#fff;font-weight:600}.plain{background:#fff;color:#14233d}code{font-size:19px;word-break:break-all;background:#eef1f6;padding:2px 6px;border-radius:5px}[hidden]{display:none}#o{color:#a11}li{margin:6px 0}</style>
<h1>Two-step sign-in</h1><p id="top">Loading…</p>
<form id="a" hidden><p>This keeps private details safe even if someone learns your password. You need a free authenticator app on your phone, such as Google Authenticator, Microsoft Authenticator or 2FAS.</p><label>Your password<input type="password" required autocomplete="current-password"></label><button>Start</button></form>
<form id="b" hidden><p><b>1.</b> On your phone, tap this to add the account:</p><a class="btn plain" id="l">Open my authenticator app</a><p>Or choose "Enter a setup key" in the app and type:</p><p><code id="k"></code></p><p><b>2.</b> Enter the 6-digit code that the app shows.</p><label>Code<input inputmode="numeric" autocomplete="one-time-code" required maxlength="7"></label><button>Turn on</button></form>
<div id="c" hidden><p><b>Two-step sign-in is on.</b> Save these recovery codes somewhere safe. Each one works once if you lose your phone. They are not shown again.</p><ul id="r"></ul><button id="copy" class="plain">Copy the codes</button><button id="done">I have saved them</button></div>
<form id="d" hidden><label>To turn it off, enter a code<input inputmode="numeric" autocomplete="one-time-code" required maxlength="12"></label><button class="plain">Turn off</button></form>
<p id="o" role="status"></p><p><a id="back" href="/">Back</a></p>
<script>var $=function(i){return document.getElementById(i)},next='/';try{var u=new URL(new URLSearchParams(location.search).get('next')||'/',location.origin);if(u.origin===location.origin&&u.pathname.indexOf('/_verixo')!==0)next=u.pathname+u.search}catch(e){}$('back').href=next;
function call(m,p,b){return fetch('/_verixo/api/'+p,{method:m,headers:m==='GET'?{}:{'Content-Type':'application/json'},body:m==='GET'?undefined:JSON.stringify(b||{})}).then(function(r){return r.json().then(function(d){if(!r.ok)throw Error(d.error);return d})})}
function only(i){['a','b','c','d'].forEach(function(x){$(x).hidden=x!==i})}function err(e){$('o').textContent=e.message}
function on(i,f){$(i).onsubmit=function(e){e.preventDefault();$('o').textContent='';f(e.target.querySelector('input').value).catch(err)}}
call('GET','twostep').then(function(d){$('top').textContent=d.user.email+(d.on?'. Two-step sign-in is on.':d.required?'. Your role must set this up before you can continue.':'');if(!d.on)only('a');else if(!d.required)only('d')}).catch(function(e){$('top').textContent=e.message});
on('a',function(v){return call('POST','twostep-start',{password:v}).then(function(d){$('l').href=d.link;$('k').textContent=d.key.replace(/(.{4})/g,'$1 ').trim();only('b')})});
on('b',function(v){return call('POST','twostep-confirm',{code:v}).then(function(d){d.recovery.forEach(function(c){var l=document.createElement('li'),k=document.createElement('code');k.textContent=c;l.append(k);$('r').append(l)});$('copy').onclick=function(){navigator.clipboard.writeText(d.recovery.join('\\n')).then(function(){$('copy').textContent='Copied'},err)};$('done').onclick=function(){location.replace(next)};$('top').textContent='';only('c')})});
on('d',function(v){return call('POST','twostep-off',{code:v}).then(function(){location.reload()})});</script></html>`;
const FORM_SCRIPT = `<script>addEventListener('submit',function(e){var f=e.target;if(!f.matches||!f.matches('form[data-verixo-form]'))return;e.preventDefault();var b=f.querySelector('[type=submit],button:not([type])'),o=f.querySelector('[data-verixo-status]'),d={};if(!o){o=document.createElement('p');o.setAttribute('data-verixo-status','');o.setAttribute('role','status');f.append(o)}new FormData(f).forEach(function(v,k){if(typeof v==='string')d[k]=d[k]?d[k]+', '+v:v});if(b)b.disabled=true;o.textContent='Sending…';fetch('/_verixo/form',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({fields:d,page:location.pathname})}).then(function(r){return r.json().then(function(j){if(!r.ok)throw Error(j.error);o.textContent='Thank you. Your message has been sent.';f.reset()})}).catch(function(x){o.textContent=x&&x.message&&!/fetch|JSON/i.test(x.message)?x.message:'Your message could not be sent. Please try again.'}).finally(function(){if(b)b.disabled=false})})</script>`;
const formHits = new Map();
// A plan that was running when the server restarted is shown as paused.
run("UPDATE plans SET note = 'Paused. Continue whenever you are ready.' WHERE note = '' AND tasks LIKE '%\"done\":true%' AND tasks LIKE '%\"done\":false%'");
// One copy of the database a day, keeping the last 7.
function backup() {
  const dir = path.join(DATA, 'backups'), file = path.join(dir, `verixo-${today()}.db`);
  try {
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    if (!fs.existsSync(file)) { run('VACUUM INTO ?', file); fs.chmodSync(file, 0o600); }
    for (const old of fs.readdirSync(dir).filter((f) => /^verixo-\d{4}-\d\d-\d\d\.db$/.test(f)).sort().slice(0, -7)) fs.unlinkSync(path.join(dir, old));
  } catch (e) { console.error('Backup failed:', e.message); }
}
setTimeout(backup, 5000).unref();
setInterval(backup, 6 * 36e5).unref();
run('DELETE FROM mail_log WHERE created < ?', Date.now() - 2 * 864e5);
setInterval(() => formHits.clear(), 10 * 60000).unref();
async function serveSite(req, res, slug) {
  const site = findSite(slug);
  const reply = (status, type, content, extra = {}) => {
    res.writeHead(status, { 'Content-Type': type + '; charset=utf-8', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'strict-origin-when-cross-origin', 'Cache-Control': 'no-cache', ...(site && site.app ? { 'X-Frame-Options': 'SAMEORIGIN' } : {}), ...extra });
    res.end(req.method === 'HEAD' ? undefined : content);
  };
  const note = (title, words) => `<!doctype html><html lang="en"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${title}</title><body style="font:18px/1.6 system-ui;max-width:32rem;margin:20vh auto;padding:0 24px"><h1>${title}</h1><p>${words}</p>`;
  if (!site) return reply(404, 'text/html', note('Nothing here yet', 'No site is published at this address.'));
  let path_;
  try { path_ = decodeURIComponent(req.url.split('?')[0]).replace(/^\/+/, ''); } catch { return reply(400, 'text/plain', 'Bad request'); }
  if (path_ === '_verixo/sdk.js') return reply(200, 'text/javascript', SDK);
  if (path_ === '_verixo/reset' && site.app) return reply(200, 'text/html', RESET_PAGE, { 'Cache-Control': 'no-store', 'X-Frame-Options': 'DENY' });
  if (path_ === '_verixo/security' && site.app) return reply(200, 'text/html', SECURITY_PAGE, { 'Cache-Control': 'no-store', 'X-Frame-Options': 'DENY' });
  if (path_.startsWith('_verixo/api/')) {
    const json = (status, data, extra) => reply(status, 'application/json', JSON.stringify(data), { 'Cache-Control': 'no-store', ...extra });
    try {
      const { data, headers, file } = await appApi(req, site, path_.slice(12).split('/').filter(Boolean));
      if (file) return sendFile(res, file);
      return json(200, data, headers);
    } catch (e) {
      const known = e instanceof Fail || e instanceof AppError;
      if (!known) console.error(e);
      return json(known ? e.status : 500, { error: known ? e.message : 'Something went wrong. Please try again.', code: known ? e.code : undefined }, e.status === 413 ? { Connection: 'close' } : {});
    }
  }
  if (path_ === '_verixo/form') {
    const json = (status, data) => reply(status, 'application/json', JSON.stringify(data), { 'Cache-Control': 'no-store' });
    try {
      if (req.method !== 'POST' || !/^application\/json/.test(req.headers['content-type'] || '')) throw new Fail(405, 'Not allowed.');
      if (req.headers['sec-fetch-site'] && req.headers['sec-fetch-site'] !== 'same-origin') throw new Fail(403, 'Not allowed.');
      const key = slug + ' ' + ipOf(req), hits = (formHits.get(key) || 0) + 1;
      formHits.set(key, hits);
      if (hits > 5) throw new Fail(429, 'Too many messages. Please try again in 10 minutes.');
      const body = await readBody(req);
      const fields = Object.entries(body.fields && typeof body.fields === 'object' ? body.fields : {})
        .filter(([, v]) => typeof v === 'string' && v.trim()).slice(0, 30).map(([k, v]) => [k.slice(0, 80), v.trim().slice(0, 5000)]);
      if (!fields.length) throw new Fail(400, 'Please fill in the form first.');
      if (get('SELECT COUNT(*) n FROM enquiries WHERE project_id = ? AND created > ?', site.id, Date.now() - 864e5).n >= 200) throw new Fail(429, 'This site cannot take more messages today.');
      run('INSERT INTO enquiries(project_id, fields, page, created) VALUES(?,?,?,?)', site.id, JSON.stringify(fields), String(body.page || '').slice(0, 200), Date.now());
      alertOwner(site.id, slug, fields);
      return json(200, { ok: true });
    } catch (e) {
      if (!(e instanceof Fail)) console.error(e);
      return json(e.status || 500, { error: e instanceof Fail ? e.message : 'Your message could not be sent. Please try again.' });
    }
  }
  if (req.method !== 'GET' && req.method !== 'HEAD') return reply(405, 'text/plain', 'Not allowed');
  const names = [...site.files.keys()];
  const base = path_.replace(/\/+$/, '');
  let hit = [path_, base && base + '.html', base ? base + '/index.html' : 'index.html'].find((n) => n && site.files.has(n));
  if (!hit && !base) hit = names.find((n) => /\.html?$/i.test(n));
  const status = hit ? 200 : 404;
  if (!hit && site.files.has('404.html')) hit = '404.html';
  if (!hit) return reply(404, 'text/html', note('Page not found', '<a href="/">Go to the home page</a>'));
  let content = site.files.get(hit);
  const type = TYPES[hit.split('.').pop().toLowerCase()] || 'text/plain';
  if (type === 'text/html' && /data-verixo-form/.test(content)) content = /<\/body>/i.test(content) ? content.replace(/<\/body>(?![\s\S]*<\/body>)/i, () => FORM_SCRIPT + '</body>') : content + FORM_SCRIPT;
  reply(status, type, content);
}

const server = http.createServer(async (req, res) => {
  const host = String(req.headers.host || '').toLowerCase().split(':')[0];
  if (slugOf(host) && slugOf(host) !== 'www') return serveSite(req, res, slugOf(host)).catch((e) => { console.error(e); if (!res.headersSent) res.writeHead(500); res.end(); });
  const send = (status, data) => {
    if (res.headersSent) return;
    res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'X-Verixo': VERSION });
    res.end(JSON.stringify(data));
  };
  try {
    const parts = req.url.split('?')[0].split('/').filter(Boolean);
    if (parts.shift() !== 'api') throw new Fail(404, 'Not found.');
    const id = parts[0] === 'projects' ? parts[1] : undefined;
    if (id) parts[1] = ':id';
    const key = `${req.method} ${parts.join('/')}`;
    if (!Object.hasOwn(routes, key)) throw new Fail(404, 'Not found.');
    let body = {};
    if (req.method !== 'GET') {
      if (!/^application\/json/.test(req.headers['content-type'] || '')) throw new Fail(415, 'Invalid request.');
      const site = req.headers['sec-fetch-site'];
      if (site && site !== 'same-origin' && site !== 'none') throw new Fail(403, 'Request blocked.');
      body = await readBody(req);
    }
    let u;
    const user = () => (u = u || currentUser(req));
    const out = await routes[key]({ req, res, body, user, query: new URLSearchParams(req.url.split('?')[1] || ''), project: () => ownProject(user(), id) });
    if (out !== undefined) send(200, out);
  } catch (e) {
    if (!(e instanceof Fail)) console.error(e);
    send(e.status || 500, { error: e instanceof Fail ? e.message : 'Something went wrong. Please try again.' });
  }
});
server.requestTimeout = 180000;
server.listen(PORT, '127.0.0.1', () => console.log(`Verixo backend running on port ${PORT}`));
VERIXO_FILE
cat > "$REPO/src/main.jsx" <<'VERIXO_FILE'
import React from 'react'
import ReactDOM from 'react-dom/client'
import App from './App.jsx'
import './verixo.css'

ReactDOM.createRoot(document.getElementById('root')).render(<App />)
VERIXO_FILE
cat > "$REPO/src/App.jsx" <<'VERIXO_FILE'
import React, { useEffect, useMemo, useRef, useState } from 'react'
import { createPreviewApp } from './previewApp.js'
import { buildPage, entryPage, resolvePath } from './preview.js'

const VERSION = '1.11'
async function api(method, path, body) {
  let res
  try {
    res = await fetch('/api/' + path, {
      method,
      headers: method === 'GET' ? {} : { 'Content-Type': 'application/json' },
      body: method === 'GET' ? undefined : JSON.stringify(body || {}),
    })
  } catch { throw new Error('Cannot reach Verixo. Check your connection and try again.') }
  const live = res.headers.get('X-Verixo')
  if (live && live !== VERSION) window.dispatchEvent(new CustomEvent('verixo-update', { detail: live }))
  const data = await res.json().catch(() => null)
  if (!res.ok || !data) {
    const err = new Error((data && data.error) || 'Verixo did not answer properly. Please try again.')
    err.status = res.status
    throw err
  }
  return data
}
const when = (t) => new Date(t).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })
const plural = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`

function Logo() {
  return <span className="logo"><b>VERIXO</b> <i>DEV AI</i></span>
}

function Auth({ onDone, token }) {
  const [mode, setMode] = useState(token ? 'reset' : 'login')
  const [error, setError] = useState('')
  const [sent, setSent] = useState(false)
  const [busy, setBusy] = useState(false)
  const go = (m) => { setMode(m); setError(''); setSent(false) }
  const submit = async (e) => {
    e.preventDefault()
    setBusy(true); setError('')
    const data = Object.fromEntries(new FormData(e.target))
    try {
      if (mode === 'forgot') { await api('POST', 'forgot', data); setSent(true); setBusy(false) }
      else onDone(await api('POST', mode, mode === 'reset' ? { ...data, token } : data))
    } catch (err) { setError(err.message); setBusy(false) }
  }
  const text = { login: ['Sign in', 'Sign in'], signup: ['Create your account', 'Create account'], forgot: ['Reset your password', 'Email me a link'], reset: ['Choose a new password', 'Save and sign in'] }[mode]
  return (
    <main className="auth">
      <section className="pitch">
        <Logo />
        <h1>Describe it. Build it. Own it.</h1>
        <p>Tell Verixo what you need. It plans the work, writes the files, shows you the result and puts it online.</p>
      </section>
      <form className="panel" onSubmit={submit} key={mode}>
        <h2>{text[0]}</h2>
        {mode === 'signup' && <label>Name<input name="name" autoComplete="name" required maxLength={80} /></label>}
        {mode !== 'reset' && <label>Email<input name="email" type="email" autoComplete="email" required /></label>}
        {mode !== 'forgot' && <label>{mode === 'reset' ? 'New password' : 'Password'}<input name="password" type="password" autoComplete={mode === 'login' ? 'current-password' : 'new-password'} minLength={mode === 'login' ? undefined : 10} required /></label>}
        {(mode === 'signup' || mode === 'reset') && <small>At least 10 characters.</small>}
        {mode === 'signup' && <label>Invite code<input name="code" autoComplete="off" autoCapitalize="none" required /></label>}
        {error && <p className="error" role="alert">{error}</p>}
        {sent && <p role="status">If that email has an account, a link is on its way. It expires in 1 hour. Check your spam folder too.</p>}
        <button className="primary" disabled={busy || sent}>{busy ? 'One moment…' : text[1]}</button>
        {mode === 'login' && <button type="button" className="link" onClick={() => go('forgot')}>Forgot your password?</button>}
        <button type="button" className="link" onClick={() => go(mode === 'login' ? 'signup' : 'login')}>{mode === 'login' ? 'I have an invite code' : mode === 'signup' ? 'I already have an account' : 'Back to sign in'}</button>
      </form>
    </main>
  )
}

function Account({ me, onMe, onFail, onBack }) {
  const [busy, setBusy] = useState(false)
  const [mail, setMail] = useState('')
  const [paid, setPaid] = useState(() => window.location.hash === '#account=paid')
  const b = me.billing, owner = me.plan === 'owner'
  const active = ['active', 'trialing', 'past_due'].includes(b.status)
  useEffect(() => {
    if (!paid) return
    if (active) return
    let tries = 0
    const timer = setInterval(async () => {
      if (++tries > 15) return clearInterval(timer)
      try { onMe(await api('GET', 'me')) } catch { /* try again */ }
    }, 2000)
    return () => clearInterval(timer)
  }, [paid, active])
  const leave = async (path) => { setBusy(true); try { window.location.href = (await api('POST', path)).url } catch (e) { onFail(e); setBusy(false) } }
  const test = async () => { setBusy(true); setMail(''); try { await api('POST', 'test-email'); setMail(`Sent to ${me.email}. Check your inbox and spam folder.`) } catch (e) { onFail(e) } setBusy(false) }
  const day = new Date(b.until).toLocaleDateString(undefined, { day: 'numeric', month: 'long', year: 'numeric' })
  return (
    <main className="home account">
      <div className="top"><h1>Your account</h1><button onClick={onBack}>Projects</button></div>
      {paid && <p className="notice" role="status">{active ? 'Payment received. Thank you.' : 'Confirming your payment. This usually takes a few seconds…'} <button className="link" onClick={() => setPaid(false)}>Close</button></p>}
      <section className="panel">
        <h2>{{ owner: 'Owner', pro: 'Verixo Pro', free: 'Free plan' }[me.plan]}</h2>
        <p className="muted">{me.email}</p>
        <p>{me.used} of {me.limit} AI builds used this month</p>
        <progress value={Math.min(me.used, me.limit)} max={me.limit} aria-label="Builds used this month" />
        {active && <p className="muted">{b.status === 'past_due' ? 'Your last payment failed. Please update your card.' : b.ending ? `Your subscription ends on ${day}.` : `Renews on ${day}.`}</p>}
        {active && <button onClick={() => leave('portal')} disabled={busy}>Manage or cancel subscription</button>}
      </section>
      {b.ready && !active && (!owner || b.test) && (
        <section className="panel">
          <h2>Verixo Pro</h2>
          <p className="price">£{b.price} <span className="muted">a month</span></p>
          <ul className="ticks"><li>{b.builds} AI builds a month</li><li>{b.sites} live sites</li><li>Cancel at any time</li></ul>
          <button className="primary" onClick={() => leave('checkout')} disabled={busy}>{owner ? 'Try the test checkout' : 'Upgrade to Pro'}</button>
          <small>{b.test ? 'Payments are in test mode. No real money is taken.' : `£${b.price} is charged today and then every month until you cancel. Payment is handled by Stripe.`}</small>
        </section>
      )}
      {owner && (
        <section className="panel">
          <h2>Running Verixo</h2>
          <dl>
            <div><dt>Estimated AI cost this month</dt><dd>{me.costs.since ? `$${me.costs.usd.toFixed(2)}${me.costs.builds ? ` over ${me.costs.builds} requests, about $${(me.costs.usd / me.costs.builds).toFixed(2)} each` : ''}` : 'Counting starts with your next build'}</dd></div>
            <div><dt>Email</dt><dd>{me.email_ready ? 'On' : 'Not set up'}</dd></div>
            <div><dt>Payments</dt><dd>{!b.ready ? 'Not set up' : b.test ? 'Test mode' : 'Live'}</dd></div>
          </dl>
          {me.costs.since > 0 && <small>An estimate from list prices{me.costs.unknown ? ', and some models are not included' : ''}. OpenAI's usage page has the exact figure.</small>}
          {me.email_ready && <button onClick={test} disabled={busy}>Send me a test email</button>}
          {mail && <p role="status">{mail}</p>}
        </section>
      )}
    </main>
  )
}

function Projects({ me, onOpen, onFail }) {
  const [list, setList] = useState(null)
  const [text, setText] = useState('')
  const [busy, setBusy] = useState(false)
  const box = useRef(null)
  useEffect(() => { api('GET', 'projects').then(setList).catch((e) => { setList([]); onFail(e) }) }, [])
  const start = async (how) => {
    if (!text.trim()) return box.current.focus()
    setBusy(true)
    try {
      const { id } = await api('POST', 'projects')
      try { await api('POST', `projects/${id}/${how}`, { prompt: text }) }
      catch (err) { api('DELETE', 'projects/' + id).catch(() => {}); throw err }
      onOpen(id)
    } catch (err) { onFail(err); setBusy(false) }
  }
  const rename = async (p) => {
    const name = window.prompt('Project name', p.name)
    if (!name || !name.trim() || name.trim() === p.name) return
    try { const n = await api('PATCH', 'projects/' + p.id, { name }); setList((l) => l.map((x) => (x.id === p.id ? { ...x, name: n.name } : x))) } catch (err) { onFail(err) }
  }
  const remove = async (p) => {
    if (!window.confirm(`Delete "${p.name}"${p.slug ? ', its live website and its enquiries' : ' and all its files'}? This cannot be undone.`)) return
    try { await api('DELETE', 'projects/' + p.id); setList((l) => l.filter((x) => x.id !== p.id)) } catch (err) { onFail(err) }
  }
  if (!list) return <main className="home"><p className="muted">Loading…</p></main>
  return (
    <main className="home">
      {list.length > 0 && <>
        <div className="top"><h1>Your projects</h1><button onClick={() => { box.current.scrollIntoView({ behavior: 'smooth', block: 'center' }); box.current.focus({ preventScroll: true }) }}>New project</button></div>
        <ul className="cards">
          {list.map((p) => (
            <li key={p.id}>
              <strong>{p.name}</strong>
              <span>{plural(p.files, 'file')} · Updated {when(p.updated)}</span>
              {p.url && <a href={p.url} target="_blank" rel="noreferrer">{p.url.replace('https://', '')}</a>}
              <div className="row">
                <button className="primary" onClick={() => onOpen(p.id)}>Open{p.unread > 0 ? ` · ${p.unread} new` : ''}</button>
                <button onClick={() => rename(p)} aria-label={'Rename ' + p.name}>Rename</button>
                <button className="link danger" onClick={() => remove(p)} aria-label={'Delete ' + p.name}>Delete</button>
              </div>
            </li>
          ))}
        </ul>
      </>}
      <form className="panel start" onSubmit={(e) => { e.preventDefault(); start('build') }}>
        <label><span className="ask-title">{list.length ? 'Start a new project' : 'What do you want to build?'}</span>
          <textarea ref={box} rows={4} maxLength={8000} required value={text} onChange={(e) => setText(e.target.value)} placeholder="For example: a booking system for a hair salon, where customers sign in, choose a time and the owner manages every booking" /></label>
        <button className="primary" disabled={busy || !text.trim()}>{busy ? 'Starting…' : 'Create and build'}</button>
        <button type="button" disabled={busy || !text.trim()} onClick={() => start('plan')}>Plan a larger project first</button>
        <small>{list.length > 0 && 'To change something you already have, open it above. '}{Math.max(0, me.limit - me.used)} of {me.limit} AI builds left this month.</small>
      </form>
    </main>
  )
}

function Publish({ project, me, busy, act, onFail }) {
  const { site, domain, unread } = project
  const [slug, setSlug] = useState(site ? site.slug : project.name.toLowerCase().normalize('NFKD').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40).replace(/-+$/, ''))
  const [list, setList] = useState(null)
  const [copied, setCopied] = useState(false)
  const load = () => api('GET', `projects/${project.id}/enquiries`).then(setList).catch(onFail)
  useEffect(() => { load().then(() => { if (unread) act('POST', 'seen') }) }, [])
  const ready = project.files.some((f) => /\.html?$/i.test(f.path))
  const publish = async (e) => {
    e.preventDefault()
    if (project.unfinished.length && !window.confirm(`These pages still seem to have placeholder or example details: ${project.unfinished.join(', ')}. Publish anyway?`)) return
    if (site && slug !== site.slug && !window.confirm(`The old address, ${site.slug}.${domain}, will stop working. Change it?`)) return
    act('POST', 'publish', { slug })
  }
  const copy = async () => { try { await navigator.clipboard.writeText(site.url); setCopied(true); setTimeout(() => setCopied(false), 2000) } catch { window.prompt('Copy this address', site.url) } }
  const remove = async (id) => { if (window.confirm('Delete this enquiry? This cannot be undone.') && (await act('DELETE', 'enquiries', { id }))) load() }
  return (
    <div className="publish">
      <form className="panel" onSubmit={publish}>
        <h2>{site ? 'Your site is live' : 'Publish your site'}</h2>
        {site ? <>
          <a className="live" href={site.url} target="_blank" rel="noreferrer">{site.url.replace('https://', '')}</a>
          <p className="muted">{site.changed ? 'You have changes that visitors cannot see yet.' : `Up to date. Published ${when(site.published)}.`}</p>
          <div className="row"><a className="button" href={site.url} target="_blank" rel="noreferrer">Visit</a><button type="button" onClick={copy}>{copied ? 'Copied' : 'Copy link'}</button></div>
        </> : <p className="muted">Anyone with the address will be able to see it. You can take it down at any time.</p>}
        <label>Address<span className="address"><input value={slug} onChange={(e) => setSlug(e.target.value.toLowerCase())} autoCapitalize="none" autoCorrect="off" spellCheck={false} maxLength={40} required /><span>.{domain}</span></span></label>
        {project.unfinished.length > 0 && <p className="warn">Check these pages for placeholder or example details: {project.unfinished.join(', ')}</p>}
        <button className="primary" disabled={busy || !ready || (site && !site.changed && slug === site.slug)}>{!site ? 'Publish' : slug !== site.slug ? 'Change address' : 'Publish changes'}</button>
        {!ready && <small>Build a page first.</small>}
        {site && <button type="button" className="link danger" disabled={busy} onClick={() => window.confirm('Take this site offline? Your project and enquiries stay saved.') && act('DELETE', 'publish')}>Unpublish</button>}
      </form>
      <section>
        <div className="top"><h2>Enquiries</h2><button onClick={load}>Refresh</button></div>
        <p className="muted">{me.email_ready ? `New enquiries are also emailed to ${me.email}.` : 'Check here for new messages.'}</p>
        {list && !list.length && <p className="muted">Messages sent through your site's contact form appear here. If your site has no form, ask Verixo to add one, then publish.</p>}
        <ul className="inbox">{(list || []).map((e) => (
          <li key={e.id} className={e.seen ? '' : 'new'}>
            <span className="muted">{when(e.created)} · {e.page}{e.seen ? '' : ' · New'}</span>
            <dl>{e.fields.map(([k, v], i) => <div key={i}><dt>{k.replace(/[_-]+/g, ' ')}</dt><dd>{/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(v) ? <a href={'mailto:' + v}>{v}</a> : v}</dd></div>)}</dl>
            <button className="link danger" onClick={() => remove(e.id)}>Delete</button>
          </li>))}
        </ul>
      </section>
    </div>
  )
}

const STAGES = { planning: 'Making a plan', reading: 'Reading your project', start: 'Designing and writing the first files', pages: 'Writing the other pages, all at once', fixing: 'Checking and fixing', checking: 'Checking that the work is really there' }
function Progress({ project, onPreview }) {
  const p = project.progress
  const ready = p && p.files.some((f) => f.done && /\.html?$/i.test(f.path))
  return (
    <div className="msg assistant">
      <p className="working">{p ? STAGES[p.stage] : 'Starting'}{p ? ` · ${Math.floor(p.seconds / 60)}:${String(p.seconds % 60).padStart(2, '0')}` : ''}</p>
      {p && p.files.length > 0 && <ul className="steps">{p.files.map((f) => <li key={f.path} className={f.done ? 'done' : ''}>{f.path}<span>{f.done ? 'Ready' : 'Writing…'}</span></li>)}</ul>}
      {ready ? <button onClick={onPreview}>See it now</button> : <small>You can leave this page and come back.</small>}
    </div>
  )
}

function Plan({ project, busy, act, onRun, onCheck }) {
  const { plan, progress } = project
  const [edit, setEdit] = useState(null)
  const left = plan.tasks.filter((t) => !t.done), done = plan.tasks.length - left.length
  const running = busy && progress && progress.task !== undefined
  const change = (i, key, value) => setEdit(edit.map((t, n) => (n === i ? { ...t, [key]: value } : t)))
  const save = async () => { if (await act('PUT', 'plan', { tasks: edit })) setEdit(null) }
  if (edit) return (
    <div className="plan">
      <h2>Edit the plan</h2>
      {edit.map((t, i) => (
        <fieldset key={i}><legend>Task {done + i + 1}</legend>
          <input aria-label="Task title" value={t.title} maxLength={120} onChange={(e) => change(i, 'title', e.target.value)} />
          <textarea aria-label="Task details" rows={4} maxLength={3000} value={t.detail} onChange={(e) => change(i, 'detail', e.target.value)} />
          <div className="row">
            <button disabled={!i} onClick={() => { const l = [...edit]; [l[i - 1], l[i]] = [l[i], l[i - 1]]; setEdit(l) }}>Move up</button>
            <button className="link danger" onClick={() => setEdit(edit.filter((_, n) => n !== i))}>Remove</button>
          </div>
        </fieldset>))}
      <div className="row"><button onClick={() => setEdit([...edit, { title: '', detail: '' }])}>Add task</button><button onClick={() => setEdit(null)}>Cancel</button><button className="primary" disabled={busy} onClick={save}>Save plan</button></div>
    </div>
  )
  return (
    <div className="plan">
      <h2>{left.length ? 'Your plan' : 'Plan finished'}</h2>
      <p className="muted">{plan.summary}</p>
      <ol>{plan.tasks.map((t, i) => {
        const now = running && progress.task === i
        return <li key={i} className={t.done ? 'done' : now ? 'now' : ''}><details><summary>{t.title}<span>{t.done ? 'Done' : now ? 'Building…' : ''}</span></summary><p>{t.detail}</p></details>{t.done && t.limits?.length > 0 && <p className="limits"><b>Not possible in Verixo yet:</b> {t.limits.join(' ')}</p>}</li>
      })}</ol>
      {plan.note && !busy && <p className="warn">{plan.note}</p>}
      {running ? <button disabled={progress.stopping} onClick={() => act('POST', 'plan-stop')}>{progress.stopping ? 'Stopping after this task' : 'Stop after this task'}</button>
        : left.length > 0 && <>
          <button className="primary" disabled={busy} onClick={() => onRun(false)}>{done ? 'Continue' : 'Build all'} · {plural(left.length, 'build')}</button>
          <div className="row"><button disabled={busy} onClick={() => onRun(true)}>Next task only</button><button disabled={busy} onClick={() => setEdit(left.map(({ title, detail }) => ({ title, detail })))}>Edit</button></div>
        </>}
      {!running && done > 0 && <button disabled={busy} onClick={onCheck}>Check finished tasks · 1 build</button>}
      {!running && <button className="link danger" disabled={busy} onClick={() => window.confirm('Remove this plan? Everything already built stays.') && act('DELETE', 'plan')}>Remove plan</button>}
    </div>
  )
}

function Chat({ project, busy, act, onBuild, onRun, onCheck, onPreview }) {
  const [text, setText] = useState('')
  const end = useRef(null)
  useEffect(() => { end.current?.scrollIntoView({ block: 'end' }) }, [project.messages.length, busy, project.progress?.files.length])
  const send = async (how) => {
    if (!text.trim() || busy) return
    if (how === 'plan' && project.plan?.tasks.some((t) => !t.done) && !window.confirm('This replaces your current plan. Continue?')) return
    if (await onBuild(text.trim(), how)) setText('')
  }
  return (
    <div className="chat">
      <div className="log" aria-live="polite">
        {!project.messages.length && !busy && <div className="empty"><p>What should Verixo build?</p><p className="muted">Build makes it straight away. Plan first splits a larger project into tasks you approve.</p></div>}
        {project.messages.map((m) => <p key={m.id} className={'msg ' + m.role}>{m.content}</p>)}
        {project.plan && !(busy && project.progress?.stage === 'planning') && <Plan key={project.plan.goal + project.plan.tasks.length} project={project} busy={busy} act={act} onRun={onRun} onCheck={onCheck} />}
        {busy && <Progress project={project} onPreview={onPreview} />}
        <div ref={end} />
      </div>
      <form className="ask" onSubmit={(e) => { e.preventDefault(); send('build') }}>
        <textarea aria-label="Describe what to build or change" placeholder="Describe what to build or change" rows={2} maxLength={8000} value={text} onChange={(e) => setText(e.target.value)} />
        <div className="row"><button type="button" disabled={busy || !text.trim()} onClick={() => send('plan')}>Plan first</button><button className="primary" disabled={busy || !text.trim()}>{busy ? 'Building…' : 'Build'}</button></div>
      </form>
    </div>
  )
}

const title = (s) => s.replace(/([A-Z])/g, ' $1').replace(/_/g, ' ').replace(/^./, (c) => c.toUpperCase())

function Preview({ files }) {
  const [at, setAt] = useState({ page: '', query: '' })
  const [turn, setTurn] = useState(0)
  const frame = useRef(null)
  const app = useRef(null)
  if (!app.current) app.current = createPreviewApp()
  const source = files.find((f) => f.path === 'verixo.json')?.content
  const manifest = useMemo(() => app.current.load(source), [source])
  const [role, setRole] = useState('')
  const current = files.some((f) => f.path === at.page) ? at.page : entryPage(files)
  const html = useMemo(() => buildPage(files, current, at.query), [files, current, at.query])
  const pages = files.filter((f) => /\.html?$/i.test(f.path))
  useEffect(() => {
    const listen = (e) => {
      const d = e.data
      if (e.source !== frame.current?.contentWindow || !d) return
      if (d.verixo === 'open') {
        const href = String(d.href), to = resolvePath(current, href)
        const hit = files.find((f) => f.path === to || f.path === to + '.html' || f.path === (to ? to + '/' : '') + 'index.html')
        if (hit) { setAt({ page: hit.path, query: (/\?[^#]*/.exec(href) || [''])[0] }); setTurn((n) => n + 1) }
      }
      if (d.verixo === 'call') {
        let reply
        try { reply = { data: JSON.parse(JSON.stringify(app.current.call(String(d.method), String(d.path), d.body) ?? null)) } }
        catch (err) { reply = { error: err.status ? err.message : 'Something went wrong. Please try again.', status: err.status || 500 } }
        setRole(app.current.role())
        e.source.postMessage({ verixo: 'reply', id: d.id, ...reply }, '*')
      }
    }
    window.addEventListener('message', listen)
    return () => window.removeEventListener('message', listen)
  }, [files, current])
  if (!html) return <p className="empty">The preview appears here once the project has an HTML page.</p>
  return (
    <div className="preview">
      {pages.length > 1 && (
        <select aria-label="Page to preview" value={current} onChange={(e) => { setAt({ page: e.target.value, query: '' }); setTurn((n) => n + 1) }}>
          {pages.map((f) => <option key={f.path}>{f.path}</option>)}
        </select>
      )}
      {manifest && (
        <label className="as"><span>Preview as</span>
          <select value={role} onChange={(e) => { app.current.as(e.target.value); setRole(e.target.value); setTurn((n) => n + 1) }}>
            <option value="">Visitor</option>
            {manifest.roles.map((r) => <option key={r} value={r}>{title(r)}</option>)}
          </select><small>Test data only</small>
        </label>
      )}
      <iframe key={turn} ref={frame} title="Live preview" srcDoc={html} sandbox="allow-scripts allow-forms allow-modals" />
    </div>
  )
}

const cell = (v) => (v === null || v === undefined ? '' : Array.isArray(v) ? v.join(', ') : String(v))
function csv(rows) {
  // A leading apostrophe stops spreadsheets from running a cell as a formula.
  const safe = (v) => { let t = cell(v); if (/^[=+\-@\t\r]/.test(t) && !/^-?\d+(\.\d+)?$/.test(t)) t = "'" + t; return '"' + t.replace(/"/g, '""') + '"' }
  return rows.map((r) => r.map(safe).join(',')).join('\r\n')
}
function Data({ project, me, onFail }) {
  const [app, setApp] = useState(null)
  const [open, setOpen] = useState('members')
  const [rows, setRows] = useState(null)
  const [log, setLog] = useState(null)
  const base = `projects/${project.id}`
  const load = () => api('GET', `${base}/app`).then(setApp).catch(onFail)
  const loadRows = () => {
    setRows(null)
    if (open === '*activity') api('GET', `${base}/activity`).then((d) => { setLog(d); setRows([]) }).catch(onFail)
    else if (open !== 'members') api('GET', `${base}/records?collection=${encodeURIComponent(open)}`).then(setRows).catch(onFail)
  }
  const older = () => api('GET', `${base}/activity?before=${log.items[log.items.length - 1].id}`).then((d) => setLog({ intact: d.intact, items: [...log.items, ...d.items], end: d.items.length < 100 })).catch(onFail)
  useEffect(() => { load() }, [])
  useEffect(loadRows, [open])
  if (!app) return <p className="empty">Loading…</p>
  const names = Object.fromEntries(app.members.map((m) => [m.id, m.name]))
  const col = app.collections.find((c) => c.name === open)
  const value = (f, v, r) => (f.type === 'file' ? (v ? r?.files?.[v] || 'File' : '') : f.type === 'user' ? names[v] || cell(v) : f.type === 'users' ? (v || []).map((x) => names[x] || x).join(', ') : f.type === 'boolean' && v !== null && v !== undefined ? (v ? 'Yes' : 'No') : cell(v))
  const change = async (method, path, body, question) => { if (question && !window.confirm(question)) return; try { await api(method, `${base}/${path}`, body); await load(); loadRows() } catch (e) { onFail(e) } }
  const download = () => {
    const data = open === 'members' ? [['Name', 'Email', 'Role', 'Joined'], ...app.members.map((m) => [m.name, m.email, m.role, new Date(m.created).toISOString()])]
      : [['Id', 'Created by', 'Created', ...col.fields.map((f) => title(f.key))], ...rows.map((r) => [r.id, r.owner, new Date(r.created).toISOString(), ...col.fields.map((f) => value(f, r.data[f.key], r))])]
    const url = URL.createObjectURL(new Blob(['\ufeff' + csv(data)], { type: 'text/csv' })), a = document.createElement('a')
    a.href = url; a.download = `${open}.csv`; a.click(); setTimeout(() => URL.revokeObjectURL(url), 1000)
  }
  return (
    <div className="publish data">
      {app.errors.length > 0 && <p className="warn">The app settings need fixing: {app.errors[0]} Ask Verixo to fix them.</p>}
      {!project.site && <p className="notice">Members and records appear here once the app is published and people use it. Preview uses separate test data.</p>}
      <div className="row"><select aria-label="What to show" value={open} onChange={(e) => { setRows(null); setLog(null); setOpen(e.target.value) }}>
        <option value="members">Members ({app.members.length})</option>
        {app.collections.map((c) => <option key={c.name} value={c.name}>{title(c.name)} ({c.count})</option>)}
        <option value="*activity">Activity log</option>
      </select><button onClick={() => { load(); loadRows() }}>Refresh</button>{open !== '*activity' && <button onClick={download} disabled={open === 'members' ? !app.members.length : !rows?.length}>Download CSV</button>}</div>
      {open === 'members' ? <>
        <p className="muted">{app.managers?.length ? `To run the app yourself, sign up on the live site, then set your role to ${app.managers.join(' or ')} here.` : 'Change what each member can do by changing their role.'}</p>
        {!app.members.length && <p className="muted">No members yet.</p>}
        <ul className="inbox">{app.members.map((m) => <li key={m.id}><strong>{m.name}</strong><div className="muted">{m.email} · Joined {when(m.created)}{m.twoStep ? ' · Two-step on' : ''}</div>
          <div className="row"><select aria-label={`Role for ${m.name}`} value={m.role} onChange={(e) => change('PATCH', 'member', { id: m.id, role: e.target.value }, `Change ${m.name} to ${title(e.target.value)}?`)}>
            {!app.roles.includes(m.role) && <option>{m.role}</option>}{app.roles.map((r) => <option key={r} value={r}>{title(r)}</option>)}</select>
          {m.twoStep && <button className="link" onClick={() => change('DELETE', 'twostep', { id: m.id }, `Reset two-step sign-in for ${m.name}? Only do this if you are sure it is really them asking. They will be signed out and must set it up again if their role needs it.`)}>Reset two-step</button>}
          <button className="link danger" onClick={() => change('DELETE', 'member', { id: m.id }, `Remove ${m.name}'s account? Records they created stay. This cannot be undone.`)}>Remove</button></div></li>)}</ul>
      </> : !rows || (open === '*activity' && !log) ? <p className="muted">Loading…</p> : open === '*activity' ? <>
        {log.intact ? <p className="muted">Written by the server. Nobody can edit it from the app or from Verixo.</p> : <p className="warn">Part of this log no longer matches its fingerprint. Someone may have changed the database directly.</p>}
        {!log.items.length && <p className="muted">Nothing has happened on the live site yet.</p>}
        <ul className="inbox">{log.items.map((l) => <li key={l.id}><strong>{l.name}</strong> <span className="muted">{l.role !== l.name.toLowerCase() ? `${title(l.role)} · ` : ''}{when(l.at)}</span><div>{title(l.action)}: {title(l.area)}{l.detail ? ` (${l.detail})` : ''}</div></li>)}</ul>
        {log.items.length >= 100 && !log.end && <button onClick={older}>Show older</button>}
      </> : <>
        {!rows.length && <p className="muted">No records yet.</p>}
        {rows.length > 200 && <p className="muted">Showing the newest 200. Download the CSV for up to 5,000.</p>}
        <ul className="inbox">{rows.slice(0, 200).map((r) => <li key={r.id}><span className="muted">{when(r.created)}{r.owner ? ` · ${r.owner}` : ''}</span>
          <dl>{col.fields.map((f) => <div key={f.key}><dt>{title(f.key)}</dt><dd>{f.type === 'file' && r.data[f.key] ? <a href={`/api/${base}/file?id=${encodeURIComponent(r.data[f.key])}`} target="_blank" rel="noopener">{value(f, r.data[f.key], r)}</a> : value(f, r.data[f.key], r) || '–'}</dd></div>)}</dl>
          <button className="link danger" onClick={() => change('DELETE', 'records', { id: r.id }, 'Delete this record? This cannot be undone.')}>Delete</button></li>)}</ul>
      </>}
    </div>
  )
}

function Files({ project, busy, act }) {
  const [open, setOpen] = useState('')
  const [draft, setDraft] = useState('')
  const file = project.files.find((f) => f.path === open) || project.files[0]
  useEffect(() => { setDraft(file ? file.content : '') }, [file?.path, file?.content])
  const dirty = file && draft !== file.content
  const leave = () => !dirty || window.confirm('Discard your unsaved changes?')
  const add = async () => {
    const path = leave() && window.prompt('New file name, for example about.html')
    if (!path) return
    if (project.files.some((f) => f.path === path.trim())) return setOpen(path.trim())
    if (await act('PUT', 'file', { path, content: '' })) setOpen(path.trim())
  }
  return (
    <div className="files">
      <div className="bar">
        <select aria-label="File" value={file ? file.path : ''} onChange={(e) => leave() && setOpen(e.target.value)}>
          {!file && <option value="">No files yet</option>}
          {project.files.map((f) => <option key={f.path}>{f.path}</option>)}
        </select>
        <button onClick={add} disabled={busy}>New</button>
        {file && <a className="button" href={`/api/projects/${project.id}/zip`}>Download</a>}
        {file && <button disabled={busy} onClick={() => window.confirm(`Delete ${file.path}? You can bring it back from History.`) && act('DELETE', 'file', { path: file.path })}>Delete</button>}
        {file && <button className="primary" disabled={busy || !dirty} onClick={() => act('PUT', 'file', { path: file.path, content: draft })}>Save</button>}
      </div>
      {file ? <textarea className="code" aria-label={'Contents of ' + file.path} spellCheck={false} autoCapitalize="none" autoCorrect="off" value={draft} onChange={(e) => setDraft(e.target.value)} />
        : <p className="empty">Files appear here after your first build.</p>}
    </div>
  )
}

function History({ project, busy, act }) {
  if (!project.versions.length) return <p className="empty">Verixo saves a version before every change. They will be listed here.</p>
  return (
    <ul className="history">
      {project.versions.map((v) => (
        <li key={v.id}>
          <div><strong>{v.label}</strong><span className="muted">{when(v.created)}</span></div>
          <button disabled={busy} onClick={() => act('POST', 'restore', { version: v.id })}>Restore</button>
        </li>
      ))}
    </ul>
  )
}

function Workspace({ id, me, onBack, onMe, onFail }) {
  const [project, setProject] = useState(null)
  const [tab, setTab] = useState('chat')
  const [sending, setSending] = useState(false)
  useEffect(() => { api('GET', 'projects/' + id).then(setProject).catch((e) => { onFail(e); onBack() }) }, [id])
  // While Verixo builds, check for the result every few seconds. A dropped connection just tries again.
  const running = project?.building
  useEffect(() => {
    if (!running) return
    const timer = setInterval(async () => {
      try {
        const next = await api('GET', 'projects/' + id)
        setProject(next)
        if (next.building) return
        clearInterval(timer); onMe(await api('GET', 'me'))
      } catch (e) { if (e.status) { clearInterval(timer); onFail(e) } }
    }, 2000)
    return () => clearInterval(timer)
  }, [running, id])
  if (!project) return <main className="home"><p className="muted">Loading…</p></main>
  const act = async (method, action, body) => {
    setSending(true)
    try { setProject(await api(method, `projects/${id}/${action}`, body)); return true }
    catch (e) { onFail(e); return false } finally { setSending(false) }
  }
  const build = async (prompt, how = 'build', more) => {
    setSending(true)
    try {
      const out = await api('POST', `projects/${id}/${how}`, more || { prompt })
      setProject(out.project); onMe(out.me)
      return true
    } catch (e) { onFail(e); return false } finally { setSending(false) }
  }
  const busy = sending || project.building
  const tabs = [['chat', 'Build'], ['preview', 'Preview'], ['files', 'Files'], ...(project.app ? [['data', 'Data']] : []), ['history', 'History']]
  return (
    <main className={'work show-' + tab}>
      <div className="bar title">
        <button onClick={onBack}>Projects</button>
        <h1>{project.name}</h1>
        <button className="primary" onClick={() => setTab('publish')}>{project.unread ? `${project.unread} new` : project.site ? (project.site.changed ? 'Update' : 'Live') : 'Publish'}</button>
      </div>
      <nav className="tabs">
        {tabs.map(([key, label]) => <button key={key} className={'t-' + key} aria-current={tab === key} onClick={() => setTab(key)}>{label}</button>)}
      </nav>
      <section className="left"><Chat project={project} busy={busy} act={act} onBuild={build} onRun={(only) => build('', 'plan-run', { only })} onCheck={() => build('', 'plan-check', {})} onPreview={() => setTab('preview')} /></section>
      <section className="right">
        <div hidden={tab !== 'preview' && tab !== 'chat'}><Preview files={project.files} /></div>
        <div hidden={tab !== 'files'}><Files project={project} busy={busy} act={act} /></div>
        {tab === 'publish' && <div><Publish project={project} me={me} busy={busy} act={act} onFail={onFail} /></div>}
        {tab === 'data' && project.app && <div><Data project={project} me={me} onFail={onFail} /></div>}
        <div hidden={tab !== 'history'}><History project={project} busy={busy} act={act} /></div>
      </section>
    </main>
  )
}

export default function App() {
  const [me, setMe] = useState(undefined)
  const [open, setOpen] = useState(() => window.location.hash.slice(1))
  const [error, setError] = useState('')
  const [update, setUpdate] = useState('')
  useEffect(() => { const f = (e) => setUpdate(e.detail); window.addEventListener('verixo-update', f); return () => window.removeEventListener('verixo-update', f) }, [])
  useEffect(() => { api('GET', 'me').then(setMe).catch((e) => { setMe(null); if (e.status !== 401) setError(e.message) }) }, [])
  useEffect(() => {
    const sync = () => setOpen(window.location.hash.slice(1))
    window.addEventListener('hashchange', sync)
    return () => window.removeEventListener('hashchange', sync)
  }, [])
  const token = (/^reset=([a-f0-9]{64})$/.exec(open) || [])[1]
  const go = (id) => { window.location.hash = id; setOpen(id) }
  const fail = (e) => { if (e.status === 401) setMe(null); setError(e.message) }
  const signOut = async () => { try { await api('POST', 'logout'); go(''); setMe(null) } catch (e) { fail(e) } }
  return (
    <>
      {update && <div className="update" role="status"><span>Verixo has been updated.</span><button onClick={() => { window.location.href = `/?v=${encodeURIComponent(update)}-${Date.now()}${window.location.hash}` }}>Load the new version</button></div>}
      {error && <div className="toast" role="alert"><span>{error}</span><button onClick={() => setError('')}>Close</button></div>}
      {me === undefined && <p className="empty">Loading…</p>}
      {me !== undefined && (token || me === null) && <Auth key={token || 'auth'} token={token} onDone={(u) => { setError(''); if (token) go(''); setMe(u) }} />}
      {me && !token && (
        <div className="app">
          <header><Logo /><button className="link who" onClick={() => go('account')} aria-label="Your account">{me.name}</button><button className="link" onClick={signOut}>Sign out</button></header>
          {/^account/.test(open) ? <Account me={me} onMe={setMe} onFail={fail} onBack={() => go('')} /> : open ? <Workspace key={open} id={open} me={me} onBack={() => go('')} onMe={setMe} onFail={fail} /> : <Projects me={me} onOpen={go} onFail={fail} />}
        </div>
      )}
    </>
  )
}
VERIXO_FILE
cat > "$REPO/src/preview.js" <<'VERIXO_FILE'
import { SDK } from './engine.mjs'
// Turns a project's files into one page that can run inside the sandboxed preview.
const LINKS = `<script>addEventListener('click',function(e){if(e.defaultPrevented)return;var a=e.target.closest&&e.target.closest('a[href]');if(!a)return;var h=a.getAttribute('href');if(h[0]==='#'){e.preventDefault();var t=h.length>1&&document.getElementById(h.slice(1));t?t.scrollIntoView({behavior:'smooth'}):scrollTo(0,0);return}if(/^[a-z]+:|^\\/\\//i.test(h))return;e.preventDefault();parent.postMessage({verixo:'open',href:h},'*')});addEventListener('submit',function(e){var f=e.target;if(!f.matches('form[data-verixo-form]'))return;e.preventDefault();var o=f.querySelector('[data-verixo-status]');if(!o){o=document.createElement('p');o.setAttribute('data-verixo-status','');f.append(o)}o.textContent='This is a preview. Messages are sent once the site is published.'})</script>`

export function resolvePath(from, href) {
  const clean = href.split(/[?#]/)[0]
  const out = clean.startsWith('/') ? [] : from.split('/').slice(0, -1)
  for (const part of clean.split('/')) {
    if (part === '..') out.pop()
    else if (part && part !== '.') out.push(part)
  }
  return out.join('/')
}

export function entryPage(files) {
  const pages = files.filter((f) => /\.html?$/i.test(f.path)).map((f) => f.path)
  return pages.find((p) => p === 'index.html') || pages.find((p) => p.endsWith('/index.html')) || pages[0] || ''
}

export function buildPage(files, page, query = '') {
  const find = (p) => files.find((f) => f.path === p)
  const main = find(page)
  if (!main) return ''
  const doc = new DOMParser().parseFromString(main.content, 'text/html')
  for (const link of doc.querySelectorAll('link[rel~="stylesheet"][href]')) {
    const file = find(resolvePath(page, link.getAttribute('href')))
    if (!file) continue
    const style = doc.createElement('style')
    style.textContent = file.content.replace(/<\/style/gi, '<\\/style')
    link.replaceWith(style)
  }
  for (const old of doc.querySelectorAll('script[src]')) {
    if (resolvePath('', old.getAttribute('src')) === '_verixo/sdk.js') {
      const sdk = doc.createElement('script')
      sdk.textContent = `window.__verixoPreview=true;window.__verixoQuery=${JSON.stringify(query).replace(/</g, '\\u003c')};${SDK}`
      old.replaceWith(sdk)
      continue
    }
    const file = find(resolvePath(page, old.getAttribute('src')))
    if (!file) continue
    const script = doc.createElement('script')
    // Inline scripts ignore "defer", so page scripts are moved to the end of the body.
    if (old.type) script.type = old.type
    script.textContent = file.content.replace(/<\/script/gi, '<\\/script')
    const late = old.defer || old.type === 'module'
    if (late) { old.remove(); doc.body.append(script) } else old.replaceWith(script)
  }
  for (const img of doc.querySelectorAll('img[src]')) {
    const file = find(resolvePath(page, img.getAttribute('src')))
    if (file && /\.svg$/i.test(file.path)) img.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(file.content)
  }
  return '<!doctype html>' + doc.documentElement.outerHTML.replace(/<head[^>]*>/i, (h) => h + LINKS)
}
VERIXO_FILE
cat > "$REPO/src/previewApp.js" <<'VERIXO_FILE'
// Runs an app's backend inside the Verixo page, with test data that is never saved.
import { checkManifest, handle, AppError } from './engine.mjs'

export function createPreviewApp() {
  let manifest = null, session = null, count = 0
  const users = new Map(), records = new Map(), files = new Map(), log = []
  const id = (kind) => `${kind}-${++count}`
  const table = (c) => { if (!records.has(c)) records.set(c, new Map()); return records.get(c) }
  const store = {
    user: (i) => users.get(i), users: () => [...users.values()], setRole: (i, role) => { users.get(i).role = role },
    list: (c) => [...table(c).values()], get: (c, i) => table(c).get(i),
    insert: (c, owner, data) => { const now = Date.now() + count, r = { id: id('record'), owner, created: now, updated: now, data }; table(c).set(r.id, r); return r },
    update: (c, i, data) => { const r = { ...table(c).get(i), data, updated: Date.now() }; table(c).set(i, r); return r },
    remove: (c, i) => { table(c).delete(i) },
    file: (i) => files.get(i), attach: (i, r) => { files.get(i).record = r }, dropFile: (i) => { files.delete(i) },
    log: (u, action, area, target, detail) => { log.unshift({ id: log.length + 1, at: Date.now(), name: u ? u.name : 'Visitor', role: u ? u.role : null, action, area, target, detail }) },
    activity: (limit, before) => ({ items: log.filter((x) => !before || x.id < before).slice(0, limit) }),
  }
  const add = (name, email, role) => { const u = { id: id('member'), name, email, role, created: Date.now() }; users.set(u.id, u); return u }
  const pub = (u) => u && { id: u.id, name: u.name, email: u.email, role: u.role }
  const find = (email) => [...users.values()].find((u) => u.email === String(email || '').trim().toLowerCase())
  return {
    load(source) { manifest = source === undefined ? null : checkManifest(source).manifest || null; return manifest },
    role: () => (session && users.get(session) ? users.get(session).role : ''),
    as(role) {
      if (!role) { session = null; return }
      const email = `${role.toLowerCase()}@preview.test`
      const u = find(email) || add(`Test ${role}`, email, role)
      u.role = role; session = u.id
    },
    call(method, path, body) {
      if (!manifest) throw new AppError(404, 'This project has no app backend.')
      const user = session ? users.get(session) || null : null
      const signup = manifest.signup.roles
      switch (`${method} ${path}`) {
        case 'GET me': return { user: pub(user) }
        case 'POST logout': session = null; return { ok: true }
        case 'POST files': {
          if (!user) throw new AppError(401, 'Please sign in.')
          const type = (/^data:(application\/pdf|image\/(?:jpeg|png|webp));/.exec(body.url || '') || [])[1]
          if (!type) throw new AppError(400, 'Please choose a PDF, JPG, PNG or WebP file.')
          const f = { id: id('file'), name: String(body.name || 'file'), size: Number(body.size) || 0, type, url: body.url, owner: user.id, record: null }
          files.set(f.id, f)
          return { id: f.id, name: f.name, size: f.size, type }
        }
        case 'POST forgot': return { ok: true }
        case 'POST login': { const u = find(body.email); if (!u) throw new AppError(401, 'No test member has that email. Sign up first, or use "Preview as" above.'); session = u.id; return { user: pub(u) } }
        case 'POST signup': {
          if (!signup.length) throw new AppError(403, 'Sign-up is not open on this site.')
          const role = body.role || signup[0]
          if (!signup.includes(role)) throw new AppError(400, 'Please choose a valid account type.')
          if (!String(body.name || '').trim() || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(String(body.email || '').trim())) throw new AppError(400, 'Please enter your name and a valid email.')
          if (String(body.password || '').length < 10) throw new AppError(400, 'Use a password of at least 10 characters.')
          if (find(body.email)) throw new AppError(409, 'That email already has an account. Please sign in.')
          const u = add(String(body.name).trim(), String(body.email).trim().toLowerCase(), role)
          session = u.id
          return { user: pub(u) }
        }
        default: return handle(store, manifest, user, method, path.split('/').filter(Boolean).map(decodeURIComponent), body || {})
      }
    },
  }
}
VERIXO_FILE
cat > "$REPO/src/engine.mjs" <<'VERIXO_FILE'
// Verixo app engine: checks an app's verixo.json and applies its rules to every read and write.
// The server uses it for live apps and the browser uses it for Preview, so both behave the same.
export class AppError extends Error { constructor(status, message) { super(message); this.status = status } }
const fail = (status, message) => { throw new AppError(status, message) }
const NAME = /^[a-z][a-zA-Z0-9_]{0,39}$/
const TYPES = ['text', 'longtext', 'number', 'boolean', 'date', 'datetime', 'time', 'email', 'phone', 'url', 'choice', 'list', 'user', 'users', 'ref', 'file']
const SPECIAL = ['public', 'members', 'owner', 'nobody']
const has = (o, k) => Object.prototype.hasOwnProperty.call(o, k)
const isObject = (v) => !!v && typeof v === 'object' && !Array.isArray(v)

const filled = (v) => v !== null && v !== undefined && v !== '' && !(Array.isArray(v) && !v.length)
// Today's date where the app is used, so "today" does not change at the wrong hour.
const dayIn = (zone) => new Intl.DateTimeFormat('en-CA', { timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date())

export function checkManifest(source) {
  let m = source
  if (typeof source === 'string') { try { m = JSON.parse(source) } catch { return { errors: ['verixo.json is not valid JSON.'] } } }
  if (!isObject(m)) return { errors: ['verixo.json must be an object.'] }
  const errors = [], roles = Array.isArray(m.roles) ? m.roles : []
  if (!roles.length || roles.length > 12) errors.push('verixo.json needs 1 to 12 roles.')
  for (const r of roles) if (typeof r !== 'string' || !NAME.test(r) || SPECIAL.includes(r)) errors.push(`verixo.json has an invalid role name: ${String(r).slice(0, 40)}.`)
  const managers = Array.isArray(m.managers) ? m.managers : []
  for (const r of managers) if (!roles.includes(r)) errors.push(`verixo.json managers has an unknown role: ${String(r).slice(0, 40)}.`)
  const signup = isObject(m.signup) ? m.signup : {}
  const open = Array.isArray(signup.roles) ? signup.roles : []
  for (const r of open) {
    if (!roles.includes(r)) errors.push(`verixo.json signup.roles has an unknown role: ${String(r).slice(0, 40)}.`)
    if (managers.includes(r)) errors.push(`verixo.json signup.roles must not include the manager role ${r}, because anyone could then give themselves full control.`)
  }
  const links = []
  let zone = 'UTC'
  if (m.timeZone !== undefined) { try { dayIn(m.timeZone); zone = m.timeZone } catch { errors.push('verixo.json timeZone must be a name such as "Europe/London".') } }
  let own = null // the "access" rules of the collection being checked
  const rule = (list, where, fields) => {
    if (!Array.isArray(list)) { errors.push(`${where} must be a list such as ["owner"].`); return [] }
    for (const t of list) {
      if (typeof t === 'string' && t.startsWith('field:')) {
        const f = fields && fields[t.slice(6)]
        if (!f || !['user', 'users'].includes(f.type)) errors.push(`${where} uses ${t}, which is not a user field.`)
      } else if (typeof t === 'string' && t.startsWith('via:')) {
        if (!fields) errors.push(`${where} cannot use ${t}.`)
        else links.push([where, t, fields])
      } else if (typeof t === 'string' && t.startsWith('access:')) {
        if (!fields || !own || !has(own, t.slice(7))) errors.push(`${where} uses ${t}, which that collection's "access" does not define.`)
      } else if (!SPECIAL.includes(t) && !roles.includes(t)) errors.push(`${where} uses an unknown role: ${String(t).slice(0, 40)}.`)
    }
    return list
  }
  const directory = isObject(m.directory) ? m.directory : {}
  const out = { roles, managers, signup: { roles: open }, directory: { read: rule(directory.read || managers, 'directory.read'), emails: rule(directory.emails || managers, 'directory.emails') }, collections: {} }
  if (['public', 'owner'].some((t) => [...out.directory.read, ...out.directory.emails].includes(t))) errors.push('directory rules can only use roles or "members".')
  // Managers must use two-step sign-in unless the app says otherwise; other roles can be added.
  const steps = isObject(m.security) && m.security.twoStep !== undefined ? m.security.twoStep : managers
  if (!Array.isArray(steps) || steps.some((r) => !roles.includes(r))) errors.push('verixo.json security.twoStep must be a list of roles.')
  out.twoStep = Array.isArray(steps) ? steps : managers
  const names = isObject(m.collections) ? Object.keys(m.collections) : []
  if (names.length > 40) errors.push('verixo.json can have up to 40 collections.')
  for (const name of names.slice(0, 40)) {
    const c = m.collections[name], at = `collection ${name}`
    if (!NAME.test(name)) { errors.push(`${at} has an invalid name.`); continue }
    if (!isObject(c) || !isObject(c.fields) || !Object.keys(c.fields).length) { errors.push(`${at} needs fields.`); continue }
    if (Object.keys(c.fields).length > 60) errors.push(`${at} has too many fields.`)
    const fields = {}
    for (const [key, raw] of Object.entries(c.fields)) {
      const f = typeof raw === 'string' ? { type: raw } : raw
      if (!NAME.test(key) || ['id', 'owner', 'ownerName', 'created', 'updated'].includes(key)) { errors.push(`${at} has an invalid or reserved field name: ${key}.`); continue }
      if (!isObject(f) || !TYPES.includes(f.type)) { errors.push(`${at} field ${key} needs a valid type.`); continue }
      if (f.type === 'choice' && (!Array.isArray(f.options) || !f.options.length || f.options.some((o) => typeof o !== 'string'))) errors.push(`${at} field ${key} needs a list of text options.`)
      if (f.type === 'ref' && !names.includes(f.to)) errors.push(`${at} field ${key} refers to an unknown collection.`)
      if (f.type === 'file' && f.accept !== undefined && (!Array.isArray(f.accept) || !f.accept.length || f.accept.some((a) => !['pdf', 'image'].includes(a)))) errors.push(`${at} field ${key} accept can only list "pdf" and "image".`)
      if (['date', 'datetime'].includes(f.type)) for (const k of ['min', 'max']) if (f[k] !== undefined && f[k] !== 'today' && !/^\d{4}-\d{2}-\d{2}$/.test(f[k])) errors.push(`${at} field ${key} ${k} must be "today" or a date.`)
      fields[key] = { ...f, zone }
    }
    const choices = (o) => isObject(o) && Object.keys(o).length && Object.entries(o).every(([k, l]) => has(fields, k) && Array.isArray(l) && l.length && (fields[k].type !== 'choice' || l.every((x) => (fields[k].options || []).includes(x))))
    own = {}
    if (c.access !== undefined && !isObject(c.access)) errors.push(`${at} access must be an object.`)
    for (const [key, x] of Object.entries(isObject(c.access) ? c.access : {})) {
      const target = isObject(x) && names.includes(x.collection) && isObject(m.collections[x.collection]) && isObject(m.collections[x.collection].fields) ? m.collections[x.collection].fields : null
      const type = (k) => (target && has(target, k) ? (typeof target[k] === 'string' ? target[k] : (target[k] || {}).type) : '')
      const ok = NAME.test(key) && target && (x.member === 'owner' || ['user', 'users'].includes(type(x.member)))
        && isObject(x.match) && Object.keys(x.match).length && Object.entries(x.match).every(([k, mine]) => (['id', 'owner'].includes(k) || type(k)) && (['id', 'owner'].includes(mine) || has(fields, mine)))
        && Object.entries(x.equals === undefined ? {} : isObject(x.equals) ? x.equals : { '': 0 }).every(([k, l]) => type(k) && [].concat(l).length && (type(k) !== 'choice' || [].concat(l).every((v) => (target[k].options || []).includes(v))))
        && (x.until === undefined || type(x.until) === 'date')
      if (!ok) errors.push(`${at} has an invalid access rule: ${String(key).slice(0, 40)}.`)
      own[key] = { ...x, zone }
    }
    const checkExtras = (f, key) => {
      const where = `${at} field ${key}`
      if (f.when !== undefined && !choices(f.when)) errors.push(`${where} has an invalid "when" rule.`)
      if (f.transitions !== undefined) {
        if (f.type !== 'choice' || !Array.isArray(f.transitions) || !f.transitions.length) errors.push(`${where} transitions must be a list on a choice field.`)
        else for (const t of f.transitions) {
          const ok = (l, any) => Array.isArray(l) && l.length && l.every((x) => (any && x === '*') || (f.options || []).includes(x))
          if (!isObject(t) || !ok(t.from, true) || !ok(t.to)) errors.push(`${where} has a transition whose "from" or "to" is not one of its options.`)
          else {
            rule(t.by, `${where} transition`, fields)
            if (t.needs !== undefined && (!Array.isArray(t.needs) || !t.needs.length || t.needs.some((k) => !has(fields, k)))) errors.push(`${where} has a transition whose "needs" is not a list of fields.`)
          }
        }
        if (!(f.options || []).includes(f.default)) errors.push(`${where} needs a default, because it has transitions.`)
      }
      if (f.role !== undefined && (!['user', 'users'].includes(f.type) || !Array.isArray(f.role) || !f.role.length || f.role.some((r) => !roles.includes(r)))) errors.push(`${where} role must be a list of roles on a user field.`)
      if (f.needs !== undefined) {
        const n = f.needs, target = isObject(n) && isObject(m.collections[n.collection]) ? m.collections[n.collection].fields : null, known = (k) => isObject(target) && has(target, k)
        if (!['user', 'users'].includes(f.type) || !target || !(n.member === 'owner' || known(n.member)) || !Object.keys(isObject(n.equals) ? n.equals : {}).every(known) || (n.notExpired !== undefined && !known(n.notExpired)) || (n.each !== undefined && !(isObject(n.each) && known(n.each.field) && Array.isArray(n.each.values) && n.each.values.length))) errors.push(`${where} has an invalid "needs" rule.`)
      }
    }
    for (const [key, f] of Object.entries(fields)) {
      for (const k of ['read', 'write', 'change']) if (f[k] !== undefined) rule(f[k], `${at} field ${key} ${k}`, fields)
      checkExtras(f, key, fields)
    }
    const col = { fields, unique: [], require: [], noOverlap: [], access: own }
    for (const k of ['read', 'create', 'update', 'delete']) col[k] = c[k] === undefined ? (errors.push(`${at} needs a "${k}" rule.`), []) : rule(c[k], `${at} ${k}`, fields)
    if (col.create.some((t) => t === 'owner' || String(t).startsWith('field:'))) errors.push(`${at} create can only use "public", "members", roles, "via:" or "access:".`)
    if (['update', 'delete'].some((k) => col[k].includes('public'))) errors.push(`${at} must not let the public update or delete records.`)
    for (const u of Array.isArray(c.unique) ? c.unique : []) {
      if (!Array.isArray(u) || !u.length || u.some((k) => !has(fields, k))) errors.push(`${at} has an invalid unique rule.`)
      else col.unique.push(u)
    }
    if (c.noOverlap !== undefined && !Array.isArray(c.noOverlap)) errors.push(`${at} noOverlap must be a list.`)
    for (const o of Array.isArray(c.noOverlap) ? c.noOverlap : []) {
      const type = (k) => (typeof k === 'string' && has(fields, k) ? fields[k].type : ''), s = isObject(o) ? type(o.start) : '', e = isObject(o) ? type(o.end) : ''
      const pairs = { time: ['time', 'number'], datetime: ['datetime', 'number'], date: ['date', ''] }
      if (!s || !(pairs[s] || []).includes(e) || (o.end !== undefined && !e) || (s === 'time' && type(o.date) !== 'date') || (o.endDate !== undefined && (e !== 'time' || type(o.endDate) !== 'date')) || !Array.isArray(o.same) || o.same.some((k) => k !== 'owner' && !has(fields, k)) || (o.unless !== undefined && !choices(o.unless)) || (o.message !== undefined && typeof o.message !== 'string')) errors.push(`${at} has an invalid noOverlap rule.`)
      else col.noOverlap.push(o)
    }
    for (const [path, list] of Object.entries(isObject(c.require) ? c.require : {})) {
      const [ref, key, more] = path.split('.'), target = has(fields, ref) && fields[ref].type === 'ref' && isObject(m.collections[fields[ref].to]) ? m.collections[fields[ref].to].fields : null
      if (more !== undefined || !target || !has(target, key) || !Array.isArray(list) || !list.length) errors.push(`${at} has an invalid "require" rule: ${path}.`)
      else col.require.push([ref, key, list])
    }
    out.collections[name] = col
  }
  for (const [where, t, fields] of links) {
    const [ref, key, more] = t.slice(4).split('.'), target = has(fields, ref) && fields[ref].type === 'ref' && out.collections[fields[ref].to]
    if (more !== undefined || !target || !(key === 'owner' || (has(target.fields, key) && ['user', 'users'].includes(target.fields[key].type)))) errors.push(`${where} uses ${t}, which must name a ref field and then "owner" or a user field of the record it points to.`)
  }
  return { errors: [...new Set(errors)].slice(0, 25), manifest: out }
}

// store and col are needed only for via: rules, which follow a ref to another record as it is now.
export function allowed(rule, user, record, store, col) {
  return rule.some((t) => {
    if (t === 'nobody') return false
    if (t === 'public') return true
    if (!user) return false
    if (t === 'members') return true
    if (t === 'owner') return !!record && record.owner === user.id
    if (t.startsWith('field:')) { const v = record && record.data[t.slice(6)]; return Array.isArray(v) ? v.includes(user.id) : !!v && v === user.id }
    if (t.startsWith('via:')) {
      const [ref, key] = t.slice(4).split('.'), id = record && store && col && record.data[ref], other = id && store.get(col.fields[ref].to, id)
      if (!other) return false
      const v = key === 'owner' ? other.owner : other.data[key]
      return Array.isArray(v) ? v.includes(user.id) : !!v && v === user.id
    }
    if (t.startsWith('access:')) {
      // Someone named on another, matching record, such as the carer on a family's accepted booking.
      const x = record && store && col && col.access[t.slice(7)]
      if (!x) return false
      const at = (r, k) => (k === 'id' ? r.id : k === 'owner' ? r.owner : r.data[k])
      return store.list(x.collection).some((r) => {
        const who = at(r, x.member)
        return (Array.isArray(who) ? who.includes(user.id) : who === user.id)
          && Object.entries(x.match).every(([k, mine]) => filled(at(r, k)) && at(r, k) === at(record, mine))
          && Object.entries(x.equals || {}).every(([k, l]) => [].concat(l).includes(r.data[k]))
          // Access lasts to the end of the following day, so it does not stop in the middle of a night shift.
          && (!x.until || (filled(r.data[x.until]) && Date.parse(r.data[x.until]) + 86400000 >= Date.parse(dayIn(x.zone))))
      })
    }
    return user.role === t
  })
}

// A member field can demand a role, and approved, in-date records such as background checks.
function checkMember(store, f, label, id) {
  const person = store.user(id)
  if (f.role && !f.role.includes(person.role)) fail(400, `${person.name} cannot be chosen for ${label}.`)
  if (!f.needs) return
  const n = f.needs, today = dayIn(f.zone)
  const good = store.list(n.collection).filter((r) => (n.member === 'owner' ? r.owner : r.data[n.member]) === id && Object.entries(n.equals || {}).every(([k, v]) => r.data[k] === v) && (!n.notExpired || String(r.data[n.notExpired] || '') >= today))
  const missing = n.each ? n.each.values.filter((v) => !good.some((r) => r.data[n.each.field] === v)) : good.length ? [] : ['approval']
  if (missing.length) fail(409, `${person.name} cannot be chosen for ${label} yet. Missing or expired: ${missing.join(', ')}.`)
}
function cleanValue(store, key, f, v, user, recordId) {
  const label = f.label || key.replace(/([A-Z])/g, ' $1').replace(/_/g, ' ').toLowerCase()
  if (v === undefined || v === null || v === '' || (Array.isArray(v) && !v.length && f.required)) {
    if (f.required) fail(400, `Please fill in ${label}.`)
    return f.type === 'list' || f.type === 'users' ? [] : null
  }
  const bad = () => fail(400, `Please check ${label}.`)
  const inRange = (s) => {
    const day = (x) => (x === 'today' ? dayIn(f.zone) : x), d = s.slice(0, 10)
    if (f.min && d < day(f.min)) fail(400, f.min === 'today' ? `${label} cannot be in the past.` : `${label} is too early.`)
    if (f.max && d > day(f.max)) fail(400, f.max === 'today' ? `${label} cannot be in the future.` : `${label} is too late.`)
    return s
  }
  const str = (max) => { if (typeof v !== 'string') bad(); const s = v.trim(); if (s.length > max) fail(400, `${label} is too long.`); return s }
  switch (f.type) {
    case 'text': case 'phone': return str(Math.min(f.max || 500, 500))
    case 'longtext': return str(Math.min(f.max || 10000, 10000))
    case 'email': { const s = str(200); return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(s) ? s : bad() }
    case 'url': { const s = str(1000); return /^https?:\/\/[^\s]+$/i.test(s) ? s : bad() }
    case 'number': { const n = typeof v === 'string' ? Number(v) : v; if (typeof n !== 'number' || !Number.isFinite(n) || (typeof f.min === 'number' && n < f.min) || (typeof f.max === 'number' && n > f.max)) bad(); return n }
    case 'boolean': return v === true || v === 'true' || v === 'on' ? true : v === false || v === 'false' ? false : bad()
    case 'date': { const s = str(10); return /^\d{4}-\d{2}-\d{2}$/.test(s) && !Number.isNaN(Date.parse(s)) ? inRange(s) : bad() }
    case 'time': { const s = str(8); return /^([01]\d|2[0-3]):[0-5]\d(:[0-5]\d)?$/.test(s) ? s.slice(0, 5) : bad() }
    case 'datetime': { const s = str(40); return Number.isNaN(Date.parse(s)) ? bad() : inRange(s) }
    case 'choice': return f.options.includes(v) ? v : bad()
    case 'list': if (!Array.isArray(v) || v.length > 100 || v.some((x) => typeof x !== 'string' || x.length > 500)) bad(); return v
    case 'user': if (typeof v !== 'string' || !store.user(v)) bad(); checkMember(store, f, label, v); return v
    case 'users': if (!Array.isArray(v) || v.length > 50 || v.some((x) => typeof x !== 'string' || !store.user(x))) bad(); v.forEach((x) => checkMember(store, f, label, x)); return [...new Set(v)]
    case 'ref': if (typeof v !== 'string' || !store.get(f.to, v)) bad(); return v
    case 'file': {
      const id = isObject(v) ? v.id : v, info = typeof id === 'string' && store.file(id)
      // A file can be used by the person who uploaded it, once, or stay on the record it already belongs to.
      if (!info || (info.record ? info.record !== recordId : !user || info.owner !== user.id)) bad()
      if (f.accept && !f.accept.includes(info.type === 'application/pdf' ? 'pdf' : 'image')) fail(400, `${label} must be ${f.accept.includes('pdf') ? 'a PDF' : 'an image'}.`)
      return id
    }
    default: return bad()
  }
}

const showFile = (store, name, rec, k) => {
  const info = rec.data[k] && store.file(rec.data[k])
  return info ? { id: info.id, name: info.name, size: info.size, type: info.type, url: info.url || `/_verixo/api/data/${name}/${rec.id}/files/${k}` } : null
}
const fileFields = (col) => Object.keys(col.fields).filter((k) => col.fields[k].type === 'file')
// What changed, for the activity log: field names, and values only for choices, never what people typed.
const changes = (col, before, after) => Object.keys(col.fields).filter((k) => JSON.stringify(before[k] ?? null) !== JSON.stringify(after[k] ?? null))
  .map((k) => (['choice', 'boolean'].includes(col.fields[k].type) ? `${k}: ${before[k] ?? 'none'} to ${after[k] ?? 'none'}` : k)).join(', ')
const show = (store, name, col, rec, user) => {
  const out = { id: rec.id, owner: user ? rec.owner : null, ownerName: user && rec.owner ? (store.user(rec.owner) || {}).name || 'Former member' : null, created: rec.created, updated: rec.updated }
  for (const [k, f] of Object.entries(col.fields)) if (!f.read || allowed(f.read, user, rec, store, col)) out[k] = f.type === 'file' ? showFile(store, name, rec, k) : has(rec.data, k) ? rec.data[k] : null
  return out
}
const same = (a, b) => JSON.stringify(a ?? null) === JSON.stringify(b ?? null)
const checkLinks = (store, col, data) => {
  for (const [ref, key, list] of col.require) {
    const other = data[ref] && store.get(col.fields[ref].to, data[ref])
    if (!other || !list.includes(other.data[key])) fail(409, 'This is not possible at the moment, because of the current status.')
  }
}
const checkUnique = (store, name, col, data, id) => {
  for (const keys of col.unique) {
    if (keys.some((k) => data[k] === null || data[k] === undefined || data[k] === '')) continue
    if (store.list(name).some((r) => r.id !== id && keys.every((k) => JSON.stringify(r.data[k]) === JSON.stringify(data[k])))) fail(409, 'That is already taken. Please choose something else.')
  }
}

// The start and end of a record in milliseconds, or null while its times are not filled in.
const DAY = 86400000
const spanOf = (col, o, d) => {
  const kind = col.fields[o.start].type, endKind = o.end && col.fields[o.end].type, at = (day, time) => Date.parse(`${day}T${time}:00Z`)
  if (!filled(d[o.start]) || (o.end && !filled(d[o.end])) || (kind === 'time' && !filled(d[o.date]))) return null
  const from = kind === 'time' ? at(d[o.date], d[o.start]) : Date.parse(d[o.start])
  let to
  if (!o.end) to = from + DAY
  else if (endKind === 'number') to = from + d[o.end] * 3600000
  else if (endKind === 'date') to = Date.parse(d[o.end]) + DAY // the last day counts
  else if (endKind === 'datetime') to = Date.parse(d[o.end])
  else if (o.endDate && filled(d[o.endDate])) to = at(d[o.endDate], d[o.end])
  else { to = at(d[o.date], d[o.end]); if (to < from) to += DAY } // past midnight
  return [from, to]
}
const checkOverlap = (store, name, col, owner, data, rec) => {
  for (const o of col.noOverlap) {
    const off = (d) => Object.entries(o.unless || {}).some(([k, l]) => l.includes(d[k])), who = (d, own) => o.same.map((k) => (k === 'owner' ? own : d[k]))
    const key = (d, own) => JSON.stringify([off(d), who(d, own), [o.date, o.start, o.end, o.endDate].map((k) => (k ? d[k] ?? null : null))])
    // Records that already clashed before this rule existed can still be cancelled or edited.
    if (off(data) || (rec && key(rec.data, rec.owner) === key(data, owner))) continue
    const mine = who(data, owner), span = spanOf(col, o, data)
    if (span && !(span[1] > span[0])) fail(400, 'The end must be after the start.')
    if (!span || !mine.every(filled)) continue
    const meets = (a, b) => (Array.isArray(a) && Array.isArray(b) ? a.some((x) => b.includes(x)) : same(a, b))
    for (const r of store.list(name)) {
      if ((rec && r.id === rec.id) || off(r.data) || !who(r.data, r.owner).every((v, n) => filled(v) && meets(v, mine[n]))) continue
      const other = spanOf(col, o, r.data)
      if (other && other[0] < span[1] && span[0] < other[1]) fail(409, o.message ? o.message.slice(0, 200) : 'This overlaps with another one at the same time. Please choose a different time.')
    }
  }
}

// store: user(id), users(), setRole(id, role), list(col), get(col, id), insert(col, owner, data), update(col, id, data), remove(col, id)
export function handle(store, m, user, method, parts, body) {
  if (parts[0] === 'members') {
    if (method === 'GET' && parts.length === 1) {
      if (!allowed(m.directory.read, user)) fail(user ? 403 : 401, user ? 'You do not have access to this.' : 'Please sign in.')
      const emails = allowed(m.directory.emails, user)
      return store.users().map((u) => ({ id: u.id, name: u.name, role: u.role, created: u.created, ...(emails ? { email: u.email } : {}) }))
    }
    if (method === 'PATCH' && parts.length === 2) {
      if (!user) fail(401, 'Please sign in.')
      if (!m.managers.includes(user.role)) fail(403, 'You do not have access to this.')
      if (!m.roles.includes(body.role)) fail(400, 'Unknown role.')
      const target = store.user(parts[1])
      if (!target) fail(404, 'Member not found.')
      if (target.id === user.id) fail(400, 'You cannot change your own role.')
      const was = target.role
      store.setRole(target.id, body.role)
      store.log(user, 'role changed', 'members', target.id, `${was} to ${body.role}`)
      return { id: target.id, name: target.name, role: body.role }
    }
    fail(404, 'Not found.')
  }
  if (parts[0] === 'activity' && parts.length === 1 && method === 'GET') {
    if (!user) fail(401, 'Please sign in.')
    if (!m.managers.includes(user.role)) fail(403, 'You do not have access to this.')
    return store.activity(Math.min(200, Math.max(1, Math.floor(Number(body.limit)) || 50)), Math.floor(Number(body.before)) || 0)
  }
  const wantsFile = parts.length === 5 && parts[3] === 'files' && method === 'GET'
  if (parts[0] !== 'data' || !has(m.collections, parts[1] || '') || (parts.length > 3 && !wantsFile)) fail(404, 'Not found.')
  const name = parts[1], col = m.collections[name], id = parts[2]
  const need = (rule, rec) => { if (!allowed(rule, user, rec, store, col)) fail(user ? 403 : 401, user ? 'You do not have access to this.' : 'Please sign in.') }
  if (method === 'GET' && !id) {
    if (!user && !col.read.includes('public')) fail(401, 'Please sign in.')
    const where = isObject(body.where) ? body.where : {}, sort = typeof body.sort === 'string' ? body.sort : '-created'
    const visible = (k) => ['id', 'owner', 'created', 'updated'].includes(k) || has(col.fields, k)
    for (const k of Object.keys(where)) if (!visible(k)) fail(400, `Unknown field: ${k.slice(0, 40)}`)
    const key = sort.replace(/^-/, ''), down = sort.startsWith('-')
    if (!visible(key)) fail(400, `Unknown field: ${key.slice(0, 40)}`)
    // Nothing changes during a read, so each collection is fetched only once.
    const seen = new Map(), fast = { ...store, list: (c) => { if (!seen.has(c)) seen.set(c, store.list(c)); return seen.get(c) } }
    let rows = fast.list(name).filter((r) => allowed(col.read, user, r, fast, col)).map((r) => show(fast, name, col, r, user))
    // Filters run on what this person may see, so they cannot be used to guess hidden fields.
    rows = rows.filter((r) => Object.entries(where).every(([k, want]) => {
      const v = r[k] === undefined ? null : r[k]
      if (isObject(want)) return Object.entries(want).every(([op, x]) => op === 'not' ? v !== x : op === 'in' ? Array.isArray(x) && x.includes(v) : op === 'has' ? Array.isArray(v) && v.includes(x)
        : op === 'contains' ? String(v ?? '').toLowerCase().includes(String(x).toLowerCase()) : v !== null && (op === 'gte' ? v >= x : op === 'lte' ? v <= x : op === 'gt' ? v > x : op === 'lt' ? v < x : fail(400, 'Unknown filter.')))
      return Array.isArray(v) ? v.includes(want) : v === want
    }))
    rows.sort((a, b) => { const x = a[key] ?? '', y = b[key] ?? ''; return (x < y ? -1 : x > y ? 1 : 0) * (down ? -1 : 1) })
    const start = Math.max(0, Math.floor(Number(body.offset)) || 0), size = Math.min(200, Math.max(1, Math.floor(Number(body.limit)) || 50))
    return { items: rows.slice(start, start + size), total: rows.length }
  }
  if (method === 'POST' && !id) {
    // via: rules in "create" are decided below, once the new record's links are known.
    if (!user && !col.create.includes('public')) fail(401, 'Please sign in.')
    const byLink = col.create.filter((t) => /^(via|access):/.test(t))
    if (!byLink.length) need(col.create)
    if (!isObject(body)) fail(400, 'Invalid request.')
    const data = {}
    for (const k of Object.keys(body)) if (!has(col.fields, k)) fail(400, `Unknown field: ${k.slice(0, 40)}`)
    const mine = { owner: user ? user.id : null, data: {} }
    for (const [k, f] of Object.entries(col.fields)) if (f.type === 'ref' && typeof body[k] === 'string') mine.data[k] = body[k]
    if (byLink.length) need(col.create, mine)
    for (const [k, f] of Object.entries(col.fields)) {
      const open = !f.transitions && (!f.write || allowed(f.write, user, mine, store, col))
      const v = open && has(body, k) && body[k] !== '' && body[k] !== null ? body[k] : f.default
      data[k] = cleanValue(store, k, open ? f : { ...f, required: false }, v, user)
    }
    checkLinks(store, col, data)
    checkUnique(store, name, col, data)
    checkOverlap(store, name, col, user ? user.id : null, data)
    const made = store.insert(name, user ? user.id : null, data)
    for (const k of fileFields(col)) if (data[k]) store.attach(data[k], made.id)
    store.log(user, 'created', name, made.id, '')
    return show(store, name, col, made, user)
  }
  const rec = id && store.get(name, id)
  if (!rec || !allowed(col.read, user, rec, store, col)) fail(404, 'Not found.')
  if (wantsFile) {
    const k = parts[4], f = has(col.fields, k) && col.fields[k]
    if (!f || f.type !== 'file' || !rec.data[k] || (f.read && !allowed(f.read, user, rec, store, col))) fail(404, 'Not found.')
    store.log(user, 'opened file', name, rec.id, k)
    return { openFile: rec.data[k] }
  }
  if (method === 'GET') return show(store, name, col, rec, user)
  if (method === 'PATCH') {
    need(col.update, rec)
    const data = { ...rec.data }, steps = []
    for (const [k, v] of Object.entries(isObject(body) ? body : {})) {
      const f = has(col.fields, k) && col.fields[k]
      if (!f) fail(400, `Unknown field: ${k.slice(0, 40)}`)
      if (same(rec.data[k], v)) continue // sending a value back unchanged is always fine
      const who = f.change || f.write
      if (f.when && !Object.entries(f.when).every(([w, l]) => l.includes(rec.data[w]))) fail(409, `${k} cannot be changed any more, because of the current status.`)
      if (f.transitions) {
        const step = f.transitions.find((t) => (t.from.includes('*') || t.from.includes(rec.data[k])) && t.to.includes(v) && allowed(t.by, user, rec, store, col))
        if (!step) fail(403, `${k} cannot be changed from ${rec.data[k]} to ${String(v).slice(0, 40)}.`)
        steps.push(...(step.needs || []))
      } else if (who && !allowed(who, user, rec, store, col)) fail(403, `You cannot change ${k}.`)
      data[k] = cleanValue(store, k, f, v, user, rec.id)
    }
    // Moving a record to another parent needs the same right as creating it there.
    if (Object.keys(col.fields).some((k) => col.fields[k].type === 'ref' && data[k] !== rec.data[k])) {
      if (col.create.some((t) => /^(via|access):/.test(t))) need(col.create, { owner: rec.owner, data })
      checkLinks(store, col, data)
    }
    // A step such as "assigned" can demand that its fields are filled in and still pass their own checks.
    for (const k of steps) {
      const f = col.fields[k], label = f.label || k.replace(/([A-Z])/g, ' $1').toLowerCase()
      if (!filled(data[k])) fail(400, `Please fill in ${label} first.`)
      if (['user', 'users'].includes(f.type)) for (const x of [].concat(data[k])) { if (!store.user(x)) fail(400, `Please check ${label}.`); checkMember(store, f, label, x) }
    }
    checkUnique(store, name, col, data, rec.id)
    checkOverlap(store, name, col, rec.owner, data, rec)
    for (const k of fileFields(col)) if (data[k] !== rec.data[k]) {
      if (data[k]) store.attach(data[k], rec.id)
      if (rec.data[k] && !fileFields(col).some((x) => data[x] === rec.data[k])) store.dropFile(rec.data[k])
    }
    const what = changes(col, rec.data, data)
    if (what) store.log(user, 'changed', name, rec.id, what)
    return show(store, name, col, store.update(name, rec.id, data), user)
  }
  if (method === 'DELETE') { need(col.delete, rec)
    for (const k of fileFields(col)) if (rec.data[k]) store.dropFile(rec.data[k])
    store.remove(name, rec.id); store.log(user, 'deleted', name, rec.id, ''); return { ok: true } }
  return fail(405, 'Not allowed.')
}

// The code apps use. Live apps call the server; Preview passes the same calls to the Verixo page around it.
export const SDK = `(function(){
var preview=window.__verixoPreview,wait={},n=0;
if(preview)addEventListener('message',function(e){var d=e.data;if(e.source!==parent||!d||d.verixo!=='reply'||!wait[d.id])return;var w=wait[d.id];delete wait[d.id];d.error?w[1](Object.assign(new Error(d.error),{status:d.status})):w[0](d.data)});
function call(method,path,body){
  if(preview)return new Promise(function(ok,no){var id=++n;wait[id]=[ok,no];parent.postMessage({verixo:'call',id:id,method:method,path:path,body:JSON.parse(JSON.stringify(body||{}))},'*')});
  var get=method==='GET',url='/_verixo/api/'+path+(get&&body?'?q='+encodeURIComponent(JSON.stringify(body)):'');
  return fetch(url,{method:method,headers:get?{}:{'Content-Type':'application/json'},body:get?undefined:JSON.stringify(body||{})}).catch(function(){throw new Error('Cannot connect. Please check your connection and try again.')}).then(function(r){return r.json().catch(function(){return{}}).then(function(d){if(!r.ok)throw Object.assign(new Error(d.error||'Something went wrong. Please try again.'),{status:r.status,code:d.code});return d})}).catch(function(e){if(e.code==='two_step_setup')location.assign('/_verixo/security?next='+encodeURIComponent(location.pathname+location.search));throw e});
}
function askCode(ticket){return new Promise(function(ok,no){
  var d=document.createElement('dialog');d.style.cssText='box-sizing:border-box;font:17px/1.5 system-ui;max-width:22rem;width:88%;border:0;border-radius:14px;padding:24px;color:#1b2433;background:#fff;box-shadow:0 10px 50px rgba(0,0,0,.4)';
  d.innerHTML='<form style="margin:0"><h2 style="margin:0 0 8px;font-size:21px">Enter your code</h2><p style="margin:0 0 12px">Open your authenticator app and enter the 6-digit code, or use a recovery code.</p><label>Code<input autocomplete="one-time-code" autocapitalize="off" required maxlength="20" style="display:block;width:100%;box-sizing:border-box;font:inherit;padding:12px;margin:6px 0 12px;border:1px solid #667;border-radius:8px;background:#fff;color:#1b2433"></label><p role="status" style="color:#a11;margin:0 0 8px"></p><button style="font:inherit;font-weight:600;padding:12px 18px;border:0;border-radius:8px;background:#14233d;color:#fff">Continue</button> <button type="button" style="font:inherit;padding:12px;border:0;background:none;color:#14233d">Cancel</button></form>';
  document.body.append(d);var f=d.querySelector('form'),o=d.querySelector('[role=status]');
  function end(fn,v){d.close();d.remove();fn(v)}
  d.querySelector('[type=button]').onclick=function(){end(no,new Error('Sign-in cancelled.'))};d.oncancel=function(e){e.preventDefault();end(no,new Error('Sign-in cancelled.'))};
  f.onsubmit=function(e){e.preventDefault();e.stopPropagation();o.textContent='';call('POST','login-code',{ticket:ticket,code:f.querySelector('input').value}).then(function(r){end(ok,r)},function(x){if(x.code==='start_again')return end(no,x);o.textContent=x.message})};
  d.showModal();f.querySelector('input').focus()})}
function upload(file){
  if(!file||typeof file.size!=='number')return Promise.reject(new Error('Please choose a file.'));
  if(file.size>10485760)return Promise.reject(new Error('That file is too large. The limit is 10 MB.'));
  if(preview)return new Promise(function(ok,no){var r=new FileReader();r.onload=function(){ok(r.result)};r.onerror=function(){no(new Error('That file could not be read.'))};r.readAsDataURL(file)}).then(function(u){return call('POST','files',{name:file.name,size:file.size,url:u})});
  return fetch('/_verixo/api/files',{method:'POST',headers:{'Content-Type':'application/octet-stream','X-File-Name':encodeURIComponent(file.name)},body:file}).catch(function(){throw new Error('The file could not be sent. Please check your connection and try again.')}).then(function(r){return r.json().catch(function(){return{}}).then(function(d){if(!r.ok)throw Object.assign(new Error(d.error||'The file could not be sent.'),{status:r.status});return d})});
}
// Files chosen in a form are uploaded first, then the record is saved with their ids.
function ready(d){d=Object.assign({},d);return Object.keys(d).filter(function(k){return typeof File!=='undefined'&&d[k] instanceof File}).reduce(function(p,k){return p.then(function(){if(!d[k].size){delete d[k];return}return upload(d[k]).then(function(f){d[k]=f.id})})},Promise.resolve()).then(function(){return d})}
function esc(v){return String(v===null||v===undefined?'':v).replace(/[&<>"'\`]/g,function(c){return'&#'+c.charCodeAt(0)+';'})}
function Safe(s){this.s=s}Safe.prototype.toString=function(){return this.s};
function put(v){return v instanceof Safe?v.s:Array.isArray(v)?v.map(put).join(''):v===false?'':esc(v)}
var E=encodeURIComponent;
window.verixo={
  signUp:function(d){return call('POST','signup',d)},signIn:function(d){return call('POST','login',d).then(function(r){return r.twoStep?askCode(r.ticket):r})},signOut:function(){return call('POST','logout')},
  me:function(){return call('GET','me').then(function(d){return d.user})},forgotPassword:function(email){return call('POST','forgot',{email:email})},
  members:function(){return call('GET','members')},setRole:function(id,role){return call('PATCH','members/'+E(id),{role:role})},
  data:function(c){var p='data/'+E(c);return{list:function(o){return call('GET',p,o||{})},get:function(id){return call('GET',p+'/'+E(id))},create:function(d){return ready(d).then(function(x){return call('POST',p,x)})},update:function(id,d){return ready(d).then(function(x){return call('PATCH',p+'/'+E(id),x)})},remove:function(id){return call('DELETE',p+'/'+E(id))}}},
  upload:upload,openFile:function(f){if(!f||!f.url)return;if(preview)return alert('This is test data. Files open on the published site.');window.open(f.url,'_blank','noopener')},
  activity:function(o){return call('GET','activity',o||{})},security:function(){if(preview)return alert('Two-step sign-in is set up on the published site.');location.assign('/_verixo/security?next='+E(location.pathname+location.search))},
  go:function(url){preview?parent.postMessage({verixo:'open',href:String(url)},'*'):location.assign(url)},params:function(){return new URLSearchParams(preview?window.__verixoQuery:location.search)},
  html:function(s){var o=s[0];for(var i=1;i<arguments.length;i++)o+=put(arguments[i])+s[i];return new Safe(o)}
};})();`
VERIXO_FILE
cat > "$REPO/src/verixo.css" <<'VERIXO_FILE'
:root { color-scheme: dark; --bg: #050b18; --panel: #0b1528; --raise: #13213b; --line: #24385c; --text: #eef3fc; --muted: #9fb0cc; --gold: #f5b921; --cyan: #41cdf0; --red: #ff8f8f; }
* { box-sizing: border-box; }
[hidden] { display: none !important; }
html, body, #root { height: 100%; margin: 0; }
body { background: var(--bg); color: var(--text); font: 16px/1.5 system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif; }
h1, h2, p, ul { margin: 0; }
ul { padding: 0; list-style: none; }
button, .button, input, select, textarea { font: inherit; color: inherit; border: 1px solid var(--line); border-radius: 8px; background: var(--raise); padding: 9px 14px; min-height: 44px; }
button, .button { cursor: pointer; white-space: nowrap; text-decoration: none; }
button:hover, .button:hover { border-color: var(--cyan); }
button:disabled { opacity: .5; cursor: default; }
input, select, textarea { background: var(--bg); width: 100%; min-width: 0; }
:focus-visible { outline: 2px solid var(--cyan); outline-offset: 2px; }
.primary { background: var(--gold); border-color: var(--gold); color: #1c1400; font-weight: 700; }
.link { background: none; border-color: transparent; color: var(--cyan); }
.danger, .error { color: var(--red); }
.muted, small { color: var(--muted); }
.empty { padding: 32px 20px; text-align: center; color: var(--muted); }
.empty p:first-child { color: var(--text); font-size: 20px; font-weight: 600; margin-bottom: 6px; }
.logo { white-space: nowrap; letter-spacing: .06em; }
.logo b { color: var(--gold); }
.logo i { color: var(--cyan); font-style: normal; font-weight: 600; }
.toast { position: fixed; z-index: 9; inset: 12px 12px auto; max-width: 560px; margin: auto; display: flex; gap: 12px; align-items: center; justify-content: space-between; background: #451a22; border: 1px solid #a14450; border-radius: 10px; padding: 10px 12px 10px 16px; }

.auth { min-height: 100%; display: grid; gap: 32px; align-content: center; justify-content: center; grid-template-columns: minmax(0, 420px); padding: 32px 20px; }
.pitch .logo { font-size: 20px; }
.pitch h1 { font-size: clamp(30px, 6vw, 46px); line-height: 1.12; margin: 16px 0 12px; text-wrap: balance; }
.pitch p { color: var(--muted); }
.panel { display: grid; gap: 14px; background: var(--panel); border: 1px solid var(--line); border-radius: 14px; padding: 24px; }
.panel h2 { font-size: 22px; }
.panel label { display: grid; gap: 5px; font-weight: 600; }
.panel small { margin-top: -8px; }

.app { height: 100dvh; display: flex; flex-direction: column; }
header { display: flex; align-items: center; gap: 8px; padding: 6px 8px 6px 16px; border-bottom: 1px solid var(--line); background: var(--panel); }
.who { margin-left: auto; min-width: 0; color: var(--muted); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.home { width: 100%; max-width: 1000px; margin: 0 auto; padding: 28px 16px; overflow: auto; }
.home h1 { font-size: 28px; }
.top { display: flex; align-items: center; justify-content: space-between; gap: 12px; margin-bottom: 16px; }
.row { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }
.button { display: inline-flex; align-items: center; }
a { color: var(--cyan); }
a.button { color: var(--text); }
.cards { display: grid; grid-template-columns: repeat(auto-fill, minmax(min(100%, 300px), 1fr)); gap: 14px; margin-bottom: 28px; }
.cards li { display: grid; gap: 6px; align-content: start; background: var(--panel); border: 1px solid var(--line); border-radius: 12px; padding: 16px; overflow-wrap: anywhere; }
.cards strong { font-size: 18px; line-height: 1.35; }
.cards span { color: var(--muted); font-size: 14px; }
.cards .row { margin-top: 8px; }
.start textarea { resize: vertical; font-weight: 400; }
.start small { margin: 0; }
.ask-title { font-size: 22px; margin-bottom: 6px; }
.publish { display: grid; gap: 28px; max-width: 640px; padding: 16px; }
.live { font-size: 19px; font-weight: 600; overflow-wrap: anywhere; }
.address { display: flex; align-items: center; gap: 6px; font-weight: 400; color: var(--muted); }
.address input { flex: 1; }
.warn { color: var(--gold); }
.inbox { display: grid; gap: 12px; }
.inbox li { background: var(--panel); border: 1px solid var(--line); border-radius: 12px; padding: 14px 16px 4px; }
.inbox .new { border-color: var(--gold); }
dl, dd { margin: 0; }
dl { display: grid; gap: 8px; margin: 10px 0 4px; }
dt { color: var(--muted); font-size: 14px; text-transform: capitalize; }
dd { white-space: pre-wrap; overflow-wrap: anywhere; }

.work { flex: 1; min-height: 0; display: grid; grid-template: auto auto minmax(0, 1fr) / minmax(0, 1fr); }
.bar { display: flex; gap: 8px; align-items: center; padding: 8px; }
.title h1 { flex: 1; min-width: 0; font-size: 18px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.tabs { display: flex; overflow-x: auto; scrollbar-width: none; border-bottom: 1px solid var(--line); }
.tabs button { flex: 1 0 auto; padding: 8px 10px; border: 0; border-bottom: 3px solid transparent; border-radius: 0; background: none; color: var(--muted); }
.tabs [aria-current=true] { color: var(--text); border-color: var(--gold); font-weight: 600; }
.left, .right, .right > div, .chat, .preview, .files { min-height: 0; min-width: 0; height: 100%; }
.right { overflow: auto; }
.show-chat .right, .work:not(.show-chat) .left { display: none; }
.chat, .preview, .files { display: flex; flex-direction: column; }
.log { flex: 1; min-height: 0; overflow: auto; padding: 14px; display: flex; flex-direction: column; gap: 10px; }
.msg { max-width: 88%; padding: 10px 14px; border-radius: 12px; white-space: pre-wrap; overflow-wrap: anywhere; background: var(--raise); align-self: flex-start; }
.msg.user { align-self: flex-end; background: #1c4a86; }
.working { color: var(--gold); font-variant-numeric: tabular-nums; }
.steps { margin: 8px 0 12px; min-width: 220px; }
.steps li { display: flex; justify-content: space-between; gap: 20px; color: var(--muted); }
.steps .done { color: var(--text); }
.steps .done span { color: #5fd68b; }
.ask { display: grid; gap: 8px; padding: 10px; border-top: 1px solid var(--line); background: var(--panel); }
.ask textarea { resize: none; }
.preview select { border-radius: 0; border-width: 0 0 1px; }
.preview iframe { flex: 1; width: 100%; border: 0; background: #fff; }
.code { flex: 1; border-radius: 0; border-width: 1px 0 0; resize: none; font: 14px/1.55 ui-monospace, Menlo, Consolas, monospace; white-space: pre; overflow: auto; }
.history li { display: flex; gap: 12px; align-items: center; justify-content: space-between; padding: 12px 16px; border-bottom: 1px solid var(--line); }
.history div { min-width: 0; display: grid; }
.history strong { font-weight: 600; overflow-wrap: anywhere; }

@media (min-width: 900px) {
  .auth { grid-template-columns: minmax(0, 460px) 400px; gap: 72px; align-items: center; }
  .work { grid-template: auto auto minmax(0, 1fr) / minmax(320px, 400px) minmax(0, 1fr); }
  .title { grid-column: 1 / -1; }
  .title { border-bottom: 1px solid var(--line); }
  .left { grid-area: 2 / 1 / 4 / 2; border-right: 1px solid var(--line); display: block !important; }
  .right { grid-area: 3 / 2; display: block !important; }
  .tabs { grid-area: 2 / 2; }
  .tabs .t-chat { display: none; }
  .tabs button { flex: none; padding: 8px 20px; }
  .show-chat .tabs .t-preview { color: var(--text); border-color: var(--gold); }
}

.files .bar { flex-wrap: wrap; }
.files .bar select { flex: 1 1 160px; }
.ask .row { flex-wrap: nowrap; }
.ask .row button { flex: 1; }
.plan { display: grid; gap: 12px; background: var(--panel); border: 1px solid var(--line); border-radius: 12px; padding: 16px; }
.plan h2 { font-size: 20px; }
.plan ol { margin: 0; padding: 0; list-style: none; counter-reset: task; }
.plan li { border-top: 1px solid var(--line); counter-increment: task; }
.plan summary { display: flex; gap: 10px; align-items: baseline; min-height: 44px; padding: 10px 0; cursor: pointer; }
.plan summary::before { content: counter(task); color: var(--muted); min-width: 1.4em; font-variant-numeric: tabular-nums; }
.plan summary span { margin-left: auto; white-space: nowrap; font-size: 14px; }
.plan details p { padding: 0 0 12px 2.1em; color: var(--muted); }
.plan .done summary { color: var(--muted); }
.plan .done span { color: #5fd68b; }
.plan .now span, .plan .now summary { color: var(--gold); }
fieldset { display: grid; gap: 8px; margin: 0; padding: 12px; border: 1px solid var(--line); border-radius: 10px; min-width: 0; }
legend { padding: 0 6px; color: var(--muted); font-size: 14px; }
.account { display: grid; gap: 18px; align-content: start; max-width: 640px; }
.account .top { margin: 0; }
.account .panel { align-content: start; }
.price { font-size: 32px; font-weight: 700; }
.price span { font-size: 16px; font-weight: 400; }
.ticks { display: grid; gap: 6px; padding-left: 20px; list-style: disc; }
progress { width: 100%; height: 10px; accent-color: var(--gold); }
.notice { border: 1px solid var(--gold); border-radius: 10px; padding: 8px 14px; }
.as { display: flex; align-items: center; gap: 10px; padding: 6px 12px; border-bottom: 1px solid var(--line); background: var(--panel); white-space: nowrap; font-size: 14px; }
.as select { flex: 1; border: 1px solid var(--line); border-radius: 8px; }
.as small { color: var(--muted); }
.data select { flex: 1 1 180px; width: auto; }
.data .inbox .row { margin: 10px 0; }
.tabs::-webkit-scrollbar { display: none; }
.update { position: sticky; top: 0; z-index: 9; display: flex; gap: 12px; align-items: center; justify-content: space-between; padding: 10px 14px; background: var(--panel); border-bottom: 1px solid var(--line); }
.plan { min-width: 0; grid-template-columns: minmax(0, 1fr); } .plan button { white-space: normal; max-width: 100%; }

.plan .limits { margin: 0; padding: 0 0 12px; color: var(--gold); overflow-wrap: anywhere; }
VERIXO_FILE
OUT=$(mktemp -d)
cd "$REPO"
[ -x node_modules/.bin/vite ] || npm install --no-audit --no-fund
node_modules/.bin/vite build --outDir "$OUT/dist" --emptyOutDir
[ -s "$OUT/dist/index.html" ]

say "Starting the new backend"
[ -e "$HOME/verixo-data/verixo.db" ] || grep -q '^VERIXO_INVITE_CODE=.' "$BACK/.env" 2>/dev/null || set_env VERIXO_INVITE_CODE "$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
cp "$REPO/src/engine.mjs" "$REPO/server/engine.mjs"; cp "$REPO/src/engine.mjs" "$BACK/engine.mjs"
cp "$REPO/server/index.js" "$BACK/server.js"
node --check "$BACK/server.js"
restart
healthy '"version":"1.11"'

if ! grep -qF "*.$DOMAIN" "$CADDY"; then
  say "Setting up addresses for published sites"
  if grep -vE '^[[:space:]]*(#|$)' "$CADDY" | head -1 | grep -qE '^[[:space:]]*\{'; then echo "The web server already has special settings that I do not want to overwrite."; false; fi
  { printf '{\n\ton_demand_tls {\n\t\task http://127.0.0.1:3000/api/tls-check\n\t}\n}\n\n'
    sed -E "s/^($DOMAIN[^{]*\{)[[:space:]]*$/\1\n\theader X-Frame-Options DENY/" "$CADDY"
    printf '\n*.%s {\n\ttls {\n\t\ton_demand\n\t}\n\treverse_proxy 127.0.0.1:3000\n}\n' "$DOMAIN"; } > "$OUT/Caddyfile"
  caddy validate --adapter caddyfile --config "$OUT/Caddyfile" >"$OUT/caddy.log" 2>&1 || { tail -5 "$OUT/caddy.log"; false; }
  cat "$OUT/Caddyfile" > "$CADDY"
  systemctl reload caddy
  sleep 2
  curl -fsS -o /dev/null -m 15 --retry 4 --retry-all-errors --resolve "$DOMAIN:443:127.0.0.1" "https://$DOMAIN/"
fi

say "Publishing the new screens"
chmod -R a+rX "$OUT/dist"
rm -rf "$WEB"; cp -a "$OUT/dist" "$WEB"; rm -rf "$OUT"
trap - ERR
echo "$B" > "$SAFE/latest"

say "DONE. Verixo 1.11 is live."
CODE=$(grep '^VERIXO_INVITE_CODE=' "$BACK/.env" | cut -d= -f2 || true)
if [ -n "$CODE" ]; then echo "Sign-ups are open with this invite code (keep it private):  $CODE"; else echo "Sign-ups are closed."; fi
curl -fsS http://127.0.0.1:3000/api/health | grep -q '"ai":true' || echo "The AI key is not set yet. Run:  bash $REPO/verixo-step1.sh key"
if ! getent hosts "check-$RANDOM.$DOMAIN" >/dev/null; then echo; echo "One step left before you can publish: add the * record for $DOMAIN in Cloudflare."; fi
