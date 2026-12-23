// Public challenge browser and approved-contributor actions.
import { supabase, configError } from './db.js';
import { $, esc, emptyHtml, errorHtml, loadingHtml } from './ui.js';

const state = { session: null, profile: null, challenges: [], memberships: [], teams: [], results: [], directory: [], ownedChallengeIds: new Set(), filter: 'all' };
const byId = (id) => document.getElementById(id);
const message = (id, kind, text) => { byId(id).innerHTML = `<div class="alert alert-${kind} py-2 small mb-0" role="status">${esc(text)}</div>`; };
const pageMessage = (kind, text) => { byId('pageAlert').innerHTML = `<div class="alert alert-${kind} mb-0" role="status">${esc(text)}</div>`; };
const when = (value) => new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' }).format(new Date(value));
const within = (c) => Date.now() >= new Date(c.starts_at).getTime() && Date.now() <= new Date(c.ends_at).getTime();
const notEnded = (c) => Date.now() <= new Date(c.ends_at).getTime();

async function loadLobbyMembers() {
  const teamIds = state.memberships.filter((m) => m.member_role === 'captain' && m.membership_status === 'accepted').map((m) => m.team_id);
  if (!teamIds.length) { state.lobbyMembers = []; return; }
  const { data, error } = await supabase.from('challenge_team_members')
    .select('team_id,user_id,member_role,membership_status').in('team_id', teamIds);
  state.lobbyMembers = error ? [] : data || [];
  state.lobbyError = error?.message || '';
}

function renderLobby(challenge, membership) {
  if (!membership || membership.membership_status !== 'accepted' || challenge.format === 'solo') return '';
  const captain = membership.member_role === 'captain';
  const members = captain ? (state.lobbyMembers || []).filter((m) => m.team_id === membership.team_id)
    : [{ user_id: state.session?.user.id, member_role: 'member', membership_status: 'accepted' }];
  const accepted = members.filter((m) => m.membership_status === 'accepted').length;
  const names = new Map(state.directory.map((p) => [p.user_id, p.display_name]));
  const rows = members.map((m) => `<li><span>${esc(m.user_id === state.session?.user.id ? 'You' : names.get(m.user_id) || 'Contributor')}${m.member_role === 'captain' ? ' · Captain' : ''}</span><span class="badge text-bg-${m.membership_status === 'accepted' ? 'success' : 'secondary'}">${esc(m.membership_status)}</span></li>`).join('');
  return `<div class="team-lobby"><strong>Team lobby</strong>
    ${captain && !state.lobbyError ? `<div class="small text-body-secondary">${accepted}/${challenge.max_team_size} accepted · ${accepted >= challenge.min_team_size ? 'Minimum team size reached' : `Needs ${challenge.min_team_size - accepted} more`}</div>` : ''}
    ${captain && state.lobbyError ? '<div class="small text-body-secondary">Could not load the roster. Refresh to try again.</div>' : ''}
    <ul>${rows}</ul></div>`;
}

function updateFormatFields() {
  const squad = byId('challengeFormat').value === 'squad';
  byId('squadMinWrap').classList.toggle('d-none', !squad);
  byId('squadMaxWrap').classList.toggle('d-none', !squad);
  const streakOption = byId('challengeRule').querySelector('option[value="streak_days"]');
  streakOption.disabled = squad || byId('challengeFormat').value === 'duo';
  if (streakOption.disabled && byId('challengeRule').value === 'streak_days') byId('challengeRule').value = 'active_days';
  byId('challengeTargetWrap').classList.toggle('d-none', byId('challengeRule').value === 'deadline_commit');
  updatePreview();
}

