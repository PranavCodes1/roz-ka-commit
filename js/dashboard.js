// Public dashboard + leaderboard. Read-only: works for any visitor.
import { CONFIG } from './config.js';
import { configError, loadStudents, loadActivity, loadChallengePointAwards, loadRecentCommits, loadTrackingStart, loadPrivateContributions, loadAllPrivateDays, loadMilestoneAnnouncements } from './db.js';
import { todayIn, addDays, formatDay, startOfWeek, startOfMonth } from './dates.js';
import { buildLeaderboard, consistentContributors, comebackChamps, milestoneFor, milestoneByDays, MILESTONES, CONSISTENT_MIN_DAYS, todaySummary, periodSeries, calendarValues, computeStreaks, periodRange, FILTERS } from './stats.js';
import { $, esc, avatar, ghUrl, loadingHtml, emptyHtml, errorHtml, relativeTime, errMsg, calendarHtml } from './ui.js';

const state = { students: [], activity: [], challengeAwards: [], privateRows: [], announcements: [], filter: 'all', unit: 'week', chart: null, loaded: false };
const today = () => todayIn(CONFIG.TIMEZONE);

$('#tzName').textContent = CONFIG.TIMEZONE;

let loading = false;

async function load() {
  if (loading) return;
  loading = true;
  const btn = $('#refreshBtn');
  btn.disabled = true;
  if (!state.loaded) {
    for (const id of ['#leaderboard', '#consistent', '#periodSummary', '#calendar']) $(id).innerHTML = loadingHtml();
  }
  $('#pageAlert').innerHTML = '';
  try {
    const [students, activity, challengeAwards, start, privateRows, announcements] = await Promise.all([loadStudents(), loadActivity(), loadChallengePointAwards(), loadTrackingStart(), loadAllPrivateDays(), loadMilestoneAnnouncements()]);
    state.privateRows = privateRows;
    state.announcements = announcements;
    const startText = start ? formatDay(start) : '—';
    $('#startChip').textContent = startText;
    $('#startFoot').textContent = startText;
    state.students = students;
    state.activity = activity;
    state.challengeAwards = challengeAwards;
    state.loaded = true;
    render();
  } catch (err) {
    console.error(err);
    $('#pageAlert').innerHTML = `<div class="mb-4">${errorHtml('Could not load data: ' + errMsg(err))}</div>`;
    if (!state.loaded) for (const id of ['#leaderboard', '#consistent', '#periodSummary', '#calendar']) $(id).innerHTML = '';
  } finally {
    btn.disabled = false;
    loading = false;
  }
}

let renderedDay = null;

function render() {
  const t = today();
  renderedDay = t;
  const s = todaySummary(state.students, state.activity, t);
  $('#statStudents').textContent = s.totalStudents;
  $('#statActive').innerHTML = `${s.activeToday}${s.totalStudents ? `<span class="stat-of"> / ${s.totalStudents}</span>` : ''}`;
  $('#statCommits').textContent = s.commitsToday;
  $('#statPoints').textContent = s.pointsToday;

  const synced = state.students.map((x) => x.last_synced_at).filter(Boolean).sort().at(-1);
  $('#lastSynced').textContent = `Last synced ${relativeTime(synced)}`;

  renderLeaderboard(t);
  renderPeriodSummary(t);
  renderCalendar(t);
  renderChart(t);
  renderMilestones();
  renderMilestoneGuide();
  announceNewMilestones(t);
}

