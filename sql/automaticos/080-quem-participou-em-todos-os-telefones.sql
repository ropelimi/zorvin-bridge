-- ============================================================
--  "QUEM PARTICIPOU DA CONVERSA" EM TODOS OS TELEFONES (02/12)
--
--  Pedido do Rodrigo: "Em 'Quem participou da conversa' deve listar as
--  conversas em todos os telefones, igual funciona com o campo de busca."
--
--  As duas funções do filtro recortavam no telefone aberto
--  (`c.advogado_id = p_advogado`):
--
--    atendentes_do_telefone   a lista de pessoas do menu, com quantas
--                             conversas cada uma tem
--    conversas_por_atendente  as conversas das pessoas marcadas
--
--  As duas ganham `p_todos_os_telefones` (padrão falso, a régua do 049).
--  Verdadeiro, elas não recortam no telefone. Cada pessoa continua vendo só o
--  que a regra de acesso de `conversas` deixa ver: as duas são
--  `security invoker`.
--
--  conversas_por_atendente passa a devolver também `advogado_id`, para a tela
--  dizer de qual telefone é cada conversa, e põe as do telefone aberto
--  primeiro: o teto (500) corta primeiro as dos outros telefones.
--
--  UM ARGUMENTO, e não `p_advogado` nulo: com a função de antes, um telefone
--  nulo não acha nada e não dá erro, e a tela leria "nenhuma conversa". Com o
--  argumento novo, a função de antes não é achada (PGRST202), e o painel volta
--  a perguntar só pelo telefone aberto.
--
--  AS DE ANTES SAEM, na mesma transação: duas funções com o mesmo nome fariam
--  a chamada de antes morrer com "is not unique" (a lição do 010). O argumento
--  novo tem padrão, e a chamada do painel de antes continua valendo.
--
--  Medido em 02/12, só o tempo: as duas metades da contagem em todos os
--  telefones levam 137 ms e 37 ms.
--
--  ESTA É A VERSÃO DE REFERÊNCIA das duas funções (regra 5 do LEIA-ME). Os
--  arquivos de agosto, em `sql/`, são história e não se rodam de novo.
-- ============================================================

do $quem_em_todos$
begin
  -- A TABELA DA CONFERÊNCIA NASCE ANTES DA GUARDA — a lição do 006 e do 007.
  drop table if exists zorvin_conferencia_080;
  create temp table zorvin_conferencia_080 (item text, resposta text);

  if to_regclass('public.mensagens') is null or to_regclass('public.conversas') is null
     or to_regclass('public.usuarios') is null then
    insert into zorvin_conferencia_080 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    raise notice 'Zorvin: sem as tabelas do Zorvin — script 080 não fez nada.';
    return;
  end if;

  -- O CORPO É `language sql`, e o Postgres confere o que ele cita ao criar.
  if to_regprocedure('public.zorvin_sem_acento(text)') is null
     or (select count(*) from information_schema.columns
          where table_schema = 'public' and table_name = 'mensagens'
            and column_name in ('enviado_por', 'enviado_por_id')) < 2 then
    insert into zorvin_conferencia_080
    values ('o filtro de quem participou', 'ainda não existe neste banco: nada a trocar');
    return;
  end if;

  execute 'drop function if exists public.atendentes_do_telefone(uuid)';
  execute 'drop function if exists public.conversas_por_atendente(uuid, uuid[], boolean, integer)';

  execute $funcao$
