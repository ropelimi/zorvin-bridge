-- ============================================================
--  085 — A JORNADA DA EQUIPE, NO PAINEL DE NÚMEROS (07/12)
--
--  Pedido do Rodrigo: "Sobre o novo relatório, eu preciso dos dados em tempo
--  real, e poder fazer filtros de datas específicas, departamentos, telefones,
--  usuários, etc." O relatório da jornada (o que cada pessoa fez a cada 30
--  minutos) saía só no PDF da noite. Agora ele é uma seção do Painel de
--  números, ao vivo, com a barra de filtros da tela.
--
--  zorvin_relatorio_jornada(p_desde, p_ate, p_quem, p_fuso, p_telefone,
--  p_departamento) devolve, para cada pessoa com alguma ação no período:
--    - as contas do período: os dias trabalhados, as conversas diferentes, as
--      mensagens, as finalizações, o tempo ativo (a soma dos intervalos de até
--      30 minutos entre duas ações seguidas do mesmo dia), a maior pausa e a
--      hora média da primeira e da última ação;
--    - as ações de cada meia hora do dia (`slots`: [mensagens, conversas,
--      finalizações]), somadas no período;
--    - cada dia (`por_dia`);
--    - a média da própria pessoa nos 30 dias antes do período (`media`), por
--      dia trabalhado, com a de cada meia hora.
--
--  "AÇÃO" é a régua do relatório diário: a mensagem que a pessoa mandou (sem
--  as automáticas) e o clique em Finalizar (o "Já tratei" não desfeito).
--
--  AS MESMAS RÉGUAS DOS OUTROS NÚMEROS DO PAINEL:
--    - quem não administra recebe só a si mesmo (o recorte é feito aqui);
--    - `security invoker`: cada um conta só as conversas que vê;
--    - a conversa arquivada não conta (057);
--    - de `advogados`, só `departamento_id`, pelo nome (a régua do 012).
--
--  O período tem teto de 400 dias (a barra do painel deixa até 366).
-- ============================================================

do $jor$
declare
  v_anon boolean := exists (select 1 from pg_roles where rolname = 'anon');
  v_auth boolean := exists (select 1 from pg_roles where rolname = 'authenticated');
  v_srv  boolean := exists (select 1 from pg_roles where rolname = 'service_role');
begin
  -- A TABELA DA CONFERÊNCIA NASCE ANTES DA GUARDA (a lição do 006).
  drop table if exists zorvin_conferencia_085;
  create temp table zorvin_conferencia_085 (item text, resposta text);

  if to_regclass('public.conversas') is null or to_regclass('public.mensagens') is null
     or to_regclass('public.usuarios') is null or to_regclass('public.advogados') is null
     or to_regclass('public.zorvin_tratamentos') is null
     or to_regprocedure('public.zorvin_admin()') is null then
    insert into zorvin_conferencia_085 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    raise notice 'Zorvin: sem as tabelas do Zorvin — script 085 não fez nada.';
    return;
  end if;
  if (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'mensagens'
       and column_name in ('enviado_por_id', 'automatica')) < 2 then
    insert into zorvin_conferencia_085 values ('falta quem enviou ou a marca de automática (037)', 'NÃO — rode o 037 antes');
    return;
  end if;

  execute $x$
