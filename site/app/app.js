// Shared helpers for Lending Kit pages
const LK = {
  api: location.origin + '/webhook/lk/api',
  async call(action, data = {}) {
    const r = await fetch(LK.api, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(Object.assign({ action }, data)) });
    if (!r.ok) throw new Error('Server error ' + r.status);
    return r.json();
  },
  esc(s) { return String(s == null ? '' : s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c])); },
  peso(n) { return '₱' + Number(n || 0).toLocaleString('en-PH', { minimumFractionDigits: 0, maximumFractionDigits: 2 }); },
  freq(f) { return ({ daily: 'Daily', weekly: 'Weekly', semi_monthly: '15th/30th', monthly: 'Monthly' })[f] || f; },
  store: {
    get(k) { try { return localStorage.getItem(k); } catch (e) { return null; } },
    set(k, v) { try { localStorage.setItem(k, v); } catch (e) {} },
    del(k) { try { localStorage.removeItem(k); } catch (e) {} }
  },
  msg(el, text, ok) { el.innerHTML = text ? '<div class="msg ' + (ok ? 'ok' : 'err') + '">' + LK.esc(text) + '</div>' : ''; },
  arrearsTag(a, inst) {
    if (!(a > 0)) return '<span class="tag grn">Updated</span>';
    const n = inst > 0 ? Math.round(a / inst) : 0;
    return '<span class="tag ' + (n >= 3 ? 'red' : 'yel') + '">' + (n ? n + ' missed · ' : '') + LK.peso(a) + '</span>';
  }
};
