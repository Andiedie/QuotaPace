import { el, span, button, logo, updateNavigation } from './dashboard.js';

const $ = id => document.getElementById(id);
const providers = {claude:'Claude',codex:'Codex',gemini:'Gemini','opencode-go':'OpenCode Go'};
const geminiPlans = {unknown:'套餐未知',pro:'Pro',ultra:'Ultra','ultra-5x':'Ultra 5×','ultra-20x':'Ultra 20×'};
const geminiStates = {
  ready:'就绪',pending:'等待采集',missing:'未找到配置',empty:'配置为空',unsafe:'配置不安全',
  auth:'需要登录',unavailable:'暂不可用',duplicate:'账号重复',changed:'账号已变化，请重新开启',disabled:'已关闭',
};
const accountEnabled = account => account.enabled && account.state !== 'changed';
function geminiState(state) {
  const label = Object.hasOwn(geminiStates,state) ? geminiStates[state] : '状态未知';
  return el('div',['ready','pending','disabled'].includes(state) ? 'muted' : 'warning',label);
}
const heading = (name,...actions) => el('div','line form-title',el('h2','',name),...actions);
const inset = (...rows) => el('div','inset',...rows);
const caption = text => el('h3','',text);
const link = (name,action) => button('quiet',action,name);
function message(text, error = false) {
  $('settings-message').textContent = text;
  $('settings-message').classList.toggle('warning',error);
}
function input(name,value,options = {}) {
  const node = el('input');
  Object.assign(node,{type:'text',autocomplete:'off',spellcheck:false,value,...options});
  node.setAttribute('aria-label',name);
  node.setAttribute('autocapitalize','none');
  return node;
}
function toggle(name,checked,change) {
  const node = input(name,'',{type:'checkbox',checked});
  node.setAttribute('role','switch');
  if (change) node.onchange = () => { node.checked = checked; change(!checked); };
  return node;
}
const field = (name,control) => el('label','line setting',span('',name),control);
function savebar(cancel,save) {
  return el('div','actions',span('muted','所有设备'),button('outline',cancel,'取消'),button('primary',save,'保存'));
}
function chip(id,action) {
  const item = button('chip',action,logo(id),providers[id]);
  item.setAttribute('aria-label',providers[id]);
  return item;
}
function sourcePayload(s) {
  const {id,name,url,prefix,enabled,providers} = s;
  return {id,name,url,prefix,enabled,providers};
}

