-- Team Based Learning sessions: database setup for Supabase.
--
-- 1. Change the passphrase on the LAST line of this file (12 characters or more).
-- 2. Paste the whole file into Supabase > SQL Editor and press Run.
--
-- It is safe to run again: activities and sessions are kept, and the passphrase
-- becomes whatever the last line says.
--
-- Tables live in a private schema ("tbl") that the web API cannot read. The pages
-- only call the five public.tbl_* functions, which decide what each person may see.
-- In particular, correct answers never reach a phone before they should.

create schema if not exists tbl;
revoke all on schema tbl from public;

create table if not exists tbl.settings (
  id int primary key default 1 check (id = 1),
  salt text not null,
  pass_hash bytea not null
);
create table if not exists tbl.activities (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  content jsonb not null,
  updated_at timestamptz not null default now()
);
create table if not exists tbl.sessions (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  title text not null,
  content jsonb not null,           -- a copy, so later edits never change a live session
  steps jsonb not null,
  step int not null default 0,
  ends_at timestamptz,
  teams int not null default 0,     -- 0 until teams are formed
  created_at timestamptz not null default now()
);
alter table tbl.sessions add column if not exists tables int not null default 0;  -- above 0 when teams sit at numbered tables
create table if not exists tbl.participants (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references tbl.sessions on delete cascade,
  token uuid not null unique default gen_random_uuid(),
  name text not null,
  background jsonb not null default '[]',
  team int,
  quiz_done boolean not null default false,
  joined_at timestamptz not null default clock_timestamp()
);
create index if not exists participants_session on tbl.participants (session_id, team);
create table if not exists tbl.speakers (       -- the one device that answers for a team
  session_id uuid not null references tbl.sessions on delete cascade,
  team int not null,
  participant_id uuid references tbl.participants on delete set null,
  primary key (session_id, team)
);
create table if not exists tbl.answers (        -- individual quiz
  participant_id uuid not null references tbl.participants on delete cascade,
  q int not null,
  choice int not null,
  primary key (participant_id, q)
);
create table if not exists tbl.attempts (       -- team quiz, one row per scratch
  session_id uuid not null references tbl.sessions on delete cascade,
  team int not null,
  q int not null,
  n int not null,
  choice int not null,
  correct boolean not null,
  primary key (session_id, team, q, n),
  unique (session_id, team, q, choice)
);
create table if not exists tbl.appeals (
  session_id uuid not null references tbl.sessions on delete cascade,
  team int not null,
  q int not null,
  argument text not null,
  evidence text not null,
  status text not null default 'pending' check (status in ('pending','accepted','declined')),
  primary key (session_id, team, q)
);
alter table tbl.appeals add column if not exists choice int;  -- the answer the team wants accepted
create table if not exists tbl.votes (          -- application tasks
  session_id uuid not null references tbl.sessions on delete cascade,
  team int not null,
  task int not null,
  choice int not null,
  reason text not null default '',
  primary key (session_id, team, task)
);
create table if not exists tbl.peer (
  from_id uuid not null references tbl.participants on delete cascade,
  to_id uuid not null references tbl.participants on delete cascade,
  appreciate text not null,
  request text not null,
  primary key (from_id, to_id)
);

create table if not exists tbl.ready (         -- who is ready to move on from a step: a person's id, or 't' and a team number
  session_id uuid not null references tbl.sessions on delete cascade,
  step int not null,
  who text not null,
  primary key (session_id, step, who)
);
do $$ declare t text; begin
  foreach t in array array['settings','activities','sessions','participants','speakers','answers','attempts','appeals','votes','peer','ready'] loop
    execute format('alter table tbl.%I enable row level security', t);
  end loop;
end $$;

-- Helpers ---------------------------------------------------------------------

create or replace function tbl.set_passphrase(p text) returns text
language plpgsql security definer set search_path = '' as $$
declare s text := gen_random_uuid()::text;
begin
  if p = 'CHANGE THIS PASSPHRASE' or length(p) < 12 then
    raise exception 'Choose your own passphrase, 12 characters or more, on the last line of setup.sql.';
  end if;
  insert into tbl.settings values (1, s, sha256(convert_to(s || p, 'UTF8')))
  on conflict (id) do update set salt = excluded.salt, pass_hash = excluded.pass_hash;
  return 'Ready';
end $$;

