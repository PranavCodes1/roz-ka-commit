// Admin page: sign in, manage students, sync GitHub activity.
// Every write is checked again by Supabase Row Level Security; hiding the UI is not the security boundary.
import { CONFIG } from './config.js';
import { supabase, configError, loadStudents, loadActivity, loadChallengePointAwards, loadTrackingStart, syncStore } from './db.js';
import { formatDay, todayIn } from './dates.js';
import { GitHubClient, normalizeToken } from './github.js';
import { syncStudent, syncAll } from './sync.js';
import { $, esc, avatar, ghUrl, loadingHtml, emptyHtml, errorHtml, relativeTime, errMsg } from './ui.js';

const USERNAME_RE = /^[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}$/;
const TOKEN_KEY = 'rkc-github-token';
const state = { students: [], totals: new Map(), syncing: false, accountRequests: [], accountLinks: [] };

const show = (id) => ['#authView', '#notAdminView', '#adminView'].forEach((v) => $(v).classList.toggle('d-none', v !== id));
const msg = (kind, text) => `<div class="alert alert-${kind} py-2 small">${esc(text)}</div>`;

// ---------- token storage (this browser only; never sent anywhere but api.github.com) ----------
function readToken() {
  try { return sessionStorage.getItem(TOKEN_KEY) || localStorage.getItem(TOKEN_KEY) || ''; } catch { return ''; }
}
function saveToken() {
  const token = normalizeToken($('#ghToken').value);
  $('#ghToken').value = token;
  try {
    sessionStorage.removeItem(TOKEN_KEY);
    localStorage.removeItem(TOKEN_KEY);
    if (token) ($('#rememberToken').checked ? localStorage : sessionStorage).setItem(TOKEN_KEY, token);
  } catch { /* storage unavailable: token lives only in the input */ }
  return token;
}
function forgetToken() {
  $('#ghToken').value = '';
  try { sessionStorage.removeItem(TOKEN_KEY); localStorage.removeItem(TOKEN_KEY); } catch { /* ignore */ }
}
let tokenWarned = false;
function github(onWait) {
  tokenWarned = false;
  return new GitHubClient({
    token: saveToken(),
    onWait,
    // An invalid optional token must never block a sync: drop it and carry on without it.
    onTokenRejected: () => {
      forgetToken();
      if (tokenWarned) return;
      tokenWarned = true;
      $('#tokenNote').innerHTML = msg('warning', 'GitHub rejected the token in this field (invalid, expired, or a password your browser filled in). It has been removed; syncing continues without a token. Paste a valid token (github_pat_…) only if you need faster manual refreshes.');
    },
  });
}

// ---------- auth ----------
async function route(session) {
  $('#bootState').innerHTML = '';
  if (!session) {
    $('#signOutBtn').classList.add('d-none');
    $('#whoami').textContent = 'Manage contributors and sync GitHub activity.';
    show('#authView');
    return;
  }
  $('#signOutBtn').classList.remove('d-none');
  $('#whoami').textContent = `Signed in as ${session.user.email}`;
  const { data: isAdmin, error } = await supabase.rpc('is_admin');
  if (error) {
    $('#pageAlert').innerHTML = errorHtml('Could not check admin status: ' + errMsg(error));
    return;
  }
  if (!isAdmin) {
    $('#myUserId').textContent = session.user.id;
    show('#notAdminView');
    return;
  }
  show('#adminView');
  const start = await loadTrackingStart();
  $('#trackingStart').textContent = start ? formatDay(start) : 'unknown';
  $('#trackingStartNote').textContent = start ? formatDay(start) : 'the start date';
  if (!start) {
    $('#pageAlert').innerHTML = errorHtml('The database is missing rkc_tracking_start(). Re-run supabase/schema.sql in the Supabase SQL Editor, otherwise commits from before the start date would be counted.');
  }
  if (start) $('#privDate').min = start;
  $('#privDate').max = todayIn(CONFIG.TIMEZONE);
  if (!$('#privDate').value) $('#privDate').value = todayIn(CONFIG.TIMEZONE);
  await refreshStudents();
  await loadPrivate();
  await loadAccountRequests();
  await loadChallengeModeration();
}

$('#loginForm').addEventListener('submit', async (e) => {
  e.preventDefault();
  const btn = $('#loginBtn');
  btn.disabled = true;
  $('#loginError').innerHTML = '';
  const { error } = await supabase.auth.signInWithPassword({ email: $('#email').value.trim(), password: $('#password').value });
  btn.disabled = false;
  if (error) $('#loginError').innerHTML = msg('danger', error.message);
  else $('#password').value = '';
});

$('#signOutBtn').addEventListener('click', () => supabase.auth.signOut());

