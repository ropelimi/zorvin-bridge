-- ============================================================
--  098 — A FAXINA PAUSADA POR DEPARTAMENTO, E O SILÊNCIO DE 3 DIAS
--  (19/12/2026)
--
--  Pedido do Rodrigo: "Pause a finalização automática apenas para o
--  departamento de Acordos. E sobre a regra de conversa parada há 7 dias,
--  quero que seja alterada para conversa parada há 3 dias."
--
--  zorvin_faxina_pausa: os departamentos em que o Quazar NÃO finaliza
--    nada sozinho (nem pelo silêncio, nem pelo que leu). `ate` nulo é por
--    tempo indeterminado; com data, a pausa acaba sozinha nela. Só a ponte
--    (e o conector) alcança. Voltar a finalizar: apagar a linha.
--  A semente: o Acordos, uma vez só (regra 5). Tirado depois, rodar a pasta
--    de novo não o pausa outra vez.
--  zorvin_faxina_quietas e zorvin_faxina_para_ler: as do 068, sem os
--    departamentos pausados. O silêncio passa a ter 3 dias por padrão (a
--    ponte manda o número, FAXINA_DIAS_DE_SILENCIO). São as versões de
--    referência daqui para a frente (regra 5).
--  zorvin_faxina_finalizar NÃO muda: só chega a ela o que estas duas
--    oferecem, e a retomada e o "Quazar responde" não estão ligados no
--    Acordos. Ligando um deles lá, pause também ali.
-- ============================================================

do $ret$
declare
  v_auth boolean := exists (select 1 from pg_roles where rolname = 'authenticated');
  v_anon boolean := exists (select 1 from pg_roles where rolname = 'anon');
  v_srv  boolean := exists (select 1 from pg_roles where rolname = 'service_role');
  f      text;
begin
  -- A TABELA DA CONFERÊNCIA NASCE ANTES DA GUARDA — a lição do 006 e do 007.
  drop table if exists zorvin_conferencia_098;
  create temp table zorvin_conferencia_098 (item text, resposta text);

  if to_regclass('public.conversas') is null or to_regclass('public.advogados') is null
     or to_regclass('public.departamentos') is null then
    insert into zorvin_conferencia_098 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    raise notice 'Zorvin: sem as tabelas do Zorvin — script 098 não fez nada.';
    return;
  end if;
  if to_regclass('public.zorvin_quazar_faxina') is null
     or to_regclass('public.zorvin_faxina_retomada') is null
     or to_regprocedure('public.zorvin_faxina_quietas(integer, integer)') is null
     or to_regprocedure('public.zorvin_faxina_para_ler(integer, integer)') is null
     or to_regprocedure('public.zorvin_pede_atencao(uuid)') is null
     or to_regprocedure('public.zorvin_chave_do_assunto(text)') is null then
    insert into zorvin_conferencia_098 values ('NÃO — falta o 064, o 065 ou o 066', 'rode-os antes');
    raise notice 'Zorvin: script 098 precisa do 064, do 065 e do 066.';
    return;
  end if;

  -- ------------------------------------------------------------
  -- 1. ONDE A FAXINA ESTÁ PAUSADA. Só a ponte (e o conector) alcança.
  -- ------------------------------------------------------------
  execute $x$
    create table if not exists public.zorvin_faxina_pausa (
      departamento_id bigint primary key references public.departamentos(id) on delete cascade,
      ate             timestamptz,
      criado_em       timestamptz not null default now()
    )$x$;
  execute 'alter table public.zorvin_faxina_pausa enable row level security';
  if v_anon then execute 'revoke all on public.zorvin_faxina_pausa from anon'; end if;
  if v_auth then execute 'revoke all on public.zorvin_faxina_pausa from authenticated'; end if;
  if v_srv then execute 'grant all on public.zorvin_faxina_pausa to service_role'; end if;

  -- ------------------------------------------------------------
  -- 2. A SEMENTE: o Acordos, uma vez só (regra 5).
  -- ------------------------------------------------------------
  execute 'create table if not exists public.zorvin_sementes (
             chave text primary key, plantada_em timestamptz not null default now())';
  execute 'alter table public.zorvin_sementes enable row level security';
  if v_anon then execute 'revoke all on public.zorvin_sementes from anon'; end if;
  if v_auth then execute 'revoke all on public.zorvin_sementes from authenticated'; end if;
  if not exists (select 1 from public.zorvin_sementes where chave = 'faxina:pausa-acordos-098') then
    insert into public.zorvin_faxina_pausa (departamento_id)
    select d.id from public.departamentos d
     where coalesce(to_jsonb(d) ->> 'slug', '') = 'acordos'
        or public.zorvin_chave_do_assunto(d.nome) = 'acordos'
    on conflict (departamento_id) do nothing;
    insert into public.zorvin_sementes (chave) values ('faxina:pausa-acordos-098') on conflict do nothing;
  end if;

  -- ------------------------------------------------------------
  -- 3. O SILÊNCIO DE 3 DIAS: a do 068, sem os departamentos pausados.
  -- ------------------------------------------------------------
  execute $x$