create or replace function tbl.build_steps(c jsonb) returns jsonb
language plpgsql set search_path = '' as $$
declare s jsonb := '[{"k":"lobby"}]'; i int; k text; skip jsonb := coalesce(c->'skip', '[]');
begin
  foreach k in array array['quiz','team','appeals','clarify'] loop
    continue when skip ? k;
    s := s || jsonb_build_array(jsonb_build_object('k', k), jsonb_build_object('k', 'card', 'of', k));
  end loop;
  if jsonb_array_length(coalesce(c->'match', '[]')) > 0 and not skip ? 'match' then s := s || '[{"k":"match"}]'; end if;
  for i in 0 .. jsonb_array_length(coalesce(c->'tasks', '[]')) - 1 loop
    s := s || jsonb_build_array(jsonb_build_object('k', 'task', 'i', i), jsonb_build_object('k', 'reveal', 'i', i));
  end loop;
  if jsonb_array_length(coalesce(c->'tasks', '[]')) > 0 then s := s || '[{"k":"card","of":"task"}]'; end if;
  if not skip ? 'peer' then s := s || '[{"k":"peer"},{"k":"card","of":"peer"}]'; end if;
  s := s || '[{"k":"debrief"},{"k":"card","of":"debrief"}]';
  if not skip ? 'plan' then s := s || '[{"k":"plan"}]'; end if;
  -- Without the "What just happened?" cards this is an ordinary session for students.
  return (select jsonb_agg(x order by o) from jsonb_array_elements(s || '[{"k":"end"}]') with ordinality e(x, o)
          where not (skip ? 'cards' and x->>'k' = 'card'));
end $$;

create or replace function tbl.form_teams(sid uuid, n int) returns void
language plpgsql set search_path = '' as $$
begin
  -- Line people up by their background answers, then deal them out like cards,
  -- so each team gets a spread of experience.
  with dealt as (
    select id, ((row_number() over (order by background, random()) - 1) % n)::int + 1 as t
    from tbl.participants where session_id = sid)
  update tbl.participants p set team = d.t from dealt d where p.id = d.id;
  update tbl.sessions set teams = n, tables = 0 where id = sid;
  delete from tbl.speakers where session_id = sid;
  insert into tbl.speakers select sid, g, null from generate_series(1, n) g;
end $$;

-- The comments people may pick from in peer feedback.
create or replace function tbl.peer_choices(c jsonb) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'appreciate', case when jsonb_array_length(coalesce(c->'peer'->'appreciate', '[]')) > 0 then c->'peer'->'appreciate' else
      '["You made sure everyone was heard","You explained your thinking clearly","You brought evidence to the discussion","You asked a question that moved us on","You were willing to change your mind","You kept us focused"]' end,
    'request', case when jsonb_array_length(coalesce(c->'peer'->'request', '[]')) > 0 then c->'peer'->'request' else
      '["Share your view earlier","Give quieter people more space","Explain the reasons for your answer","Speak up when you disagree","Help us check the evidence before we decide","Keep doing what you are doing"]' end)
$$;

-- Passes the answering role to the next person in the team, in the order they joined.
create or replace function tbl.rotate(sid uuid, t int) returns void
language sql set search_path = '' as $$
  update tbl.speakers v set participant_id = (
    select p.id from tbl.participants p left join tbl.participants cur on cur.id = v.participant_id
    where p.session_id = sid and p.team = t
    order by cur.id is not null and (p.joined_at, p.id) <= (cur.joined_at, cur.id), p.joined_at, p.id limit 1)
  where v.session_id = sid and v.team = t
$$;

-- "Right" counts first choices only, so a team can be compared fairly with an individual.
create or replace function tbl.results(s tbl.sessions) returns jsonb
language sql stable set search_path = '' as $$
  with ind as (
    select p.id, p.team, count(*) filter (where a.choice = (s.content->'questions'->a.q->>'correct')::int) as ok
    from tbl.participants p join tbl.answers a on a.participant_id = p.id
    where p.session_id = s.id group by p.id, p.team),
  tm as (
    select g as team,
      (select count(*) from tbl.attempts x where x.session_id = s.id and x.team = g and x.n = 1 and x.correct) as ok,
      (select coalesce(sum(case when ap.q is not null then 4 when x.n is null then 0 else (array[4,2,1])[x.n] end), 0)
         from generate_series(0, jsonb_array_length(s.content->'questions') - 1) qs(qn)
         left join tbl.attempts x on x.session_id = s.id and x.team = g and x.q = qs.qn and x.correct
         left join tbl.appeals ap on ap.session_id = s.id and ap.team = g and ap.q = qs.qn and ap.status = 'accepted') as points
    from generate_series(1, s.teams) g where exists (select 1 from tbl.participants p where p.session_id = s.id and p.team = g))
  select coalesce(jsonb_agg(jsonb_build_object('team', tm.team, 'right', tm.ok, 'points', tm.points,
      'scores', (select coalesce(jsonb_agg(ok order by ok), '[]') from ind where ind.team = tm.team),
      'average', (select round(avg(ok), 1) from ind where ind.team = tm.team),
      'best', (select max(ok) from ind where ind.team = tm.team)) order by tm.team), '[]')
  from tm
$$;