// ---------- contributor account approvals ----------
async function loadAccountRequests() {
  const box = $('#accountRequests');
  box.innerHTML = loadingHtml('Loading contributor accounts…');
  const [profilesResult, linksResult] = await Promise.all([
    supabase.rpc('rkc_admin_list_contributor_requests'),
    supabase.from('student_accounts').select('user_id,student_id'),
  ]);
  if (profilesResult.error || linksResult.error) {
    const error = profilesResult.error || linksResult.error;
    box.innerHTML = `<div class="p-3">${errorHtml('Could not load contributor details. Apply supabase/migrations/20261217_admin_registration_details.sql after the account migration. ' + errMsg(error))}</div>`;
    return;
  }
  state.accountRequests = profilesResult.data || [];
  state.accountLinks = linksResult.data || [];
  const pending = state.accountRequests.filter((p) => p.approval_status === 'pending').length;
  $('#accountRequestCount').textContent = pending;
  renderAccountRequests();
}

function renderAccountRequests() {
  const rows = state.accountRequests;
  if (!rows.length) {
    $('#accountRequests').innerHTML = `<div class="p-3 text-body-secondary small">No contributor accounts yet. The existing public leaderboard works independently.</div>`;
    return;
  }
  $('#accountRequests').innerHTML = `<div class="table-responsive"><table class="table align-middle mb-0">
    <thead><tr><th>Submitted details</th><th>Status</th><th class="d-none d-md-table-cell">Registered</th><th class="text-end">Review</th></tr></thead>
    <tbody>${rows.map((p) => {
      const actions = p.approval_status === 'approved'
        ? `<button class="btn btn-sm btn-outline-warning" data-account-status="suspended" data-account-id="${esc(p.user_id)}">Suspend</button>`
        : `<button class="btn btn-sm btn-primary" data-account-status="approved" data-account-id="${esc(p.user_id)}">Approve</button>
           <button class="btn btn-sm btn-outline-danger ms-1" data-account-status="rejected" data-account-id="${esc(p.user_id)}">Reject</button>`;
      const linked = state.accountLinks.find((link) => link.user_id === p.user_id);
      const matchingStudent = p.github_username && state.students.find((s) => s.github_username.toLowerCase() === p.github_username.toLowerCase());
      let linkAction = '';
      if (linked) {
        const student = state.students.find((s) => s.id === linked.student_id);
        linkAction = `<div class="small text-success mt-1">Linked to ${esc(student?.name || 'public contributor')}</div>`;
      } else if (matchingStudent && p.approval_status === 'pending') {
        linkAction = `<button class="btn btn-sm btn-outline-primary mt-1" data-account-link="approve" data-account-id="${esc(p.user_id)}" data-student-id="${matchingStudent.id}">Approve & link to @${esc(matchingStudent.github_username)}</button>`;
      } else if (matchingStudent && p.approval_status === 'approved') {
        linkAction = `<button class="btn btn-sm btn-outline-primary mt-1" data-account-link="link" data-account-id="${esc(p.user_id)}" data-student-id="${matchingStudent.id}">Link to @${esc(matchingStudent.github_username)}</button>`;
      }
      return `<tr>
        <td><div class="fw-semibold">${esc(p.display_name)}</div><div class="small">Email: ${esc(p.email || 'Not provided')}</div><div class="small text-body-secondary">GitHub: ${p.github_username ? `@${esc(p.github_username)}` : 'Not provided'} · <span class="font-monospace">ID ${esc(p.user_id.slice(0, 8))}…</span></div>${p.review_note ? `<div class="small text-body-secondary">${esc(p.review_note)}</div>` : ''}${linkAction}</td>
        <td><span class="badge text-bg-${p.approval_status === 'approved' ? 'success' : p.approval_status === 'pending' ? 'warning' : p.approval_status === 'suspended' ? 'secondary' : 'danger'}">${esc(p.approval_status)}</span></td>
        <td class="small text-body-secondary d-none d-md-table-cell">${esc(formatDay(p.created_at.slice(0, 10)))}</td>
        <td class="text-end text-nowrap">${actions}</td>
      </tr>`;
    }).join('')}</tbody></table></div>`;
}

