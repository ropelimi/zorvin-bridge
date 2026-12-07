-- ============================================================
--  086 — A JORNADA COMPARA COM O PERÍODO ANTERIOR, DO MESMO TAMANHO (07/12)
--
--  Pedido do Rodrigo, com a foto da Jornada: "A média não deve ser dos
--  últimos 30 dias, tem que ser proporcional com os dias que estão
--  filtrados. Por exemplo, se eu filtrar pelo mês de novembro, deve ter
--  comparação com o mês de outubro. Comparação deve ser justa."
--
--  O 085 comparava qualquer período com os 30 dias antes dele. Agora a média
--  da pessoa sai do PERÍODO ANTERIOR, escolhido assim (no fuso de quem olha):
--    - o período que começa no dia 1º de um mês: os mesmos meses, antes.
--      Novembro inteiro → outubro inteiro; o ano inteiro → o ano anterior;
--      de 1º a 7 de dezembro → de 1º a 7 de novembro;
--    - menos de 7 dias: os mesmos dias da semana anterior. Hoje (segunda) →
--      a segunda passada; um dia de folga não vira a régua de um dia de
--      trabalho;
--    - 7 dias ou mais: os mesmos tantos dias logo antes. Os últimos 7 dias →
--      os 7 dias antes deles.
--  A conta continua por dia trabalhado, e por isso um mês de 31 dias se
--  compara com um de 30 sem vantagem para nenhum.
--
--  A resposta diz o período da comparação (`media_desde`, `media_ate`, as
--  datas inclusivas), e o painel o escreve. Tudo o mais é o 085: as mesmas
--  colunas, as mesmas réguas, o mesmo recorte de quem atende.
--
--  A versão de referência de zorvin_relatorio_jornada passa a ser esta
--  (regra 5 do LEIA-ME).
-- ============================================================

do $jor$
declare
  v_anon boolean := exists (select 1 from pg_roles where rolname = 'anon');
  v_auth boolean := exists (select 1 from pg_roles where rolname = 'authenticated');
  v_srv  boolean := exists (select 1 from pg_roles where rolname = 'service_role');
begin
  -- A TABELA DA CONFERÊNCIA NASCE ANTES DA GUARDA (a lição do 006).
  drop table if exists zorvin_conferencia_086;
  create temp table zorvin_conferencia_086 (item text, resposta text);

  if to_regclass('public.conversas') is null or to_regclass('public.mensagens') is null
     or to_regclass('public.usuarios') is null or to_regclass('public.advogados') is null
     or to_regclass('public.zorvin_tratamentos') is null
     or to_regprocedure('public.zorvin_admin()') is null then
    insert into zorvin_conferencia_086 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    raise notice 'Zorvin: sem as tabelas do Zorvin — script 086 não fez nada.';
    return;
  end if;
  if (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'mensagens'
       and column_name in ('enviado_por_id', 'automatica')) < 2 then
    insert into zorvin_conferencia_086 values ('falta quem enviou ou a marca de automática (037)', 'NÃO — rode o 037 antes');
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
  v_media_fim timestamptz;
  v_dia1   date;
  v_md0    date;
  v_md1    date;
  v_meses  int;
  v_saida  jsonb;
