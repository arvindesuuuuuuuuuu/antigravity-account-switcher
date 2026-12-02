import { SidecarApp, Response } from 'sidecar_sdk';
import { readFileSync, writeFileSync, existsSync, watch } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFile } from 'node:child_process';

import { homedir } from 'node:os';

const __dirname = dirname(fileURLToPath(import.meta.url));
const IS_WIN = process.platform === 'win32';
const HOME_DIR = process.env.USERPROFILE || process.env.HOME || homedir();
const PS_SCRIPT = join(__dirname, '..', '..', 'skills', 'account-switcher', 'scripts', 'account-switcher.ps1');
const PY_SCRIPT = join(__dirname, '..', '..', 'skills', 'account-switcher', 'scripts', 'account-switcher.py');
const PROFILES_PATH = join(HOME_DIR, '.gemini', 'config', 'account-switcher', 'profiles.json');
const PRISM_CONFIG_PATH = join(HOME_DIR, '.gemini', 'config', 'plugins', 'obsidian-prism', 'config.json');
const PRISM_RIG_PATH = join(HOME_DIR, '.gemini', 'config', 'plugins', 'obsidian-prism', 'dual-mascot-rig.js');
const USER_SCOPE_PATH = IS_WIN
  ? join(process.env.APPDATA || join(HOME_DIR, 'AppData', 'Roaming'), 'Antigravity', 'credential-user-scope')
  : join(HOME_DIR, '.config', 'antigravity', 'credential-user-scope');

let lastFsChangeAt = Date.now();
for (const dirToWatch of [dirname(PROFILES_PATH), dirname(USER_SCOPE_PATH)]) {
  try {
    if (existsSync(dirToWatch)) {
      watch(dirToWatch, { persistent: false }, (_eventType, filename) => {
        if (!filename || filename === 'profiles.json' || filename === 'credential-user-scope') {
          lastFsChangeAt = Date.now();
        }
      });
    }
  } catch { }
}

function runPs(action, name = '', extra = []) {
  return new Promise((resolve, reject) => {
    const cmd = IS_WIN ? 'powershell.exe' : 'python3';
    const args = IS_WIN
      ? ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', PS_SCRIPT, '-Action', action, '-Json']
      : [PY_SCRIPT, '--action', action, '--json'];

    if (name) {
      args.push(IS_WIN ? '-Name' : '--name', name);
    }
    if (extra && extra.length) {
      if (!IS_WIN && action === 'set-plan') {
        args.push('--plan', ...extra);
      } else {
        args.push(...extra);
      }
    }

    execFile(cmd, args, { encoding: 'utf-8' }, (err, stdout, stderr) => {
      if (err) {
        console.error(`[account-switcher] error running backend ${action}:`, stderr || err.message);
        return reject(new Error(stderr || err.message));
      }
      try {
        const parsed = JSON.parse(stdout.trim());
        resolve(parsed);
      } catch (e) {
        resolve({ raw: stdout.trim() });
      }
    });
  });
}

function safeReadJson(filePath) {
  if (!existsSync(filePath)) return null;
  let text = readFileSync(filePath, 'utf-8');
  if (text.charCodeAt(0) === 0xFEFF) {
    text = text.slice(1);
  }
  return JSON.parse(text.trim());
}

function detectPlan(p) {
  if (p.plan && p.plan.trim()) return p.plan.trim();
  const auth = (p.auth_method || '').toLowerCase();
  if (auth === 'workspace' || auth === 'enterprise') return 'Workspace';
  const q = p.quota || {};
  if (q['ultra'] || (q.description && q.description.toLowerCase().includes('ultra'))) {
    return 'Ultra';
  }
  if (q['gemini-argon-wtu-weekly'] || q['3p-weekly'] || q['3p-5h']) {
    return 'Pro';
  }
  return 'Free';
}