$('#accountRequests').addEventListener('click', async (event) => {
  const linkButton = event.target.closest('button[data-account-link]');
  if (linkButton) {
    const profile = state.accountRequests.find((row) => row.user_id === linkButton.dataset.accountId);
    const student = state.students.find((row) => row.id === Number(linkButton.dataset.studentId));
    if (!window.confirm(`Confirm that you have reviewed ${profile?.display_name || 'this contributor'}'s request and want to link it to the public profile @${student?.github_username || ''}?`)) return;
    linkButton.disabled = true;
    const fn = linkButton.dataset.accountLink === 'approve' ? 'rkc_admin_approve_and_link' : 'rkc_admin_link_student';
    const { error } = await supabase.rpc(fn, {
      p_user_id: linkButton.dataset.accountId,
      p_student_id: Number(linkButton.dataset.studentId),
    });
    if (error) {
      $('#pageAlert').innerHTML = errorHtml('Could not link account to contributor: ' + errMsg(error));
      linkButton.disabled = false;
      return;
    }
    $('#pageAlert').innerHTML = '';
    await loadAccountRequests();
    return;
  }
  const button = event.target.closest('button[data-account-status]');
  if (!button) return;
  button.disabled = true;
  const { error } = await supabase.rpc('rkc_review_contributor', {
    p_user_id: button.dataset.accountId,
    p_status: button.dataset.accountStatus,
    p_note: null,
  });
  if (error) {
    $('#pageAlert').innerHTML = errorHtml('Could not update account approval: ' + errMsg(error));
    button.disabled = false;
    return;
  }
  $('#pageAlert').innerHTML = '';
  await loadAccountRequests();
});

$('#platformChallengeForm').addEventListener('submit', async (event) => {
  event.preventDefault();
  const format = $('#platformFormat').value;
  const button = event.currentTarget.querySelector('button[type="submit"]');
  button.disabled = true;
  const ruleType = $('#platformRule').value;
  const { data, error } = await supabase.rpc('rkc_admin_create_platform_automated_challenge', {
    p_title: $('#platformTitle').value.trim(),
    p_description: $('#platformDescription').value.trim(),
    p_format: format,
    p_visibility: $('#platformVisibility').value,
    p_starts_at: new Date($('#platformStarts').value).toISOString(),
    p_ends_at: new Date($('#platformEnds').value).toISOString(),
    p_min_team_size: format === 'squad' ? Number($('#platformMin').value) : null,
    p_max_team_size: format === 'squad' ? Number($('#platformMax').value) : null,
    p_completion_bonus_xp: Number($('#platformBonus').value),
    p_difficulty: $('#platformDifficulty').value,
    p_rule_type: ruleType,
    p_target_active_days: ruleType === 'deadline_commit' ? 1 : Number($('#platformTargetDays').value),
  });
  button.disabled = false;
  if (error) { $('#platformChallengeMessage').innerHTML = msg('danger', errMsg(error)); return; }
  $('#platformChallengeMessage').innerHTML = msg('success', `Platform challenge published (${String(data).slice(0, 8)}…).`);
  event.currentTarget.reset();
  await loadChallengeModeration();
});

function updatePlatformRuleFields() {
  $('#platformTargetWrap').classList.toggle('d-none', $('#platformRule').value === 'deadline_commit');
  const streakOption = $('#platformRule').querySelector('option[value="streak_days"]');
  streakOption.disabled = $('#platformFormat').value !== 'solo';
  if (streakOption.disabled && $('#platformRule').value === 'streak_days') $('#platformRule').value = 'active_days';
}
$('#platformRule').addEventListener('change', updatePlatformRuleFields);
$('#platformFormat').addEventListener('change', updatePlatformRuleFields);
updatePlatformRuleFields();

