# Roz Ka Commit (RKC)

> **Aaj ka commit, kal ki progress.**

RKC tracks the daily GitHub commits of a group of people (students, teammates, a coding club…) and turns them into
points, streaks and a leaderboard.

- **Dashboard (public):** https://pranavcodes1.github.io/roz-ka-commit/
- **Contributor accounts:** https://pranavcodes1.github.io/roz-ka-commit/account.html
- **Admin:** https://pranavcodes1.github.io/roz-ka-commit/admin.html (not linked from public navigation)

It is a plain static website (HTML + CSS + JavaScript, Bootstrap 5, Chart.js) that talks directly to **Supabase**
(Postgres + Auth + Row Level Security) and the **public GitHub REST API**. There is no backend server.
It is hosted for free on **GitHub Pages**, and a **GitHub Actions** job syncs commits from GitHub **every hour**.

| Part | What it does |
|---|---|
| Dashboard (`index.html`) | Public leaderboard, contributor profiles, activity summaries, streaks, milestones and charts. No login required. |
| Contributor accounts (`account.html`) | Login or request an account. New accounts remain pending until an administrator approves them. |
| Challenges (`challenges.html`) | Browse public challenges, join Solo, create Duo/Squad teams, invite approved contributors and view automatic standings. |
| Admin (`admin.html`) | Separate sign in, contributor account approvals, contributor management and GitHub activity sync. |
| Hourly sync (`.github/workflows/sync.yml`) | Fetches new commits for everyone, every hour, without anyone clicking Refresh. |

## Points rules

Points are given **per active day, not per commit**, and only for commits made on or after the
**tracking start date**: **9 Nov 2026** (`rkc_tracking_start()` in `supabase/schema.sql`).
Commits from before that date are never stored, so they give no points, streaks or calendar activity.

| Situation | Points |
|---|---|
| First qualifying commit of a day | **10** |
| More commits the same day | 0 extra |
| No commits that day | 0 |
| Maximum per contributor per day | **10** |

- A **qualifying commit** is a real, non-merge commit on a public repository's default branch that is either
  - **linked to the contributor's GitHub account** (any public repository), or
  - in a public repository the contributor **owns** (not a fork), even if its email isn't linked to any GitHub account
    ("author: None"). Only the owner, or people they invite, can push there.

  A commit linked to a **different** GitHub account never counts, even inside the contributor's own repository.