create or replace function public.zorvin_faxina_quietas(p_dias integer default 3, p_limite integer default 50)
returns jsonb language sql stable security definer set search_path = public as $f$
  select coalesce(jsonb_agg(jsonb_build_object('conversa_id', x.id, 'advogado_id', x.advogado_id,
                                               'ultima', x.ultima) order by x.ultima), '[]'::jsonb)
    from (
      select c.id, c.advogado_id, u.criado_em as ultima
        from public.conversas c
        join public.advogados a on a.id = c.advogado_id
        join public.contatos ct on ct.id = c.contato_id
        cross join lateral (select m.origem, m.criado_em from public.mensagens m
                             where m.conversa_id = c.id order by m.criado_em desc, m.id desc limit 1) u
       where c.situacao is distinct from 'finalizado'
         and coalesce((to_jsonb(c) ->> 'arquivada')::boolean, false) = false
         and c.esperando_desde is null
         and c.protocolo is not null
         and ct.numero not like 'grupo:%'
         and a.ativo is not false
         and u.origem = 'advogado'
         and u.criado_em < now() - make_interval(days => greatest(p_dias, 1))
         and not exists (select 1 from public.fila_envio f
                          where f.conversa_id = c.id and f.status in ('pendente', 'enviando'))
         and not exists (select 1 from public.zorvin_tarefas t where t.conversa_id = c.id and t.feita_em is null)
         and not exists (select 1 from public.zorvin_faxina_pausa p
                          where p.departamento_id = a.departamento_id and (p.ate is null or p.ate > now()))
       order by u.criado_em
       limit greatest(least(p_limite, 2000), 0)
    ) x
$f$$x$;

  -- ------------------------------------------------------------
  -- 4. O QUE O QUAZAR LÊ: a do 068, sem os departamentos pausados.
  -- ------------------------------------------------------------
  execute $x$