-- How hard each question was: individual and first-choice team results.
create or replace function tbl.trouble(s tbl.sessions) returns jsonb
language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('q', g.q,
      'people', (select count(*) from tbl.answers a join tbl.participants p on p.id = a.participant_id where p.session_id = s.id and a.q = g.q),
      'peopleRight', (select count(*) from tbl.answers a join tbl.participants p on p.id = a.participant_id where p.session_id = s.id and a.q = g.q and a.choice = (s.content->'questions'->g.q->>'correct')::int),
      'teams', (select count(distinct team) from tbl.attempts x where x.session_id = s.id and x.q = g.q),
      'teamsRight', (select count(*) from tbl.attempts x where x.session_id = s.id and x.q = g.q and x.n = 1 and x.correct)
    ) order by g.q), '[]')
  from generate_series(0, jsonb_array_length(s.content->'questions') - 1) g(q)
$$;

-- The part of the state that anyone in the room may see at this step.
create or replace function tbl.room(s tbl.sessions) returns jsonb
language plpgsql stable set search_path = '' as $$
declare
  st jsonb := s.steps->s.step; k text := s.steps->s.step->>'k'; c jsonb := s.content; r jsonb; ids int[];
begin
  -- Teams with somebody in them: an empty table is not a team.
  select coalesce(array_agg(distinct team order by team), '{}') into ids from tbl.participants where session_id = s.id and team is not null;
  r := jsonb_build_object('v', 4, 'training', not (coalesce(c->'skip', '[]') ? 'cards'),
    'readyTeams', (select coalesce(jsonb_agg(g order by g), '[]') from unnest(ids) g where exists (select 1 from tbl.ready y where y.session_id = s.id and y.step = s.step and y.who = 't' || g)),
    'readyPeople', (select count(*) from tbl.participants p join tbl.ready y on y.session_id = p.session_id and y.step = s.step and y.who = p.id::text where p.session_id = s.id),
    'title', s.title, 'code', s.code, 'step', s.step, 'k', k, 'of', st->>'of', 'i', (st->>'i')::int,
    'steps', jsonb_array_length(s.steps), 'tasks', jsonb_array_length(c->'tasks'), 'endsAt', s.ends_at, 'teams', s.teams, 'tables', s.tables, 'teamIds', to_jsonb(ids),
    'people', (select count(*) from tbl.participants where session_id = s.id));
  if k in ('appeals', 'clarify') then
    r := r || jsonb_build_object('accepted', (select coalesce(jsonb_agg(jsonb_build_object('team', team, 'q', q, 'choice', choice) order by q, team), '[]') from tbl.appeals where session_id = s.id and status = 'accepted'),
      'appealsWaiting', (select count(*) from tbl.appeals where session_id = s.id and status = 'pending'));
  end if;
  if k = 'lobby' then
    r := r || jsonb_build_object('names', (select coalesce(jsonb_agg(jsonb_build_object('name', name, 'team', team) order by team, joined_at), '[]') from tbl.participants where session_id = s.id));
  elsif k = 'card' then
    r := r || jsonb_build_object('card', c->'cards'->(st->>'of'));
  elsif k in ('quiz', 'team') then
    r := r || jsonb_build_object('questions', (select jsonb_agg(q - 'correct' - 'explain' order by o) from jsonb_array_elements(c->'questions') with ordinality e(q, o)));
    if k = 'quiz' then
      r := r || jsonb_build_object('done', (select count(*) from tbl.participants where session_id = s.id and quiz_done));
    else
      r := r || jsonb_build_object('progress', (select coalesce(jsonb_agg((select count(*) from tbl.attempts x where x.session_id = s.id and x.team = g and x.correct) order by g), '[]') from unnest(ids) g));
    end if;
  elsif k = 'appeals' then
    r := r || jsonb_build_object('questions', c->'questions', 'source', c->'source', 'appealCount', (select count(*) from tbl.appeals where session_id = s.id));
  elsif k = 'clarify' then
    r := r || jsonb_build_object('questions', c->'questions', 'trouble', tbl.trouble(s));
  elsif k = 'match' then
    r := r || jsonb_build_object('match', c->'match');
  elsif k in ('task', 'reveal') then
    r := r || jsonb_build_object('task', c->'tasks'->(st->>'i')::int,
      'voted', (select count(*) from tbl.votes where session_id = s.id and task = (st->>'i')::int));
    if k = 'reveal' then
      r := r || jsonb_build_object('votes', (select coalesce(jsonb_agg(jsonb_build_object('team', team, 'choice', choice, 'reason', reason) order by team), '[]')
        from tbl.votes where session_id = s.id and task = (st->>'i')::int));
    end if;
  elsif k = 'peer' then
    r := r || jsonb_build_object('choices', tbl.peer_choices(c));
  elsif k in ('debrief', 'end') then
    r := r || jsonb_build_object('results', tbl.results(s), 'max', jsonb_array_length(c->'questions'));
  end if;
  return r;