- **Private repositories:** RKC can't see them, so an admin records that work by hand after checking it (see
  [Private repository contributions](#private-repository-contributions)). It counts for that day like public commits.
- **Days** are counted in **India time** (`Asia/Kolkata`) using the commit's author date: a commit at 00:30 IST counts for
  that day, one at 23:30 IST for the day before.
- **Where it's enforced:** points are calculated **in the database** by triggers, not in the browser. A `CHECK` constraint makes
  more than 10 points per day impossible. All history is kept in `daily_activity`.
- **Ranking:** by points, using **dense ranking**: contributors with equal points share a rank and the next rank
  follows on (1, 1, 2, …). Within a tie, rows are ordered by active days, then commits, then name.
- **Streaks:** current and best streaks count active days, allowing up to 3 inactive calendar days between them. Missed
  days don't increase the count. The current streak stays alive through the grace window and the day on which a return
  is still possible; it resets after 4 full inactive days.
- **Recognition:** see [Consistent and Comeback champ](#consistent-and-comeback-champ) below.

## Consistent and Comeback champ

Two labels highlight contributors on the dashboard. They're only there to motivate, and never affect points.

### Consistent
**Who gets it:** anyone with **3 or more active days in their current grace-aware streak**. It's about active days, not
points: it doesn't compare contributors, and any number of people can have it at once.

1. RKC counts each IST date with at least one qualifying public commit or verified private-repo contribution as one
   **active day**. It is shown separately from points.
2. Active dates separated by no more than **3 inactive calendar dates** belong to the same streak. Inactive dates never
   increase the streak count.
3. **You have the whole day.** A contributor can return on the day after 3 full missed dates and continue the streak.
   If a fourth full date passes without activity, the streak resets at the next IST midnight.
4. The Consistent tag is shown at **3 active days** in the current streak. After a reset, 3 active days in a new streak
   earn the same tag again.

Where it shows: the **Most consistent** section lists everyone with the tag (most active days in the current streak
first), their current and best active-day streak counts, and a fill-up bar of **active days in the last 30** (e.g. 5/30).
The leaderboard shows a **Consistent** tag next to their names. The bar is for information only; the tag depends on the
current streak.

*Example:* commits on 10, 11 and 12 Nov earn Consistent with 3 active days. If there are no commits on 13–15 Nov, the
streak stays at 3 through those three grace days. A commit on 16 Nov continues it at 4 active days. If 16 Nov is also
missed, the streak resets at 12:00 AM on 17 Nov; a new streak can earn Consistent after 3 active days.

**Timing:** a sync runs every hour, including at 12:00 AM IST, so commits made just before midnight are counted for the
right day within about a minute. The dashboard refreshes itself at midnight if it's left open.

### Milestone badges
Reaching these totals of **active calendar days** in RKC's tracked history earns a badge. Missing dates do not reset
milestone progress, and multiple commits on one date count as one active day:

| Total active days | Badge | Recognition |
|---:|---|---|
| 5 | 🔥 On Fire | Building a habit |
| 7 | ⚡ Week Warrior | 7 active days |
| 14 | 💪 Dedicated Coder | 14 active days |
| 21 | 🏆 Habit Builder | 21 active days |
| 30 | 💎 Monthly Champion | 30 active days |
| 50 | 🚀 Code Explorer | 50 active days |
| 75 | 🌟 Code Enthusiast | 75 active days |
| 100 | 👑 Century Coder | 100 active days |
| 150 | 🥇 Elite Coder | 150 active days |
| 200 | 🛡️ Code Guardian | 200 active days |
| 365 | 🏅 Year-Round Coder | 365 active days |

- The highest milestone badge reached shows next to the name in the leaderboard. Milestones do not reset with streaks.
  The **Consistent** tag is separate: it requires 3 active days in the current grace-aware streak.
- Contributor details also show the **best milestone ever reached**.
- The list is `MILESTONES` in `js/stats.js` and `rkc_milestones()` in `supabase/schema.sql`. Keep them identical
  (a test checks this).

### Milestone announcements
Everyone visiting the site is told when someone reaches a milestone. Achievements remain public; contributor accounts
are optional and do not replace the existing public profiles.

- **Generated in the database:** whenever a day's activity is recorded (hourly sync, manual refresh or private-repo
  entry), the database checks that contributor's total active days and stores an announcement for each newly reached
  milestone (table `milestone_announcements`). The check runs once all of a sync's commits are saved, so back-dated
  history gets the right dates.
- **Announced once per contributor:** each milestone (such as 5-day On Fire) is recorded only the first time that
  contributor reaches it. Later streaks do not repeat it; the next announcement is for the next milestone reached.
- **One modal:** visitors see a single modal listing every milestone from the **last 7 days** that their browser hasn't
  shown before, however many contributors are in it. No new milestones means no modal. The browser remembers what it
  has shown, so each visitor sees each announcement once.
- **Nothing is lost:** announcements are stored permanently, so people who visit later still see them. An open
  dashboard checks for new ones every 5 minutes and at midnight IST.
- **Recent milestone achievements** under the leaderboard lists the latest 10. It's hidden while there are none.

### Comeback champ
**Who gets it:** someone who **comes back after a break**.

1. They **had been active before**: at least one day with a commit. Brand-new contributors don't count.
2. They took a **break of 4 or more consecutive calendar days** with no activity, long enough for the Consistent streak
   to reset.
3. They **commit again**, and one day is enough. They become a **Comeback champ** that day.
4. The label disappears when the current streak reaches 3 active days and the Consistent tag appears. It can also
   disappear if the streak resets before reaching 3 days. Another comeback can earn it again.

Where it shows: a **Comeback champ** section listing everyone currently on a comeback (longest current run first), and
a **Comeback champ** tag next to their names in the leaderboard. The section is **hidden when nobody qualifies**.

*Examples:*

| Activity | Comeback champ? |
|---|---|
| Commit Mon, nothing Tue–Fri, commit Sat | ✅ from Saturday |
| Reach 3 active days after returning | ❌ Consistent replaces Comeback champ |
| Commit Mon, nothing Tue–Thu, commit Fri | ❌ within the 3-day grace period |
| First ever commits on Wed and Thu | ❌ a newcomer, not a comeback |
| Came back Sat, then nothing Sun–Wed | ❌ after the grace period ends |

The comeback threshold is in `COMEBACK` in `js/stats.js`; its minimum break follows the 3-day streak grace period.
For Consistent, `CONSISTENT_MIN_DAYS` (active days, now 3) is in the same file.

## Project structure

```
index.html                  public dashboard + leaderboard
admin.html                  admin sign-in, contributor management, manual GitHub sync
css/styles.css              theme on top of Bootstrap (light/dark, follows the system setting)
js/config.js                ← Supabase URL + public (publishable) key, timezone, sync settings
js/db.js                    Supabase client + queries
js/github.js                GitHub REST client (rate-limit handling, retries)
js/sync.js                  GitHub → Supabase sync logic (shared by the admin page and scripts/sync.js)
js/stats.js                 leaderboard, streaks, weekly/monthly series (pure functions)
js/dates.js                 timezone-safe date helpers
js/dashboard.js, js/admin.js, js/ui.js, js/theme.js   page code
account.html, js/account.js  optional contributor login, registration and approval status
challenges.html, js/challenges.js public challenge listing and approved-member participation flow
supabase/schema.sql         tables, constraints, triggers, RLS policies, grants (safe to re-run)
supabase/migrations/        additive migrations for contributor accounts and platform features
scripts/sync.js             the sync used by GitHub Actions (or run locally: npm run sync)
.github/workflows/sync.yml  hourly automatic sync
tests/                      unit tests (no setup) and integration tests (need a Supabase project)
```

## Setup from scratch (about 15 minutes)

### 1. Supabase project (free)
1. Sign up at [supabase.com](https://supabase.com) and create a project on the Free plan (region: Mumbai for India).
2. **SQL Editor → New query**, paste the whole of [`supabase/schema.sql`](supabase/schema.sql) and click **Run**.
   It creates:
   - `students`: one row per contributor (the table keeps its original name). GitHub username unique, case-insensitive.
   - `commits`: one row per commit per contributor, `UNIQUE (student_id, sha)` so re-syncs never duplicate.
   - `daily_activity`: `PRIMARY KEY (student_id, activity_date)`, commit count + points per day.
   - `admins`: which Supabase Auth users are administrators.
   - triggers, Row Level Security policies and the table grants each role needs.

### 2. Admin account
1. **Authentication → Users → Add user → Create new user**: your email and a strong password, tick *Auto Confirm User*.
2. Make that user an admin (SQL Editor):
   ```sql
   insert into public.admins (user_id)
   select id from auth.users where email = 'you@example.com';
   ```
3. Admins must be created manually in Supabase and added to `public.admins` as shown above. Never create admin accounts
   through the contributor registration form.

### 3. Contributor accounts (additive)
After applying `supabase/schema.sql`, run [`supabase/migrations/20261213_accounts.sql`](supabase/migrations/20261213_accounts.sql)
in the SQL Editor. It adds private contributor profiles, pending approval status and a protected mapping table for
linking accounts to existing public leaderboard contributors. Existing non-admin Auth users are backfilled as pending;
malformed or duplicate GitHub handles are left blank for admin follow-up. It does not replace or delete leaderboard data.
Then run [`supabase/migrations/20261213_challenges.sql`](supabase/migrations/20261213_challenges.sql) to add Solo/Duo/Squad
challenges, teams, invitations, submissions, standings, XP and badges. Then run
[`supabase/migrations/20261214_challenge_activity_scoring.sql`](supabase/migrations/20261214_challenge_activity_scoring.sql)
to enable automatic activity-based challenge scoring and placement rewards. These migrations are additive; `daily_activity`
remains the source of personal activity points, active days and streaks, while finalized placement rewards are kept in
a separate ledger and included in main leaderboard point totals. Finally, run
[`supabase/migrations/20261216_automated_challenges.sql`](supabase/migrations/20261216_automated_challenges.sql)
to enable structured activity rules, automatic challenge creation, ranking and rewards. Run migrations in this order:
`20261213_accounts.sql`, `20261213_challenges.sql`, `20261214_challenge_activity_scoring.sql`, then
`20261216_automated_challenges.sql`.

In **Authentication → Providers → Email**, allow signups and disable email confirmations. This enables registration
without email verification. New accounts are created as `pending`; an administrator changes their status from the
admin page. There is no public admin registration. Registration does not claim or modify an existing leaderboard
record. Admins review requests themselves and link an approved account to the matching public contributor when
satisfied; the mapping is stored separately from the public leaderboard record. The site does not automatically
verify email or GitHub account ownership. Apply
[`supabase/migrations/20261217_admin_registration_details.sql`](supabase/migrations/20261217_admin_registration_details.sql)
after the account migration so administrators can review the submitted email, display name and GitHub username. The
email is returned only through an admin-checked database function and is not added to public profile access.
Apply [`supabase/migrations/20261218_admin_challenge_deletion.sql`](supabase/migrations/20261218_admin_challenge_deletion.sql)
after `20261216_automated_challenges.sql` to enable permanent admin deletion for challenges in every status. Deleting a challenge
removes its competition data and rewards; deleted recurring daily/weekly challenges are not recreated by the scheduler.

### Challenge rules in this first release
- Public challenge cards and standings can be read without login. Invite-only challenge details are limited to the
  creator, invited members and admins.
- The existing hourly GitHub Actions sync also creates the current and next daily and weekly RKC challenges, starts them
  at their scheduled time, and finalizes them after activity has synced past the deadline. The workflow may process a
  start or finish up to about an hour after its scheduled time.
- Approved contributors can publish community challenges immediately. They choose Solo/Duo/Squad, duration, visibility,
  difficulty, and one structured rule: at least one qualifying commit before a deadline, a target number of active days,
  or consecutive active days. Rules are checked against linked RKC activity, not a free-form code-quality
  review. Every accepted member must qualify for the team's result.
- Apply [20261223_challenge_difficulty.sql](supabase/migrations/20261223_challenge_difficulty.sql) after the challenge
  migrations to strengthen future automated challenges. Daily challenges require qualifying public commits in three
  distinct IST clock hours. Weekly challenges require activity on all seven consecutive dates, Monday through Sunday
  IST. Both are Solo and retain their fixed rewards. Existing active and completed challenges keep their rules.
- Apply [20261224_team_streak_challenges.sql](supabase/migrations/20261224_team_streak_challenges.sql) next to enable
  streak challenges for Duo and Squad. Each accepted member must complete their own consecutive streak within the
  challenge window. Only completed member streaks contribute to the team score. A team qualifies when every accepted
  member finishes, and the earliest team completion wins. Challenges still close at their scheduled deadline.
- Apply [20261225_automatic_team_weekly.sql](supabase/migrations/20261225_automatic_team_weekly.sql) next to generate
  separate weekly Solo, Duo and four-person Squad competitions. The hourly sync creates current and next week’s
  challenges unless their recurrence keys were deleted. Invite teammates and have them accept before Monday for a
  full seven-day streak. Every accepted member must qualify for the team to rank.
- Solo entries have one player, Duo entries have two, and Squad entries use configured minimum/maximum sizes (2–10).
  Captains invite approved accounts. The challenge starts on schedule; invited members must accept to count toward a
  team, and every accepted member must meet the selected activity rule for an automated team result to qualify.
- Teams automatically earn 10 challenge points per active calendar day for each accepted member linked to an existing
  RKC contributor, from the later of the challenge start date or that member's acceptance date through the challenge
  end date (RKC timezone). Multiple commits on one date count as one active day. Admin-reviewed submission points add
  to the team activity score, which is shown separately on challenge standings.
- Challenge creators cannot set reward amounts. Difficulty selects fixed per-member rewards: Easy 100/50/25, Medium
  200/100/50, Hard 300/150/75 points for 1st/2nd/3rd. At finalization, each linked member of a team
  placed 1st, 2nd or 3rd receives that individual reward. Rewards appear as challenge points in the profile and are
  added to the contributor's main RKC leaderboard total on the award date. Only teams with a positive score qualify.
  Reward points do not modify `daily_activity`, active-day counts, or streaks; the activity chart continues to show
  activity points only.
- New automated challenges start, rank and award results without admin review. Their ranking uses activity points, then
  earliest verified completion time as a tie-breaker. Existing legacy challenges keep their prior manual workflow.
  Curated platform challenges may also grant configured XP and challenge badges to eligible finishers.
- XP is separate from RKC daily points. In this release, each 100 XP advances one level. Challenge badges include
  First Finish, Racing Champion and Squad Builder.
- The challenge page refreshes standings every 60 seconds. Racing lanes animate score changes and respect reduced motion.

### 4. Website configuration
From **Project Settings → API Keys**, copy the **Project URL** and the **publishable** key (`sb_publishable_…`, or the
legacy `eyJ…` anon key) into [`js/config.js`](js/config.js):

```js
SUPABASE_URL: 'https://abcdefghijkl.supabase.co',
SUPABASE_ANON_KEY: 'sb_publishable_…',
TIMEZONE: 'Asia/Kolkata',   // must match rkc_timezone() in schema.sql
```

> The publishable key is **meant to be public**: Row Level Security only lets it read the dashboard data.
> **Never** put a secret key (`sb_secret_…` / `service_role`) in `js/config.js`; the site detects that and refuses to start.

### 5. GitHub Pages (free)
1. Push the repository to GitHub.
2. **Settings → Pages → Build and deployment → Deploy from a branch**, branch `main`, folder `/ (root)`.
3. The site appears at `https://<user>.github.io/<repo>/` a minute after each push.
4. In Supabase **Authentication → URL Configuration**, set the Site URL to that address.

To try it locally instead: `python3 -m http.server 8080` and open http://localhost:8080 (ES modules don't load from `file://`).

### 6. Hourly automatic sync (GitHub Actions)
1. **Supabase → Project Settings → API Keys → Secret keys → Add new secret key.** Name it `github-actions` and copy it
   (`sb_secret_…`). A dedicated key can be revoked on its own later.
2. **GitHub repo → Settings → Secrets and variables → Actions → Secrets tab → New repository secret.** Add **two separate**
   secrets, each holding only the bare value (no `NAME=`, quotes or extra lines):

   | Name (exactly) | Value |
   |---|---|
   | `SUPABASE_URL` | `https://abcdefghijkl.supabase.co` |
   | `SUPABASE_SERVICE_ROLE_KEY` | the secret key from step 1 |

3. **Actions → Sync GitHub activity → Run workflow.** After ~30 s the run should be green, and its summary page lists
   the commits found and stored per contributor. From then on it runs by itself every hour.

## Daily use

- **Add a contributor** (admin page): name + GitHub username. The username is checked against GitHub (correct spelling
  and avatar are saved), and their commits since the start date are synced right away.
- **Refresh all from GitHub** updates everyone immediately; each contributor also has their own refresh button.
  Refreshing is always safe, because duplicates are ignored by the database. Normally you don't need it: the hourly sync does it.
- **Edit** a name freely. Changing a **GitHub username** deletes that contributor's old commits and points (they belonged
  to another account) and re-syncs from the new one.
- **Remove** a contributor to delete them with all their commits and points.
- **Private repository work:** see below.
- The dashboard's **Refresh** button just reloads the latest data from Supabase.

## Private repository contributions

RKC only reads public data, so commits in **private** repositories are recorded by an admin after checking them.
RKC never needs access to private repositories.

1. The contributor shares the private repository with the admin on GitHub
   (repo → **Settings → Collaborators → Add people** → the admin's GitHub account).
2. The admin opens the repository on GitHub and checks the contributor's commits for that day.
3. On the admin page, **Private repository contributions**: choose the contributor, paste the repository link, pick the
   date and enter the number of commits checked (optionally a note, e.g. the commit SHAs) → **Add verified contribution**.

Rules (enforced by the database):
- it counts for that day exactly like public commits: **10 points per active day**, no matter how many commits or repositories;
- the date must be between the start date and today; one entry per contributor, repository and day;
- removing the entry removes its commits (and the day's points if nothing else counts that day);
- **privacy:** the public dashboard only shows *"N commits in a private repository · verified by admin"* and a 🔒 next to
  the name. The repository link and the note are visible to admins only.

If the repository later becomes **public**, the hourly sync will also find those commits. Points stay the same (one per
day), but the commit count would include them twice, so remove the manual entry then.

## How the sync works

- **Sources** (both real commits from GitHub; nothing is generated or estimated):
  1. the **commit search API**, `GET /search/commits?q=author:<user> author-date:<from>..<to> merge:false`: commits linked
     to the account in any public repository;
  2. the contributor's **own repositories**: `GET /users/<user>/repos` (public, non-fork, pushed during the window), then
     `GET /repos/<user>/<repo>/commits` on the default branch. This also finds commits whose email isn't linked to GitHub.
- **Window:**
  - It never looks before the start date.
  - A first sync covers up to `BACKFILL_DAYS` (default 90).
  - Later syncs re-check `SYNC_OVERLAP_DAYS` (default 14) before the previous sync, so commits authored earlier but
    pushed later are still found, and nothing between two syncs is skipped.
- **Filtering:** commits linked to the contributor count from both sources; unlinked commits count only from their own
  repositories; commits linked to anyone else are dropped. Results are de-duplicated by SHA (a commit found by both
  sources, or also present in a fork, counts once) and inserted with `ON CONFLICT DO NOTHING`; triggers then update
  `daily_activity`.
- **Safeguards:**
  - Commits dated in the future (people really push "2099" commits) are rejected, in the code and again in the database.
  - A deleted or renamed GitHub account is reported as "user not found", not silently ignored.
  - Search returns at most 1000 results per query, so busy date ranges are split automatically.

### Schedule and limits
- **Timing:** the workflow runs **every hour at :17** (GitHub cron is UTC). One run is at 23:47 IST, just before each day
  ends. GitHub can start runs a few minutes late at busy times; nothing is lost, thanks to the 14-day re-check.
- **Overlap:** runs never overlap, and each takes about 30 seconds.
- **Pause after inactivity:** GitHub pauses scheduled workflows in a public repository after **60 days without any
  repository activity**. It emails you first; click *Enable workflow* in the Actions tab (or push anything) to resume.
- **Running it yourself:** the same sync works locally. Copy `.env.example` to `.env`, fill it in, and run `npm run sync`.

### Backup trigger: cron-job.org (recommended)
GitHub's own schedule is best-effort: runs can start late, and at busy times some are skipped entirely.
A free [cron-job.org](https://cron-job.org) job starts the same workflow every hour through GitHub's API, as a backup.
It runs at **:17 India time (:47 UTC)**, between GitHub's own :17 UTC runs. Overlapping runs are queued, and a repeated
sync just finds 0 new commits, so running both is harmless.

1. **Create a GitHub token that can only start workflows.** GitHub → your avatar → **Settings → Developer settings →
   Personal access tokens → Fine-grained tokens → Generate new token**:
   - **Name:** `rkc-cron-job-org`; **Expiration:** up to 1 year (put a reminder in your calendar to renew it)
   - **Repository access:** *Only select repositories* → `roz-ka-commit`
   - **Permissions → Repository permissions → Actions: Read and write** (nothing else)
   - Generate and copy the token (`github_pat_…`).
2. **cron-job.org → sign up (free) → Create cronjob**:
   - **Title:** `RKC hourly sync`
   - **URL:** `https://api.github.com/repos/PranavCodes1/roz-ka-commit/actions/workflows/sync.yml/dispatches`
   - **Execution schedule:** *Custom* → minutes `17`, every hour, every day; **Time zone:** `Asia/Kolkata`
   - **Advanced → Request method:** `POST`
   - **Advanced → Headers:**

     | Key | Value |
     |---|---|
     | `Authorization` | `Bearer github_pat_…` (your token) |
     | `Accept` | `application/vnd.github+json` |
     | `X-GitHub-Api-Version` | `2022-11-28` |
     | `Content-Type` | `application/json` |

   - **Advanced → Request body:** `{"ref":"main"}`
   - Under **Notifications**, tick *notify me when an execution fails*.
3. Click **Test run**. The response must be **`204 No Content`**, and a new run appears within seconds under
   **Actions → Sync GitHub activity** (event: `workflow_dispatch`). Then save the job.

| cron-job.org shows | Meaning |
|---|---|
| `204` | Working. |
| `401 Bad credentials` | Token wrong, expired or missing `Bearer `. |
| `403` / `404 Not Found` | The token can't see the repository, or lacks **Actions: Read and write**. |
| `422` | Body isn't `{"ref":"main"}`, or the method isn't `POST`. |

When the token expires, generate a new one the same way and paste it into the job's `Authorization` header.

### Troubleshooting the automatic sync
Failed runs are emailed to you. Open the run: the reason is shown in a red box at the top.

| Message on the run page | Fix |
|---|---|
| **SUPABASE_URL missing** / **SUPABASE_SERVICE_ROLE_KEY missing** | The secret isn't where Actions can read it. It must be a **repository secret** under Settings → Secrets and variables → **Actions** (not Environments, Codespaces or Dependabot), named exactly as above, one secret per value. |
| **Key saved as a Variable** | It was added on the Variables tab, where it's visible in plain text. Delete it, create a new secret key in Supabase (delete the old one), add it on the **Secrets** tab. |
| **Wrong Supabase key** / **…looks wrong** | Use a **secret** key (`sb_secret_…`), not the publishable key, and paste only the key. |
| **Supabase rejected the key** | The key is invalid or from another project. Copy a fresh secret key. |
| **Key has no write access** | Re-run `supabase/schema.sql` in the SQL Editor (it grants the sync's role access to the tables). |
| **Could not reach Supabase** | Check `SUPABASE_URL` is just `https://<project-ref>.supabase.co`. |
| **Database not set up** | Run `supabase/schema.sql`. |
| Yellow **Sync failed for @user** warning | That GitHub account was renamed or deleted. Edit the contributor's username on the admin page. |

## Free plan usage

Everything runs on free tiers.

| Service | Usage | Free limit |
|---|---|---|
| GitHub Actions (hourly sync + cron-job.org backup) | ~24–48 runs/day × ~30 s | **Unlimited** minutes for public repositories (2,000 min/month if the repo were private) |
| GitHub search API | ~1 request per contributor per run | 30 requests/minute with the Actions token |
| Supabase | a few small requests per run; one short row per commit | No API request cap; 500 MB database |
| GitHub Pages | static files | Free for public repositories |
| cron-job.org | 1 request/hour | Free |

Supabase pauses free projects after 7 days without activity; the hourly sync keeps the project active.

## GitHub API limitations

| Limit | Effect in RKC |
|---|---|
| Search API: **10 requests/min** without a token, **30/min** with one | Each contributor needs ≥ 1 request per sync. RKC reads the `X-RateLimit-*` headers and **waits automatically**. The hourly sync uses the Actions token. On the admin page you can paste a GitHub token (fine-grained, **no permissions needed**, kept only in your browser) to make manual refreshes faster. |
| Core API: 60 requests/hour without a token, 1,000+/hour with one | Used to verify usernames and to read contributors' own repositories (about 1 request per contributor + 1 per recently pushed repo per sync). The hourly sync uses the Actions token. For manual **Refresh all** with many contributors, paste a GitHub token on the admin page. |
| Secondary rate limits / `Retry-After` | Honoured automatically; temporary 5xx and network errors are retried. |
| Only **public repositories** and the **default branch** are searchable | Feature-branch commits count once merged (by their original author date). Private-repo commits are invisible to RKC. |
| Commits outside their own repositories must be **linked to the GitHub account** | In someone else's repository, the commit email must be one of the contributor's verified GitHub emails (as for the GitHub contribution graph). In their own repositories this isn't needed. |
| Commits that exist only in forks may not be indexed | Ask contributors to commit to their own repositories. |
| Search indexing is not instant | New pushes can take a few minutes to appear; later syncs re-check the last 14 days. |
| Git author dates can be set to anything | Future dates are rejected. Back-dated commits can't be detected by any public API and count on the date they claim (but never before the start date). |

## Security model

- **Browser:** only ever has the **publishable key**.
- **Sync:** the hourly sync uses a **secret key** stored only in GitHub's encrypted Actions secrets; it is never in the
  website or the repository, and is never printed in logs.
- **Row Level Security** on every table:
  - anyone can `SELECT` contributors (`students`), commits and daily activity (that's the public dashboard);
  - writes to `students` and `commits` require `public.is_admin()`, i.e. the signed-in user is listed in `admins`;
  - nobody can write `daily_activity` directly; only the `SECURITY DEFINER` triggers do;
  - `admins` cannot be modified through the API at all (SQL Editor only);
  - `manual_contributions` (private-repo work): anyone can see date and commit count, only admins can add/remove entries,
    and the repository link and note can only be read by admins (column privileges + an admin-only function).
- **Table privileges** are also granted explicitly per role as a second layer.
- **Admin sign-in** uses Supabase Auth (email + password). Hiding the admin UI is cosmetic; the database enforces the rules.
- **Contributor registration** creates a `pending` profile through a database trigger. Approval transitions run through
  the admin-only `rkc_review_contributor()` function; user-supplied Auth metadata cannot grant access.
- **Contributor profiles** are private to their owner and admins. Public dashboard queries do not expose account email,
  approval state, or review notes. Admin sign-in is not linked from public navigation.
- **Challenge writes** go through server-side RPCs that check contributor approval. Clients cannot directly write
  scores, XP, ranks, challenge reviews, or badges. Admin review functions require `public.is_admin()` and rewards never update
  `daily_activity`; finalized rank rewards are written to a separate protected ledger and included in main leaderboard
  totals.
- **Challenge data visibility** is policy-controlled: public challenges and standings can be read by visitors;
  invite-only challenge records and submission evidence are limited to relevant accounts and admins. Account-to-student
  links are readable only by the linked user and admins.

## Updating

When a new version changes `supabase/schema.sql`, run the whole file again in the **SQL Editor**. It is idempotent: it
updates functions, triggers, policies and grants, and keeps your contributors and their data.
Website changes go live automatically via GitHub Pages after a push.

**Changing the start date:** edit the date in `rkc_tracking_start()` in `supabase/schema.sql` and re-run the file. Commits
from before the new date are deleted with their points. If you move the date *earlier*, tick **Full re-scan** on the admin
page and refresh, so the older commits are fetched.

**Changing the timezone:** edit `TIMEZONE` in `js/config.js` **and** `rkc_timezone()` in `supabase/schema.sql`, re-run the
file, then run `select public.rkc_rebuild_daily_activity();` to recompute every day.

## Tests

```bash
npm test          # unit tests: points, leaderboard, streaks, series, GitHub client, rate limits, sync logic (no setup)

npm install       # the integration tests need @supabase/supabase-js
cp .env.example .env   # point it at a THROWAWAY or local Supabase project (tests create and delete data)
npm run test:db   # RLS, constraints, duplicates, points triggers, start date, username change, cascade, live GitHub sync
```

To run Supabase locally: `npx supabase init && npx supabase start`, apply the schema with
`psql postgresql://postgres:postgres@127.0.0.1:54322/postgres -f supabase/schema.sql`, and use the printed URL/keys.
The points tests need a start date at least 3 days in the past; on a local database set one with:

```sql
create or replace function public.rkc_tracking_start() returns date language sql immutable as $$ select date '2026-10-25' $$;
```
