// Antigravity Account Switcher - Frontend Logic

const fetchApi = (url, options = {}) => {
  if (window.sidecar && typeof window.sidecar.fetch === 'function') {
    return window.sidecar.fetch(url, options);
  }
  return fetch(url, options);
};

function showToast(message) {
  const toast = document.getElementById('toast');
  toast.textContent = message;
  toast.classList.add('show');
  setTimeout(() => {
    toast.classList.remove('show');
  }, 2600);
}

function triggerAutoReload() {
  try {
    if (window.parent && window.parent !== window) {
      window.parent.postMessage({
        type: 'sidecar-key-event',
        payload: {
          eventType: 'keydown',
          key: 'r',
          code: 'KeyR',
          ctrlKey: true,
          metaKey: false,
          altKey: false,
          shiftKey: false,
          repeat: false
        }
      }, '*');

      window.parent.postMessage({
        type: 'sidecar-key-event',
        payload: {
          eventType: 'keyup',
          key: 'r',
          code: 'KeyR',
          ctrlKey: false,
          metaKey: false,
          altKey: false,
          shiftKey: false,
          repeat: false
        }
      }, '*');

      if (window.sidecar && window.sidecar.auth && typeof window.sidecar.auth.requestCredentialRefresh === 'function') {
        window.sidecar.auth.requestCredentialRefresh();
      }
    }
  } catch (err) {
    console.error('Auto reload error:', err);
  }
}

const GRADIENTS = [
  'linear-gradient(135deg, #3b82f6, #1d4ed8)', // Blue
  'linear-gradient(135deg, #8b5cf6, #6d28d9)', // Purple
  'linear-gradient(135deg, #ec4899, #be185d)', // Pink
  'linear-gradient(135deg, #10b981, #047857)', // Emerald
  'linear-gradient(135deg, #f59e0b, #b45309)', // Amber
  'linear-gradient(135deg, #06b6d4, #0e7490)'  // Cyan
];

function getAvatarGradient(str) {
  if (!str) return GRADIENTS[0];
  let hash = 0;
  for (let i = 0; i < str.length; i++) {
    hash = str.charCodeAt(i) + ((hash << 5) - hash);
  }
  return GRADIENTS[Math.abs(hash) % GRADIENTS.length];
}

function getPlanChipHtml(plan) {
  const p = (plan || 'Free').trim();
  const lower = p.toLowerCase();
  if (lower.includes('pro')) {
    return `<span class="chip-plan chip-plan-pro" title="Paid Pro Plan (Gemini 4 Argon & Higher Quotas)">⚡ Pro</span>`;
  }
  if (lower.includes('ultra')) {
    return `<span class="chip-plan chip-plan-ultra" title="Ultra Plan (Max Quota & Priority Access)">👑 Ultra</span>`;
  }
  if (lower.includes('work') || lower.includes('enterprise')) {
    return `<span class="chip-plan chip-plan-workspace" title="Google Workspace / Enterprise Account">💼 Workspace</span>`;
  }
  return `<span class="chip-plan chip-plan-free" title="Free Tier (Standard Quota)">Free</span>`;
}

function getQuotaTextClass(pct) {
  if (pct === undefined || pct === null) return 'text-good';
  if (pct >= 50) return 'text-good';
  if (pct >= 20) return 'text-med';
  return 'text-low';
}

function getQuotaBarClass(pct) {
  if (pct === undefined || pct === null) return 'bar-good';
  if (pct >= 50) return 'bar-good';
  if (pct >= 20) return 'bar-med';
  return 'bar-low';
}

function extractRemaining(quotaObj, key, fallbackStr) {
  if (quotaObj && quotaObj[key] && quotaObj[key].remaining !== undefined) {
    return parseInt(quotaObj[key].remaining, 10);
  }
  if (fallbackStr && typeof fallbackStr === 'string') {
    const matched = fallbackStr.match(/(\d+)/);
    if (matched) return parseInt(matched[1], 10);
  }
  return 100;
}

