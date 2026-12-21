// All percentages, predictions and account permissions originate on the server.
const $ = id => document.getElementById(id);
const known = Number.isFinite;
const plans = {max:'Max', pro:'Pro', ultra:'Ultra', 'team-premium':'Team Premium', 'team-standard':'Team Standard', plus:'Plus', team:'Team', go:'Go', 'go-plus':'Go Plus', 'pro-100':'Pro 100', 'pro-200':'Pro 200', 'pro-500':'Pro 500', 'ultra-5x':'Ultra', 'ultra-20x':'Ultra', unknown:'套餐未知'};
const periods = {'7d':'7 天','5h':'5 小时','fable/7d':'Fable 周','month':'月额度'};
let selected = 'claude';
const expandedByProvider = new Map();
let overviewOffset = 0;
export function resetNavigation() {
  selected = 'claude';
  expandedByProvider.clear();
  overviewOffset = 0;
}
let left = false;
const value = n => known(n) ? Math.round(n) + '%' : '—';
const pct = (n, estimated = false) => !known(n) ? '—' : (estimated ? '≈' : '') + value(left ? 100 - n : n);
const two = n => String(n).padStart(2, '0');
function relative(d, past) {
  const now = new Date();
  if (past) {
    const minutes = Math.floor((now - d) / 60000);
    if (minutes < 1) return '刚刚';
    if (minutes < 60) return `${minutes} 分钟前`;
    if (minutes < 1440) return `${Math.floor(minutes/60)} 小时前`;
    return `${Math.floor(minutes/1440)} 天前`;
  }
  // Compare local calendar dates even when a daylight-saving change shortens a day.
  const midnight = date => Date.UTC(date.getFullYear(),date.getMonth(),date.getDate());
  const days = (midnight(d) - midnight(now)) / 86400000;
  const day = ['今天','明天','后天'][days] ||
    (days >= 3 && days <= 7 ? `${days} 天后` : `${d.getMonth()+1}/${d.getDate()}`);
  return `${day} ${d.getHours()}:${two(d.getMinutes())}`;
}
function countdown(iso) {
  const minutes = Math.ceil((Date.parse(iso) - Date.now()) / 60000);
  if (minutes <= 0) return '待重置';
  if (minutes < 60) return `${minutes} 分钟后`;
  if (minutes < 1440) return `${Math.floor(minutes / 60)} 小时后`;
  return `${Math.floor(minutes / 1440)} 天后`;
}
function shortReset(iso) {
  const node = moment(iso);
  if (node === '—') return node;
  node.className = 'countdown';
  node.textContent = countdown(iso);
  return node;
}
function moment(iso, past = false) {
  if (!iso || !known(Date.parse(iso))) return '—';
  const d = new Date(iso);
  const node = el('time',past ? 'age' : '',relative(d,past));
  node.dateTime = iso;
  node.title = `${d.getFullYear()}-${two(d.getMonth()+1)}-${two(d.getDate())} ` +
    `${two(d.getHours())}:${two(d.getMinutes())}:${two(d.getSeconds())}`;
  return node;
}
// Keep ages current between syncs without replacing open rows or focused controls.
setInterval(() => {
  if (document.hidden) return;
  for (const node of document.querySelectorAll('#board time, #last-sync time')) {
    const next = node.classList.contains('countdown') ? countdown(node.dateTime) : relative(new Date(node.dateTime),node.classList.contains('age'));
    if (node.textContent !== next) node.textContent = next;
  }
},60000);
function el(tag, cls, ...children) {
  const node = document.createElement(tag);
  if (cls) node.className = cls;
  for (const child of children) if (child != null) node.append(child);
  return node;
}
const span = (cls, ...children) => el('span', cls, ...children);
function logo(id) {
  const img = el('img', 'logo ' + id);
  const file = id === 'opencode-go' ? 'opencode' : id;
  if (['claude','codex','gemini','opencode-go'].includes(id)) img.src = `/${file}.png`; img.alt = '';
  return img;
}
function track(used, tick, cap) {
  const bar = span('track');
  const label = ['原始已用 ' + value(used)];
  function part(name, x) {
    if (!known(x)) return;
    const mark = span(name);
    mark.dataset.at = String(x);
    mark.style.setProperty('--at', Math.max(0,Math.min(100, x)) + '%');
    bar.append(mark);
  }
  part('fill', used); part('tick', tick);
  if (known(tick)) label.push('匀速 ' + value(tick));
  if (known(cap) && cap < 100) { part('cap', cap); label.push('上限 ' + value(cap)); }
  bar.title = label.join(' · ');
  bar.setAttribute('role', 'img'); bar.setAttribute('aria-label', bar.title);
  return bar;
}
function pace(n) {
  if (!known(n)) return span('pace', '—');
  const amount = Math.round(Math.abs(n));
  if (!amount) return span('pace', '±0%');
  const sign = (n > 0) === left ? '-' : '+';
  const badge = span('pace ' + (n > 0 ? 'fast' : 'slow'), `${sign}${amount}%`);
  badge.title = `较匀速预期${n > 0 ? '多用' : '少用'} ${amount} 个百分点`;
  return badge;
}
function button(cls, action, ...children) {
  const node = el('button', cls, ...children);
  node.type = 'button';
  node.onclick = action;
  return node;
}
const planName = plan => (Object.hasOwn(plans, plan) ? plans[plan] : plan) || '套餐未知';
const perspective = () => left ? '剩余' : '已用';
const credits = new Intl.NumberFormat('zh-CN', {minimumFractionDigits:2, maximumFractionDigits:2});
function recovery(n) {
  return known(n) ? (left ? '+' : '-') + value(n) : '—';
}
function emptyForecast(pools) {
  if (!pools.length || pools.some(p => !known(p?.usedPct) || (p.usedPct === 0 && p.estimated))) {
    return '缺少用量数据，暂时无法预测';
  }
  if (pools.every(p => p.usedPct === 0)) return '';
  if (pools.some(p => p.usedPct > 0 && !p.nextResetAt && !known(p.expectedUsedPct))) {
    return '缺少重置时间，暂时无法预测';
  }
  return '未来七天没有预计重置';
}
function upcoming(p) {
  if (!p.nextResetAt) return span('upcoming',emptyForecast([p]));
  return span('upcoming',moment(p.nextResetAt),' 重置',
    known(p.recoveryPp) ? el('strong','gain',' ' + recovery(p.recoveryPp)) : null);
}
function quota(p) {
  return span('quota',el('small','',perspective()),' ',span('pct',pct(p.usedPct,p.estimated)));
}
function hasFable(d) {
  return d.id === 'claude' && (d.fable || known(d.usableFablePct) ||
    d.accounts.some(a => a.windows.some(w => w.period === 'fable/7d')));
}
function fableMeter(d) {
  const f = d.fable;
  const name = span('name','Fable');
  const node = span('submeter',span('line',name,f ? quota(f) : null));
  if (f) node.append(track(f.usedPct,f.expectedUsedPct),span('meta',pace(f.paceUsedPp),upcoming(f)));
  return node;
}
// Diagnostics are public, identity-free explanations. Never repeat a mailbox in a note.
function message(text) {
  return typeof text === 'string' && !text.includes('@') ? text.trim() : '';
}
function issues(item) {
  if (!Array.isArray(item?.issues)) return [];
  return item.issues.filter(i => message(i?.message) &&
    !(i.affects?.length && i.affects.every(field => field === 'wallet')));
}
function primaryIssue(notes) {
  return notes.find(i => i.actionRequired) || notes[0];
}
function weeklyNote(p) {
  // In schema 1 a null reason explicitly rules out an issue with the common week.
  if (p.reason === null) return '';
  const reason = message(p.reason);
  // Old servers use the same label for age and collection errors.
  if (reason === '上次读数已过期或同步失败') return '';
  if (reason === '部分窗口或重置时间未知') {
    if (!known(p.usedPct)) return '周额度读数不完整';
    return known(p.expectedUsedPct) ? '' : '周额度重置时间不完整，暂时无法计算配速';
  }
  if (reason === '部分账号重置后待读') return '部分账号重置后使用估算值';
  const weekly = issues(p).find(i => (!i.window || i.window === '7d') &&
    (!i.affects?.length || i.affects.some(field => ['weekly','summary','7d'].includes(field))));
  return reason || weekly?.message || {auth:'采集端需登录',missing:'暂无周额度读数',estimated:'估算'}[p.status];
}
function reading(item, retained) {
  const time = moment(item.observedAt,true);
  if (retained) return span('read',time === '—' ? '沿用上次读数' : span('','沿用 ',time,'的读数'));
  if (item.cached) return span('read','缓存读数',time === '—' ? '，时间未知' : span('',' · ',time));
  return span('read',time);
}
function weekly(p, title) {
  const tag = title.tagName === 'H2' ? 'div' : 'span';
  const retained = known(p.usedPct) && weeklyNote(p) && (p.status === 'auth' || p.status === 'stale' ||
    issues(p).some(i => !i.window && ['refresh_failed','auth'].includes(i.code)));
  return el(tag,'weekly',el(tag,'line',title,quota(p)),track(p.usedPct,p.expectedUsedPct),
    span('meta',pace(p.paceUsedPp),reading(p,retained),upcoming(p)));
}
// Sum every displayed account's weekly multiplier; omit it if any is unknown.
function totalMultiplier(accounts) {
  const weights = accounts.map(a => a.windows.find(w => w.period === '7d')?.weight);
  if (!weights.length || !weights.every(w => known(w) && w > 0)) return null;
  const total = weights.reduce((n,w) => n + w,0);
  if (!known(total) || total <= 0) return null;
  return `${Number(total.toFixed(2))}×`;
}
function accountSummary(accounts, counts) {
  if (!counts) return [];
  const nodes = [span('count', `${accounts.length} 个账号`)];
  const total = totalMultiplier(accounts);
  if (total) nodes.push(span('weight', `合计 ${total}`));
  return nodes;
}
function pool(p, d, select, view, counts, funds) {
  const name = span('name',span('provider',logo(p.id),p.label,d ? span('chev') : null));
  if (d) name.append(...accountSummary(d.accounts, counts));
  const node = el(d ? 'button' : 'div', 'pool',weekly(p,name));
  node.dataset.provider = p.id;
  const note = weeklyNote(p);
  if (note) node.append(span('warning',note));
  const block = el('div','block',node);
  if (!d) return block;
  const active = p.id === selected && view !== 'forecast';
  node.type = 'button';
  node.setAttribute('aria-pressed', active);
  node.setAttribute('aria-controls','accounts');
  node.onclick = () => select(p.id);
  block.classList.toggle('selected', active);
  if (hasFable(d)) {
    const sub = fableMeter(d);
    sub.id = 'fable';
    node.append(sub);
  }
  if (funds?.balance || funds?.count) node.append(walletLine(funds));
  return block;
}
function windowTrack(w) {
  return track(w?.displayUsed, w?.displayExpected, w?.effective ? null : w?.capPct);
}
function fullWindowUsed(w, unused) {
  if (unused) return 0;
  if (known(w?.rawUsedPct)) return Math.min(100, Math.max(0, w.rawUsedPct));
  return known(w?.usedPct) ? Math.min(100, Math.max(0, w.usedPct)) : null;
}
function fullWindowExpected(w, resetAt, used) {
  if (!known(used) || !resetAt || !known(w?.capPct) || w.capPct <= 0 || !known(w?.expectedUsedPct))
    return null;
  return Math.min(100, w.capPct) * Math.min(100, Math.max(0, w.expectedUsedPct)) / 100;
}
const owner = a => a.email?.trim() || a.label;
// The server key survives renames and duplicate labels. Older snapshots lack it.
const accountId = a => a.accountKey ?? owner(a);
// Remember only the switch for this tab. No identities in DOM attributes or storage.
const privacy = $('privacy');
const names = new WeakMap();
let emailsHidden = false;
function ownerName(account,number) {
  const name = el('span','owner');
  names.set(name,{account,number});
  updateName(name);
  return name;
}
function updateName(node) {
  const {account, number} = names.get(node);
  node.replaceChildren();
  if (emailsHidden) {
    node.textContent = `账号 ${number}`;
    node.removeAttribute('title');
    return;
  }
  const email = account.email?.trim();
  const remark = account.remark?.trim();
  if (remark) {
    node.append(el('strong','remark',remark));
    if (email) {
      node.append(' ', el('span','email',email));
      node.title = email;
    }
    return;
  }
  node.removeAttribute('title');
  node.textContent = owner(account);
}
function applyPrivacy(hide) {
  emailsHidden = hide;
  privacy.title = hide ? '显示邮箱' : '隐藏邮箱';
  privacy.setAttribute('aria-label',privacy.title);
  privacy.querySelector('use').setAttribute('href',hide ? '#eye-off' : '#eye');
  $('accounts').querySelectorAll('.owner').forEach(updateName);
}
function restorePrivacy() {
  let hide = emailsHidden;
  try { hide = sessionStorage.getItem('qp.hideEmails') === '1'; } catch { /* Storage unavailable. */ }
  applyPrivacy(hide);
}
privacy.onclick = () => {
  applyPrivacy(!emailsHidden);
  try {
    if (emailsHidden) sessionStorage.setItem('qp.hideEmails','1');
    else sessionStorage.removeItem('qp.hideEmails');
  } catch { /* Keep the in-memory choice for this page. */ }
};
restorePrivacy();
// A cached history entry may predate a privacy change on another page in this tab.
window.addEventListener('pagehide', e => { if (e.persisted) $('accounts').replaceChildren(); });
window.addEventListener('pageshow', e => { if (e.persisted) restorePrivacy(); });
function walletValues(w, now, legacy = false) {
  const balance = known(w.credits) && w.credits > 0 ? credits.format(w.credits) : null;
  const dates = Array.isArray(w.expiries) ? w.expiries : [];
  // Only old pooled responses can supply dates without a card count.
  let count = legacy && w.quantity === undefined ? dates.length : w.quantity;
  if (!Number.isSafeInteger(count) || count < 0 || (!legacy && count > 1000)) count = 0;
  const cards = [];
  for (const iso of dates.slice(0,count)) {
    const at = typeof iso === 'string' ? Date.parse(iso) : NaN;
    if (!known(at)) continue;
    if (at <= now) count--;
    else cards.push({iso,at,soon:at - now < 86400000});
  }
  cards.sort((a,b) => a.at - b.at);
  return {balance,count,cards};
}
function codexWallet(data, now) {
  const d = data.details.codex;
  if (!d?.wallet || !data.scopes?.includes('detail') || !data.scopes.includes('wallet')) return null;
  const accounts = d.accounts.map(a => a.wallet && walletValues(a.wallet,now));
  const total = walletValues(d.wallet,now,true);
  if (accounts.length && accounts.every(Boolean)) {
    // Carry the source account with each dated card, even when two dates match.
    total.count = accounts.reduce((n,w) => n + w.count,0);
    total.cards = accounts.flatMap((w,i) => w.cards.map(card =>
      ({...card,account:d.accounts[i],number:i+1}))).sort((a,b) => a.at - b.at);
  }
  return {...total, accounts};
}
function walletLine({balance,count,cards}, total = true) {
  if (!balance && !count) return null;
  return span(total ? 'wallet-line' : 'wallet-line account-wallet',
    balance ? span('',balance,total ? ' 积分' : ' Credits') : null,
    count ? span('',total ? `${count} 张重置卡` : `重置卡 ${count} 张`) : null,
    cards.length ? expiryLabel(cards[0]) : null);
}
function expiryLabel(card) {
  return span(card.soon ? 'expiry soon' : 'expiry',moment(card.iso),' 到期');
}
function cardRow(card, index) {
  return el('div','card-expiry line',card.account ? ownerName(card.account,card.number)
    : span('',`重置卡 ${index+1}`),expiryLabel(card));
}
function displayWindow(w, account) {
  const estimated = w.estimated || w.status === 'estimated';
  const effective = w.period === 'fable/7d' && Object.hasOwn(w, 'effectiveUsedPct');
  const unused = effective
    ? w.effectiveUsedPct === 0 && w.rawUsedPct === 0 && w.resetAt == null &&
      !estimated && !account.failed && !account.cached && (!w.status || w.status === 'unused')
    : w.rawUsedPct === 0 && w.resetAt == null &&
      !estimated && !account.failed && !account.cached && (!w.status || w.status === 'unused');
  const resetAt = known(Date.parse(w.resetAt)) ? w.resetAt : null;
  const notes = [...issues(w), ...issues(account).filter(i => i.window === w.period)];
  let note = primaryIssue(notes)?.message;
  if (estimated) note ||= '重置后估算';
  else if (effective && !known(w.effectiveUsedPct) && known(w.rawUsedPct)) note ||= '缺少通用周额度，无法计算有效额度';
  else if (!known(w.usedPct) && !unused) note ||= known(w.rawUsedPct) ? '无法计算额度比例' : '未返回用量';
  else if (!resetAt && w.rawUsedPct > 0) note = '未返回重置时间，暂时无法计算配速';
  const displayUsed = effective
    ? (known(w.effectiveUsedPct) ? Math.min(100, Math.max(0, w.effectiveUsedPct)) : null)
    : fullWindowUsed(w, unused);
  const displayExpected = effective
    ? (known(w.effectiveExpectedUsedPct) ? Math.min(100, Math.max(0, w.effectiveExpectedUsedPct)) : null)
    : fullWindowExpected(w, resetAt, displayUsed);
  const displayPace = effective
    ? (known(w.effectivePaceUsedPp) ? w.effectivePaceUsedPp : null)
    : known(displayUsed) && known(displayExpected) ? displayUsed - displayExpected : null;
  return {...w,estimated,effective,unused,note,resetAt,
    usedPct:effective ? w.effectiveUsedPct : unused ? 0 : w.usedPct,
    expectedUsedPct:effective ? w.effectiveExpectedUsedPct : resetAt && known(w.usedPct) ? w.expectedUsedPct : null,
    displayUsed,displayExpected,displayPace};
}
function accountWindow(w) {
  const delta = known(w.displayPace) ? w.displayPace : null;
  const node = span('window',span('line',span('period',periods[w.period] || w.period),
    el('strong','amount',pct(w.displayUsed,w.estimated))),windowTrack(w),
    w.resetAt ? span('line when',shortReset(w.resetAt),known(delta) ? pace(delta) : null) : null,
    w.unused ? span('when','尚未使用') : w.note ? span('warning',w.note) : null);
  node.dataset.period = w.period;
  if (w.period === 'fable/7d') node.classList.add('extra-period');
  return node;
}
function account(a, number, funds) {
  const week = a.windows.find(w => w.period === '7d');
  const plan = planName(a.plan);
  const tier = known(week?.weight) ? `${plan} · ${week.weight}×` : plan;
  const windows = a.windows.map(w => displayWindow(w,a));
  const notes = issues(a).filter(i => !i.window && !(a.cached && i.code === 'cached') &&
    !windows.some(w => w.note === i.message));
  const note = primaryIssue(notes)?.message || (a.failed ? '刷新失败' : '');
  const retained = a.failed && windows.some(w => known(w.rawUsedPct));
  if (!week) windows.unshift({period:'7d',note:note ? null : '暂无周额度读数'});
  const summary = el('summary','',span('identity-line',ownerName(a,number),span('tier',tier),
    span('row-end',reading(a,retained),span('chev'))),
    note ? span('warning',note) : null,
    span('measurement',...windows.map(accountWindow)));
  const more = el('div','expanded');
  for (const w of windows) {
    if (!week && w.period === '7d') continue;
    const hints = [];
    if (known(w.weight)) hints.push(`${w.weight}×`);
    if (!w.effective && known(w.capPct)) {
      hints.push(`上限 ${value(w.capPct)}`);
      if (w.capPct < 100) hints.unshift(`原始已用 ${value(w.rawUsedPct)}`);
    }
    if (known(w.displayExpected)) hints.push(`匀速${perspective()} ${pct(w.displayExpected)}`);
    more.append(el('div','breakdown',span('period',periods[w.period] || w.period),
      span('hint',hints.join(' · ')),w.resetAt ? span('when',moment(w.resetAt),' 重置') : null));
  }
  if (funds) {
    const line = walletLine(funds,false);
    if (line) summary.append(line);
    more.append(...funds.cards.map(cardRow));
  }
  return el('details','entry',summary,more);
}
function scheduleList(d, period, heading, events, meter) {
  const list = el('ol','events');
  for (const event of events) {
    const row = el('li','reset-row',moment(event.at),el('strong','gain',recovery(event.recoveryPp)));
    const owners = span('reset-owners');
    d.accounts.forEach((account,i) => {
      if (!account.windows.some(w => w.period === period && w.resetAt === event.at && w.usedPct > 0)) return;
      if (owners.childNodes.length) owners.append('、');
      owners.append(ownerName(account,i+1));
    });
    if (owners.childNodes.length) row.append(owners);
    list.append(row);
  }
  const name = period === '7d' ? 'common' : 'fable';
  const note = events.length ? '' : emptyForecast([meter]);
  return el('section','schedule ' + name,el('h3','',heading),
    events.length ? list : note ? el('p','empty',note) : null);
}
function schedules(d,p,events) {
  const multiple = hasFable(d);
  const weekly = events.filter(e => e.id === d.id);
  const node = el('div','schedules',scheduleList(d,'7d',
    multiple ? '通用 · 未来七天重置' : '未来七天重置',weekly,p));
  if (multiple) {
    // Servers predating the schedule expose just the first Fable reset.
    const f = d.fable;
    const rows = f?.events ?? (f?.nextResetAt ? [{at:f.nextResetAt,recoveryPp:f.recoveryPp}] : []);
    node.append(scheduleList(d,'fable/7d',f?.events ? 'Fable · 未来七天重置' : 'Fable · 下次重置',rows,f));
  }
  return node;
}
// The available height changes with rotation, zoom and offline notices.
const stage = $('stage');
function revealSummary(summary) {
  const header = stage.querySelector('.provider-head');
  if (!header || header.classList.contains('flow')) return;
  const top = header.getBoundingClientRect().bottom + 5;
  const row = summary.getBoundingClientRect();
  const bottom = stage.getBoundingClientRect().bottom - 5;
  if (row.top < top) stage.scrollTop += row.top - top;
  else if (row.bottom > bottom) stage.scrollTop += Math.min(row.top - top, row.bottom - bottom);
}
stage.addEventListener('focusin',event => {
  if (event.target.matches('.entry summary')) revealSummary(event.target);
});
stage.addEventListener('toggle',event => {
  if (event.target.open && event.target.contains(document.activeElement)) {
    revealSummary(event.target.querySelector('summary'));
  }
},true);
const inset = new ResizeObserver(() => {
  const header = stage.querySelector('.provider-head');
  const height = header?.offsetHeight || 0;
  const pin = height + 110 <= stage.clientHeight;
  header?.classList.toggle('flow',!pin);
  stage.style.setProperty('--header-inset',(pin ? height + 6 : 0) + 'px');
  if (document.activeElement?.matches('.entry summary')) revealSummary(document.activeElement);
});
function showAccounts(d,p,view,preserve,funds,events,counts) {
  const target = $('accounts');
  target.hidden = !d || view === 'forecast';
  const previous = target.dataset.provider;
  const key = node => accountId(names.get(node.querySelector('.owner')).account);
  const focus = document.activeElement?.closest('.entry');
  const restore = preserve && previous === d?.id && focus ? key(focus) : null;
  if (previous) {
    expandedByProvider.set(previous,new Set([...target.querySelectorAll('.entry[open]')].map(key)));
  }
  target.dataset.provider = target.hidden ? '' : d.id;
  const opened = expandedByProvider.get(d?.id);
  inset.disconnect();
  inset.observe(stage);
  target.replaceChildren();
  if (target.hidden) return;
  const title = el('h2','name',span('provider',logo(d.id),d.label));
  title.append(...accountSummary(d.accounts, counts));
  const header = el('div','provider-head',weekly(p,title));
  if (hasFable(d)) header.append(fableMeter(d));
  if (funds?.balance || funds?.count) header.append(walletLine(funds));
  target.append(header);
  inset.observe(header);
  const note = weeklyNote({...p,...d});
  const entries = d.accounts;
  let refocus;
  for (const [index,a] of entries.entries()) {
    const row = account(a,index+1,funds?.accounts[index]);
    row.open = opened?.has(accountId(a)) ?? false;
    target.append(row);
    if (restore && restore === accountId(a)) refocus = row.querySelector('summary');
  }
  // An account or window may already be showing the same explanation.
  if (note && ![...target.querySelectorAll('.warning')].some(n => n.textContent === note)) {
    header.after(el('p','warning',note));
  }
  if (!entries.length && !note) target.append(el('p','empty','暂无账号读数'));
  if (funds?.cards.length) {
    const list = el('section','card-list',el('h3','','重置卡'),...funds.cards.map(cardRow));
    list.id = 'wallet';
    target.append(list);
  }
  if (entries.length) target.append(schedules(d,p,events));
  refocus?.focus({preventScroll:true});
}
function timeline(data, select, all) {
  const pools = new Map(data.summary.pools.map(p => [p.id,p]));
  function populate(target, events) {
    if (!events.length) {
      const note = emptyForecast(data.summary.pools);
      if (note) target.append(el('p','empty',note));
      return;
    }
    const list = el('ol','events');
    for (const event of events) {
      const pool = pools.get(event.id);
      if (!pool) continue;
      const row = data.details[event.id] ? button('event',() => select(event.id)) : el('div','event');
      row.append(moment(event.at),span('vendor',logo(event.id),pool.label),
        el('strong','gain',recovery(event.recoveryPp)));
      list.append(el('li','',row));
    }
    target.append(list);
  }
  const events = data.forecast.events;
  $('recent').replaceChildren();
  populate($('recent'),events.slice(0,3));
  $('forecast').hidden = !all;
  $('forecast').replaceChildren();
  if (all) {
    $('forecast').append(el('div','line section-title',el('h2','','七天重置预测'),span('read','按当前用量')));
    populate($('forecast'),events);
  }
}
export function updateNavigation() {
  const active = !$('options').hidden ? 'mobile-settings' :
    $('panels').dataset.view === 'forecast' ? 'calendar' : 'home';
  for (const item of $('navigation').querySelectorAll('button')) {
    item.setAttribute('aria-pressed', item.id === active);
  }
}
export function dashboard(data, mode, lastSync, counts) {
  left = mode === 'left';
  privacy.hidden = !Object.values(data.details).some(d => d?.accounts?.length);
  $('last-sync').classList.toggle('off',!!$('notice').textContent);
  $('last-sync').replaceChildren(moment(new Date(lastSync).toISOString(),true),' 同步');

  const pools = data.summary.pools;
  if (!data.details[selected]) selected = pools.find(p => data.details[p.id])?.id || 'claude';
  const select = (id, view = 'accounts', preserve = false) => {
    const overview = $('overview');
    const focused = document.activeElement?.closest('.pool')?.dataset.provider;
    if ($('pools').offsetHeight) overviewOffset = overview.scrollTop;
    const returning = !preserve && view === 'overview' && $('back').offsetWidth;
    selected = id;
    $('panels').dataset.view = view;
    const calendar = view === 'forecast';
    $('detail-mode').textContent = calendar ? perspective() + '额度变化' : '周额度' + perspective();
    updateNavigation();
    const funds = codexWallet(data,Date.now());
    $('pools').replaceChildren(...pools.map(p =>
      pool(p,data.details[p.id],select,view,counts,p.id === 'codex' ? funds : null)));
    const d = data.details[selected];
    showAccounts(d,pools.find(p => p.id === selected),view,preserve,
      selected === 'codex' ? funds : null,data.forecast.events,counts);
    timeline(data,select,calendar || !d);
    if (!preserve) stage.scrollTop = 0;
    if ($('pools').offsetHeight) overview.scrollTop = overviewOffset;
    const cards = [...$('pools').querySelectorAll('button.pool')];
    if (!preserve && $('back').offsetWidth) $('back').focus({preventScroll:true});
    else if (returning || focused) {
      cards.find(n => n.dataset.provider === (returning ? selected : focused))?.focus({preventScroll:true});
    }
  };
  $('home').onclick = $('back').onclick = () => select(selected,'overview');
  $('calendar').onclick = $('more').onclick = () => select(selected,'forecast');
  select(selected,$('panels').dataset.view,true);
}

export { el, span, button, logo };
