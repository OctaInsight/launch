-- Newsletter sign-up with first name, last name and username (forms on watershield, mindthegap and cloudearthi.com).
-- Same logic as before: only the email decides.
--  * The email already has an Octa account -> that account gets the newsletter; nothing else in it changes.
--  * No account with that email -> a new account is created with the given first name, last name and username.
-- The username is used only for a new account. It must be 3-30 letters, digits, dots, hyphens or underscores, and
-- free; otherwise the function stops with 'invalid username' or 'username taken' and nothing is saved.
-- p_name (one field for the whole name) still works for older forms. Existing newsletter access is never overwritten.

drop function if exists public.newsletter_subscribe(text, text, text, text, text);

create function public.newsletter_subscribe(p_email text, p_consent_text text, p_source text default 'watershield',
  p_name text default null, p_language text default 'en', p_first_name text default null, p_last_name text default null,
  p_username text default null)
 returns text language plpgsql security definer set search_path to ''
as $function$
declare
  em text := lower(trim(coalesce(p_email, '')));
  src text := lower(coalesce(nullif(trim(p_source), ''), 'watershield'));
  app text;
  nm text := nullif(left(trim(coalesce(p_name, '')), 200), '');
  fn text := nullif(left(trim(coalesce(p_first_name, '')), 100), '');
  ln text := nullif(left(trim(coalesce(p_last_name, '')), 100), '');
  wanted text := nullif(trim(coalesce(p_username, '')), '');
  acc uuid; base text; un text; n int;
begin
  if em !~ '^[^@\s]+@[^@\s]+\.[^@\s]{2,}$' or char_length(em) > 254 then
    raise exception 'invalid email' using errcode = '22023';
  end if;
  if coalesce(trim(p_consent_text), '') = '' then
    raise exception 'consent required' using errcode = '22023';
  end if;
  if src !~ '^[a-z0-9_]{1,28}$' then raise exception 'invalid source' using errcode = '22023'; end if;
  app := 'newsletter_' || src;
  if not exists (select 1 from public."User_apps" where id = app and status = 'service') then
    raise exception 'unknown newsletter' using errcode = '22023';
  end if;

  select id into acc from public."User_accounts" where email = em;
  if acc is null then
    -- names: separate fields first, else split the single name field (last word = last name)
    if fn is null and ln is null and nm is not null then
      fn := left(case when nm ~ '\s' then regexp_replace(nm, '\s+\S+$', '') else nm end, 100);
      ln := left(case when nm ~ '\s' then substring(nm from '\S+$') end, 100);
    end if;
    if wanted is not null then
      if wanted !~ '^[A-Za-z0-9._-]{3,30}$' then raise exception 'invalid username' using errcode = '22023'; end if;
      if exists (select 1 from public."User_accounts" where lower(username) = lower(wanted)) then
        raise exception 'username taken' using errcode = '22023';
      end if;
      un := wanted;
    else
      base := left(lower(regexp_replace(split_part(em, '@', 1), '[^A-Za-z0-9._-]', '', 'g')), 30);
      if char_length(base) < 3 then base := base || '_news'; end if;
      un := base; n := 1;
      while exists (select 1 from public."User_accounts" where lower(username) = lower(un)) loop
        n := n + 1; un := base || n;
      end loop;
    end if;
    insert into public."User_accounts"(email, username, password_hash, first_name, last_name, registered_from)
    values (em, un, extensions.crypt(encode(extensions.gen_random_bytes(18), 'hex'), extensions.gen_salt('bf', 4)),
            fn, ln, left(app, 60))
    on conflict do nothing
    returning id into acc;
    if acc is null then
      select id into acc from public."User_accounts" where email = em;
      if acc is null then raise exception 'username taken' using errcode = '22023'; end if;
    end if;
    insert into public."User_usage"(user_id, app_id, event) values (acc, app, 'register');
  end if;

  -- grant access to receive the newsletter; never overwrite an existing access row
  insert into public."User_app_access"(user_id, app_id, status) values (acc, app, 'granted')
  on conflict (user_id, app_id) do nothing;

  -- consent record: the first consent is kept, the latest is added
  insert into public."User_profiles"(user_id, family, data)
  values (acc, 'cloudearthi', jsonb_build_object(app, jsonb_build_object('consent_text', left(p_consent_text, 500), 'consented_at', now(), 'language', left(coalesce(p_language, 'en'), 10))))
  on conflict (user_id, family) do update
    set data = public."User_profiles".data || jsonb_build_object(app,
          coalesce(public."User_profiles".data->app, '{}'::jsonb) || jsonb_build_object('last_consent_text', left(p_consent_text, 500), 'last_consented_at', now())),
        updated_at = now();

  return 'ok';
end $function$;

revoke all on function public.newsletter_subscribe(text, text, text, text, text, text, text, text) from public;
grant execute on function public.newsletter_subscribe(text, text, text, text, text, text, text, text) to anon, authenticated, service_role;
