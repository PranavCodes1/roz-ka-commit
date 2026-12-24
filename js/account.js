// Optional contributor sign-in and registration. The public dashboard remains anonymous.
import { supabase, configError } from './db.js';
import { $, esc, errorHtml, avatar } from './ui.js';
import { CONFIG } from './config.js';
import { computeStreaks, MILESTONES, periodSeries } from './stats.js';
import { todayIn, addDays } from './dates.js';

const byId = (id) => document.getElementById(id);
const setMessage = (id, kind, text) => {
  byId(id).innerHTML = `<div class="alert alert-${kind} py-2 small mb-0" role="status">${esc(text)}</div>`;
};
const clearMessage = (id) => { byId(id).innerHTML = ''; };
let chart = null;
let commitStudentId = null;
let commitOffset = 0;

function renderProfileGraph(rows) {
  const today = todayIn(CONFIG.TIMEZONE);
  const series = periodSeries(rows, today, 'day', 30);
  const box = byId('profileGraph');
  box.innerHTML = '<div class="small text-body-secondary mb-2">Commits in the last 30 days</div><div class="profile-chart"><canvas id="profileChart" role="img" aria-label="Daily commit counts for the last 30 days"></canvas></div>';
  if (chart) { chart.destroy(); chart = null; }
  if (window.Chart) {
    chart = new window.Chart(byId('profileChart'), {
      type: 'bar',
      data: { labels: series.map((d) => d.label), datasets: [{ label: 'Commits', data: series.map((d) => d.commits), backgroundColor: '#16a34a', borderRadius: 3 }] },
      options: { responsive: true, maintainAspectRatio: false, scales: { y: { beginAtZero: true, ticks: { precision: 0 } } } },
    });
  } else {
    box.innerHTML = `<div class="small text-body-secondary">Daily commits · last 30 days</div><div class="profile-calendar">${series.map((d) => `<span title="${esc(d.start)}: ${d.commits} commits" style="opacity:${d.commits ? 1 : 0.2}"></span>`).join('')}</div>`;
  }
  const activeDays = rows.filter((r) => r.commit_count > 0).map((r) => r.activity_date).sort();
  const attained = MILESTONES.filter((m) => activeDays.length >= m.days);
  const next = MILESTONES.find((m) => m.days > activeDays.length);
  byId('profileMilestones').innerHTML = `<div class="d-flex flex-wrap gap-2">${attained.map((m) => `<span class="badge text-bg-light border" title="${esc(activeDays[m.days - 1])}">${esc(m.emoji)} ${esc(m.name)} · ${m.days} days</span>`).join('') || '<span class="small text-body-secondary">No milestones earned yet.</span>'}</div>${next ? `<div class="small text-body-secondary mt-2">Next: ${esc(next.name)} · ${next.days - activeDays.length} active days to go</div>` : ''}`;
}

async function loadCommits(reset = false) {
  if (!commitStudentId) return;
  const studentId = commitStudentId;
  if (reset) { commitOffset = 0; byId('profileCommits').innerHTML = ''; }
  const button = byId('moreCommits');
  button.disabled = true;
  const { data, error } = await supabase.from('commits')
    .select('sha,repo_full_name,message,html_url,committed_at')
    .eq('student_id', studentId).order('committed_at', { ascending: false }).order('id', { ascending: false })
    .range(commitOffset, commitOffset + 19);
  if (studentId !== commitStudentId) return;
  button.disabled = false;
  if (error) { byId('profileCommits').insertAdjacentHTML('beforeend', errorHtml(error.message)); button.classList.add('d-none'); return; }
  const rows = data || [];
  const list = rows.map((c) => {
    const url = /^https:\/\/github\.com\//i.test(c.html_url || '') ? c.html_url : null;
    const title = esc((c.message || c.sha).split('\n')[0]);
    return `<div class="list-group-item"><strong>${url ? `<a href="${esc(url)}" target="_blank" rel="noopener noreferrer">${title}</a>` : title}</strong><div class="small text-body-secondary">${esc(c.repo_full_name)} · ${esc(new Date(c.committed_at).toLocaleString())} · ${esc(c.sha.slice(0, 7))}</div></div>`;
  }).join('');
  if (list) byId('profileCommits').insertAdjacentHTML('beforeend', `<div class="list-group mb-2">${list}</div>`);
  else if (!commitOffset) byId('profileCommits').textContent = 'No public commits recorded yet.';
  commitOffset += rows.length;
  button.classList.toggle('d-none', rows.length < 20);
}
byId('moreCommits').addEventListener('click', () => loadCommits());
let activeTab = 'login';

