-- =====================================================================
--  EROS · app della serata del giovedì
--  Database, regole del gioco e sicurezza (Supabase / Postgres)
--  Da incollare tutto nel SQL Editor di Supabase e premere "Run".
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- IMPOSTAZIONI -------------------------------------------------
create table if not exists settings (
  id int primary key default 1 check (id = 1),
  app_name text not null default 'LOQUITA',
  cooldown_min int not null default 5,      -- minuti tra un drink offerto e l'altro
  answer_min int not null default 5,        -- minuti per accettare/rifiutare
  pay_min int not null default 5,           -- minuti per pagare un drink da 5 € accettato
  da_ricevere int not null default 4,       -- drink gratuiti da ricevere
  price_cents int not null default 500,     -- prezzo drink a pagamento e slot extra
  gadget_every int not null default 4,      -- un gadget ogni N presenze
  tables_count int not null default 30
);
insert into settings (id) values (1) on conflict do nothing;

-- ---------- PROFILI -----------------------------------------------------
create table if not exists profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text,
  name text not null default '',
  age int,
  sex text check (sex in ('Uomo','Donna','Altro')),
  seek text check (seek in ('Uomini','Donne','Tutti')),
  me_traits text[] not null default '{}',
  want_traits text[] not null default '{}',
  bio text not null default '',
  fav_drink text,
  role text not null default 'guest' check (role in ('guest','bar','camerieri','schermo','admin')),
  photo_blocked boolean not null default false,
  rules_accepted_at timestamptz,
  created_at timestamptz not null default now()
);

create or replace function handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into profiles (id, email) values (new.id, new.email) on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function handle_new_user();

-- ---------- LISTINI -----------------------------------------------------
create table if not exists drinks (name text primary key, active boolean not null default true, sort int not null default 0);
insert into drinks (name, sort) values
 ('Gin Lemon',1),('Gin Tonic',2),('Vodka Lemon',3),('Vodka Tonic',4),('Vodka Red Bull',5),
 ('Aperol Spritz',6),('Campari Spritz',7),('Americano',8),('Milano Torino',9),('Negroni',10),
 ('Negroni Sbagliato',11),('Negroski',12),('Boulevardier',13),('Whisky e Cola',14),('Rum e Cola',15)
on conflict do nothing;

create table if not exists bottles (name text primary key, price_cents int not null, active boolean not null default true, sort int not null default 0);
insert into bottles (name, price_cents, sort) values
 ('Vodka Base',12000,1),('Vodka Premium',16000,2),('Gin Base',12000,3),('Gin Premium',16000,4),
 ('Tequila Base',12000,5),('Tequila Premium',16000,6),('Rum Base',12000,7),('Rum Premium',16000,8),
 ('Whisky Base',12000,9),('Whisky Premium',16000,10),('Champagne',12000,11)
on conflict do nothing;

create table if not exists gadgets (n int primary key, name text not null);
insert into gadgets (n, name) values (1,'Gadget n.1'),(2,'Gadget n.2'),(3,'Gadget n.3') on conflict do nothing;

