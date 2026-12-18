-- =====================================================================
--  AFPEN Learn & Trivia — database setup for Supabase
--  Paste this whole file into Supabase → SQL Editor → New query → Run.
--  Safe to run once on a fresh project.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------
-- 1. Platform settings (single row)
-- ---------------------------------------------------------------------
create table public.app_settings (
  id             int primary key default 1 check (id = 1),
  platform_name  text    not null default 'AFPEN Learn & Trivia',
  allow_signups  boolean not null default true,
  grace_seconds  int     not null default 30 check (grace_seconds between 0 and 600),
  levels         text[]  not null default array['100','200','300','400']
);
insert into public.app_settings (id) values (1);

-- ---------------------------------------------------------------------
-- 2. Profiles (one per login)
-- ---------------------------------------------------------------------
create table public.profiles (
  id           uuid primary key references auth.users on delete cascade,
  email        text not null,
  full_name    text not null default '',
  nickname     text,
  level        text not null default '100',
  role         text not null default 'student' check (role in ('student','examiner','admin')),
  status       text not null default 'pending' check (status in ('pending','active','suspended')),
  avatar_color text not null default '#078B58',
  created_at   timestamptz not null default now()
);

-- Helper functions (security definer so policies don't recurse)
create or replace function public.my_role() returns text
language sql stable security definer set search_path = public as $$
  select role from profiles where id = auth.uid() and status = 'active'
$$;

create or replace function public.my_level() returns text
language sql stable security definer set search_path = public as $$
  select level from profiles where id = auth.uid() and status = 'active'
$$;

create or replace function public.is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() in ('examiner','admin'), false)
$$;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() = 'admin', false)
$$;

create or replace function public.is_active_student() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() = 'student', false)
$$;

-- New sign-ups get a pending student profile
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not (select allow_signups from app_settings where id = 1) then
    raise exception 'Registration is currently closed';
  end if;
  insert into profiles (id, email, full_name, nickname, level)
  values (
    new.id,
    new.email,
    coalesce(new.raw_user_meta_data->>'full_name', ''),
    nullif(new.raw_user_meta_data->>'nickname', ''),
    coalesce(nullif(new.raw_user_meta_data->>'level', ''), '100')
  );
  return new;
end $$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Only admins may change role, status, level or email
create or replace function public.protect_profile() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  -- auth.uid() is null when run from the SQL editor (the project owner)
  if auth.uid() is not null and not public.is_admin() then
    new.role   := old.role;
    new.status := old.status;
    new.level  := old.level;
    new.email  := old.email;
  end if;
  return new;
end $$;

create trigger protect_profile_fields
  before update on public.profiles
  for each row execute function public.protect_profile();

-- ---------------------------------------------------------------------
-- 3. Assessments, questions and answer keys
-- ---------------------------------------------------------------------
create table public.assessments (
  id                uuid primary key default gen_random_uuid(),
  title             text not null,
  category          text not null default 'General',
  description       text not null default '',
  level             text not null default 'All',
  duration_min      int  not null default 15 check (duration_min between 1 and 300),
  opens_at          timestamptz,
  closes_at         timestamptz,
  published         boolean not null default false,
  results_released  boolean not null default false,
  shuffle_questions boolean not null default false,
  created_by        uuid references public.profiles(id) default auth.uid(),
  created_at        timestamptz not null default now(),
  check (closes_at is null or opens_at is null or closes_at > opens_at)
);

create table public.questions (
  id            uuid primary key default gen_random_uuid(),
  assessment_id uuid not null references public.assessments(id) on delete cascade,
  position      int  not null default 0,
  kind          text not null check (kind in ('mcq','tf','short')),
  prompt        text not null,
  options       jsonb not null default '[]'::jsonb,
  points        int  not null default 1 check (points between 0 and 100),
  created_at    timestamptz not null default now()
);
create index on public.questions (assessment_id, position);

-- Kept separate so students can never read answers
--   mcq:   {"index": 2}
--   tf:    {"value": true}
--   short: {"accepted": ["photosynthesis", "photo-synthesis"]}
create table public.question_keys (
  question_id uuid primary key references public.questions(id) on delete cascade,
  answer      jsonb not null
);

-- ---------------------------------------------------------------------
-- 4. Attempts and marks
-- ---------------------------------------------------------------------
create table public.attempts (
  id            uuid primary key default gen_random_uuid(),
  assessment_id uuid not null references public.assessments(id) on delete cascade,
  student_id    uuid not null references public.profiles(id) on delete cascade,
  started_at    timestamptz not null default now(),
  submitted_at  timestamptz,
  answers       jsonb not null default '{}'::jsonb,
  status        text not null default 'in_progress'
                check (status in ('in_progress','submitted','needs_marking','marked')),
  late          boolean not null default false,
  unique (assessment_id, student_id)
);

