-- KFZ-Arbeitsplatz – Cloud-Datenbank für Supabase (kostenloser Tarif)
-- Einmal im Supabase-Dashboard unter „SQL Editor“ einfügen und auf „Run“ klicken.
-- Die Datei kann gefahrlos erneut ausgeführt werden.
--
-- Aufbau
--   teams       Fachlehrer-Team; Beitritt nur mit Einladungscode
--   mitglieder  wer zu welchem Team gehört
--   eintraege   gemeinsame Daten (Stoffverteilung, To-dos, Termine, Pinnwand, Lehrplan, Material …)
--               Neuere Änderung gewinnt (Spalte upd). Gelöscht wird nur markiert (geloescht).
--               privat_von gesetzt = nur für diese Person sichtbar (z. B. private To-dos)
--   profil      persönliche Daten je Person (Stundenplan, Klingelzeiten, Einstellungen) – für alle eigenen Geräte
--
-- Sicherheit: Row Level Security. Ohne Mitgliedschaft sieht niemand etwas, auch wer sich registriert hat.

create table if not exists public.teams (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (char_length(name) between 1 and 80),
  code        text not null unique default upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10)),
  erstellt_von uuid not null default auth.uid() references auth.users(id) on delete cascade,
  erstellt    timestamptz not null default now()
);

create table if not exists public.mitglieder (
  team_id  uuid not null references public.teams(id) on delete cascade,
  user_id  uuid not null references auth.users(id) on delete cascade,
  name     text not null default '' check (char_length(name) <= 80),
  rolle    text not null default 'mitglied' check (rolle in ('admin', 'mitglied')),
  seit     timestamptz not null default now(),
  primary key (team_id, user_id)
);

create table if not exists public.eintraege (
  team_id       uuid not null references public.teams(id) on delete cascade,
  sammlung      text not null check (sammlung ~ '^[a-z]{2,20}$'),
  id            text not null check (char_length(id) between 1 and 60),
  daten         jsonb not null default '{}' check (pg_column_size(daten) < 200000),
  upd           bigint not null,
  geloescht     boolean not null default false,
  privat_von    uuid references auth.users(id) on delete cascade,
  geaendert_von uuid default auth.uid(),
  server_zeit   timestamptz not null default clock_timestamp(),
  primary key (team_id, sammlung, id)
);
create index if not exists eintraege_abgleich on public.eintraege (team_id, server_zeit);

create table if not exists public.profil (
  user_id     uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  daten       jsonb not null default '{}' check (pg_column_size(daten) < 2000000),
  upd         bigint not null default 0,
  server_zeit timestamptz not null default clock_timestamp()
);

-- Neuere Änderung gewinnt: ältere Stände (kleineres upd) überschreiben nichts.
-- server_zeit ist die Uhr des Servers und dient den Geräten als Abgleich-Marke.
create or replace function public.nur_neuere() returns trigger language plpgsql as $$
begin
  if tg_op = 'UPDATE' and new.upd < old.upd then
    return old;   -- verworfen, alter Stand bleibt
  end if;
  new.server_zeit := clock_timestamp();
  if tg_table_name = 'eintraege' then new.geaendert_von := auth.uid(); end if;
  return new;
end $$;
drop trigger if exists eintraege_neuere on public.eintraege;
create trigger eintraege_neuere before insert or update on public.eintraege for each row execute function public.nur_neuere();
drop trigger if exists profil_neuere on public.profil;
create trigger profil_neuere before insert or update on public.profil for each row execute function public.nur_neuere();

-- Ist die angemeldete Person Mitglied? (security definer, damit die Regel selbst nicht an RLS hängt)
create or replace function public.ist_mitglied(t uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from mitglieder where team_id = t and user_id = auth.uid())
$$;
create or replace function public.ist_admin(t uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from mitglieder where team_id = t and user_id = auth.uid() and rolle = 'admin')
$$;

-- Team anlegen: die Person wird Admin
create or replace function public.team_anlegen(p_name text, p_anzeigename text) returns public.teams
language plpgsql security definer set search_path = public as $$
declare t teams;
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  insert into teams (name, erstellt_von) values (trim(p_name), auth.uid()) returning * into t;
  insert into mitglieder (team_id, user_id, name, rolle) values (t.id, auth.uid(), coalesce(trim(p_anzeigename), ''), 'admin');
  return t;