// The server projection lives only while settings are open. Never persist it or a key.
export function settings(request, reset, sync, snapshot) {
  const editor = $('editor');
  const tabs = [...document.querySelectorAll('[data-tab]')];
  let tab, config, pending;

  editor.oninput = () => message('');
  function busy(value) {
    for (const b of [editor,...tabs,$('close-settings'),$('home'),$('calendar')]) b.disabled = value;
  }
  function close() {
    busy(false);
    pending?.abort();
    pending = config = null;
    editor.removeAttribute('aria-busy');
    editor.replaceChildren();
    message('');
    $('options').hidden = $('close-settings').hidden = true;
    $('panels').hidden = $('tools').hidden = false;
    updateNavigation();
  }
  function open() {
    if (!$('options').hidden) return;
    $('options').hidden = $('close-settings').hidden = false;
    $('panels').hidden = $('tools').hidden = true;
    updateNavigation();
    choose('sources');
    tabs[0].focus();
    load();
  }
  function choose(name) {
    if (tab === name && config) return;
    tab = name;
    for (const b of tabs) b.setAttribute('aria-pressed',b.dataset.tab === name);
    $('device').hidden = name !== 'device';
    $('shared').hidden = !$('device').hidden;
    $('settings-body').scrollTop = 0;
    editor.replaceChildren();
    if (config) {
      message('');
      render();
    } else if (pending) preview();
  }
  function preview() {
    if (tab === 'device') return;
    const sources = tab === 'sources';
    const title = heading(sources ? 'Magpie 来源' : '刷新条件');
    const rows = el('div',sources ? 'preview-source' : 'preview-rule',span('placeholder'),span('placeholder'));
    rows.setAttribute('aria-hidden','true');
    editor.replaceChildren(title,inset(rows));
  }
  for (const b of tabs) b.onclick = () => choose(b.dataset.tab);
  async function load(conflict = false) {
    const controller = new AbortController();
    pending = controller;
    message('');
    editor.setAttribute('aria-busy','true');
    preview();
    try {
      const result = await request('settings',null,controller);
      if (pending !== controller) return;
      config = result;
      message(conflict ? '设置已变更，已重新加载。请核对后再保存。' : '',conflict);
      render();
    } catch (error) {
      if (pending !== controller) return;
      if (error.status === 401) return reset('此浏览器的授权已失效，请重新连接。');
      editor.replaceChildren();
      message(error.status === 403 ? error.message :
        error.status === 404 ? '此服务器不支持共享设置。' : '无法读取服务器设置。');
    } finally {
      if (pending === controller) {
        editor.setAttribute('aria-busy','false');
        pending = null;
      }
    }
  }
  async function post(action, fields, restoreAccount) {
    if (pending || !config) return;
    const controller = new AbortController();
    pending = controller;
    busy(true);
    message(action === 'test' ? '正在检测…' : '正在保存…');
    try {
      const body = {deviceId:snapshot().deviceId,revision:config.revision,action,...fields};
      const result = await request('settings',body,controller);
      if (pending !== controller) return;
      if (action === 'test') return message('连接正常，未保存。');
      config = result;
      render(restoreAccount);
      message('已保存到服务器');
      sync();
    } catch (error) {
      if (pending !== controller) return;
      if (error.status === 401) return reset('此浏览器的授权已失效，请重新连接。');
      if ([403,404,409].includes(error.status)) {
        config = null;
        editor.replaceChildren();
        busy(false);
        if (error.status === 403) return message(error.message,true);
        sync();
        return load(error.status === 409);
      }
      message(error.status === 422 ? '无法连接网关，请检查地址、前缀和密钥。' :
        error.status === 400 ? '设置无效，请核对填写内容。' : '请求未完成，请重新读取设置。',true);
    } finally {
      if (pending === controller) {pending = null; busy(false);}
    }
  }
  function render(restoreAccount) {
    if (tab === 'device') return;
    editor.disabled = false;
    $('settings-body').scrollTop = 0;
    if (tab === 'refresh') return refresh();
    if (tab === 'sources') {
      if (restoreAccount && Array.isArray(config.geminiAccounts)) return geminiAccounts(restoreAccount);
      const rows = config.sources.map(s => sourceRow(s));
      const add = link('添加来源', () => editSource({id:'',url:'',name:'',prefix:'',enabled:true,providers:['claude','codex']}));
      add.disabled = rows.length >= 8;
      const enabled = config.geminiEnabled ?? config.refresh.geminiEnabled;
      const hasCaps = config.geminiCaps && ('5h' in config.geminiCaps || '7d' in config.geminiCaps);
      const manage = Array.isArray(config.geminiAccounts) ? link('账号管理',() => geminiAccounts()) :
        hasCaps ? link('上限',() => editGemini()) : null;
      const gemini = el('div','line source-row',span('vendor',logo('gemini'),'Gemini CLI'),
        manage, toggle('Gemini CLI',enabled,enabled => post('gemini',{enabled})));
      editor.replaceChildren(heading('Magpie 来源',add),inset(...rows),
        caption('服务器本机'),inset(gemini));
    }
  }
  function sourceRow(s) {
    const address = s.url.replace(/^https:\/\//,'') + (s.prefix ? ` / ${s.prefix}` : '');
    const title = el('div','line',el('div','identity',el('strong','',s.name),el('div','muted',address)),
      link('编辑',() => editSource(s)),
      toggle(s.name,s.enabled,enabled => post('source',{source:{...sourcePayload(s),enabled}})));
    const labels = s.providers.map(id => span('vendor',logo(id),providers[id]));
    const status = link('检测',() => post('test',{source:sourcePayload(s)}));
    return el('div','source-row',title,el('div','chips',...labels,status));
  }
  function cancel() {message(''); render();}
  function editSource(s) {
    message('');
    const title = heading(s.id ? '编辑来源' : '添加来源');
    if (s.id && s.id !== 'local') {
      const remove = link('移除来源',() => {
        remove.textContent = '确认移除';
        remove.onclick = () => post('remove',{id:s.id});
      });
      remove.classList.add('remove');
      title.append(remove);
    }
    const name = input('显示名称',s.name,{maxLength:64,placeholder:'工作室'});
    const url = input('网关地址',s.url,{type:'url',maxLength:512,readOnly:s.id === 'local',placeholder:'https://magpie.example.org'});
    const key = input('网关密钥','',{type:'password',maxLength:2048,placeholder:s.hasKey ? '已配置 · 留空保留' : '可选'});
    const clear = toggle('清除密钥',false);
    clear.onchange = () => {key.disabled = clear.checked; key.value = '';};
    const prefix = input('转发前缀',s.prefix,{maxLength:128,placeholder:'可选'});
    const enabled = toggle('启用来源',s.enabled);
    const fields = inset(field('显示名称',name),field('网关地址',url),field('网关密钥',key),
      s.hasKey ? field('清除密钥',clear) : null,field('转发前缀',prefix),field('启用来源',enabled));
    const ids = new Set(s.providers);
    const choices = el('div','chips');
    for (const id of ['claude','codex','opencode-go']) {
      const choice = chip(id,() => {
        if (ids.has(id)) ids.delete(id); else ids.add(id);
        choice.setAttribute('aria-pressed',ids.has(id));
        message('');
      });
      choice.setAttribute('aria-pressed',ids.has(id));
      choices.append(choice);
    }
    function submit(action) {
      const source = {id:s.id,name:name.value.trim(),url:url.value.trim().replace(/\/+$/,''),
        prefix:prefix.value.trim(),enabled:enabled.checked,providers:[...ids]};
      if (!source.name || !ids.size) return message('请输入名称并选择供应商。',true);
      if (s.id !== 'local' && !/^https:\/\/[a-z0-9.:-]+(?:\/[a-z0-9_-][a-z0-9._~-]*)*$/i.test(source.url)) {
        return message('请输入有效的 HTTPS 网关地址。',true);
      }
      if (source.prefix && !/^[\w-][\w.-]*(?:\/[\w-][\w.-]*)*$/.test(source.prefix)) return message('请检查转发前缀。',true);
      if (clear.checked) source.clearKey = true;
      else if (key.value) source.key = key.value;
      else if (s.hasKey && source.url !== s.url) return message('地址已更改，请重新输入或清除密钥。',true);
      post(action,{source});
    }
    editor.replaceChildren(title,fields,caption('供应商'),choices,link('检测连接',() => submit('test')),
      savebar(cancel,() => submit('source')));
    $('settings-body').scrollTop = 0;
  }
  function saveAccount({id,enabled,plan,caps}, fromSwitch = false) {
    const limits = {'5h':caps['5h'] ?? null,'7d':caps['7d'] ?? null};
    post('geminiAccount',{id,enabled,plan,caps:limits},{id,fromSwitch});
  }
  function geminiAccounts(restore) {
    message('');
    let target;
    const rows = config.geminiAccounts.map(account => {
      const {id,name,plan,caps,state} = account;
      const identity = el('div','identity',el('strong','',name),geminiState(state));
      const edit = link('编辑',() => editGemini(account));
      edit.setAttribute('aria-label',`编辑 ${name}`);
      const control = toggle(name,accountEnabled(account),enabled => saveAccount({id,enabled,plan,caps},true));
      if (id === restore?.id) target = restore.fromSwitch ? control : edit;
      const summary = el('div','muted gemini-summary',geminiPlans[plan],
        span('',`5 小时上限 ${caps['5h'] ?? 100}%`),span('',`每周上限 ${caps['7d'] ?? 100}%`));
      return el('div','source-row',el('div','line',identity,edit,control),summary);
    });
    const title = heading('Gemini 账号',link('返回来源',cancel));
    title.classList.add('gemini-title');
    const note = (config.geminiEnabled ?? config.refresh.geminiEnabled) ?
      '新账号默认关闭，开启后由服务器采集。' : 'Gemini CLI 总开关已关闭，服务器暂停采集。';
    editor.replaceChildren(title,el('p','muted gemini-note',rows.length ? note : '未发现 Gemini 账号'));
    if (rows.length) editor.append(inset(...rows));
    $('settings-body').scrollTop = 0;
    if (target) {
      target.focus({preventScroll:true});
      target.scrollIntoView({block:'center'});
    }
  }
  function editGemini(account) {
    message('');
    const caps = account ? account.caps : config.geminiCaps;
    function capInput(name, value) {
      return input(name, value == null ? '' : String(value), {
        inputMode:'decimal', placeholder:'100',
      });
    }
    const short = capInput('5 小时额度（%）', caps['5h']);
    const weekly = capInput('每周额度（%）', caps['7d']);
    const fields = inset(field('5 小时额度（%）',short),field('每周额度（%）',weekly));
    fields.classList.add('gemini-fields');
    let enabled, plan;
    if (account) {
      enabled = toggle('启用账号',accountEnabled(account));
      plan = el('select');
      for (const [id,label] of Object.entries(geminiPlans)) plan.add(new Option(label,id));
      plan.value = account.plan;
      fields.prepend(field('启用账号',enabled),field('套餐',plan));
    }
    function percent(node, name) {
      const text = node.value.trim();
      if (!text) return null;
      const value = Number(text);
      if (!/^\d+(?:\.\d{1,2})?$/.test(text) || !(value >= 0.01 && value <= 100)) {
        node.focus();
        message(`${name}需为 0.01 到 100 之间的百分比，最多两位小数。`, true);
        return undefined;
      }
      return value;
    }
    function save() {
      const shortCap = percent(short, '5 小时额度');
      if (shortCap === undefined) return;
      const weeklyCap = percent(weekly, '每周额度');
      if (weeklyCap === undefined) return;
      const caps = {'5h':shortCap,'7d':weeklyCap};
      if (!account) return post('geminiCaps',{geminiCaps:caps});
      saveAccount({id:account.id,enabled:enabled.checked,plan:plan.value,caps});
    }
    editor.replaceChildren(heading(account ? account.name : 'Gemini 上限'));
    if (account) {
      const state = geminiState(account.state);
      state.classList.add('gemini-note');
      editor.append(state);
    }
    editor.append(fields);
    if (account) editor.append(el('p','muted','两项上限分别设置，留空按 100%。'));
    editor.append(savebar(account ? () => geminiAccounts({id:account.id}) : cancel,save));
    $('settings-body').scrollTop = 0;
  }
  function refresh() {
    const minutes = input('账号状态超过（分钟）',config.refresh.staleMinutes ?? 30,
      {type:'number',min:1,max:1440,step:1,inputMode:'numeric'});
    const rule = el('label','threshold','账号状态超过 ',minutes,' 分钟时刷新');
    editor.replaceChildren(heading('刷新条件'),inset(rule),savebar(cancel,() => {
      const staleMinutes = minutes.valueAsNumber;
      if (!Number.isInteger(staleMinutes) || staleMinutes < 1 || staleMinutes > 1440) {
        minutes.focus();
        return message('请输入 1 到 1440 之间的整数分钟数。',true);
      }
      post('refresh',{refresh:{staleMinutes}});
    }));
  }
  return {open,close};
}