async function loadChallengeModeration() {
  const [challengeResult, submissionResult] = await Promise.all([
    supabase.from('challenges')
      .select('id,title,format,origin,status,starts_at,ends_at,difficulty,is_automated')
      .order('created_at', { ascending: false }),
    supabase.from('challenge_submissions')
      .select('id,challenge_id,team_id,title,details,evidence_url,created_at')
      .eq('review_status', 'pending').order('created_at'),
  ]);
  if (challengeResult.error || submissionResult.error) {
    const error = challengeResult.error || submissionResult.error;
    for (const id of ['#challengeRequests', '#challengeOperations', '#challengeSubmissions']) {
      $(id).innerHTML = `<div class="p-3">${errorHtml('Challenge schema unavailable. Apply the challenge migrations, including 20261216_automated_challenges.sql. ' + errMsg(error))}</div>`;
    }
    return;
  }
  const challenges = challengeResult.data || [];
  const pending = challenges.filter((c) => c.status === 'pending_review');
  const operations = challenges.filter((c) => c.status !== 'pending_review');
  const submissions = submissionResult.data || [];
  $('#challengeRequests').innerHTML = pending.length ? `<div class="table-responsive"><table class="table align-middle mb-0"><thead><tr><th>Challenge</th><th>Format</th><th>Difficulty</th><th class="text-end">Review</th></tr></thead><tbody>${pending.map((c) => `<tr><td><div class="fw-semibold">${esc(c.title)}</div><div class="small text-body-secondary">${esc(formatDay(c.starts_at.slice(0, 10)))} – ${esc(formatDay(c.ends_at.slice(0, 10)))}</div></td><td>${esc(c.format)}</td><td>${esc(c.difficulty || 'easy')}</td><td class="text-end text-nowrap"><button class="btn btn-sm btn-primary" data-challenge-action="open" data-id="${esc(c.id)}">Approve</button><button class="btn btn-sm btn-outline-danger ms-1" data-challenge-action="rejected" data-id="${esc(c.id)}">Reject</button><button class="btn btn-sm btn-outline-danger ms-1" data-challenge-delete="${esc(c.id)}" data-challenge-title="${esc(c.title)}">Delete</button></td></tr>`).join('')}</tbody></table><div class="px-3 pb-2 form-text">Placement rewards are fixed by difficulty and do not need manual point approval.</div></div>` : `<div class="p-3 text-body-secondary small">No community challenges are waiting for review.</div>`;
  $('#challengeOperations').innerHTML = operations.length ? `<div class="table-responsive"><table class="table align-middle mb-0"><thead><tr><th>Challenge</th><th>State</th><th>Ends</th><th class="text-end">Action</th></tr></thead><tbody>${operations.map((c) => {
    const canStart = c.status === 'open' && Date.now() >= new Date(c.starts_at).getTime() && Date.now() <= new Date(c.ends_at).getTime();
    const canFinalize = c.status === 'active' && Date.now() >= new Date(c.ends_at).getTime();
    let action = '<span class="small text-body-secondary">No further actions</span>';
    if (c.is_automated && ['open', 'active'].includes(c.status)) action = '<span class="small text-body-secondary">Starts, scores and rewards automatically</span>';
    else if (!c.is_automated && c.status === 'open') action = `<button class="btn btn-sm btn-outline-primary" data-challenge-action="start" data-id="${esc(c.id)}" ${canStart ? '' : 'disabled'}>Start</button>`;
    else if (!c.is_automated && c.status === 'active') action = `<button class="btn btn-sm btn-outline-success" data-challenge-action="finalize" data-id="${esc(c.id)}" ${canFinalize ? '' : 'disabled'}>Finalize & award RKC points + XP</button>`;
    const management = `<div class="d-flex gap-2 justify-content-end align-items-center flex-wrap">${action}<button class="btn btn-sm btn-outline-danger" data-challenge-delete="${esc(c.id)}" data-challenge-title="${esc(c.title)}">Delete</button></div>`;
    return `<tr><td><div class="fw-semibold">${esc(c.title)}</div><div class="small text-body-secondary">${esc(c.format)} · ${esc(c.origin)}${c.difficulty ? ` · ${esc(c.difficulty)}` : ''}</div></td><td>${esc(c.status)}</td><td class="small">${esc(formatDay(c.ends_at.slice(0, 10)))}</td><td class="text-end">${management}</td></tr>`;
  }).join('')}</tbody></table></div>` : `<div class="p-3 text-body-secondary small">No challenges to manage.</div>`;
    $('#challengeSubmissions').innerHTML = submissions.length ? `<div class="list-group list-group-flush">${submissions.map((s) => `<div class="list-group-item"><div><div class="fw-semibold">${esc(s.title)}</div><div class="small text-body-secondary">${esc(s.details)}</div>${s.evidence_url ? `<a class="small" href="${esc(s.evidence_url)}" target="_blank" rel="noopener">Open evidence</a>` : ''}</div><form class="submission-review-form d-flex gap-2 align-items-end mt-2" data-id="${esc(s.id)}"><div><label class="form-label small mb-1">Reviewed submission points</label><input class="form-control form-control-sm" type="number" name="score" min="0" max="10000" value="100" required><div class="form-text">Added to activity points.</div></div><button class="btn btn-sm btn-primary" data-review-status="approved">Approve</button><button class="btn btn-sm btn-outline-danger" data-review-status="rejected">Reject</button></form></div>`).join('')}</div>` : `<div class="p-3 text-body-secondary small">No challenge submissions waiting for review.</div>`;
}