create table public.attempt_marks (
  attempt_id   uuid primary key references public.attempts(id) on delete cascade,
  score        numeric not null default 0,
  max_score    numeric not null default 0,
  per_question jsonb   not null default '{}'::jsonb,
  marked_by    uuid references public.profiles(id),
  marked_at    timestamptz
);

-- ---------------------------------------------------------------------
-- 5. Announcements and audit log
-- ---------------------------------------------------------------------
create table public.announcements (
  id         uuid primary key default gen_random_uuid(),
  title      text not null,
  body       text not null default '',
  level      text not null default 'All',
  created_by uuid references public.profiles(id) default auth.uid(),
  created_at timestamptz not null default now()
);

create table public.audit_log (
  id         bigserial primary key,
  actor      uuid,
  action     text not null,
  target     text,
  details    jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- 5b. Free-course progress (AFPEN Learn)
-- ---------------------------------------------------------------------
create table public.lesson_progress (
  user_id      uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  course_id    text not null,
  lesson_id    text not null,
  score        int  not null check (score >= 0),
  total        int  not null check (total > 0 and score <= total),
  passed       boolean not null default false,
  completed_at timestamptz not null default now(),
  primary key (user_id, course_id, lesson_id)
);

-- ---------------------------------------------------------------------
-- 6. Row level security
-- ---------------------------------------------------------------------
alter table public.app_settings  enable row level security;
alter table public.profiles      enable row level security;
alter table public.assessments   enable row level security;
alter table public.questions     enable row level security;
alter table public.question_keys enable row level security;
alter table public.attempts      enable row level security;
alter table public.attempt_marks enable row level security;
alter table public.announcements enable row level security;
alter table public.audit_log     enable row level security;
alter table public.lesson_progress enable row level security;

-- settings: anyone may read (login page needs it); admins update
create policy settings_read   on public.app_settings for select using (true);
create policy settings_update on public.app_settings for update using (public.is_admin());

-- profiles
create policy profiles_read_self  on public.profiles for select using (id = auth.uid() or public.is_staff());
create policy profiles_update_self on public.profiles for update using (id = auth.uid());
create policy profiles_update_admin on public.profiles for update using (public.is_admin());

-- assessments
create policy assess_staff_all on public.assessments for all
  using (public.is_staff()) with check (public.is_staff());
create policy assess_student_read on public.assessments for select
  using (public.is_active_student() and published and (level = 'All' or level = public.my_level()));

-- questions: students see prompts/options only once a test has opened
create policy q_staff_all on public.questions for all
  using (public.is_staff()) with check (public.is_staff());
create policy q_student_read on public.questions for select using (
  public.is_active_student() and exists (
    select 1 from public.assessments a
    where a.id = assessment_id and a.published
      and (a.level = 'All' or a.level = public.my_level())
      and (a.opens_at is null or a.opens_at <= now())
  )
);

-- answer keys: staff only
create policy keys_staff_all on public.question_keys for all
  using (public.is_staff()) with check (public.is_staff());

-- attempts: students read their own (no scores live here); writes go through functions
create policy attempts_read on public.attempts for select
  using (student_id = auth.uid() or public.is_staff());

-- marks: staff only (students get released scores via my_results())
create policy marks_staff_read on public.attempt_marks for select using (public.is_staff());

-- announcements
create policy ann_read on public.announcements for select using (
  public.is_staff() or (public.my_role() is not null and (level = 'All' or level = public.my_level()))
);
create policy ann_staff_write on public.announcements for insert with check (public.is_staff());
create policy ann_staff_delete on public.announcements for delete using (public.is_staff());

-- course progress: each active member reads and writes their own; staff can read all
create policy lp_read on public.lesson_progress for select
  using (user_id = auth.uid() or public.is_staff());
create policy lp_insert on public.lesson_progress for insert
  with check (user_id = auth.uid() and public.my_role() is not null);
create policy lp_update on public.lesson_progress for update
  using (user_id = auth.uid() and public.my_role() is not null)
  with check (user_id = auth.uid());

-- audit log: admins read only; rows are written by triggers
create policy audit_admin_read on public.audit_log for select using (public.is_admin());

-- ---------------------------------------------------------------------
-- 7. Test-taking functions (grading happens on the server)
-- ---------------------------------------------------------------------
create or replace function public.attempt_deadline(p_attempt public.attempts) returns timestamptz
language sql stable security definer set search_path = public as $$
  select least(
    p_attempt.started_at + make_interval(mins => a.duration_min),
    coalesce(a.closes_at, 'infinity'::timestamptz)
  )
  from assessments a where a.id = p_attempt.assessment_id
$$;

create or replace function public.start_attempt(p_assessment uuid) returns public.attempts
language plpgsql security definer set search_path = public as $$
declare a assessments; t attempts;
begin
  if not public.is_active_student() then raise exception 'Only active students can take assessments'; end if;
  select * into a from assessments where id = p_assessment;
  if a.id is null or not a.published or not (a.level = 'All' or a.level = public.my_level()) then
    raise exception 'Assessment not available';
  end if;
  select * into t from attempts where assessment_id = p_assessment and student_id = auth.uid();
  if t.id is not null then return t; end if;
  if a.opens_at is not null and now() < a.opens_at then raise exception 'This assessment has not opened yet'; end if;
  if a.closes_at is not null and now() > a.closes_at then raise exception 'This assessment has closed'; end if;
  insert into attempts (assessment_id, student_id) values (p_assessment, auth.uid()) returning * into t;
  return t;
end $$;

create or replace function public.save_progress(p_attempt uuid, p_answers jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare t attempts; g int;
begin
  select * into t from attempts where id = p_attempt and student_id = auth.uid();
  if t.id is null or t.status <> 'in_progress' then raise exception 'Attempt is not in progress'; end if;
  select grace_seconds into g from app_settings where id = 1;
  if now() > public.attempt_deadline(t) + make_interval(secs => g) then
    raise exception 'Time is up';
  end if;
  update attempts set answers = coalesce(p_answers, '{}'::jsonb) where id = p_attempt;
end $$;

create or replace function public.grade_attempt(p_attempt uuid) returns text
language plpgsql security definer set search_path = public as $$
declare t attempts; q record; given jsonb; pts numeric; total numeric := 0; maxs numeric := 0;
        per jsonb := '{}'::jsonb; review boolean := false; norm text;
begin
  select * into t from attempts where id = p_attempt;
  for q in
    select qu.id, qu.kind, qu.points, k.answer
    from questions qu left join question_keys k on k.question_id = qu.id
    where qu.assessment_id = t.assessment_id
  loop
    given := t.answers -> q.id::text;
    pts := 0;
    if q.kind = 'mcq' and given is not null and jsonb_typeof(given) = 'number'
       and (given)::int = (q.answer->>'index')::int then
      pts := q.points;
    elsif q.kind = 'tf' and given is not null and jsonb_typeof(given) = 'boolean'
       and (given)::boolean = (q.answer->>'value')::boolean then
      pts := q.points;
    elsif q.kind = 'short' then
      norm := lower(regexp_replace(trim(coalesce(t.answers->>q.id::text, '')), '\s+', ' ', 'g'));
      if norm <> '' and exists (
        select 1 from jsonb_array_elements_text(coalesce(q.answer->'accepted','[]'::jsonb)) x
        where lower(regexp_replace(trim(x), '\s+', ' ', 'g')) = norm
      ) then
        pts := q.points;
      elsif norm <> '' then
        review := true;  -- an examiner should check this one
      end if;
    end if;
    per := per || jsonb_build_object(q.id::text, pts);
    total := total + pts;
    maxs := maxs + q.points;
  end loop;

  insert into attempt_marks (attempt_id, score, max_score, per_question)
  values (p_attempt, total, maxs, per)
  on conflict (attempt_id) do update
    set score = excluded.score, max_score = excluded.max_score, per_question = excluded.per_question;

  return case when review then 'needs_marking' else 'submitted' end;
end $$;
revoke execute on function public.grade_attempt(uuid) from public, anon, authenticated;

create or replace function public.submit_attempt(p_attempt uuid, p_answers jsonb) returns text
language plpgsql security definer set search_path = public as $$
declare t attempts; g int; st text; is_late boolean;
begin
  select * into t from attempts where id = p_attempt and student_id = auth.uid();
  if t.id is null then raise exception 'Attempt not found'; end if;
  if t.status <> 'in_progress' then return t.status; end if;
  select grace_seconds into g from app_settings where id = 1;
  is_late := now() > public.attempt_deadline(t) + make_interval(secs => g);
  -- answers sent after the deadline are ignored; the last autosave counts
  if not is_late then
    update attempts set answers = coalesce(p_answers, '{}'::jsonb) where id = p_attempt;
  end if;
  update attempts set submitted_at = now(), late = is_late where id = p_attempt;
  st := public.grade_attempt(p_attempt);
  update attempts set status = st where id = p_attempt;
  return st;
end $$;

-- Close out attempts whose time ran out without a submit (call from the app or a cron)
create or replace function public.close_expired_attempts() returns int
language plpgsql security definer set search_path = public as $$
declare r attempts; n int := 0; g int;
begin
  select grace_seconds into g from app_settings where id = 1;
  for r in select * from attempts where status = 'in_progress' loop
    if now() > public.attempt_deadline(r) + make_interval(secs => g) then
      update attempts set submitted_at = public.attempt_deadline(r), late = false where id = r.id;
      update attempts set status = public.grade_attempt(r.id) where id = r.id;
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

-- Manual marking by an examiner: p_points = {"<question id>": points, ...}
create or replace function public.mark_attempt(p_attempt uuid, p_points jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare total numeric := 0; maxs numeric := 0; q record; per jsonb := '{}'::jsonb; v numeric;
        t attempts;
begin
  if not public.is_staff() then raise exception 'Not allowed'; end if;
  select * into t from attempts where id = p_attempt;
  if t.id is null or t.status = 'in_progress' then raise exception 'Attempt has not been submitted'; end if;
  for q in select id, points from questions where assessment_id = t.assessment_id loop
    v := greatest(0, least(q.points, coalesce((p_points->>q.id::text)::numeric, 0)));
    per := per || jsonb_build_object(q.id::text, v);
    total := total + v; maxs := maxs + q.points;
  end loop;
  insert into attempt_marks (attempt_id, score, max_score, per_question, marked_by, marked_at)
  values (p_attempt, total, maxs, per, auth.uid(), now())
  on conflict (attempt_id) do update set score = excluded.score, max_score = excluded.max_score,
    per_question = excluded.per_question, marked_by = excluded.marked_by, marked_at = excluded.marked_at;
  update attempts set status = 'marked' where id = p_attempt;
  insert into audit_log (actor, action, target, details)
  values (auth.uid(), 'attempt.marked',
    (select p.email from profiles p where p.id = t.student_id) || ' · ' ||
    (select a.title from assessments a where a.id = t.assessment_id),
    jsonb_build_object('score', total, 'max', maxs));
end $$;

-- A student's own results; scores stay hidden until released
create or replace function public.my_results()
returns table (attempt_id uuid, assessment_id uuid, title text, category text, started_at timestamptz,
               submitted_at timestamptz, status text, released boolean, score numeric, max_score numeric)
language sql stable security definer set search_path = public as $$
  select t.id, a.id, a.title, a.category, t.started_at, t.submitted_at, t.status, a.results_released,
         case when a.results_released then m.score end,
         case when a.results_released then m.max_score end
  from attempts t
  join assessments a on a.id = t.assessment_id
  left join attempt_marks m on m.attempt_id = t.id
  where t.student_id = auth.uid()
  order by coalesce(t.submitted_at, t.started_at) desc
$$;

-- Question-by-question review; answers only once results are released
create or replace function public.attempt_review(p_attempt uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare t attempts; a assessments; out jsonb;
begin
  select * into t from attempts where id = p_attempt;
  if t.id is null then raise exception 'Not found'; end if;
  select * into a from assessments where id = t.assessment_id;
  if not (public.is_staff() or (t.student_id = auth.uid() and a.results_released)) then
    raise exception 'Results have not been released';
  end if;
  select jsonb_agg(jsonb_build_object(
      'id', q.id, 'kind', q.kind, 'prompt', q.prompt, 'options', q.options, 'points', q.points,
      'given', t.answers -> q.id::text, 'key', k.answer,
      'awarded', coalesce((m.per_question ->> q.id::text)::numeric, 0)
    ) order by q.position)
  into out
  from questions q
  left join question_keys k on k.question_id = q.id
  left join attempt_marks m on m.attempt_id = t.id
  where q.assessment_id = t.assessment_id;
  return coalesce(out, '[]'::jsonb);
end $$;

revoke execute on function public.start_attempt(uuid), public.save_progress(uuid, jsonb),
  public.submit_attempt(uuid, jsonb), public.mark_attempt(uuid, jsonb), public.my_results(),
  public.attempt_review(uuid), public.close_expired_attempts() from public, anon;
grant execute on function public.start_attempt(uuid), public.save_progress(uuid, jsonb),
  public.submit_attempt(uuid, jsonb), public.mark_attempt(uuid, jsonb), public.my_results(),
  public.attempt_review(uuid), public.close_expired_attempts() to authenticated;

-- ---------------------------------------------------------------------
-- 8. Audit triggers
-- ---------------------------------------------------------------------
create or replace function public.audit_profiles() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.role is distinct from old.role then
    insert into audit_log (actor, action, target, details)
    values (auth.uid(), 'user.role_changed', new.email, jsonb_build_object('from', old.role, 'to', new.role));
  end if;
  if new.status is distinct from old.status then
    insert into audit_log (actor, action, target, details)
    values (auth.uid(), 'user.status_changed', new.email, jsonb_build_object('from', old.status, 'to', new.status));
  end if;
  if new.level is distinct from old.level then
    insert into audit_log (actor, action, target, details)
    values (auth.uid(), 'user.level_changed', new.email, jsonb_build_object('from', old.level, 'to', new.level));
  end if;
  return new;
end $$;
create trigger audit_profiles after update on public.profiles
  for each row execute function public.audit_profiles();

create or replace function public.audit_assessments() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    insert into audit_log (actor, action, target) values (auth.uid(), 'assessment.created', new.title);
  elsif tg_op = 'DELETE' then
    insert into audit_log (actor, action, target) values (auth.uid(), 'assessment.deleted', old.title);
    return old;
  else
    if new.published and not old.published then
      insert into audit_log (actor, action, target) values (auth.uid(), 'assessment.published', new.title);
    end if;
    if new.results_released and not old.results_released then
      insert into audit_log (actor, action, target) values (auth.uid(), 'results.released', new.title);
    end if;
  end if;
  return new;
end $$;
create trigger audit_assessments after insert or update or delete on public.assessments
  for each row execute function public.audit_assessments();

create or replace function public.audit_settings() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into audit_log (actor, action, target, details)
  values (auth.uid(), 'settings.updated', 'platform', to_jsonb(new) - 'id');
  return new;
end $$;
create trigger audit_settings after update on public.app_settings
  for each row execute function public.audit_settings();

-- =====================================================================
--  AFPEN roster: only students on the approved roster can register
-- =====================================================================
create table public.student_roster (
  student_id     text primary key check (student_id ~ '^[A-Za-z0-9-]{4,20}$'),
  full_name      text not null check (length(trim(full_name)) > 1),
  academic_level text not null,
  role           text not null default 'student' check (role in ('student','examiner','admin')),
  claimed_by     uuid unique references public.profiles(id) on delete set null,
  claimed_at     timestamptz,
  added_at       timestamptz not null default now()
);
alter table public.student_roster enable row level security;
-- Only administrators can read the roster; all writes go through the functions below
create policy roster_admin_read on public.student_roster for select using (public.is_admin());

alter table public.profiles
  add column student_id text unique references public.student_roster(student_id) on update cascade,
  add column phone text check (phone is null or phone ~ '^[0-9 +()-]{7,20}$');

-- Pre-check used by the sign-up form (says nothing about who owns an ID)
create or replace function public.check_student_id(p_student_id text) returns text
language plpgsql stable security definer set search_path = public as $$
declare r student_roster;
begin
  select * into r from student_roster where student_id = trim(p_student_id);
  if r.student_id is null then return 'not_found'; end if;
  if r.claimed_by is not null and exists (
       select 1 from auth.users u where u.id = r.claimed_by and u.email_confirmed_at is not null) then
    return 'taken';
  end if;
  return 'ok';
end $$;
grant execute on function public.check_student_id(text) to anon, authenticated;

-- New sign-ups must match the roster; name, level and role come from the roster
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare sid text := nullif(trim(new.raw_user_meta_data->>'student_id'), ''); r student_roster;
begin
  if not (select allow_signups from app_settings where id = 1) then
    raise exception 'Registration is currently closed';
  end if;
  if sid is null then raise exception 'A Student ID is required to register'; end if;
  select * into r from student_roster where student_id = sid for update;
  if r.student_id is null then
    raise exception 'Student not found. Please check your Student ID or contact the administrator.';
  end if;
  if r.claimed_by is not null then
    if exists (select 1 from auth.users u where u.id = r.claimed_by and u.email_confirmed_at is not null) then
      raise exception 'This Student ID is already registered. Contact the administrator if this is your ID.';
    end if;
    -- an earlier, never-confirmed sign-up loses the ID
    update profiles set student_id = null, status = 'suspended' where id = r.claimed_by;
  end if;
  insert into profiles (id, email, full_name, level, role, status, student_id, phone)
  values (new.id, new.email, r.full_name, r.academic_level, r.role, 'active', sid,
          nullif(trim(new.raw_user_meta_data->>'phone'), ''));
  update student_roster set claimed_by = new.id, claimed_at = now() where student_id = sid;
  insert into audit_log (actor, action, target, details)
  values (new.id, 'user.registered', new.email, jsonb_build_object('student_id', sid, 'role', r.role));
  return new;
end $$;

-- Name, Student ID, role, status, level and email are managed by administrators only
create or replace function public.protect_profile() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and not public.is_admin() then
    new.role       := old.role;
    new.status     := old.status;
    new.level      := old.level;
    new.email      := old.email;
    new.full_name  := old.full_name;
    new.student_id := old.student_id;
  end if;
  return new;
end $$;

-- Admin: add or edit a roster entry (keeps a registered account in step)
create or replace function public.admin_upsert_roster(p_student_id text, p_full_name text, p_level text, p_role text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  insert into student_roster (student_id, full_name, academic_level, role)
  values (trim(p_student_id), trim(p_full_name), trim(p_level), p_role)
  on conflict (student_id) do update
    set full_name = excluded.full_name, academic_level = excluded.academic_level, role = excluded.role;
  update profiles set full_name = trim(p_full_name), level = trim(p_level), role = p_role
   where student_id = trim(p_student_id);
  insert into audit_log (actor, action, target, details)
  values (auth.uid(), 'roster.saved', trim(p_student_id),
          jsonb_build_object('name', trim(p_full_name), 'level', trim(p_level), 'role', p_role));
end $$;

-- Admin: free a Student ID from the account using it (that account is suspended)
create or replace function public.admin_release_roster(p_student_id text) returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  select claimed_by into uid from student_roster where student_id = p_student_id;
  if uid = auth.uid() then raise exception 'You cannot release your own Student ID'; end if;
  update student_roster set claimed_by = null, claimed_at = null where student_id = p_student_id;
  if uid is not null then update profiles set student_id = null, status = 'suspended' where id = uid; end if;
  insert into audit_log (actor, action, target) values (auth.uid(), 'roster.released', p_student_id);
end $$;

-- Admin: remove an unregistered roster entry
create or replace function public.admin_delete_roster(p_student_id text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if exists (select 1 from student_roster where student_id = p_student_id and claimed_by is not null) then
    raise exception 'Release the Student ID before deleting it';
  end if;
  delete from student_roster where student_id = p_student_id;
  insert into audit_log (actor, action, target) values (auth.uid(), 'roster.deleted', p_student_id);
end $$;

revoke execute on function public.handle_new_user(), public.protect_profile(), public.audit_profiles(),
  public.audit_assessments(), public.audit_settings(), public.attempt_deadline(public.attempts)
  from public, anon, authenticated;
revoke execute on function public.admin_upsert_roster(text,text,text,text), public.admin_release_roster(text),
  public.admin_delete_roster(text) from public, anon;
grant execute on function public.admin_upsert_roster(text,text,text,text), public.admin_release_roster(text),
  public.admin_delete_roster(text) to authenticated;

-- =====================================================================
--  THEN load your roster (never commit real student data to a public repo):
--    insert into public.student_roster (student_id, full_name, academic_level, role)
--    values ('22012345', 'Surname Firstname', '400', 'admin'), ...;
--  Set role 'admin' or 'examiner' for executives; everyone else 'student'.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Learning roadmaps: one study plan per member per course
-- ---------------------------------------------------------------------
create table if not exists public.learning_plans (
  user_id      uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  course_id    text not null check (course_id ~ '^[a-z0-9-]{1,60}$'),
  start_date   date not null default current_date check (start_date >= date '2024-01-01'),
  study_days   smallint[] not null default '{1,3,5}'
               check (cardinality(study_days) between 1 and 7 and study_days <@ '{0,1,2,3,4,5,6}'::smallint[]),
  session_mins int  not null default 30 check (session_mins between 10 and 240),
  status       text not null default 'active' check (status in ('active','paused','completed')),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  primary key (user_id, course_id)
);
alter table public.learning_plans enable row level security;

create or replace function public.touch_learning_plan() returns trigger
language plpgsql set search_path = public as $$
begin
  new.updated_at := now();
  if tg_op = 'UPDATE' then new.user_id := old.user_id; new.course_id := old.course_id; new.created_at := old.created_at; end if;
  return new;
end $$;
revoke execute on function public.touch_learning_plan() from public, anon, authenticated;
drop trigger if exists learning_plans_touch on public.learning_plans;
create trigger learning_plans_touch before insert or update on public.learning_plans
  for each row execute function public.touch_learning_plan();

drop policy if exists plan_read on public.learning_plans;
drop policy if exists plan_insert on public.learning_plans;
drop policy if exists plan_update on public.learning_plans;
drop policy if exists plan_delete on public.learning_plans;
create policy plan_read on public.learning_plans for select
  using (user_id = auth.uid() or public.is_staff());
create policy plan_insert on public.learning_plans for insert
  with check (user_id = auth.uid() and public.my_role() is not null);
create policy plan_update on public.learning_plans for update
  using (user_id = auth.uid() and public.my_role() is not null)
  with check (user_id = auth.uid());
create policy plan_delete on public.learning_plans for delete
  using (user_id = auth.uid());
grant select, insert, update, delete on public.learning_plans to authenticated;

-- ---------------------------------------------------------------------
-- Trivia improvements: topics/difficulty, explanations, option shuffling,
-- automatic answer review after closing
-- ---------------------------------------------------------------------
alter table public.questions
  add column if not exists topic text not null default '' check (char_length(topic) <= 40),
  add column if not exists difficulty text not null default 'medium' check (difficulty in ('easy','medium','hard'));
-- explanations live with the answer key so students can't read them before results are visible
alter table public.question_keys
  add column if not exists explanation text not null default '' check (char_length(explanation) <= 1000);
-- existing assessments keep manual release; new ones default to automatic review after closing
alter table public.assessments
  add column if not exists shuffle_options boolean not null default true,
  add column if not exists auto_release boolean not null default false;
alter table public.assessments alter column auto_release set default true;
alter table public.assessments alter column shuffle_questions set default true;
create index if not exists questions_topic_idx on public.questions (topic);

create or replace function public.results_visible(a public.assessments, t public.attempts) returns boolean
language sql stable set search_path = public as $$
  select coalesce(a.results_released, false)
      or (coalesce(a.auto_release, false) and a.closes_at is not null and a.closes_at <= now()
          and t.status in ('submitted','marked'))
$$;
revoke execute on function public.results_visible(public.assessments, public.attempts) from public, anon;

create or replace function public.my_results()
returns table (attempt_id uuid, assessment_id uuid, title text, category text, started_at timestamptz,
               submitted_at timestamptz, status text, released boolean, score numeric, max_score numeric)
language sql stable security definer set search_path = public as $$
  select t.id, a.id, a.title, a.category, t.started_at, t.submitted_at, t.status, public.results_visible(a, t),
         case when public.results_visible(a, t) then m.score end,
         case when public.results_visible(a, t) then m.max_score end
  from attempts t
  join assessments a on a.id = t.assessment_id
  left join attempt_marks m on m.attempt_id = t.id
  where t.student_id = auth.uid()
  order by coalesce(t.submitted_at, t.started_at) desc
$$;

create or replace function public.attempt_review(p_attempt uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare t attempts; a assessments; out jsonb;
begin
  select * into t from attempts where id = p_attempt;
  if t.id is null then raise exception 'Not found'; end if;
  select * into a from assessments where id = t.assessment_id;
  if not (public.is_staff() or (t.student_id = auth.uid() and public.results_visible(a, t))) then
    raise exception 'Results have not been released';
  end if;
  select jsonb_agg(jsonb_build_object(
      'id', q.id, 'kind', q.kind, 'prompt', q.prompt, 'options', q.options, 'points', q.points,
      'given', t.answers -> q.id::text, 'key', k.answer, 'explanation', coalesce(k.explanation, ''),
      'awarded', coalesce((m.per_question ->> q.id::text)::numeric, 0)
    ) order by q.position)
  into out
  from questions q
  left join question_keys k on k.question_id = q.id
  left join attempt_marks m on m.attempt_id = t.id
  where q.assessment_id = t.assessment_id;
  return coalesce(out, '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------
-- Quiz integrity: leaving the quiz page is recorded; the 3rd time disqualifies (score 0)
-- ---------------------------------------------------------------------
alter table public.attempts
  add column if not exists violations int not null default 0,
  add column if not exists violation_log jsonb not null default '[]'::jsonb,
  add column if not exists disqualified boolean not null default false;
alter table public.attempts drop constraint if exists attempts_status_check;
alter table public.attempts add constraint attempts_status_check
  check (status in ('in_progress','submitted','needs_marking','marked','disqualified'));
alter table public.app_settings
  add column if not exists max_violations int not null default 3 check (max_violations between 1 and 10);

create or replace function public.record_violation(p_attempt uuid, p_kind text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t attempts; lim int; last_at timestamptz; n int;
begin
  if p_kind not in ('left','printscreen') then raise exception 'Unknown event'; end if;
  select * into t from attempts where id = p_attempt and student_id = auth.uid() for update;
  if t.id is null then raise exception 'Attempt not found'; end if;
  select coalesce(max_violations, 3) into lim from app_settings where id = 1;
  if t.status <> 'in_progress' then
    return jsonb_build_object('violations', t.violations, 'limit', lim, 'disqualified', t.disqualified, 'status', t.status);
  end if;
  -- one away episode can fire several browser events; count them once
  select max((e->>'at')::timestamptz) into last_at from jsonb_array_elements(t.violation_log) e;
  if last_at is not null and now() - last_at < interval '3 seconds' then
    return jsonb_build_object('violations', t.violations, 'limit', lim, 'disqualified', false, 'status', t.status);
  end if;
  n := t.violations + 1;
  update attempts set violations = n,
    violation_log = violation_log || jsonb_build_array(jsonb_build_object('kind', p_kind, 'at', now()))
  where id = p_attempt;
  if n >= lim then
    update attempts set disqualified = true, submitted_at = now(), status = 'disqualified' where id = p_attempt;
    perform public.grade_attempt(p_attempt);  -- the marks trigger turns this into 0
    insert into audit_log (actor, action, target, details)
    values (auth.uid(), 'attempt.disqualified',
      (select p.email from profiles p where p.id = t.student_id) || ' · ' || (select a.title from assessments a where a.id = t.assessment_id),
      jsonb_build_object('violations', n));
    return jsonb_build_object('violations', n, 'limit', lim, 'disqualified', true, 'status', 'disqualified');
  end if;
  return jsonb_build_object('violations', n, 'limit', lim, 'disqualified', false, 'status', 'in_progress');
end $$;
revoke execute on function public.record_violation(uuid, text) from public, anon;
grant execute on function public.record_violation(uuid, text) to authenticated;

-- an examiner's manual marks can't lift a disqualification
create or replace function public.guard_disqualified() returns trigger
language plpgsql set search_path = public as $$
begin
  if old.disqualified then
    new.disqualified := true; new.status := 'disqualified'; new.violations := old.violations; new.violation_log := old.violation_log;
  end if;
  return new;
end $$;
revoke execute on function public.guard_disqualified() from public, anon, authenticated;
drop trigger if exists attempts_guard_disqualified on public.attempts;
create trigger attempts_guard_disqualified before update on public.attempts
  for each row execute function public.guard_disqualified();

create or replace function public.guard_disqualified_marks() returns trigger
language plpgsql set search_path = public as $$
begin
  if exists (select 1 from attempts where id = new.attempt_id and disqualified) then
    new.score := 0;
    new.per_question := coalesce((select jsonb_object_agg(k, 0) from jsonb_object_keys(new.per_question) k), '{}'::jsonb);
  end if;
  return new;
end $$;
revoke execute on function public.guard_disqualified_marks() from public, anon, authenticated;
drop trigger if exists marks_guard_disqualified on public.attempt_marks;
create trigger marks_guard_disqualified before insert or update on public.attempt_marks
  for each row execute function public.guard_disqualified_marks();

-- disqualified results become visible like any other once the trivia closes
create or replace function public.results_visible(a public.assessments, t public.attempts) returns boolean
language sql stable set search_path = public as $$
  select coalesce(a.results_released, false)
      or (coalesce(a.auto_release, false) and a.closes_at is not null and a.closes_at <= now()
          and t.status in ('submitted','marked','disqualified'))
$$;

-- ---------------------------------------------------------------------
-- Anti-cheating settings per trivia: on/off switch and the leave limit
-- ---------------------------------------------------------------------
alter table public.assessments
  add column if not exists integrity_checks boolean not null default true,
  add column if not exists max_violations int not null default 3 check (max_violations between 1 and 10);

create or replace function public.record_violation(p_attempt uuid, p_kind text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t attempts; a assessments; lim int; last_at timestamptz; n int;
begin
  if p_kind not in ('left','printscreen') then raise exception 'Unknown event'; end if;
  select * into t from attempts where id = p_attempt and student_id = auth.uid() for update;
  if t.id is null then raise exception 'Attempt not found'; end if;
  select * into a from assessments where id = t.assessment_id;
  lim := coalesce(a.max_violations, 3);
  if t.status <> 'in_progress' or not coalesce(a.integrity_checks, true) then
    return jsonb_build_object('violations', t.violations, 'limit', lim, 'disqualified', t.disqualified, 'status', t.status);
  end if;
  -- one away episode can fire several browser events; count them once
  select max((e->>'at')::timestamptz) into last_at from jsonb_array_elements(t.violation_log) e;
  if last_at is not null and now() - last_at < interval '3 seconds' then
    return jsonb_build_object('violations', t.violations, 'limit', lim, 'disqualified', false, 'status', t.status);
  end if;
  n := t.violations + 1;
  update attempts set violations = n,
    violation_log = violation_log || jsonb_build_array(jsonb_build_object('kind', p_kind, 'at', now()))
  where id = p_attempt;
  if n >= lim then
    update attempts set disqualified = true, submitted_at = now(), status = 'disqualified' where id = p_attempt;
    perform public.grade_attempt(p_attempt);  -- the marks trigger turns this into 0
    insert into audit_log (actor, action, target, details)
    values (auth.uid(), 'attempt.disqualified',
      (select p.email from profiles p where p.id = t.student_id) || ' · ' || a.title,
      jsonb_build_object('violations', n));
    return jsonb_build_object('violations', n, 'limit', lim, 'disqualified', true, 'status', 'disqualified');
  end if;
  return jsonb_build_object('violations', n, 'limit', lim, 'disqualified', false, 'status', 'in_progress');
end $$;
revoke execute on function public.record_violation(uuid, text) from public, anon;
grant execute on function public.record_violation(uuid, text) to authenticated;