function renderActiveQuota(quota, fallbackProfile) {
  const container = document.getElementById('active-quota-grid');
  
  const g5h = extractRemaining(quota, 'gemini-5h', fallbackProfile ? fallbackProfile.Gemini5h : null);
  const gWk = extractRemaining(quota, 'gemini-weekly', fallbackProfile ? fallbackProfile.GeminiWeekly : null);
  const c5h = extractRemaining(quota, '3p-5h', fallbackProfile ? fallbackProfile.Claude5h : null);
  const arg = extractRemaining(quota, 'gemini-argon-wtu-weekly', fallbackProfile ? fallbackProfile.ArgonWeekly : null);

  const buckets = [
    { label: 'Gemini (5h)', val: g5h },
    { label: 'Gemini (Weekly)', val: gWk },
    { label: 'Claude/GPT (5h)', val: c5h },
    { label: 'Argon 4 (Weekly)', val: arg }
  ];

  container.innerHTML = buckets.map(b => {
    const textClass = getQuotaTextClass(b.val);
    const barClass = getQuotaBarClass(b.val);
    return `
      <div class="quota-card">
        <div class="quota-card-label">
          <span>${b.label}</span>
          <span class="${textClass}" style="font-weight:700;">${b.val}%</span>
        </div>
        <div class="quota-bar-container">
          <div class="quota-bar-fill ${barClass}" style="width: ${b.val}%;"></div>
        </div>
      </div>
    `;
  }).join('');
}