function updatePreview() {
  const title = byId('challengeTitle').value.trim() || 'Untitled challenge';
  const format = byId('challengeFormat').value;
  const rule = byId('challengeRule').value;
  const days = Number(byId('challengeTargetDays').value);
  const rewards = { easy: '100 / 50 / 25', medium: '200 / 100 / 50', hard: '300 / 150 / 75' };
  const ruleText = rule === 'deadline_commit' ? 'One qualifying commit before the deadline'
    : rule === 'streak_days' ? `${days} consecutive active days` : `${days} active days per member`;
  byId('challengePreview').textContent = `${title} · ${format.toUpperCase()} · ${ruleText} · ${rewards[byId('challengeDifficulty').value]} RKC points for places 1–3 · ${byId('challengeVisibility').value === 'public' ? 'Public' : 'Invite only'}`;
}

async function loadAccount(session) {
  state.session = session;
  state.profile = null;
  state.memberships = [];
  state.lobbyMembers = [];
  state.lobbyError = '';
  state.teams = [];
  state.directory = [];
  state.ownedChallengeIds = new Set();
  byId('createChallenge').classList.add('d-none');
  byId('xpSummary').classList.add('d-none');
  byId('accountPrompt').classList.toggle('d-none', !!session);
  if (!session) {
    byId('accountPromptText').textContent = 'Browse public challenges without signing in.';
    byId('myInvitations').innerHTML = `<div class="col-12">${emptyHtml('Sign in with an approved contributor account to view invitations.', 'bi-envelope')}</div>`;
    return;
  }

  const { data: profile, error } = await supabase.from('contributor_profiles')
    .select('display_name, approval_status').eq('user_id', session.user.id).maybeSingle();
  if (error || !profile) {
    byId('myInvitations').innerHTML = `<div class="col-12">${errorHtml('Could not read account approval status. Apply the account migration: ' + (error?.message || 'profile missing'))}</div>`;
    return;
  }
  state.profile = profile;
  if (profile.approval_status !== 'approved') {
    const copy = profile.approval_status === 'pending'
      ? 'Your account is waiting for administrator approval. Challenges remain browseable while you wait.'
      : `Your account status is ${profile.approval_status}. Challenge participation is unavailable.`;
    byId('myInvitations').innerHTML = `<div class="col-12"><div class="alert alert-warning mb-0">${esc(copy)}</div></div>`;
    return;
  }
  byId('createChallenge').classList.remove('d-none');
  const [{ data: memberships, error: membershipError }, { data: directory, error: directoryError }, { data: xpRows }, { data: badges }, { data: ownedIds }] = await Promise.all([
    supabase.from('challenge_team_members').select('id,challenge_id,team_id,member_role,membership_status')
      .eq('user_id', session.user.id).in('membership_status', ['invited', 'accepted']),
    supabase.rpc('rkc_approved_contributors'),
    supabase.from('xp_events').select('xp_delta').eq('user_id', session.user.id),
    supabase.from('user_badges').select('badge_key,badge_catalog(name,icon)').eq('user_id', session.user.id),
    supabase.rpc('rkc_my_challenge_ids'),
  ]);
  if (membershipError) {
    byId('myInvitations').innerHTML = `<div class="col-12">${errorHtml('Could not load challenge memberships: ' + membershipError.message)}</div>`;
  } else {
    state.memberships = memberships || [];
  }
  if (directoryError) {
    pageMessage('warning', 'The approved-contributor directory is unavailable. Apply the challenge migration before inviting teammates.');
  } else {
    state.directory = (directory || []).filter((p) => p.user_id !== session.user.id);
  }
  state.ownedChallengeIds = new Set(ownedIds || []);
  await loadLobbyMembers();
  const totalXp = Math.max(0, (xpRows || []).reduce((sum, row) => sum + row.xp_delta, 0));
  byId('xpSummary').classList.remove('d-none');
  const earnedBadges = (badges || []).map((row) => row.badge_catalog).filter(Boolean);
  byId('xpSummary').innerHTML = `<div><span class="badge rounded-pill text-bg-warning"><i class="bi bi-lightning-charge-fill me-1"></i>${totalXp} XP</span><span class="small text-body-secondary ms-2">Level ${Math.floor(totalXp / 100) + 1}</span></div><div class="d-flex gap-1 flex-wrap mt-2">${earnedBadges.length ? earnedBadges.map((badge) => `<span class="badge text-bg-light border" title="Challenge achievement">${esc(badge.icon)} ${esc(badge.name)}</span>`).join('') : '<span class="small text-body-secondary">No challenge badges yet</span>'}</div>`;
}