create or replace function public.zorvin_faxina_para_ler(p_limite integer default 10, p_dias integer default 2)
returns jsonb language sql stable security definer set search_path = public as $f$
  select coalesce(jsonb_agg(jsonb_build_object(
           'conversa_id', x.id, 'advogado_id', x.advogado_id, 'cliente_ate_id', x.msg_id,
           'cliente_ate', x.msg_em, 'esperando_desde', x.esperando_desde,
           'dias', floor(extract(epoch from now() - x.esperando_desde) / 86400)::int,
           'retoma', x.retoma and not public.zorvin_pede_atencao(x.contato_id))
         order by x.esperando_desde), '[]'::jsonb)
    from (
      select c.id, c.advogado_id, c.contato_id, c.esperando_desde, uc.id as msg_id, uc.criado_em as msg_em,
             exists (select 1 from public.zorvin_faxina_retomada r
                      where r.departamento_id = a.departamento_id and r.ligada) as retoma
        from public.conversas c
        join public.advogados a on a.id = c.advogado_id
        join public.contatos ct on ct.id = c.contato_id
        cross join lateral (select m.id, m.criado_em from public.mensagens m
                             where m.conversa_id = c.id and m.origem = 'contato'
                             order by m.criado_em desc, m.id desc limit 1) uc
       where c.situacao is distinct from 'finalizado'
         and coalesce((to_jsonb(c) ->> 'arquivada')::boolean, false) = false
         and c.esperando_desde is not null
         and c.esperando_desde < now() - make_interval(days => greatest(p_dias, 0))
         and ct.numero not like 'grupo:%'
         and a.ativo is not false
         and not exists (select 1 from public.fila_envio f
                          where f.conversa_id = c.id and f.status in ('pendente', 'enviando'))
         and not exists (select 1 from public.zorvin_quazar_faxina q
                          where q.conversa_id = c.id and q.cliente_ate_id = uc.id)
         and not exists (select 1 from public.zorvin_faxina_pausa p
                          where p.departamento_id = a.departamento_id and (p.ate is null or p.ate > now()))
       order by c.esperando_desde
       limit greatest(least(p_limite, 2000), 0)
    ) x
$f$$x$;

  -- ------------------------------------------------------------
  -- 5. SÓ A PONTE CHAMA (armadilha nº 5).
  -- ------------------------------------------------------------
  foreach f in array array[
    'public.zorvin_faxina_quietas(integer, integer)',
    'public.zorvin_faxina_para_ler(integer, integer)'] loop
    execute format('revoke all on function %s from public', f);
    if v_anon then execute format('revoke all on function %s from anon', f); end if;
    if v_auth then execute format('revoke all on function %s from authenticated', f); end if;
    if v_srv then execute format('grant execute on function %s to service_role', f); end if;
  end loop;

  -- ------------------------------------------------------------
  -- A CONFERÊNCIA
  -- ------------------------------------------------------------
  insert into zorvin_conferencia_098
  select 'departamentos com a faxina pausada',
         coalesce((select string_agg(d.nome || case when p.ate is null then ' (sem data para acabar)'
                                                   else ' (até ' || to_char(p.ate at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI') || ')' end,
                                     ', ' order by d.nome)
                     from public.zorvin_faxina_pausa p join public.departamentos d on d.id = p.departamento_id
                    where p.ate is null or p.ate > now()), 'nenhum');
  insert into zorvin_conferencia_098
  select 'nenhuma conversa de departamento pausado entre as quietas',
         (not exists (select 1 from jsonb_array_elements(public.zorvin_faxina_quietas(3, 2000)) e
                        join public.advogados a on a.id::text = e ->> 'advogado_id'
                        join public.zorvin_faxina_pausa p on p.departamento_id = a.departamento_id
                       where p.ate is null or p.ate > now()))::text;
  insert into zorvin_conferencia_098
  select 'conversas paradas há 3 dias que a faxina finalizaria agora',
         jsonb_array_length(public.zorvin_faxina_quietas(3, 2000))::text;
  if v_auth then
    insert into zorvin_conferencia_098 values
      ('quem entrou não lê nem muda a pausa',
       (not has_table_privilege('authenticated', 'public.zorvin_faxina_pausa', 'select')
        and not has_table_privilege('authenticated', 'public.zorvin_faxina_pausa', 'update'))::text),
      ('quem entrou não chama as quietas',
       (not has_function_privilege('authenticated', 'public.zorvin_faxina_quietas(integer, integer)', 'execute'))::text);
  end if;
  if v_anon then
    insert into zorvin_conferencia_098 values
      ('quem não entrou não alcança a pausa',
       (not has_table_privilege('anon', 'public.zorvin_faxina_pausa', 'select'))::text);
  end if;
end
$ret$;

-- A RESPOSTA DE "DEU CERTO?", na última linha, que é a que o editor mostra.
select * from zorvin_conferencia_098;
