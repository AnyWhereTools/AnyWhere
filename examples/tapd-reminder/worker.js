'use strict';

const labels = {new: '新分配', transfer: '转交给我', reopen: '重新打开', status: '状态变化', comment: '新增评论'};
const defaults = {new: true, transfer: true, reopen: true, status: false, comment: false, presentation: 'panel'};
const fail = (message, code) => { throw Object.assign(new Error(message), {http: code}); };
function id(value) {
  if (!/^\d+$/.test(value) || (typeof value === 'number' && !Number.isSafeInteger(value))) fail('TAPD 返回的 ID 无效');
  return String(value);
}

async function request(path, params) {
  const task = await anywhere.tasks.run(params ? path + '?' + new URLSearchParams(params) : path);
  let full = '';
  task.onOutput(event => { if (event.stream === 'stdout') full += event.text; });
  const result = await task.result;
  if (result.error || result.exitCode !== 0) fail('连接 TAPD 失败，请检查网络');
  const raw = full.length > result.stdout.length ? full : result.stdout;
  const code = Number(raw.slice(-3));
  if (code !== 200) fail(`TAPD 请求失败（${code || '无响应'}）`, code);
  let json;
  try { json = JSON.parse(raw.slice(0, -3)); } catch { fail('TAPD 返回的数据不完整'); }
  if (Number(json.status) !== 1) fail('TAPD 拒绝了查询', Number(json.status));
  return json.data;
}

async function account() {
  const user = await request('users/info');
  if (!user?.nick) fail('无法识别 TAPD 用户');
  const company = id(user.current_company_id);
  const list = await request('workspaces/user_participant_projects', {nick: user.nick, company_id: company});
  if (!Array.isArray(list)) fail('无法获取 TAPD 项目');
  const projects = list.map(({Workspace: p}) => ({id: id(p.id), name: p.name || p.id}));
  return {key: company + '-' + id(user.id), nick: user.nick, projects, cached: Date.now()};
}

async function* pages(path, params, type) {
  const limit = 100;
  let last;
  for (let page = 1; ; page++) {
    const rows = await request(path, {...params, page, limit});
    if (!Array.isArray(rows)) fail('TAPD 列表格式异常');
    const items = rows.map(row => row[type]);
    if (items.length && id(items[0].id) === last) fail('TAPD 重复返回相同分页');
    for (const item of items) { id(item.id); yield item; }
    if (items.length < limit) return;
    last = id(items[0].id);
  }
}

async function todos(workspace_id, nick) {
  const bugs = {};
  const fields = 'id,title,current_owner,status,created,modified,reopen_time,priority';
  for await (const row of pages('user_oauth/get_user_todo_bug', {workspace_id, fields, order: 'id asc'}, 'Bug')) {
    if (typeof row.current_owner !== 'string' || !row.status) fail('待办缺少处理人或状态');
    if (!row.current_owner.split(';').map(x => x.trim()).includes(nick)) continue;
    bugs[row.id] = {status: row.status, title: row.title || row.name || '#' + row.id,
      created: row.created, modified: row.modified, reopened: row.reopen_time, priority: row.priority};
  }
  return bugs;
}

async function comments(workspace_id, cursor, bugs, events) {
  let latest = cursor || '0';
  const query = {workspace_id, entry_type: 'bug|bug_remark', order: 'id desc', fields: 'id,entry_id'};
  for await (const row of pages('comments', query, 'Comment')) {
    if (BigInt(row.id) <= BigInt(cursor || 0)) break;
    if (BigInt(row.id) > BigInt(latest)) latest = id(row.id);
    if (!cursor) break;
    const bug = id(row.entry_id);
    if (bugs[bug] && !events.has(bug)) events.set(bug, 'comment');
  }
  return latest;
}

function reopened(bug, old) {
  return (old && bug.reopened && bug.reopened !== old.reopened) ||
    (bug.status !== old?.status && /^(reopen(ed)?|重新打开|重新开启)$/i.test(bug.status));
}

async function changes(workspace_id, before, bugs, options, nick) {
  const events = new Map();
  if (!before) return events;
  for (const [bug, item] of Object.entries(bugs)) {
    const old = before.bugs[bug];
    let kind;
    if (reopened(item, old)) kind = 'reopen';
    else if (!old) {
      kind = item.created && item.created === item.modified ? 'new' : 'transfer';
      if (options.new !== options.transfer || (kind === 'transfer' && options.transfer)) {
        const query = {workspace_id, bug_id: bug, field: 'current_owner', order: 'id desc', limit: 1};
        try {
          const history = await request('bug_changes', query);
          if (!Array.isArray(history)) fail('无法判断缺陷分配类型');
          const change = history[0]?.BugChange;
          kind = change && String(change.new_value).split(';').map(x => x.trim()).includes(nick) ? 'transfer' : 'new';
        } catch (error) {
          if (error.http === 401 || error.http === 429 || error.code) throw error;
          // A token may allow todos but deny change history. Keep the timestamp-based classification.
        }
      }
    } else if (item.status !== old.status) kind = 'status';
    if (kind && (options[kind] || (kind === 'reopen' && options.status))) events.set(bug, kind);
  }
  return events;
}