async function loadChallengeRows() {
  byId('challengeList').innerHTML = `<div class="col-12">${loadingHtml('Loading public challenges…')}</div>`;
  const publicQuery = supabase.from('challenges')
    .select('id,title,description,format,visibility,origin,status,starts_at,ends_at,min_team_size,max_team_size,completion_bonus_xp,difficulty,first_place_points,second_place_points,third_place_points,rule_type,target_active_days,is_automated')
    .eq('visibility', 'public').in('status', ['open', 'active', 'completed']).order('starts_at');
  const privateQuery = state.session
    ? supabase.from('challenges')
      .select('id,title,description,format,visibility,origin,status,starts_at,ends_at,min_team_size,max_team_size,completion_bonus_xp,difficulty,first_place_points,second_place_points,third_place_points,rule_type,target_active_days,is_automated')
      .eq('visibility', 'invite_only')
      .in('status', ['open', 'active', 'completed']).order('starts_at')
    : Promise.resolve({ data: [], error: null });
  const ownedQuery = state.ownedChallengeIds.size
    ? supabase.from('challenges')
      .select('id,title,description,format,visibility,origin,status,starts_at,ends_at,min_team_size,max_team_size,completion_bonus_xp,difficulty,first_place_points,second_place_points,third_place_points,rule_type,target_active_days,is_automated')
      .in('id', [...state.ownedChallengeIds])
    : Promise.resolve({ data: [], error: null });
  const [{ data, error }, { data: privateChallenges, error: privateError }, { data: ownedChallenges, error: ownedError }] = await Promise.all([publicQuery, privateQuery, ownedQuery]);
  if (error || privateError || ownedError) {
    byId('challengeList').innerHTML = `<div class="col-12">${errorHtml('Could not load challenges. Apply the Supabase migrations in order, including 20261216_automated_challenges.sql. ' + (error || privateError || ownedError).message)}</div>`;
    return false;
  }
  state.challenges = [...new Map([...(data || []), ...(privateChallenges || []), ...(ownedChallenges || [])].map((c) => [c.id, c])).values()];
  if (!state.challenges.length) {
    byId('challengeList').innerHTML = `<div class="col-12">${emptyHtml('No public challenges are open yet. Approved contributors can publish one instantly.', 'bi-flag')}</div>`;
    return false;
  }
  const ids = state.challenges.map((c) => c.id);
  const [teamResult, scoreResult] = await Promise.all([
    supabase.from('challenge_teams').select('id,challenge_id,name').in('challenge_id', ids),
    supabase.from('challenge_results').select('challenge_id,team_id,score,activity_score,submission_score,final_rank,qualified,completion_time').in('challenge_id', ids),
  ]);
  if (teamResult.error || scoreResult.error) {
    byId('challengeList').innerHTML = `<div class="col-12">${errorHtml((teamResult.error || scoreResult.error).message)}</div>`;
    return false;
  }
  state.teams = teamResult.data || [];
  state.results = scoreResult.data || [];
  renderChallengeCards();
  return true;
}

