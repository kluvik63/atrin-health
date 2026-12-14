# ATRIN LAB · приложение для покупателей (v3)

PWA на React + Vite, база Supabase, хостинг Vercel.
Прошлая версия (v2, один index.html) и её инструкции: `docs/README-v2.md`.

## Запуск

```bash
npm install
npm run dev      # разработка, http://localhost:5173
npm run build    # сборка в dist/
```

Настройки и тексты: `public/config.js` (ключи Supabase, бренд, списки добавок и привычек).

## Деплой на Vercel

Настройки сборки заданы в `vercel.json` (Vite, `npm run build`, папка `dist`), менять их в панели Vercel не нужно.

## База данных

Миграции лежат в `supabase/migrations/`. Применяются по порядку
(Supabase CLI: `supabase db push`, либо вручную в SQL Editor).

- Каждый пользователь видит только свои данные (RLS по `auth.uid()`).
- Каталог (`products`), правила приёма (`intake_rules`) и акции (`promotions`) видны всем, меняет их только магазин через панель Supabase.
- Отметить клиента покупателем, сменить статус заказа — тоже только через панель (service_role).

`supabase/legacy-*.sql` — схема и отчёты v2, оставлены для справки. Новая схема их заменяет.