-- ---------- SERATE E PARTECIPAZIONI --------------------------------------
create table if not exists serate (
  id bigserial primary key,
  label text not null default '',
  starts_at timestamptz not null,     -- inizio gioco (22:00)
  last_send_at timestamptz not null,  -- da qui non si offre più nulla (00:31)
  closes_at timestamptz not null,     -- chiusura locale (02:00)
  is_current boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists partecipazioni (
  id uuid primary key default gen_random_uuid(),
  serata_id bigint not null references serate(id) on delete cascade,
  user_id uuid not null references profiles(id) on delete cascade,
  table_no int not null,
  code text not null unique,
  per_se_used boolean not null default false,
  per_se_where text,                  -- 'tavolo' | 'bancone'
  ricevere_left int not null,
  slot_left int not null default 0,
  slot_bought int not null default 0,
  next_offer_at timestamptz not null default '-infinity',
  gadget_n int,
  gadget_given boolean not null default false,
  joined_at timestamptz not null default now(),
  unique (serata_id, user_id)
);

-- ---------- DRINK, ORDINI, BOTTIGLIE ------------------------------------
create table if not exists offers (
  id bigserial primary key,
  serata_id bigint not null references serate(id) on delete cascade,
  from_user uuid not null references profiles(id) on delete cascade,
  to_user uuid not null references profiles(id) on delete cascade,
  drink text not null,
  kind text,                          -- 'offerto' | 'slot' | 'pagato' (deciso all'accettazione)
  status text not null default 'attesa'
    check (status in ('attesa','attesa_pagamento','accettato','rifiutato','scaduto','annullato')),
  expires_at timestamptz not null,
  created_at timestamptz not null default now(),
  answered_at timestamptz
);
create index if not exists offers_to_idx on offers (to_user, status);
create index if not exists offers_from_idx on offers (from_user, status);
create index if not exists offers_exp_idx on offers (status, expires_at);

create table if not exists orders (
  id bigserial primary key,
  serata_id bigint not null references serate(id) on delete cascade,
  table_no int not null,
  drink text not null,
  for_user uuid references profiles(id) on delete set null,
  from_user uuid references profiles(id) on delete set null,
  kind text not null,                 -- 'offerto' | 'slot' | 'pagato' | 'per_se'
  offer_id bigint references offers(id) on delete set null,
  status text not null default 'coda' check (status in ('coda','preparazione','pronto','consegnato')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists orders_status_idx on orders (serata_id, status);

create table if not exists bottle_invites (
  id bigserial primary key,
  serata_id bigint not null references serate(id) on delete cascade,
  from_user uuid not null references profiles(id) on delete cascade,
  from_table int not null,
  bottle text not null,
  target_user uuid references profiles(id) on delete cascade,
  target_table int,
  status text not null default 'attesa'
    check (status in ('attesa','accettato','rifiutato','scaduto','servita','fatto')),
  accepted_by uuid references profiles(id) on delete set null,
  expires_at timestamptz not null,
  created_at timestamptz not null default now()
);

create table if not exists redemptions (
  id bigserial primary key,
  partecipazione_id uuid not null references partecipazioni(id) on delete cascade,
  kind text not null,                 -- 'per_se' | 'slot'
  drink text,
  staff_id uuid references profiles(id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists feed (
  id bigserial primary key,
  serata_id bigint not null references serate(id) on delete cascade,
  kind text not null,                 -- 'drink' | 'bottle' | 'photo'
  a_name text not null,
  b_name text,
  created_at timestamptz not null default now()
);

create table if not exists photos (
  id bigserial primary key,
  serata_id bigint not null references serate(id) on delete cascade,
  user_id uuid not null references profiles(id) on delete cascade,
  path text not null,
  hidden boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists payments (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles(id) on delete cascade,
  serata_id bigint not null references serate(id) on delete cascade,
  purpose text not null check (purpose in ('slot','drink')),
  qty int not null default 1,
  offer_id bigint references offers(id) on delete set null,
  amount_cents int not null,
  checkout_id text,
  status text not null default 'created' check (status in ('created','pending','paid','failed')),
  created_at timestamptz not null default now(),
  paid_at timestamptz
);

create table if not exists blocks (user_id uuid references profiles(id) on delete cascade, blocked_id uuid references profiles(id) on delete cascade, primary key (user_id, blocked_id));
create table if not exists reports (id bigserial primary key, serata_id bigint, from_user uuid, about_user uuid, created_at timestamptz not null default now());

-- ---------- SICUREZZA: nessun accesso diretto alle tabelle ---------------
-- Tutto passa dalle funzioni qui sotto, che controllano le regole.
do $$ declare t text; begin
  foreach t in array array['settings','profiles','drinks','bottles','gadgets','serate','partecipazioni','offers','orders',
                            'bottle_invites','redemptions','feed','photos','payments','blocks','reports'] loop
    execute format('alter table %I enable row level security', t);
    execute format('revoke all on %I from anon, authenticated', t);
  end loop;
end $$;

-- ---------- FUNZIONI DI SUPPORTO ----------------------------------------
create or replace function me() returns uuid language plpgsql stable as $$
declare u uuid := auth.uid();
begin
  if u is null then raise exception 'Devi accedere'; end if;
  return u;
end $$;

create or replace function my_role() returns text language sql stable security definer set search_path = public as $$
  select coalesce((select role from profiles where id = auth.uid()), 'guest')
$$;

create or replace function require_role(variadic roles text[]) returns void language plpgsql stable security definer set search_path = public as $$
begin
  if not (my_role() = any(roles) or my_role() = 'admin') then raise exception 'Accesso riservato allo staff'; end if;
end $$;

create or replace function cur_serata() returns serate language sql stable security definer set search_path = public as $$
  select * from serate where is_current order by id desc limit 1
$$;

create or replace function phase_of(s serate) returns text language sql stable as $$
  select case
    when s.id is null then 'nessuna'
    when now() < s.starts_at then 'prima'
    when now() < s.last_send_at then 'gioco'
    when now() < s.closes_at then 'chiuso'
    else 'fine' end
$$;

create or replace function cfg() returns settings language sql stable security definer set search_path = public as $$
  select * from settings where id = 1
$$;

create or replace function is_blocked(a uuid, b uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from blocks where (user_id = a and blocked_id = b) or (user_id = b and blocked_id = a))
$$;

create or replace function interested(a profiles, b profiles) returns boolean language sql immutable as $$
  select a.seek = 'Tutti' or (a.seek = 'Uomini' and b.sex = 'Uomo') or (a.seek = 'Donne' and b.sex = 'Donna')
$$;

-- percentuale di compatibilità reciproca (5–99)
create or replace function compat(a profiles, b profiles) returns int language plpgsql immutable as $$
declare d1 numeric; d2 numeric; s numeric;
begin
  d1 := case when cardinality(a.want_traits) = 0 then 60
             else 30 + 70.0 * (select count(*) from unnest(a.want_traits) x where x = any(b.me_traits)) / cardinality(a.want_traits) end;
  d2 := case when cardinality(b.want_traits) = 0 then 60
             else 30 + 70.0 * (select count(*) from unnest(b.want_traits) x where x = any(a.me_traits)) / cardinality(b.want_traits) end;
  s := (d1 + d2) / 2;
  if not interested(b, a) then s := s * 0.7; end if;
  if a.fav_drink is not null and a.fav_drink = b.fav_drink then s := s + 6; end if;
  if a.age is not null and b.age is not null then s := s - least(15, abs(a.age - b.age)); end if;
  return greatest(5, least(99, round(s)))::int;
end $$;

-- fa scadere offerte e inviti non risposti (chiamata in automatico)
create or replace function sweep() returns void language plpgsql security definer set search_path = public as $$
begin
  with exp as (
    update offers set status = 'scaduto', answered_at = now()
    where status = 'attesa' and expires_at < now() returning from_user, serata_id)
  update partecipazioni p set next_offer_at = now()
    from exp where p.user_id = exp.from_user and p.serata_id = exp.serata_id and p.next_offer_at > now();
  update offers set status = 'annullato', answered_at = now()
    where status = 'attesa_pagamento' and expires_at < now()
      and not exists (select 1 from payments y where y.offer_id = offers.id and y.status = 'paid');
  update bottle_invites set status = 'scaduto' where status = 'attesa' and expires_at < now();
end $$;

create or replace function my_part() returns partecipazioni language sql stable security definer set search_path = public as $$
  select p.* from partecipazioni p join serate s on s.id = p.serata_id
  where p.user_id = auth.uid() and s.is_current order by s.id desc limit 1
$$;

-- buoni ritirabili al bancone
create or replace function buoni_of(p partecipazioni) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s serate; slots_ready boolean;
begin
  select * into s from serate where id = p.serata_id;
  if p.id is null or now() >= s.closes_at then return jsonb_build_object('per_se', false, 'slots', 0); end if;
  slots_ready := now() >= s.last_send_at + make_interval(mins => (cfg()).answer_min)
                 or (now() >= s.last_send_at and not exists (select 1 from offers o where o.to_user = p.user_id and o.serata_id = p.serata_id and o.status = 'attesa'));
  return jsonb_build_object(
    'per_se', (not p.per_se_used) and now() >= s.last_send_at,
    'slots', case when slots_ready then p.slot_left else 0 end);
end $$;

-- ---------- OSPITE: PROFILO E INGRESSO ----------------------------------
create or replace function save_profile(p jsonb) returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := me();
begin
  if coalesce((p->>'age')::int, 0) < 18 then raise exception 'Devi essere maggiorenne'; end if;
  if coalesce(p->>'name','') = '' then raise exception 'Inserisci il nome'; end if;
  if not coalesce((p->>'rules')::boolean, false) then raise exception 'Devi accettare il regolamento'; end if;
  update profiles set
    name = left(trim(p->>'name'), 30),
    age = (p->>'age')::int,
    sex = p->>'sex',
    seek = p->>'seek',
    me_traits = coalesce(array(select jsonb_array_elements_text(p->'me_traits')), '{}'),
    want_traits = coalesce(array(select jsonb_array_elements_text(p->'want_traits')), '{}'),
    bio = left(coalesce(p->>'bio',''), 280),
    fav_drink = p->>'fav_drink',
    rules_accepted_at = coalesce(rules_accepted_at, now())
  where id = u;
  return jsonb_build_object('ok', true);
end $$;

create or replace function join_serata(p_table int) returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := me(); s serate := cur_serata(); c settings := cfg(); pr profiles; part partecipazioni; n int; v_code text;
begin
  select * into pr from profiles where id = u;
  if pr.rules_accepted_at is null or pr.name = '' then raise exception 'Completa prima il profilo'; end if;
  if s.id is null or now() >= s.last_send_at then raise exception 'Il gioco è chiuso'; end if;
  if p_table is null or p_table < 1 or p_table > c.tables_count then raise exception 'Tavolo non valido'; end if;
  select * into part from partecipazioni where serata_id = s.id and user_id = u;
  if found then
    update partecipazioni set table_no = p_table where id = part.id;
    return jsonb_build_object('ok', true, 'new', false);
  end if;
  loop
    v_code := upper(substr(translate(encode(gen_random_bytes(8), 'base64'), '+/=0O1Il', ''), 1, 6));
    exit when length(v_code) = 6 and not exists (select 1 from partecipazioni where partecipazioni.code = v_code);
  end loop;
  insert into partecipazioni (serata_id, user_id, table_no, code, ricevere_left)
    values (s.id, u, p_table, v_code, c.da_ricevere) returning * into part;
  select count(*) into n from partecipazioni where user_id = u;
  if n % c.gadget_every = 0 then update partecipazioni set gadget_n = n / c.gadget_every where id = part.id; end if;
  return jsonb_build_object('ok', true, 'new', true, 'presenze', n);
end $$;

-- ---------- OSPITE: DRINK ------------------------------------------------
create or replace function offer_preview(p_to uuid) returns text language plpgsql security definer set search_path = public as $$
declare t partecipazioni; s serate := cur_serata();
begin
  perform me();
  select * into t from partecipazioni where serata_id = s.id and user_id = p_to;
  if not found then return 'assente'; end if;
  return case when t.ricevere_left > 0 then 'offerto' when t.slot_left > 0 then 'slot' else 'pagato' end;
end $$;

create or replace function offer_drink(p_to uuid, p_drink text) returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := me(); s serate := cur_serata(); c settings := cfg(); a partecipazioni; b partecipazioni; oid bigint;
begin
  perform sweep();
  if phase_of(s) <> 'gioco' then raise exception 'Ora non si possono offrire drink'; end if;
  if p_to = u then raise exception 'Non puoi offrire un drink a te stesso'; end if;
  select * into a from partecipazioni where serata_id = s.id and user_id = u for update;
  if not found then raise exception 'Prima entra nel gioco dal QR del tavolo'; end if;
  select * into b from partecipazioni where serata_id = s.id and user_id = p_to;
  if not found then raise exception 'Questa persona non è alla serata'; end if;
  if is_blocked(u, p_to) then raise exception 'Non puoi offrire un drink a questa persona'; end if;
  if not exists (select 1 from drinks where name = p_drink and active) then raise exception 'Drink non disponibile'; end if;
  if a.next_offer_at > now() then
    raise exception 'Puoi offrire il prossimo drink tra % minuti', ceil(extract(epoch from a.next_offer_at - now()) / 60);
  end if;
  insert into offers (serata_id, from_user, to_user, drink, expires_at)
    values (s.id, u, p_to, p_drink, now() + make_interval(mins => c.answer_min)) returning id into oid;
  update partecipazioni set next_offer_at = now() + make_interval(mins => c.cooldown_min) where id = a.id;
  return jsonb_build_object('ok', true, 'id', oid);
end $$;

create or replace function answer_offer(p_id bigint, p_accept boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := me(); o offers; b partecipazioni; a partecipazioni; c settings := cfg(); k text; fn text; tn text;
begin
  perform sweep();
  select * into o from offers where id = p_id and to_user = u for update;
  if not found then raise exception 'Offerta non trovata'; end if;
  if o.status <> 'attesa' then return jsonb_build_object('ok', false, 'status', o.status); end if;
  if not p_accept then
    update offers set status = 'rifiutato', answered_at = now() where id = o.id;
    update partecipazioni set next_offer_at = now()
      where serata_id = o.serata_id and user_id = o.from_user and next_offer_at > now();
    return jsonb_build_object('ok', true, 'status', 'rifiutato');
  end if;
  select * into b from partecipazioni where serata_id = o.serata_id and user_id = u for update;
  select * into a from partecipazioni where serata_id = o.serata_id and user_id = o.from_user;
  if b.ricevere_left > 0 then
    k := 'offerto'; update partecipazioni set ricevere_left = ricevere_left - 1 where id = b.id;
  elsif b.slot_left > 0 then
    k := 'slot'; update partecipazioni set slot_left = slot_left - 1 where id = b.id;
  else
    k := 'pagato';
  end if;
  if k = 'pagato' then
    update offers set status = 'attesa_pagamento', kind = k, answered_at = now(),
      expires_at = now() + make_interval(mins => c.pay_min) where id = o.id;
    return jsonb_build_object('ok', true, 'status', 'attesa_pagamento');
  end if;
  update offers set status = 'accettato', kind = k, answered_at = now() where id = o.id;
  insert into orders (serata_id, table_no, drink, for_user, from_user, kind, offer_id)
    values (o.serata_id, b.table_no, o.drink, u, o.from_user, k, o.id);
  select name into fn from profiles where id = o.from_user;
  select name into tn from profiles where id = u;
  insert into feed (serata_id, kind, a_name, b_name) values (o.serata_id, 'drink', fn, tn);
  return jsonb_build_object('ok', true, 'status', 'accettato', 'kind', k);
end $$;

create or replace function order_per_se(p_drink text) returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := me(); s serate := cur_serata(); p partecipazioni;
begin
  if phase_of(s) <> 'gioco' then raise exception 'Dopo le 00:30 il tuo drink si ritira al bancone'; end if;
  select * into p from partecipazioni where serata_id = s.id and user_id = u for update;
  if not found then raise exception 'Prima entra nel gioco dal QR del tavolo'; end if;
  if p.per_se_used then raise exception 'Hai già preso il tuo drink'; end if;
  if not exists (select 1 from drinks where name = p_drink and active) then raise exception 'Drink non disponibile'; end if;
  update partecipazioni set per_se_used = true, per_se_where = 'tavolo' where id = p.id;
  insert into orders (serata_id, table_no, drink, for_user, from_user, kind) values (s.id, p.table_no, p_drink, u, u, 'per_se');
  return jsonb_build_object('ok', true);
end $$;

-- ---------- OSPITE: BOTTIGLIE -------------------------------------------
create or replace function bottle_invite(p_bottle text, p_user uuid, p_table int) returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := me(); s serate := cur_serata(); p partecipazioni; c settings := cfg();
begin
  perform sweep();
  if phase_of(s) <> 'gioco' then raise exception 'Gli inviti si mandano solo durante il gioco'; end if;
  select * into p from partecipazioni where serata_id = s.id and user_id = u;
  if not found then raise exception 'Prima entra nel gioco dal QR del tavolo'; end if;
  if not exists (select 1 from bottles where name = p_bottle and active) then raise exception 'Bottiglia non disponibile'; end if;
  if (p_user is null) = (p_table is null) then raise exception 'Scegli una persona oppure un tavolo'; end if;
  if p_table is not null and p_table = p.table_no then raise exception 'Scegli un altro tavolo'; end if;
  if p_user is not null and (p_user = u or is_blocked(u, p_user)) then raise exception 'Non puoi invitare questa persona'; end if;
  if exists (select 1 from bottle_invites where from_user = u and serata_id = s.id and status = 'attesa') then
    raise exception 'Hai già un invito in attesa di risposta'; end if;
  insert into bottle_invites (serata_id, from_user, from_table, bottle, target_user, target_table, expires_at)
    values (s.id, u, p.table_no, p_bottle, p_user, p_table, now() + make_interval(mins => c.answer_min));
  return jsonb_build_object('ok', true);
end $$;

create or replace function answer_bottle(p_id bigint, p_accept boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := me(); i bottle_invites; p partecipazioni; fn text; tn text;
begin
  perform sweep();
  select * into i from bottle_invites where id = p_id for update;
  if not found then raise exception 'Invito non trovato'; end if;
  select * into p from partecipazioni where serata_id = i.serata_id and user_id = u;
  if not (i.target_user = u or (i.target_table is not null and p.table_no = i.target_table)) then raise exception 'Invito non per te'; end if;
  if i.status <> 'attesa' then return jsonb_build_object('ok', false, 'status', i.status); end if;
  if not p_accept then
    update bottle_invites set status = 'rifiutato' where id = i.id;
    return jsonb_build_object('ok', true, 'status', 'rifiutato');
  end if;
  update bottle_invites set status = 'accettato', accepted_by = u where id = i.id;
  select name into fn from profiles where id = i.from_user;
  select name into tn from profiles where id = u;
  insert into feed (serata_id, kind, a_name, b_name) values (i.serata_id, 'bottle', fn, tn);
  return jsonb_build_object('ok', true, 'status', 'accettato');
end $$;

-- ---------- OSPITE: FOTO, BLOCCHI, SEGNALAZIONI --------------------------
create or replace function add_photo(p_path text) returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := me(); s serate := cur_serata(); pr profiles;
begin
  select * into pr from profiles where id = u;
  if pr.photo_blocked then raise exception 'L''invio di foto è stato bloccato dallo staff'; end if;
  if phase_of(s) not in ('prima','gioco') then raise exception 'Il gioco è chiuso'; end if;
  if not exists (select 1 from partecipazioni where serata_id = s.id and user_id = u) then raise exception 'Prima entra nel gioco'; end if;
  if p_path not like s.id || '/' || u || '/%' then raise exception 'Percorso foto non valido'; end if;
  insert into photos (serata_id, user_id, path) values (s.id, u, p_path);
  insert into feed (serata_id, kind, a_name) values (s.id, 'photo', pr.name);
  return jsonb_build_object('ok', true);
end $$;

create or replace function block_user(p_id uuid) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  insert into blocks (user_id, blocked_id) values (me(), p_id) on conflict do nothing;
  return jsonb_build_object('ok', true);
end $$;

create or replace function report_user(p_id uuid) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  insert into reports (serata_id, from_user, about_user) values ((cur_serata()).id, me(), p_id);
  return jsonb_build_object('ok', true);
end $$;

-- ---------- OSPITE: STATO COMPLETO (letto ogni pochi secondi) ------------
create or replace function guest_state() returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := me(); s serate := cur_serata(); c settings := cfg(); pr profiles; p partecipazioni; res jsonb;
begin
  perform sweep();
  select * into pr from profiles where id = u;
  select * into p from partecipazioni where serata_id = s.id and user_id = u;
  res := jsonb_build_object(
    'now', now(),
    'app_name', c.app_name,
    'rules', jsonb_build_object('cooldown_min', c.cooldown_min, 'answer_min', c.answer_min, 'pay_min', c.pay_min,
                                'da_ricevere', c.da_ricevere, 'price_cents', c.price_cents, 'gadget_every', c.gadget_every, 'tables', c.tables_count),
    'serata', case when s.id is null then null else jsonb_build_object('id', s.id, 'phase', phase_of(s), 'starts_at', s.starts_at,
                                'last_send_at', s.last_send_at, 'closes_at', s.closes_at) end,
    'profile', jsonb_build_object('name', pr.name, 'age', pr.age, 'sex', pr.sex, 'seek', pr.seek, 'me_traits', pr.me_traits,
                                'want_traits', pr.want_traits, 'bio', pr.bio, 'fav_drink', pr.fav_drink,
                                'complete', pr.rules_accepted_at is not null and pr.name <> '', 'photo_blocked', pr.photo_blocked,
                                'presenze', (select count(*) from partecipazioni where user_id = u)),
    'drinks', (select coalesce(jsonb_agg(name order by sort), '[]') from drinks where active),
    'bottles', (select coalesce(jsonb_agg(jsonb_build_object('name', name, 'price_cents', price_cents) order by sort), '[]') from bottles where active)
  );
  if p.id is null then return res || jsonb_build_object('part', null); end if;

  res := res || jsonb_build_object(
    'part', jsonb_build_object('table', p.table_no, 'code', p.code, 'per_se_used', p.per_se_used, 'per_se_where', p.per_se_where,
            'ricevere_left', p.ricevere_left, 'slot_left', p.slot_left, 'next_offer_at', p.next_offer_at,
            'gadget_n', p.gadget_n, 'gadget_given', p.gadget_given,
            'gadget_name', (select name from gadgets where n = p.gadget_n)),
    'buoni', buoni_of(p),
    'people', (select coalesce(jsonb_agg(x order by (x->>'pct')::int desc), '[]') from (
        select jsonb_build_object('id', o.id, 'name', o.name, 'age', o.age, 'table', op.table_no, 'pct', compat(pr, o),
               'fav', o.fav_drink, 'bio', o.bio, 'traits', o.me_traits) x
        from partecipazioni op join profiles o on o.id = op.user_id
        where op.serata_id = s.id and op.user_id <> u and interested(pr, o) and not is_blocked(u, o.id)) q),
    'tables', (select coalesce(jsonb_agg(distinct table_no), '[]') from partecipazioni where serata_id = s.id and table_no <> p.table_no),
    'incoming', (select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'from', f.name, 'table', fp.table_no, 'drink', o.drink, 'expires_at', o.expires_at) order by o.id), '[]')
        from offers o join profiles f on f.id = o.from_user
        left join partecipazioni fp on fp.serata_id = o.serata_id and fp.user_id = o.from_user
        where o.to_user = u and o.serata_id = s.id and o.status = 'attesa'),
    'to_pay', (select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'to', t.name, 'drink', o.drink, 'expires_at', o.expires_at,
                    'payment', (select y.id from payments y where y.offer_id = o.id and y.status in ('created','pending') order by y.created_at desc limit 1))), '[]')
        from offers o join profiles t on t.id = o.to_user
        where o.from_user = u and o.serata_id = s.id and o.status = 'attesa_pagamento'),
    'pending_payments', (select coalesce(jsonb_agg(y.id), '[]') from payments y
        where y.user_id = u and y.status = 'pending' and y.created_at > now() - interval '1 hour'),
    'movimenti', (select coalesce(jsonb_agg(m order by (m->>'id')::bigint desc), '[]') from (
        select jsonb_build_object('id', o.id, 'dir', case when o.from_user = u then 'out' else 'in' end,
               'other', case when o.from_user = u then t.name else f.name end,
               'other_table', case when o.from_user = u then tp.table_no else fp.table_no end,
               'drink', o.drink, 'status', o.status, 'kind', o.kind,
               'order_status', (select r.status from orders r where r.offer_id = o.id limit 1)) m
        from offers o join profiles f on f.id = o.from_user join profiles t on t.id = o.to_user
        left join partecipazioni fp on fp.serata_id = o.serata_id and fp.user_id = o.from_user
        left join partecipazioni tp on tp.serata_id = o.serata_id and tp.user_id = o.to_user
        where o.serata_id = s.id and (o.from_user = u or o.to_user = u)
        order by o.id desc limit 40) q),
    'per_se_order', (select jsonb_build_object('drink', r.drink, 'status', r.status) from orders r
        where r.serata_id = s.id and r.for_user = u and r.kind = 'per_se' limit 1),
    'bottle_incoming', (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'from', f.name, 'table', i.from_table, 'bottle', i.bottle,
                    'to_table', i.target_table, 'expires_at', i.expires_at)), '[]')
        from bottle_invites i join profiles f on f.id = i.from_user
        where i.serata_id = s.id and i.status = 'attesa' and (i.target_user = u or i.target_table = p.table_no)),
    'my_bottles', (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'bottle', i.bottle, 'status', i.status,
                    'target', coalesce(tu.name, 'tavolo ' || i.target_table), 'is_table', i.target_table is not null,
                    'accepted_by', ab.name, 'expires_at', i.expires_at) order by i.id desc), '[]')
        from bottle_invites i left join profiles tu on tu.id = i.target_user left join profiles ab on ab.id = i.accepted_by
        where i.serata_id = s.id and i.from_user = u),
    'photos', (select coalesce(jsonb_agg(jsonb_build_object('path', ph.path, 'hidden', ph.hidden) order by ph.id desc), '[]')
        from photos ph where ph.serata_id = s.id and ph.user_id = u)
  );
  return res;