function renderLeaderboard(t) {
  const el = $('#leaderboard');
  if (!state.students.length) {
    el.innerHTML = emptyHtml('No contributors yet. An admin can add contributors on the <a href="admin.html">Admin</a> page.', 'bi-people');
    $('#consistent').innerHTML = emptyHtml('Nothing to show yet.');
    $('#comebackCard').classList.add('d-none');
    return;
  }
  const rows = buildLeaderboard(state.students, state.activity, state.filter, t, state.challengeAwards);
  const [pFrom, pTo] = periodRange(state.filter, t);
  const hasPrivate = new Set(state.privateRows
    .filter((p) => (pFrom === null || p.activity_date >= pFrom) && p.activity_date <= pTo)
    .map((p) => p.student_id));
  // Consistent = 3+ active dates in the current grace-aware streak, independent of points.
  const top = consistentContributors(buildLeaderboard(state.students, state.activity, 'all', t, state.challengeAwards));
  const topIds = new Set(top.map((r) => r.student.id));
  // Comeback champs: back on a streak after a break.
  const comebacks = comebackChamps(state.students, state.activity, t);
  const champIds = new Set(comebacks.map((c) => c.student.id)); // everyone back after a break is a champ

  // Gold/silver/bronze tint for ranks 1-3, but only for contributors who have points.
  const medal = (rank, points) => `<span class="rank${rank <= 3 && points > 0 ? ` rank-${rank}` : ''}">${rank}</span>`;
  const body = rows.map((r) => `
    <tr data-student="${r.student.id}" tabindex="0" role="button">
      <td class="text-center">${medal(r.rank, r.points)}</td>
      <td>
        <div class="d-flex align-items-center gap-2">
          ${avatar(r.student)}
          <div class="min-w-0">
            <div class="fw-semibold d-flex align-items-center flex-wrap gap-1">
              <span class="text-truncate min-w-0">${esc(r.student.name)}</span>
              ${hasPrivate.has(r.student.id) ? '<i class="bi bi-lock text-body-secondary ms-1" title="Includes commits in a private repository, verified by an admin"></i>' : ''}
              ${topIds.has(r.student.id) ? `<span class="tag-consistent" title="${r.currentStreak} active days in the current streak">Consistent</span>` : ''}
              ${badge(milestoneStatus(r.student.id, r.totalActiveDays).current)}
              ${champIds.has(r.student.id) ? '<span class="tag-consistent" title="Back on a streak after a break">Comeback champ</span>' : ''}</div>
            <a class="handle" href="${ghUrl(r.student.github_username)}" target="_blank" rel="noopener"
               onclick="event.stopPropagation()">@${esc(r.student.github_username)} </a>
          </div>
        </div>
      </td>
      <td class="text-end num pts">${r.points}${r.challengePoints ? `<div class="small text-body-secondary">+${r.challengePoints} challenge</div>` : ''}</td>
      <td class="text-end num">${r.commits}</td>
      <td class="text-end num">${r.activeDays}</td>
      <td class="text-end num">${r.currentStreak ? `${r.currentStreak}<span class="unit">d</span>` : '–'}</td>
      <td class="text-end num">${r.bestStreak ? `${r.bestStreak}<span class="unit">d</span>` : '–'}</td>
    </tr>`).join('');

  el.innerHTML = `
    <div class="table-responsive">
      <table class="table table-hover align-middle mb-0 leaderboard">
        <thead><tr>
          <th class="text-center">#</th><th>Contributor</th>
          <th class="text-end">Points</th>
          <th class="text-end">Commits</th>
          <th class="text-end">Active days</th>
          <th class="text-end" title="Active days in the current streak; up to 3 missed calendar days are allowed">Streak</th>
          <th class="text-end" title="Longest grace-aware streak, counted in active days">Best</th>
        </tr></thead>
        <tbody>${body}</tbody>
      </table>
    </div>
    <div class="px-3 py-2 table-caption">${esc(FILTERS[state.filter])} · ${periodLabel(t)} · Points include finalized challenge placement rewards.</div>`;

  el.querySelectorAll('tr[data-student]').forEach((tr) => {
    const open = () => openStudent(Number(tr.dataset.student));
    tr.addEventListener('click', open);
    tr.addEventListener('keydown', (e) => { if (e.key === 'Enter') open(); });
  });

  $('#consistent').innerHTML = top.length
    ? `<p class="small text-body-secondary mb-3">${CONSISTENT_MIN_DAYS}+ active days in the current streak earns the Consistent tag. Up to 3 missed calendar days are allowed; missed days don't add to the count.</p>
      <ol class="list-unstyled mb-0 d-flex flex-column gap-3">${top.map((r) => `
        <li class="d-flex align-items-center gap-2">
          ${avatar(r.student, 36)}
          <div class="flex-grow-1 min-w-0">
            <div class="d-flex justify-content-between gap-2"><span class="fw-semibold text-truncate">${esc(r.student.name)}</span>
              <span class="small text-nowrap"><span class="fw-semibold num">${r.currentStreak}</span> <span class="text-body-secondary">active days</span></span></div>
            <div class="d-flex align-items-center gap-2 mt-1">
              <div class="progress consistency-bar flex-grow-1" role="progressbar" aria-label="Active days in the last 30" aria-valuenow="${r.activeLast30}" aria-valuemin="0" aria-valuemax="30">
                <div class="progress-bar" style="width:${Math.round((r.activeLast30 / 30) * 100)}%"></div>
              </div>
              <span class="small num">${r.activeLast30}/30</span>
            </div>
            <div class="small text-body-secondary">Current ${r.currentStreak} active days · best ${r.bestStreak} active days</div>
          </div>
        </li>`).join('')}</ol>`
    : emptyHtml(`Reach ${CONSISTENT_MIN_DAYS} active days in a grace-aware streak to become Consistent.`, 'bi-calendar-check');

  // Only shown when someone is on a comeback: it's there to celebrate, never to point out gaps.
  $('#comebackCard').classList.toggle('d-none', comebacks.length === 0);
  $('#comeback').innerHTML = `<ol class="list-unstyled mb-0 d-flex flex-column gap-3">${comebacks.map((c) => `
    <li class="d-flex align-items-center gap-2">
      ${avatar(c.student, 36)}
      <div class="flex-grow-1 min-w-0">
        <div class="fw-semibold text-truncate">${esc(c.student.name)}
          <span class="tag-consistent tag-comeback ms-1">Comeback champ</span></div>
      </div>
    </li>`).join('')}</ol>`;
}

