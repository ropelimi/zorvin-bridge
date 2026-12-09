-- ============================================================
--  090 — O RITMO DA CAPTAÇÃO (09/12)
--
--  Em 09/12 o WhatsApp bloqueou por 24 horas o número da UNG para aparelhos
--  conectados (o Zorvin), depois de ~70 primeiras mensagens do Concurso de
--  Bolsas num dia só, de um número novo, para gente que não o tinha salvo.
--  Pedido do Rodrigo: recomendações para não repetir, e "pode trabalhar
--  nelas".
--
--  zorvin_captacao_ritmo, uma linha só (check (id)), que a ponte lê a cada
--  rodada:
--    - ligada: falsa pausa o envio do Concurso (as respostas continuam);
--    - por_hora e por_dia: os tetos (nulo = o da variável de ambiente, ou
--      sem teto por dia);
--    - aquecer_desde: o primeiro dia do aquecimento. Do dia 1 ao 3, no máximo
--      20 por dia; do 4 ao 7, 40; do 8 ao 14, 60; depois, o por_dia.
--  Mudar o ritmo é uma linha de SQL, sem publicar nada e sem mexer na Render.
--  Sem linha, vale o de antes (as variáveis da Render).
--
--  Só a ponte alcança (RLS ligada, sem política). A linha não nasce aqui: sem
--  ela, nada muda no escritório (que não tem captação).
-- ============================================================

do $rit$
declare
  v_anon boolean := exists (select 1 from pg_roles where rolname = 'anon');
  v_auth boolean := exists (select 1 from pg_roles where rolname = 'authenticated');
  v_srv  boolean := exists (select 1 from pg_roles where rolname = 'service_role');
begin
  drop table if exists zorvin_conferencia_090;
  create temp table zorvin_conferencia_090 (item text, resposta text);

  if to_regclass('public.zorvin_captacao') is null then
    insert into zorvin_conferencia_090 values ('sem a captação (088)', 'nada a fazer aqui');
    raise notice 'Zorvin: sem a captação (088) — script 090 não fez nada.';
    return;
  end if;

  create table if not exists public.zorvin_captacao_ritmo (
    id            boolean primary key default true check (id),
    ligada        boolean not null default true,
    por_hora      integer check (por_hora is null or por_hora between 0 and 120),
    por_dia       integer check (por_dia is null or por_dia between 0 and 2000),
    aquecer_desde date,
    atualizado_em timestamptz not null default now()
  );

  alter table public.zorvin_captacao_ritmo enable row level security;
  execute 'revoke all on table public.zorvin_captacao_ritmo from public';
  if v_anon then execute 'revoke all on table public.zorvin_captacao_ritmo from anon'; end if;
  if v_auth then execute 'revoke all on table public.zorvin_captacao_ritmo from authenticated'; end if;
  if v_srv then execute 'grant all on table public.zorvin_captacao_ritmo to service_role'; end if;

  insert into zorvin_conferencia_090 values
    ('a tabela do ritmo existe, com RLS',
     coalesce((select relrowsecurity from pg_class where oid = 'public.zorvin_captacao_ritmo'::regclass), false)::text),
    ('quem não entrou não alcança o ritmo',
     (not v_anon or not has_table_privilege('anon', 'public.zorvin_captacao_ritmo', 'select'))::text),
    ('quem entrou não alcança o ritmo',
     (not v_auth or not has_table_privilege('authenticated', 'public.zorvin_captacao_ritmo', 'select'))::text),
    ('o ritmo escrito', coalesce((select format('ligada %s, %s/hora, %s/dia, aquecendo desde %s',
       ligada, coalesce(por_hora::text, 'o padrão'), coalesce(por_dia::text, 'sem teto'), coalesce(aquecer_desde::text, 'nunca'))
       from public.zorvin_captacao_ritmo), 'nenhum: vale o padrão'));
end
$rit$;

select * from zorvin_conferencia_090;
