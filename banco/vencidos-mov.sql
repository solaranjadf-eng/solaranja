-- O que mudou nos vencidos e boletos que estão no banco e não estão no sistema (função vigiar-boletos).
-- Só o administrador lê; quem grava é a função. Pode ser rodado de novo sem problema.

-- Boletos em aberto na última conferência
create table if not exists public.boletos_vigia (
  nosso text primary key,
  cliente text not null,
  valor numeric not null,
  vencimento date not null,
  vencido boolean not null,
  expirado boolean not null default false,       -- o banco encerrou sem pagamento, mas o cliente continua devendo
  fora text check (fora in ('sem_registro','cancelado')), -- está no banco e não está (ou está cancelado) no sistema
  fora_desde timestamptz,
  avisado_em timestamptz,
  ignorado_em timestamptz,                       -- Xavier apertou "Já resolvi"
  atualizado_em timestamptz not null default now()
);
-- Histórico das mudanças
create table if not exists public.vencidos_mov (
  id bigint generated always as identity primary key,
  dia date not null default (now() at time zone 'America/Sao_Paulo')::date,
  quando timestamptz not null default now(),
  tipo text not null check (tipo in ('entrou','saiu','expirou','fora_saiu')),
  nosso text not null,
  cliente text not null,
  valor numeric not null,
  vencimento date not null,
  motivo text not null,
  detalhe text,
  valor_pago numeric,
  fora boolean not null default false,
  avisado_em timestamptz,
  unique (dia, tipo, nosso)
);

alter table public.boletos_vigia enable row level security;
alter table public.vencidos_mov enable row level security;
revoke all on public.boletos_vigia, public.vencidos_mov from anon, authenticated;
grant select on public.boletos_vigia, public.vencidos_mov to authenticated;
grant update (ignorado_em) on public.boletos_vigia to authenticated;
grant select, insert, update, delete on public.boletos_vigia, public.vencidos_mov to service_role;
drop policy if exists admin_le on public.boletos_vigia;
create policy admin_le on public.boletos_vigia for select to authenticated using (public.papel() = 'admin');
drop policy if exists admin_ignora on public.boletos_vigia;
create policy admin_ignora on public.boletos_vigia for update to authenticated using (public.papel() = 'admin') with check (public.papel() = 'admin');
drop policy if exists admin_le on public.vencidos_mov;
create policy admin_le on public.vencidos_mov for select to authenticated using (public.papel() = 'admin');

-- Histórico de 01/12/2026 até a estreia, refeito pelos registros das cobranças (já marcado como avisado).
with r as (
  select distinct on (boleto_nosso_numero) boleto_nosso_numero n, cliente_nome c, valor v, to_date(vencimento,'DD/MM/YYYY') venc, status, erro, valor_pago,
    case when status='cancelado' then case when erro ~ 'substitu[ií]do pelo boleto 350' then date '2026-12-29'
           else to_date(substring(erro from '(\d{2}/\d{2}/\d{4})'),'DD/MM/YYYY') end
         else (pago_em at time zone 'America/Sao_Paulo')::date end saida
  from public.cobranca_envios
  where boleto_nosso_numero ~ '^\d{1,10}$' and vencimento ~ '^\d{2}/\d{2}/\d{4}$'
  order by boleto_nosso_numero, (status='cancelado'), created_at desc
), v as (select * from r where venc < (now() at time zone 'America/Sao_Paulo')::date and (saida is null or saida > venc)),
m as (
  select venc+1 dia, 'entrou' tipo, n, c, v, venc, 'venceu' motivo, null::text det, null::numeric vp from v
  union all
  select saida, 'saiu', n, c, v, venc, case when status='cancelado' then 'cancelado' else 'pago' end,
    case when status='cancelado' then erro else 'Pago em '||to_char(saida,'DD/MM/YYYY') end, case when status<>'cancelado' then valor_pago end from v where saida is not null
  union all
  select date '2026-12-28','saiu','208','Manga Sigma LTDA - Escolas',1350,date '2026-11-23','encerrado','Virou o boleto 351.',null
)
insert into public.vencidos_mov (dia, quando, tipo, nosso, cliente, valor, vencimento, motivo, detalhe, valor_pago, fora, avisado_em)
select dia, (dia + time '12:00') at time zone 'America/Sao_Paulo', tipo, n, c, v, venc, motivo, det, vp, n='208', now()
from m where dia >= date '2026-12-01' and not exists (select 1 from public.app_kv where chave='boletos_vigia_ultimo')
on conflict (dia, tipo, nosso) do nothing;

-- Agendamento: 10 min depois de cada baixa automática. Copia o cabeçalho da tarefa baixa-boletos, que já tem a chave.
-- (O select só cria se a baixa-boletos existir.)
select cron.schedule('vigiar-boletos', '10,40 9-23,0-2 * * *',
  regexp_replace(replace(command, '/functions/v1/baixa-boletos', '/functions/v1/vigiar-boletos'), '\)\s*;?\s*$', ', timeout_milliseconds:=60000)'))
from cron.job where jobname = 'baixa-boletos';

-- Para desfazer:
-- select cron.unschedule('vigiar-boletos'); drop table public.boletos_vigia, public.vencidos_mov; delete from public.app_kv where chave='boletos_vigia_ultimo';
