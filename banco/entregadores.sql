-- Cada entregador com o seu código de acesso, e cada entrega com o nome de quem marcou.
-- O código identifica a pessoa: cada linha tem o seu próprio usuário de login (criado no primeiro acesso
-- pela função entrar-entregador). Só o administrador vê e mexe nesta tabela.

create table public.entregadores (
  id bigint generated always as identity primary key,
  nome text not null check (nome = btrim(nome) and length(nome) between 1 and 60),
  codigo text not null unique,
  ativo boolean not null default true,
  uid uuid unique,
  ultimo_login timestamptz,
  criado_em timestamptz not null default now()
);
alter table public.entregadores enable row level security;
revoke all on public.entregadores from anon, authenticated;
grant select on public.entregadores to authenticated;
grant insert (nome), update (nome, codigo, ativo) on public.entregadores to authenticated;
grant all on public.entregadores to service_role;
create policy admin_tudo on public.entregadores for all to authenticated
  using (public.papel() = 'admin') with check (public.papel() = 'admin');

-- Código em branco vira um código novo de 6 números. O sistema nunca escolhe o código.
create function public.entregador_codigo_novo() returns trigger
language plpgsql security definer set search_path = 'public', 'extensions' as $$
begin
  if new.codigo is null then
    loop
      new.codigo := (100000 + (('x' || encode(extensions.gen_random_bytes(4), 'hex'))::bit(32)::bigint % 900000))::text;
      exit when not exists (select 1 from public.entregadores where codigo = new.codigo);
    end loop;
  end if;
  return new;
end $$;
create trigger entregador_codigo_novo before insert or update on public.entregadores
  for each row execute function public.entregador_codigo_novo();

-- O código geral que já existia continua valendo, como uma linha a mais, até o Xavier desligar.
insert into public.entregadores (nome, codigo, uid)
select 'Entregador (código antigo)', s.valor, u.id
  from public.segredos_internos s, auth.users u
 where s.chave = 'codigo_entregador_texto' and u.email = 'entregador@solaranja.app';

-- Trocar o código ou desligar derruba quem está dentro (o aparelho pede o código de novo em até 1 hora).
-- Entregador novo ou código novo: avisa o Xavier no WhatsApp.
create function public.entregador_mudou() returns trigger
language plpgsql security definer set search_path = 'public', 'extensions' as $$
begin
  if tg_op = 'UPDATE' then
    if new.uid is not null and (new.codigo <> old.codigo or (old.ativo and not new.ativo)) then
      delete from auth.sessions where user_id = new.uid;
    end if;
    if new.uid is not null and new.nome <> old.nome then
      update auth.users set raw_user_meta_data = coalesce(raw_user_meta_data, '{}'::jsonb) || jsonb_build_object('nome', new.nome)
       where id = new.uid;
    end if;
  end if;
  if tg_op = 'INSERT' or new.codigo <> old.codigo then
    perform net.http_post(
      url := 'https://sbqzoljcohzaokkdtsaq.supabase.co/functions/v1/codigos-whatsapp',
      headers := jsonb_build_object('Content-Type', 'application/json',
        'Authorization', 'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InNicXpvbGpjb2h6YW9ra2R0c2FxIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzkwNDk5MTQsImV4cCI6MjA5NDYyNTkxNH0.P8Gb8B3KMDSnPgVWf2FipVvYURNpvRhg8unjtrSI6UY',
        'x-cron-secret', (select valor from public.segredos_internos where chave = 'cron')),
      body := jsonb_build_object('avisar', 'entregador', 'id', new.id));
  end if;
  return new;
end $$;
create trigger entregador_mudou after insert or update on public.entregadores
  for each row execute function public.entregador_mudou();

-- A senha do Recebimento segue como era; o código do entregador agora só muda na tabela entregadores.
create or replace function public.codigo_acesso_trocado() returns trigger
language plpgsql security definer set search_path = 'public', 'extensions' as $$
begin
  if tg_op = 'UPDATE' and new.valor is not distinct from old.valor then return new; end if;
  if new.chave <> 'senha_recebimento_texto' then return new; end if;
  update auth.users set encrypted_password = extensions.crypt(new.valor, extensions.gen_salt('bf')), updated_at = now()
    where email = 'estoque@solaranja.app';
  perform net.http_post(
    url := 'https://sbqzoljcohzaokkdtsaq.supabase.co/functions/v1/codigos-whatsapp',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'Authorization', 'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InNicXpvbGpjb2h6YW9ra2R0c2FxIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzkwNDk5MTQsImV4cCI6MjA5NDYyNTkxNH0.P8Gb8B3KMDSnPgVWf2FipVvYURNpvRhg8unjtrSI6UY',
      'x-cron-secret', (select valor from public.segredos_internos where chave = 'cron')),
    body := jsonb_build_object('avisar', 'recebimento'));
  return new;