end $$;

-- ---------- STAFF -------------------------------------------------------
create or replace function staff_state() returns jsonb language plpgsql security definer set search_path = public as $$
declare s serate := cur_serata(); r text := my_role(); res jsonb;
begin
  perform me();
  if r = 'guest' then raise exception 'Accesso riservato allo staff'; end if;
  perform sweep();
  res := jsonb_build_object('now', now(), 'role', r, 'app_name', (cfg()).app_name,
    'serata', case when s.id is null then null else jsonb_build_object('id', s.id, 'label', s.label, 'phase', phase_of(s),
               'starts_at', s.starts_at, 'last_send_at', s.last_send_at, 'closes_at', s.closes_at) end);
  if s.id is null then return res; end if;
  if r in ('bar','admin') then
    res := res || jsonb_build_object(
      'queue', (select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'table', o.table_no, 'drink', o.drink, 'kind', o.kind,
                 'status', o.status, 'for', fu.name, 'from', fr.name, 'at', o.created_at) order by o.id), '[]')
        from orders o left join profiles fu on fu.id = o.for_user left join profiles fr on fr.id = o.from_user
        where o.serata_id = s.id and o.status in ('coda','preparazione')),
      'bottles_to_serve', (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'bottle', i.bottle, 'table', i.from_table,
                 'from', f.name, 'guest', coalesce(ab.name, '') || case when i.target_table is not null then ' (tavolo ' || i.target_table || ')' else '' end,
                 'price_cents', b.price_cents) order by i.id), '[]')
        from bottle_invites i join profiles f on f.id = i.from_user left join profiles ab on ab.id = i.accepted_by
        left join bottles b on b.name = i.bottle
        where i.serata_id = s.id and i.status = 'accettato'),
      'drink_list', (select coalesce(jsonb_agg(name order by sort), '[]') from drinks where active));
  end if;
  if r in ('camerieri','admin') then
    res := res || jsonb_build_object(
      'ready', (select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'table', o.table_no, 'drink', o.drink, 'kind', o.kind,
                 'for', fu.name, 'from', fr.name) order by o.updated_at), '[]')
        from orders o left join profiles fu on fu.id = o.for_user left join profiles fr on fr.id = o.from_user
        where o.serata_id = s.id and o.status = 'pronto'),
      'bottle_notes', (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'bottle', i.bottle, 'table', i.from_table,
                 'guest', coalesce(ab.name, ''), 'guest_table', coalesce(i.target_table, ap.table_no)) order by i.id), '[]')
        from bottle_invites i left join profiles ab on ab.id = i.accepted_by
        left join partecipazioni ap on ap.serata_id = i.serata_id and ap.user_id = i.accepted_by
        where i.serata_id = s.id and i.status = 'servita'),
      'gadgets', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', pr.name, 'table', p.table_no,
                 'gadget', coalesce(g.name, 'Gadget n.' || p.gadget_n))), '[]')
        from partecipazioni p join profiles pr on pr.id = p.user_id left join gadgets g on g.n = p.gadget_n
        where p.serata_id = s.id and p.gadget_n is not null and not p.gadget_given));
  end if;
  if r in ('schermo','admin') then
    res := res || jsonb_build_object(
      'feed', (select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'a', a_name, 'b', b_name, 'at', created_at) order by id desc), '[]')
        from (select * from feed where serata_id = s.id order by id desc limit 8) f),
      'photos', (select coalesce(jsonb_agg(jsonb_build_object('id', ph.id, 'path', ph.path, 'by', pr.name) order by ph.id desc), '[]')
        from (select * from photos where serata_id = s.id and not hidden order by id desc limit 8) ph join profiles pr on pr.id = ph.user_id));
  end if;
  if r = 'admin' then
    res := res || jsonb_build_object(
      'stats', jsonb_build_object(
        'partecipanti', (select count(*) from partecipazioni where serata_id = s.id),
        'drink_accettati', (select count(*) from offers where serata_id = s.id and status = 'accettato'),
        'drink_rifiutati', (select count(*) from offers where serata_id = s.id and status in ('rifiutato','scaduto','annullato')),
        'drink_pagati', (select count(*) from offers where serata_id = s.id and status = 'accettato' and kind = 'pagato'),
        'per_se_tavolo', (select count(*) from partecipazioni where serata_id = s.id and per_se_where = 'tavolo'),
        'per_se_bancone', (select count(*) from partecipazioni where serata_id = s.id and per_se_where = 'bancone'),
        'slot_venduti', (select coalesce(sum(slot_bought), 0) from partecipazioni where serata_id = s.id),
        'incasso_cents', (select coalesce(sum(amount_cents), 0) from payments where serata_id = s.id and status = 'paid'),
        'buoni_ritirati', (select count(*) from redemptions r join partecipazioni p on p.id = r.partecipazione_id where p.serata_id = s.id),
        'bottiglie_servite', (select count(*) from bottle_invites where serata_id = s.id and status in ('servita','fatto'))),
      'all_photos', (select coalesce(jsonb_agg(jsonb_build_object('id', ph.id, 'path', ph.path, 'by', pr.name, 'user_id', ph.user_id,
                 'hidden', ph.hidden, 'blocked', pr.photo_blocked) order by ph.id desc), '[]')
        from photos ph join profiles pr on pr.id = ph.user_id where ph.serata_id = s.id),
      'drinks', (select jsonb_agg(jsonb_build_object('name', name, 'active', active) order by sort) from drinks),
      'bottles', (select jsonb_agg(jsonb_build_object('name', name, 'active', active) order by sort) from bottles),
      'reports', (select coalesce(jsonb_agg(jsonb_build_object('from', f.name, 'about', a.name, 'at', r.created_at) order by r.id desc), '[]')
        from reports r left join profiles f on f.id = r.from_user left join profiles a on a.id = r.about_user where r.serata_id = s.id),
      'staff', (select coalesce(jsonb_agg(jsonb_build_object('email', email, 'role', role) order by role), '[]') from profiles where role <> 'guest'),
      'settings', to_jsonb(cfg()));
  end if;
  return res;