function renderRace(challenge, teamById) {
  const standings = state.results.filter((r) => r.challenge_id === challenge.id)
    .sort((a, b) => (a.final_rank ?? Infinity) - (b.final_rank ?? Infinity)
      || Number(b.qualified) - Number(a.qualified) || b.score - a.score
      || (a.completion_time || '9999').localeCompare(b.completion_time || '9999'));
  if (!standings.length) return '<p class="small text-body-secondary mt-3 mb-0">Race positions appear when participants record activity.</p>';
  const leadingScore = Math.max(1, ...standings.map((r) => r.score));
  const finished = challenge.status === 'completed';
  const membership = state.memberships.find((m) => m.challenge_id === challenge.id && m.membership_status === 'accepted');
  const personal = membership && standings.find((r) => r.team_id === membership.team_id);
  const summary = finished ? `<div class="results-summary">
    <strong>Results summary</strong>
    <div>${standings.length} entries · ${standings.filter((r) => r.final_rank != null).length} ranked</div>
    ${personal ? `<div>Your team · ${personal.final_rank ? `Place #${personal.final_rank}` : 'Unranked'} · ${personal.score} points</div>` : ''}
    <div>Placement rewards appear in your account dashboard after awards are recorded.</div>
  </div>` : '';
  const medals = ['🥇', '🥈', '🥉'];
  const podium = finished ? standings.filter((r) => r.final_rank >= 1 && r.final_rank <= 3) : [];
  const results = podium.length ? `<div class="race-podium" aria-label="Final podium">${podium.map((r) => `<div class="podium-place"><span aria-hidden="true">${medals[r.final_rank - 1]}</span><strong>#${r.final_rank} ${esc(teamById.get(r.team_id)?.name || 'Team')}</strong><small>+${[challenge.first_place_points, challenge.second_place_points, challenge.third_place_points][r.final_rank - 1] || 0} RKC points per member</small></div>`).join('')}</div>` : '';
  const lanes = standings.map((r, index) => {
    const place = r.final_rank || index + 1;
    const progress = Math.round((r.score / leadingScore) * 100);
    const detail = challenge.is_automated
      ? (r.qualified ? 'Qualified' : 'In progress')
      : `Activity ${r.activity_score} · reviewed work ${r.submission_score}`;
    return `<div class="race-lane race-color-${index % 5}">
      <div class="race-lane-label"><span><b>#${place}</b> ${esc(teamById.get(r.team_id)?.name || 'Team')}</span><strong>${r.score} pts</strong></div>
      <div class="race-track" aria-hidden="true"><div class="race-fill" style="width:${progress}%"></div><span class="race-marker" style="--position:${progress}%">🏎️</span><span class="race-finish"></span></div>
      <div class="race-detail">${esc(detail)}${r.completion_time ? ` · ${esc(when(r.completion_time))}` : ''}</div>
    </div>`;
  }).join('');
  return `<div class="race-panel"><div class="race-heading"><strong>🏁 ${finished ? 'Final standings' : 'Race standings'}</strong><span>${standings.length} entries</span></div>${summary}${results}<div class="race-board">${lanes}</div><p class="race-caption">Track length shows score relative to the leader.</p></div>`;
}