end $$;

-- Mit Einladungscode beitreten
create or replace function public.team_beitreten(p_code text, p_anzeigename text) returns public.teams
language plpgsql security definer set search_path = public as $$
declare t teams;
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  select * into t from teams where code = upper(trim(p_code));
  if not found then raise exception 'Einladungscode unbekannt'; end if;
  insert into mitglieder (team_id, user_id, name) values (t.id, auth.uid(), coalesce(trim(p_anzeigename), ''))
    on conflict (team_id, user_id) do update set name = excluded.name;
  return t;
end $$;

-- Neuen Einladungscode erzeugen (nur Admin), z. B. wenn der alte weitergegeben wurde
create or replace function public.code_erneuern(p_team uuid) returns text
language plpgsql security definer set search_path = public as $$
declare c text := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
begin
  if not ist_admin(p_team) then raise exception 'Nur für Admins'; end if;
  update teams set code = c where id = p_team;
  return c;
end $$;

alter table public.teams      enable row level security;
alter table public.mitglieder enable row level security;
alter table public.eintraege  enable row level security;
alter table public.profil     enable row level security;

drop policy if exists teams_lesen on public.teams;
create policy teams_lesen on public.teams for select using (ist_mitglied(id));
drop policy if exists teams_umbenennen on public.teams;
create policy teams_umbenennen on public.teams for update using (ist_admin(id)) with check (ist_admin(id));

drop policy if exists mitglieder_lesen on public.mitglieder;
create policy mitglieder_lesen on public.mitglieder for select using (ist_mitglied(team_id));
drop policy if exists mitglieder_name on public.mitglieder;
create policy mitglieder_name on public.mitglieder for update using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists mitglieder_austreten on public.mitglieder;
create policy mitglieder_austreten on public.mitglieder for delete using (user_id = auth.uid() or ist_admin(team_id));

drop policy if exists eintraege_lesen on public.eintraege;
create policy eintraege_lesen on public.eintraege for select
  using (ist_mitglied(team_id) and (privat_von is null or privat_von = auth.uid()));
drop policy if exists eintraege_anlegen on public.eintraege;
create policy eintraege_anlegen on public.eintraege for insert
  with check (ist_mitglied(team_id) and (privat_von is null or privat_von = auth.uid()));
drop policy if exists eintraege_aendern on public.eintraege;
create policy eintraege_aendern on public.eintraege for update
  using (ist_mitglied(team_id) and (privat_von is null or privat_von = auth.uid()))
  with check (ist_mitglied(team_id) and (privat_von is null or privat_von = auth.uid()));
-- kein Löschen von Zeilen: gelöscht wird über geloescht = true, damit es alle Geräte mitbekommen

drop policy if exists profil_eigenes on public.profil;
create policy profil_eigenes on public.profil for all using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Supabase gibt neuen Tabellen alle Rechte; hier nur das Nötige
revoke all on public.teams, public.mitglieder, public.eintraege, public.profil from anon, authenticated;
grant usage on schema public to anon, authenticated;
grant select, update (name) on public.teams to authenticated;
grant select, delete, update (name) on public.mitglieder to authenticated;
grant select, insert, update on public.eintraege to authenticated;
grant select, insert, update on public.profil to authenticated;
grant execute on function public.team_anlegen(text, text), public.team_beitreten(text, text), public.code_erneuern(uuid) to authenticated;
revoke execute on function public.team_anlegen(text, text), public.team_beitreten(text, text), public.code_erneuern(uuid) from anon, public;

-- ---------------------------------------------------------------------------------------------
-- Arbeitsmaterial: Dateispeicher (Supabase Storage), privat.
-- Jede Datei liegt unter <team_id>/<name>; lesen und schreiben darf nur, wer im Team ist.
-- Höchstens 20 MB pro Datei (der kostenlose Tarif hat 1 GB Speicher insgesamt).
insert into storage.buckets (id, name, public, file_size_limit)
  values ('material', 'material', false, 20971520)
  on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit;

create or replace function public.mein_team_ordner(pfad text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from mitglieder where user_id = auth.uid() and team_id::text = split_part(pfad, '/', 1))
$$;

