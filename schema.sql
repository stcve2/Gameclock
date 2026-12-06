-- Run once in Supabase: SQL Editor > New query > paste > Run. Safe to use in the same project as Hangout.
-- The first two lines delete ONLY older Turn Clock (tc_) tables/functions, so this file can be re-run; games in progress are wiped.
drop table if exists tc_turns, tc_players, tc_games cascade;
drop function if exists tc_in(uuid), tc_host(uuid), tc_time(), tc_create(text,text,int,int,int), tc_create(text,text,int,int,int,boolean,boolean), tc_join(text,text), tc_seating(uuid), tc_claim(uuid), tc_claim(uuid,uuid), tc_unseat(uuid), tc_unseat(uuid,uuid), tc_start(uuid), tc_end_turn(uuid), tc_end(uuid), tc_leave(uuid), tc_pause(uuid), tc_resume(uuid), tc_title(uuid,text), tc_set_color(uuid,uuid,int), tc_set_host(uuid,uuid,boolean), tc_all_host(uuid,boolean), tc_remove(uuid,uuid), tc_undo_turn(uuid), tc_av(text), tc_create(text,text,int,int,int,boolean,boolean,text), tc_join(text,text,text), tc_take(uuid,uuid), tc_reseat(uuid), tc_settings(uuid,text,int,int,int,boolean,boolean);

create table tc_games(id uuid primary key default gen_random_uuid(), code text unique not null, host uuid not null, title text not null default '',
 mode text not null check (mode in ('countdown','chess','stopwatch')), turn_secs int not null default 60, bonus_secs int not null default 10, main_secs int not null default 600,
 chaos boolean not null default false, all_host boolean not null default false, free boolean not null default false, resume_pid uuid,
 phase text not null default 'lobby' check (phase in ('lobby','seating','playing','over')), cur int, turn_started timestamptz, paused_at timestamptz,
 turn_no int not null default 0, played_at timestamptz, created_at timestamptz default now());
create table tc_players(id uuid primary key default gen_random_uuid(), game_id uuid not null references tc_games on delete cascade, owner uuid not null, name text not null,
 color int not null default 0 check (color between 0 and 15), is_host boolean not null default false, seat int, main_left real, used real not null default 0, turn_secs int, avatar text, joined timestamptz default clock_timestamp());
create unique index tc_seat_u on tc_players(game_id,seat) where seat is not null;
create unique index tc_color_u on tc_players(game_id,color);
create table tc_turns(id bigint generated always as identity primary key, game_id uuid references tc_games on delete cascade, seat int, pid uuid, name text, secs real, main_before real, created_at timestamptz default now());

-- Finished-game archive (kept even when the lobby is reset). Re-running this file does NOT delete it.
create table if not exists tc_hist(id bigint generated always as identity primary key, owner uuid not null, title text, played_at timestamptz, mode text, data jsonb, created_at timestamptz default now());
alter table tc_hist enable row level security; drop policy if exists tc_h_sel on tc_hist;
create policy tc_h_sel on tc_hist for select using (owner=auth.uid());
alter table tc_games enable row level security; alter table tc_players enable row level security; alter table tc_turns enable row level security;
create function tc_in(gid uuid) returns boolean language sql security definer stable set search_path=public as $$ select exists(select 1 from tc_players where game_id=gid and owner=auth.uid()) $$;
create function tc_host(gid uuid) returns boolean language sql security definer stable set search_path=public as $$ select exists(select 1 from tc_players where game_id=gid and owner=auth.uid() and is_host) $$;
create policy tc_g_sel on tc_games for select using (tc_in(id));
create policy tc_p_sel on tc_players for select using (tc_in(game_id));
create policy tc_t_sel on tc_turns for select using (tc_in(game_id));
create function tc_time() returns timestamptz language sql as $$ select clock_timestamp() $$;
-- Avatars are only kept for signed-up (non-guest) accounts.
create function tc_av(a text) returns text language sql stable as $$ select case when coalesce((auth.jwt()->>'is_anonymous')::boolean,true)=false and a in ('male','female','dice') then a end $$;

create function tc_create(nm text,m text,turn int,bonus int,main int,ah boolean,ch boolean,av text default null) returns tc_games language plpgsql security definer set search_path=public as $$
declare g tc_games; c text; begin
 if auth.uid() is null then raise exception 'Not signed in'; end if;
 loop c:=upper(substr(md5(random()::text),1,4)); exit when not exists(select 1 from tc_games where code=c); end loop;
 insert into tc_games(code,host,mode,turn_secs,bonus_secs,main_secs,all_host,chaos) values(c,auth.uid(),m,greatest(turn,1),greatest(bonus,0),greatest(main,1),ah,ch) returning * into g;
 insert into tc_players(game_id,owner,name,color,is_host,main_left,avatar) values(g.id,auth.uid(),left(nm,16),0,true,g.main_secs,tc_av(av));
 return g; end $$;