end $$;

create or replace function staff_set_order(p_id bigint, p_status text) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform require_role('bar','camerieri');
  if p_status not in ('preparazione','pronto','consegnato') then raise exception 'Stato non valido'; end if;
  update orders set status = p_status, updated_at = now() where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function staff_lookup(p_code text) returns jsonb language plpgsql security definer set search_path = public as $$
declare p partecipazioni; pr profiles;
begin
  perform require_role('bar');
  select * into p from partecipazioni where code = upper(trim(p_code));
  if not found or p.serata_id <> (cur_serata()).id then raise exception 'Codice non valido per stasera'; end if;
  select * into pr from profiles where id = p.user_id;
  return jsonb_build_object('code', p.code, 'name', pr.name, 'table', p.table_no, 'buoni', buoni_of(p));
end $$;

create or replace function staff_redeem(p_code text, p_kind text, p_drink text) returns jsonb language plpgsql security definer set search_path = public as $$
declare p partecipazioni; b jsonb;
begin
  perform require_role('bar');
  select * into p from partecipazioni where code = upper(trim(p_code)) for update;
  if not found or p.serata_id <> (cur_serata()).id then raise exception 'Codice non valido per stasera'; end if;
  b := buoni_of(p);
  if p_kind = 'per_se' then
    if not (b->>'per_se')::boolean then raise exception 'Il drink per sé non è disponibile'; end if;
    update partecipazioni set per_se_used = true, per_se_where = 'bancone' where id = p.id;
  elsif p_kind = 'slot' then
    if (b->>'slots')::int < 1 then raise exception 'Nessuno slot extra da ritirare'; end if;
    update partecipazioni set slot_left = slot_left - 1 where id = p.id;
  else raise exception 'Tipo non valido'; end if;
  insert into redemptions (partecipazione_id, kind, drink, staff_id) values (p.id, p_kind, p_drink, auth.uid());
  return jsonb_build_object('ok', true);