async function fetchLiveLsUserStatus() {
  const lsAddr = process.env.ANTIGRAVITY_LS_ADDRESS;
  const csrf = process.env.ANTIGRAVITY_CSRF_TOKEN;
  if (!lsAddr || !csrf) return null;

  const ac = new AbortController();
  const timer = setTimeout(() => ac.abort(), 4500);
  try {
    const res = await fetch(`http://${lsAddr}/exa.language_server_pb.LanguageServerService/GetUserStatus`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'x-codeium-csrf-token': csrf
      },
      body: JSON.stringify({}),
      signal: ac.signal
    });
    if (!res.ok) return null;
    const data = await res.json();
    const us = data.userStatus || data;
    const planName = us.planStatus?.planInfo?.planName || '';
    const teamsTier = us.planStatus?.planInfo?.teamsTier || '';
    const tierName = us.userTier?.name || '';
    const tierId = us.userTier?.id || '';

    let detected = 'Free';
    const all = `${planName} ${teamsTier} ${tierName} ${tierId}`.toLowerCase();
    if (all.includes('ultra')) {
      detected = 'Ultra';
    } else if (all.includes('pro')) {
      detected = 'Pro';
    } else if (all.includes('work') || all.includes('enterprise')) {
      detected = 'Workspace';
    }

    return {
      plan: detected,
      tierName: tierName || planName || detected,
      email: us.email || '',
      name: us.name || '',
      picture: us.profilePictureUrl || null,
      availablePromptCredits: us.planStatus?.availablePromptCredits ?? null,
      availableFlowCredits: us.planStatus?.availableFlowCredits ?? null,
      fetchedAt: new Date().toISOString()
    };
  } catch (err) {
    console.error('[account-switcher] fetchLiveLsUserStatus error:', err.message);
    return null;
  } finally {
    clearTimeout(timer);
  }
}