async function loadStatus() {
  const emailEl = document.getElementById('active-email');
  const googleNameEl = document.getElementById('active-google-name');
  const avatarImgEl = document.getElementById('active-avatar-img');
  const avatarFallbackEl = document.getElementById('active-avatar-fallback');
  const profilePillEl = document.getElementById('active-profile-pill');
  const profilesListEl = document.getElementById('profiles-list');
  const countBadgeEl = document.getElementById('profiles-count-badge');

  try {
    const res = await fetchApi('/api/status');
    const data = await res.json();

    if (!data || !data.success) {
      emailEl.textContent = 'Failed to load status';
      return;
    }

    const active = data.active || {};
    const profiles = data.profiles || [];
    const activeEmail = active.email || 'No active account';
    const activeProfileName = active.profile_name || 'Unnamed';

    if (countBadgeEl) {
      countBadgeEl.textContent = profiles.length;
    }

    // Find active profile in list for full Google info
    const activeProfileObj = profiles.find(p => (p.Active && p.Active.includes('ACTIVE')) || p.Name === activeProfileName || p.Email === activeEmail);
    const googleName = (activeProfileObj && activeProfileObj.GoogleName) ? activeProfileObj.GoogleName : (active.google_name || activeProfileName);
    const picture = (activeProfileObj && activeProfileObj.Picture) ? activeProfileObj.Picture : active.picture;

    // 1. Update Active Session Card
    googleNameEl.textContent = googleName;
    emailEl.textContent = activeEmail;

    if (picture) {
      avatarImgEl.src = picture;
      avatarImgEl.style.display = 'block';
      avatarFallbackEl.style.display = 'none';
      avatarImgEl.onerror = () => {
        avatarImgEl.style.display = 'none';
        avatarFallbackEl.style.display = 'flex';
        avatarFallbackEl.style.background = getAvatarGradient(googleName);
        avatarFallbackEl.textContent = googleName ? googleName[0].toUpperCase() : '?';
      };
    } else {
      avatarImgEl.style.display = 'none';
      avatarFallbackEl.style.display = 'flex';
      avatarFallbackEl.style.background = getAvatarGradient(googleName);
      avatarFallbackEl.textContent = googleName ? googleName[0].toUpperCase() : '?';
    }

    if (activeProfileName && activeProfileName.toLowerCase() !== googleName.toLowerCase()) {
      profilePillEl.textContent = activeProfileName;
      profilePillEl.style.display = 'inline-flex';
    } else {
      profilePillEl.style.display = 'none';
    }

    const activePlan = activeProfileObj ? (activeProfileObj.Plan || activeProfileObj.plan) : (active.plan || 'Free');
    const planChipEl = document.getElementById('active-plan-chip');
    if (planChipEl) {
      planChipEl.innerHTML = getPlanChipHtml(activePlan);
    }

    // Active Quota
    renderActiveQuota(activeProfileObj ? activeProfileObj.Quota : null, activeProfileObj);

    // 2. Render Profiles List
    if (profiles.length === 0) {
      profilesListEl.innerHTML = `
        <div style="text-align: center; color: var(--text-secondary); padding: 12px 0; font-size: 11px;">
          No profiles saved yet. Use the quick box below to add your current account.
        </div>
      `;
      return;
    }

    profilesListEl.innerHTML = '';
    profiles.forEach(p => {
      const isActive = (p.Active && p.Active.includes('ACTIVE')) || (p.Email === activeEmail);
      const displayName = p.GoogleName || p.Name || p.Email;
      const initial = displayName ? displayName[0].toUpperCase() : '?';
      const pic = p.Picture;

      // Extract quotas with multiple fallbacks
      const qObj = p.Quota || p.quota;
      const g5h = extractRemaining(qObj, 'gemini-5h', p.Gemini5h);
      const gWk = extractRemaining(qObj, 'gemini-weekly', p.GeminiWeekly);
      const c5h = extractRemaining(qObj, '3p-5h', p.Claude5h);

      const g5hText = getQuotaTextClass(g5h);
      const g5hBar = getQuotaBarClass(g5h);
      const gWkText = getQuotaTextClass(gWk);
      const gWkBar = getQuotaBarClass(gWk);
      const c5hText = getQuotaTextClass(c5h);
      const c5hBar = getQuotaBarClass(c5h);

      const quotaGridHtml = `
        <div class="pool-quota-grid">
          <div class="pool-quota-cell">
            <div class="pool-quota-header">
              <span class="pool-quota-label">Gemini 5h</span>
              <span class="pool-quota-val ${g5hText}">${g5h}%</span>
            </div>
            <div class="pool-quota-track">
              <div class="pool-quota-fill ${g5hBar}" style="width: ${g5h}%;"></div>
            </div>
          </div>
          <div class="pool-quota-cell">
            <div class="pool-quota-header">
              <span class="pool-quota-label">Weekly</span>
              <span class="pool-quota-val ${gWkText}">${gWk}%</span>
            </div>
            <div class="pool-quota-track">
              <div class="pool-quota-fill ${gWkBar}" style="width: ${gWk}%;"></div>
            </div>
          </div>
          <div class="pool-quota-cell">
            <div class="pool-quota-header">
              <span class="pool-quota-label">Claude/3P</span>
              <span class="pool-quota-val ${c5hText}">${c5h}%</span>
            </div>
            <div class="pool-quota-track">
              <div class="pool-quota-fill ${c5hBar}" style="width: ${c5h}%;"></div>
            </div>
          </div>
        </div>
      `;

      const item = document.createElement('div');
      item.className = `profile-item ${isActive ? 'is-active' : ''}`;

      const avatarHtml = pic ? `
        <img class="avatar-sm-img" src="${escapeHtml(pic)}" alt="" onerror="this.style.display='none'; this.nextElementSibling.style.display='flex';" />
        <div class="avatar-sm-img" style="display:none; align-items:center; justify-content:center; font-weight:700; color:white; font-size:11px; background:${getAvatarGradient(displayName)};">${initial}</div>
      ` : `
        <div class="avatar-sm-img" style="display:flex; align-items:center; justify-content:center; font-weight:700; color:white; font-size:11px; background:${getAvatarGradient(displayName)};">${initial}</div>
      `;

      const aliasPill = (p.Name && p.Name.toLowerCase() !== displayName.toLowerCase())
        ? `<span style="font-size: 9px; padding: 1px 4px; border-radius: 4px; background: rgba(255,255,255,0.06); color: var(--text-secondary);">${escapeHtml(p.Name)}</span>`
        : '';

      const actionsHtml = isActive
        ? `<span class="active-tag"><span class="badge-active-pulse"></span>Active</span>`
        : `
          <button class="btn btn-switch btn-sm" data-name="${escapeHtml(p.Name)}" title="Switch to this account">
            <svg width="10" height="10" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round">
              <polyline points="9 18 15 12 9 6"></polyline>
            </svg>
            Switch
          </button>
          <button class="btn btn-delete btn-sm" data-name="${escapeHtml(p.Name)}" title="Delete profile">
            <svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
              <polyline points="3 6 5 6 21 6"></polyline>
              <path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6m3 0V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"></path>
            </svg>
          </button>
        `;

      item.innerHTML = `
        <div class="profile-top-row">
          <div class="profile-left">
            ${avatarHtml}
            <div class="profile-details">
              <div class="profile-name">
                <span>${escapeHtml(displayName)}</span>
                ${aliasPill}
                ${getPlanChipHtml(p.Plan || p.plan)}
              </div>
              <div class="profile-email">${escapeHtml(p.Email || '')}</div>
            </div>
          </div>
          <div class="profile-actions">
            ${actionsHtml}
          </div>
        </div>
        ${quotaGridHtml}
      `;

      profilesListEl.appendChild(item);
    });

    // Attach switch event listeners
    document.querySelectorAll('.btn-switch').forEach(btn => {
      btn.addEventListener('click', async (e) => {
        const name = e.currentTarget.getAttribute('data-name');
        btn.disabled = true;
        btn.textContent = 'Switching...';
        try {
          const switchRes = await fetchApi('/api/switch', {
            method: 'POST',
            body: JSON.stringify({ name })
          });
          const resJson = await switchRes.json();
          if (resJson.success) {
            showToast(`Switched to '${name}'! Reloading window...`);
            await loadStatus();
            try { fetchApi('/api/reload'); } catch (e) { }
            setTimeout(() => {
              triggerAutoReload();
            }, 300);
          } else {
            alert('Switch failed: ' + (resJson.error || 'Unknown error'));
            btn.disabled = false;
          }
        } catch (err) {
          alert('Error switching account: ' + err.message);
          btn.disabled = false;
        }
      });
    });

    // Attach delete event listeners
    document.querySelectorAll('.btn-delete').forEach(btn => {
      btn.addEventListener('click', async (e) => {
        const name = e.currentTarget.getAttribute('data-name');
        if (!confirm(`Are you sure you want to delete profile '${name}'?`)) return;
        try {
          const delRes = await fetchApi('/api/delete', {
            method: 'POST',
            body: JSON.stringify({ name })
          });
          const resJson = await delRes.json();
          if (resJson.success) {
            showToast(`Deleted profile '${name}'.`);
            await loadStatus();
          } else {
            alert('Delete failed: ' + (resJson.error || 'Unknown error'));
          }
        } catch (err) {
          alert('Error deleting profile: ' + err.message);
        }
      });
    });

  } catch (err) {
    console.error('Failed to load status:', err);
    emailEl.textContent = 'Error loading status';
  }
}