end $$;

create or replace function tbl.find_session(p_code text) returns tbl.sessions
language plpgsql stable set search_path = '' as $$
declare s tbl.sessions;
begin
  select * into s from tbl.sessions where code = upper(trim(p_code));
  if s.id is null then raise exception 'No session has that code. Check it against the room screen.'; end if;
  return s;
end $$;

-- What the pages call -----------------------------------------------------------

-- Room screen, and the join page before someone has joined.
create or replace function public.tbl_room(p_code text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s tbl.sessions := tbl.find_session(p_code);
begin
  return tbl.room(s) || jsonb_build_object('background', coalesce(s.content->'background', '[]'), 'now', clock_timestamp());
end $$;

create or replace function public.tbl_join(p_code text, p_name text, p_background jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s tbl.sessions; nm text := left(trim(p_name), 40); p tbl.participants; t int;
begin
  s := tbl.find_session(p_code);
  perform 1 from tbl.sessions where id = s.id for update;   -- one at a time, so teams stay even
  select * into s from tbl.sessions where id = s.id;
  if coalesce(nm, '') = '' then raise exception 'Enter your name first.'; end if;
  if (select count(*) from tbl.participants where session_id = s.id) >= 200 then raise exception 'This session is full.'; end if;
  if length(p_background::text) > 200 then raise exception 'Those answers are too long.'; end if;
  if s.teams > 0 and s.tables = 0 then      -- latecomers go to the smallest team; at tables they choose their own
    select g into t from generate_series(1, s.teams) g
    order by (select count(*) from tbl.participants x where x.session_id = s.id and x.team = g), g limit 1;
  end if;
  insert into tbl.participants (session_id, name, background, team) values (s.id, nm, coalesce(p_background, '[]'), t) returning * into p;
  return jsonb_build_object('token', p.token);
end $$;

create or replace function public.tbl_me(p_token uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s tbl.sessions; p tbl.participants; r jsonb; k text;
begin
  select * into p from tbl.participants where token = p_token;
  if p.id is null then raise exception 'You are no longer in this session. Join again with the code.'; end if;
  select * into s from tbl.sessions where id = p.session_id;
  r := tbl.room(s) - 'names';
  k := r->>'k';
  r := r || jsonb_build_object('now', clock_timestamp(), 'name', p.name, 'team', p.team, 'quizDone', p.quiz_done,
    'ready', exists (select 1 from tbl.ready y where y.session_id = s.id and y.step = s.step and y.who in (p.id::text, 't' || p.team)),
    'mates', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name) order by x.joined_at), '[]')
              from tbl.participants x where x.session_id = s.id and x.team = p.team and x.id <> p.id),
    'speaker', (select jsonb_build_object('id', x.id, 'name', x.name, 'me', x.id = p.id) from tbl.speakers v join tbl.participants x on x.id = v.participant_id where v.session_id = s.id and v.team = p.team));
  if k in ('quiz', 'clarify') then
    r := r || jsonb_build_object('answers', (select coalesce(jsonb_object_agg(q, choice), '{}') from tbl.answers where participant_id = p.id));
  end if;
  if k in ('team', 'appeals', 'clarify') then
    r := r || jsonb_build_object('attempts', (select coalesce(jsonb_agg(jsonb_build_object('q', q, 'choice', choice, 'correct', correct) order by q, n), '[]')
      from tbl.attempts where session_id = s.id and team = p.team));
  end if;
  if k in ('appeals', 'clarify') then
    r := r || jsonb_build_object('appeals', (select coalesce(jsonb_agg(jsonb_build_object('q', q, 'choice', choice, 'argument', argument, 'evidence', evidence, 'status', status) order by q), '[]')
      from tbl.appeals where session_id = s.id and team = p.team));
  end if;
  if k = 'task' then
    r := r || jsonb_build_object('vote', (select jsonb_build_object('choice', choice, 'reason', reason) from tbl.votes where session_id = s.id and team = p.team and task = (r->>'i')::int));
  end if;
  if k = 'peer' then
    r := r || jsonb_build_object('sent', (select coalesce(jsonb_object_agg(to_id, jsonb_build_object('appreciate', appreciate, 'request', request)), '{}') from tbl.peer where from_id = p.id));
  end if;
  -- Feedback arrives once the peer step has closed, without the sender's name.
  if k in ('debrief', 'plan', 'end') then
    r := r || jsonb_build_object('received', (select coalesce(jsonb_agg(jsonb_build_object('appreciate', appreciate, 'request', request) order by md5(from_id::text)), '[]') from tbl.peer where to_id = p.id));
  end if;
  if k = 'debrief' then
    r := r || jsonb_build_object('myRight', (select count(*) from tbl.answers a where a.participant_id = p.id and a.choice = (s.content->'questions'->a.q->>'correct')::int));
  end if;
  return r;