end $$;

create or replace function staff_bottle_served(p_id bigint) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform require_role('bar');
  update bottle_invites set status = 'servita' where id = p_id and status = 'accettato';
  return jsonb_build_object('ok', true);
end $$;

create or replace function staff_bottle_done(p_id bigint) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform require_role('camerieri');
  update bottle_invites set status = 'fatto' where id = p_id and status = 'servita';
  return jsonb_build_object('ok', true);
end $$;

create or replace function staff_gadget_given(p_id uuid) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform require_role('camerieri');
  update partecipazioni set gadget_given = true where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- ADMIN -------------------------------------------------------
-- p_mode 'standard' = stasera 22:00 → 00:30 (ultimo invio) → 02:00
-- p_mode 'prova'    = da adesso, gioco di p_minutes minuti, poi 60 minuti di "dopo"
create or replace function admin_open_serata(p_mode text, p_minutes int default 60) returns jsonb language plpgsql security definer set search_path = public as $$
declare d date := (now() at time zone 'Europe/Rome')::date; st timestamptz; ls timestamptz; cl timestamptz;
begin
  perform require_role('admin');
  if p_mode = 'standard' then
    if (now() at time zone 'Europe/Rome')::time < time '06:00' then d := d - 1; end if;
    st := (d + time '22:00') at time zone 'Europe/Rome';
    ls := (d + 1 + time '00:31') at time zone 'Europe/Rome';
    cl := (d + 1 + time '02:00') at time zone 'Europe/Rome';
  else
    st := now(); ls := now() + make_interval(mins => greatest(5, coalesce(p_minutes, 60)));
    cl := ls + interval '60 minutes';
  end if;
  update serate set is_current = false where is_current;
  insert into serate (label, starts_at, last_send_at, closes_at) values
    (case when p_mode = 'standard' then 'Giovedì ' || to_char(d, 'DD/MM/YYYY') else 'Prova ' || to_char(now() at time zone 'Europe/Rome', 'DD/MM HH24:MI') end, st, ls, cl);
  return jsonb_build_object('ok', true);