document.addEventListener('click', async (event) => {
  const deleteButton = event.target.closest('button[data-challenge-delete]');
  if (deleteButton) {
    const title = deleteButton.dataset.challengeTitle || 'this challenge';
    if (!window.confirm(`Permanently delete “${title}”? This also deletes its teams, submissions, results, placement points, XP and challenge badges. Contributor RKC totals may decrease.`)) return;
    deleteButton.disabled = true;
    const { error } = await supabase.rpc('rkc_admin_delete_challenge', {
      p_challenge_id: deleteButton.dataset.challengeDelete,
    });
    if (error) {
      deleteButton.disabled = false;
      $('#pageAlert').innerHTML = errorHtml(errMsg(error));
      return;
    }
    $('#pageAlert').innerHTML = msg('success', 'Challenge and its related rewards were deleted.');
    await Promise.all([loadChallengeModeration(), refreshStudents()]);
    return;
  }
  const button = event.target.closest('button[data-challenge-action]');
  if (!button) return;
  button.disabled = true;
  const action = button.dataset.challengeAction;
  let result;
  if (action === 'open' || action === 'rejected') {
    result = await supabase.rpc('rkc_admin_review_challenge_rewards', {
      p_challenge_id: button.dataset.id,
      p_status: action,
      p_note: null,
    });
  }
  if (action === 'start') result = await supabase.rpc('rkc_start_challenge', { p_challenge_id: button.dataset.id });
  if (action === 'finalize') result = await supabase.rpc('rkc_finalize_challenge', { p_challenge_id: button.dataset.id });
  if (result?.error) { button.disabled = false; $('#pageAlert').innerHTML = errorHtml(errMsg(result.error)); return; }
  $('#pageAlert').innerHTML = '';
  await loadChallengeModeration();
});

document.addEventListener('submit', async (event) => {
  const form = event.target;
  if (!form.matches('.submission-review-form')) return;
  event.preventDefault();
  const button = event.submitter;
  const score = Number(new FormData(form).get('score'));
  button.disabled = true;
  const { error } = await supabase.rpc('rkc_review_challenge_submission', {
    p_submission_id: form.dataset.id,
    p_status: button.dataset.reviewStatus,
    p_score: button.dataset.reviewStatus === 'approved' ? score : 0,
    p_note: null,
  });
  if (error) { button.disabled = false; $('#pageAlert').innerHTML = errorHtml(errMsg(error)); return; }
  $('#pageAlert').innerHTML = '';
  await loadChallengeModeration();
});

// ---------- students ----------
async function refreshStudents() {
  if (!state.students.length) $('#studentTable').innerHTML = loadingHtml();
  try {
    const [students, activity, challengeAwards] = await Promise.all([loadStudents(), loadActivity(), loadChallengePointAwards()]);
    state.students = students;
    state.totals = new Map();
    for (const r of activity) {
      const t = state.totals.get(r.student_id) || { points: 0, commits: 0 };
      t.points += r.points;
      t.commits += r.commit_count;
      state.totals.set(r.student_id, t);
    }
    for (const award of challengeAwards) {
      const t = state.totals.get(award.student_id) || { points: 0, commits: 0 };
      t.points += award.points;
      state.totals.set(award.student_id, t);
    }
    renderStudents();
    fillPrivateSelect();
  } catch (err) {
    $('#studentTable').innerHTML = `<div class="p-3">${errorHtml('Could not load contributors: ' + errMsg(err))}</div>`;
  }
}

function renderStudents() {
  $('#studentCount').textContent = state.students.length;
  if (!state.students.length) {
    $('#studentTable').innerHTML = emptyHtml('No contributors yet. Add the first one using the form.', 'bi-person-plus');
    return;
  }
  const rows = state.students.map((s) => {
    const t = state.totals.get(s.id) || { points: 0, commits: 0 };
    return `<tr>
      <td><div class="d-flex align-items-center gap-2">${avatar(s)}
        <div class="min-w-0"><div class="fw-semibold text-truncate">${esc(s.name)}</div>
        <a class="handle" href="${ghUrl(s.github_username)}" target="_blank" rel="noopener">@${esc(s.github_username)}</a></div></div></td>
      <td class="text-end">${t.points}<div class="small text-body-secondary">${t.commits} commits</div></td>
      <td class="small text-body-secondary d-none d-sm-table-cell" title="${esc(s.last_synced_at || '')}">${relativeTime(s.last_synced_at)}</td>
      <td class="text-end text-nowrap">
        <button class="btn btn-sm btn-outline-secondary" data-act="sync" data-id="${s.id}" title="Refresh from GitHub"><i class="bi bi-arrow-clockwise"></i></button>
        <button class="btn btn-sm btn-outline-secondary" data-act="edit" data-id="${s.id}" title="Edit"><i class="bi bi-pencil"></i></button>
        <button class="btn btn-sm btn-outline-danger" data-act="delete" data-id="${s.id}" title="Remove"><i class="bi bi-trash"></i></button>
      </td></tr>`;
  }).join('');
  $('#studentTable').innerHTML = `<div class="table-responsive"><table class="table align-middle mb-0">
    <thead><tr><th>Contributor</th><th class="text-end">Points</th><th class="d-none d-sm-table-cell">Synced</th><th></th></tr></thead>
    <tbody>${rows}</tbody></table></div>`;
}

$('#studentTable').addEventListener('click', (e) => {
  const b = e.target.closest('button[data-act]');
  if (!b) return;
  const s = state.students.find((x) => x.id === Number(b.dataset.id));
  if (!s) return;
  if (b.dataset.act === 'sync') runSync([s]);
  if (b.dataset.act === 'edit') openEdit(s);
  if (b.dataset.act === 'delete') openDelete(s);
});

