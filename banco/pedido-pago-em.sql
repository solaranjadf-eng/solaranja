-- Dia e hora em que o pedido foi marcado como pago, à mão, pela baixa automática ou pelo comprovante.
-- O banco preenche sozinho, então nenhuma tela ou rotina precisa gravar a data.
alter table public.pedidos add column pago_em timestamptz;

-- Pagos antes disto: só os do comprovante têm data guardada. Os outros ficam sem data.
update public.pedidos p set pago_em = e.pago_em
  from (select x.id, max(c.pago_em) pago_em
          from public.cobranca_envios c, jsonb_array_elements_text(c.pedidos_ids) x(id)
         where c.status = 'whatsapp' and c.pago_em is not null group by x.id) e
 where p.id::text = e.id and p.pago and p.pago_auto;

create function public.marcar_pago_em() returns trigger
language plpgsql set search_path = '' as $$
begin
  if not coalesce(new.pago, false) then
    new.pago_em := null;
  elsif tg_op = 'UPDATE' and coalesce(old.pago, false) then
    new.pago_em := old.pago_em;
  else
    new.pago_em := now();
  end if;
  return new;
end $$;
-- "zz": roda depois da trava da gerente, que pode desfazer o "pago"
create trigger zz_marcar_pago_em before insert or update on public.pedidos
  for each row execute function public.marcar_pago_em();
revoke all on function public.marcar_pago_em() from public, anon, authenticated;

-- Para desfazer:
-- drop function public.marcar_pago_em() cascade; alter table public.pedidos drop column pago_em;
