-- Estoque com vários aparelhos ao mesmo tempo.
-- Antes cada aparelho gravava o saldo que ele calculou, e uma baixa podia apagar a outra.
-- Agora o aparelho manda só a diferença ("tira 10", "soma 400") e a conta é feita aqui, uma de cada vez.
-- Não muda nenhum saldo ao ser rodado. Pode ser rodado de novo sem problema.
-- As funções rodam com a permissão de quem chamou: valem as mesmas regras de cada perfil (e a trava da gerente).

-- p_itens: {"300ml": -45, "5L": -2}. p_tipo vazio = não registra em movimentos (excluir/editar pedido).
-- Devolve os saldos novos: {"300ml": 3390, "5L": 972}
create or replace function public.mover_estoque(p_itens jsonb, p_tipo text default null, p_obs text default null, p_data text default null, p_hora text default null)
returns jsonb language plpgsql set search_path = '' as $$
declare
  r record;
  saldo integer;
  saldos jsonb := '{}'::jsonb;
begin
  -- sempre na mesma ordem, para dois pedidos ao mesmo tempo não travarem um ao outro
  for r in select key as tam, value::integer as dif from jsonb_each_text(p_itens) where value::integer <> 0 order by key loop
    insert into public.estoque as e (tam, qty) values (r.tam, greatest(0, r.dif))
      on conflict (tam) do update set qty = greatest(0, coalesce(e.qty, 0) + r.dif)
      returning e.qty into saldo;
    if p_tipo is not null then
      insert into public.movimentos (tipo, tam, qtd, obs, data, hora) values (p_tipo, r.tam, abs(r.dif), p_obs, p_data, p_hora);
    end if;
    saldos := saldos || jsonb_build_object(r.tam, saldo);
  end loop;
  return saldos;
end $$;

-- Ajuste manual (contagem): o saldo passa a ser o informado, e a diferença sai do saldo real do banco.
create or replace function public.ajustar_estoque(p_tam text, p_saldo integer, p_obs text default null, p_data text default null, p_hora text default null)
returns integer language plpgsql set search_path = '' as $$
declare antes integer;
begin
  if public.papel() <> 'admin' then
    raise exception 'Só o administrador pode ajustar o estoque.' using errcode = '42501';
  end if;
  if p_saldo is null or p_saldo < 0 then
    raise exception 'Saldo inválido.' using errcode = '22023';
  end if;
  insert into public.estoque (tam, qty) values (p_tam, 0) on conflict (tam) do nothing;
  select coalesce(qty, 0) into antes from public.estoque where tam = p_tam for update;
  update public.estoque set qty = p_saldo where tam = p_tam;
  insert into public.movimentos (tipo, tam, qtd, obs, data, hora) values ('ajuste', p_tam, p_saldo - antes, p_obs, p_data, p_hora);
  return p_saldo - antes;
end $$;

-- Entrada de Materiais: soma no estoque uma vez só, mesmo que dois aparelhos toquem em "Somar no estoque".
-- Devolve os saldos novos, ou {} se essa entrada já tinha sido somada.
create or replace function public.somar_entrada_estoque(p_id bigint, p_tam text)
returns jsonb language plpgsql set search_path = '' as $$
declare e record;
begin
  update public.entradas_materiais set no_estoque = true
    where id = p_id and not no_estoque and coalesce(unidade, 'un') = 'un'
    returning qtd, fornecedor, data, hora into e;
  if not found then return '{}'::jsonb; end if;
  return public.mover_estoque(jsonb_build_object(p_tam, round(e.qtd)::integer), 'entrada',
    'Entrada de material' || coalesce(' — ' || nullif(e.fornecedor, ''), ''), e.data, e.hora);
end $$;

revoke execute on function public.mover_estoque(jsonb, text, text, text, text), public.ajustar_estoque(text, integer, text, text, text), public.somar_entrada_estoque(bigint, text) from public, anon;
grant execute on function public.mover_estoque(jsonb, text, text, text, text), public.ajustar_estoque(text, integer, text, text, text), public.somar_entrada_estoque(bigint, text) to authenticated, service_role;

-- Para desfazer (só depois de voltar a versão anterior do sistema):
-- drop function public.somar_entrada_estoque(bigint, text), public.ajustar_estoque(text, integer, text, text, text), public.mover_estoque(jsonb, text, text, text, text);