/** Look the username up on GitHub. Returns profile fields, or null if GitHub could not be reached. */
async function verifyGitHubUser(username) {
  try {
    const u = await github().getUser(username);
    if (u.type && u.type !== 'User') throw Object.assign(new Error(`@${u.login} is an ${u.type.toLowerCase()}, not a personal account.`), { fatal: true });
    return { github_username: u.login, github_id: u.id, avatar_url: u.avatar_url };
  } catch (err) {
    if (err.fatal) throw err;
    if (err.code === 'not_found') throw new Error(`GitHub user @${username} does not exist.`);
    return null; // rate limit / network: allow saving without verification
  }
}

$('#addForm').addEventListener('submit', async (e) => {
  e.preventDefault();
  const name = $('#addName').value.trim();
  const username = $('#addUser').value.trim().replace(/^@/, '');
  const out = $('#addMsg');
  if (!name) { out.innerHTML = msg('danger', 'Name is required.'); return; }
  if (!USERNAME_RE.test(username)) { out.innerHTML = msg('danger', 'That is not a valid GitHub username.'); return; }
  $('#addBtn').disabled = true;
  out.innerHTML = loadingHtml('Checking GitHub…');
  try {
    const profile = await verifyGitHubUser(username);
    const row = { name, github_username: username, ...(profile || {}) };
    const { data, error } = await supabase.from('students').insert(row).select().single();
    if (error) throw error;
    out.innerHTML = msg(profile ? 'success' : 'warning',
      `Added ${data.name} (@${data.github_username}).` + (profile ? '' : ' GitHub could not be reached to verify the username — check it is correct.'));
    $('#addForm').reset();
    await refreshStudents();
    runSync([data]);
  } catch (err) {
    out.innerHTML = msg('danger', errMsg(err));
  } finally {
    $('#addBtn').disabled = false;
  }
});

// edit
const editModal = () => bootstrap.Modal.getOrCreateInstance($('#editModal'));
function openEdit(s) {
  $('#editId').value = s.id;
  $('#editName').value = s.name;
  $('#editUser').value = s.github_username;
  $('#editUser').dataset.original = s.github_username;
  $('#editUserWarn').classList.add('d-none');
  $('#editMsg').innerHTML = '';
  $('#editSave').disabled = true;
  editModal().show();
}
$('#editUser').addEventListener('input', (e) => {
  $('#editUserWarn').classList.toggle('d-none', e.target.value.trim().toLowerCase() === e.target.dataset.original.toLowerCase());
});
$('#editForm').addEventListener('submit', async (e) => {
  e.preventDefault();
  const id = Number($('#editId').value);
  const name = $('#editName').value.trim();
  const username = $('#editUser').value.trim().replace(/^@/, '');
  const changed = username.toLowerCase() !== $('#editUser').dataset.original.toLowerCase();
  if (!name) { $('#editMsg').innerHTML = msg('danger', 'Name is required.'); return; }
  if (!USERNAME_RE.test(username)) { $('#editMsg').innerHTML = msg('danger', 'That is not a valid GitHub username.'); return; }
  $('#editSave').disabled = true;
  try {
    let patch = { name };
    if (changed) {
      $('#editMsg').innerHTML = loadingHtml('Checking GitHub…');
      const profile = await verifyGitHubUser(username);
      patch = {
        name,
        github_username: profile?.github_username || username,
        github_id: profile?.github_id ?? null,
        avatar_url: profile?.avatar_url ?? null,
      };
    }
    const { data, error } = await supabase.from('students').update(patch).eq('id', id).select().single();
    if (error) throw error;
    editModal().hide();
    await refreshStudents();
    if (changed) runSync([data]);
  } catch (err) {
    $('#editMsg').innerHTML = msg('danger', errMsg(err));
  } finally {
    $('#editSave').disabled = false;
  }
});

// delete
const deleteModal = () => bootstrap.Modal.getOrCreateInstance($('#deleteModal'));
let deleting = null;
function openDelete(s) {
  deleting = s;
  $('#deleteName').textContent = `${s.name} (@${s.github_username})`;
  $('#deleteMsg').innerHTML = '';
  $('#deleteConfirm').disabled = true; // enabled once the dialog has finished opening
  deleteModal().show();
}
// Bootstrap ignores hide() while a modal is still animating open, so the action
// buttons only become clickable after 'shown'.
$('#deleteModal').addEventListener('shown.bs.modal', () => { $('#deleteConfirm').disabled = false; });
$('#editModal').addEventListener('shown.bs.modal', () => { $('#editSave').disabled = false; });
$('#deleteConfirm').addEventListener('click', async () => {
  if (!deleting) return;
  $('#deleteConfirm').disabled = true;
  const { error } = await supabase.from('students').delete().eq('id', deleting.id);
  $('#deleteConfirm').disabled = false;
  if (error) { $('#deleteMsg').innerHTML = msg('danger', errMsg(error)); return; }
  deleteModal().hide();
  deleting = null;
  await Promise.all([refreshStudents(), loadPrivate()]);
});