end $$;

create or replace function admin_set_drink(p_name text, p_active boolean) returns jsonb language plpgsql security definer set search_path = public as $$
begin perform require_role('admin'); update drinks set active = p_active where name = p_name; return jsonb_build_object('ok', true); end $$;

create or replace function admin_set_bottle(p_name text, p_active boolean) returns jsonb language plpgsql security definer set search_path = public as $$
begin perform require_role('admin'); update bottles set active = p_active where name = p_name; return jsonb_build_object('ok', true); end $$;

create or replace function admin_hide_photo(p_id bigint) returns jsonb language plpgsql security definer set search_path = public as $$
begin perform require_role('admin'); update photos set hidden = true where id = p_id; return jsonb_build_object('ok', true); end $$;

create or replace function admin_block_photos(p_user uuid) returns jsonb language plpgsql security definer set search_path = public as $$
begin perform require_role('admin'); update profiles set photo_blocked = true where id = p_user;
  update photos set hidden = true where user_id = p_user; return jsonb_build_object('ok', true); end $$;

create or replace function admin_set_role(p_email text, p_role text) returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  perform require_role('admin');
  update profiles set role = p_role where lower(email) = lower(trim(p_email));
  get diagnostics n = row_count;
  if n = 0 then raise exception 'Nessun account con questa email: deve prima registrarsi'; end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function admin_set_app_name(p_name text) returns jsonb language plpgsql security definer set search_path = public as $$
