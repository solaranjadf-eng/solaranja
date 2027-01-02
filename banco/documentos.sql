-- Aba Documentos: documentos da empresa (contrato social, alvará, licenças...).
-- Os arquivos ficam em um espaço FECHADO (bucket privado): só abrem com login de administrador.
-- Pode ser rodado de novo sem problema.

create table if not exists public.documentos (
  id uuid primary key default gen_random_uuid(),
  nome text not null check (length(btrim(nome)) between 1 and 200),
  pasta text not null default 'Outros' check (length(btrim(pasta)) between 1 and 60),
  caminho text not null unique,
  tipo text not null default '',
  tamanho bigint not null default 0,
  criado_em timestamptz not null default now()
);
alter table public.documentos enable row level security;
revoke all on public.documentos from anon;
grant select, insert, update, delete on public.documentos to authenticated;

drop policy if exists admin_tudo on public.documentos;
create policy admin_tudo on public.documentos for all to authenticated
  using (public.papel() = 'admin') with check (public.papel() = 'admin');

insert into storage.buckets (id, name, public, file_size_limit)
values ('documentos', 'documentos', false, 20971520)
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit;

drop policy if exists documentos_admin on storage.objects;
create policy documentos_admin on storage.objects for all to authenticated
  using (bucket_id = 'documentos' and public.papel() = 'admin')
  with check (bucket_id = 'documentos' and public.papel() = 'admin');