-- Joining again with a different name from the same phone adds another player on that phone.
create function tc_join(c text,nm text,av text default null) returns tc_games language plpgsql security definer set search_path=public as $$
declare g tc_games; col int; begin
 select * into g from tc_games where code=upper(trim(c));
 if not found then raise exception 'No game with that code'; end if;
 if exists(select 1 from tc_players where game_id=g.id and owner=auth.uid() and lower(name)=lower(left(nm,16))) then return g; end if;
 if g.phase<>'lobby' then raise exception 'That game has already started'; end if;
 if (select count(*) from tc_players where game_id=g.id and owner=auth.uid())>=6 then raise exception 'Up to 6 players per phone'; end if;
 select min(x) into col from generate_series(0,15) x where x not in (select color from tc_players where game_id=g.id);
 if col is null then raise exception 'The game is full'; end if;
 insert into tc_players(game_id,owner,name,color,is_host,main_left,avatar) values(g.id,auth.uid(),left(nm,16),col,g.all_host,g.main_secs,tc_av(av));
 return g; end $$;
create function tc_title(gid uuid,t text) returns void language sql security definer set search_path=public as $$
 update tc_games set title=left(t,40) where id=gid and tc_host(gid) $$;
create function tc_set_color(gid uuid,pid uuid,c int) returns void language plpgsql security definer set search_path=public as $$
begin
 if not exists(select 1 from tc_players p where p.id=pid and p.game_id=gid and (p.owner=auth.uid() or tc_host(gid))) then raise exception 'Not allowed'; end if;
 if exists(select 1 from tc_players where game_id=gid and color=c and id<>pid) then raise exception 'That color is taken'; end if;
 update tc_players set color=c where id=pid; end $$;
create function tc_set_host(gid uuid,pid uuid,val boolean) returns void language sql security definer set search_path=public as $$
 update tc_players set is_host=val where id=pid and game_id=gid and tc_host(gid) and (val or owner<>(select host from tc_games where id=gid)) $$;
create function tc_all_host(gid uuid,val boolean) returns void language plpgsql security definer set search_path=public as $$
begin if not tc_host(gid) then raise exception 'Only a host can do that'; end if;
 update tc_games set all_host=val where id=gid;
 update tc_players set is_host=(val or owner=(select host from tc_games where id=gid)) where game_id=gid; end $$;
create function tc_remove(gid uuid,pid uuid) returns void language sql security definer set search_path=public as $$
 delete from tc_players where id=pid and game_id=gid and exists(select 1 from tc_games where id=gid and phase in ('lobby','seating'))
  and (owner=auth.uid() or tc_host(gid)) and id<>(select id from tc_players where game_id=gid order by joined limit 1) $$;
create function tc_seating(gid uuid) returns void language plpgsql security definer set search_path=public as $$
begin update tc_games set phase='seating' where id=gid and tc_host(gid) and phase='lobby' and (select count(*) from tc_players where game_id=gid)>=2;
 if not found then raise exception 'Need at least 2 players'; end if; end $$;
create function tc_claim(gid uuid,pid uuid) returns void language plpgsql security definer set search_path=public as $$
declare s int; begin
 perform 1 from tc_games where id=gid and phase='seating' for update;
 if not found then raise exception 'Not seating right now'; end if;
 if not exists(select 1 from tc_players where id=pid and game_id=gid and owner=auth.uid() and seat is null) then return; end if;
 select min(x) into s from generate_series(1,50) x where x not in (select seat from tc_players where game_id=gid and seat is not null);
 update tc_players set seat=s where id=pid; end $$;
create function tc_unseat(gid uuid,pid uuid) returns void language sql security definer set search_path=public as $$
 update tc_players set seat=null where id=pid and game_id=gid and owner=auth.uid() and exists(select 1 from tc_games where id=gid and phase='seating') $$;
-- Host changes timer/seating options in the lobby; whatever is set when seating (or the game) starts is used.
create function tc_settings(gid uuid,m text,turn int,bonus int,main int,ch boolean,fr boolean) returns void language plpgsql security definer set search_path=public as $$
begin
 update tc_games set mode=m,turn_secs=greatest(turn,1),bonus_secs=greatest(bonus,0),main_secs=greatest(main,1),chaos=ch,free=fr where id=gid and phase='lobby' and tc_host(gid);
 if not found then raise exception 'Settings can only be changed in the lobby'; end if;
 update tc_players set main_left=greatest(main,1) where game_id=gid; end $$;