// ---------- private repository contributions (verified by an admin) ----------
const REPO_RE = /^https?:\/\/(?:www\.)?github\.com\/([A-Za-z0-9-]+)\/([A-Za-z0-9._-]+)/i;

/** "https://github.com/Owner/Repo.git/" or ".../Repo/commits/main" -> "https://github.com/owner/repo" */
function normalizeRepoUrl(url) {
  const m = url.trim().match(REPO_RE);
  if (!m) return null;
  return `https://github.com/${m[1]}/${m[2].replace(/\.git$/i, '')}`.toLowerCase();
}

function fillPrivateSelect() {
  const sel = $('#privStudent');
  const current = sel.value;
  sel.innerHTML = '<option value="">Choose…</option>' + state.students
    .map((s) => `<option value="${s.id}">${esc(s.name)} (@${esc(s.github_username)})</option>`).join('');
  if (state.students.some((s) => String(s.id) === current)) sel.value = current;
}

async function loadPrivate() {
  const el = $('#privTable');
  el.innerHTML = loadingHtml();
  const { data, error } = await supabase.rpc('rkc_admin_manual_contributions');
  if (error) {
    el.innerHTML = `<div class="p-3">${errorHtml(/rkc_admin_manual_contributions|PGRST202|404/.test(error.message + error.code)
      ? 'Re-run supabase/schema.sql in the Supabase SQL Editor to enable private repository contributions.'
      : 'Could not load private contributions: ' + errMsg(error))}</div>`;
    return;
  }
  if (!data.length) { el.innerHTML = emptyHtml('No private repository contributions recorded yet.', 'bi-lock'); return; }
  const name = (id) => state.students.find((s) => s.id === id)?.name || `#${id}`;
  el.innerHTML = `<div class="table-responsive"><table class="table align-middle mb-0">
    <thead><tr><th>Date</th><th>Contributor</th><th>Repository</th><th class="text-end">Commits</th><th></th></tr></thead>
    <tbody>${data.map((r) => `<tr>
      <td class="text-nowrap">${esc(formatDay(r.activity_date))}</td>
      <td>${esc(name(r.student_id))}</td>
      <td class="min-w-0"><a class="handle" href="${esc(r.repo_url)}" target="_blank" rel="noopener"><i class="bi bi-lock me-1"></i>${esc(r.repo_url.replace('https://github.com/', ''))}</a>
        ${r.note ? `<div class="small text-body-secondary text-truncate">${esc(r.note)}</div>` : ''}</td>
      <td class="text-end num">${r.commit_count}</td>
      <td class="text-end"><button class="btn btn-sm btn-outline-danger" data-priv-del="${r.id}" title="Remove this entry"><i class="bi bi-trash"></i></button></td>
    </tr>`).join('')}</tbody></table></div>`;
}

$('#privForm').addEventListener('submit', async (e) => {
  e.preventDefault();
  const out = $('#privMsg');
  const studentId = Number($('#privStudent').value);
  const repo = normalizeRepoUrl($('#privRepo').value);
  const date = $('#privDate').value;
  const count = Number($('#privCount').value);
  if (!studentId) { out.innerHTML = msg('danger', 'Choose a contributor.'); return; }
  if (!repo) { out.innerHTML = msg('danger', 'Use a GitHub repository link like https://github.com/owner/repo.'); return; }
  if (!date) { out.innerHTML = msg('danger', 'Choose the date of the commits.'); return; }
  if (!Number.isInteger(count) || count < 1 || count > 100) { out.innerHTML = msg('danger', 'Commits must be a whole number from 1 to 100.'); return; }
  $('#privAdd').disabled = true;
  const { error } = await supabase.from('manual_contributions').insert({
    student_id: studentId, activity_date: date, commit_count: count, repo_url: repo, note: $('#privNote').value.trim() || null,
  });
  $('#privAdd').disabled = false;
  if (error) {
    out.innerHTML = msg('danger', error.code === '23505'
      ? 'This contributor already has an entry for this repository on that day. Remove it first if you want to change it.'
      : error.code === '23514' && /date/i.test(error.message) ? error.message : errMsg(error));
    return;
  }
  const who = state.students.find((s) => s.id === studentId)?.name || 'Contributor';
  out.innerHTML = msg('success', `Added: ${who}, ${count} commit${count === 1 ? '' : 's'} on ${formatDay(date)} in a private repository.`);
  $('#privRepo').value = '';
  $('#privNote').value = '';
  $('#privCount').value = '1';
  await Promise.all([refreshStudents(), loadPrivate()]);
});