create or replace function public.zorvin_relatorio_jornada(
  p_desde        timestamptz default null,
  p_ate          timestamptz default null,
  p_quem         uuid        default null,
  p_fuso         text        default 'America/Sao_Paulo',
  p_telefone     uuid        default null,
  p_departamento bigint      default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = public
as $fn$
declare
  v_ate    timestamptz := coalesce(p_ate, now());
  v_desde  timestamptz := coalesce(p_desde, now() - interval '1 day');
  v_quem   uuid := p_quem;
  v_so_meu boolean := false;
  v_fuso   text := coalesce(p_fuso, 'America/Sao_Paulo');
  v_dia0   date;
  v_media  timestamptz;
  v_saida  jsonb;
begin
  if not public.zorvin_admin() then v_quem := auth.uid(); v_so_meu := true; end if;
  if not exists (select 1 from pg_timezone_names where name = v_fuso) then v_fuso := 'America/Sao_Paulo'; end if;
  if v_ate - v_desde > interval '400 days' then v_desde := v_ate - interval '400 days'; end if;
  v_dia0  := (v_desde at time zone v_fuso)::date;
  -- A MÉDIA: os 30 dias antes do primeiro dia do período, no fuso de quem olha.
  v_media := ((v_dia0 - 30)::timestamp at time zone v_fuso);

  with ev as (
    select m.enviado_por_id as q, m.criado_em as t, m.conversa_id as c, 'm'::text as k
      from public.mensagens m
      join public.conversas cv on cv.id = m.conversa_id
      left join public.advogados a on a.id = cv.advogado_id
     where m.criado_em >= v_media and m.criado_em <= v_ate
       and m.origem = 'advogado' and not coalesce(m.automatica, false) and m.enviado_por_id is not null
       and not coalesce(cv.arquivada, false)
       and (p_telefone is null or cv.advogado_id = p_telefone)
       and (p_departamento is null or a.departamento_id = p_departamento)
       and (v_quem is null or m.enviado_por_id = v_quem)
    union all
    select z.quem, z.quando, z.conversa_id, 'f'
      from (select distinct x.quem, x.quando, x.conversa_id from public.zorvin_tratamentos x
             where x.desfeito_em is null and x.quem is not null
               and x.quando >= v_media and x.quando <= v_ate) z
      join public.conversas cv on cv.id = z.conversa_id
      left join public.advogados a on a.id = cv.advogado_id
     where not coalesce(cv.arquivada, false)
       and (p_telefone is null or cv.advogado_id = p_telefone)
       and (p_departamento is null or a.departamento_id = p_departamento)
       and (v_quem is null or z.quem = v_quem)
  ),
  e as (select q, t, (t at time zone v_fuso) as lt, c, k, (t >= v_desde) as agora from ev),
  d as (
    select q, lt::date as dia, lt, c, k, agora,
           lag(lt) over (partition by q, lt::date order by lt) as ant,
           (extract(hour from lt) * 2 + floor(extract(minute from lt) / 30))::int as s
      from e
  ),
  -- Cada dia de cada pessoa.
  dd as (
    select q, dia, bool_or(agora) as agora,
           count(*) filter (where k = 'm') as msgs, count(distinct c) as conv, count(*) filter (where k = 'f') as fin,
           min(lt) as pl, max(lt) as ul,
           round(sum(case when lt - ant <= interval '30 min' then extract(epoch from lt - ant) else 0 end) / 60)::int as ativo,
           round(coalesce(max(extract(epoch from lt - ant)), 0) / 60)::int as pausa
      from d group by q, dia
  ),
  sl as (
    select q, agora, s, count(*) filter (where k = 'm') as m, count(distinct (dia, c)) as cv, count(*) filter (where k = 'f') as f
      from d group by q, agora, s
  ),
  pessoas as (select distinct q from d where agora)
  select jsonb_build_object(
    'so_meu', v_so_meu,
    'desde', v_desde, 'ate', v_ate,
    'pessoas', coalesce((
      select jsonb_agg(x.obj order by x.conv desc, x.msgs desc, x.nome)
        from (
          select p.q, coalesce(u.nome, '(sem nome)') as nome,
                 (select count(distinct c) from d where d.q = p.q and d.agora) as conv,
                 (select count(*) from d where d.q = p.q and d.agora and d.k = 'm') as msgs,
                 jsonb_build_object(
                   'id', p.q, 'nome', coalesce(u.nome, '(sem nome)'),
                   'dias',  (select count(*) from dd where dd.q = p.q and dd.agora),
                   'conv',  (select count(distinct c) from d where d.q = p.q and d.agora),
                   'msgs',  (select count(*) from d where d.q = p.q and d.agora and d.k = 'm'),
                   'fin',   (select count(*) from d where d.q = p.q and d.agora and d.k = 'f'),
                   'ativo', (select coalesce(sum(ativo), 0) from dd where dd.q = p.q and dd.agora),
                   'pausa', (select coalesce(max(pausa), 0) from dd where dd.q = p.q and dd.agora),
                   'prim',  (select round(avg(extract(hour from pl) * 60 + extract(minute from pl))) from dd where dd.q = p.q and dd.agora),
                   'ult',   (select round(avg(extract(hour from ul) * 60 + extract(minute from ul))) from dd where dd.q = p.q and dd.agora),
                   'slots', coalesce((select jsonb_object_agg(sl.s, jsonb_build_array(sl.m, sl.cv, sl.f))
                                        from sl where sl.q = p.q and sl.agora), '{}'::jsonb),
                   'por_dia', coalesce((select jsonb_agg(jsonb_build_object(
                                          'dia', dd.dia, 'conv', dd.conv, 'msgs', dd.msgs, 'fin', dd.fin,
                                          'prim', to_char(dd.pl, 'HH24:MI'), 'ult', to_char(dd.ul, 'HH24:MI'),
                                          'ativo', dd.ativo, 'pausa', dd.pausa) order by dd.dia)
                                          from dd where dd.q = p.q and dd.agora), '[]'::jsonb),
                   'media', (select case when count(*) = 0 then null else jsonb_build_object(
                                 'dias', count(*),
                                 'conv', round(avg(conv), 1), 'msgs', round(avg(msgs), 1), 'fin', round(avg(fin), 1),
                                 'ativo', round(avg(ativo)), 'pausa', round(avg(pausa)),
                                 'prim', round(avg(extract(hour from pl) * 60 + extract(minute from pl))),
                                 'ult',  round(avg(extract(hour from ul) * 60 + extract(minute from ul))),
                                 'slots', '{}'::jsonb) end
                               from dd where dd.q = p.q and not dd.agora)
                 ) as obj
            from pessoas p left join public.usuarios u on u.id = p.q
        ) x), '[]'::jsonb)
  ) into v_saida;

  -- A média de cada meia hora: o total de mensagens da meia hora nos 30 dias
  -- antes, dividido pelos dias trabalhados nesse tempo. Feita à parte, porque
  -- dentro do objeto ela pediria o número de dias de outra agregação.
  v_saida := jsonb_set(v_saida, '{pessoas}', coalesce((
    select jsonb_agg(
             case when pe -> 'media' is null then pe
                  else jsonb_set(pe, '{media,slots}', coalesce((
                         select jsonb_object_agg(x.s, round(x.m::numeric / greatest((pe -> 'media' ->> 'dias')::int, 1), 2))
                           from (select (extract(hour from ee.lt) * 2 + floor(extract(minute from ee.lt) / 30))::int as s, count(*) as m
                                   from (select (m.criado_em at time zone v_fuso) as lt
                                           from public.mensagens m
                                           join public.conversas cv on cv.id = m.conversa_id
                                           left join public.advogados a on a.id = cv.advogado_id
                                          where m.criado_em >= v_media and m.criado_em < v_desde
                                            and m.origem = 'advogado' and not coalesce(m.automatica, false)
                                            and m.enviado_por_id = (pe ->> 'id')::uuid
                                            and not coalesce(cv.arquivada, false)
                                            and (p_telefone is null or cv.advogado_id = p_telefone)
                                            and (p_departamento is null or a.departamento_id = p_departamento)) ee
                                  group by 1) x), '{}'::jsonb)) end
             order by ord)
      from jsonb_array_elements(v_saida -> 'pessoas') with ordinality as t(pe, ord)), '[]'::jsonb));
  return v_saida;
end
$fn$
  $x$;
  execute 'revoke all on function public.zorvin_relatorio_jornada(timestamptz, timestamptz, uuid, text, uuid, bigint) from public';
  if v_anon then execute 'revoke all on function public.zorvin_relatorio_jornada(timestamptz, timestamptz, uuid, text, uuid, bigint) from anon'; end if;
  if v_auth then execute 'grant execute on function public.zorvin_relatorio_jornada(timestamptz, timestamptz, uuid, text, uuid, bigint) to authenticated'; end if;
  if v_srv then execute 'grant execute on function public.zorvin_relatorio_jornada(timestamptz, timestamptz, uuid, text, uuid, bigint) to service_role'; end if;

  insert into zorvin_conferencia_085 values
    ('a jornada existe', (to_regprocedure('public.zorvin_relatorio_jornada(timestamptz, timestamptz, uuid, text, uuid, bigint)') is not null)::text);
  insert into zorvin_conferencia_085 values
    ('quem não entrou não chama a jornada',
     (not v_anon or not has_function_privilege('anon', 'public.zorvin_relatorio_jornada(timestamptz, timestamptz, uuid, text, uuid, bigint)', 'execute'))::text);
end
$jor$;

-- ----------------------------------------------------------
--  A JORNADA NO PAPEL DE QUEM ATENDE — a régua 4 do LEIA-ME.
-- ----------------------------------------------------------
do $conf$
declare
  v_quem uuid;
  v_r    jsonb;
  v_resposta text;
begin
  if to_regclass('pg_temp.zorvin_conferencia_085') is null
     or to_regprocedure('public.zorvin_relatorio_jornada(timestamptz, timestamptz, uuid, text, uuid, bigint)') is null
     or not exists (select 1 from pg_roles where rolname = 'authenticated') then
    return;
  end if;
  select id into v_quem from public.usuarios where not admin and coalesce(ativo, true) limit 1;
  begin
    perform set_config('request.jwt.claim.sub', coalesce(v_quem::text, ''), true);
    perform set_config('role', 'authenticated', true);
    execute 'select public.zorvin_relatorio_jornada(now() - interval ''7 days'', now(), null, ''America/Sao_Paulo'', null, null)' into v_r;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    v_resposta := case when (v_r ->> 'so_meu')::boolean and jsonb_typeof(v_r -> 'pessoas') = 'array' then 'true'
                       else 'NÃO — a resposta não veio recortada: ' || left(v_r::text, 120) end;
  exception when others then
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    v_resposta := 'NÃO — ' || sqlerrm || ' (código ' || sqlstate || ')';
  end;
  insert into zorvin_conferencia_085 values ('quem atende abre a jornada, só com o que é dela', v_resposta);
end
$conf$;

-- A RESPOSTA DE "DEU CERTO?", na última linha, que é a que o editor mostra.
select * from zorvin_conferencia_085;