// A resolved bug can leave the todo list in the same transition.
async function departures(project, old, bugs, nick, presentation) {
  const gone = Object.keys(old.bugs).filter(key => !bugs[key]);
  const reminders = [];
  for (let i = 0; i < gone.length; i += 100) {
    const query = {workspace_id:project.id, id:gone.slice(i,i+100).join(','), fields:'id,title,status,current_owner'};
    for await (const row of pages('bugs', query, 'Bug')) {
      if (!old.bugs[row.id] || bugs[row.id] || !row.status || row.status === old.bugs[row.id].status) continue;
      if (row.current_owner && !row.current_owner.split(';').map(x => x.trim()).includes(nick)) continue;
      reminders.push(reminder(project, row.id, row, 'status', presentation));
    }
  }
  return reminders;
}

function reminder(project, bug, item, kind, presentation) {
  const actions = [{id: 'later', title: '10 分钟后提醒'}, {id: 'view', title: '查看详情'}];
  if (presentation === 'panel') actions.forEach(a => { a.background = true; });
  return {id: `tapd-${project.id}-${bug}-${Date.now()}`, title: 'TAPD · ' + labels[kind],
    body: `${String(item.title).slice(0, 200)}\n${String(project.name).slice(0, 64)}  ·  ${String(item.status).slice(0, 40)}`,
    date: Math.floor(Date.now()/1000),
    recurrence: 'none', presentation, actions};
}

async function save(snapshot, sync) {
  snapshot.pending = sync;
  await anywhere.storage.set('snapshot', snapshot);
  if (!sync) return;
  const result = await anywhere.notifications.replace(snapshot.reminders);
  if (result.errors.length || (snapshot.reminders.some(r => r.presentation === 'system') && result.authorization !== 'authorized')) {
    snapshot.warning = '提醒登记失败，请检查通知权限或改用浮窗';
  } else snapshot.pending = false;
  await anywhere.storage.set('snapshot', snapshot);
}

async function check({refresh, manual, options}) {
  options = {...defaults, ...options};
  const prev = await anywhere.storage.get('snapshot');
  let current;
  try {
    current = refresh || manual || !prev?.user || Date.now() - prev.user.cached >= 3600000 ? await account() : prev.user;
    const same = prev?.user?.key === current.key;
    const state = {user: current, projects: {}, reminders: [], successful: 0, total: 0, warning: ''};
    const failures = [];
    const filter = options.projects;
    const selected = filter?.account === current.key ? new Set(filter.ids) : null;
    const monitored = selected ? current.projects.filter(p => selected.has(p.id)) : current.projects;
    for (const project of monitored) {
      const key = project.id;
      const old = same && prev.projects[key];
      if (project.unavailable) {
        failures.push(project.name + ' 无查询权限');
        continue;
      }
      try {
        const bugs = await todos(key, current.nick);
        const events = await changes(key, old, bugs, options, current.nick);
        let cursor = options.comment ? old?.cursor : null;
        try {
          if (options.comment) cursor = await comments(key, cursor, bugs, events);
          if (old && options.status) state.reminders.push(...await departures(project, old, bugs, current.nick, options.presentation));
        } catch (error) {
          if (error.http === 401 || error.http === 429 || error.code) throw error;
          failures.push(project.name + ' 补充查询失败');
        }
        state.projects[key] = {bugs, cursor};
        state.successful++;
        for (const [bug, kind] of events) {
          state.reminders.push(reminder(project, bug, bugs[bug], kind, options.presentation));
        }
      } catch (error) {
        if (error.http === 401 || error.http === 429 || error.code === 'cancelled') throw error;
        if ([403,422].includes(error.http)) project.unavailable = true;
        else if (old) state.projects[key] = old;
        failures.push(project.name + ' ' + error.message);
      }
    }
    state.total = Object.values(state.projects).reduce((n, p) => n + Object.keys(p.bugs).length, 0);
    state.warning = failures.join('，').slice(0, 300);
    if (!monitored.length) state.warning = current.projects.length ? '未选择监控项目' : '没有可访问的 TAPD 项目';
    state.checked = Date.now();
    for (const item of state.reminders) {
      if (item.presentation === 'system') item.date = Math.floor(Date.now()/1000) + 3;
    }
    const keep = same ? prev.reminders.filter(r => {
      const [, ws, bug] = r.id.split('-');
      return state.projects[ws]?.bugs[bug];
    }) : [];
    state.reminders = [...keep, ...state.reminders].slice(-50);
    const sync = refresh || manual || prev?.pending || JSON.stringify(state.reminders) !== JSON.stringify(prev?.reminders);
    await save(state, sync);
    return {};
  } catch (error) {
    if (error.http === 401) {
      await anywhere.notifications.replace([{id:'auth', title:'TAPD · 令牌失效', body:'自动检查已暂停，请打开插件更换令牌。',
        date:Math.floor(Date.now()/1000), recurrence:'none', presentation:'panel'}]);
      return {pause: true};
    }
    if (error.http === 429) return {retryAfter: 300};
    throw error;
  }
}

async function respond({event}) {
  const state = await anywhere.storage.get('snapshot');
  const item = state?.reminders.find(r => r.id === event.itemID);
  if (!item) return {};
  const [, ws, bug] = item.id.split('-');
  if (event.actionID === 'later') item.date = Math.floor(Date.now()/1000) + 600;
  else if (event.actionID === 'view') {
    const task = await anywhere.tasks.run('view/' + id(ws) + '/' + id(bug));
    const result = await task.result;
    if (result.error || result.exitCode !== 0) fail('无法打开 TAPD');
    state.reminders = state.reminders.filter(r => r !== item);
  } else return {};
  await save(state, true);
  return {reminderSync: {status: state.pending ? 'failed' : 'ok'}};
}

anywhere.commands.register({check, respond, test: async () => {
  const user = await account();
  return {...user, count: user.projects.length};
}});
