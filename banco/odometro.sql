-- Odômetro do carro de entrega: um número ao sair e outro ao voltar, uma linha por dia.
-- Entregador lança e corrige só hoje e ontem; gerente consulta; administrador faz tudo.
-- Pode ser rodado de novo sem problema.

create table if not exists public.odometro (
  data date primary key,
  saida integer check (saida between 1 and 9999999),
  chegada integer check (chegada between 1 and 9999999),
  hora_saida timestamptz,
  hora_chegada timestamptz,
  constraint odometro_chegada_maior check (chegada >= saida)
);

-- A hora é a do servidor, na primeira vez que o número entra; corrigir o número não muda a hora.
create or replace function public.odometro_hora() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    new.hora_saida := old.hora_saida;
    new.hora_chegada := old.hora_chegada;
  else
    new.hora_saida := null;
    new.hora_chegada := null;
  end if;
  new.hora_saida := case when new.saida is null then null else coalesce(new.hora_saida, now()) end;
  new.hora_chegada := case when new.chegada is null then null else coalesce(new.hora_chegada, now()) end;
  return new;
end $$;
create or replace trigger odometro_hora before insert or update on public.odometro
  for each row execute function public.odometro_hora();

alter table public.odometro enable row level security;
revoke all on public.odometro from anon, authenticated;
grant select, insert, update, delete on public.odometro to authenticated;

drop policy if exists admin_tudo on public.odometro;
create policy admin_tudo on public.odometro for all to authenticated
  using (public.papel() = 'admin') with check (public.papel() = 'admin');
drop policy if exists gerente_le on public.odometro;
create policy gerente_le on public.odometro for select to authenticated using (public.papel() = 'gerente');
drop policy if exists entregador_le on public.odometro;
create policy entregador_le on public.odometro for select to authenticated using (public.papel() = 'entregador');
drop policy if exists entregador_lanca on public.odometro;
create policy entregador_lanca on public.odometro for insert to authenticated
  with check (public.papel() = 'entregador' and data between (now() at time zone 'America/Sao_Paulo')::date - 1 and (now() at time zone 'America/Sao_Paulo')::date);
drop policy if exists entregador_corrige on public.odometro;
create policy entregador_corrige on public.odometro for update to authenticated
  using (public.papel() = 'entregador' and data between (now() at time zone 'America/Sao_Paulo')::date - 1 and (now() at time zone 'America/Sao_Paulo')::date)
  with check (public.papel() = 'entregador' and data between (now() at time zone 'America/Sao_Paulo')::date - 1 and (now() at time zone 'America/Sao_Paulo')::date);

-- Para desfazer:
-- drop table public.odometro; drop function public.odometro_hora();