function selectTab(tab) {
  activeTab = tab;
  const login = tab === 'login';
  byId('loginTab').classList.toggle('active', login);
  byId('registerTab').classList.toggle('active', !login);
  byId('loginTab').setAttribute('aria-selected', String(login));
  byId('registerTab').setAttribute('aria-selected', String(!login));
  byId('loginForm').classList.toggle('d-none', !login);
  byId('registerForm').classList.toggle('d-none', login);
}

function showSignedOut() {
  byId('authView').classList.remove('d-none');
  byId('accountView').classList.add('d-none');
  byId('personalDashboard').classList.add('d-none');
}

async function loadDashboard(userId) {
  const dashboard = byId('personalDashboard');
  dashboard.classList.remove('d-none');
  byId('dashboardStats').innerHTML = '<div class="text-body-secondary">Loading your progress…</div>';
  byId('dashboardLevel').innerHTML = '';
  byId('dashboardBadges').innerHTML = '';
  byId('dashboardHistory').innerHTML = 'Loading challenge history…';
  byId('dashboardRewards').textContent = 'Loading rewards…';
  commitStudentId = null;
  byId('moreCommits').classList.add('d-none');
  for (const id of ['profileGraph', 'profileMilestones', 'profileCommits']) byId(id).textContent = 'Loading…';
  const [link, xp, badges, memberships] = await Promise.all([
    supabase.from('student_accounts').select('student_id').eq('user_id', userId).maybeSingle(),
    supabase.from('xp_events').select('xp_delta').eq('user_id', userId),
    supabase.from('user_badges').select('badge_key,awarded_at,badge_catalog(name,icon,description)').eq('user_id', userId).order('awarded_at', { ascending: false }),
    supabase.from('challenge_team_members').select('challenge_id,team_id,membership_status').eq('user_id', userId).eq('membership_status', 'accepted'),
  ]);
  const xpTotal = Math.max(0, (xp.data || []).reduce((sum, row) => sum + row.xp_delta, 0));
  const level = Math.floor(xpTotal / 100) + 1;
  byId('dashboardLevel').innerHTML = xp.error ? errorHtml('Could not load XP: ' + xp.error.message)
    : `<div class="d-flex justify-content-between small mb-1"><strong>Level ${level}</strong><span>${xpTotal} XP · ${100 - xpTotal % 100} XP to next level</span></div><div class="progress" role="progressbar" aria-label="Level progress" aria-valuenow="${xpTotal % 100}" aria-valuemin="0" aria-valuemax="100"><div class="progress-bar" style="width:${xpTotal % 100}%"></div></div>`;
  byId('dashboardBadges').innerHTML = badges.error ? errorHtml('Could not load badges: ' + badges.error.message)
    : (badges.data || []).length ? badges.data.map(({ badge_catalog: badge }) => badge ? `<span class="badge text-bg-light border" title="${esc(badge.description)}">${esc(badge.icon)} ${esc(badge.name)}</span>` : '').join('')
      : '<span class="small text-body-secondary">Complete a challenge to earn your first badge.</span>';

  if (link.error) {
    byId('dashboardStats').innerHTML = errorHtml('Could not load linked progress: ' + link.error.message);
  } else if (!link.data) {
    byId('dashboardStats').innerHTML = '<div class="small text-body-secondary">An admin needs to link your public RKC profile to show activity and points.</div>';
    for (const id of ['profileGraph', 'profileMilestones', 'profileCommits']) byId(id).textContent = 'Link your RKC profile to see this information.';
  } else {
    const studentId = link.data.student_id;
    const [activity, awards] = await Promise.all([
      supabase.from('daily_activity').select('activity_date,commit_count,points').eq('student_id', studentId).order('activity_date'),
      supabase.from('challenge_point_awards').select('points,awarded_on').eq('student_id', studentId).order('awarded_on', { ascending: false }),
    ]);
    if (activity.error || awards.error) {
      byId('dashboardStats').innerHTML = errorHtml('Could not load points: ' + (activity.error || awards.error).message);
      byId('dashboardRewards').innerHTML = errorHtml('Could not load rewards: ' + (awards.error || activity.error).message);
      for (const id of ['profileGraph', 'profileMilestones', 'profileCommits']) byId(id).textContent = 'Profile activity could not be loaded.';
    } else {
      const rows = activity.data || [];
      const active = rows.filter((row) => row.commit_count > 0);
      const streak = computeStreaks(active.map((row) => row.activity_date), todayIn(CONFIG.TIMEZONE));
      renderProfileGraph(rows);
      const { data: student, error: studentError } = await supabase.from('students').select('name,github_username,avatar_url').eq('id', studentId).maybeSingle();
      if (!studentError && student) byId('profilePhoto').innerHTML = avatar(student, 72);
      commitStudentId = studentId;
      await loadCommits(true);
      const activityPoints = rows.reduce((sum, row) => sum + row.points, 0);
      const challengePoints = (awards.data || []).reduce((sum, row) => sum + row.points, 0);
      const rewardDays = new Map();
      for (const award of awards.data || []) rewardDays.set(award.awarded_on, (rewardDays.get(award.awarded_on) || 0) + award.points);
      byId('dashboardRewards').innerHTML = rewardDays.size
        ? `<div class="list-group">${[...rewardDays].map(([day, points]) => `<div class="list-group-item d-flex justify-content-between"><span>${esc(day)}</span><strong>+${points} RKC points</strong></div>`).join('')}</div>`
        : '<p class="small text-body-secondary">No placement rewards recorded yet.</p>';
      const stats = [['Total RKC points', activityPoints + challengePoints], ['Activity points', activityPoints], ['Challenge points', challengePoints], ['Active days', active.length], ['Current streak', streak.current], ['Best streak', streak.best], ['Commits', rows.reduce((sum, row) => sum + row.commit_count, 0)], ['Active days in last 30', active.filter((r) => r.activity_date >= addDays(todayIn(CONFIG.TIMEZONE), -29)).length]];
      byId('dashboardStats').innerHTML = stats.map(([label, value]) => `<div class="col-6 col-md-4"><div class="dashboard-stat"><div class="small text-body-secondary">${esc(label)}</div><strong>${value}</strong></div></div>`).join('');
    }
  }
  if (!link.data) byId('dashboardRewards').textContent = link.error ? 'Rewards could not be loaded.' : 'Link your public RKC profile to see placement rewards.';
  if (memberships.error) {
    byId('dashboardHistory').innerHTML = errorHtml('Could not load challenge history: ' + memberships.error.message);
    return;
  }
  const entries = memberships.data || [];
  if (!entries.length) {
    byId('dashboardHistory').innerHTML = '<p class="small text-body-secondary">No challenges joined yet. <a href="challenges.html">Browse challenges</a></p>';
    return;
  }
  const ids = entries.map((entry) => entry.challenge_id);
  const [challenges, results] = await Promise.all([
    supabase.from('challenges').select('id,title,format,status,ends_at').in('id', ids),
    supabase.from('challenge_results').select('challenge_id,team_id,score,final_rank,qualified').in('challenge_id', ids),
  ]);
  if (challenges.error || results.error) {
    byId('dashboardHistory').innerHTML = errorHtml('Could not load challenge results: ' + (challenges.error || results.error).message);
    return;
  }
  const challengeById = new Map((challenges.data || []).map((c) => [c.id, c]));
  const resultByTeam = new Map((results.data || []).map((r) => [r.team_id, r]));
  const history = entries.map((entry) => ({ challenge: challengeById.get(entry.challenge_id), result: resultByTeam.get(entry.team_id) }))
    .filter(({ challenge }) => challenge).sort((a, b) => b.challenge.ends_at.localeCompare(a.challenge.ends_at));
  byId('dashboardHistory').innerHTML = history.length ? `<div class="list-group">${history.map(({ challenge, result }) => {
    const outcome = challenge.status === 'completed' && result?.final_rank ? `#${result.final_rank} place`
      : challenge.status === 'completed' ? 'Finished' : challenge.status;
    return `<div class="list-group-item d-flex justify-content-between align-items-center gap-2"><div><strong>${esc(challenge.title)}</strong><div class="small text-body-secondary">${esc(challenge.format)} · ${esc(new Date(challenge.ends_at).toLocaleDateString())}</div></div><div class="text-end"><span class="badge text-bg-secondary">${esc(outcome)}</span>${result ? `<div class="small">${result.score} pts</div>` : ''}</div></div>`;
  }).join('')}</div>` : '<p class="small text-body-secondary">No visible challenge history.</p>';
}

async function showAccount(session) {
  byId('authView').classList.add('d-none');
  byId('accountView').classList.remove('d-none');
  byId('personalDashboard').classList.add('d-none');
  byId('accountEmail').textContent = session.user.email || 'Signed in';
  byId('profilePhoto').innerHTML = '';
  byId('accountStatus').innerHTML = '<div class="text-body-secondary">Loading account status…</div>';

  const { data: profile, error } = await supabase.from('contributor_profiles')
    .select('display_name, github_username, approval_status, review_note, reviewed_at')
    .eq('user_id', session.user.id).maybeSingle();
  if (error || !profile) {
    byId('accountStatus').innerHTML = errorHtml(error?.message || 'Your account profile is not available yet. Apply the contributor account migration, then sign out and back in.');
    return;
  }

  byId('accountHeading').textContent = `Welcome, ${profile.display_name}`;
  if (profile.github_username) byId('profilePhoto').innerHTML = avatar(profile, 72);
  byId('welcomeSubtitle').textContent = profile.approval_status === 'approved'
    ? 'Your dashboard is ready. Explore your progress and join a challenge.'
    : 'Your account status and next steps are shown below.';
  const state = {
    pending: ['warning', 'Your account is under administrator review. Please try again later after it is approved. You can still browse the public leaderboard while you wait.'],
    approved: ['success', 'Your contributor account is approved. Your public leaderboard data stays available, and you can join challenges.'],
    rejected: ['danger', 'Your registration was not approved. Contact an RKC administrator if you think this is a mistake.'],
    suspended: ['secondary', 'This account is currently suspended from participation. Contact an RKC administrator for help.'],
  }[profile.approval_status] || ['secondary', 'Account status unavailable.'];
  const github = profile.github_username ? `<div class="small text-body-secondary mt-2">GitHub: <span class="font-monospace">@${esc(profile.github_username)}</span></div>` : '';
  const note = profile.review_note ? `<div class="small mt-2"><strong>Administrator note:</strong> ${esc(profile.review_note)}</div>` : '';
  const challengeLink = profile.approval_status === 'approved' ? '<a class="btn btn-sm btn-primary mt-3" href="challenges.html"><i class="bi bi-flag me-1"></i>Browse challenges</a>' : '';
  byId('accountStatus').innerHTML = `<div class="alert alert-${state[0]} mb-0"><strong>${esc(profile.approval_status[0].toUpperCase() + profile.approval_status.slice(1))}</strong><div>${esc(state[1])}</div>${github}${note}</div>${challengeLink}`;
  if (profile.approval_status === 'approved') await loadDashboard(session.user.id);
}

byId('loginTab').addEventListener('click', () => selectTab('login'));
byId('registerTab').addEventListener('click', () => selectTab('register'));
byId('backToLogin').addEventListener('click', () => selectTab('login'));
window.addEventListener('hashchange', () => selectTab(location.hash === '#register' ? 'register' : 'login'));
selectTab(location.hash === '#register' ? 'register' : 'login');

byId('loginForm').addEventListener('submit', async (event) => {
  event.preventDefault();
  clearMessage('loginMessage');
  const button = byId('loginButton');
  button.disabled = true;
  const { error } = await supabase.auth.signInWithPassword({
    email: byId('loginEmail').value.trim(),
    password: byId('loginPassword').value,
  });
  button.disabled = false;
  if (error) {
    if (/invalid login credentials|invalid_credentials|user not found/i.test(`${error.code || ''} ${error.message || ''}`)) {
      setMessage('loginMessage', 'danger', 'We could not sign you in. Check your email and password. If you have not registered yet, create an account first.');
      const registerButton = document.createElement('button');
      registerButton.type = 'button';
      registerButton.className = 'btn btn-sm btn-outline-primary mt-2';
      registerButton.textContent = 'Register an account';
      registerButton.addEventListener('click', () => {
        byId('registerEmail').value = byId('loginEmail').value.trim();
        selectTab('register');
        byId('registerName').focus();
      });
      byId('loginMessage').querySelector('.alert')?.append(registerButton);
    } else {
      setMessage('loginMessage', 'danger', error.message || 'Sign-in failed. Please try again.');
    }
  } else byId('loginPassword').value = '';
});

byId('registerForm').addEventListener('submit', async (event) => {
  event.preventDefault();
  clearMessage('registerMessage');
  if (!event.currentTarget.reportValidity()) return;
  if (byId('registerPassword').value !== byId('registerConfirmPassword').value) {
    setMessage('registerMessage', 'danger', 'The passwords do not match. Please enter them again.');
    byId('registerConfirmPassword').focus();
    return;
  }
  const displayName = byId('registerName').value.trim();
  const githubUsername = byId('registerGithub').value.trim().replace(/^@/, '');
  if (!/^[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}$/.test(githubUsername)) {
    setMessage('registerMessage', 'danger', 'Enter a valid GitHub username (letters, numbers, and internal hyphens).');
    return;
  }
  const button = byId('registerButton');
  button.disabled = true;
  const { data, error } = await supabase.auth.signUp({
    email: byId('registerEmail').value.trim(),
    password: byId('registerPassword').value,
    options: { data: { display_name: displayName, github_username: githubUsername } },
  });
  button.disabled = false;
  if (error) {
    if (/already registered|already exists|user_already_exists/i.test(`${error.code || ''} ${error.message || ''}`)) {
      setMessage('registerMessage', 'warning', 'An account may already exist for this email. Try logging in instead.');
      const loginButton = document.createElement('button');
      loginButton.type = 'button';
      loginButton.className = 'btn btn-sm btn-outline-primary mt-2';
      loginButton.textContent = 'Go to login';
      loginButton.addEventListener('click', () => {
        byId('loginEmail').value = byId('registerEmail').value.trim();
        selectTab('login');
        byId('loginPassword').focus();
      });
      byId('registerMessage').querySelector('.alert')?.append(loginButton);
    } else {
      setMessage('registerMessage', 'danger', error.message || 'Registration failed. Please try again.');
    }
    return;
  }
  byId('registerPassword').value = '';
  byId('registerConfirmPassword').value = '';
  if (data.session) {
    await showAccount(data.session);
  } else {
    byId('loginEmail').value = byId('registerEmail').value.trim();
    byId('pageAlert').innerHTML = `<div class="alert alert-success" role="status">${esc('Your account request was created. Configure Supabase with email confirmations disabled for RKC’s no-verification signup flow, then sign in here to see your approval status.')}</div>`;
    selectTab('login');
  }
});

byId('signOutButton').addEventListener('click', async () => {
  const { error } = await supabase.auth.signOut();
  if (error) byId('pageAlert').innerHTML = errorHtml(error.message);
});

if (configError) {
  byId('pageAlert').innerHTML = errorHtml(configError);
} else {
  supabase.auth.onAuthStateChange((event, session) => {
    if (['INITIAL_SESSION', 'SIGNED_IN', 'SIGNED_OUT', 'USER_UPDATED'].includes(event)) {
      // Do network work after the auth callback returns.
      setTimeout(() => session ? showAccount(session) : showSignedOut(), 0);
    }
  });
}