function escapeHtml(text) {
  if (!text) return '';
  return text
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#039;');
}

// Initial setup
document.addEventListener('DOMContentLoaded', () => {
  loadStatus();

  // Periodic status poll (every 20 seconds)
  setInterval(() => {
    loadStatus();
  }, 20000);

  // Refresh button
  document.getElementById('btn-refresh').addEventListener('click', () => {
    loadStatus();
    showToast('Refreshed accounts pool & quotas.');
  });

  // Sync All Quotas button
  const syncBtn = document.getElementById('btn-sync-all-quotas');
  if (syncBtn) {
    syncBtn.addEventListener('click', async () => {
      const icon = document.getElementById('sync-icon');
      syncBtn.disabled = true;
      if (icon) icon.classList.add('spin');
      showToast('Syncing live quotas across all accounts...');

      try {
        const res = await fetchApi('/api/sync-quotas', { method: 'POST' });
        const data = await res.json();
        if (data && data.success) {
          showToast('All account quotas refreshed!');
          await loadStatus();
        } else {
          alert('Sync error: ' + (data.error || 'Unknown error'));
        }
      } catch (err) {
        alert('Error syncing quotas: ' + err.message);
      } finally {
        syncBtn.disabled = false;
        if (icon) icon.classList.remove('spin');
      }
    });
  }

  // Save Current button
  document.getElementById('btn-save-current').addEventListener('click', async () => {
    const input = document.getElementById('new-profile-name');
    const name = input.value.trim();

    try {
      const res = await fetchApi('/api/save', {
        method: 'POST',
        body: JSON.stringify({ name })
      });
      const data = await res.json();
      if (data.success) {
        showToast('Saved current Google account to pool!');
        input.value = '';
        await loadStatus();
      } else {
        alert('Save failed: ' + (data.error || 'Unknown error'));
      }
    } catch (err) {
      alert('Error saving profile: ' + err.message);
    }
  });

  // Auto-Rotate Next button
  document.getElementById('btn-rotate-next').addEventListener('click', async () => {
    try {
      const res = await fetchApi('/api/next', {
        method: 'POST'
      });
      const data = await res.json();
      if (data.success) {
        showToast('Rotated to next account! Reloading window...');
        await loadStatus();
        try { fetchApi('/api/reload'); } catch (e) { }
        setTimeout(() => {
          triggerAutoReload();
        }, 300);
      } else {
        alert('Rotation failed: ' + (data.error || 'Add at least 2 profiles to rotate.'));
      }
    } catch (err) {
      alert('Error rotating account: ' + err.message);
    }
  });
});