async function fetchLiveLsQuota() {
  const lsAddr = process.env.ANTIGRAVITY_LS_ADDRESS;
  const csrf = process.env.ANTIGRAVITY_CSRF_TOKEN;
  if (!lsAddr || !csrf) return null;

  const ac = new AbortController();
  const timer = setTimeout(() => ac.abort(), 4500);
  try {
    const res = await fetch(`http://${lsAddr}/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'x-codeium-csrf-token': csrf
      },
      body: JSON.stringify({ forceRefresh: true }),
      signal: ac.signal
    });
    if (!res.ok) return null;
    const data = await res.json();
    const groups = data.response?.groups || data.groups || [];
    const summary = {};
    for (const group of groups) {
      const buckets = group.buckets || [];
      for (const b of buckets) {
        if (!b.bucketId) continue;
        const frac = Number(b.remainingFraction ?? 1);
        const pct = Math.round(frac * 100);
        const pctExact = Number((frac * 100).toFixed(1));
        summary[b.bucketId] = {
          name: b.displayName,
          remaining: pct,
          remainingExact: pctExact,
          window: b.window,
          resetTime: b.resetTime || null,
          description: b.description || '',
          group: group.displayName || ''
        };
      }
    }
    return Object.keys(summary).length > 0 ? { buckets: summary, fetchedAt: new Date().toISOString() } : null;
  } catch (err) {
    console.error('[account-switcher] fetchLiveLsQuota error:', err.message);
    return null;
  } finally {
    clearTimeout(timer);
  }
}

function normalizeQuotaWithRollover(rawQuota = {}, isLive = false) {
  if (!rawQuota || typeof rawQuota !== 'object') return {};
  const nowMs = Date.now();
  const out = {};
  for (const [id, b] of Object.entries(rawQuota)) {
    if (!b || typeof b !== 'object') continue;
    const clone = { ...b };
    if (!isLive && clone.resetTime) {
      const rtMs = Date.parse(clone.resetTime);
      if (!Number.isNaN(rtMs) && rtMs <= nowMs && Number(clone.remaining ?? 100) < 100) {
        clone.remaining = 100;
        clone.remainingExact = 100;
        clone.autoReset = true;
      }
    }
    out[id] = clone;
  }
  return out;
}

function formatProfileQuotas(q = {}) {
  const pct = (id) => (q[id] && q[id].remaining !== undefined) ? `${q[id].remaining}%` : 'N/A';
  return {
    Gemini5h: pct('gemini-5h'),
    GeminiWeekly: pct('gemini-weekly'),
    Claude5h: pct('3p-5h'),
    ClaudeWeekly: pct('3p-weekly'),
    ArgonWeekly: pct('gemini-argon-wtu-weekly')
  };
}

function getFastStatus(liveQuotaRes = null, liveUserStatus = null) {
  const db = safeReadJson(PROFILES_PATH);
  if (!db) {
    return null;
  }
  let activeScope = null;
  if (existsSync(USER_SCOPE_PATH)) {
    try {
      activeScope = readFileSync(USER_SCOPE_PATH, 'utf-8').replace(/^\uFEFF/, '').trim();
    } catch { }
  }

  const liveQuota = liveQuotaRes?.buckets || null;
  const fetchedAt = liveQuotaRes?.fetchedAt || liveUserStatus?.fetchedAt || null;
  const switchMode = (db.settings && (db.settings.switch_mode === 'reload' || db.settings.switch_mode === 'restart'))
    ? db.settings.switch_mode
    : 'restart';

  const profilesObj = db.profiles || {};
  const entries = Object.entries(profilesObj);

  let scopeMatchKey = null;
  let lsMatchKey = null;
  const lsEmailLower = liveUserStatus?.email ? liveUserStatus.email.toLowerCase() : '';
  const lsNameLower = liveUserStatus?.name ? liveUserStatus.name.toLowerCase() : '';

  for (const [key, p] of entries) {
    if (!scopeMatchKey && activeScope && p.user_scope === activeScope) {
      scopeMatchKey = key;
    }
    if (!lsMatchKey && lsEmailLower && p.email && p.email.toLowerCase() === lsEmailLower) {
      lsMatchKey = key;
    }
  }
  if (!lsMatchKey && lsNameLower) {
    for (const [key, p] of entries) {
      if (!p.email && ((p.google_name && p.google_name.toLowerCase() === lsNameLower) || (p.name && p.name.toLowerCase() === lsNameLower) || key.toLowerCase() === lsNameLower)) {
        lsMatchKey = key;
        break;
      }
    }
  }

  const hasUnmatchedLiveLogin = Boolean((activeScope || lsEmailLower) && !scopeMatchKey && !lsMatchKey);
  const allowDbFallback = !hasUnmatchedLiveLogin || Boolean(!activeScope && db.active_profile && profilesObj[db.active_profile]);
  const activeKey = scopeMatchKey || lsMatchKey || (allowDbFallback && db.active_profile && profilesObj[db.active_profile] ? db.active_profile : null);
  const sessionMismatch = Boolean(lsEmailLower && activeKey && lsMatchKey !== activeKey);

  const profilesList = [];
  let matchedActive = null;

  for (const [key, p] of entries) {
    const isLive = Boolean(key === activeKey);
    const isLsAuthenticated = Boolean(lsMatchKey ? key === lsMatchKey : (isLive && !sessionMismatch && Boolean(liveQuota || liveUserStatus)));
    const rawQ = (isLsAuthenticated && liveQuota) ? liveQuota : (p.quota || {});
    const q = normalizeQuotaWithRollover(rawQ, Boolean(isLsAuthenticated && liveQuota));
    const quotaUpdatedAt = (isLsAuthenticated && liveQuota && fetchedAt)
      ? fetchedAt
      : (p.quota_updated_at || (Object.keys(rawQ).length > 0 ? (p.last_switched || p.saved_at || null) : null));

    let plan = (p.plan && p.plan.trim()) ? p.plan.trim() : null;
    if (isLsAuthenticated && liveUserStatus && liveUserStatus.plan && liveUserStatus.plan !== 'Free') {
      plan = liveUserStatus.plan;
    }
    if (!plan) {
      plan = detectPlan({ ...p, quota: q });
    }

    const profileEntry = {
      Active: isLive ? '* ACTIVE' : '  ',
      Name: p.name || key,
      Plan: plan,
      plan: plan,
      GoogleName: p.google_name || p.name || key,
      Picture: p.picture || null,
      Email: p.email || '',
      ...formatProfileQuotas(q),
      SavedAt: p.saved_at,
      LastSwitched: p.last_switched,
      QuotaUpdatedAt: quotaUpdatedAt,
      Quota: q,
      quota: q,
      isLiveAccount: isLive,
      isLsAuthenticated
    };

    if (isLive) {
      matchedActive = {
        status: 'ok',
        email: p.email || '',
        profile_name: key,
        google_name: p.google_name || key,
        plan: plan,
        Plan: plan,
        tier_name: (isLsAuthenticated && liveUserStatus?.tierName) ? liveUserStatus.tierName : plan,
        picture: p.picture || null,
        auth_method: p.auth_method || 'consumer',
        user_scope: p.user_scope || null,
        quota: q,
        Quota: q,
        quota_updated_at: quotaUpdatedAt,
        available_prompt_credits: isLsAuthenticated ? (liveUserStatus?.availablePromptCredits ?? null) : null,
        available_flow_credits: isLsAuthenticated ? (liveUserStatus?.availableFlowCredits ?? null) : null,
        is_live: Boolean(isLsAuthenticated && liveQuota)
      };
    }

    profilesList.push(profileEntry);
  }

  // Safely persist updates ONLY to the profile truly authenticated by the Language Server
  if (lsMatchKey && db.profiles[lsMatchKey]) {
    const prof = db.profiles[lsMatchKey];
    let dirty = false;
    if (liveQuota && JSON.stringify(prof.quota || null) !== JSON.stringify(liveQuota)) {
      prof.quota = liveQuota;
      prof.quota_updated_at = fetchedAt || new Date().toISOString();
      dirty = true;
    } else if (liveQuota && !prof.quota_updated_at && fetchedAt) {
      prof.quota_updated_at = fetchedAt;
      dirty = true;
    }
    if (liveUserStatus?.plan && liveUserStatus.plan !== 'Free' && prof.plan !== liveUserStatus.plan) {
      prof.plan = liveUserStatus.plan;
      dirty = true;
    }
    if (liveUserStatus?.email && !prof.email) {
      prof.email = liveUserStatus.email;
      dirty = true;
    }
    if (liveUserStatus?.picture && !prof.picture) {
      prof.picture = liveUserStatus.picture;
      dirty = true;
    }
    if (activeScope && !prof.user_scope && !scopeMatchKey) {
      prof.user_scope = activeScope;
      dirty = true;
    }
    if (dirty) {
      try {
        writeFileSync(PROFILES_PATH, JSON.stringify(db, null, 4), 'utf-8');
        lastFsChangeAt = Date.now();
      } catch { }
    }
  }

  return {
    success: true,
    active: matchedActive,
    profiles: profilesList,
    active_profile: matchedActive ? matchedActive.profile_name : '',
    live_quota: Boolean(liveQuota),
    ls_connected: Boolean(liveQuota || liveUserStatus),
    ls_email: liveUserStatus?.email || '',
    session_mismatch: sessionMismatch,
    switch_mode: switchMode,
    quota_fetched_at: fetchedAt,
    fs_updated_at: lastFsChangeAt,
    timestamp: new Date().toISOString()
  };
}

const app = new SidecarApp();

// Serve Web Assets with no-store so UI edits take effect immediately without Electron cache staleness
app.page('/', () => {
  return new Response(readFileSync(join(__dirname, 'index.html'), 'utf-8'), {
    contentType: 'text/html; charset=utf-8',
    headers: { 'Cache-Control': 'no-store, no-cache, must-revalidate' }
  });
});

app.page('/styles.css', () => {
  return new Response(readFileSync(join(__dirname, 'styles.css'), 'utf-8'), {
    contentType: 'text/css; charset=utf-8',
    headers: { 'Cache-Control': 'no-store, no-cache, must-revalidate' }
  });
});

app.page('/app.js', () => {
  return new Response(readFileSync(join(__dirname, 'app.js'), 'utf-8'), {
    contentType: 'application/javascript; charset=utf-8',
    headers: { 'Cache-Control': 'no-store, no-cache, must-revalidate' }
  });
});

app.page('/dual-mascot-rig.js', () => {
  const code = existsSync(PRISM_RIG_PATH) ? readFileSync(PRISM_RIG_PATH, 'utf-8') : '';
  return new Response(code, {
    contentType: 'application/javascript; charset=utf-8',
    headers: { 'Cache-Control': 'no-store, no-cache, must-revalidate' }
  });
});

app.api('/api/prism-theme', () => {
  try {
    const cfg = safeReadJson(PRISM_CONFIG_PATH) || {};
    const db = safeReadJson(PROFILES_PATH) || {};
    const acctMascot = cfg.accountSwitcherMascots && cfg.accountSwitcherMascots !== 'follow'
      ? cfg.accountSwitcherMascots
      : (cfg.mascot || 'quad-minis');
    const acctTheme = (cfg.accountSwitcherTheme === 'light' || cfg.accountSwitcherTheme === 'dark')
      ? cfg.accountSwitcherTheme
      : (cfg.theme || 'auto');
    const switchMode = db.settings?.switch_mode || cfg.accountSwitcherSwitchMode || 'restart';
    return {
      ok: true,
      palette: String(cfg.palette || 'obsidian'),
      lightPreset: String(cfg.lightPreset || 'crystal'),
      cornerStyle: String(cfg.cornerStyle || 'balanced'),
      motionLevel: String(cfg.motionLevel || 'standard'),
      accentTone: String(cfg.accentTone || 'follow'),
      mascot: String(acctMascot),
      theme: String(acctTheme),
      switchMode: String(switchMode),
    };
  } catch (err) {
    return { ok: false, palette: 'obsidian', lightPreset: 'crystal', cornerStyle: 'balanced', motionLevel: 'standard', mascot: 'quad-minis', theme: 'auto', switchMode: 'restart', error: err.message };
  }
}, 'GET');

// API Endpoints
function buildActiveFromLivePs(liveRes, liveQuotaRes, liveUserStatus = null, profilesList = []) {
  const liveQuota = liveQuotaRes?.buckets || null;
  const fetchedAt = liveQuotaRes?.fetchedAt || liveUserStatus?.fetchedAt || null;

  if (!liveRes || liveRes.status !== 'ok' || !liveRes.email) {
    if (liveUserStatus?.email) {
      const q = liveQuota || {};
      return {
        status: 'ok',
        email: liveUserStatus.email,
        profile_name: '',
        google_name: liveUserStatus.name || liveUserStatus.email.split('@')[0],
        plan: liveUserStatus.plan || detectPlan({ quota: q }),
        Plan: liveUserStatus.plan || detectPlan({ quota: q }),
        tier_name: liveUserStatus.tierName || liveUserStatus.plan || 'Free',
        picture: liveUserStatus.picture || null,
        auth_method: 'consumer',
        user_scope: null,
        quota: q,
        Quota: q,
        quota_updated_at: fetchedAt,
        is_live: Boolean(liveQuota),
        is_unlisted: true
      };
    }
    return {
      status: 'signed_out',
      signed_out: true,
      email: '',
      profile_name: '',
      google_name: 'Not Signed In',
      plan: 'Free',
      Plan: 'Free',
      tier_name: 'Free',
      picture: null,
      quota: {},
      Quota: {},
      is_live: false
    };
  }

  const emailLower = liveRes.email.toLowerCase();
  const matchedProfile = profilesList.find(p => p.Email && p.Email.toLowerCase() === emailLower);
  const q = liveQuota || (matchedProfile ? (matchedProfile.Quota || matchedProfile.quota) : {});

  let plan = (liveUserStatus && liveUserStatus.plan && liveUserStatus.plan !== 'Free')
    ? liveUserStatus.plan
    : (matchedProfile ? (matchedProfile.Plan || matchedProfile.plan) : null);

  if (!plan) {
    plan = detectPlan({ auth_method: liveRes.auth_method, plan: liveRes.plan, quota: q });
  }

  if (matchedProfile) {
    matchedProfile.Active = '* ACTIVE';
    matchedProfile.isLiveAccount = true;
    matchedProfile.Plan = plan;
    matchedProfile.plan = plan;
    if (liveQuota) {
      matchedProfile.Quota = liveQuota;
      matchedProfile.quota = liveQuota;
      matchedProfile.QuotaUpdatedAt = fetchedAt;
      Object.assign(matchedProfile, formatProfileQuotas(liveQuota));
    }
    return {
      status: 'ok',
      email: matchedProfile.Email,
      profile_name: matchedProfile.Name,
      google_name: matchedProfile.GoogleName || liveRes.google_name || matchedProfile.Name,
      plan,
      Plan: plan,
      tier_name: liveUserStatus?.tierName || plan,
      picture: matchedProfile.Picture || liveRes.picture || null,
      auth_method: liveRes.auth_method || 'consumer',
      user_scope: liveRes.user_scope || null,
      quota: q,
      Quota: q,
      quota_updated_at: fetchedAt,
      is_live: Boolean(liveQuota)
    };
  }

  const fallbackName = liveUserStatus?.name || liveRes.google_name || liveRes.email.split('@')[0];
  return {
    status: 'ok',
    email: liveRes.email,
    profile_name: '',
    google_name: fallbackName,
    plan,
    Plan: plan,
    tier_name: liveUserStatus?.tierName || plan,
    picture: liveRes.picture || liveUserStatus?.picture || null,
    auth_method: liveRes.auth_method || 'consumer',
    user_scope: liveRes.user_scope || null,
    quota: q,
    Quota: q,
    quota_updated_at: fetchedAt,
    is_live: Boolean(liveQuota),
    is_unlisted: true
  };
}

function getEffectiveSwitchMode(data) {
  if (data && (data.mode === 'restart' || data.mode === 'reload')) {
    return data.mode;
  }
  const db = safeReadJson(PROFILES_PATH);
  const saved = db?.settings?.switch_mode;
  return (saved === 'reload' || saved === 'restart') ? saved : 'restart';
}

function triggerPostSwitchRefresh(mode) {
  setTimeout(() => {
    if (mode === 'restart') {
      runPs('restart').catch((err) => {
        console.error('[account-switcher] restart error:', err.message);
      });
    } else {
      runPs('reload').catch((err) => {
        console.error('[account-switcher] reload error:', err.message);
      });
    }
  }, 450);
}

app.api('/api/status', async () => {
  try {
    const [liveQuotaRes, liveUserStatus] = await Promise.all([
      fetchLiveLsQuota(),
      fetchLiveLsUserStatus()
    ]);
    const fast = getFastStatus(liveQuotaRes, liveUserStatus);
    if (fast) {
      if (!fast.active) {
        const liveRes = await runPs('active').catch(() => null);
        fast.active = buildActiveFromLivePs(liveRes, liveQuotaRes, liveUserStatus, fast.profiles);
        fast.active_profile = fast.active.profile_name || '';
        if (fast.ls_email && fast.active?.email && fast.ls_email.toLowerCase() !== fast.active.email.toLowerCase()) {
          fast.session_mismatch = true;
        }
      }
      return fast;
    }
    const [list, liveRes] = await Promise.all([
      runPs('list'),
      runPs('active').catch(() => null)
    ]);
    const profiles = list.profiles || [];
    const active = buildActiveFromLivePs(liveRes, liveQuotaRes, liveUserStatus, profiles);
    return {
      success: true,
      active,
      profiles,
      active_profile: active.profile_name || list.active_profile || '',
      live_quota: Boolean(liveQuotaRes),
      ls_connected: Boolean(liveQuotaRes || liveUserStatus),
      ls_email: liveUserStatus?.email || '',
      session_mismatch: false,
      switch_mode: getEffectiveSwitchMode(null),
      quota_fetched_at: liveQuotaRes?.fetchedAt || liveUserStatus?.fetchedAt || null,
      timestamp: new Date().toISOString()
    };
  } catch (err) {
    return { success: false, error: err.message };
  }
}, 'GET');

app.api('/api/switch', async (data) => {
  try {
    const name = data.name;
    if (!name) throw new Error('Missing profile name');
    const mode = getEffectiveSwitchMode(data);
    const result = await runPs('switch', name, ['-NoReload']);
    triggerPostSwitchRefresh(mode);
    return { success: true, result, refresh_mode: mode };
  } catch (err) {
    return { success: false, error: err.message };
  }
});

app.api('/api/save', async (data) => {
  try {
    const name = data.name || '';
    const result = await runPs('save', name, ['-Force']);
    return { success: true, result };
  } catch (err) {
    return { success: false, error: err.message };
  }
});

app.api('/api/next', async (data) => {
  try {
    const mode = getEffectiveSwitchMode(data);
    const result = await runPs('next', '', ['-NoReload']);
    triggerPostSwitchRefresh(mode);
    return { success: true, result, refresh_mode: mode };
  } catch (err) {
    return { success: false, error: err.message };
  }
});

app.api('/api/prepare-signin', async (data) => {
  try {
    const mode = getEffectiveSwitchMode(data);
    const result = await runPs('prepare-signin', '', ['-NoReload']);
    triggerPostSwitchRefresh(mode);
    return { success: true, result, refresh_mode: mode };
  } catch (err) {
    return { success: false, error: err.message };
  }
});

app.api('/api/sync-quotas', async () => {
  try {
    const [liveQuotaRes, liveUserStatus] = await Promise.all([
      fetchLiveLsQuota(),
      fetchLiveLsUserStatus()
    ]);
    const db = safeReadJson(PROFILES_PATH);
    if (!db || !db.profiles) {
      return { success: false, error: 'Database not found' };
    }

    const lsEmailLower = liveUserStatus?.email ? liveUserStatus.email.toLowerCase() : '';
    const lsNameLower = liveUserStatus?.name ? liveUserStatus.name.toLowerCase() : '';
    let syncedProfile = null;
    let resetClearedCount = 0;

    for (const [key, p] of Object.entries(db.profiles)) {
      const emailMatch = lsEmailLower && p.email && p.email.toLowerCase() === lsEmailLower;
      const nameMatch = !emailMatch && lsNameLower && !p.email && ((p.google_name && p.google_name.toLowerCase() === lsNameLower) || key.toLowerCase() === lsNameLower);
      if (emailMatch || nameMatch) {
        if (liveQuotaRes?.buckets) {
          p.quota = liveQuotaRes.buckets;
          p.quota_updated_at = liveQuotaRes.fetchedAt || new Date().toISOString();
        }
        if (liveUserStatus?.plan && liveUserStatus.plan !== 'Free') {
          p.plan = liveUserStatus.plan;
        }
        if (liveUserStatus?.email && !p.email) {
          p.email = liveUserStatus.email;
        }
        syncedProfile = key;
        break;
      }
    }

    const nowMs = Date.now();
    for (const [key, p] of Object.entries(db.profiles)) {
      if (key === syncedProfile || !p.quota) continue;
      for (const b of Object.values(p.quota)) {
        if (b && b.resetTime) {
          const rtMs = Date.parse(b.resetTime);
          if (!Number.isNaN(rtMs) && rtMs <= nowMs && Number(b.remaining ?? 100) < 100) {
            b.remaining = 100;
            b.remainingExact = 100;
            b.autoReset = true;
            resetClearedCount++;
          }
        }
      }
    }

    writeFileSync(PROFILES_PATH, JSON.stringify(db, null, 4), 'utf-8');
    lastFsChangeAt = Date.now();

    return {
      success: true,
      synced_profile: syncedProfile,
      reset_cleared_count: resetClearedCount,
      ls_connected: Boolean(liveQuotaRes || liveUserStatus)
    };
  } catch (err) {
    return { success: false, error: err.message };
  }
});

app.api('/api/delete', async (data) => {
  try {
    const name = data.name;
    if (!name) throw new Error('Missing profile name');

    const db = safeReadJson(PROFILES_PATH);
    if (!db || !db.profiles) throw new Error('Database not found');

    const targetKey = Object.keys(db.profiles).find(
      k => k.toLowerCase() === name.toLowerCase() ||
           (db.profiles[k].name && db.profiles[k].name.toLowerCase() === name.toLowerCase())
    );
    if (!targetKey) throw new Error(`Profile '${name}' not found`);

    delete db.profiles[targetKey];
    if (db.active_profile === targetKey || db.active_profile === name) {
      db.active_profile = '';
    }

    writeFileSync(PROFILES_PATH, JSON.stringify(db, null, 4), 'utf-8');
    lastFsChangeAt = Date.now();

    // Asynchronously invoke PS to clean up any backup credential artifacts
    runPs('delete', targetKey).catch(() => {});

    return { success: true, name: targetKey };
  } catch (err) {
    return { success: false, error: err.message };
  }
});

app.api('/api/reload', async () => {
  try {
    const result = await runPs('reload');
    return { success: true, result };
  } catch (err) {
    return { success: false, error: err.message };
  }
}, 'GET');

app.api('/api/reload', async () => {
  try {
    const result = await runPs('reload');
    return { success: true, result };
  } catch (err) {
    return { success: false, error: err.message };
  }
}, 'POST');

app.api('/api/restart', async () => {
  try {
    setTimeout(() => {
      runPs('restart').catch((err) => {
        console.error('[account-switcher] restart error:', err.message);
      });
    }, 350);
    return { success: true, restarting: true };
  } catch (err) {
    return { success: false, error: err.message };
  }
}, 'POST');

app.api('/api/settings', async (data) => {
  try {
    const mode = data?.switch_mode;
    if (mode !== 'restart' && mode !== 'reload') {
      throw new Error("Invalid switch_mode (expected 'restart' or 'reload')");
    }
    const db = safeReadJson(PROFILES_PATH) || { version: 1, active_profile: '', profiles: {} };
    db.settings = { ...(db.settings || {}), switch_mode: mode };
    writeFileSync(PROFILES_PATH, JSON.stringify(db, null, 4), 'utf-8');
    lastFsChangeAt = Date.now();
    try {
      if (existsSync(PRISM_CONFIG_PATH)) {
        const prismCfg = safeReadJson(PRISM_CONFIG_PATH) || {};
        if (prismCfg.accountSwitcherSwitchMode !== mode) {
          prismCfg.accountSwitcherSwitchMode = mode;
          writeFileSync(PRISM_CONFIG_PATH, JSON.stringify(prismCfg, null, 2), 'utf-8');
        }
      }
    } catch {}
    return { success: true, settings: db.settings };
  } catch (err) {
    return { success: false, error: err.message };
  }
}, 'POST');

app.api('/api/set-plan', async (data) => {
  try {
    const { name, plan } = data;
    if (!name || !plan) throw new Error('Missing name or plan');

    // Update profiles.json immediately on disk for instant response
    const db = safeReadJson(PROFILES_PATH);
    if (db && db.profiles) {
      const clean = name.trim().toLowerCase();
      const targetKey = Object.keys(db.profiles).find(k =>
        k.toLowerCase() === clean ||
        (db.profiles[k].name && db.profiles[k].name.toLowerCase() === clean) ||
        (db.profiles[k].google_name && db.profiles[k].google_name.toLowerCase() === clean) ||
        (db.profiles[k].email && db.profiles[k].email.toLowerCase() === clean)
      );
      if (targetKey) {
        db.profiles[targetKey].plan = plan;
        const { writeFileSync } = await import('node:fs');
        writeFileSync(PROFILES_PATH, JSON.stringify(db, null, 4), 'utf-8');
      }
    }

    // Call PowerShell in background
    runPs('set-plan', name, [plan]).catch(() => {});
    return { success: true, name, plan };
  } catch (err) {
    return { success: false, error: err.message };
  }
});

await app.run();
console.log('[account-switcher] Sidecar running.');

// Automatically ensure Account Switcher panel is open and pinned whenever Antigravity or sidecar boots up
runPs('pin-tab').catch((err) => {
  console.error('[account-switcher] pin-tab auto-run error:', err);
});
