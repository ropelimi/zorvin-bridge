-- ============================================================
--  088 — A CAPTAÇÃO DE ALUNOS (08/12)
--
--  O primeiro cliente do Zorvin fora do escritório é a UNG Itaquá, com o
--  Concurso de Bolsas. O sistema da UNG (concurso-bolsas-ung) diz quais
--  alunos já têm a bolsa calculada e a mensagem pronta; a ponte manda a
--  mensagem pelo WhatsApp, sozinha, e devolve o que aconteceu (enviada,
--  falhou, respondeu, pediu para sair). Decidido com o Rodrigo: a mensagem
--  sai sem aprovação, por um telefone só, e o Quazar responde o aluno.
--
--  É como os avisos de audiência do Vantoro, com outro sistema do outro lado.
--  No escritório nada disto roda: a ponte só liga a captação com
--  CAPTACAO_API_URL e CAPTACAO_API_TOKEN.
--
--  zorvin_captacao, uma linha por aluno:
--    - aluno_id (o id do sistema da UNG), contato_id, conversa_id, fila_id;
--    - dados (o aluno como o sistema da UNG mandou: nome, cursos, turno,
--      nota, a bolsa com os valores e a mensagem). É deles que o Quazar lê
--      os dados do aluno, no lugar do caso do Vantoro;
--    - situacao: 'na_fila', 'enviada', 'falhou', 'respondeu', 'saiu';
--    - informado: a última situação que o sistema da UNG já ouviu;
--    - tentativas, erro, e as horas de cada passo.
--  Só a ponte alcança (RLS ligada, sem política).
--
--  fila_envio.captacao_aluno_id: a mensagem da captação, para a ponte
--  marcá-la como automática na conversa (037): ela não tira o aluno de
--  "Novos" nem conta como a equipe respondendo, e o Quazar responde quando
--  ele escrever.
--
--  E O MANUAL DO QUAZAR CABE MAIS (até 40 mil caracteres, eram 8 mil): o da
--  UNG (as etapas da conversa, as perguntas de sempre, os valores, a
--  passagem para a Célula) não cabia.
-- ============================================================

do $cap$
declare
  v_anon boolean := exists (select 1 from pg_roles where rolname = 'anon');
  v_auth boolean := exists (select 1 from pg_roles where rolname = 'authenticated');
  v_srv  boolean := exists (select 1 from pg_roles where rolname = 'service_role');
  r record;
begin
  drop table if exists zorvin_conferencia_088;
  create temp table zorvin_conferencia_088 (item text, resposta text);

  -- O MANUAL MAIOR vale onde houver o manual (024), com ou sem o resto.
  if to_regclass('public.zorvin_copiloto') is not null then
    for r in
      select c.conname from pg_constraint c
       where c.conrelid = 'public.zorvin_copiloto'::regclass and c.contype = 'c'
         and pg_get_constraintdef(c.oid) ilike '%instrucoes%'
         and c.conname <> 'zorvin_copiloto_instrucoes_teto'
    loop
      execute format('alter table public.zorvin_copiloto drop constraint %I', r.conname);
    end loop;
    if not exists (select 1 from pg_constraint
                    where conrelid = 'public.zorvin_copiloto'::regclass
                      and conname = 'zorvin_copiloto_instrucoes_teto') then
      alter table public.zorvin_copiloto
        add constraint zorvin_copiloto_instrucoes_teto check (length(instrucoes) <= 40000);
    end if;
    insert into zorvin_conferencia_088 values ('o manual do Quazar cabe até 40 mil caracteres',
      (not exists (select 1 from pg_constraint c
                    where c.conrelid = 'public.zorvin_copiloto'::regclass and c.contype = 'c'
                      and pg_get_constraintdef(c.oid) ilike '%8000%'))::text);
  end if;

  if to_regclass('public.conversas') is null or to_regclass('public.contatos') is null
     or to_regclass('public.fila_envio') is null or to_regclass('public.advogados') is null then
    insert into zorvin_conferencia_088 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    raise notice 'Zorvin: sem as tabelas do Zorvin — script 088 não criou a captação.';
    return;
  end if;

  alter table public.fila_envio add column if not exists captacao_aluno_id text;

  create table if not exists public.zorvin_captacao (
    aluno_id      text primary key,
    contato_id    uuid references public.contatos(id) on delete set null,
    conversa_id   uuid references public.conversas(id) on delete set null,
    advogado_id   uuid references public.advogados(id) on delete set null,
    fila_id       uuid,
    dados         jsonb not null default '{}'::jsonb,
    situacao      text not null default 'na_fila',
    informado     text,
    tentativas    integer not null default 1,
    erro          text,
    enfileirada_em timestamptz not null default now(),
    enviada_em    timestamptz,
    respondeu_em  timestamptz,
    saiu_em       timestamptz,
    atualizado_em timestamptz not null default now(),
    constraint zorvin_captacao_situacao_valida
      check (situacao in ('na_fila', 'enviada', 'falhou', 'respondeu', 'saiu')),
    constraint zorvin_captacao_informado_valido
      check (informado is null or informado in ('enviada', 'falhou', 'respondeu', 'sair'))
  );
  create index if not exists zorvin_captacao_contato on public.zorvin_captacao (contato_id);
  create index if not exists zorvin_captacao_situacao on public.zorvin_captacao (situacao);

  alter table public.zorvin_captacao enable row level security;
  execute 'revoke all on table public.zorvin_captacao from public';
  if v_anon then execute 'revoke all on table public.zorvin_captacao from anon'; end if;
  if v_auth then execute 'revoke all on table public.zorvin_captacao from authenticated'; end if;
  if v_srv then execute 'grant all on table public.zorvin_captacao to service_role'; end if;

  insert into zorvin_conferencia_088 values
    ('a fila sabe qual mensagem é da captação',
     exists (select 1 from information_schema.columns where table_schema = 'public'
              and table_name = 'fila_envio' and column_name = 'captacao_aluno_id')::text),
    ('a tabela da captação existe, com RLS',
     coalesce((select relrowsecurity from pg_class where oid = 'public.zorvin_captacao'::regclass), false)::text),
    ('quem não entrou não alcança a captação',
     (not v_anon or not has_table_privilege('anon', 'public.zorvin_captacao', 'select'))::text),
    ('quem entrou não alcança a captação',
     (not v_auth or not has_table_privilege('authenticated', 'public.zorvin_captacao', 'select'))::text),
    ('alunos na captação', (select count(*) from public.zorvin_captacao)::text);
end
$cap$;

select * from zorvin_conferencia_088;
