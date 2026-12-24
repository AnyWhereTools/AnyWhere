'use strict';
const $ = id => document.getElementById(id);
const types = {new:'新分配', transfer:'转交给我', reopen:'重新打开', comment:'新增评论', status:'状态变化'};
function checkbox(parent, key, title) {
  const label = document.createElement('label');
  const input = document.createElement('input');
  input.type = 'checkbox';
  input.id = key;
  label.append(input, title);
  $(parent).append(label);
  return input;
}
let projectUser, projectFilter, testedUser;
function updateProjects(edited = false) {
  const boxes = [...$('projects').querySelectorAll('input')];
  const ids = boxes.filter(box => box.checked).map(box => box.value);
  const all = $('allProjects');
  all.disabled = !boxes.length;
  all.checked = ids.length === boxes.length;
  all.indeterminate = ids.length > 0 && !all.checked;
  $('projectCount').textContent = boxes.length ? `已选 ${ids.length} / ${boxes.length}` : '';
  if (edited) projectFilter = all.checked ? undefined : {account: projectUser.key, ids};
  $('projectHint').textContent = !projectUser ? '默认全选，测试连接或检查后可选择项目。' :
    !boxes.length ? '当前账号暂无参与的项目。' :
    projectFilter?.account !== projectUser.key ? '全选时自动监控新加入的项目。' :
    ids.length ? '仅检查所选项目，新加入的项目需手动勾选。' : '未选择项目，保存后将停止查询 Bug。';
}
function showProjects(user, reset = false) {
  if (!reset && projectUser?.key === user?.key && projectUser?.cached === user?.cached) return;
  projectUser = user;
  $('projects').replaceChildren();
  for (const project of user?.projects || []) {
    const input = checkbox('projects', 'project-' + project.id, project.name);
    input.value = project.id;
    input.checked = projectFilter?.account !== user.key || projectFilter.ids.includes(project.id);
  }
  updateProjects();
}
$('allProjects').onchange = () => {
  for (const box of $('projects').querySelectorAll('input')) box.checked = $('allProjects').checked;
  updateProjects(true);
};
$('projects').onchange = () => updateProjects(true);
for (const [key, title] of Object.entries(types)) checkbox('events', key, title);
const days = [2,3,4,5,6,7,1];
days.forEach((day, i) => checkbox('days', 'day'+day, '周'+'一二三四五六日'[i]));
const time = n => [Math.floor(n/60), n%60].map(v => String(v).padStart(2,'0')).join(':');
function display(ms) {
  if (!ms) return '—';
  const date = new Date(ms);
  return (date.toDateString() === new Date().toDateString() ? '' : date.toLocaleDateString()+' ') +
    date.toLocaleTimeString('zh-CN', {hour12:false});
}
function visibility() {
  $('window').hidden = !$('limited').checked;
  $('days').hidden = $('repeat').value !== 'custom';
  $('custom').hidden = $('seconds').disabled = $('preset').value !== 'custom';
  $('start').disabled = $('end').disabled = !$('limited').checked;
}
function populate(config) {
  $('enabled').checked = config.enabled;
  $('limited').checked = config.limited;
  $('seconds').value = config.interval;
  $('preset').value = config.interval;
  if (!$('preset').value) $('preset').value = 'custom';
  $('start').value = time(config.start);
  $('end').value = time(config.end);
  $('repeat').value = config.weekdays.length === 7 ? 'daily' :
    [...config.weekdays].sort().join() === '2,3,4,5,6' ? 'work' : 'custom';
  days.forEach(day => $('day'+day).checked = config.weekdays.includes(day));
  for (const key in types) $(key).checked = config.options[key] ?? !['status','comment'].includes(key);
  $('presentation').value = config.options.presentation || 'panel';
  visibility();
}
function message(text, error = false) {
  $('message').textContent = text;
  $('message').dataset.error = String(error);
}
let revision = 0;
let populated = false;
let cooldownTimer;
async function render(initial = false) {
  if (initial) populated = false;
  const version = ++revision;
  const host = await anywhere.polling.status();
  const snapshot = host.verified && await anywhere.storage.get('snapshot');
  if (version !== revision) return;
  if (!populated) {
    populate(host.config);
    projectFilter = host.config.options.projects;
  }
  if (snapshot || !host.configured || host.paused) testedUser = undefined;
  showProjects(snapshot?.user || testedUser, !populated);
  populated = true;
  clearTimeout(cooldownTimer);
  if (host.cooldown) cooldownTimer = setTimeout(run(() => render()), Math.max(100, host.cooldown*1000 - Date.now() + 100));
  $('token').textContent = host.configured ? '更换令牌' : '填写令牌';
  $('test').disabled = $('check').disabled = !host.configured || host.running || !host.online || !!host.cooldown;
  $('account').textContent = snapshot ? `${snapshot.user.nick} · 上次检查成功 ${snapshot.successful} 个项目` :
    host.configured ? '已配置令牌，等待检查' : '个人访问令牌仅在本机加密保存';
  $('count').textContent = snapshot ? snapshot.total : '—';
  $('last').textContent = display(snapshot?.checked);
  $('status').textContent = !host.configured ? '未配置' : host.running ? '检查中…' : host.paused ? '令牌失效' :
    !host.config.enabled ? '已关闭' : !host.online ? '等待网络' : display(host.next*1000);
  const error = host.paused ? '令牌失效，请更换令牌' : host.cooldown ? 'TAPD 限流，暂停请求 5 分钟' :
    (host.configured && host.error) || snapshot?.warning;
  message(error || (!snapshot ? '首次检查仅记录已有待办。' : ''), Boolean(error));
  $('list').replaceChildren();
  for (const [ws, project] of Object.entries(snapshot?.projects || {})) {
    for (const [bug, row] of Object.entries(project.bugs)) {
      if (!/^\d+$/.test(ws) || !/^\d+$/.test(bug)) continue;
      const link = document.createElement('a');
      link.href = `https://www.tapd.cn/tapd_fe/${ws}/bug/detail/${bug}`;
      link.textContent = row.title;
      const details = document.createElement('small');
      details.textContent = [snapshot.user.projects.find(p => p.id === ws)?.name, row.status, row.priority].filter(Boolean).join(' · ');
      link.append(details);
      $('list').append(link);
    }
  }
  $('pending').hidden = !$('list').childElementCount;
}
function run(action) {
  return async event => {
    event?.preventDefault();
    try { await action(); } catch (error) { message(error.message || '操作失败，请重试', true); }
  };
}
$('settings').onchange = visibility;
$('settings').onsubmit = run(async () => {
  const limited = $('limited').checked;
  const start = $('start').valueAsNumber/60000, end = $('end').valueAsNumber/60000;
  if (limited && start === end) throw Error('开始时间和结束时间不能相同');
  const repeat = $('repeat').value;
  const weekdays = days.filter(day => repeat === 'daily' || (repeat === 'work' ? day > 1 && day < 7 : $('day'+day).checked));
  if (!weekdays.length && limited) throw Error('请至少选择一天');
  if (!weekdays.length) weekdays.push(...days);
  const options = {presentation: $('presentation').value};
  if (projectFilter) options.projects = projectFilter;
  for (const key in types) options[key] = $(key).checked;
  const interval = Number($('preset').value === 'custom' ? $('seconds').value : $('preset').value);
  await anywhere.polling.configure({enabled:$('enabled').checked, interval, limited, start, end, weekdays, options});
  await render();
  message('配置已保存');
});
$('token').onclick = run(async () => {
  testedUser = undefined;
  await anywhere.polling.credentials();
  await render();
});
$('test').onclick = run(async () => {
  $('test').disabled = true;
  try {
    const result = await anywhere.commands.invoke('test');
    testedUser = result;
    showProjects(result);
    message(`已连接 ${result.nick}，参与 ${result.count} 个项目`);
  } finally { $('test').disabled = false; }
});
$('check').onclick = run(async () => { await anywhere.polling.check(); await render(); });
anywhere.commands.onChanged(run(() => render()));
anywhere.onEnter(({notification}) => run(async () => {
  await render(true);
  if (notification) await anywhere.commands.invoke('respond', {event:notification});
})());
