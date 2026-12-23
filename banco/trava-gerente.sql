-- Trava da gerente: ela consulta, cria registros novos e marca a entrega dos pedidos.
-- Editar o que já foi salvo, excluir e tudo de pagamento/cobrança: só o administrador.
-- Rotinas do servidor (baixa automática, lembretes) não têm perfil "gerente" e seguem normais.
-- Pode ser rodado de novo sem problema.

create or replace function public.trava_gerente_exclui() returns trigger
language plpgsql set search_path = '' as $$
begin
  if public.papel() = 'gerente' then
    raise exception 'Só o administrador pode excluir dados.' using errcode = '42501';
  end if;
  return old;
end $$;

-- Mantém o valor antigo de toda coluna que não está na lista do gatilho.
-- Não dá erro de propósito: várias telas regravam a linha inteira ao marcar uma coisa só.
create or replace function public.trava_gerente_edita() returns trigger
language plpgsql set search_path = '' as $$
declare livres jsonb;
begin
  if public.papel() = 'gerente' then
    select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) into livres
      from jsonb_each(to_jsonb(new)) e where e.key = any (tg_argv);
    return jsonb_populate_record(old, livres);
  end if;
  return new;
end $$;

-- Registro novo da gerente nasce em aberto (menos brinde/propaganda/perda, que não têm cobrança).
create or replace function public.trava_gerente_cria() returns trigger
language plpgsql set search_path = '' as $$
declare j jsonb := to_jsonb(new);
begin
  if public.papel() = 'gerente' and coalesce((j->>'pago')::boolean, false) and not coalesce((j->>'brinde')::boolean, false) then
    return jsonb_populate_record(new, '{"pago":false}'::jsonb || case when j ? 'valor_pago' then '{"valor_pago":0}'::jsonb else '{}'::jsonb end);
  end if;
  return new;
end $$;

-- Tabelas de cobrança: a gerente não cria nada nelas.
create or replace function public.trava_gerente_cobranca() returns trigger
language plpgsql set search_path = '' as $$
begin
  if public.papel() = 'gerente' then
    raise exception 'Só o administrador pode mexer em cobrança.' using errcode = '42501';
  end if;
  return new;
end $$;

do $$
declare
  t text;
  livres jsonb := '{
    "pedidos": ["entregue","hora_entrega","foto","obs"],
    "compras_laranja": ["conferido"],
    "notas": ["feita"],
    "entradas_materiais": ["no_estoque"],
    "clientes": [], "boletos": [], "compras_cartao": [], "pagamentos_semanais": [], "pagamentos_colaborador": [],
    "fornecedores_laranja": [], "custos_op": [], "colaboradores": [], "movimentos": [], "est_minimos": [],
    "cobrancas": [], "cobrancas_datas": [], "cobranca_envios": [], "cobranca_config": [], "cobranca_lembretes": [],
    "acompanhamento_semanal": [], "acompanhamento_marcados": []
  }';
begin
  for t in select distinct tablename from pg_policies
           where schemaname = 'public' and cmd = 'ALL' and qual like '%gerente%' loop
    execute format('create or replace trigger trava_gerente_exclui before delete on public.%I for each row execute function public.trava_gerente_exclui()', t);
  end loop;
  for t in select jsonb_object_keys(livres) loop
    execute format('create or replace trigger trava_gerente_edita before update on public.%I for each row execute function public.trava_gerente_edita(%s)', t,
      (select coalesce(string_agg(quote_literal(x), ','), '') from jsonb_array_elements_text(livres -> t) x));
  end loop;
  foreach t in array array['pedidos','boletos','compras_laranja'] loop
    execute format('create or replace trigger trava_gerente_cria before insert on public.%I for each row execute function public.trava_gerente_cria()', t);
  end loop;
  foreach t in array array['cobrancas','cobrancas_datas','cobranca_envios','cobranca_config','cobranca_lembretes','acompanhamento_semanal','acompanhamento_marcados'] loop
    execute format('create or replace trigger trava_gerente_cobranca before insert on public.%I for each row execute function public.trava_gerente_cobranca()', t);
  end loop;
end $$;

-- bling_tokens guarda listas do sistema: a gerente só grava a linha 2 (ordem da rota).
-- As outras são datas de cobrança (3), custos de produção (4) e extras de cobrança (5).
create or replace trigger trava_gerente_edita before update on public.bling_tokens
  for each row when (old.id <> 2) execute function public.trava_gerente_edita();

-- app_kv: a gerente só grava a lista de sabores e a reserva de códigos de barras
-- (o resto é taxa, residual, imposto, diaristas e mensalistas).
create or replace trigger trava_gerente_edita before update on public.app_kv
  for each row when (old.chave not in ('slj_sabores_comp','slj_ean_standby')) execute function public.trava_gerente_edita();

-- Para desfazer:
-- drop function public.trava_gerente_exclui(), public.trava_gerente_edita(), public.trava_gerente_cria(), public.trava_gerente_cobranca() cascade;
