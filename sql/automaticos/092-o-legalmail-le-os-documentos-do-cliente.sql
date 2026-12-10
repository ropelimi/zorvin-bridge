-- ============================================================
--  092 — O LEGALMAIL LÊ OS DOCUMENTOS QUE O CLIENTE MANDOU (10/12)
-- ============================================================
--
--  Pedido do Rodrigo: o LegalMail (o Vitor) precisa ler os documentos que o
--  cliente mandou pelo WhatsApp, para usar no cumprimento de emendas. Decidido
--  com ele: o LegalMail procura pelo CPF ou pelo número do processo, e vê só
--  as fotos e os documentos que o CLIENTE mandou nos últimos 180 dias, sem o
--  texto das mensagens. A porta é da ponte (`GET /legalmail/documentos`).
--
--  O QUE ESTE SCRIPT FAZ
--
--  `zorvin_legalmail_acessos`: cada pergunta do LegalMail fica anotada (quando,
--  por qual dado procurou, qual cliente achou, quantos documentos foram
--  entregues). O CPF e o número do processo NÃO são guardados: só o tipo da
--  busca. Só a ponte e o editor alcançam (RLS ligada, sem política, e a
--  herança tirada de quem entra e de quem não entrou).
--
--  Rode de novo sem medo.
-- ============================================================

create table if not exists public.zorvin_legalmail_acessos (
  id bigserial primary key,
  quando timestamptz not null default now(),
  busca text not null check (busca in ('cpf', 'processo')),
  cliente_id bigint,
  documentos integer not null default 0,
  resultado text not null
);

alter table public.zorvin_legalmail_acessos enable row level security;
revoke all on table public.zorvin_legalmail_acessos from anon, authenticated, public;
revoke all on sequence public.zorvin_legalmail_acessos_id_seq from anon, authenticated, public;
grant select, insert on table public.zorvin_legalmail_acessos to service_role;
grant usage on sequence public.zorvin_legalmail_acessos_id_seq to service_role;

create index if not exists zorvin_legalmail_acessos_quando on public.zorvin_legalmail_acessos (quando desc);

-- A conferência: a tabela existe, a RLS está ligada, e quem entra não alcança.
select
  to_regclass('public.zorvin_legalmail_acessos') is not null as a_tabela_existe,
  (select relrowsecurity from pg_class where oid = 'public.zorvin_legalmail_acessos'::regclass) as rls_ligada,
  not has_table_privilege('authenticated', 'public.zorvin_legalmail_acessos', 'select') as quem_entra_nao_le,
  not has_table_privilege('anon', 'public.zorvin_legalmail_acessos', 'select') as quem_nao_entrou_nao_le;
