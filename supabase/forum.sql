-- Senin Yapay Zekan - mini forum (Supabase)
-- Yeni tablolar: forum_rooms, forum_topics, forum_replies, forum_reports
-- Mevcut tablolara dokunmaz. 2026-12-02'de Supabase'e uygulandi. Geri almak icin dosyanin sonundaki "GERI ALMA" bolumune bak.

-- 1) Odalar (herkes okur, sadece yonetici SQL ile ekler)
create table public.forum_rooms (
  id text primary key check (id ~ '^[a-z0-9-]{2,40}$'),
  title text not null check (char_length(title) <= 60),
  description text not null default '' check (char_length(description) <= 200),
  sort int not null default 0
);
alter table public.forum_rooms enable row level security;
create policy "oda: herkes okur" on public.forum_rooms for select to anon, authenticated using (true);
grant select on public.forum_rooms to anon, authenticated;

insert into public.forum_rooms (id, title, description, sort) values
  ('tanisalim', 'Tanışalım', 'Kendini tanıt, ne yaptığını ve neyle ilgilendiğini yaz. Buradaki herkes bir zamanlar yeniydi.', 1),
  ('yeni-baslayanlar', 'Yeni Başlayanlar', 'Nereden başlayacağını bilmiyorsan buradan başla. Her soru sorulabilir.', 2),
  ('video-yapanlar', 'Video Yapanlar', 'Yapay zekâ ile video, hikâye ve içerik üretenler. Takıldığın yeri sor, işini göster.', 3),
  ('site-yapanlar', 'Site ve Uygulama Yapanlar', 'Yapay zekâ ile site, uygulama ve araç yapanlar için.', 4),
  ('is-kurma', 'Kendi İşini Kuranlar', 'Kendi işini kurmaya çalışanlar: fikirler, denemeler, başarılar ve başarısızlıklar.', 5);

