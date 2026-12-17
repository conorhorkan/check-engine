-- Poll Chess.com for every registered player every 5 minutes, and keep the
-- event log short. The secret is random per project and lives only in Vault.
create extension if not exists pg_cron;
create extension if not exists pg_net;

do $$
begin
  if not exists (select 1 from vault.secrets where name = 'ce_cron_secret') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'ce_cron_secret');
  end if;
end $$;

-- Replace <project-ref> with your project's ref before applying.
select cron.schedule(
  'check-engine-poll',
  '*/5 * * * *',
  $cron$
  select net.http_post(
    url := 'https://<project-ref>.supabase.co/functions/v1/check-engine-poll',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-ce-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'ce_cron_secret')
    ),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000
  );
  $cron$
);

select cron.schedule(
  'check-engine-events-trim',
  '17 4 * * *',
  $cron$ delete from public.ce_events where created_at < now() - interval '30 days'; $cron$
);