-- Start: normal (after seating), chaos / seating-off (straight from the lobby), or resume after a reseat.
create function tc_start(gid uuid) returns void language plpgsql security definer set search_path=public as $$
declare g tc_games; s int; begin
 select * into g from tc_games where id=gid for update;
 if not found or not tc_host(gid) then raise exception 'Only a host can start'; end if;
 if g.phase='seating' and g.resume_pid is not null then
  if exists(select 1 from tc_players where game_id=gid and seat is null) then raise exception 'Everyone needs a seat first'; end if;
  update tc_games set phase='playing',cur=(select seat from tc_players where id=g.resume_pid),resume_pid=null,turn_no=turn_no+1,
   turn_started=turn_started+(clock_timestamp()-paused_at),paused_at=null where id=gid;
  return;
 end if;
 if g.phase='lobby' and (g.chaos or g.free) then
  if (select count(*) from tc_players where game_id=gid)<2 then raise exception 'Need at least 2 players'; end if;
  with o as (select id,row_number() over (order by joined) r from tc_players where game_id=gid) update tc_players p set seat=o.r from o where p.id=o.id;
  if g.chaos then
   update tc_players set turn_secs=30+floor(random()*571)::int where game_id=gid;
   update tc_games set mode='countdown' where id=gid;
  end if;
 elsif g.phase='seating' then
  if exists(select 1 from tc_players where game_id=gid and seat is null) then raise exception 'Everyone needs a seat first'; end if;
 else raise exception 'Cannot start now'; end if;
 if g.free and not g.chaos then s:=null;
 else select seat into s from tc_players where game_id=gid order by case when g.chaos then random() else seat end limit 1; end if;
 delete from tc_turns where game_id=gid;
 update tc_players set main_left=g.main_secs, used=0 where game_id=gid;
 update tc_games set phase='playing',cur=s,turn_no=1,paused_at=null,played_at=clock_timestamp(),turn_started=case when s is null then null else clock_timestamp() end where id=gid; end $$;
-- Chaos: next player is random, never the same twice in a row, and nobody gets more than 2 turns ahead of the fewest. Seating off: ending a turn leaves nobody active.
create function tc_end_turn(gid uuid) returns void language plpgsql security definer set search_path=public as $$
declare g tc_games; e real; n int; nxt int; pl tc_players; begin
 select * into g from tc_games where id=gid and phase='playing' for update;
 if not found then raise exception 'No game in progress'; end if;
 if g.paused_at is not null then raise exception 'The game is paused'; end if;
 if g.cur is null then raise exception 'No turn in progress'; end if;
 select * into pl from tc_players where game_id=gid and seat=g.cur;
 if not (tc_host(gid) or pl.owner=auth.uid()) then raise exception 'Not your turn'; end if;
 e:=extract(epoch from clock_timestamp()-g.turn_started);
 update tc_players set used=used+e, main_left=case when g.mode='chess' then greatest(0,main_left-greatest(0,e-g.bonus_secs)) else main_left end where id=pl.id;
 insert into tc_turns(game_id,seat,pid,name,secs,main_before) values(gid,pl.seat,pl.id,pl.name,e,pl.main_left);
 if g.free and not g.chaos then update tc_games set cur=null,turn_started=null,turn_no=turn_no+1 where id=gid; return; end if;
 select count(*) into n from tc_players where game_id=gid;
 if g.chaos then
  with c as (select p.seat,(select count(*) from tc_turns t where t.game_id=gid and t.pid=p.id) k from tc_players p where p.game_id=gid), m as (select min(k) mk from c)
  select c.seat into nxt from c,m where c.k<=m.mk+1 and c.seat<>g.cur order by random() limit 1;
 end if;
 if nxt is null then nxt:=(g.cur % n)+1; end if;
 update tc_games set cur=nxt, turn_no=turn_no+1, turn_started=clock_timestamp() where id=gid; end $$;
-- Seating off: a player taps to start their own turn; whoever was active is stopped and recorded.
create function tc_take(gid uuid,pid uuid) returns void language plpgsql security definer set search_path=public as $$
declare g tc_games; e real; pl tc_players; me tc_players; begin
 select * into g from tc_games where id=gid and phase='playing' and free and not chaos for update;
 if not found then raise exception 'Not available in this game'; end if;
 if g.paused_at is not null then raise exception 'The game is paused'; end if;
 select * into me from tc_players where id=pid and game_id=gid and owner=auth.uid();
 if not found then raise exception 'Not your player'; end if;
 if me.seat=g.cur then return; end if;
 if g.cur is not null then
  select * into pl from tc_players where game_id=gid and seat=g.cur;
  e:=extract(epoch from clock_timestamp()-g.turn_started);
  update tc_players set used=used+e, main_left=case when g.mode='chess' then greatest(0,main_left-greatest(0,e-g.bonus_secs)) else main_left end where id=pl.id;
  insert into tc_turns(game_id,seat,pid,name,secs,main_before) values(gid,pl.seat,pl.id,pl.name,e,pl.main_left);
 end if;
 update tc_games set cur=me.seat, turn_no=turn_no+1, turn_started=clock_timestamp() where id=gid; end $$;