function periodLabel(t) {
  const [from] = { today: [t], week: [startOfWeek(t)], month: [startOfMonth(t)], all: [null] }[state.filter];
  return from ? (from === t ? formatDay(t) : `${formatDay(from)} – ${formatDay(t)}`) : `up to ${formatDay(t)}`;
}

function renderPeriodSummary(t) {
  const week = periodSeries(state.activity, t, 'week', 2);
  const month = periodSeries(state.activity, t, 'month', 2);
  const row = (label, cur, prev) => {
    const delta = prev ? cur.points - prev.points : 0;
    const d = delta === 0 ? '' : `<span class="delta ${delta > 0 ? 'up' : 'down'}">${delta > 0 ? '+' : '−'}${Math.abs(delta)}</span>`;
    return `<tr><th scope="row" class="fw-normal">${label}</th>
      <td class="text-end num"><span class="fw-semibold">${cur.points}</span>${d}</td>
      <td class="text-end num">${cur.commits}</td>
      <td class="text-end num">${cur.activeStudents}</td></tr>`;
  };
  $('#periodSummary').innerHTML = `
    <table class="table mb-0 align-middle summary-table">
      <thead><tr><th>Period</th><th class="text-end">Activity points</th><th class="text-end">Commits</th><th class="text-end">Active</th></tr></thead>
      <tbody>
        ${row('This week', week[1], week[0])}
        ${row('Last week', week[0])}
        ${row('This month', month[1], month[0])}
        ${row('Last month', month[0])}
      </tbody>
    </table>
    <div class="px-3 py-2 table-caption">Change shown against the previous period.</div>`;
}

function renderCalendar(t) {
  const n = state.students.length;
  if (!n) { $('#calendar').innerHTML = emptyHtml('No activity yet.'); return; }
  const values = calendarValues(state.activity, 'students');
  $('#calendar').innerHTML = calendarHtml(values, {
    from: addDays(t, -364), to: t,
    level: (v) => (v === 0 ? 0 : Math.min(4, Math.ceil((v / n) * 4))),
    label: (v) => `${v} of ${n} contributor${n === 1 ? '' : 's'} active`,
  });
}

function cssVar(name) {
  return getComputedStyle(document.documentElement).getPropertyValue(name).trim();
}

