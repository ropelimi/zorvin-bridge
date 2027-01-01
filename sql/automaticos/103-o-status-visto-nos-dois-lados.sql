-- ============================================================
--  103 — O STATUS VISTO VALE NO ZORVIN E NO WHATSAPP (01/01)
-- ============================================================
--
--  Pedido do Rodrigo: "quando eu ver uma atualização de status no Zorvin,
--  precisa marcar como vista no WhatsApp, e vice e versa."
--
--  DUAS COISAS:
--
--  1. `zorvin_status_vistos`: o que cada telefone já viu. Só o id do status, o
--     telefone e a hora; nada do contato nem do conteúdo. A ponte lê uma vez
--     ao subir e apaga o que passou de dois dias (um status dura um).
--     Só a ponte alcança: RLS ligada, sem política, e a herança tirada.
--
--  2. `zorvin_palavras.status_visto_no_whatsapp`: a empresa quer? NASCE
--     LIGADA, nos três clientes e nos novos ("Publicar, visto nos três"): o
--     contato passa a ver que o número viu o status dele. Desliga-se com:
--       update zorvin_palavras set status_visto_no_whatsapp = false where true;
--     A ponte relê em um minuto.
--
--  Rode de novo sem medo: a escolha de cada empresa não muda.
-- ============================================================

do $visto103$
begin
  drop table if exists zorvin_conferencia_103;
  create temp table zorvin_conferencia_103 (item text, resposta text);

  if to_regclass('public.zorvin_palavras') is null then
    insert into zorvin_conferencia_103 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    return;
  end if;

  create table if not exists public.zorvin_status_vistos (
    telefone_id text not null,
    status_id text not null,
    visto_em timestamptz not null default now(),
    primary key (telefone_id, status_id)
  );
  create index if not exists zorvin_status_vistos_quando on public.zorvin_status_vistos (telefone_id, visto_em desc);
  alter table public.zorvin_status_vistos enable row level security;
  revoke all on table public.zorvin_status_vistos from anon, authenticated, public;
  grant select, insert, update, delete on table public.zorvin_status_vistos to service_role;

  alter table public.zorvin_palavras add column if not exists status_visto_no_whatsapp boolean not null default true;

  insert into zorvin_conferencia_103
  select 'a tabela dos vistos existe, com a RLS ligada',
         case when (select relrowsecurity from pg_class where oid = 'public.zorvin_status_vistos'::regclass) then 'sim' else 'NÃO' end;
  insert into zorvin_conferencia_103
  select 'quem entra não lê a tabela',
         case when has_table_privilege('authenticated', 'public.zorvin_status_vistos', 'select')
                or has_table_privilege('anon', 'public.zorvin_status_vistos', 'select') then 'NÃO' else 'sim' end;
  insert into zorvin_conferencia_103
  select 'o visto vale também no WhatsApp',
         case when (select bool_or(status_visto_no_whatsapp) from public.zorvin_palavras) then 'sim' else 'desligado nesta empresa' end;
end $visto103$;

select item, resposta from zorvin_conferencia_103;