drop policy if exists material_lesen on storage.objects;
create policy material_lesen on storage.objects for select to authenticated
  using (bucket_id = 'material' and public.mein_team_ordner(name));
drop policy if exists material_hochladen on storage.objects;
create policy material_hochladen on storage.objects for insert to authenticated
  with check (bucket_id = 'material' and public.mein_team_ordner(name));
drop policy if exists material_ersetzen on storage.objects;
create policy material_ersetzen on storage.objects for update to authenticated
  using (bucket_id = 'material' and public.mein_team_ordner(name))
  with check (bucket_id = 'material' and public.mein_team_ordner(name));
drop policy if exists material_loeschen on storage.objects;
create policy material_loeschen on storage.objects for delete to authenticated
  using (bucket_id = 'material' and public.mein_team_ordner(name));

-- ---------------------------------------------------------------------------------------------
-- Schritt 3: WebUntis über den Server und Push-Erinnerungen bei geschlossener App
--
--   push_abos       Geräte, die Push-Mitteilungen bekommen (jede Person nur die eigenen)
--   system          interne Werte (Push-Schlüssel, Geheimnis für den Minuten-Takt) – nur für den Server lesbar
--   kalender_cache  zuletzt abgerufener WebUntis-Kalender je Person – nur für den Server
--   push_gesendet   welche Erinnerung schon geschickt wurde (damit keine doppelt kommt)
create table if not exists public.push_abos (
  endpoint  text primary key check (endpoint ~ '^https://'),
  user_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  p256dh    text not null,
  auth      text not null,
  geraet    text not null default '' check (char_length(geraet) <= 120),
  erstellt  timestamptz not null default now()
);
create table if not exists public.system (schluessel text primary key, wert text not null);
create table if not exists public.kalender_cache (
  user_id uuid primary key references auth.users(id) on delete cascade,
  ics text not null, url text not null default '', stand timestamptz not null default now()
);
create table if not exists public.push_gesendet (
  user_id uuid not null references auth.users(id) on delete cascade,
  id text not null, zeit timestamptz not null default now(),
  primary key (user_id, id)
);
alter table public.push_abos enable row level security;
alter table public.system enable row level security;          -- keine Regeln = nur der Server (service role)
alter table public.kalender_cache enable row level security;
alter table public.push_gesendet enable row level security;
drop policy if exists push_eigene on public.push_abos;
create policy push_eigene on public.push_abos for all using (user_id = auth.uid()) with check (user_id = auth.uid());
revoke all on public.push_abos, public.system, public.kalender_cache, public.push_gesendet from anon, authenticated;
grant select, insert, update, delete on public.push_abos to authenticated;

-- Geheimnis, mit dem der Minuten-Takt sich beim Server-Programm ausweist (wird hier erzeugt, verlässt die Datenbank nicht)
insert into public.system (schluessel, wert) values ('cron_geheim', replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''))
  on conflict (schluessel) do nothing;

-- Öffentlicher Push-Schlüssel für die App (der private bleibt in der Tabelle system)
create or replace function public.push_schluessel() returns text
language sql stable security definer set search_path = public as $$
  select wert from system where schluessel = 'vapid_public'
$$;
grant execute on function public.push_schluessel() to authenticated;

-- Minuten-Takt: ruft jede Minute das Server-Programm „erinnerungen“ auf
create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron with schema pg_catalog;   -- so verlangt es Supabase
select cron.schedule('kfz-erinnerungen', '* * * * *', $cron$
  select net.http_post(
    url := 'https://qlisonjvnkxkmvfmvywt.supabase.co/functions/v1/erinnerungen',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron', (select wert from public.system where schluessel = 'cron_geheim')),
    body := '{}'::jsonb,
    timeout_milliseconds := 20000)
$cron$);
-- Aufräumen: gesendete Erinnerungen nach zwei Tagen vergessen, alte Ergebnisse des Takts löschen
select cron.schedule('kfz-aufraeumen', '17 3 * * *', $cron$
  delete from public.push_gesendet where zeit < now() - interval '2 days';
  delete from net._http_response where created < now() - interval '1 day';
$cron$);