-- 2) Konular
create table public.forum_topics (
  id bigint generated always as identity primary key,
  room_id text not null references public.forum_rooms(id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  author text not null default '',
  title text not null check (char_length(btrim(title)) between 3 and 120),
  body text not null check (char_length(btrim(body)) between 2 and 3000),
  hidden boolean not null default false,
  reply_count int not null default 0,
  last_activity timestamptz not null default now(),
  created_at timestamptz not null default now()
);
create index forum_topics_room_idx on public.forum_topics (room_id, last_activity desc);
alter table public.forum_topics enable row level security;
create policy "konu: herkes okur" on public.forum_topics for select to anon, authenticated using (hidden = false);
create policy "konu: giris yapan yazar" on public.forum_topics for insert to authenticated with check (user_id = auth.uid());
create policy "konu: sahibi siler" on public.forum_topics for delete to authenticated using (user_id = auth.uid());
create policy "konu: admin gorur" on public.forum_topics for select to authenticated using (public.is_admin());
create policy "konu: admin gunceller" on public.forum_topics for update to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "konu: admin siler" on public.forum_topics for delete to authenticated using (public.is_admin());

-- 3) Cevaplar
create table public.forum_replies (
  id bigint generated always as identity primary key,
  topic_id bigint not null references public.forum_topics(id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  author text not null default '',
  body text not null check (char_length(btrim(body)) between 2 and 2000),
  hidden boolean not null default false,
  created_at timestamptz not null default now()
);
create index forum_replies_topic_idx on public.forum_replies (topic_id, created_at);
alter table public.forum_replies enable row level security;
create policy "cevap: herkes okur" on public.forum_replies for select to anon, authenticated using (hidden = false);
create policy "cevap: giris yapan yazar" on public.forum_replies for insert to authenticated with check (user_id = auth.uid());
create policy "cevap: sahibi siler" on public.forum_replies for delete to authenticated using (user_id = auth.uid());
create policy "cevap: admin gorur" on public.forum_replies for select to authenticated using (public.is_admin());
create policy "cevap: admin gunceller" on public.forum_replies for update to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "cevap: admin siler" on public.forum_replies for delete to authenticated using (public.is_admin());

-- Yazarken: kullanici ve ad sunucuda belirlenir (baskasi adina yazilamaz), gizli baslamaz, hiz siniri
create function public.forum_konu_hazirla() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.user_id := auth.uid();
  new.hidden := false;
  new.reply_count := 0;
  new.last_activity := now();
  new.author := coalesce(nullif((select name from public.profiles where id = auth.uid()), ''), 'Kullan' || chr(305) || 'c' || chr(305));
  if not public.is_admin() and (select count(*) from public.forum_topics
      where user_id = auth.uid() and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'cok_hizli';
  end if;
  return new;
end; $$;
create trigger forum_konu_hazirla before insert on public.forum_topics
  for each row execute function public.forum_konu_hazirla();

create function public.forum_cevap_hazirla() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.user_id := auth.uid();
  new.hidden := false;
  new.author := coalesce(nullif((select name from public.profiles where id = auth.uid()), ''), 'Kullan' || chr(305) || 'c' || chr(305));
  if not exists (select 1 from public.forum_topics where id = new.topic_id and hidden = false) then
    raise exception 'konu_yok';
  end if;
  if not public.is_admin() and (select count(*) from public.forum_replies
      where user_id = auth.uid() and created_at > now() - interval '1 hour') >= 30 then
    raise exception 'cok_hizli';
  end if;
  return new;
end; $$;
create trigger forum_cevap_hazirla before insert on public.forum_replies
  for each row execute function public.forum_cevap_hazirla();

-- Cevap sayisi ve son hareket zamani
create function public.forum_cevap_say() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    update public.forum_topics set reply_count = reply_count + 1, last_activity = now() where id = new.topic_id;
    return new;
  else
    update public.forum_topics set reply_count = greatest(reply_count - 1, 0) where id = old.topic_id;
    return old;
  end if;
end; $$;
create trigger forum_cevap_say after insert or delete on public.forum_replies
  for each row execute function public.forum_cevap_say();

-- 4) Sikayetler (kisi basi bir icerik icin bir kez; 3 sikayette icerik gizlenir)
create table public.forum_reports (
  id bigint generated always as identity primary key,
  topic_id bigint references public.forum_topics(id) on delete cascade,
  reply_id bigint references public.forum_replies(id) on delete cascade,
  reporter uuid not null default auth.uid() references auth.users(id) on delete cascade,
  reason text not null default '' check (char_length(reason) <= 300),
  created_at timestamptz not null default now(),
  check ((topic_id is null) <> (reply_id is null)),
  unique (topic_id, reporter),
  unique (reply_id, reporter)
);
alter table public.forum_reports enable row level security;
create policy "forum sikayet: giris yapan bildirir" on public.forum_reports for insert to authenticated with check (reporter = auth.uid());
create policy "forum sikayet: admin gorur" on public.forum_reports for select to authenticated using (public.is_admin());
create policy "forum sikayet: admin siler" on public.forum_reports for delete to authenticated using (public.is_admin());

create function public.forum_sikayet_say() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.topic_id is not null and (select count(*) from public.forum_reports where topic_id = new.topic_id) >= 3 then
    update public.forum_topics set hidden = true where id = new.topic_id;
  end if;
  if new.reply_id is not null and (select count(*) from public.forum_reports where reply_id = new.reply_id) >= 3 then
    update public.forum_replies set hidden = true where id = new.reply_id;
  end if;
  return new;
end; $$;
create trigger forum_sikayet_say after insert on public.forum_reports
  for each row execute function public.forum_sikayet_say();

-- Tablo izinleri (RLS kurallari yine gecerli)
grant select on public.forum_topics, public.forum_replies to anon;
grant select, insert, delete on public.forum_topics, public.forum_replies to authenticated;
grant update (hidden) on public.forum_topics, public.forum_replies to authenticated;
grant select, insert, delete on public.forum_reports to authenticated;
revoke all on public.forum_reports from anon;
revoke execute on function public.forum_konu_hazirla(), public.forum_cevap_hazirla(), public.forum_cevap_say(), public.forum_sikayet_say() from public, anon, authenticated;

-- GERI ALMA (forumu tamamen kaldirmak istersen):
-- drop table if exists public.forum_reports, public.forum_replies, public.forum_topics, public.forum_rooms cascade;
-- drop function if exists public.forum_konu_hazirla(), public.forum_cevap_hazirla(), public.forum_cevap_say(), public.forum_sikayet_say();