begin perform require_role('admin'); update settings set app_name = left(trim(p_name), 30) where id = 1; return jsonb_build_object('ok', true); end $$;

-- ---------- PAGAMENTI (usati solo dalla funzione SumUp, con chiave di servizio) ---
create or replace function pay_prepare(p_user uuid, p_purpose text, p_qty int, p_offer bigint) returns jsonb language plpgsql security definer set search_path = public as $$
declare s serate := cur_serata(); c settings := cfg(); p partecipazioni; o offers; pid uuid; amt int; descr text; tn text;
begin
  select * into p from partecipazioni where serata_id = s.id and user_id = p_user;
  if not found then raise exception 'Prima entra nel gioco'; end if;
  if p_purpose = 'slot' then
    if phase_of(s) <> 'gioco' then raise exception 'Gli slot extra si comprano solo durante il gioco'; end if;
    if p_qty is null or p_qty < 1 or p_qty > 20 then raise exception 'Quantità non valida'; end if;
    amt := c.price_cents * p_qty;
    descr := 'Voucher monouso Giardino della Ninfa - ' || p_qty || case when p_qty = 1 then ' drink' else ' drink (slot extra)' end || ' - IVA 10% inclusa';
  elsif p_purpose = 'drink' then
    select * into o from offers where id = p_offer and from_user = p_user;
    if not found or o.status <> 'attesa_pagamento' or o.expires_at < now() then raise exception 'Questo drink non è più da pagare'; end if;
    select name into tn from profiles where id = o.to_user;
    p_qty := 1; amt := c.price_cents;
    descr := 'Voucher monouso Giardino della Ninfa - 1 drink (' || o.drink || ' per ' || tn || ') - IVA 10% inclusa';
  else raise exception 'Pagamento non valido'; end if;
  insert into payments (user_id, serata_id, purpose, qty, offer_id, amount_cents)
    values (p_user, s.id, p_purpose, p_qty, p_offer, amt) returning id into pid;
  return jsonb_build_object('id', pid, 'amount_cents', amt, 'description', descr);