create or replace function public.atendentes_do_telefone(
  p_advogado           uuid,
  p_todos_os_telefones boolean default false
)
returns table (id uuid, nome text, conversas bigint)
language sql
stable
security invoker
set search_path = public
as $corpo$
  with faladas as (
    -- Quem assinou com id.
    select m.enviado_por_id as quem, m.enviado_por as nome_bruto, m.conversa_id
      from mensagens m
      join conversas c on c.id = m.conversa_id
     where (p_todos_os_telefones or c.advogado_id = p_advogado)
       and m.enviado_por_id is not null
    union all
    -- E O HISTÓRICO ANTERIOR À COLUNA, casado pelo nome. `enviado_por is not
    -- null` repete a condição do índice parcial de propósito.
    select u.id, m.enviado_por, m.conversa_id
      from mensagens m
      join conversas c on c.id = m.conversa_id
      join usuarios  u on zorvin_sem_acento(u.nome) = zorvin_sem_acento(m.enviado_por)
     where (p_todos_os_telefones or c.advogado_id = p_advogado)
       and m.enviado_por_id is null
       and m.enviado_por is not null
  ),
  contagem as (
    select f.quem,
           max(f.nome_bruto)              as nome_bruto,
           count(distinct f.conversa_id)  as conversas
      from faladas f
     group by f.quem
  ),
  -- QUEM ESTÁ LOGADO ENTRA SEMPRE, com zero se for o caso.
  todos as (
    select quem from contagem
    union
    select auth.uid() where auth.uid() is not null
  )
  select t.quem                                              as id,
         coalesce(u.nome, k.nome_bruto, '(sem nome)')        as nome,
         coalesce(k.conversas, 0)                            as conversas
    from todos t
    left join contagem k on k.quem = t.quem
    left join usuarios u on u.id   = t.quem
   order by 3 desc, 2;
$corpo$
$funcao$;

  execute $funcao$
create or replace function public.conversas_por_atendente(
  p_advogado           uuid,
  p_usuarios           uuid[],
  p_todos              boolean default false,
  p_limite             integer default 500,
  p_todos_os_telefones boolean default false
)
returns table (id uuid, ultima_atividade timestamptz, advogado_id uuid)
language sql
stable
security invoker
set search_path = public
as $corpo$
  with quem as (
    select u.id, zorvin_sem_acento(u.nome) as nome
      from usuarios u
     where u.id = any(p_usuarios)
  ),
  -- AS DUAS METADES SEPARADAS: é o que faz cada uma entrar pelo seu índice.
  participacao as (
    select m.conversa_id, m.enviado_por_id as quem_id
      from mensagens m
     where m.enviado_por_id = any(p_usuarios)
    union all
    select m.conversa_id, q.id
      from quem q
      join mensagens m
        on m.enviado_por_id is null
       and m.enviado_por is not null
       and zorvin_sem_acento(m.enviado_por) = q.nome
  ),
  casadas as (
    select p.conversa_id
      from participacao p
     group by p.conversa_id
    having (not p_todos)
        or count(distinct p.quem_id) = cardinality(p_usuarios)
  )
  select c.id, c.ultima_atividade, c.advogado_id
    from casadas k
    join conversas c on c.id = k.conversa_id
   where p_todos_os_telefones or c.advogado_id = p_advogado
   order by (c.advogado_id = p_advogado) desc nulls last,
            c.ultima_atividade desc nulls last
   limit greatest(p_limite, 1);
$corpo$
$funcao$;

  execute $comentario$comment on function public.atendentes_do_telefone(uuid, boolean) is
    'Quem já escreveu por este telefone (ou, com p_todos_os_telefones, por '
    'qualquer telefone que quem chama alcança), com quantas conversas cada um '
    'participou. Quem está logado entra sempre. Script 080.'$comentario$;
  execute $comentario$comment on function public.conversas_por_atendente(uuid, uuid[], boolean, integer, boolean) is
    'As conversas em que as pessoas marcadas escreveram. Com '
    'p_todos_os_telefones, em todos os telefones que quem chama alcança, com as '
    'do telefone aberto primeiro, e de qual telefone é cada uma. Script 080.'$comentario$;

  -- QUEM ATENDE USA; QUEM NÃO ENTROU, NÃO (a armadilha nº 5).
  execute 'revoke all on function public.atendentes_do_telefone(uuid, boolean) from public';
  execute 'revoke all on function public.conversas_por_atendente(uuid, uuid[], boolean, integer, boolean) from public';
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on function public.atendentes_do_telefone(uuid, boolean) from anon';
    execute 'revoke all on function public.conversas_por_atendente(uuid, uuid[], boolean, integer, boolean) from anon';
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'grant execute on function public.atendentes_do_telefone(uuid, boolean) to authenticated';
    execute 'grant execute on function public.conversas_por_atendente(uuid, uuid[], boolean, integer, boolean) to authenticated';
  end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'grant execute on function public.atendentes_do_telefone(uuid, boolean) to service_role';
    execute 'grant execute on function public.conversas_por_atendente(uuid, uuid[], boolean, integer, boolean) to service_role';
  end if;
