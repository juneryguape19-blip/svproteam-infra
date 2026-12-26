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
    const n = inst > 0 ? Math.ceil(a / inst) : 0;
    return '<span class="tag ' + (n >= 3 ? 'red' : 'yel') + '">' + (n ? n + ' missed · ' : '') + LK.peso(a) + '</span>';
  },
  // one attendance record (time in or time out) as short tags
  attTag(a, kind) {
    if (!a) return '';
    const t = ['<b>' + (kind === 'out' ? 'Out ' : 'In ') + a.time + '</b>'];
    if (a.gps === 'no_signal') t.push('<span class="tag vio">No signal</span>');
    else if (a.in_area === true) t.push('<span class="tag grn">In area</span>');
    else if (a.in_area === false) t.push('<span class="tag red">Outside area · ' + (a.distance >= 1000 ? (a.distance / 1000).toFixed(1) + ' km' : a.distance + ' m') + '</span>');
    else t.push('<span class="tag">Area not set</span>');
    if (a.late) t.push('<span class="tag yel">Late</span>');
    if (a.sent_late_min >= 5) t.push('<span class="tag vio">Sent ' + (a.sent_late_min >= 60 ? Math.round(a.sent_late_min / 6) / 10 + ' h' : a.sent_late_min + ' min') + ' later</span>');
    if (a.lat) t.push('<a target="_blank" rel="noopener" href="https://maps.google.com/?q=' + a.lat + ',' + a.lng + '">Map</a>');
    return t.join(' ');
  },
  FREQS: [['daily', 'Daily'], ['weekly', 'Weekly'], ['semi_monthly', '15th/30th'], ['monthly', 'Monthly']],
  place(l) { return [l.purok, l.barangay ? 'Brgy ' + l.barangay : ''].filter(Boolean).join(', '); },
  // payment record of the whole contract: delays are counted even after they are paid
  rate(l) {
    if (l.rating == null) return '';
    if (l.rating === 'green') return '<span class="tag grn">Good payer</span>';
    return '<span class="tag ' + (l.rating === 'red' ? 'red' : 'yel') + '">' + (l.rating === 'red' ? 'Red flag · ' : '') + l.delays + (l.delays === 1 ? ' delay' : ' delays') + '</span>';
  },
  // status line for one account
  status(l) {
    const t = [LK.rate(l)].filter(Boolean);
    if (l.unsettled > 0) t.push(LK.arrearsTag(l.unsettled, l.installment));
    if (l.paid_today > 0) t.push('<span class="tag grn">Paid today ' + LK.peso(l.paid_today) + '</span>');
    else if (l.due_now > 0) t.push('<span class="tag">Collect ' + LK.peso(l.due_now) + '</span>');
    if (l.penalty > 0) t.push('<span class="tag yel">Penalty ' + LK.peso(l.penalty) + '</span>');
    if (l.visit) t.push('<span class="tag vio">' + LK.esc(l.visit.reason) + (l.visit.promised ? ' · ' + l.visit.promised : '') + '</span>');
    return t.join(' ');
  },
  // collector screen: cards by schedule + Unsettled, list grouped by barangay with running numbers
  renderColl(root, D, opt) {
    opt = opt || {};
    const L = D.loans, uns = L.filter(l => l.unsettled > 0);
    const st = root._st || (root._st = { tab: uns.length ? 'uns' : 'daily', q: '' });
    const card = (key, label, n, sub, cls) => '<button class="fc ' + (cls || '') + (st.tab === key ? ' on' : '') + '" data-tab="' + key + '"><div class="l">' + label + '</div><div class="n">' + n + '</div><div class="s">' + sub + '</div></button>';
    let h = '<div class="cards">' + card('uns', 'Unsettled', uns.length, LK.peso(uns.reduce((a, l) => a + l.unsettled, 0)), 'uns') +
      LK.FREQS.map(f => { const g = L.filter(l => l.frequency === f[0]); return card(f[0], f[1], g.length, g.filter(l => l.target).length + ' to collect today'); }).join('') +
      (opt.receipts ? card('rec', 'Receipts today', D.receipts.length, LK.peso(D.totals.collected)) : '') + '</div>';
    h += '<input class="srch" placeholder="Search name, purok, barangay or loan no." value="' + LK.esc(st.q) + '" style="margin-bottom:6px"><p class="mut sm" style="margin:0 0 6px"><span class="dot green"></span> Good payer &nbsp; <span class="dot yellow"></span> Has delays &nbsp; <span class="dot red"></span> Red flag. Delays count for the whole loan, even after they are paid.</p><div class="lst"></div>';
    root.innerHTML = h;
    const draw = () => {
      const box = root.querySelector('.lst');
      if (st.tab === 'rec') { box.innerHTML = '<div class="card"><table><tbody>' + (D.receipts.map(r => '<tr><td>' + r.time + '</td><td>' + LK.esc(r.receipt) + '</td><td>' + LK.esc(r.borrower) + '</td><td class="r">' + LK.peso(r.amount) + (r.gps === 'no_signal' ? ' <span class="tag vio">no signal</span>' : '') + '</td></tr>').join('') || '<tr><td class="mut">No receipts yet today.</td></tr>') + '</tbody></table></div>'; return; }
      const q = st.q.toLowerCase();
      const rows = (st.tab === 'uns' ? uns : L.filter(l => l.frequency === st.tab)).filter(l => !q || [l.borrower, l.purok, l.barangay, l.loan_no].join(' ').toLowerCase().includes(q));
      let html = st.tab === 'uns' ? '<div class="msg err" style="margin-top:6px">Priority: collect these first. A name leaves this list only when all missed payments are paid. If they cannot pay, record the reason.</div>' : '';
      let cur = null, n = 0;
      rows.forEach(l => { const brgy = l.barangay || 'No barangay';
        if (brgy !== cur) { cur = brgy; n = 0; const cnt = rows.filter(x => (x.barangay || 'No barangay') === brgy).length; html += '<div class="grp"><b>' + LK.esc(brgy === 'No barangay' ? brgy : 'Brgy ' + brgy) + '</b><span class="mut sm">' + cnt + (cnt === 1 ? ' account' : ' accounts') + '</span></div>'; }
        n++;
        html += '<div class="it" data-id="' + l.id + '"><div><span class="no">' + n + '.</span><b>' + LK.esc(l.borrower) + '</b>' + (l.rating ? ' <span class="dot ' + l.rating + '"></span>' : '') + '<div class="mut sm" style="margin-left:28px">' + LK.esc(l.purok || '') + ' · ' + LK.esc(l.loan_no) + ' · ' + LK.freq(l.frequency) + ' ' + LK.peso(l.installment) +
          '</div></div><div class="r">' + (LK.status(l) || '<span class="tag grn">Updated</span>') + '<div class="mut sm">Balance ' + LK.peso(l.balance) + '</div></div></div>'; });
      box.innerHTML = html || '<p class="mut">' + (st.tab === 'uns' ? 'No unsettled accounts. Good work!' : 'No accounts here.') + '</p>';
      box.querySelectorAll('.it').forEach(el => el.onclick = () => opt.onPick && opt.onPick(L.find(l => l.id == el.dataset.id)));
    };
    root.querySelectorAll('.fc').forEach(b => b.onclick = () => { st.tab = b.dataset.tab; LK.renderColl(root, D, opt); });
    root.querySelector('.srch').oninput = e => { st.q = e.target.value; draw(); };
    draw();
  }
};
