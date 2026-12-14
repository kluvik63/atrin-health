-- ============================================================
-- ATRIN LAB · v3 · Основная схема
-- Доступ: каждый пользователь видит и меняет только свои данные.
-- Каталог, правила приёма и акции видны всем, меняет только админ
-- (через панель Supabase или service_role, который обходит RLS).
-- ============================================================

-- ---------- Профиль (1:1 с auth.users) ----------
create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  phone text,
  name text,
  city text,
  consent_given_at timestamptz,
  created_at timestamptz not null default now(),
  last_active_at timestamptz not null default now(),
  app_version text default 'v3',
  -- заполняет магазин
  is_customer boolean not null default false,
  customer_since date,
  notes text
);

-- Профиль создаётся автоматически при первом входе по SMS
create function public.handle_new_user()
returns trigger
language plpgsql
security definer set search_path = ''
as $$
begin
  insert into public.profiles (id, phone) values (new.id, new.phone);
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Пользователь не может сам отметить себя покупателем или писать заметки магазина
create function public.protect_profile_admin_fields()
returns trigger
language plpgsql
as $$
begin
  if auth.role() = 'authenticated' then
    new.is_customer := old.is_customer;
    new.customer_since := old.customer_since;
    new.notes := old.notes;
    new.phone := old.phone;
  end if;
  return new;
end;
$$;

create trigger protect_profile_admin_fields
  before update on public.profiles
  for each row execute function public.protect_profile_admin_fields();

-- ---------- Дневник ----------
create table public.entries (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  date date not null,
  sleep_quality smallint check (sleep_quality between 0 and 10),
  energy smallint check (energy between 0 and 10),
  mood smallint check (mood between 0 and 10),
  stress smallint check (stress between 0 and 10),
  sleep_hours numeric(3,1),
  water smallint,
  steps integer,
  supplements text[] not null default '{}',
  habits text[] not null default '{}',
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (user_id, date)
);

create table public.events (
  id bigint generated always as identity primary key,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  event_type text not null,
  metadata jsonb not null default '{}',
  created_at timestamptz not null default now()
);
create index events_user_type_idx on public.events (user_id, event_type, created_at desc);

-- ---------- Каталог ----------
create table public.products (
  id text primary key,                         -- стабильный код, напр. 'd3k2'
  name text not null,
  description text,
  price_rub integer check (price_rub >= 0),
  image_url text,
  units_per_pack integer check (units_per_pack > 0),   -- капсул/стиков в упаковке
  unit_label text not null default 'капс.',
  daily_dose numeric(4,1) check (daily_dose > 0),      -- единиц в день
  course_days integer check (course_days > 0),
  intake_times text[] not null default '{}'
    check (intake_times <@ array['morning','day','evening']::text[]),
  with_food text not null default 'any' check (with_food in ('with','without','any')),
  intake_note text,                             -- короткая подсказка для памятки
  goals text[] not null default '{}',           -- 'immunity','gut','allergy',...
  has_sample boolean not null default false,
  stock_status text not null default 'in_stock'
    check (stock_status in ('in_stock','out_of_stock','preorder')),
  is_active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);

-- Правила совместимости (пара хранится в порядке product_a < product_b)
create table public.intake_rules (
  id bigint generated always as identity primary key,
  product_a text not null references public.products(id) on delete cascade,
  product_b text not null references public.products(id) on delete cascade,
  rule text not null check (rule in ('separate','avoid')),
  min_gap_hours smallint,
  note text not null,
  check (product_a < product_b),
  unique (product_a, product_b)
);

-- ---------- Что у пользователя сейчас на руках ----------
create table public.user_supplements (
  id bigint generated always as identity primary key,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  product_id text not null references public.products(id),
  started_on date not null default current_date,
  units_total integer not null check (units_total > 0),
  daily_dose numeric(4,1) not null check (daily_dose > 0),
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);
create index user_supplements_user_idx on public.user_supplements (user_id) where is_active;

