# AFPEN Learn & Trivia — setup guide

A free learning site plus a weekly trivia platform for AFPEN.

**Public site (no account needed):** landing page, course catalogue, and every lesson — written explanations, step-by-step worked problems, links to free videos/readings, and a quiz after each lesson.

**Free courses (one per track to start):**

| Track | Course | Lessons |
|---|---|---|
| Food Process Engineering | Heat Transfer & Thermal Processing | Heat transfer modes · Heat exchangers & LMTD · D, z and F values · Pasteurisation, UHT & sterilisation |
| Food Science & Safety | Food Safety & HACCP | Food hazards · FATTOM & microbial growth · The 7 HACCP principles · Mini HACCP plan for bottled sobolo |
| Agricultural & Postharvest | Postharvest Handling of Ghanaian Crops | Why crops are lost · Cassava to gari · Cocoa fermentation & drying · Safe grain storage |
| Study & Career Skills | Engineering Maths, Excel & Career Toolkit | Units & conversions · Rearranging formulas & logs · Excel F₀ calculator · CVs & attachments |

Signed-in members save quiz scores (2 of 3 correct passes a lesson) and download a **certificate of completion (PNG)** when they pass every lesson in a course.

**Three dashboards for signed-in members:**

- **Students**: take the weekly timed quiz, see upcoming tests, track released scores on a progress chart, review answers after release.
- **Examiners**: create and schedule tests, build questions (multiple choice, true/false, short answer), reuse questions from the bank, mark written answers, release results, view reports.
- **Super Administrators**: approve sign-ups, suspend or reactivate accounts, make or revoke examiners, change levels, edit platform settings, view the audit log.

## What's in this folder

| File | What it is |
|---|---|
| `index.html` | The whole site and app in one file. Open it in a browser to try it in **demo mode**. |
| `schema.sql` | The database: tables, security rules and grading. You paste it into Supabase once. |
| `README.md` | This guide. |

## Try it first (no setup)

Double-click `index.html`. It opens on the public landing page in demo mode. Click **Sign in** and use a demo account (password `demo1234`). Sample students, tests, results and course progress are stored in your browser. "Reset demo data" in the account menu restores everything.

---

## Go live with real student logins (free, about 20 minutes)

You need two free accounts: **Supabase** (logins + database) and **Netlify** (hosting the page). No coding.

### 1. Create the database

1. Go to **supabase.com** → sign up → **New project**. Name it `afpen-trivia`, pick a strong database password (save it somewhere), and choose the region closest to Ghana (e.g. *West EU* or *Central EU*).
2. When it's ready, open **SQL Editor** → **New query**.
3. Open `schema.sql` in Notepad (or any text editor), copy **everything**, paste it in, and click **Run**. You should see "Success. No rows returned".

### 2. Set up email sign-in

1. In Supabase go to **Authentication → Sign In / Providers → Email** and make sure Email is enabled.
2. *Confirm email* is on by default: students must click a link in their inbox before signing in. Keep it on (recommended), or turn it off for a quicker start.
3. You'll come back in step 4 to add your site's address.

### 3. Connect the app to your database

1. In Supabase go to **Project Settings → API** (or **Data API**). Copy:
   - the **Project URL** (looks like `https://abcdxyz.supabase.co`)
   - the **anon public** key (a long string starting `eyJ…`). This key is meant to be public; the security rules in `schema.sql` protect the data.
2. Open `index.html` in a text editor and find this near the top:

   ```js
   window.AFPEN_CONFIG = {
     supabaseUrl: "",
     supabaseAnonKey: ""
   };
   ```
3. Paste your values between the quotes and save. **Never** paste the `service_role` key here.

### 4. Put it online

1. Go to **app.netlify.com/drop**.
2. Drag the folder containing `index.html` onto the page. Netlify gives you an address like `https://afpen-trivia-123.netlify.app` (you can rename it in *Site settings*).
3. Back in Supabase → **Authentication → URL Configuration**, set **Site URL** to that address and add it under **Redirect URLs** too. This makes confirmation and password-reset emails link back to your site.

GitHub Pages or Vercel work just as well; any host that serves a static HTML file is fine.

### 5. Load your roster and register

1. Open your site and **Create an account** with your own email.
2. In Supabase → **SQL Editor**, run (with your email):

   ```sql
   update public.profiles set role = 'admin', status = 'active'
   where email = 'you@example.com';
   ```
3. Sign in. You'll see the administrator dashboard. From now on, do everything else in the app.

### 6. Add your examiners and students

- Share the site link with members. Each person registers with their name, preferred name, level and email.
- New accounts wait as **Pending** until you click **Activate** (Overview or Users & roles).
- To make someone an examiner: **Users & roles → Manage → Role: Examiner**.

