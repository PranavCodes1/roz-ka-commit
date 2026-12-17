// Optional contributor sign-in and registration. The public dashboard remains anonymous.
import { supabase, configError } from './db.js';
import { $, esc, errorHtml } from './ui.js';
import { CONFIG } from './config.js';
import { computeStreaks } from './stats.js';
import { todayIn } from './dates.js';

const byId = (id) => document.getElementById(id);
const setMessage = (id, kind, text) => {
  byId(id).innerHTML = `<div class="alert alert-${kind} py-2 small mb-0" role="status">${esc(text)}</div>`;
};
const clearMessage = (id) => { byId(id).innerHTML = ''; };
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
}

async function showAccount(session) {
  byId('authView').classList.add('d-none');
  byId('accountView').classList.remove('d-none');
  byId('accountEmail').textContent = session.user.email || 'Signed in';
  byId('accountStatus').innerHTML = '<div class="text-body-secondary">Loading account status…</div>';

  const { data: profile, error } = await supabase.from('contributor_profiles')
    .select('display_name, github_username, approval_status, review_note, reviewed_at')
    .eq('user_id', session.user.id).maybeSingle();
  if (error || !profile) {
    byId('accountStatus').innerHTML = errorHtml(error?.message || 'Your account profile is not available yet. Apply the contributor account migration, then sign out and back in.');
    return;
  }

  byId('accountHeading').textContent = `Welcome, ${profile.display_name}`;
  const state = {
    pending: ['warning', 'Your account is under administrator review. Please try again later after it is approved. You can still browse the public leaderboard while you wait.'],
    approved: ['success', 'Your contributor account is approved. Your public leaderboard data stays available, and you can join challenges.'],
    rejected: ['danger', 'Your registration was not approved. Contact an RKC administrator if you think this is a mistake.'],
    suspended: ['secondary', 'This account is currently suspended from participation. Contact an RKC administrator for help.'],
  }[profile.approval_status] || ['secondary', 'Account status unavailable.'];
  const github = profile.github_username ? `<div class="small text-body-secondary mt-2">GitHub: <span class="font-monospace">@${esc(profile.github_username)}</span></div>` : '';
  const note = profile.review_note ? `<div class="small mt-2"><strong>Administrator note:</strong> ${esc(profile.review_note)}</div>` : '';
  let linkedStats = '';
  if (profile.approval_status === 'approved') {
    const { data: link } = await supabase.from('student_accounts').select('student_id').eq('user_id', session.user.id).maybeSingle();
    if (link) {
      const { data: activity, error: activityError } = await supabase.from('daily_activity')
        .select('activity_date,commit_count,points').eq('student_id', link.student_id).order('activity_date');
      if (!activityError) {
        const { data: challengeAwards } = await supabase.from('challenge_point_awards')
          .select('points').eq('student_id', link.student_id);
        const active = (activity || []).filter((row) => row.commit_count > 0);
        const streaks = computeStreaks(active.map((row) => row.activity_date), todayIn(CONFIG.TIMEZONE));
        const activityPoints = (activity || []).reduce((sum, row) => sum + row.points, 0);
        const challengePoints = (challengeAwards || []).reduce((sum, row) => sum + row.points, 0);
        const points = activityPoints + challengePoints;
        const commits = (activity || []).reduce((sum, row) => sum + row.commit_count, 0);
        linkedStats = `<div class="card mt-3"><div class="card-body"><h3 class="h6 fw-semibold">Linked RKC progress</h3><div class="row g-2 mt-1"><div class="col-6 col-md-3"><div class="small text-body-secondary">Total points</div><strong>${points}</strong></div><div class="col-6 col-md-3"><div class="small text-body-secondary">Challenge points</div><strong>${challengePoints}</strong></div><div class="col-6 col-md-3"><div class="small text-body-secondary">Active days</div><strong>${active.length}</strong></div><div class="col-6 col-md-3"><div class="small text-body-secondary">Current streak</div><strong>${streaks.current}</strong></div><div class="col-6 col-md-3"><div class="small text-body-secondary">Commits</div><strong>${commits}</strong></div></div></div></div>`;
      }
    } else {
      linkedStats = `<div class="alert alert-light border mt-3 mb-0 small">Your GitHub handle has not been linked to a public leaderboard profile yet. An administrator can link it after checking the matching handle.</div>`;
    }
  }
  const challengeLink = profile.approval_status === 'approved' ? '<a class="btn btn-sm btn-primary mt-3" href="challenges.html"><i class="bi bi-flag me-1"></i>Browse challenges</a>' : '';
  byId('accountStatus').innerHTML = `<div class="alert alert-${state[0]} mb-0"><strong>${esc(profile.approval_status[0].toUpperCase() + profile.approval_status.slice(1))}</strong><div>${esc(state[1])}</div>${github}${note}</div>${linkedStats}${challengeLink}`;
}

byId('loginTab').addEventListener('click', () => selectTab('login'));
byId('registerTab').addEventListener('click', () => selectTab('register'));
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