end $$;

-- Porteiro: acha o entregador pelo código. Mesma trava de antes: 15 erros seguidos bloqueiam por 1 hora.
create or replace function public.porteiro_entregador(codigo text) returns jsonb
language plpgsql security definer set search_path = 'public', 'extensions' as $$
declare
  conta uuid;
  t public.tentativas_senha;
  e public.entregadores;
  k text;
  s text;
begin
  select u.id into conta from auth.users u where u.email = 'entregador@solaranja.app';
  if conta is null then return jsonb_build_object('status', 'erro'); end if;
  insert into public.tentativas_senha (user_id) values (conta) on conflict do nothing;
  select * into t from public.tentativas_senha where user_id = conta for update;

  if t.bloqueado_ate is not null and t.bloqueado_ate > now() then
    return jsonb_build_object('status', 'bloqueado', 'ate', t.bloqueado_ate);
  end if;
  if t.bloqueado_ate is not null then  -- bloqueio venceu: recomeça a contagem
    t.erros_seguidos := 0;
  end if;

  select * into e from public.entregadores x where x.codigo = porteiro_entregador.codigo and x.ativo;
  if found then
    update public.tentativas_senha set erros_seguidos = 0, bloqueado_ate = null where user_id = conta;
    update public.entregadores set ultimo_login = now() where id = e.id;
    -- senha de verdade do usuário de login: ninguém conhece, nem o administrador vê
    k := case when e.uid = conta then 'entregador_senha_real' else 'entregador_senha_' || e.id end;
    insert into public.segredos_internos (chave, valor)
      values (k, encode(extensions.gen_random_bytes(24), 'hex')) on conflict (chave) do nothing;
    select valor into s from public.segredos_internos where chave = k;
    return jsonb_build_object('status', 'ok', 'senha', s, 'id', e.id, 'nome', e.nome, 'uid', e.uid,
      'email', case when e.uid = conta then 'entregador@solaranja.app' else 'entregador-' || e.id || '@solaranja.app' end);
  end if;

  update public.tentativas_senha
     set erros_seguidos = t.erros_seguidos + 1, ultimo_erro = now(),
         bloqueado_ate = case when t.erros_seguidos + 1 >= 15 then now() + interval '1 hour' end
   where user_id = conta
   returning * into t;
  if t.bloqueado_ate is not null then
    return jsonb_build_object('status', 'bloqueado', 'ate', t.bloqueado_ate);
  end if;
  return jsonb_build_object('status', 'errado', 'restam', 15 - t.erros_seguidos);
end $$;

-- Quem marcou a entrega (ou o "não entregue"). O nome vem do login, preenchido pelo banco:
-- nenhum aparelho consegue gravar no nome de outra pessoa.
alter table public.pedidos add column entrega_por text;
create function public.marcar_entrega_por() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  e public.entregadores;
  eu uuid := auth.uid();
  marca constant text := '(^| \| )\s*NÃO ENTREGUE( — |$)';
begin
  if eu is not null then
    select * into e from public.entregadores where uid = eu;
    if found and not e.ativo then raise exception 'Este acesso de entregador foi desligado.'; end if;
  end if;
  if tg_op = 'UPDATE' then
    new.entrega_por := old.entrega_por;
  else
    new.entrega_por := null;
  end if;
  if not coalesce(new.entregue, false) and coalesce(new.obs, '') !~ marca then
    new.entrega_por := null;
  elsif tg_op = 'INSERT'
     or (coalesce(new.entregue, false) and not coalesce(old.entregue, false))
     or (not coalesce(new.entregue, false) and coalesce(old.entregue, false))
     or (not coalesce(new.entregue, false) and coalesce(old.obs, '') !~ marca) then
    new.entrega_por := coalesce(e.nome, auth.jwt() -> 'user_metadata' ->> 'nome');
  end if;
  return new;
end $$;
-- "zz": roda depois da trava da gerente, que só deixa passar algumas colunas
create trigger zz_marcar_entrega_por before insert or update on public.pedidos
  for each row execute function public.marcar_entrega_por();

revoke all on function public.porteiro_entregador(text), public.entregador_codigo_novo(), public.entregador_mudou(),
  public.codigo_acesso_trocado(), public.marcar_entrega_por() from public, anon, authenticated;
grant execute on function public.porteiro_entregador(text) to service_role;