$('#privTable').addEventListener('click', async (e) => {
  const b = e.target.closest('button[data-priv-del]');
  if (!b) return;
  if (!window.confirm('Remove this private repository contribution? Its commits (and the day\'s points, if nothing else counts that day) are removed.')) return;
  b.disabled = true;
  const { error } = await supabase.from('manual_contributions').delete().eq('id', Number(b.dataset.privDel));
  if (error) { b.disabled = false; $('#privMsg').innerHTML = msg('danger', errMsg(error)); return; }
  $('#privMsg').innerHTML = '';
  await Promise.all([refreshStudents(), loadPrivate()]);
});

// ---------- sync ----------
function log(html) {
  const li = document.createElement('li');
  li.innerHTML = html;
  $('#syncLog').prepend(li);
}

async function runSync(students) {
  if (state.syncing) { $('#syncStatus').innerHTML = '<span class="text-warning">A sync is already running.</span>'; return; }
  if (!students.length) { $('#syncStatus').textContent = 'No contributors to sync.'; return; }
  const trackingStart = await loadTrackingStart();
  if (!trackingStart) {
    $('#syncStatus').innerHTML = '<span class="text-danger">Sync blocked: re-run supabase/schema.sql first (missing tracking start date).</span>';
    return;
  }
  state.syncing = true;
  document.querySelectorAll('#syncAllBtn, button[data-act="sync"]').forEach((b) => (b.disabled = true));
  const bar = $('#syncProgress');
  bar.classList.remove('d-none');
  bar.firstElementChild.style.width = '0%';
  let done = 0;
  let added = 0;
  const gh = github((ms, reason) => {
    $('#syncStatus').innerHTML = `<span class="text-warning"><i class="bi bi-hourglass-split"></i> ${esc(reason)} — waiting ${Math.ceil(ms / 1000)} s…</span>`;
  });
  const opts = {
    trackingStart,
    github: gh, store: syncStore, timeZone: CONFIG.TIMEZONE,
    backfillDays: CONFIG.BACKFILL_DAYS, overlapDays: CONFIG.SYNC_OVERLAP_DAYS, full: $('#fullResync').checked,
  };
  $('#syncStatus').textContent = `Syncing ${students.length} contributor${students.length === 1 ? '' : 's'}…`;

  const results = await syncAll(students, opts, (r) => {
    done++;
    bar.firstElementChild.style.width = `${Math.round((done / students.length) * 100)}%`;
    const who = `@${esc(r.student.github_username)}`;
    if (r.ok) {
      added += r.inserted;
      log(`<i class="bi bi-check-circle text-success"></i> ${who}: ${r.unique} commits found (${r.from} → ${r.to}), <strong>${r.inserted} new</strong>`);
      $('#syncStatus').textContent = `Synced ${done} of ${students.length}…`;
    } else {
      log(`<i class="bi bi-x-circle text-danger"></i> ${who}: ${esc(errMsg(r.error))}`);
    }
  });

  const failed = results.filter((r) => !r.ok);
  const skipped = students.length - results.length;
  const limit = gh.limits.search;
  $('#syncStatus').innerHTML =
    `<span class="${failed.length ? 'text-warning' : 'text-success'}">Done: ${results.length - failed.length} synced, ${failed.length} failed` +
    `${skipped ? `, ${skipped} skipped (rate limit — try again shortly)` : ''}. ${added} new commits stored.</span>` +
    (limit ? ` <span class="text-body-secondary">Search quota left: ${limit.remaining}/${limit.limit}.</span>` : '');
  state.syncing = false;
  document.querySelectorAll('#syncAllBtn, button[data-act="sync"]').forEach((b) => (b.disabled = false));
  await refreshStudents();
}

$('#syncAllBtn').addEventListener('click', () => runSync(state.students));

// ---------- boot ----------
$('#ghToken').value = readToken();
try { $('#rememberToken').checked = !!localStorage.getItem(TOKEN_KEY); } catch { /* ignore */ }

if (configError) {
  $('#pageAlert').innerHTML = errorHtml(configError);
} else {
  $('#bootState').innerHTML = loadingHtml('Checking session…');
  supabase.auth.onAuthStateChange((event, session) => {
    if (event === 'INITIAL_SESSION' || event === 'SIGNED_IN' || event === 'SIGNED_OUT') {
      // Defer: supabase-js recommends not awaiting other calls inside this callback.
      setTimeout(() => route(session), 0);
    }
  });
}
