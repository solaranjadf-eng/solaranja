-- Emissão das NFS-e mensais (função nfse). Pode ser rodado de novo sem problema.
-- Só o servidor grava. O administrador consulta as emissões; o certificado fica no cofre (Vault).
create table if not exists public.nfse_config (
  id int primary key check (id = 1),
  ambiente int not null default 1 check (ambiente in (1, 2)),  -- 1 produção, 2 produção restrita (teste)
  ativo boolean not null default false,                          -- libera a emissão
  ponte_url text not null default '',                            -- programa da VPS que fala com o governo
  serie text not null check (serie ~ '^[1-9][0-9]{0,4}$'),
  dados jsonb not null,
  cert_info jsonb
);
create table if not exists public.nfse_emissoes (
  id bigint generated always as identity primary key,
  ambiente int not null,
  mes text not null,
  tomador text not null,
  competencia date not null,
  serie text not null,
  numero bigint not null,
  situacao text not null default 'enviando' check (situacao in ('enviando', 'incerta', 'recusada', 'emitida')),
  chave text,
  numero_nfse text,
  xml text,
  erro text,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  unique (ambiente, serie, numero)
);
-- Enquanto uma nota está sem confirmação, não sai outra do mesmo cliente e mês
alter table public.nfse_emissoes add column if not exists cancelada_em timestamptz, add column if not exists cancelamento_motivo text, add column if not exists cancelamento_xml text;
alter table public.nfse_emissoes drop constraint if exists nfse_emissoes_situacao_check;
alter table public.nfse_emissoes add constraint nfse_emissoes_situacao_check check (situacao in ('enviando', 'incerta', 'recusada', 'emitida', 'cancelada'));
drop index if exists public.nfse_uma_por_mes;
drop index if exists public.nfse_uma_pendente;
create unique index nfse_uma_pendente on public.nfse_emissoes (ambiente, mes, tomador) where situacao in ('enviando', 'incerta');

alter table public.nfse_config enable row level security;
alter table public.nfse_emissoes enable row level security;
revoke all on public.nfse_config, public.nfse_emissoes from anon, authenticated;

drop function if exists public.nfse_reservar(int, text, text, date, text);
create or replace function public.nfse_reservar(p_ambiente int, p_mes text, p_tomador text, p_competencia date, p_serie text, p_existentes int)
returns public.nfse_emissoes language plpgsql set search_path = '' as $$
declare r public.nfse_emissoes;
begin
  perform pg_advisory_xact_lock(hashtext('nfse_reservar'));
  -- p_existentes: quantas notas o resumo mostrou. Se mudou, é clique repetido ou outra tela
  if (select count(*) from public.nfse_emissoes where ambiente = p_ambiente and mes = p_mes and tomador = p_tomador and situacao <> 'recusada') <> p_existentes then
    raise unique_violation using message = 'as notas do mes mudaram';
  end if;
  insert into public.nfse_emissoes (ambiente, mes, tomador, competencia, serie, numero)
  select p_ambiente, p_mes, p_tomador, p_competencia, p_serie, coalesce(max(numero), 0) + 1
    from public.nfse_emissoes where ambiente = p_ambiente and serie = p_serie
  returning * into r;
  return r;
end $$;

create or replace function public.nfse_cert_gravar(p_segredo text, p_info jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  select id into v from vault.secrets where name = 'nfse_certificado';
  if v is null then perform vault.create_secret(p_segredo, 'nfse_certificado', 'Certificado A1 das NFS-e');
  else perform vault.update_secret(v, p_segredo); end if;
  update public.nfse_config set cert_info = p_info where id = 1;
end $$;

create or replace function public.nfse_segredo(p_nome text)
returns text language sql security definer set search_path = '' as $$
  select decrypted_secret from vault.decrypted_secrets where name = p_nome and p_nome in ('nfse_certificado', 'nfse_ponte')
$$;

revoke all on function public.nfse_reservar(int, text, text, date, text, int), public.nfse_cert_gravar(text, jsonb), public.nfse_segredo(text) from public, anon, authenticated;
grant execute on function public.nfse_reservar(int, text, text, date, text, int), public.nfse_cert_gravar(text, jsonb), public.nfse_segredo(text) to service_role;

-- Senha da ponte: nasce no cofre e não aparece. A VPS guarda só o resumo dela (sha256), tirado com:
--   select encode(extensions.digest(decrypted_secret, 'sha256'), 'hex') from vault.decrypted_secrets where name = 'nfse_ponte';
do $$ begin
  if not exists (select 1 from vault.secrets where name = 'nfse_ponte') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'nfse_ponte', 'Senha da ponte da NFS-e na VPS');
  end if;
end $$;
