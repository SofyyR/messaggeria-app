-- =====================================================================
--  EROS · pagamenti SumUp direttamente dal database
--  Da incollare nel SQL Editor di Supabase e premere "Run" (dopo schema.sql).
--  Sostituisce la Edge Function "sumup": non serve più.
-- =====================================================================

create extension if not exists http with schema extensions;

-- chiamata a SumUp con la chiave segreta conservata nel Vault di Supabase
create or replace function sumup_call(p_method text, p_path text, p_body jsonb)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare k text; r extensions.http_response; body jsonb;
begin
  select decrypted_secret into k from vault.decrypted_secrets where name = 'sumup_api_key' limit 1;
  if k is null or k = '' then raise exception 'Pagamenti non ancora configurati'; end if;
  begin perform extensions.http_set_curlopt('CURLOPT_TIMEOUT_MS', '15000'); exception when others then null; end;
  r := extensions.http((
         p_method::extensions.http_method,
         'https://api.sumup.com/v0.1' || p_path,
         array[extensions.http_header('Authorization', 'Bearer ' || k)],
         'application/json',
         case when p_body is null then null else p_body::text end
       )::extensions.http_request);
  begin body := nullif(r.content, '')::jsonb; exception when others then body := jsonb_build_object('raw', left(r.content, 300)); end;
  return jsonb_build_object('status', r.status, 'body', body);
end $$;

-- crea il pagamento e restituisce l'indirizzo della pagina SumUp
create or replace function pay_create(p_purpose text, p_qty int, p_offer bigint, p_return_url text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := me(); prep jsonb; merchant text; res jsonb; chk jsonb; pid uuid;
begin
  if p_return_url is null or not (p_return_url like 'https://%' or p_return_url like 'http://localhost%') then raise exception 'Indirizzo di ritorno non valido'; end if;
  select decrypted_secret into merchant from vault.decrypted_secrets where name = 'sumup_merchant_code' limit 1;
  if merchant is null or merchant = '' then raise exception 'Pagamenti non ancora configurati'; end if;
  prep := pay_prepare(u, p_purpose, p_qty, p_offer);
  pid := (prep->>'id')::uuid;
  res := sumup_call('POST', '/checkouts', jsonb_build_object(
    'checkout_reference', pid::text,
    'amount', round((prep->>'amount_cents')::numeric / 100, 2),
    'currency', 'EUR',
    'merchant_code', merchant,
    'description', prep->>'description',
    'hosted_checkout', jsonb_build_object('enabled', true),
    'redirect_url', p_return_url || '?paid=' || pid::text));
  chk := res->'body';
  if (res->>'status')::int not between 200 and 299 or chk->>'hosted_checkout_url' is null then
    raise exception 'SumUp non ha accettato il pagamento: %',
      coalesce(chk->>'message', chk->>'error_message', chk->>'error_code', chk->>'raw', res->>'status');
  end if;
  perform pay_set_checkout(pid, chk->>'id');
  return jsonb_build_object('payment_id', pid, 'url', chk->>'hosted_checkout_url');
end $$;

-- controlla su SumUp se il pagamento è andato a buon fine e attiva drink o slot
create or replace function pay_verify(p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := me(); y payments; res jsonb; st text;
begin
  select * into y from payments where id = p_id and user_id = u;
  if not found then raise exception 'Pagamento non trovato'; end if;
  if y.status = 'paid' then return jsonb_build_object('status', 'paid'); end if;
  if y.checkout_id is null then return jsonb_build_object('status', y.status); end if;
  res := sumup_call('GET', '/checkouts/' || y.checkout_id, null);
  st := res->'body'->>'status';
  if st = 'PAID' then perform pay_mark(y.id, true); return jsonb_build_object('status', 'paid'); end if;
  if st in ('FAILED', 'EXPIRED') then perform pay_mark(y.id, false); return jsonb_build_object('status', 'failed'); end if;
  return jsonb_build_object('status', 'pending');
end $$;

revoke execute on function sumup_call(text, text, jsonb) from public, anon, authenticated;
revoke execute on function pay_create(text, int, bigint, text), pay_verify(uuid) from public, anon;
grant execute on function pay_create(text, int, bigint, text), pay_verify(uuid) to authenticated;