function renderChart(t) {
  const series = periodSeries(state.activity, t, state.unit, state.unit === 'day' ? 14 : 12);
  const hasData = series.some((b) => b.commits > 0);
  $('#chartState').innerHTML = hasData ? '' : emptyHtml('No commits recorded in this range yet.', 'bi-bar-chart');
  $('#chart').parentElement.classList.toggle('d-none', !hasData);
  if (!hasData || typeof Chart === 'undefined') return;

  const text = cssVar('--app-muted');
  Chart.defaults.font.family = cssVar('--app-font');
  const grid = cssVar('--bs-border-color');
  const data = {
    labels: series.map((b) => b.label),
    datasets: [
      { type: 'bar', label: 'Activity points', data: series.map((b) => b.points), backgroundColor: cssVar('--app-accent'), borderRadius: 3, maxBarThickness: 36, yAxisID: 'y' },
      { type: 'line', label: 'Commits', data: series.map((b) => b.commits), borderColor: cssVar('--app-series-2'), backgroundColor: cssVar('--app-series-2'), borderWidth: 2, pointRadius: 2, tension: 0.25, yAxisID: 'y1' },
    ],
  };
  const options = {
    responsive: true, maintainAspectRatio: false, animation: false,
    interaction: { mode: 'index', intersect: false },
    plugins: {
      legend: { align: 'end', labels: { color: text, boxWidth: 10, boxHeight: 10 } },
      tooltip: { callbacks: { afterBody: (items) => `Active contributors: ${series[items[0].dataIndex].activeStudents}` } },
    },
    scales: {
      x: { ticks: { color: text }, grid: { display: false } },
      y: { beginAtZero: true, position: 'left', title: { display: true, text: 'Points', color: text }, ticks: { color: text, precision: 0 }, grid: { color: grid } },
      y1: { beginAtZero: true, position: 'right', title: { display: true, text: 'Commits', color: text }, ticks: { color: text, precision: 0 }, grid: { display: false } },
    },
  };
  if (state.chart) state.chart.destroy();
  state.chart = new Chart($('#chart'), { data, options });
}