function renderChallengeCards() {
  const teamById = new Map(state.teams.map((t) => [t.id, t]));
  const membershipByChallenge = new Map(state.memberships.map((m) => [m.challenge_id, m]));
  const category = (c) => c.origin === 'user' ? 'community'
    : /^Daily Commit Dash · /.test(c.title) ? 'daily'
      : /^Weekly (5|7)-Day Streak Sprint · /.test(c.title) ? 'weekly' : 'platform';
  const labels = { daily: 'Daily challenges', weekly: 'Weekly challenges', community: 'Community challenges', platform: 'Other RKC events', completed: 'Completed challenges' };
  const groups = { daily: [], weekly: [], community: [], platform: [], completed: [] };
  const search = byId('challengeSearch').value.trim().toLowerCase();
  const status = byId('challengeStatus').value;
  for (const c of state.challenges) {
    if (status !== 'all' && c.status !== status) continue;
    if (search && ![c.title, c.description, c.format].some((value) => (value || '').toLowerCase().includes(search))) continue;
    const key = c.status === 'completed' ? 'completed' : category(c);
    if (state.filter === 'all' || state.filter === key) groups[key].push(c);
  }
  const card = (c) => {
    const current = membershipByChallenge.get(c.id);
    const teams = state.teams.filter((t) => t.challenge_id === c.id);
    const rows = renderRace(c, teamById);
    let action = '';
    if (current?.membership_status === 'invited') {
      action = `<div class="alert alert-info py-2 mt-3 mb-0">You have a team invitation. Respond in My invitations above.</div>`;
    } else if (!state.profile || state.profile.approval_status !== 'approved') {
      action = '';
    } else if (!current && ['open', 'active'].includes(c.status) && notEnded(c)) {
      action = c.format === 'solo'
        ? c.visibility === 'public'
          ? `<button class="btn btn-sm btn-primary mt-3" data-action="join-solo" data-challenge="${c.id}">Join solo</button>`
          : state.ownedChallengeIds.has(c.id)
            ? `<form class="invite-solo-form mt-3 d-flex gap-2" data-challenge="${c.id}"><select class="form-select form-select-sm" name="user_id" required><option value="">Invite an approved contributor…</option>${state.directory.map((p) => `<option value="${esc(p.user_id)}">${esc(p.display_name)}${p.github_username ? ` · @${esc(p.github_username)}` : ''}</option>`).join('')}</select><button class="btn btn-sm btn-outline-primary text-nowrap">Invite solo player</button></form>`
            : ''
        : `<form class="create-team-form mt-3 d-flex gap-2" data-challenge="${c.id}"><input class="form-control form-control-sm" name="team_name" maxlength="80" required placeholder="Team name"><button class="btn btn-sm btn-primary text-nowrap">Create team</button></form>`;
    } else if (current?.membership_status === 'accepted') {
      const actions = [];
      if (current.member_role === 'captain' && ['open', 'active'].includes(c.status) && notEnded(c) && c.format !== 'solo') {
        actions.push(`<form class="invite-form mt-3 d-flex gap-2" data-team="${current.team_id}"><select class="form-select form-select-sm" name="user_id" required><option value="">Invite an approved contributor…</option>${state.directory.map((p) => `<option value="${esc(p.user_id)}">${esc(p.display_name)}${p.github_username ? ` · @${esc(p.github_username)}` : ''}</option>`).join('')}</select><button class="btn btn-sm btn-outline-primary text-nowrap">Invite</button></form>`);
      }
      if (!c.is_automated && c.status === 'active' && within(c)) {
        actions.push(`<form class="submission-form mt-3" data-team="${current.team_id}"><label class="form-label small">Submit challenge work</label><input class="form-control form-control-sm mb-2" name="title" maxlength="120" minlength="3" required placeholder="Submission title"><textarea class="form-control form-control-sm mb-2" name="details" rows="2" minlength="10" maxlength="5000" required placeholder="What did you build?"></textarea><input class="form-control form-control-sm mb-2" name="evidence_url" type="url" placeholder="Evidence link (optional)"><button class="btn btn-sm btn-primary">Submit for review</button></form>`);
      }
      action = actions.join('');
    }
    const format = c.format === 'solo' ? 'Solo' : c.format === 'duo' ? 'Duo · 2' : `Squad · ${c.min_team_size}–${c.max_team_size}`;
    const statusClass = c.status === 'active' ? 'success' : c.status === 'completed' ? 'secondary' : 'primary';
    const difficulty = c.difficulty || 'easy';
    const rewards = `<div class="small text-body-secondary mt-1">${esc(difficulty[0].toUpperCase() + difficulty.slice(1))} · RKC placement rewards: 1st +${c.first_place_points || 0} · 2nd +${c.second_place_points || 0} · 3rd +${c.third_place_points || 0} points per linked member</div>`;
    const ruleCopy = c.rule_type === 'hourly_commit' ? 'Make qualifying public commits in three distinct IST clock hours'
      : c.rule_type === 'deadline_commit' ? 'Make at least one qualifying commit before the deadline'
      : c.rule_type === 'streak_days' ? `${c.target_active_days} consecutive active days`
        : `${c.target_active_days} active days per accepted member`;
    return `<div class="col-lg-6"><article class="card h-100 challenge-card"><div class="card-body">
      <div class="d-flex justify-content-between align-items-start gap-2"><div><div class="d-flex gap-2 align-items-center mb-2"><span class="badge text-bg-${statusClass}">${esc(c.status)}</span><span class="badge text-bg-light border">${esc(format)}</span></div><h3 class="h5 fw-semibold">${esc(c.title)}</h3></div><span class="challenge-flag" aria-hidden="true">🏁</span></div>
      <p class="text-body-secondary">${esc(c.description)}</p><div class="challenge-countdown" data-start="${esc(c.starts_at)}" data-end="${esc(c.ends_at)}" data-status="${esc(c.status)}"></div><div class="small text-body-secondary"><i class="bi bi-calendar-event me-1"></i>${esc(when(c.starts_at))} – ${esc(when(c.ends_at))}</div>
      <div class="small text-body-secondary mt-1"><i class="bi bi-people me-1"></i>${teams.length} team${teams.length === 1 ? '' : 's'} · ${esc(c.origin === 'platform' ? 'RKC challenge' : 'Community challenge')}</div>
      <div class="small mt-1"><i class="bi bi-check2-circle me-1"></i>${esc(ruleCopy)}${c.is_automated ? ' · verified automatically' : ''}</div>
      ${rewards}
      ${renderLobby(c, current)}${action}${rows}
    </div></article></div>`;
  };
  const sections = Object.entries(groups).filter(([, items]) => items.length).map(([key, items]) => {
    items.sort((a, b) => key === 'completed' ? b.ends_at.localeCompare(a.ends_at)
      : ['active', 'open'].indexOf(a.status) - ['active', 'open'].indexOf(b.status) || a.starts_at.localeCompare(b.starts_at));
    return `<section class="challenge-group"><h3 class="h5 fw-semibold">${labels[key]} <span class="badge text-bg-light border">${items.length}</span></h3><div class="row g-3">${items.map(card).join('')}</div></section>`;
  });
  byId('challengeList').innerHTML = sections.join('') || '<div class="state-box">No challenges in this category yet.</div>';
  updateCountdowns();
}

