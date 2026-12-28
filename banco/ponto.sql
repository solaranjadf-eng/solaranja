-- Ponto dos funcionários: registro auxiliar de entrada e saída, com a hora do servidor.
-- Não é registro eletrônico oficial (REP) da Portaria MTP 671/2021: o oficial é a folha anotada à mão.
-- Marcação e observação só entram pelas funções abaixo e nunca mudam nem são apagadas.
-- Pode ser rodado de novo sem problema.

create table if not exists public.ponto_funcionarios (
  id bigint generated always as identity primary key,
  nome text not null check (length(btrim(nome)) between 2 and 80),
  papel text not null check (papel in ('entregador','estoquista','gerente')),
  horario text not null default '' check (length(horario) <= 120),
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);
-- Um login por funcionário: é o login que diz quem está batendo o ponto.
create unique index if not exists ponto_um_por_login on public.ponto_funcionarios (papel) where ativo;

create table if not exists public.ponto_marcacoes (
  id bigint primary key,
  funcionario_id bigint not null references public.ponto_funcionarios (id),
  nome text not null,
  tipo text not null check (tipo in ('entrada','saida_intervalo','volta_intervalo','saida')),
  quando timestamptz not null,
  usuario uuid not null,
  hash_anterior text not null,
  hash text not null
);
create index if not exists ponto_marcacoes_busca on public.ponto_marcacoes (funcionario_id, quando);

create table if not exists public.ponto_observacoes (
  id bigint generated always as identity primary key,
  funcionario_id bigint not null references public.ponto_funcionarios (id),
  data date not null,
  texto text not null check (length(btrim(texto)) between 2 and 300),
  autor text not null,
  quando timestamptz not null default now()
);

create or replace function public.ponto_nao_muda() returns trigger
language plpgsql set search_path = '' as $$
begin
  raise exception 'O ponto não pode ser alterado nem apagado.' using errcode = '42501';
end $$;
create or replace trigger ponto_nao_muda before update or delete on public.ponto_marcacoes
  for each row execute function public.ponto_nao_muda();
create or replace trigger ponto_nao_limpa before truncate on public.ponto_marcacoes
  for each statement execute function public.ponto_nao_muda();
create or replace trigger ponto_nao_muda before update or delete on public.ponto_observacoes
  for each row execute function public.ponto_nao_muda();
create or replace trigger ponto_nao_limpa before truncate on public.ponto_observacoes
  for each statement execute function public.ponto_nao_muda();

-- Bate o ponto de quem está logado. Cada marcação leva o código da anterior: se uma sumir ou mudar, a conta não fecha.
create or replace function public.ponto_bater(p_tipo text) returns public.ponto_marcacoes
language plpgsql security definer set search_path = '' as $$
declare f public.ponto_funcionarios; ult public.ponto_marcacoes; r public.ponto_marcacoes;
begin
  select * into f from public.ponto_funcionarios where ativo and papel = public.papel();
  if auth.uid() is null or f.id is null then
    raise exception 'Este login não tem ponto liberado.' using errcode = '42501';
  end if;
  if p_tipo is null or p_tipo not in ('entrada','saida_intervalo','volta_intervalo','saida') then
    raise exception 'Tipo de marcação inválido.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(6712021);
  -- Toque repetido em menos de 1 minuto devolve a marcação que já existe
  select * into r from public.ponto_marcacoes
    where funcionario_id = f.id and tipo = p_tipo and quando > clock_timestamp() - interval '1 minute'
    order by id desc limit 1;
  if r.id is not null then return r; end if;
  select * into ult from public.ponto_marcacoes order by id desc limit 1;
  r.id := coalesce(ult.id, 0) + 1;
  r.funcionario_id := f.id;
  r.nome := f.nome;
  r.tipo := p_tipo;
  r.quando := date_trunc('second', clock_timestamp());
  r.usuario := auth.uid();
  r.hash_anterior := coalesce(ult.hash, '');
  r.hash := public.ponto_hash(r);
  insert into public.ponto_marcacoes select r.*;
  return r;