create function tc_undo_turn(gid uuid) returns void language plpgsql security definer set search_path=public as $$
declare g tc_games; t tc_turns; begin
 if not tc_host(gid) then raise exception 'Only a host can do that'; end if;
 select * into g from tc_games where id=gid and phase='playing' for update;
 if not found then raise exception 'No game in progress'; end if;
 select * into t from tc_turns where game_id=gid order by id desc limit 1;
 if not found then raise exception 'Nothing to undo'; end if;
 update tc_players set used=greatest(0,used-t.secs), main_left=t.main_before where id=t.pid;
 delete from tc_turns where id=t.id;
 update tc_games set cur=(select seat from tc_players where id=t.pid), turn_no=turn_no+1, paused_at=null, turn_started=clock_timestamp() where id=gid; end $$;
create function tc_pause(gid uuid) returns void language sql security definer set search_path=public as $$
 update tc_games g set paused_at=clock_timestamp() where g.id=gid and g.phase='playing' and g.paused_at is null and g.cur is not null
  and (tc_host(gid) or exists(select 1 from tc_players p where p.game_id=gid and p.owner=auth.uid() and p.seat=g.cur)) $$;
create function tc_resume(gid uuid) returns void language sql security definer set search_path=public as $$
 update tc_games g set turn_started=g.turn_started+(clock_timestamp()-g.paused_at), paused_at=null where g.id=gid and g.phase='playing' and g.paused_at is not null
  and (tc_host(gid) or exists(select 1 from tc_players p where p.game_id=gid and p.owner=auth.uid() and p.seat=g.cur)) $$;
-- Reseat: freezes the clocks, clears seats, and goes back to seating; Start then resumes the same player's turn with all times kept.
create function tc_reseat(gid uuid) returns void language plpgsql security definer set search_path=public as $$
declare g tc_games; begin
 select * into g from tc_games where id=gid and phase='playing' and not chaos and not free and cur is not null for update;
 if not found or not tc_host(gid) then raise exception 'Cannot reseat now'; end if;
 update tc_games set resume_pid=(select id from tc_players where game_id=gid and seat=g.cur), paused_at=coalesce(paused_at,clock_timestamp()), phase='seating' where id=gid;
 update tc_players set seat=null where game_id=gid; end $$;
create function tc_end(gid uuid) returns void language plpgsql security definer set search_path=public as $$
declare g tc_games; e real; pl tc_players; begin
 select * into g from tc_games where id=gid for update;
 if not found or not tc_host(gid) then raise exception 'Only a host can do that'; end if;
 if g.phase='playing' or (g.phase='seating' and g.resume_pid is not null) then
  select * into pl from tc_players where game_id=gid and ((g.phase='playing' and seat=g.cur) or (g.phase='seating' and id=g.resume_pid));
  if found and g.turn_started is not null then
   e:=extract(epoch from coalesce(g.paused_at,clock_timestamp())-g.turn_started);
   update tc_players set used=used+e, main_left=case when g.mode='chess' then greatest(0,main_left-greatest(0,e-g.bonus_secs)) else main_left end where id=pl.id;
   insert into tc_turns(game_id,seat,pid,name,secs,main_before) values(gid,pl.seat,pl.id,pl.name,e,pl.main_left);
  end if;
  insert into tc_hist(owner,title,played_at,mode,data)
   select o.owner,g.title,g.played_at,g.mode,
    jsonb_build_object('players',(select coalesce(jsonb_agg(jsonb_build_object('pid',p.id,'name',p.name,'seat',p.seat,'color',p.color) order by p.seat),'[]'::jsonb) from tc_players p where p.game_id=gid),
     'turns',(select coalesce(jsonb_agg(jsonb_build_object('pid',t.pid,'seat',t.seat,'name',t.name,'secs',t.secs) order by t.id),'[]'::jsonb) from tc_turns t where t.game_id=gid))
   from (select distinct owner from tc_players where game_id=gid) o;
  update tc_games set phase='over',paused_at=null,resume_pid=null where id=gid;
 else
  delete from tc_turns where game_id=gid;
  update tc_games set phase='lobby',cur=null,turn_started=null,paused_at=null,turn_no=0,played_at=null,resume_pid=null where id=gid;
  update tc_players set seat=null,used=0,main_left=g.main_secs,turn_secs=null where game_id=gid;
 end if; end $$;
create function tc_leave(gid uuid) returns void language plpgsql security definer set search_path=public as $$
begin if exists(select 1 from tc_games where id=gid and host=auth.uid()) then delete from tc_games where id=gid;
 else delete from tc_players where game_id=gid and owner=auth.uid() and exists(select 1 from tc_games where id=gid and phase<>'playing'); end if; end $$;
alter publication supabase_realtime add table tc_games, tc_players;