function updateCountdowns() {
  const now = Date.now();
  document.querySelectorAll('.challenge-countdown').forEach((el) => {
    if (el.dataset.status === 'completed') { el.textContent = '🏁 Completed'; return; }
    const start = new Date(el.dataset.start).getTime();
    const end = new Date(el.dataset.end).getTime();
    const remaining = (now < start ? start : end) - now;
    if (remaining <= 0) { el.textContent = 'Awaiting final results'; return; }
    const minutes = Math.ceil(remaining / 60000);
    const duration = [minutes >= 1440 ? `${Math.floor(minutes / 1440)}d` : '',
      minutes >= 60 ? `${Math.floor(minutes % 1440 / 60)}h` : '', `${minutes % 60}m`].filter(Boolean).join(' ');
    el.textContent = `${now < start ? 'Starts in' : 'Ends in'} ${duration}`;
  });
}

document.querySelector('.challenge-filters').addEventListener('click', (event) => {
  const button = event.target.closest('[data-filter]');
  if (!button) return;
  state.filter = button.dataset.filter;
  document.querySelectorAll('.challenge-filters button').forEach((item) => {
    item.classList.toggle('active', item === button);
    item.setAttribute('aria-pressed', String(item === button));
  });
  renderChallengeCards();
});
byId('challengeSearch').addEventListener('input', renderChallengeCards);
byId('challengeStatus').addEventListener('change', renderChallengeCards);
window.setInterval(updateCountdowns, 30_000);