end $$;

create or replace function public.tbl_act(p_token uuid, p_action text, p_args jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  s tbl.sessions; p tbl.participants; k text; qn int; ch int; opts int; cnt int; ok boolean; tk int;
  t1 text; t2 text; other tbl.participants; ch_all jsonb;
begin
  select * into p from tbl.participants where token = p_token;
  if p.id is null then raise exception 'You are no longer in this session. Join again with the code.'; end if;
  -- Shared lock: a phase cannot close halfway through saving an answer.
  select * into s from tbl.sessions where id = p.session_id for share;
  k := s.steps->s.step->>'k';
  qn := (p_args->>'q')::int; ch := (p_args->>'choice')::int;

  if p_action = 'answer' then
    if k <> 'quiz' then raise exception 'The individual quiz has closed.'; end if;
    if p.quiz_done or exists (select 1 from tbl.attempts where session_id = s.id) then raise exception 'Your answers are already in.'; end if;
    opts := jsonb_array_length(s.content->'questions'->qn->'options');
    if opts is null or qn < 0 or ch is null or ch < 0 or ch >= opts then raise exception 'That answer is not on the list.'; end if;
    insert into tbl.answers values (p.id, qn, ch) on conflict (participant_id, q) do update set choice = excluded.choice;

  elsif p_action = 'quiz_done' then
    if k <> 'quiz' then raise exception 'The individual quiz has closed.'; end if;
    update tbl.participants set quiz_done = true where id = p.id;

  elsif p_action = 'speak' then
    if p.team is null then raise exception 'Teams have not been formed yet.'; end if;
    update tbl.speakers set participant_id = p.id where session_id = s.id and team = p.team;

  elsif p_action = 'quiz_reopen' then
    if k <> 'quiz' or exists (select 1 from tbl.attempts where session_id = s.id) then raise exception 'The individual quiz has closed.'; end if;
    update tbl.participants set quiz_done = false where id = p.id;

  elsif p_action = 'ready' then
    if k in ('team', 'appeals', 'task') then
      if not exists (select 1 from tbl.speakers where session_id = s.id and team = p.team and participant_id = p.id) then raise exception 'Another device is answering for your team now.'; end if;
      if k = 'team' and (select count(*) from tbl.attempts where session_id = s.id and team = p.team and correct) < jsonb_array_length(s.content->'questions') then raise exception 'Find the right answer to every question first.'; end if;
      if k = 'task' and not exists (select 1 from tbl.votes where session_id = s.id and team = p.team and task = (s.steps->s.step->>'i')::int) then raise exception 'Choose one option first.'; end if;
      t1 := 't' || p.team;
    elsif k in ('match', 'peer', 'plan') then t1 := p.id::text;
    else raise exception 'There is nothing to finish in this step.'; end if;
    if (p_args->>'on')::boolean then insert into tbl.ready values (s.id, s.step, t1) on conflict do nothing;
    else delete from tbl.ready where session_id = s.id and step = s.step and who = t1; end if;

  elsif p_action = 'table' then
    if s.tables = 0 then raise exception 'Teams are not being set by table.'; end if;
    if p.team is not null and k <> 'lobby' then raise exception 'You already have a table. Ask the facilitator to move you.'; end if;
    tk := (p_args->>'table')::int;
    if tk is null or tk < 1 or tk > s.tables then raise exception 'There is no such table.'; end if;
    update tbl.speakers set participant_id = null where session_id = s.id and participant_id = p.id;
    update tbl.participants set team = tk where id = p.id;

  elsif p_action = 'hand_over' then
    select * into other from tbl.participants where id = (p_args->>'to')::uuid and session_id = s.id and team = p.team;
    if other.id is null then raise exception 'That person is not in your team.'; end if;
    update tbl.speakers set participant_id = other.id where session_id = s.id and team = p.team and participant_id = p.id;
    if not found then raise exception 'Another device is answering for your team now.'; end if;

  elsif p_action in ('scratch', 'appeal', 'vote') then
    perform 1 from tbl.speakers where session_id = s.id and team = p.team and participant_id = p.id for update;
    if not found then raise exception 'Another device is answering for your team now.'; end if;
    if p_action = 'scratch' then
      if k <> 'team' then raise exception 'The team quiz has closed.'; end if;
      opts := jsonb_array_length(s.content->'questions'->qn->'options');
      if opts is null or qn < 0 or ch is null or ch < 0 or ch >= opts then raise exception 'That answer is not on the list.'; end if;
      select count(*), coalesce(bool_or(a.correct), false) into cnt, ok from tbl.attempts a where a.session_id = s.id and a.team = p.team and a.q = qn;
      if ok then raise exception 'Your team has already found the answer.'; end if;
      insert into tbl.attempts values (s.id, p.team, qn, cnt + 1, ch, ch = (s.content->'questions'->qn->>'correct')::int)
      on conflict do nothing;
    elsif p_action = 'appeal' then
      if k <> 'appeals' then raise exception 'Appeals have closed.'; end if;
      if qn is null or qn < 0 or qn >= jsonb_array_length(s.content->'questions') then raise exception 'Choose a question to appeal.'; end if;
      if ch is null or ch < 0 or ch >= jsonb_array_length(s.content->'questions'->qn->'options') then raise exception 'Choose the answer you want accepted.'; end if;
      if ch = (s.content->'questions'->qn->>'correct')::int then raise exception 'That answer is already marked as right. Choose a different one.'; end if;
      t1 := left(trim(p_args->>'argument'), 1000); t2 := left(trim(p_args->>'evidence'), 1000);
      if coalesce(t1, '') = '' or coalesce(t2, '') = '' then raise exception 'An appeal needs both an argument and evidence.'; end if;
      insert into tbl.appeals (session_id, team, q, choice, argument, evidence) values (s.id, p.team, qn, ch, t1, t2)
      on conflict (session_id, team, q) do update set choice = excluded.choice, argument = excluded.argument, evidence = excluded.evidence where tbl.appeals.status = 'pending';
      if not found then raise exception 'That appeal has already been decided.'; end if;
    else
      if k <> 'task' then raise exception 'Choices are locked for this task.'; end if;
      tk := (s.steps->s.step->>'i')::int;
      opts := jsonb_array_length(s.content->'tasks'->tk->'options');
      if ch is null or ch < 0 or ch >= opts then raise exception 'Choose one option first.'; end if;
      insert into tbl.votes values (s.id, p.team, tk, ch, left(trim(coalesce(p_args->>'reason', '')), 300))
      on conflict (session_id, team, task) do update set choice = excluded.choice, reason = excluded.reason;
    end if;

  elsif p_action = 'peer' then
    if k <> 'peer' then raise exception 'Peer feedback has closed.'; end if;
    select * into other from tbl.participants where id = (p_args->>'to')::uuid and session_id = s.id and team = p.team and id <> p.id;
    if other.id is null then raise exception 'That person is not in your team.'; end if;
    -- Only positions in the list are accepted, never text, so nobody can write their own.
    ch_all := tbl.peer_choices(s.content);
    if jsonb_typeof(p_args->'appreciate') is distinct from 'array' or jsonb_typeof(p_args->'request') is distinct from 'array' then raise exception 'Reload this page, then choose your comments.'; end if;
    select string_agg(x.v, E'\n' order by x.o) into t1 from jsonb_array_elements_text(ch_all->'appreciate') with ordinality x(v, o) where p_args->'appreciate' @> to_jsonb((x.o - 1)::int);
    select string_agg(x.v, E'\n' order by x.o) into t2 from jsonb_array_elements_text(ch_all->'request') with ordinality x(v, o) where p_args->'request' @> to_jsonb((x.o - 1)::int);
    if t1 is null or t2 is null then raise exception 'Choose at least one thing you appreciated and one request.'; end if;
    if jsonb_array_length(p_args->'appreciate') > 3 or jsonb_array_length(p_args->'request') > 3 then raise exception 'Choose up to three of each.'; end if;
    insert into tbl.peer values (p.id, other.id, t1, t2) on conflict (from_id, to_id) do update set appreciate = excluded.appreciate, request = excluded.request;
  else
    raise exception 'Unknown action.';
  end if;
  return '{"ok":true}';
end $$;

-- Everything the facilitator does. The passphrase is checked on every call.
create or replace function public.tbl_host(p_pass text, p_action text, p_args jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  s tbl.sessions; c jsonb; n int; cd text; i int; new_id uuid; mins numeric; k text;
  sid uuid := (p_args->>'session')::uuid;
begin
  if not exists (select 1 from tbl.settings x where x.pass_hash = sha256(convert_to(x.salt || p_pass, 'UTF8'))) then
    raise exception 'That passphrase is not right.';
  end if;

  if p_action = 'list' then
    return jsonb_build_object(
      'activities', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'questions', jsonb_array_length(a.content->'questions'), 'tasks', jsonb_array_length(a.content->'tasks'), 'updated', a.updated_at, 'students', coalesce(a.content->'skip', '[]') ? 'cards') order by a.updated_at desc), '[]') from tbl.activities a),
      'sessions', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'code', x.code, 'title', x.title, 'created', x.created_at, 'people', (select count(*) from tbl.participants p where p.session_id = x.id), 'ended', x.step = jsonb_array_length(x.steps) - 1) order by x.created_at desc), '[]') from tbl.sessions x));

  elsif p_action = 'load' then
    return (select a.content || jsonb_build_object('id', a.id, 'title', a.title) from tbl.activities a where a.id = (p_args->>'id')::uuid);

  elsif p_action = 'save' then
    c := (p_args->'content') - 'id';
    if coalesce(trim(c->>'title'), '') = '' then raise exception 'Give the activity a title.'; end if;
    if jsonb_typeof(c->'questions') is distinct from 'array' or jsonb_typeof(c->'tasks') is distinct from 'array' then raise exception 'This activity has no questions or tasks list.'; end if;
    new_id := coalesce((p_args->>'id')::uuid, gen_random_uuid());
    insert into tbl.activities (id, title, content) values (new_id, trim(c->>'title'), c)
    on conflict (id) do update set title = excluded.title, content = excluded.content, updated_at = now();
    return jsonb_build_object('id', new_id);

  elsif p_action = 'delete_activity' then
    delete from tbl.activities where id = (p_args->>'id')::uuid;
    return '{"ok":true}';

  elsif p_action = 'start' then
    select a.content into c from tbl.activities a where a.id = (p_args->>'id')::uuid;
    if c is null then raise exception 'That activity no longer exists.'; end if;
    if p_args ? 'students' then   -- chosen when starting, whatever the activity usually does
      c := jsonb_set(c, '{skip}', case when (p_args->>'students')::boolean then coalesce(c->'skip', '[]') || '["cards","match","plan"]' else coalesce(c->'skip', '[]') - 'cards' end);
    end if;
    if jsonb_array_length(c->'questions') = 0 then raise exception 'Add at least one quiz question first.'; end if;
    if exists (select 1 from jsonb_array_elements(c->'questions') q
               where coalesce(trim(q->>'text'), '') = '' or jsonb_array_length(q->'options') < 2
                  or q->>'correct' is null or (q->>'correct')::int not between 0 and jsonb_array_length(q->'options') - 1
                  or exists (select 1 from jsonb_array_elements_text(q->'options') o where trim(o) = ''))
       or exists (select 1 from jsonb_array_elements(c->'tasks') q
               where coalesce(trim(q->>'text'), '') = '' or jsonb_array_length(q->'options') < 2
                  or exists (select 1 from jsonb_array_elements_text(q->'options') o where trim(o) = '')) then
      raise exception 'Some questions or tasks are unfinished. Open the activity and fill in every question and option.';
    end if;
    delete from tbl.sessions where created_at < now() - interval '30 days';
    loop
      select string_agg(substr('ABCDEFGHJKMNPQRSTUVWXYZ', 1 + floor(random() * 23)::int, 1), '') into cd from generate_series(1, 5);
      exit when not exists (select 1 from tbl.sessions x where x.code = cd);
    end loop;
    insert into tbl.sessions (code, title, content, steps) values (cd, c->>'title', c, tbl.build_steps(c)) returning * into s;
    return jsonb_build_object('id', s.id, 'code', s.code);
  end if;

  -- The rest act on one session.
  if p_action = 'state' then
    select * into s from tbl.sessions where id = sid;
  else
    select * into s from tbl.sessions where id = sid for update;
  end if;
  if s.id is null then raise exception 'That session has been deleted.'; end if;

  if p_action = 'state' then
    k := s.steps->s.step->>'k';
    return tbl.room(s) || jsonb_build_object('now', clock_timestamp(), 'plan', s.steps, 'notes', s.content->'notes',
      'allQuestions', s.content->'questions', 'trouble', tbl.trouble(s),
      'scratches', (select coalesce(jsonb_agg(jsonb_build_object('team', x.team, 'q', x.q, 'n', x.n, 'ok', x.ok) order by x.team, x.q), '[]')
        from (select a.team, a.q, max(a.n) as n, bool_or(a.correct) as ok from tbl.attempts a where a.session_id = s.id group by a.team, a.q) x),
      'roster', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'team', p.team, 'quizDone', p.quiz_done,
          'ready', exists (select 1 from tbl.ready y where y.session_id = s.id and y.step = s.step and y.who = p.id::text),
          'answered', (select count(*) from tbl.answers a where a.participant_id = p.id),
          'feedback', (select count(*) from tbl.peer f where f.from_id = p.id),
          'speaker', exists (select 1 from tbl.speakers v where v.participant_id = p.id)) order by p.team, p.joined_at), '[]') from tbl.participants p where p.session_id = s.id),
      'allAppeals', (select coalesce(jsonb_agg(jsonb_build_object('team', a.team, 'q', a.q, 'choice', a.choice, 'argument', a.argument, 'evidence', a.evidence, 'status', a.status) order by a.team, a.q), '[]') from tbl.appeals a where a.session_id = s.id),
      'liveVotes', case when k = 'task' then (select coalesce(jsonb_agg(jsonb_build_object('team', v.team, 'choice', v.choice, 'reason', v.reason) order by v.team), '[]') from tbl.votes v where v.session_id = s.id and v.task = (s.steps->s.step->>'i')::int) end);

  elsif p_action = 'go' then
    i := (p_args->>'step')::int;
    if i is null or i < 0 or i >= jsonb_array_length(s.steps) then raise exception 'There is no such step.'; end if;
    -- "from" stops a double press from skipping a step.
    if (p_args->>'from')::int is distinct from s.step then return '{"ok":true}'; end if;
    if i > 0 and s.tables > 0 and not exists (select 1 from tbl.participants where session_id = s.id and team is not null) then raise exception 'Nobody has chosen a table yet.'; end if;
    if i > 0 and s.teams = 0 then
      select count(*) into n from tbl.participants where session_id = s.id;
      if n = 0 then raise exception 'Nobody has joined yet.'; end if;
      perform tbl.form_teams(s.id, greatest(case when n >= 4 then 2 else 1 end, round(n / 6.0)::int));
    end if;
    k := s.steps->i->>'k';
    delete from tbl.ready where session_id = s.id and step = i;   -- coming back to a step opens it again
    mins := (s.content->'minutes'->>k)::numeric;
    update tbl.sessions set step = i, ends_at = case when mins > 0 then clock_timestamp() + mins * interval '1 minute' end where id = s.id;

  elsif p_action = 'extend' then
    update tbl.sessions set ends_at = greatest(coalesce(ends_at, clock_timestamp()), clock_timestamp()) + interval '1 minute' where id = s.id;

  elsif p_action = 'teams' then
    n := (p_args->>'n')::int;
    if exists (select 1 from tbl.attempts where session_id = s.id) then raise exception 'Teams are fixed once the team quiz has started. You can still move one person.'; end if;
    if n is null or n < 1 or n > (select count(*) from tbl.participants where session_id = s.id) then raise exception 'Choose between 1 team and one team per person.'; end if;
    perform tbl.form_teams(s.id, n);

  elsif p_action = 'tables' then
    n := (p_args->>'n')::int;
    if exists (select 1 from tbl.attempts where session_id = s.id) then raise exception 'Teams are fixed once the team quiz has started. You can still move one person.'; end if;
    if n is null or n < 1 or n > 40 then raise exception 'Choose between 1 and 40 tables.'; end if;
    -- Coming from mixed teams, everyone chooses again; otherwise only people at a table that has gone.
    update tbl.participants set team = null where session_id = s.id and (s.tables = 0 or team > n);
    update tbl.sessions set teams = n, tables = n where id = s.id;
    delete from tbl.speakers where session_id = s.id and (s.tables = 0 or team > n);
    insert into tbl.speakers select s.id, g, null from generate_series(1, n) g on conflict do nothing;

  elsif p_action = 'speaker' then
    if not exists (select 1 from tbl.participants where session_id = s.id and team = (p_args->>'team')::int and id = (p_args->>'person')::uuid) then raise exception 'That person is not in that team.'; end if;
    update tbl.speakers set participant_id = (p_args->>'person')::uuid where session_id = s.id and team = (p_args->>'team')::int;

  elsif p_action = 'rotate' then
    perform tbl.rotate(s.id, g) from generate_series(1, s.teams) g;

  elsif p_action = 'move' then
    n := (p_args->>'team')::int;
    if n is null or n < 1 or n > s.teams then raise exception 'There is no such team.'; end if;
    update tbl.speakers set participant_id = null where session_id = s.id and participant_id = (p_args->>'person')::uuid;
    update tbl.participants set team = n where session_id = s.id and id = (p_args->>'person')::uuid;

  elsif p_action = 'remove' then
    delete from tbl.participants where session_id = s.id and id = (p_args->>'person')::uuid;

  elsif p_action = 'decide' then
    update tbl.appeals set status = p_args->>'status' where session_id = s.id and team = (p_args->>'team')::int and q = (p_args->>'q')::int;

  elsif p_action = 'delete_session' then
    delete from tbl.sessions where id = s.id;
  else
    raise exception 'Unknown action.';
  end if;
  return '{"ok":true}';
end $$;

revoke execute on all functions in schema tbl from public;
revoke execute on function public.tbl_room(text), public.tbl_join(text, text, jsonb), public.tbl_me(uuid),
  public.tbl_act(uuid, text, jsonb), public.tbl_host(text, text, jsonb) from public;
grant execute on function public.tbl_room(text), public.tbl_join(text, text, jsonb), public.tbl_me(uuid),
  public.tbl_act(uuid, text, jsonb), public.tbl_host(text, text, jsonb) to anon, authenticated;

notify pgrst, 'reload schema';

-- Change the words between the quotes before you run this.
select tbl.set_passphrase('CHANGE THIS PASSPHRASE');