begin
  if not public.zorvin_admin() then v_quem := auth.uid(); v_so_meu := true; end if;
  if not exists (select 1 from pg_timezone_names where name = v_fuso) then v_fuso := 'America/Sao_Paulo'; end if;
  if v_ate - v_desde > interval '400 days' then v_desde := v_ate - interval '400 days'; end if;
  v_dia0  := (v_desde at time zone v_fuso)::date;
  v_dia1  := ((v_ate - interval '1 microsecond') at time zone v_fuso)::date;
  if v_dia1 < v_dia0 then v_dia1 := v_dia0; end if;
  -- A MÉDIA: o período anterior, do mesmo tamanho (o cabeçalho diz a regra).
  if extract(day from v_dia0) = 1 then
    v_meses := ((extract(year from v_dia1) * 12 + extract(month from v_dia1))
              - (extract(year from v_dia0) * 12 + extract(month from v_dia0)))::int + 1;
    v_md0 := (v_dia0 - make_interval(months => v_meses))::date;
    if v_dia1 = (date_trunc('month', v_dia1) + interval '1 month - 1 day')::date then
      v_md1 := (date_trunc('month', v_dia1) - make_interval(months => v_meses) + interval '1 month - 1 day')::date;
    else
      v_md1 := (v_dia1 - make_interval(months => v_meses))::date;
    end if;
  elsif v_dia1 - v_dia0 + 1 < 7 then
    v_md0 := v_dia0 - 7;
    v_md1 := v_dia1 - 7;
  else
    v_md0 := v_dia0 - (v_dia1 - v_dia0 + 1);
    v_md1 := v_dia0 - 1;
  end if;
  v_media     := (v_md0::timestamp at time zone v_fuso);
  v_media_fim := least(((v_md1 + 1)::timestamp at time zone v_fuso), v_desde);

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
  e as (select q, t, (t at time zone v_fuso) as lt, c, k, (t >= v_desde) as agora from ev
          where t >= v_desde or t < v_media_fim),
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
    'media_desde', v_md0, 'media_ate', v_md1,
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

  -- A média de cada meia hora: o total de mensagens da meia hora no período
  -- anterior, dividido pelos dias trabalhados nesse tempo. Feita à parte, porque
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
                                          where m.criado_em >= v_media and m.criado_em < v_media_fim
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

  insert into zorvin_conferencia_086 values
    ('a jornada existe', (to_regprocedure('public.zorvin_relatorio_jornada(timestamptz, timestamptz, uuid, text, uuid, bigint)') is not null)::text);
  insert into zorvin_conferencia_086 values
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
  if to_regclass('pg_temp.zorvin_conferencia_086') is null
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
    v_resposta := case when (v_r ->> 'so_meu')::boolean and jsonb_typeof(v_r -> 'pessoas') = 'array'
                            and v_r ? 'media_desde' then 'true'
                       else 'NÃO — a resposta não veio recortada: ' || left(v_r::text, 120) end;
  exception when others then
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    v_resposta := 'NÃO — ' || sqlerrm || ' (código ' || sqlstate || ')';
  end;
  insert into zorvin_conferencia_086 values ('quem atende abre a jornada, só com o que é dela', v_resposta);
  -- A REGRA DA COMPARAÇÃO, nas três formas do cabeçalho.
  begin
    execute 'select public.zorvin_relatorio_jornada(''2026-11-01 00:00-03'', ''2026-11-30 23:59:59.999-03'', null, ''America/Sao_Paulo'', null, null)' into v_r;
    insert into zorvin_conferencia_086 values ('novembro se compara com outubro',
      case when v_r ->> 'media_desde' = '2026-10-01' and v_r ->> 'media_ate' = '2026-10-31' then 'true'
           else 'NÃO — ' || coalesce(v_r ->> 'media_desde', '?') || ' a ' || coalesce(v_r ->> 'media_ate', '?') end);
    execute 'select public.zorvin_relatorio_jornada(''2026-12-07 00:00-03'', ''2026-12-07 14:00-03'', null, ''America/Sao_Paulo'', null, null)' into v_r;
    insert into zorvin_conferencia_086 values ('um dia se compara com o mesmo dia da semana anterior',
      case when v_r ->> 'media_desde' = '2026-11-30' and v_r ->> 'media_ate' = '2026-11-30' then 'true'
           else 'NÃO — ' || coalesce(v_r ->> 'media_desde', '?') || ' a ' || coalesce(v_r ->> 'media_ate', '?') end);
    execute 'select public.zorvin_relatorio_jornada(''2026-12-01 00:00-03'', ''2026-12-07 14:00-03'', null, ''America/Sao_Paulo'', null, null)' into v_r;
    insert into zorvin_conferencia_086 values ('de 1º a 7 de dezembro se compara com de 1º a 7 de novembro',
      case when v_r ->> 'media_desde' = '2026-11-01' and v_r ->> 'media_ate' = '2026-11-07' then 'true'
           else 'NÃO — ' || coalesce(v_r ->> 'media_desde', '?') || ' a ' || coalesce(v_r ->> 'media_ate', '?') end);
  exception when others then
    insert into zorvin_conferencia_086 values ('a regra da comparação', 'NÃO — ' || sqlerrm || ' (código ' || sqlstate || ')');
  end;
end
$conf$;

-- A RESPOSTA DE "DEU CERTO?", na última linha, que é a que o editor mostra.
select * from zorvin_conferencia_086;