async function loadInvitations() {
  if (!state.session || state.profile?.approval_status !== 'approved') return;
  const invited = state.memberships.filter((m) => m.membership_status === 'invited');
  if (!invited.length) {
    byId('myInvitations').innerHTML = `<div class="col-12">${emptyHtml('No pending team invitations.', 'bi-envelope-open')}</div>`;
    return;
  }
  const ids = [...new Set(invited.map((m) => m.challenge_id))];
  const teamIds = [...new Set(invited.map((m) => m.team_id))];
  const [{ data: challenges }, { data: teams }] = await Promise.all([
    supabase.from('challenges').select('id,title,format,status').in('id', ids),
    supabase.from('challenge_teams').select('id,name').in('id', teamIds),
  ]);
  const challengeMap = new Map((challenges || []).map((c) => [c.id, c]));
  const teamMap = new Map((teams || []).map((t) => [t.id, t]));
  byId('myInvitations').innerHTML = invited.map((m) => {
    const c = challengeMap.get(m.challenge_id);
    const t = teamMap.get(m.team_id);
    return `<div class="col-md-6"><div class="card h-100"><div class="card-body"><h3 class="h6 fw-semibold">${esc(c?.title || 'Challenge invitation')}</h3><p class="small text-body-secondary">Invited to join ${esc(t?.name || 'a team')} · ${esc(c?.format || 'challenge')}</p><div class="d-flex gap-2"><button class="btn btn-sm btn-primary" data-action="respond" data-membership="${m.id}" data-accept="true">Accept</button><button class="btn btn-sm btn-outline-secondary" data-action="respond" data-membership="${m.id}" data-accept="false">Decline</button></div></div></div></div>`;
  }).join('');
}

async function refresh() {
  if (state.profile?.approval_status === 'approved') {
    const { data, error } = await supabase.from('challenge_team_members')
      .select('id,challenge_id,team_id,member_role,membership_status')
      .eq('user_id', state.session.user.id).in('membership_status', ['invited', 'accepted']);
    if (!error) { state.memberships = data || []; await loadLobbyMembers(); }
  }
  const hasChallenges = await loadChallengeRows();
  await loadInvitations();
  if (hasChallenges) renderChallengeCards();
}

function showActionError(error) { pageMessage('danger', error?.message || 'The action could not be completed.'); }

byId('challengeFormat').addEventListener('change', updateFormatFields);
byId('challengeRule').addEventListener('change', updateFormatFields);
byId('createChallengeForm').addEventListener('input', updatePreview);
updateFormatFields();

byId('createChallengeForm').addEventListener('submit', async (event) => {
  event.preventDefault();
  const format = byId('challengeFormat').value;
  const form = event.currentTarget;
  if (!form.reportValidity()) return;
  const start = new Date(byId('challengeStarts').value).getTime();
  const end = new Date(byId('challengeEnds').value).getTime();
  const rule = byId('challengeRule').value;
  if (!Number.isFinite(start) || !Number.isFinite(end) || start < Date.now() || end <= start || end - start > 90 * 86400000) {
    message('createChallengeMessage', 'danger', 'Choose a future start and an end after it, within 90 days.');
    return;
  }
  const calendarDays = Math.round((Date.parse(byId('challengeEnds').value.slice(0, 10)) - Date.parse(byId('challengeStarts').value.slice(0, 10))) / 86400000) + 1;
  if (rule !== 'deadline_commit' && (!Number.isInteger(Number(byId('challengeTargetDays').value)) || Number(byId('challengeTargetDays').value) > calendarDays)) {
    message('createChallengeMessage', 'danger', 'Required days must fit within the challenge dates.');
    return;
  }
  const min = format === 'squad' ? Number(byId('squadMin').value) : null;
  const max = format === 'squad' ? Number(byId('squadMax').value) : null;
  if (format === 'squad' && min > max) { message('createChallengeMessage', 'danger', 'Squad minimum cannot exceed its maximum.'); return; }
  const button = byId('createChallengeButton');
  button.disabled = true;
  const ruleType = byId('challengeRule').value;
  const { data, error } = await supabase.rpc('rkc_create_automated_community_challenge', {
    p_title: byId('challengeTitle').value.trim(),
    p_description: byId('challengeDescription').value.trim(),
    p_format: format,
    p_visibility: byId('challengeVisibility').value,
    p_starts_at: new Date(byId('challengeStarts').value).toISOString(),
    p_ends_at: new Date(byId('challengeEnds').value).toISOString(),
    p_min_team_size: min,
    p_max_team_size: max,
    p_difficulty: byId('challengeDifficulty').value,
    p_rule_type: ruleType,
    p_target_active_days: ruleType === 'deadline_commit' ? 1 : Number(byId('challengeTargetDays').value),
  });
  button.disabled = false;
  if (error) { message('createChallengeMessage', 'danger', error.message); return; }
  message('createChallengeMessage', 'success', `Challenge published. Scoring and final rewards will run automatically (${String(data).slice(0, 8)}…).`);
  form.reset();
  updateFormatFields();
  await refresh();
});