async function openStudent(id) {
  const s = state.students.find((x) => x.id === id);
  if (!s) return;
  const t = today();
  const rows = state.activity.filter((r) => r.student_id === id);
  const activeRows = rows.filter((r) => r.commit_count > 0);
  const streaks = computeStreaks(activeRows.map((r) => r.activity_date), t);
  const challengePoints = state.challengeAwards.filter((a) => a.student_id === id && a.awarded_on <= t).reduce((sum, a) => sum + a.points, 0);
  const total = rows.reduce((a, r) => a + r.points, 0) + challengePoints;
  const commits = rows.reduce((a, r) => a + r.commit_count, 0);
  const totalActiveDays = new Set(activeRows.map((r) => r.activity_date)).size;

  $('#studentModalTitle').innerHTML = `${avatar(s, 28)} <span class="ms-2">${esc(s.name)}</span>`;
  $('#studentModalBody').innerHTML = `
    <p class="mb-3"><a href="${ghUrl(s.github_username)}" target="_blank" rel="noopener" class="font-monospace">github.com/${esc(s.github_username)}</a>
      <span class="small text-body-secondary ms-2">synced ${relativeTime(s.last_synced_at)}</span></p>
    ${(() => {
      const { achieved, current } = milestoneStatus(id, totalActiveDays);
      if (!achieved.length) return `<p class="mb-3 small text-body-secondary">No milestones yet. The first is reached at ${MILESTONES[0].days} total active days.</p>`;
      return `<div class="mb-3"><div class="small fw-semibold mb-2">Current milestone ${badge(current)}</div>
        <div class="small text-body-secondary mb-1">All milestones achieved</div>
        <div class="d-flex flex-wrap gap-2">${achieved.map((m) => badge(m)).join('')}</div></div>`;
    })()}
    <div class="row g-2 mb-3 text-center">
      ${[['Total points', total], ['Challenge points', challengePoints], ['Commits', commits], ['Active days', totalActiveDays], ['Current streak (active days)', `${streaks.current}d`], ['Best streak (active days)', `${streaks.best}d`]]
        .map(([k, v]) => `<div class="col-4 col-sm"><div class="metric"><b>${v}</b><span>${k}</span></div></div>`).join('')}
    </div>
    <h3 class="subhead">Contribution calendar</h3>
    <div class="mb-3">${calendarHtml(calendarValues(rows, 'commits'), {
      from: addDays(t, -364), to: t,
      level: (v) => (v === 0 ? 0 : v === 1 ? 1 : v <= 3 ? 2 : v <= 6 ? 3 : 4),
      label: (v) => `${v} commit${v === 1 ? '' : 's'}`,
    })}</div>
    <div id="privateWork"></div>
    <h3 class="subhead">Recent commits</h3>
    <div id="recentCommits">${loadingHtml()}</div>`;
  bootstrap.Modal.getOrCreateInstance($('#studentModal')).show();

  loadPrivateContributions(id).then((items) => {
    if (!items.length) return;
    const total = items.reduce((a, r) => a + r.commit_count, 0);
    $('#privateWork').innerHTML = `
      <h3 class="subhead">Private repository contributions <span class="text-body-secondary fw-normal">· ${total} commit${total === 1 ? '' : 's'}</span></h3>
      <ul class="list-group list-group-flush small mb-3">${items.map((r) => `
        <li class="list-group-item px-0 d-flex gap-2 align-items-center">
          <i class="bi bi-lock text-body-secondary"></i>
          <div class="flex-grow-1">${r.commit_count} commit${r.commit_count === 1 ? '' : 's'} in a private repository</div>
          <span class="tag-consistent" title="An admin checked these commits in the private repository">verified by admin</span>
          <span class="text-body-secondary text-nowrap">${esc(formatDay(r.activity_date))}</span>
        </li>`).join('')}</ul>`;
  });

  try {
    const list = await loadRecentCommits(id);
    $('#recentCommits').innerHTML = list.length
      ? `<ul class="list-group list-group-flush small">${list.map((c) => `
          <li class="list-group-item px-0 d-flex gap-2">
            <a class="font-monospace" href="${esc(c.html_url || '#')}" target="_blank" rel="noopener">${esc(c.sha.slice(0, 7))}</a>
            <div class="min-w-0 flex-grow-1"><div class="text-truncate">${esc(c.message || '(no message)')}</div>
              <div class="text-body-secondary">${esc(c.repo_full_name)} · ${esc(formatDay(c.commit_date))}</div></div>
          </li>`).join('')}</ul>`
      : emptyHtml('No commits synced yet.');
  } catch (err) {
    $('#recentCommits').innerHTML = errorHtml(errMsg(err));
  }
}

// ---------- consistency milestones ----------
/** Small chip like "🔥 On Fire" (title shows the requirement). */
function badge(m) {
  return m ? `<span class="milestone-badge ms-1" title="${m.days}+ total active days: ${esc(m.note)}">${m.emoji} ${esc(m.name)}</span>` : '';
}

/** Combine current tracked totals with the durable achievement records in Supabase. */
function milestoneStatus(studentId, totalActiveDays) {
  const recorded = new Set(state.announcements
    .filter((a) => a.student_id === studentId)
    .map((a) => a.milestone_days));
  const achieved = MILESTONES.filter((m) => totalActiveDays >= m.days || recorded.has(m.days));
  const highestRecorded = Math.max(0, ...recorded);
  return { achieved, current: milestoneFor(Math.max(totalActiveDays, highestRecorded)) };
}

function renderMilestoneGuide() {
  $('#milestoneGuide').innerHTML = `<ul class="list-unstyled mb-0 d-flex flex-column gap-2">${MILESTONES.map((m) => `
    <li class="d-flex align-items-center justify-content-between gap-2">
      ${badge(m)}<span class="small text-body-secondary text-end">${m.days}+ total active days</span>
    </li>`).join('')}</ul>`;
}

const studentById = (id) => state.students.find((s) => s.id === id);

