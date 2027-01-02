-- Pedidos lidos no WhatsApp da Kélita: o servidor guarda a mensagem do cliente, lê e monta uma sugestão;
-- a função manda a lista para a Kélita no WhatsApp e nada é lançado no sistema (regra do Xavier, 01/01/2027). Pode ser rodado de novo sem problema.

-- Mensagens: ninguém lê pela tela, só o servidor. Texto e áudio somem depois de lidos (ver a função pedidos-whatsapp).
create table if not exists public.wpp_mensagens (
  wa_id text primary key,
  telefone text not null,
  cliente_ids bigint[] not null default '{}',
  teste boolean not null default false,
  tipo text not null check (tipo in ('texto','audio','arquivo')),
  texto text,
  audio_b64 text,
  audio_mime text,
  recebido_em timestamptz not null default now(),
  lendo_em timestamptz,
  lida_em timestamptz,
  tentativas smallint not null default 0,
  sugestao_id bigint
);
create index if not exists wpp_mensagens_por_ler on public.wpp_mensagens (recebido_em) where lida_em is null;
alter table public.wpp_mensagens enable row level security;
revoke all on public.wpp_mensagens from anon, authenticated;

create table if not exists public.wpp_pedidos (
  id bigint generated always as identity primary key,
  telefone text not null,
  cliente_id bigint,
  teste boolean not null default false,
  tipo text not null check (tipo in ('pedido','duvida','sem_pedido')),
  texto text,
  itens jsonb not null default '[]',
  data date,
  local text,
  obs text,
  motivo text,
  situacao text not null default 'aberto' check (situacao in ('aberto','confirmado','descartado')),
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  resolvido_em timestamptz,
  resolvido_por text
);
create unique index if not exists wpp_pedidos_um_aberto on public.wpp_pedidos (telefone, teste) where situacao = 'aberto';
alter table public.wpp_pedidos enable row level security;
revoke all on public.wpp_pedidos from anon, authenticated;
grant select, update (situacao) on public.wpp_pedidos to authenticated;
drop policy if exists le on public.wpp_pedidos;
create policy le on public.wpp_pedidos for select to authenticated using (public.papel() in ('admin','gerente'));
drop policy if exists resolve on public.wpp_pedidos;
create policy resolve on public.wpp_pedidos for update to authenticated
  using (public.papel() in ('admin','gerente')) with check (public.papel() in ('admin','gerente'));

-- Quem resolveu e quando: sempre do servidor.
create or replace function public.wpp_pedidos_resolve() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.situacao is distinct from old.situacao then
    new.resolvido_em := case when new.situacao = 'aberto' then null else now() end;
    new.resolvido_por := case when new.situacao = 'aberto' then null else public.papel() end;
  end if;
  return new;
end $$;
create or replace trigger wpp_pedidos_resolve before update on public.wpp_pedidos
  for each row execute function public.wpp_pedidos_resolve();
alter table public.wpp_pedidos add column if not exists avisado text, add column if not exists avisado_em timestamptz; -- última linha mandada à Kélita

-- Como cada cliente fala nos pedidos ("o grande", "o de sempre"): só a função pedidos-whatsapp usa.
create table if not exists public.wpp_apelidos (
  cliente_id bigint not null references public.clientes(id) on delete cascade,
  tipo text not null check (tipo in ('tam','sabor','sempre')),
  expressao text not null,
  valor jsonb not null,
  vezes int not null default 1,
  atualizado_em timestamptz not null default now(),
  primary key (cliente_id, tipo, expressao)
);
alter table public.wpp_apelidos enable row level security;
revoke all on public.wpp_apelidos from anon, authenticated;
alter table public.wpp_pedidos add column if not exists falas jsonb, add column if not exists aprendido_em timestamptz;