document.addEventListener('click', async (event) => {
  const button = event.target.closest('button[data-action]');
  if (!button) return;
  const action = button.dataset.action;
  button.disabled = true;
  let result;
  if (action === 'join-solo') result = await supabase.rpc('rkc_join_solo_challenge', { p_challenge_id: button.dataset.challenge });
  if (action === 'respond') result = await supabase.rpc('rkc_respond_challenge_invite', {
    p_membership_id: button.dataset.membership, p_accept: button.dataset.accept === 'true',
  });
  if (result?.error) { button.disabled = false; showActionError(result.error); return; }
  byId('pageAlert').innerHTML = '';
  await loadAccount(state.session);
  await refresh();
});

document.addEventListener('submit', async (event) => {
  const form = event.target;
  if (form.matches('.create-team-form')) {
    event.preventDefault();
    const button = form.querySelector('button'); button.disabled = true;
    const { error } = await supabase.rpc('rkc_create_challenge_team', {
      p_challenge_id: form.dataset.challenge, p_team_name: new FormData(form).get('team_name').trim(),
    });
    if (error) { button.disabled = false; showActionError(error); return; }
  } else if (form.matches('.invite-solo-form')) {
    event.preventDefault();
    const button = form.querySelector('button'); button.disabled = true;
    const { error } = await supabase.rpc('rkc_invite_solo_challenge', {
      p_challenge_id: form.dataset.challenge, p_invited_user: new FormData(form).get('user_id'),
    });
    if (error) { button.disabled = false; showActionError(error); return; }
  } else if (form.matches('.invite-form')) {
    event.preventDefault();
    const button = form.querySelector('button'); button.disabled = true;
    const { error } = await supabase.rpc('rkc_invite_challenge_member', {
      p_team_id: form.dataset.team, p_invited_user: new FormData(form).get('user_id'),
    });
    if (error) { button.disabled = false; showActionError(error); return; }
  } else if (form.matches('.submission-form')) {
    event.preventDefault();
    const button = form.querySelector('button'); button.disabled = true;
    const fields = new FormData(form);
    const { error } = await supabase.rpc('rkc_submit_challenge_work', {
      p_team_id: form.dataset.team,
      p_title: fields.get('title').trim(),
      p_details: fields.get('details').trim(),
      p_evidence_url: fields.get('evidence_url').trim() || null,
    });
    if (error) { button.disabled = false; showActionError(error); return; }
  } else return;
  byId('pageAlert').innerHTML = '';
  await refresh();
});

byId('refreshChallenges').addEventListener('click', refresh);

if (configError) {
  byId('pageAlert').innerHTML = errorHtml(configError);
} else {
  supabase.auth.onAuthStateChange((event, session) => {
    if (['INITIAL_SESSION', 'SIGNED_IN', 'SIGNED_OUT', 'USER_UPDATED'].includes(event)) {
      setTimeout(async () => { await loadAccount(session); await refresh(); }, 0);
    }
  });
  refresh();
  window.setInterval(() => { if (!document.hidden) refresh(); }, 60_000);
}