---

## Accounts and the student roster

Only people on the approved **student roster** can create an account.

- **Sign up:** Student ID, email, phone number and password. The Student ID must be on the roster and not already used. The student's name, academic level and role come from the roster, so nobody can type a different name or pick their own role.
- **Executives:** roster entries can carry the role `admin` (Super Administrator) or `examiner`. That person gets the role automatically when they register.
- **Sign in:** email **or** Student ID, plus password. Student IDs are resolved on the server (the `auth-helper` Edge Function), so email addresses are never exposed.
- **Forgot password:** enter email or Student ID → a code is emailed to the account's address → enter the code and a new password.
- **Roster page (Super Admin):** add or edit entries, see who has registered, remove unregistered IDs, and **Release** an ID if the wrong person registered with it (their account is suspended and the ID can be used again).
- The roster is **not** public: only Super Administrators can read it, and it is never sent to the browser for anyone else.

### Email codes
For sign-up and password-reset codes, Supabase needs to send email:
1. Supabase's built-in sender only delivers to members of your Supabase team. For real students, add your own sender under **Authentication → Emails → SMTP Settings** (a free Resend or Brevo account works).
2. In **Authentication → Emails → Templates**, add `{{ .Token }}` to the *Confirm signup* and *Reset password* templates so the email shows the 6-digit code. The link in the email also works.
3. Until SMTP is set up, turn off **Confirm email** (Authentication → Sign In / Providers → Email) so students can register; the roster check still applies.

## Running the weekly trivia

1. **Examiner → Create new assessment**: title (e.g. "Week 9 · Food Chemistry"), level, opening/closing times and time limit.
2. **Add questions.** Multiple choice and true/false are marked automatically. For short answers, list the accepted answers; anything else goes to the marking queue.
3. **Publish.** Students see it as *Upcoming* and can start it once it opens.
4. After it closes, check **Marking** for written answers, then **Release results**. Students' scores, progress chart and answer review update immediately.
5. Next week: **⋯ → Duplicate for next week** copies the questions and moves the dates forward 7 days as a draft. Edit, then publish.

Post notices for everyone (or one level) under **Announcements**.

## How the rules protect the quiz

These are enforced by the database, not just hidden in the page:

- Students can never read answer keys or other students' attempts.
- Scores and correct answers stay hidden until an examiner releases results.
- Grading happens on the server when a student submits, so the score can't be faked from the browser.
- The timer is checked on the server too: answers sent after time runs out (plus the grace period in Settings) are ignored, and the last autosave counts.
- Each student gets one attempt per assessment.
- Only administrators can change roles, account status or levels; every such change is written to the audit log.
- Suspended and pending accounts can't see or take any test.

## Adding or editing courses

All course content lives in `index.html`, in the block that starts with `const COURSES = [`. Each lesson is a list of blocks:

- `P('text')` paragraph · `H('text')` subheading · `UL([...])` bullet list
- `EQ('formula', 'caption')` formula box · `KEY('...')` key-idea box · `GH('...')` Ghana-connection box
- `TBL(['Col A','Col B'], [['a','b'], ...])` table
- `examples: [{ q, steps: [...], answer }]` worked problems
- `resources: [R('Video', 'Title', 'Source', 'https://...')]` external links
- `quiz: [{ q, options: [...], a: <index of correct option>, why }]`

Copy an existing course, give it a new `id`, set `track` to `fpe`, `fss`, `aph` or `css`, and it appears in the catalogue automatically. Write `**bold**` for bold text. Keep each lesson's `id` stable once students have started, or their saved progress won't match.

## Good to know

- **Free plan pause:** Supabase pauses free projects after about a week with no activity. Weekly use normally keeps it awake; if it pauses, click *Restore* in the Supabase dashboard.
- **Email limits:** Supabase's built-in email sender is limited to a few emails per hour, which is fine for testing. For a big group signing up at once, add your own email sender under *Authentication → Emails → SMTP Settings* (e.g. a free Brevo or Resend account), or turn off *Confirm email*.
- **Profile pictures:** members choose an avatar colour with their initials; photo uploads aren't included.
- **Backups:** Supabase → *Database → Backups*, or export tables as CSV from the Table Editor.
- **Changing the look:** colours are at the top of the `<style>` section in `index.html` (`--forest`, `--green`, `--gold`, `--terra`, `--navy`). Fonts are Unbounded and Plus Jakarta Sans from Google Fonts.
- **External links:** further-study links go to free material from MIT OpenCourseWare, NPTEL, WHO, FAO, the US FDA, Khan Academy, LearnChemE, ICCO and others. They were checked in December 2026; websites move, so check them each semester.
- **Certificates** are a record of course completion in AFPEN Learn, not an accredited qualification.