/** One line of an announcement: avatar, name, badge, days. Neutral wording (it's public). */
function announcementItem(a) {
  const s = studentById(a.student_id);
  const m = milestoneByDays(a.milestone_days);
  if (!s || !m) return '';
  return `<li class="d-flex align-items-center gap-2">
      ${avatar(s, 32)}
      <div class="flex-grow-1 min-w-0">
        <div class="text-truncate"><span class="fw-semibold">${esc(s.name)}</span> reached <span class="milestone-badge">${m.emoji} ${esc(m.name)}</span></div>
        <div class="small text-body-secondary">${m.days} total active days · ${esc(formatDay(a.achieved_on))}</div>
      </div>
    </li>`;
}

function renderMilestones() {
  const items = state.announcements.slice(0, 10).map(announcementItem).filter(Boolean);
  $('#milestonesCard').classList.toggle('d-none', items.length === 0);
  $('#milestones').innerHTML = `<ul class="list-unstyled mb-0 p-3 d-flex flex-column gap-3">${items.join('')}</ul>`;
}

// Which announcements this browser has already shown (no logins, so "announced" is per visitor).
const SEEN_KEY = 'rkc-seen-milestones';
function readSeen() {
  try { return new Set(JSON.parse(localStorage.getItem(SEEN_KEY) || '[]')); } catch { return new Set(); }
}
function markSeen(ids) {
  try {
    const seen = [...readSeen(), ...ids];
    localStorage.setItem(SEEN_KEY, JSON.stringify(seen.slice(-500)));
  } catch { /* storage unavailable: the modal may show again next visit */ }
}

/**
 * One modal listing every milestone unlocked in the last 7 days that this visitor hasn't
 * seen yet. Nothing new -> no modal. Achievements stay in the database, so visitors who
 * come later still see them.
 */
function announceNewMilestones(t) {
  const since = addDays(t, -6);
  const seen = readSeen();
  const fresh = state.announcements.filter((a) => a.achieved_on >= since && !seen.has(a.id) && studentById(a.student_id) && milestoneByDays(a.milestone_days));
  const modalEl = $('#announceModal');
  if (!fresh.length || modalEl.classList.contains('show') || $('#studentModal').classList.contains('show')) return;
  $('#announceTitle').textContent = fresh.length === 1 ? 'New activity milestone' : `${fresh.length} new activity milestones`;
  $('#announceBody').innerHTML = `<ul class="list-unstyled mb-0 d-flex flex-column gap-3">${fresh.map(announcementItem).join('')}</ul>`;
  markSeen(fresh.map((a) => a.id));
  bootstrap.Modal.getOrCreateInstance(modalEl).show();
}

// Wire up controls
$('#filterGroup').addEventListener('click', (e) => {
  const b = e.target.closest('[data-filter]');
  if (!b) return;
  state.filter = b.dataset.filter;
  $('#filterGroup').querySelectorAll('button').forEach((x) => x.classList.toggle('active', x === b));
  if (state.loaded) renderLeaderboard(today());
});
$('#chartGroup').addEventListener('click', (e) => {
  const b = e.target.closest('[data-unit]');
  if (!b) return;
  state.unit = b.dataset.unit;
  $('#chartGroup').querySelectorAll('button').forEach((x) => x.classList.toggle('active', x === b));
  if (state.loaded) renderChart(today());
});
document.addEventListener('rkc-theme', () => state.loaded && renderChart(today()));
$('#refreshBtn').addEventListener('click', load);

if (configError) {
  $('#pageAlert').innerHTML = `<div class="mb-4">${errorHtml(configError)}</div>`;
  $('#refreshBtn').disabled = true;
  for (const id of ['#leaderboard', '#consistent', '#periodSummary', '#calendar']) $(id).innerHTML = emptyHtml('Waiting for configuration.');
  $('#chartState').innerHTML = '';
  $('#chart').parentElement.classList.add('d-none');
} else {
  load();
  // If the page stays open past midnight IST, reload so "today" (tags, streaks, today's numbers) moves on.
  setInterval(() => { if (state.loaded && today() !== renderedDay) load(); }, 60_000);
  // Pick up milestones unlocked by the hourly sync while the page stays open.
  setInterval(async () => {
    if (!state.loaded || loading) return;
    const latest = await loadMilestoneAnnouncements();
    if (latest.some((a) => !state.announcements.some((b) => b.id === a.id))) load();
  }, 5 * 60_000);
}