end
$quem_em_todos$;

-- ----------------------------------------------------------
--  A CONFERÊNCIA — a última linha. Ela CHAMA as duas como quem atende
--  (`authenticated`), nos dois jeitos (regra 4 do LEIA-ME).
-- ----------------------------------------------------------
do $conf$
declare
  v_resposta text;
begin
  if to_regprocedure('public.conversas_por_atendente(uuid,uuid[],boolean,integer,boolean)') is null then return; end if;

  insert into zorvin_conferencia_080
  select 'quem participou procura em todos os telefones',
         (pg_get_functiondef('public.conversas_por_atendente(uuid,uuid[],boolean,integer,boolean)'::regprocedure)
            like '%p_todos_os_telefones or c.advogado_id = p_advogado%'
          and pg_get_functiondef('public.atendentes_do_telefone(uuid,boolean)'::regprocedure)
            like '%p_todos_os_telefones or c.advogado_id = p_advogado%')::text;

  insert into zorvin_conferencia_080
  select 'e diz de qual telefone é cada conversa',
         (pg_get_function_result('public.conversas_por_atendente(uuid,uuid[],boolean,integer,boolean)'::regprocedure)
            like '%advogado_id uuid%')::text;

  insert into zorvin_conferencia_080
  select 'as de antes saíram (sem duas com o mesmo nome)',
         (to_regprocedure('public.conversas_por_atendente(uuid,uuid[],boolean,integer)') is null
          and to_regprocedure('public.atendentes_do_telefone(uuid)') is null)::text;

  if not exists (select 1 from pg_roles where rolname = 'authenticated') then return; end if;

  insert into zorvin_conferencia_080
  select 'quem entrou pode usá-las',
         (has_function_privilege('authenticated', 'public.conversas_por_atendente(uuid,uuid[],boolean,integer,boolean)', 'execute')
          and has_function_privilege('authenticated', 'public.atendentes_do_telefone(uuid,boolean)', 'execute'))::text;

  if exists (select 1 from pg_roles where rolname = 'anon') then
    insert into zorvin_conferencia_080
    select 'quem não entrou não pode',
           (not has_function_privilege('anon', 'public.conversas_por_atendente(uuid,uuid[],boolean,integer,boolean)', 'execute')
            and not has_function_privilege('anon', 'public.atendentes_do_telefone(uuid,boolean)', 'execute'))::text;
  end if;

  begin
    perform set_config('role', 'authenticated', true);
    -- Os argumentos de antes (o painel de antes) e os de agora.
    perform * from public.atendentes_do_telefone('00000000-0000-0000-0000-000000000000'::uuid);
    perform * from public.atendentes_do_telefone('00000000-0000-0000-0000-000000000000'::uuid, true);
    perform * from public.conversas_por_atendente('00000000-0000-0000-0000-000000000000'::uuid,
                                                  array['00000000-0000-0000-0000-000000000000'::uuid], false, 1);
    perform * from public.conversas_por_atendente('00000000-0000-0000-0000-000000000000'::uuid,
                                                  array['00000000-0000-0000-0000-000000000000'::uuid], false, 1, true);
    v_resposta := 'sim';
    execute 'reset role';
  exception when others then
    v_resposta := 'NÃO — ' || sqlerrm || ' (código ' || sqlstate || ')';
  end;

  insert into zorvin_conferencia_080
  values ('as duas respondem para quem atende, num telefone e em todos', v_resposta);
end
$conf$;

-- A RESPOSTA DE "DEU CERTO?", na última linha, que é a que o editor mostra.
select * from zorvin_conferencia_080;