end $$;

create or replace function pay_set_checkout(p_id uuid, p_checkout text) returns void language sql security definer set search_path = public as $$
  update payments set checkout_id = p_checkout, status = 'pending' where id = p_id and status = 'created'
$$;

create or replace function pay_get(p_id uuid) returns payments language sql security definer set search_path = public as $$
  select * from payments where id = p_id
$$;

create or replace function pay_mark(p_id uuid, p_paid boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare y payments; o offers; p partecipazioni; fn text; tn text;
begin
  select * into y from payments where id = p_id for update;
  if not found then raise exception 'Pagamento non trovato'; end if;
  if y.status = 'paid' then return jsonb_build_object('ok', true, 'already', true); end if;
  if not p_paid then update payments set status = 'failed' where id = y.id; return jsonb_build_object('ok', true, 'paid', false); end if;
  update payments set status = 'paid', paid_at = now() where id = y.id;
  if y.purpose = 'slot' then
    update partecipazioni set slot_left = slot_left + y.qty, slot_bought = slot_bought + y.qty
      where serata_id = y.serata_id and user_id = y.user_id;
  else
    select * into o from offers where id = y.offer_id for update;
    select * into p from partecipazioni where serata_id = o.serata_id and user_id = o.to_user;
    update offers set status = 'accettato', kind = 'pagato' where id = o.id;
    insert into orders (serata_id, table_no, drink, for_user, from_user, kind, offer_id)
      values (o.serata_id, p.table_no, o.drink, o.to_user, o.from_user, 'pagato', o.id);
    select name into fn from profiles where id = o.from_user;
    select name into tn from profiles where id = o.to_user;
    insert into feed (serata_id, kind, a_name, b_name) values (o.serata_id, 'drink', fn, tn);
  end if;
  return jsonb_build_object('ok', true, 'paid', true);
end $$;

-- ---------- PERMESSI SULLE FUNZIONI --------------------------------------
revoke execute on all functions in schema public from public, anon;
grant execute on function
  guest_state(), save_profile(jsonb), join_serata(int), offer_preview(uuid), offer_drink(uuid, text),
  answer_offer(bigint, boolean), order_per_se(text), bottle_invite(text, uuid, int), answer_bottle(bigint, boolean),
  add_photo(text), block_user(uuid), report_user(uuid),
  staff_state(), staff_set_order(bigint, text), staff_lookup(text), staff_redeem(text, text, text),
  staff_bottle_served(bigint), staff_bottle_done(bigint), staff_gadget_given(uuid),
  admin_open_serata(text, int), admin_set_drink(text, boolean), admin_set_bottle(text, boolean),
  admin_hide_photo(bigint), admin_block_photos(uuid), admin_set_role(text, text), admin_set_app_name(text)
to authenticated;
-- funzioni interne usate dalle precedenti
grant execute on function me(), my_role(), require_role(text[]), cur_serata(), phase_of(serate), cfg(), is_blocked(uuid, uuid),
  interested(profiles, profiles), compat(profiles, profiles), sweep(), my_part(), buoni_of(partecipazioni) to authenticated;
grant execute on function pay_prepare(uuid, text, int, bigint), pay_set_checkout(uuid, text), pay_get(uuid), pay_mark(uuid, boolean) to service_role;

-- ---------- FOTO: archivio "foto" (lettura pubblica, scrittura nella propria cartella) ---
do $$ begin
  if exists (select 1 from information_schema.schemata where schema_name = 'storage') then
    insert into storage.buckets (id, name, public) values ('foto', 'foto', true) on conflict (id) do nothing;
    drop policy if exists "foto: caricamento nella propria cartella" on storage.objects;
    create policy "foto: caricamento nella propria cartella" on storage.objects for insert to authenticated
      with check (bucket_id = 'foto' and (storage.foldername(name))[2] = auth.uid()::text);
  end if;
end $$;