end $$;

create or replace function public.ponto_hash(m public.ponto_marcacoes) returns text
language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(concat_ws('|', m.id, m.funcionario_id, m.nome, m.tipo,
    extract(epoch from m.quando)::bigint, m.usuario, m.hash_anterior), 'UTF8')), 'hex')
$$;

-- Confere todas as marcações; devolve o número da primeira com problema, ou nada se está tudo certo.
create or replace function public.ponto_conferir() returns bigint
language sql stable set search_path = '' as $$
  select min(id) from (
    select m.id, m.hash is distinct from public.ponto_hash(m)
      or m.hash_anterior <> coalesce(lag(m.hash) over (order by m.id), '')
      or m.id <> row_number() over (order by m.id) as ruim
    from public.ponto_marcacoes m) x where ruim
$$;

-- Esqueceu de bater ou errou: fica uma observação ao lado, a marcação original não muda.
create or replace function public.ponto_anotar(p_funcionario bigint, p_data date, p_texto text) returns void
language plpgsql security definer set search_path = '' as $$
declare f public.ponto_funcionarios;
begin
  select * into f from public.ponto_funcionarios where id = p_funcionario;
  if auth.uid() is null or f.id is null or not (public.papel() = 'admin' or (f.ativo and f.papel = public.papel())) then
    raise exception 'Sem permissão para anotar.' using errcode = '42501';
  end if;
  if p_data is null or p_data > (now() at time zone 'America/Sao_Paulo')::date then
    raise exception 'Data inválida.' using errcode = '22023';
  end if;
  insert into public.ponto_observacoes (funcionario_id, data, texto, autor)
    values (f.id, p_data, btrim(p_texto), case when public.papel() = 'admin' then 'Administrador' else f.nome end);
end $$;

alter table public.ponto_funcionarios enable row level security;
alter table public.ponto_marcacoes enable row level security;
alter table public.ponto_observacoes enable row level security;
revoke all on public.ponto_funcionarios, public.ponto_marcacoes, public.ponto_observacoes from anon, authenticated;
grant select on public.ponto_funcionarios, public.ponto_marcacoes, public.ponto_observacoes to authenticated;
grant insert, update on public.ponto_funcionarios to authenticated;

drop policy if exists admin_le on public.ponto_funcionarios;
create policy admin_le on public.ponto_funcionarios for select to authenticated using (public.papel() = 'admin');
drop policy if exists admin_cria on public.ponto_funcionarios;
create policy admin_cria on public.ponto_funcionarios for insert to authenticated with check (public.papel() = 'admin');
drop policy if exists admin_edita on public.ponto_funcionarios;
create policy admin_edita on public.ponto_funcionarios for update to authenticated
  using (public.papel() = 'admin') with check (public.papel() = 'admin');
drop policy if exists proprio_le on public.ponto_funcionarios;
create policy proprio_le on public.ponto_funcionarios for select to authenticated using (ativo and papel = public.papel());
drop policy if exists le on public.ponto_marcacoes;
create policy le on public.ponto_marcacoes for select to authenticated
  using (public.papel() = 'admin' or funcionario_id in (select id from public.ponto_funcionarios where ativo and papel = public.papel()));
drop policy if exists le on public.ponto_observacoes;
create policy le on public.ponto_observacoes for select to authenticated
  using (public.papel() = 'admin' or funcionario_id in (select id from public.ponto_funcionarios where ativo and papel = public.papel()));

revoke all on function public.ponto_bater(text), public.ponto_anotar(bigint, date, text), public.ponto_conferir(), public.ponto_hash(public.ponto_marcacoes) from public, anon;
grant execute on function public.ponto_bater(text), public.ponto_anotar(bigint, date, text), public.ponto_conferir(), public.ponto_hash(public.ponto_marcacoes) to authenticated;