-- Дата, когда закончится упаковка
create view public.supply_forecast
with (security_invoker = true) as
  select
    us.id,
    us.user_id,
    us.product_id,
    p.name as product_name,
    us.started_on,
    (us.started_on + floor(us.units_total / us.daily_dose)::int) as runs_out_on,
    (us.started_on + floor(us.units_total / us.daily_dose)::int) - current_date as days_left
  from public.user_supplements us
  join public.products p on p.id = us.product_id
  where us.is_active;

-- ---------- Заказы ----------
create table public.orders (
  id bigint generated always as identity primary key,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  status text not null default 'new'
    check (status in ('new','confirmed','paid','shipped','delivered','cancelled')),
  total_rub integer not null default 0,
  repeat_of bigint references public.orders(id),
  comment text,
  created_at timestamptz not null default now(),
  delivered_on date
);
create index orders_user_idx on public.orders (user_id, created_at desc);

create table public.order_items (
  order_id bigint not null references public.orders(id) on delete cascade,
  product_id text not null references public.products(id),
  qty integer not null check (qty > 0),
  price_rub integer not null check (price_rub >= 0),
  is_gift boolean not null default false,
  primary key (order_id, product_id, is_gift)
);

-- ---------- Акции: подарок за сумму ----------
create table public.promotions (
  id bigint generated always as identity primary key,
  kind text not null check (kind in ('gift_threshold')),
  title text not null,
  threshold_rub integer check (threshold_rub > 0),
  gift_product_id text references public.products(id),
  starts_on date,
  ends_on date,
  is_active boolean not null default true
);

-- ---------- Настройки напоминаний ----------
create table public.notification_prefs (
  user_id uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  days_before smallint not null default 4 check (days_before between 1 and 14),
  push_enabled boolean not null default true,
  telegram_chat_id text,
  intake_reminders boolean not null default false,
  updated_at timestamptz not null default now()
);

-- ============================================================
-- RLS
-- ============================================================
alter table public.profiles           enable row level security;
alter table public.entries            enable row level security;
alter table public.events             enable row level security;
alter table public.products           enable row level security;
alter table public.intake_rules       enable row level security;
alter table public.user_supplements   enable row level security;
alter table public.orders             enable row level security;
alter table public.order_items        enable row level security;
alter table public.promotions         enable row level security;
alter table public.notification_prefs enable row level security;

-- Свои данные
create policy "own profile read"   on public.profiles for select to authenticated using ((select auth.uid()) = id);
create policy "own profile update" on public.profiles for update to authenticated using ((select auth.uid()) = id) with check ((select auth.uid()) = id);

create policy "own entries" on public.entries for all to authenticated
  using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);

create policy "own events insert" on public.events for insert to authenticated
  with check ((select auth.uid()) = user_id);

create policy "own supplements" on public.user_supplements for all to authenticated
  using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);

create policy "own prefs" on public.notification_prefs for all to authenticated
  using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);

-- Заказы: читать свои, создавать новые. Статус и суммы меняет только магазин.
create policy "own orders read"   on public.orders for select to authenticated using ((select auth.uid()) = user_id);
create policy "own orders create" on public.orders for insert to authenticated
  with check ((select auth.uid()) = user_id and status = 'new');

create policy "own order items read" on public.order_items for select to authenticated
  using (exists (select 1 from public.orders o where o.id = order_id and o.user_id = (select auth.uid())));
create policy "own order items create" on public.order_items for insert to authenticated
  with check (exists (select 1 from public.orders o
                      where o.id = order_id and o.user_id = (select auth.uid()) and o.status = 'new'));

-- Общие справочники: только чтение
create policy "catalog read"   on public.products     for select to anon, authenticated using (is_active);
create policy "rules read"     on public.intake_rules for select to anon, authenticated using (true);
create policy "promos read"    on public.promotions   for select to anon, authenticated
  using (is_active and (starts_on is null or starts_on <= current_date) and (ends_on is null or ends_on >= current_date));