-- ---------------------------------------------------------------------------------------------
-- Zugriff der Server-Programme ohne Server-Schlüssel (neue Supabase-Projekte geben den alten
-- service_role-Schlüssel nicht mehr zuverlässig mit). Das Programm „erinnerungen“ benutzt den
-- öffentlichen Schlüssel und diese Funktionen; sie arbeiten nur mit dem richtigen Takt-Geheimnis.
create or replace function public.takt_pruefen(p_geheim text) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if p_geheim is null or p_geheim is distinct from (select wert from system where schluessel = 'cron_geheim') then
    raise exception 'Takt-Geheimnis falsch';
  end if;
end $$;

-- Alles, was der Takt braucht: Push-Schlüssel und je Person mit eingeschalteten Geräten Profil, Kalender, Geräte
create or replace function public.takt_daten(p_geheim text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform takt_pruefen(p_geheim);
  return jsonb_build_object(
    'vapid_public', (select wert from system where schluessel = 'vapid_public'),
    'vapid_private', (select wert from system where schluessel = 'vapid_private'),
    'personen', coalesce((
      select jsonb_agg(jsonb_build_object('user_id', a.user_id, 'daten', coalesce(p.daten, '{}'::jsonb),
               'ics', k.ics, 'ics_url', k.url, 'ics_stand', k.stand, 'geraete', a.geraete))
      from (select user_id, jsonb_agg(jsonb_build_object('endpoint', endpoint, 'p256dh', p256dh, 'auth', auth)) as geraete
            from push_abos group by user_id) a
      left join profil p on p.user_id = a.user_id
      left join kalender_cache k on k.user_id = a.user_id), '[]'::jsonb));
end $$;

create or replace function public.takt_schluessel(p_geheim text, p_public text, p_private text) returns text
language plpgsql security definer set search_path = public as $$
begin
  perform takt_pruefen(p_geheim);
  insert into system (schluessel, wert) values ('vapid_public', p_public), ('vapid_private', p_private) on conflict (schluessel) do nothing;
  return (select wert from system where schluessel = 'vapid_public');
end $$;

-- true = Erinnerung war noch nicht geschickt (und ist jetzt vermerkt)
create or replace function public.takt_gesendet(p_geheim text, p_user uuid, p_id text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform takt_pruefen(p_geheim);
  insert into push_gesendet (user_id, id) values (p_user, p_id) on conflict do nothing;
  return found;
end $$;

create or replace function public.takt_kalender(p_geheim text, p_user uuid, p_ics text, p_url text) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform takt_pruefen(p_geheim);
  insert into kalender_cache (user_id, ics, url, stand) values (p_user, p_ics, p_url, now())
    on conflict (user_id) do update set ics = excluded.ics, url = excluded.url, stand = excluded.stand;
end $$;

create or replace function public.takt_geraet_weg(p_geheim text, p_endpoint text) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform takt_pruefen(p_geheim);
  delete from push_abos where endpoint = p_endpoint;
end $$;

revoke execute on function public.takt_pruefen(text), public.takt_daten(text), public.takt_schluessel(text, text, text),
  public.takt_gesendet(text, uuid, text), public.takt_kalender(text, uuid, text, text), public.takt_geraet_weg(text, text) from public;
grant execute on function public.takt_daten(text), public.takt_schluessel(text, text, text), public.takt_gesendet(text, uuid, text),
  public.takt_kalender(text, uuid, text, text), public.takt_geraet_weg(text, text) to anon, authenticated;

-- „webuntis“ speichert den Kalender mit der Anmeldung der Person selbst (statt mit Server-Schlüssel)
grant select, insert, update on public.kalender_cache to authenticated;
drop policy if exists kalender_eigen on public.kalender_cache;
create policy kalender_eigen on public.kalender_cache for all using (user_id = auth.uid()) with check (user_id = auth.uid());

-- ---------------------------------------------------------------------------------------------
-- Schritt 4: Fächer getrennt teilen
-- Jedes Fach hat im Team eigene Mitglieder (z. B. EDV nur mit einer bestimmten Lehrperson).
-- Einträge eines Fachs (Spalte fach) sieht nur, wer in diesem Fach aktiv ist. Einträge ohne Fach
-- (Pinnwand, Termine ohne Fach, Personen …) sieht weiterhin das ganze Team, private nur die Person selbst.
--   Beitreten: Wer ein Fach als Erste/r teilt, ist sofort drin. Danach nur auf Einladung eines Mitglieds
--   (oder mit einer Anfrage, die ein Mitglied annimmt).
create table if not exists public.fach_mitglieder (
  team_id        uuid not null references public.teams(id) on delete cascade,
  fach           text not null check (fach ~ '^[A-Za-z0-9_-]{1,20}$'),
  user_id        uuid not null references auth.users(id) on delete cascade,
  aktiv          boolean not null default false,   -- false = Anfrage (eingeladen_von leer) oder Einladung
  eingeladen_von uuid references auth.users(id) on delete set null,
  seit           timestamptz not null default now(),
  primary key (team_id, fach, user_id)
);
alter table public.fach_mitglieder enable row level security;
revoke all on public.fach_mitglieder from anon, authenticated;
grant select on public.fach_mitglieder to authenticated;
drop policy if exists fach_mitglieder_lesen on public.fach_mitglieder;
create policy fach_mitglieder_lesen on public.fach_mitglieder for select using (ist_mitglied(team_id));

alter table public.eintraege add column if not exists fach text;
create index if not exists eintraege_fach on public.eintraege (team_id, fach);

-- Ist die angemeldete Person im Fach aktiv? (kein Fach = ganzes Team)
create or replace function public.im_fach(t uuid, f text) returns boolean
language sql stable security definer set search_path = public as $$
  select f is null or f = '' or exists (select 1 from fach_mitglieder where team_id = t and fach = f and user_id = auth.uid() and aktiv)
$$;

-- Fach teilen / Einladung annehmen. Ergebnis: 'aktiv' oder 'wartet' (Anfrage gestellt)
create or replace function public.fach_beitreten(p_team uuid, p_fach text) returns text
language plpgsql security definer set search_path = public as $$
declare r fach_mitglieder;
begin
  if not ist_mitglied(p_team) then raise exception 'Nicht im Team'; end if;
  select * into r from fach_mitglieder where team_id = p_team and fach = p_fach and user_id = auth.uid();
  if found and r.aktiv then return 'aktiv'; end if;
  if (found and r.eingeladen_von is not null)
     or not exists (select 1 from fach_mitglieder where team_id = p_team and fach = p_fach and aktiv) then
    insert into fach_mitglieder (team_id, fach, user_id, aktiv) values (p_team, p_fach, auth.uid(), true)
      on conflict (team_id, fach, user_id) do update set aktiv = true, seit = now();
    return 'aktiv';
  end if;
  insert into fach_mitglieder (team_id, fach, user_id, aktiv) values (p_team, p_fach, auth.uid(), false) on conflict do nothing;
  return 'wartet';
end $$;

-- Eine Person aus dem Team ins Fach einladen bzw. ihre Anfrage annehmen (nur wer selbst im Fach ist)
create or replace function public.fach_einladen(p_team uuid, p_fach text, p_user uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from fach_mitglieder where team_id = p_team and fach = p_fach and user_id = auth.uid() and aktiv) then
    raise exception 'Nur wer selbst in diesem Fach ist, kann einladen'; end if;
  if not exists (select 1 from mitglieder where team_id = p_team and user_id = p_user) then raise exception 'Diese Person ist nicht im Team'; end if;
  insert into fach_mitglieder (team_id, fach, user_id, aktiv, eingeladen_von) values (p_team, p_fach, p_user, false, auth.uid())
    on conflict (team_id, fach, user_id) do update set eingeladen_von = auth.uid() where not fach_mitglieder.aktiv;
end $$;

-- Fach verlassen (sich selbst) oder eine Person entfernen (wer im Fach ist)
create or replace function public.fach_entfernen(p_team uuid, p_fach text, p_user uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_user <> auth.uid() and not exists (select 1 from fach_mitglieder where team_id = p_team and fach = p_fach and user_id = auth.uid() and aktiv) then
    raise exception 'Nur wer selbst in diesem Fach ist, kann andere entfernen'; end if;
  delete from fach_mitglieder where team_id = p_team and fach = p_fach and user_id = p_user;
end $$;
revoke execute on function public.fach_beitreten(uuid, text), public.fach_einladen(uuid, text, uuid), public.fach_entfernen(uuid, text, uuid) from public, anon;
grant execute on function public.fach_beitreten(uuid, text), public.fach_einladen(uuid, text, uuid), public.fach_entfernen(uuid, text, uuid) to authenticated;

-- Wer das Team verlässt, verlässt auch alle Fächer
create or replace function public.faecher_beim_austritt() returns trigger language plpgsql security definer set search_path = public as $$
begin delete from fach_mitglieder where team_id = old.team_id and user_id = old.user_id; return old; end $$;
drop trigger if exists mitglied_weg on public.mitglieder;
create trigger mitglied_weg after delete on public.mitglieder for each row execute function public.faecher_beim_austritt();

-- Zugriffsregeln für Einträge: zusätzlich zum Team muss man im Fach sein
drop policy if exists eintraege_lesen on public.eintraege;
create policy eintraege_lesen on public.eintraege for select
  using (ist_mitglied(team_id) and (privat_von = auth.uid() or (privat_von is null and im_fach(team_id, fach))));
drop policy if exists eintraege_anlegen on public.eintraege;
create policy eintraege_anlegen on public.eintraege for insert
  with check (ist_mitglied(team_id) and (privat_von = auth.uid() or (privat_von is null and im_fach(team_id, fach))));
drop policy if exists eintraege_aendern on public.eintraege;
create policy eintraege_aendern on public.eintraege for update
  using (ist_mitglied(team_id) and (privat_von = auth.uid() or (privat_von is null and im_fach(team_id, fach))))
  with check (ist_mitglied(team_id) and (privat_von = auth.uid() or (privat_von is null and im_fach(team_id, fach))));

-- Einmalig: bestehende Einträge ihrem Fach zuordnen; Mitglied eines Fachs wird, wer darin schon etwas geändert hat
do $$
begin
  if not exists (select 1 from public.system where schluessel = 'faecher_getrennt') then
    alter table public.eintraege disable trigger eintraege_neuere;   -- „geändert von“ und Zeitstempel unverändert lassen
    update public.eintraege set fach = daten->>'fach' where fach is null and coalesce(daten->>'fach', '') <> '';
    update public.eintraege m set fach = l.daten->>'fach' from public.eintraege l
      where m.sammlung = 'material' and m.fach is null and l.team_id = m.team_id and l.sammlung = 'lehrplan'
        and l.id = m.daten->>'lehrplanId' and coalesce(l.daten->>'fach', '') <> '';
    insert into public.fach_mitglieder (team_id, fach, user_id, aktiv)
      select distinct e.team_id, e.fach, e.geaendert_von, true from public.eintraege e
      join public.mitglieder m on m.team_id = e.team_id and m.user_id = e.geaendert_von
      where e.fach is not null and e.privat_von is null and e.fach ~ '^[A-Za-z0-9_-]{1,20}$'
      on conflict do nothing;
    alter table public.eintraege enable trigger eintraege_neuere;
    insert into public.system (schluessel, wert) values ('faecher_getrennt', now()::text);
  end if;
end $$;

-- Dateien: <team>/f-<Fach>/… nur für das Fach, <team>/u-<Person>/… nur für die Person, alte Pfade fürs ganze Team
create or replace function public.mein_material(pfad text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when not public.mein_team_ordner(pfad) then false
    when split_part(pfad, '/', 2) like 'f-%' then public.im_fach(split_part(pfad, '/', 1)::uuid, substr(split_part(pfad, '/', 2), 3))
    when split_part(pfad, '/', 2) like 'u-%' then substr(split_part(pfad, '/', 2), 3) = auth.uid()::text
    else true end
$$;
drop policy if exists material_lesen on storage.objects;
create policy material_lesen on storage.objects for select to authenticated
  using (bucket_id = 'material' and public.mein_material(name));
drop policy if exists material_hochladen on storage.objects;
create policy material_hochladen on storage.objects for insert to authenticated
  with check (bucket_id = 'material' and public.mein_material(name));
drop policy if exists material_ersetzen on storage.objects;
create policy material_ersetzen on storage.objects for update to authenticated
  using (bucket_id = 'material' and public.mein_material(name))
  with check (bucket_id = 'material' and public.mein_material(name));
drop policy if exists material_loeschen on storage.objects;
create policy material_loeschen on storage.objects for delete to authenticated
  using (bucket_id = 'material' and public.mein_material(name));
