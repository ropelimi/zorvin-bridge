-- inclui-ate: 081
-- O ZORVIN DO ZERO: o banco inteiro de um cliente novo, de uma vez.
--
-- GERADO por sql/instalacao/montar.mjs a partir da estrutura do banco do
-- escritório (só a estrutura: nenhuma linha de dado veio de lá). Não edite à
-- mão: gere de novo. Ver sql/instalacao/LEIA-ME.md.
--
-- Contém o resultado dos scripts automáticos até o 081. A ponte o roda
-- numa transação só, e só com INSTALAR_DO_ZERO=sim num banco SEM o Zorvin; em
-- seguida anota de 001 a 081 como aplicados pela instalação, e os
-- seguintes rodam como sempre.

-- A TRAVA: num banco que já tem o Zorvin, nada acontece.
do $trava$ begin
  if to_regclass('public.conversas') is not null then
    raise exception 'Este banco já tem o Zorvin: a instalação do zero não roda aqui.';
  end if;
end $trava$;

set local check_function_bodies = off;
set local search_path = public, extensions;

create extension if not exists pg_trgm schema extensions;
create extension if not exists unaccent schema extensions;
create extension if not exists pgcrypto schema extensions;
create extension if not exists "uuid-ossp" schema extensions;

-- eventos_recebidos_id_seq
create sequence if not exists public.eventos_recebidos_id_seq as bigint start 1 increment 1 minvalue 1 maxvalue 9223372036854775807;

-- juntada_contatos_log_id_seq
create sequence if not exists public.juntada_contatos_log_id_seq as bigint start 1 increment 1 minvalue 1 maxvalue 9223372036854775807;

-- zorvin_protocolo_seq
create sequence if not exists public.zorvin_protocolo_seq as bigint start 1 increment 1 minvalue 1 maxvalue 9223372036854775807;

-- atendentes_do_telefone(p_advogado uuid, p_todos_os_telefones boolean)
CREATE OR REPLACE FUNCTION public.atendentes_do_telefone(p_advogado uuid, p_todos_os_telefones boolean DEFAULT false)
 RETURNS TABLE(id uuid, nome text, conversas bigint)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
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
$function$
;

-- atualizar_conversa_apos_mensagem()
CREATE OR REPLACE FUNCTION public.atualizar_conversa_apos_mensagem()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin
  update conversas
  set ultima_mensagem  = coalesce(new.texto, '[anexo]'),
      ultima_atividade = new.criado_em,
      nao_lidas        = case
                           when new.origem = 'contato' then nao_lidas + 1
                           else nao_lidas
                         end
  where id = new.conversa_id;
  return new;
end;
$function$
;

-- buscar_conversas(p_advogado uuid, p_termo text, p_limite integer, p_todos_os_telefones boolean)
CREATE OR REPLACE FUNCTION public.buscar_conversas(p_advogado uuid, p_termo text, p_limite integer DEFAULT 80, p_todos_os_telefones boolean DEFAULT false)
 RETURNS TABLE(id uuid, motivo text, trecho text, ultima_atividade timestamp with time zone, mensagem_id text, mensagem_em timestamp with time zone, advogado_id uuid)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions'
AS $function$
  with alvo as (
    select zorvin_sem_acento(p_termo) as termo,
           regexp_replace(coalesce(p_termo, ''), '\D', '', 'g') as digitos
  ),
  por_nome as (
    select c.id, 'nome'::text as motivo, null::text as trecho, c.ultima_atividade,
           null::text as mensagem_id, null::timestamptz as mensagem_em, c.advogado_id
      from conversas c
      join contatos ct on ct.id = c.contato_id
     cross join alvo a
     where (p_todos_os_telefones or c.advogado_id = p_advogado)
       and length(a.termo) >= 3
       and ct.busca like '%' || a.termo || '%'
  ),
  por_numero as (
    select c.id, 'numero'::text, null::text, c.ultima_atividade,
           null::text, null::timestamptz, c.advogado_id
      from conversas c
      join contatos ct on ct.id = c.contato_id
     cross join alvo a
     where (p_todos_os_telefones or c.advogado_id = p_advogado)
       and length(a.digitos) >= 4
       and ct.numero like '%' || a.digitos || '%'
  ),
  -- O teto é de MENSAGENS: uma palavra comum enche estas cinco mil. Com os
  -- telefones todos, ele vale para todos juntos.
  casadas as (
    select m.id as msg_id, m.conversa_id, m.texto, m.criado_em, 'mensagem'::text as motivo
      from mensagens m
      join conversas c on c.id = m.conversa_id
     cross join alvo a
     where (p_todos_os_telefones or c.advogado_id = p_advogado)
       and length(a.termo) >= 3
       and zorvin_sem_acento(m.texto) like '%' || a.termo || '%'
     limit 5000
  ),
  -- O QUE FOI DITO NUM ÁUDIO (script 040), pelo índice das transcrições.
  -- Uma pergunta à parte, e não um `or` na de cima: com `or`, o banco não
  -- usaria nenhum dos dois índices. E o `transcricao is not null` escrito à
  -- parte é o que o deixa usar o índice parcial.
  casadas_no_audio as (
    select m.id as msg_id, m.conversa_id, m.transcricao as texto, m.criado_em, 'audio'::text as motivo
      from mensagens m
      join conversas c on c.id = m.conversa_id
     cross join alvo a
     where (p_todos_os_telefones or c.advogado_id = p_advogado)
       and length(a.termo) >= 3
       and m.transcricao is not null
       and zorvin_sem_acento(m.transcricao) like '%' || a.termo || '%'
     limit 5000
  ),
  -- A MAIS RECENTE de cada conversa, escrita ou falada. É a que a pessoa
  -- provavelmente procura: quem lembra de uma palavra dita numa conversa está
  -- pensando na última vez em que ela foi dita.
  por_mensagem as (
    select distinct on (k.conversa_id)
           k.conversa_id as id, k.motivo, k.texto as trecho,
           c.ultima_atividade, k.msg_id::text as mensagem_id, k.criado_em as mensagem_em, c.advogado_id
      from (select * from casadas union all select * from casadas_no_audio) k
      join conversas c on c.id = k.conversa_id
     order by k.conversa_id, k.criado_em desc
  ),
  tudo as (
    select * from por_nome
    union all select * from por_numero
    union all select * from por_mensagem
  ),
  -- Uma conversa pode casar de dois jeitos. Vale o motivo mais direto: o nome
  -- explica melhor do que um trecho de mensagem por que ela apareceu.
  melhor as (
    select id, motivo, trecho, ultima_atividade, mensagem_id, mensagem_em, advogado_id,
           row_number() over (
             partition by id
             order by case motivo when 'nome' then 1 when 'numero' then 2 else 3 end
           ) as posicao
      from tudo
  )
  select id, motivo, trecho, ultima_atividade, mensagem_id, mensagem_em, advogado_id
    from melhor
   where posicao = 1
   -- O TELEFONE ABERTO PRIMEIRO: o teto corta antes as conversas dos outros.
   order by (advogado_id is not distinct from p_advogado) desc, ultima_atividade desc nulls last
   limit greatest(p_limite, 1);
$function$
;

-- conversas_por_atendente(p_advogado uuid, p_usuarios uuid[], p_todos boolean, p_limite integer, p_todos_os_telefones boolean)
CREATE OR REPLACE FUNCTION public.conversas_por_atendente(p_advogado uuid, p_usuarios uuid[], p_todos boolean DEFAULT false, p_limite integer DEFAULT 500, p_todos_os_telefones boolean DEFAULT false)
 RETURNS TABLE(id uuid, ultima_atividade timestamp with time zone, advogado_id uuid)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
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
$function$
;

-- is_gestor()
CREATE OR REPLACE FUNCTION public.is_gestor()
 RETURNS boolean
 LANGUAGE sql
 STABLE
AS $function$
  select coalesce((auth.jwt() -> 'user_metadata' ->> 'gestor')::boolean, false);
$function$
;

-- limpar_eventos_recebidos()
CREATE OR REPLACE FUNCTION public.limpar_eventos_recebidos()
 RETURNS integer
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
      with apagados as (
        delete from public.eventos_recebidos
         where processado_em is not null
           and processado_em < now() - interval '30 days'
        returning 1
      )
      select count(*)::int from apagados;
    $function$
;

-- meus_telefones()
CREATE OR REPLACE FUNCTION public.meus_telefones()
 RETURNS uuid[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
  select coalesce(array_agg(distinct a.id), '{}'::uuid[])
    from advogados a
    join permissoes p
      on p.usuario_id = auth.uid()
     and (p.departamento_id is null or p.departamento_id = a.departamento_id)
     and (p.telefone_id     is null or p.telefone_id     = a.id);
$function$
;

-- nao_lidas_por_telefone(p_advogado text, p_telefones text[])
CREATE OR REPLACE FUNCTION public.nao_lidas_por_telefone(p_advogado text DEFAULT NULL::text, p_telefones text[] DEFAULT NULL::text[])
 RETURNS json
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  select json_build_object(
    -- { "id-do-telefone": quantas }, só para quem tem alguma. Quem não
    -- aparecer aqui tem zero, e é o painel que preenche o zero.
    'por_telefone', coalesce((
      select json_object_agg(advogado_id::text, n)
        from (
          select advogado_id, count(*) as n
            from public.conversas
           where nao_lidas > 0
             -- ARQUIVADA NÃO CONTA: ninguém vai atendê-la, e o selo tem de
             -- bater com o que a pessoa consegue contar olhando a lista.
             and coalesce(arquivada, false) = false
             and advogado_id is not null
             and (p_telefones is null or advogado_id::text = any(p_telefones))
           group by advogado_id
        ) t
    ), '{}'::json),
    -- As arquivadas do telefone ABERTO. Vem junto de propósito: são números
    -- que a tela mostra lado a lado, e em duas consultas separadas um deles
    -- piscaria com o valor novo enquanto o outro ainda tem o velho.
    'arquivadas', case when p_advogado is null then null else (
      select json_build_object(
        'total', count(*),
        'nao_lidas', count(*) filter (where nao_lidas > 0)
      )
        from public.conversas
       where advogado_id::text = p_advogado
         and coalesce(arquivada, false) = true
    ) end
  );
$function$
;

-- notas_carimbar_atualizado_em()
CREATE OR REPLACE FUNCTION public.notas_carimbar_atualizado_em()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin
  -- `is not distinct from` e não `=`: com nulo dos dois lados, `=` devolve nulo
  -- (que não é verdadeiro), o gatilho não carimbaria, e a nota ficaria sem
  -- carimbo — justamente o caso que ele existe para cobrir.
  if new.atualizado_em is not distinct from old.atualizado_em then
    new.atualizado_em := now();
  end if;
  return new;
end;
$function$
;

-- painel_dashboard(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_janela_horas numeric, p_telefone uuid, p_departamento bigint)
CREATE OR REPLACE FUNCTION public.painel_dashboard(p_desde timestamp with time zone DEFAULT NULL::timestamp with time zone, p_ate timestamp with time zone DEFAULT NULL::timestamp with time zone, p_quem uuid DEFAULT NULL::uuid, p_fuso text DEFAULT 'America/Campo_Grande'::text, p_janela_horas numeric DEFAULT 6, p_telefone uuid DEFAULT NULL::uuid, p_departamento bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
AS $function$
declare
  v_desde   timestamptz;
  v_ate     timestamptz := coalesce(p_ate, now());
  v_janela  interval;
  v_fuso    text;
  v_quem    uuid := p_quem;
  v_notas   bigint := 0;
  v_primeira timestamptz;
  v_leitura timestamptz;   -- de onde as mensagens começam a ser lidas
  v_dias    numeric;
  v_passo   text;
  v_ant     timestamptz;   -- início do período ANTERIOR, do mesmo tamanho
  v_tem_antes boolean;     -- há histórico bastante para comparar?
  v_saida   jsonb;
begin
  -- QUEM NÃO É ADMINISTRADOR NÃO ESCOLHE. Aqui, e não no navegador.
  if to_regprocedure('zorvin_admin()') is not null then
    if not zorvin_admin() then v_quem := auth.uid(); end if;
  end if;

  -- Em minutos por dentro: `make_interval(hours => ...)` só aceita inteiro.
  v_janela := make_interval(mins => greatest(1, round(coalesce(p_janela_horas, 6) * 60))::int);

  -- Fuso inválido derrubaria a tela inteira com "time zone not recognized".
  v_fuso := coalesce(p_fuso, 'America/Campo_Grande');
  if not exists (select 1 from pg_timezone_names where name = v_fuso) then
    v_fuso := 'America/Campo_Grande';
  end if;

  -- Direto de `mensagens`, e não da view: a view resolve quem enviou cada
  -- mensagem, e pedir a ela só a data mais antiga fazia esse trabalho todo
  -- para jogar fora.
  select min(criado_em) into v_primeira from mensagens;
  v_desde := coalesce(p_desde, v_primeira, v_ate);
  if v_desde > v_ate then v_desde := v_ate; end if;
  v_ant := v_desde - (v_ate - v_desde);

  -- O PASSO DO GRÁFICO DE PERÍODO. Um ano com um ponto por dia dá 365 colunas
  -- de 1 pixel — que não é um gráfico, é uma textura.
  v_dias := greatest(1, extract(epoch from (v_ate - v_desde)) / 86400.0);
  v_passo := case when v_dias <=  62 then 'day'
                  when v_dias <= 400 then 'week'
                  else 'month' end;

  -- SEM PERÍODO ANTERIOR, NÃO SE LÊ O PERÍODO ANTERIOR. E há um teto: comparar
  -- UM ANO com o ano anterior obrigaria a ler dois anos de mensagens para pôr
  -- uma setinha num cartão. Acima de 92 dias a comparação não sai.
  v_tem_antes := p_desde is not null
             and v_dias <= 92
             and v_ant >= coalesce(v_primeira, v_ate);
  if not v_tem_antes then v_ant := v_desde; end if;

  -- ------------------------------------------------------------------
  --  ATÉ ONDE É PRECISO LER PARA TRÁS
  -- ------------------------------------------------------------------
  -- Basta ler a partir de UMA JANELA antes do começo do período, e o motivo é
  -- exato, não aproximado:
  --
  --   Se a primeira mensagem de uma conversa dentro da leitura está em t, e
  --   t >= o começo do período, então não houve mensagem nenhuma entre
  --   (começo - janela) e t. O silêncio antes de t é, portanto, de pelo menos
  --   uma janela — e t abre um atendimento DE VERDADE, não por falta de
  --   informação.
  --
  --   E se a primeira mensagem lida está ANTES do começo do período, o
  --   atendimento que ela abre começa antes do período e sai da conta de
  --   qualquer forma, que é o que aconteceria com o verdadeiro também.
  v_leitura := least(v_desde, v_ant) - v_janela;

  -- As notas nunca saíram daqui: não são mensagem, e por isso ficam num número
  -- à parte em vez de engordar as enviadas.
  if to_regclass('public.notas') is not null then
    if exists (select 1 from information_schema.columns
                where table_schema = 'public' and table_name = 'notas' and column_name = 'autor_id') then
      execute 'select count(*) from notas where criado_em >= $1 and criado_em <= $2 and ($3 is null or autor_id = $3)'
        into v_notas using v_desde, v_ate, v_quem;
    elsif v_quem is null then
      execute 'select count(*) from notas where criado_em >= $1 and criado_em <= $2'
        into v_notas using v_desde, v_ate;
    end if;
  end if;

  with
  -- O corte é `v_leitura`, e não o começo do período: ver o raciocínio acima.
  base as (
    select conversa_id, advogado_id, criado_em, origem, rotulo, quem_id, quem_nome, e_aparelho, e_rotulo
    from painel_mensagens
    where origem in ('contato', 'advogado')
      and criado_em >= v_leitura
      and (p_telefone is null or advogado_id = p_telefone)
      and (p_departamento is null or advogado_id in (
            select a.id from advogados a where a.departamento_id = p_departamento))
  ),
  -- As de origem desconhecida ficam fora de `base` (não são nem recebida nem
  -- enviada), e por isso são contadas à parte — mas com os MESMOS recortes de
  -- lugar, senão elas apareceriam num painel filtrado por um telefone onde
  -- nunca estiveram.
  outras_cte as (
    select count(*) as n from painel_mensagens
    where origem not in ('contato', 'advogado')
      and criado_em >= v_desde and criado_em <= v_ate
      and (p_telefone is null or advogado_id = p_telefone)
      and (p_departamento is null or advogado_id in (
            select a.id from advogados a where a.departamento_id = p_departamento))
  ),
  marcada as (
    select b.*,
           case when lag(criado_em) over w is null
                  or criado_em - lag(criado_em) over w > v_janela
                then 1 else 0 end as abre
    from base b
    window w as (partition by conversa_id order by criado_em)
  ),
  sessoes as (
    select m.*,
           sum(abre) over (partition by conversa_id order by criado_em
                           rows between unbounded preceding and current row) as sessao
    from marcada m
  ),
  -- O "bloco" separa cada pergunta da sua resposta. Ele só avança quando
  -- COMEÇA uma sequência de mensagens do contato — então quatro mensagens
  -- seguidas do cliente e as nossas respostas caem todas no mesmo bloco.
  -- Em dois passos porque o Postgres não deixa uma janela dentro da outra.
  com_anterior as (
    select s.*,
           lag(origem) over (partition by conversa_id, sessao order by criado_em) as origem_anterior
    from sessoes s
  ),
  blocos as (
    select a.*,
           sum(case when origem = 'contato' and coalesce(origem_anterior, 'x') <> 'contato'
                    then 1 else 0 end)
             over (partition by conversa_id, sessao order by criado_em
                   rows between unbounded preceding and current row) as bloco
    from com_anterior a
  ),
  atend as (
    select
      conversa_id, sessao,
      min(criado_em) as inicio,
      max(criado_em) as fim,
      (array_agg(origem      order by criado_em))[1] as origem_inicio,
      (array_agg(advogado_id order by criado_em))[1] as advogado_id,
      min(criado_em) filter (where origem = 'advogado') as primeira_saida,
      -- QUEM PEGOU: quem mandou a primeira resposta de gente. Aparelho e rótulo
      -- de importação ficam de fora — nenhum dos dois atendeu ninguém.
      (array_agg(quem_id   order by criado_em)
         filter (where origem = 'advogado' and not e_aparelho and not e_rotulo and quem_id is not null))[1] as atendente_id,
      (array_agg(quem_nome order by criado_em)
         filter (where origem = 'advogado' and not e_aparelho and not e_rotulo and quem_nome is not null))[1] as atendente_nome,
      count(*) filter (where origem = 'contato')  as recebidas,
      count(*) filter (where origem = 'advogado') as enviadas
    from blocos
    group by 1, 2
  ),
  atend_marcado as (
    select a.*,
           case when origem_inicio = 'contato' and primeira_saida is not null
                then extract(epoch from primeira_saida - inicio) end as espera,
           (primeira_saida is null) as aguardando,
           (now() - fim) > v_janela as encerrado,
           timezone(v_fuso, inicio) as inicio_local
    from atend a
  ),
  -- O recorte por pessoa entra aqui, e não lá em cima: o atendimento existe
  -- inteiro, com todas as suas mensagens, e só depois se pergunta de quem ele é.
  meus as (
    select * from atend_marcado
    where inicio >= v_desde and inicio <= v_ate
      and (v_quem is null or atendente_id = v_quem)
  ),
  anteriores as (
    select count(*) as atendimentos
    from atend_marcado
    where inicio >= v_ant and inicio < v_desde
      and (v_quem is null or atendente_id = v_quem)
  ),
  respostas as (
    select conversa_id, sessao, bloco,
           min(criado_em) filter (where origem = 'contato')  as chegou,
           min(criado_em) filter (where origem = 'advogado') as respondeu,
           (array_agg(quem_id order by criado_em)
              filter (where origem = 'advogado' and not e_aparelho and not e_rotulo))[1] as quem
    from blocos
    group by 1, 2, 3
  ),
  respostas_ok as (
    select r.*, extract(epoch from r.respondeu - r.chegou) as segundos
    from respostas r
    where r.chegou is not null and r.respondeu is not null
      and r.chegou >= v_desde and r.chegou <= v_ate
  ),
  minhas_respostas as (
    select * from respostas_ok where v_quem is null or quem = v_quem
  ),
  -- As mensagens do período, cada uma sabendo de qual atendimento faz parte —
  -- é o que permite dizer que uma RECEBIDA é "minha": ela chegou num
  -- atendimento que eu peguei.
  msg as (
    select b.*, a.atendente_id as dono
    from blocos b
    join atend a on a.conversa_id = b.conversa_id and a.sessao = b.sessao
    where b.criado_em >= v_desde and b.criado_em <= v_ate
  ),
  minhas_msg as (
    select * from msg
    where v_quem is null
       or (origem = 'advogado' and quem_id = v_quem)
       or (origem = 'contato'  and dono    = v_quem)
  ),
  msg_ant as (
    select b.*, a.atendente_id as dono
    from blocos b
    join atend a on a.conversa_id = b.conversa_id and a.sessao = b.sessao
    where b.criado_em >= v_ant and b.criado_em < v_desde
      and (v_quem is null
           or (b.origem = 'advogado' and b.quem_id = v_quem)
           or (b.origem = 'contato'  and a.atendente_id = v_quem))
  ),
  -- ---- as séries ----
  eixo as (
    select generate_series(
             date_trunc(v_passo, timezone(v_fuso, v_desde)),
             date_trunc(v_passo, timezone(v_fuso, v_ate)),
             ('1 ' || v_passo)::interval) as quando
  ),
  atend_por_passo as (
    select date_trunc(v_passo, inicio_local) as quando, count(*) as n
    from meus group by 1
  ),
  msg_por_passo as (
    select date_trunc(v_passo, timezone(v_fuso, criado_em)) as quando,
           count(*) filter (where origem = 'advogado') as enviadas,
           count(*) filter (where origem = 'contato')  as recebidas
    from minhas_msg group by 1
  ),
  resp_por_passo as (
    select date_trunc(v_passo, timezone(v_fuso, chegou)) as quando,
           percentile_cont(0.5) within group (order by segundos) as resposta
    from minhas_respostas group by 1
  ),
  espera_por_passo as (
    select date_trunc(v_passo, inicio_local) as quando,
           percentile_cont(0.5) within group (order by espera) as espera
    from meus where espera is not null group by 1
  ),
  serie as (
    select to_char(e.quando, 'YYYY-MM-DD') as quando,
           coalesce(a.n, 0)          as atendimentos,
           coalesce(m.enviadas, 0)   as enviadas,
           coalesce(m.recebidas, 0)  as recebidas,
           -- Tempo fica NULO no dia sem resposta nenhuma, e não zero: zero
           -- seria "respondemos na hora", que é o contrário de "não houve".
           rp.resposta,
           ep.espera
    from eixo e
    left join atend_por_passo  a  on a.quando  = e.quando
    left join msg_por_passo    m  on m.quando  = e.quando
    left join resp_por_passo   rp on rp.quando = e.quando
    left join espera_por_passo ep on ep.quando = e.quando
    order by e.quando
  ),
  -- O mapa de horários: dia da semana × hora. Zero é resposta — a hora vazia
  -- diz tanto quanto a cheia —, então o quadriculado inteiro sai do banco.
  grade as (
    select d as dia, h as hora
    from generate_series(0, 6) d, generate_series(0, 23) h
  ),
  hora_cheia as (
    select extract(dow  from inicio_local)::int as dia,
           extract(hour from inicio_local)::int as hora,
           count(*) as n
    from meus group by 1, 2
  ),
  mapa as (
    select g.dia, g.hora, coalesce(hc.n, 0) as atendimentos
    from grade g left join hora_cheia hc on hc.dia = g.dia and hc.hora = g.hora
    order by g.dia, g.hora
  ),
  tel_atend as (
    select advogado_id, count(*) as atendimentos from meus group by 1
  ),
  tel_msg as (
    select advogado_id,
           count(*) filter (where origem = 'contato')  as recebidas,
           count(*) filter (where origem = 'advogado') as enviadas
    from minhas_msg group by 1
  ),
  telefones as (
    select coalesce(a.advogado_id, m.advogado_id) as advogado_id,
           coalesce(a.atendimentos, 0) as atendimentos,
           coalesce(m.recebidas, 0)    as recebidas,
           coalesce(m.enviadas, 0)     as enviadas
    from tel_atend a full join tel_msg m on m.advogado_id = a.advogado_id
  ),
  -- ---- o ranking: SEMPRE com todo mundo, é para isso que ele serve ----
  todos_atend as (
    select * from atend_marcado where inicio >= v_desde and inicio <= v_ate
  ),
  ranking_atend as (
    select case when atendente_id is not null then 'id:' || atendente_id::text
                else 'nome:' || coalesce(atendente_nome, '(sem nome)') end as chave,
           (array_agg(atendente_id   order by inicio desc))[1] as id,
           (array_agg(coalesce(atendente_nome, '(sem nome)') order by inicio desc))[1] as nome,
           count(*) as atendimentos,
           percentile_cont(0.5) within group (order by espera) as espera_mediana
    from todos_atend
    where atendente_id is not null or atendente_nome is not null
    group by 1
  ),
  ranking_msg as (
    select case when quem_id is not null then 'id:' || quem_id::text
                else 'nome:' || coalesce(quem_nome, '(sem nome)') end as chave,
           count(*) as enviadas
    from msg
    where origem = 'advogado' and not e_aparelho and not e_rotulo
    group by 1
  ),
  ranking_resp as (
    select 'id:' || quem::text as chave,
           percentile_cont(0.5) within group (order by segundos) as resposta_mediana
    from respostas_ok where quem is not null group by 1
  ),
  ranking as (
    select coalesce(a.chave, m.chave) as chave,
           a.id, a.nome,
           coalesce(a.atendimentos, 0) as atendimentos,
           coalesce(m.enviadas, 0)     as enviadas,
           a.espera_mediana,
           r.resposta_mediana
    from ranking_atend a
    full join ranking_msg m on m.chave = a.chave
    left join ranking_resp r on r.chave = coalesce(a.chave, m.chave)
  ),
  -- O que foi TIRADO da lista de gente, discriminado. Sair do ranking não é a
  -- mesma coisa que sumir.
  rotulos as (
    select rotulo as nome, count(*) as enviadas
    from msg where origem = 'advogado' and e_rotulo group by 1
  )
  select jsonb_build_object(
    'de',        to_char(v_desde, 'YYYY-MM-DD"T"HH24:MI:SSOF'),
    'ate',       to_char(v_ate,   'YYYY-MM-DD"T"HH24:MI:SSOF'),
    'fuso',      v_fuso,
    'passo',     v_passo,
    'janela_horas', extract(epoch from v_janela) / 3600,
    'so_meu',    (v_quem is not null),
    'quem',      v_quem,
    'telefone',  p_telefone,
    'departamento', p_departamento,
    'total', jsonb_build_object(
      'atendimentos', (select count(*) from meus),
      -- OS TRÊS ESTADOS SÃO EXCLUDENTES, e têm de somar o total: são as três
      -- fatias da mesma barra na tela. "Encerrado" exige `not aguardando`
      -- porque sem isso o atendimento que ninguém respondeu e que já esfriou
      -- entrava nas DUAS contas — e a barra somava mais do que o total.
      'aguardando',   (select count(*) from meus where aguardando),
      'em_andamento', (select count(*) from meus where not aguardando and not encerrado),
      'encerrados',   (select count(*) from meus where not aguardando and encerrado),
      'enviadas',     (select count(*) from minhas_msg where origem = 'advogado'),
      'recebidas',    (select count(*) from minhas_msg where origem = 'contato'),
      'notas',        v_notas,
      'respostas',        (select count(*) from minhas_respostas),
      'resposta_mediana', (select percentile_cont(0.5) within group (order by segundos) from minhas_respostas),
      'resposta_media',   (select avg(segundos) from minhas_respostas),
      'esperas',        (select count(*) from meus where espera is not null),
      'espera_mediana', (select percentile_cont(0.5) within group (order by espera) from meus where espera is not null),
      'espera_media',   (select avg(espera) from meus where espera is not null),
      -- Atendimentos que ninguém respondeu pelo Zorvin: ou ainda estão em pé,
      -- ou foram atendidos pelo aparelho. Sem dono, ficam fora do recorte de
      -- cada pessoa — e por isso a tela precisa dizer quantos são.
      'sem_atendente', (select count(*) from todos_atend where atendente_id is null and atendente_nome is null)
    ),
    'antes', jsonb_build_object(
      'atendimentos', (select atendimentos from anteriores),
      'enviadas',     (select count(*) from msg_ant where origem = 'advogado'),
      'recebidas',    (select count(*) from msg_ant where origem = 'contato'),
      'existe',       v_tem_antes
    ),
    'por_periodo',   coalesce((select jsonb_agg(to_jsonb(s)) from serie s), '[]'::jsonb),
    'por_hora',      coalesce((select jsonb_agg(to_jsonb(m)) from mapa m), '[]'::jsonb),
    'por_telefone',  coalesce((select jsonb_agg(to_jsonb(t)) from telefones t), '[]'::jsonb),
    'por_atendente', coalesce((select jsonb_agg(to_jsonb(r)) from ranking r), '[]'::jsonb),
    'por_rotulo',    coalesce((select jsonb_agg(to_jsonb(x)) from rotulos x), '[]'::jsonb),
    'aparelho',      (select count(*) from msg where origem = 'advogado' and e_aparelho),
    'sem_id',        (select count(*) from msg
                       where origem = 'advogado' and not e_aparelho and not e_rotulo and quem_id is null),
    'outras',        (select n from outras_cte)
  ) into v_saida;

  return v_saida;
end;
$function$
;

-- painel_numeros(p_desde timestamp with time zone)
CREATE OR REPLACE FUNCTION public.painel_numeros(p_desde timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
AS $function$
declare
  v_notas bigint := 0;
  v_saida jsonb;
begin
  if to_regclass('public.notas') is not null then
    execute 'select count(*) from notas where $1 is null or criado_em >= $1'
      into v_notas using p_desde;
  end if;

  with msg as (
    select * from painel_mensagens
    where p_desde is null or criado_em >= p_desde
  ),
  gente as (
    select case when quem_id is not null then 'id:' || quem_id::text
                else 'nome:' || coalesce(quem_nome, '(sem nome)') end as chave,
           (array_agg(quem_id order by criado_em desc))[1] as enviado_por_id,
           (array_agg(coalesce(quem_nome, '(sem nome)') order by criado_em desc))[1] as nome,
           count(*) as enviadas
    from msg
    where origem = 'advogado' and not e_aparelho and not e_rotulo
    group by 1
  ),
  rotulos as (
    select rotulo as nome, count(*) as enviadas
    from msg where origem = 'advogado' and e_rotulo group by 1
  ),
  tel as (
    select advogado_id,
           count(*) filter (where origem = 'contato')  as recebidas,
           count(*) filter (where origem = 'advogado') as enviadas
    from msg group by advogado_id
  )
  select jsonb_build_object(
    'recebidas', (select count(*) from msg where origem = 'contato'),
    'enviadas',  (select count(*) from msg where origem = 'advogado'),
    'outras',    (select count(*) from msg where origem not in ('contato', 'advogado')),
    'aparelho',  (select count(*) from msg where origem = 'advogado' and e_aparelho),
    'sem_id',    (select count(*) from msg
                   where origem = 'advogado' and not e_aparelho and not e_rotulo and quem_id is null),
    'notas',     v_notas,
    'por_telefone', coalesce((select jsonb_agg(to_jsonb(t)) from tel t), '[]'::jsonb),
    'por_pessoa',   coalesce((select jsonb_agg(to_jsonb(g)) from gente g), '[]'::jsonb),
    'por_rotulo',   coalesce((select jsonb_agg(to_jsonb(r)) from rotulos r), '[]'::jsonb)
  ) into v_saida;

  return v_saida;
end;
$function$
;

-- pode_ver_conversa(p_telefone_id uuid)
CREATE OR REPLACE FUNCTION public.pode_ver_conversa(p_telefone_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
  select zorvin_admin() or exists (
    select 1
      from permissoes p
      join advogados a on a.id = p_telefone_id
     where p.usuario_id = auth.uid()
       and (p.departamento_id is null or p.departamento_id = a.departamento_id)
       and (p.telefone_id     is null or p.telefone_id     = p_telefone_id)
  );
$function$
;

-- salvar_minha_foto(p_url text)
CREATE OR REPLACE FUNCTION public.salvar_minha_foto(p_url text)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  update usuarios
     set foto_url = nullif(btrim(p_url), '')
   where id = auth.uid();
$function$
;

-- zorvin_aberta_ou_aguardando(p_conversa uuid)
CREATE OR REPLACE FUNCTION public.zorvin_aberta_ou_aguardando(p_conversa uuid)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
        select case
                 when exists (select 1 from public.mensagens m
                               where m.conversa_id = p_conversa and m.origem = 'advogado'
                                 and not m.automatica)
                   or exists (select 1 from public.zorvin_tratamentos t
                               where t.conversa_id = p_conversa and t.desfeito_em is null)
                   -- SEM MENSAGEM DO CLIENTE não há quem esteja aguardando: é a
                   -- conversa que só tem o aviso automático (037).
                   or not exists (select 1 from public.mensagens m
                                   where m.conversa_id = p_conversa and m.origem = 'contato')
                 then 'aberto' else 'aguardando' end
      $function$
;

-- zorvin_acompanhamento_quem()
CREATE OR REPLACE FUNCTION public.zorvin_acompanhamento_quem()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
    begin
      if tg_op = 'INSERT' then
        new.criado_por := coalesce(auth.uid(), new.criado_por);
        new.criado_em := now();
        new.vale_desde := now();
        new.mudado_em := null;
        new.mudado_por := null;
      else
        new.criado_por := old.criado_por;
        new.criado_em := old.criado_em;
        new.vale_desde := case when new.dias is distinct from old.dias then now() else old.vale_desde end;
        new.mudado_em := now();
        new.mudado_por := coalesce(auth.uid(), new.mudado_por);
      end if;
      return new;
    end
    $function$
;

-- zorvin_acompanhar_funil(p_limite integer, p_por_pessoa integer)
CREATE OR REPLACE FUNCTION public.zorvin_acompanhar_funil(p_limite integer DEFAULT 50, p_por_pessoa integer DEFAULT 20)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    declare
      r            record;
      v_para       uuid;
      v_ve         boolean;
      v_tarefa     uuid;
      -- O DIA DO TETO é o de São Paulo, e não o da máquina (UTC).
      v_hoje       timestamptz := (date_trunc('day', now() at time zone 'America/Sao_Paulo'))
                                    at time zone 'America/Sao_Paulo';
      v_fechados   bigint[] := '{}';
      v_tem_ve     boolean := to_regprocedure('public.zorvin_ve_o_telefone(uuid,uuid)') is not null;
      v_criadas    integer := 0;
      v_fechadas   integer := 0;
      v_adiadas    integer := 0;
      v_puladas    integer := 0;
      v_limite     integer := greatest(least(coalesce(p_limite, 50), 200), 1);
      v_teto       integer := greatest(least(coalesce(p_por_pessoa, 20), 200), 1);
    begin
      -- 1. O LEMBRETE QUE A CONVERSA JÁ RESOLVEU SE FECHA: o cliente escreveu,
      -- a equipe respondeu, alguém deu "Já tratei", ou o cartão mudou de etapa
      -- depois de o lembrete nascer. Só os que o Zorvin criou.
      update public.zorvin_tarefas t set feita_em = now()
        from public.conversas c
       where c.id = t.conversa_id
         and t.feita_em is null and t.mensagem is not null and t.criada_por is null
         and (exists (select 1 from public.mensagens m
                       where m.conversa_id = t.conversa_id and m.criado_em > t.criada_em
                         and m.automatica is not true)
              or (to_jsonb(c) ->> 'tratada_em')::timestamptz > t.criada_em
              or exists (select 1 from public.zorvin_acompanhamentos_feitos f
                           join public.zorvin_cartoes k on k.id = f.cartao_id
                          where f.tarefa_id = t.id and k.movido_em > t.criada_em));
      get diagnostics v_fechadas = row_count;

      -- 2. O EXPEDIENTE (021). Fechado agora, o departamento espera abrir. A
      -- semana sem nenhum dia aberto não segura nada: "nunca lembrar" não é
      -- uma escolha que alguém faça na tela da resposta fora do horário.
      if to_regprocedure('public.zorvin_horario_de(jsonb,text,timestamptz)') is not null
         and to_regclass('public.zorvin_fora_do_horario') is not null then
        execute $q$
          select coalesce(array_agg(h.departamento_id), '{}')
            from (select f.departamento_id, public.zorvin_horario_de(f.semana, f.fuso, now()) as hr
                    from public.zorvin_fora_do_horario f) h
           where (h.hr ->> 'aberto')::boolean is false and h.hr ->> 'abre_em' is not null
        $q$ into v_fechados;
      end if;

      -- 3. QUEM VENCEU, a regra maior de cada cliente primeiro.
      for r in
        with cand as (
          select k.id as cartao_id, k.departamento_id, e.nome as etapa_nome,
                 a.id as acompanhamento_id, a.dias, a.texto, a.vale_desde,
                 cv.id as conversa_id, cv.advogado_id, cv.responsavel_id,
                 greatest(k.movido_em, uc.quando,
                          least(pt.quando,
                                case when cv.tratada_em > coalesce(uc.quando, '-infinity'::timestamptz)
                                     then cv.tratada_em end)) as desde
            from public.zorvin_cartoes k
            join public.zorvin_etapas e on e.id = k.etapa_id and e.ativo
            join public.zorvin_acompanhamentos a on a.etapa_id = k.etapa_id
            join public.contatos ct on ct.id = k.contato_id and ct.numero not like 'grupo:%'
            cross join lateral (
              select c.id, c.advogado_id,
                     (to_jsonb(c) ->> 'responsavel_id')::uuid as responsavel_id,
                     (to_jsonb(c) ->> 'tratada_em')::timestamptz as tratada_em
                from public.conversas c
                join public.advogados ad on ad.id = c.advogado_id
               where c.contato_id = k.contato_id
                 and ad.ativo is distinct from false
                 and coalesce((to_jsonb(c) ->> 'arquivada')::boolean, false) = false
                 and case when k.advogado_id is not null then c.advogado_id = k.advogado_id
                          else ad.departamento_id = k.departamento_id
                               and not exists (select 1 from public.zorvin_funis g
                                                where g.advogado_id = ad.id and g.ativo)
                     end
               order by c.ultima_atividade desc nulls last
               limit 1
            ) cv
            -- A ÚLTIMA DO CLIENTE…
            left join lateral (
              select m.criado_em as quando
                from public.mensagens m
               where m.conversa_id = cv.id and m.origem = 'contato'
               order by m.criado_em desc
               limit 1
            ) uc on true
            -- …E A PRIMEIRA DA EQUIPE DEPOIS DELA: as cobranças seguintes não
            -- recomeçam a conta.
            left join lateral (
              select m.criado_em as quando
                from public.mensagens m
               where m.conversa_id = cv.id and m.origem = 'advogado' and m.automatica is not true
                 and m.criado_em > coalesce(uc.quando, '-infinity'::timestamptz)
               order by m.criado_em
               limit 1
            ) pt on true
           where (k.advogado_id is null
                  or exists (select 1 from public.zorvin_funis g where g.advogado_id = k.advogado_id and g.ativo))
             and not (k.departamento_id = any (v_fechados))
             -- A EQUIPE JÁ PLANEJOU: uma agendada esperando a hora.
             and not exists (select 1 from public.fila_envio fe
                              where fe.conversa_id = cv.id and fe.status = 'pendente'
                                and fe.agendada_para > now())
        )
        , vencidas as (
          select c.*, c.desde + make_interval(days => c.dias) as vence
            from cand c
           where now() >= c.desde + make_interval(days => c.dias)
             -- VALE PARA O QUE VENCE DEPOIS DE A REGRA EXISTIR.
             and c.desde + make_interval(days => c.dias) >= c.vale_desde
             and not exists (select 1 from public.zorvin_acompanhamentos_feitos f
                              where f.cartao_id = c.cartao_id and f.acompanhamento_id = c.acompanhamento_id
                                and f.desde = c.desde)
        )
        select v.*,
               row_number() over (partition by v.cartao_id order by v.dias desc) as rn,
               first_value(v.vence) over (partition by v.cartao_id order by v.dias desc) as vence_do_cliente
          from vencidas v
         order by vence_do_cliente, v.cartao_id, rn
         limit v_limite * 5
      loop
        exit when v_criadas >= v_limite and r.rn = 1;

        -- UM LEMBRETE DE ACOMPANHAMENTO ABERTO POR CONVERSA. É também o que
        -- faz valer "uma regra por silêncio": a maior vencida vem primeiro
        -- (`rn`) e vira tarefa, e as menores do mesmo cliente encontram o
        -- lembrete dela aberto e são dadas por feitas, sem tarefa.
        if exists (select 1 from public.zorvin_tarefas t
                    where t.conversa_id = r.conversa_id and t.feita_em is null and t.mensagem is not null) then
          insert into public.zorvin_acompanhamentos_feitos (cartao_id, acompanhamento_id, desde, pulado)
          values (r.cartao_id, r.acompanhamento_id, r.desde, 'já havia um lembrete aberto')
          on conflict (cartao_id, acompanhamento_id, desde) do nothing;
          v_puladas := v_puladas + 1;
          continue;
        end if;

        -- QUEM RECEBE: o responsável; sem ele, quem da equipe escreveu por
        -- último (a automática e a mandada pelo celular não têm quem).
        v_para := r.responsavel_id;
        if v_para is null then
          select (to_jsonb(m) ->> 'enviado_por_id')::uuid into v_para
            from public.mensagens m
           where m.conversa_id = r.conversa_id and m.origem = 'advogado'
             and m.automatica is not true
             and (to_jsonb(m) ->> 'enviado_por_id') is not null
           order by m.criado_em desc
           limit 1;
        end if;
        -- DESATIVADO, OU SEM VER O TELEFONE, a tarefa nasce sem dono.
        if v_para is not null then
          if not exists (select 1 from public.usuarios u
                          where u.id = v_para and u.ativo is distinct from false) then
            v_para := null;
          elsif v_tem_ve then
            execute 'select public.zorvin_ve_o_telefone($1, $2)' into v_ve using v_para, r.advogado_id;
            if v_ve is not true then v_para := null; end if;
          end if;
        end if;

        -- O TETO POR PESSOA, por dia de São Paulo. O que passar espera amanhã.
        if (select count(*) from public.zorvin_acompanhamentos_feitos f
             where f.pulado is null and f.criado_em >= v_hoje
               and f.para_quem is not distinct from v_para) >= v_teto then
          v_adiadas := v_adiadas + 1;
          continue;
        end if;

        insert into public.zorvin_tarefas (conversa_id, texto, vence_em, para_quem, mensagem)
        values (r.conversa_id,
                left(format('Acompanhar o cliente em “%s” (lembrete de %s %s).',
                            r.etapa_nome, r.dias, case when r.dias = 1 then 'dia' else 'dias' end), 500),
                now(), v_para, r.texto)
        returning id into v_tarefa;
        insert into public.zorvin_acompanhamentos_feitos (cartao_id, acompanhamento_id, desde, tarefa_id, para_quem)
        values (r.cartao_id, r.acompanhamento_id, r.desde, v_tarefa, v_para);
        v_criadas := v_criadas + 1;
      end loop;

      return jsonb_build_object('criadas', v_criadas, 'fechadas', v_fechadas,
                                'adiadas', v_adiadas, 'puladas', v_puladas);
    end
    $function$
;

-- zorvin_admin()
CREATE OR REPLACE FUNCTION public.zorvin_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
  select coalesce((select u.admin and u.ativo from usuarios u where u.id = auth.uid()), false);
$function$
;

-- zorvin_arquivada_fica_finalizada()
CREATE OR REPLACE FUNCTION public.zorvin_arquivada_fica_finalizada()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not coalesce(new.arquivada, false) or coalesce(old.arquivada, false) then
    return new;
  end if;
  begin
    if new.protocolo is not null then
      update public.zorvin_atendimentos
         set finalizado_em = greatest(now(), aberto_em), finalizado_por = auth.uid()
       where protocolo = new.protocolo and conversa_id = new.id and finalizado_em is null;
    end if;
    if new.situacao is distinct from 'finalizado' then
      new.tratada_em := greatest(new.tratada_em, now());
    end if;
    new.situacao := 'finalizado';
    new.esperando_desde := null;
  exception when others then
    raise warning 'Zorvin: arquivar não finalizou a conversa (%): %', sqlstate, sqlerrm;
  end;
  return new;
end
$function$
;

-- zorvin_assuntos_em_ordem()
CREATE OR REPLACE FUNCTION public.zorvin_assuntos_em_ordem()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
    begin
      perform public.zorvin_ordenar_assuntos();
      return null;
    end
    $function$
;

-- zorvin_atencao_avisar(p_limite integer, p_por_pessoa integer, p_por_volta integer)
CREATE OR REPLACE FUNCTION public.zorvin_atencao_avisar(p_limite integer DEFAULT 20, p_por_pessoa integer DEFAULT 20, p_por_volta integer DEFAULT 5)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  r          record;
  m          record;
  v_limite   integer := greatest(least(coalesce(p_limite, 20), 200), 1);
  v_tem_ve   boolean := to_regprocedure('public.zorvin_ve_o_telefone(uuid,uuid)') is not null;
  v_fechados bigint[] := '{}';
  v_notas    integer := 0;
  v_ve       boolean;
  v_resp     uuid;
  v_nota     uuid;
  v_nota_txt text;
  v_ref_txt  text;
  v_n        integer;
begin
  -- SEM A LISTA FRESCA, NADA (a régua do 068).
  if to_regprocedure('public.zorvin_atencao_fresca(integer)') is null or not public.zorvin_atencao_fresca()
     or exists (select 1 from public.zorvin_atencao_marca mk where mk.sem_vantoro) then
    return jsonb_build_object('notas', 0, 'tarefas', 0, 'adiadas', 0, 'fechadas', 0, 'sem_lista', true);
  end if;
  perform pg_advisory_xact_lock(hashtext('zorvin_atencao_avisar'));

  -- O EXPEDIENTE (021): o departamento fechado agora espera abrir.
  if to_regprocedure('public.zorvin_horario_de(jsonb,text,timestamptz)') is not null
     and to_regclass('public.zorvin_fora_do_horario') is not null then
    execute $q$
      select coalesce(array_agg(h.departamento_id), '{}')
        from (select fh.departamento_id, public.zorvin_horario_de(fh.semana, fh.fuso, now()) as hr
                from public.zorvin_fora_do_horario fh) h
       where (h.hr ->> 'aberto')::boolean is false and h.hr ->> 'abre_em' is not null
    $q$ into v_fechados;
  end if;

  for r in
    select c.id as conversa_id, c.advogado_id, c.contato_id, c.responsavel_id, a.departamento_id,
           c.esperando_desde, public.zorvin_atencao_do_contato(c.contato_id) as atencao
      from public.conversas c
      join public.advogados a on a.id = c.advogado_id
      join public.contatos ct on ct.id = c.contato_id
      cross join lateral (select mm.id from public.mensagens mm
                           where mm.conversa_id = c.id and mm.origem = 'contato'
                           order by mm.criado_em desc, mm.id desc limit 1) uc
      join public.zorvin_quazar_faxina q on q.conversa_id = c.id and q.cliente_ate_id = uc.id
     where c.situacao is distinct from 'finalizado'
       and coalesce((to_jsonb(c) ->> 'arquivada')::boolean, false) = false
       and c.esperando_desde is not null
       and ct.numero not like 'grupo:%'
       and a.ativo is not false
       and not (a.departamento_id = any (v_fechados))
       and (q.status in ('pendente', 'retomar')
            or (q.status in ('retomada', 'finalizada') and q.retomada_em is not null))
       and not exists (select 1 from public.fila_envio fe
                        where fe.conversa_id = c.id and fe.status in ('pendente', 'enviando'))
       and public.zorvin_pede_atencao(c.contato_id)
     order by c.esperando_desde, c.id
  loop
    exit when v_notas >= v_limite;

    v_resp := null;
    if r.responsavel_id is not null
       and exists (select 1 from public.usuarios us where us.id = r.responsavel_id and us.ativo is not false) then
      v_ve := true;
      if v_tem_ve then
        execute 'select public.zorvin_ve_o_telefone($1, $2)' into v_ve using r.responsavel_id, r.advogado_id;
      end if;
      if coalesce(v_ve, false) then v_resp := r.responsavel_id; end if;
    end if;

    for m in
      select (e ->> 'cliente_id')::bigint as cliente_id, 'os'::text as motivo,
             coalesce(nullif(btrim(e -> 'ordem_servico' ->> 'id'), ''), 'os') as referencia,
             e -> 'ordem_servico' as dados
        from jsonb_array_elements(r.atencao) e
       where jsonb_typeof(e -> 'ordem_servico') = 'object'
      union all
      select (e ->> 'cliente_id')::bigint, 'blindagem', 'blindagem', e -> 'blindagem'
        from jsonb_array_elements(r.atencao) e
       where e -> 'blindagem' -> 'precisa_blindar' = 'true'::jsonb
    loop
      exit when v_notas >= v_limite;
      continue when exists (select 1 from public.zorvin_atencao_avisos av
                             where av.conversa_id = r.conversa_id and av.cliente_id = m.cliente_id
                               and av.motivo = m.motivo and av.referencia = m.referencia);

      if m.motivo = 'os' then
        v_n := case when (m.dados ->> 'pendencias') ~ '^\d+$' then least((m.dados ->> 'pendencias')::bigint, 9999)::integer else 0 end;
        v_ref_txt := case when m.referencia = 'os' then 'uma Ordem de Serviço' else 'a Ordem de Serviço nº ' || m.referencia end;
        v_nota_txt := 'O cliente espera resposta, e não finalizei esta conversa porque ele tem ' || v_ref_txt || ' aberta no Vantoro'
          || case when v_n > 0 then ', com ' || v_n || ' pendência' || case when v_n > 1 then 's' else '' end else '' end
          || '. Responsável pela OS: '
          || coalesce(nullif(btrim(m.dados -> 'responsavel' ->> 'nome'), ''), 'ninguém no Vantoro') || '.'
          || coalesce(' Pendências com: ' || (
               select string_agg(distinct nullif(btrim(pe ->> 'nome'), ''), ', ')
                 from jsonb_array_elements(case when jsonb_typeof(m.dados -> 'responsaveis_das_pendencias') = 'array'
                                                then m.dados -> 'responsaveis_das_pendencias' else '[]'::jsonb end) pe) || '.', '')
          || ' As tarefas atrasadas da OS aparecem no alto desta conversa e na Ficha no Vantoro.';
      else
        v_nota_txt := 'O cliente espera resposta, e não finalizei esta conversa porque ele tem ação de 2024 para trás e a blindagem ainda não está completa no Vantoro'
          || case when (m.dados ->> 'total') ~ '^\d+$'
                  then ' (' || coalesce(nullif(m.dados ->> 'blindadas', ''), '0') || ' de ' || (m.dados ->> 'total') || ' ações blindadas)'
                  else '' end
          || '. ' || case when v_resp is not null
                          then 'Esta conversa está com ' || coalesce((select nullif(btrim(us.nome), '') from public.usuarios us where us.id = v_resp), 'alguém da equipe') || '.'
                          else 'Esta conversa ainda não tem responsável.' end;
      end if;

      insert into public.notas (conversa_id, texto, autor)
      values (r.conversa_id, left(v_nota_txt, 2000), 'Quazar') returning id into v_nota;
      insert into public.zorvin_atencao_avisos (conversa_id, cliente_id, motivo, referencia, nota_id)
      values (r.conversa_id, m.cliente_id, m.motivo, m.referencia, v_nota);
      v_notas := v_notas + 1;
    end loop;
  end loop;

  return jsonb_build_object('notas', v_notas, 'tarefas', 0, 'adiadas', 0, 'fechadas', 0);
end
$function$
;

-- zorvin_atencao_do_contato(p_contato uuid)
CREATE OR REPLACE FUNCTION public.zorvin_atencao_do_contato(p_contato uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('cliente_id', a.cliente_id, 'ordem_servico', a.ordem_servico,
                                               'blindagem', a.blindagem) order by a.cliente_id), '[]'::jsonb)
    from public.zorvin_atencao a
   where a.cliente_id in (
           select k.cliente_id from public.contatos ct
             join public.zorvin_atencao_chaves k on k.chave = public.zorvin_chave_do_telefone(ct.numero)
            where ct.id = p_contato and ct.numero not like 'grupo:%'
           union
           select (to_jsonb(ct) ->> 'vantoro_cliente_id')::bigint from public.contatos ct
            where ct.id = p_contato and (to_jsonb(ct) ->> 'vantoro_cliente_id') ~ '^\d+$')
$function$
;

-- zorvin_atencao_fresca(p_horas integer)
CREATE OR REPLACE FUNCTION public.zorvin_atencao_fresca(p_horas integer DEFAULT 36)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.zorvin_atencao_marca m
                  where m.trocada_em > now() - make_interval(hours => greatest(p_horas, 1)))
$function$
;

-- zorvin_atencao_trocar(p_clientes jsonb, p_sem_vantoro boolean)
CREATE OR REPLACE FUNCTION public.zorvin_atencao_trocar(p_clientes jsonb, p_sem_vantoro boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_antes  integer;
  v_novos  integer;
  v_chaves integer;
begin
  if p_clientes is null or jsonb_typeof(p_clientes) <> 'array' then
    raise exception 'a lista do Vantoro tem de ser uma lista' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtext('zorvin_atencao_trocar'));
  select count(*) into v_antes from public.zorvin_atencao;
  select count(distinct e ->> 'id') into v_novos from jsonb_array_elements(p_clientes) e
   where (e ->> 'id') ~ '^\d+$';
  if not p_sem_vantoro and v_antes >= 20 and v_novos * 2 < v_antes then
    return jsonb_build_object('trocada', false, 'antes', v_antes, 'novos', v_novos,
      'motivo', 'a lista encolheu mais da metade de uma vez; a de antes continua valendo');
  end if;
  -- `where true`, e não um DELETE solto: o pg_safeupdate da Supabase recusa
  -- o DELETE sem WHERE em todo pedido que vem pelo PostgREST.
  delete from public.zorvin_atencao_chaves where true;
  delete from public.zorvin_atencao where true;
  insert into public.zorvin_atencao (cliente_id, ordem_servico, blindagem, telefones)
  select distinct on ((e ->> 'id')::bigint) (e ->> 'id')::bigint,
         case when jsonb_typeof(e -> 'ordem_servico') = 'object' then e -> 'ordem_servico' end,
         case when jsonb_typeof(e -> 'blindagem') = 'object' then e -> 'blindagem' end,
         coalesce(array(select regexp_replace(t, '\D', '', 'g')
                          from jsonb_array_elements_text(
                                 case when jsonb_typeof(e -> 'telefones') = 'array' then e -> 'telefones' else '[]'::jsonb end) t
                         where regexp_replace(t, '\D', '', 'g') <> ''), '{}')
    from jsonb_array_elements(p_clientes) e
   where (e ->> 'id') ~ '^\d+$'
   order by (e ->> 'id')::bigint;
  insert into public.zorvin_atencao_chaves (chave, cliente_id)
  select distinct public.zorvin_chave_do_telefone(t), a.cliente_id
    from public.zorvin_atencao a cross join unnest(a.telefones) t
   where public.zorvin_chave_do_telefone(t) is not null
  on conflict do nothing;
  get diagnostics v_chaves = row_count;
  insert into public.zorvin_atencao_marca (id, trocada_em, clientes, sem_vantoro)
  values (true, now(), v_novos, p_sem_vantoro)
  on conflict (id) do update set trocada_em = excluded.trocada_em, clientes = excluded.clientes,
                                 sem_vantoro = excluded.sem_vantoro;
  return jsonb_build_object('trocada', true, 'antes', v_antes, 'clientes', v_novos, 'chaves', v_chaves);
end
$function$
;

-- zorvin_atendimento_abre(p_conversa uuid, p_quando timestamp with time zone, p_origem text, p_por uuid, p_resposta timestamp with time zone, OUT o_id uuid, OUT o_protocolo text)
CREATE OR REPLACE FUNCTION public.zorvin_atendimento_abre(p_conversa uuid, p_quando timestamp with time zone, p_origem text, p_por uuid, p_resposta timestamp with time zone, OUT o_id uuid, OUT o_protocolo text)
 RETURNS record
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    begin
      insert into public.zorvin_atendimentos
             (protocolo, conversa_id, aberto_em, origem, aberto_por, primeira_resposta_em)
      values (public.zorvin_proximo_protocolo(p_quando), p_conversa, p_quando, p_origem, p_por, p_resposta)
      returning id, protocolo into o_id, o_protocolo;
    end
    $function$
;

-- zorvin_atendimento_ciclos(p_conversa uuid)
CREATE OR REPLACE FUNCTION public.zorvin_atendimento_ciclos(p_conversa uuid)
 RETURNS TABLE(aberto_em timestamp with time zone, origem text, primeira_resposta_em timestamp with time zone, finalizado_em timestamp with time zone, finalizado_por uuid, cliques timestamp with time zone[])
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
      declare
        k          record;
        v_tem      boolean := false;   -- já há um atendimento montado, fechado
        v_aberto   timestamptz;
        v_origem   text;
        v_fim      timestamptz;
        v_por      uuid;
        v_cliques  timestamptz[];
        v_t        timestamptz;
        v_o        text;
      begin
        for k in
          select t.quando, (array_agg(t.quem))[1] as quem
            from public.zorvin_tratamentos t
           where t.conversa_id = p_conversa and t.desfeito_em is null
           group by t.quando
           order by t.quando
        loop
          if not v_tem then
            select m.criado_em, m.origem into v_t, v_o
              from public.mensagens m
             where m.conversa_id = p_conversa and m.origem in ('contato', 'advogado') and not m.automatica
               and m.criado_em <= k.quando
             order by m.criado_em
             limit 1;
            v_aberto  := coalesce(v_t, k.quando);
            v_origem  := case when v_o = 'contato' then 'cliente' else 'equipe' end;
            v_fim     := k.quando;
            v_por     := k.quem;
            v_cliques := array[k.quando];
            v_tem     := true;
          else
            select min(m.criado_em) into v_t
              from public.mensagens m
             where m.conversa_id = p_conversa and m.origem = 'contato'
               and m.criado_em > v_fim and m.criado_em <= k.quando;
            if v_t is null then
              v_cliques := v_cliques || k.quando;
            else
              aberto_em := v_aberto; origem := v_origem; finalizado_em := v_fim;
              finalizado_por := v_por; cliques := v_cliques;
              primeira_resposta_em := (select min(m.criado_em) from public.mensagens m
                                        where m.conversa_id = p_conversa and m.origem = 'advogado' and not m.automatica
                                          and m.criado_em >= v_aberto and m.criado_em <= v_fim);
              return next;
              v_aberto  := v_t;
              v_origem  := 'cliente';
              v_fim     := k.quando;
              v_por     := k.quem;
              v_cliques := array[k.quando];
            end if;
          end if;
        end loop;

        if v_tem then
          aberto_em := v_aberto; origem := v_origem; finalizado_em := v_fim;
          finalizado_por := v_por; cliques := v_cliques;
          primeira_resposta_em := (select min(m.criado_em) from public.mensagens m
                                    where m.conversa_id = p_conversa and m.origem = 'advogado' and not m.automatica
                                      and m.criado_em >= v_aberto and m.criado_em <= v_fim);
          return next;
          -- O QUE O CLIENTE ESCREVEU DEPOIS DO ÚLTIMO "JÁ TRATEI" abre o
          -- atendimento de agora — "a conversa deve ficar aberta novamente".
          select min(m.criado_em) into v_t
            from public.mensagens m
           where m.conversa_id = p_conversa and m.origem = 'contato' and m.criado_em > v_fim;
          if v_t is not null then
            aberto_em := v_t; origem := 'cliente'; finalizado_em := null;
            finalizado_por := null; cliques := null;
            primeira_resposta_em := (select min(m.criado_em) from public.mensagens m
                                      where m.conversa_id = p_conversa and m.origem = 'advogado' and not m.automatica
                                        and m.criado_em >= v_t);
            return next;
          end if;
        else
          -- SEM "JÁ TRATEI" NENHUM: um atendimento só, aberto, desde a
          -- primeira mensagem. Sem mensagem, nenhum.
          select m.criado_em, m.origem into v_t, v_o
            from public.mensagens m
           where m.conversa_id = p_conversa and m.origem in ('contato', 'advogado') and not m.automatica
           order by m.criado_em
           limit 1;
          if v_t is not null then
            aberto_em := v_t;
            origem := case when v_o = 'contato' then 'cliente' else 'equipe' end;
            finalizado_em := null; finalizado_por := null; cliques := null;
            primeira_resposta_em := (select min(m.criado_em) from public.mensagens m
                                      where m.conversa_id = p_conversa and m.origem = 'advogado' and not m.automatica
                                        and m.criado_em >= v_t);
            return next;
          end if;
        end if;
        return;
      end
      $function$
;

-- zorvin_aviso_passa_ao_advogado(p_conversa uuid, p_login text)
CREATE OR REPLACE FUNCTION public.zorvin_aviso_passa_ao_advogado(p_conversa uuid, p_login text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    declare
      v_login   text := lower(btrim(coalesce(p_login, '')));
      v_conv    record;
      v_pessoa  record;
      v_quantas integer;
    begin
      if v_login = '' then
        return jsonb_build_object('passou', false, 'motivo', 'sem_login');
      end if;
      select c.id, c.advogado_id, c.responsavel_id into v_conv
        from public.conversas c where c.id = p_conversa;
      if not found then
        return jsonb_build_object('passou', false, 'motivo', 'conversa_nao_achada');
      end if;

      select count(*) into v_quantas from public.usuarios u where lower(btrim(u.login)) = v_login;
      if v_quantas = 0 then
        return jsonb_build_object('passou', false, 'motivo', 'login_nao_achado');
      end if;
      if v_quantas > 1 then
        return jsonb_build_object('passou', false, 'motivo', 'login_repetido');
      end if;
      select u.id, u.nome, u.ativo into v_pessoa
        from public.usuarios u where lower(btrim(u.login)) = v_login;
      if v_pessoa.ativo is false then
        return jsonb_build_object('passou', false, 'motivo', 'desativado', 'nome', v_pessoa.nome);
      end if;
      if not public.zorvin_ve_o_telefone(v_pessoa.id, v_conv.advogado_id) then
        return jsonb_build_object('passou', false, 'motivo', 'nao_ve_a_linha', 'nome', v_pessoa.nome);
      end if;
      if v_conv.responsavel_id = v_pessoa.id then
        return jsonb_build_object('passou', false, 'motivo', 'ja_era_dele', 'nome', v_pessoa.nome);
      end if;

      update public.conversas
         set responsavel_id = v_pessoa.id, responsavel_em = now(), responsavel_por = null
       where id = p_conversa;
      return jsonb_build_object('passou', true, 'para', v_pessoa.id, 'nome', v_pessoa.nome,
                                'antes', v_conv.responsavel_id);
    end
    $function$
;

-- zorvin_carencia_da_espera()
CREATE OR REPLACE FUNCTION public.zorvin_carencia_da_espera()
 RETURNS interval
 LANGUAGE sql
 IMMUTABLE
AS $function$ select interval '30 minutes' $function$
;

-- zorvin_cartao_confere()
CREATE OR REPLACE FUNCTION public.zorvin_cartao_confere()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
    begin
      if not exists (select 1 from public.zorvin_etapas e
                      where e.id = new.etapa_id
                        and e.departamento_id = new.departamento_id
                        and e.advogado_id is not distinct from new.advogado_id) then
        raise exception 'Esta etapa não é deste funil.'
          using errcode = '23514';
      end if;
      if tg_op = 'UPDATE' and new.etapa_id is distinct from old.etapa_id then
        new.movido_em := now();
        new.movido_por := coalesce(auth.uid(), new.movido_por);
      elsif tg_op = 'INSERT' then
        new.movido_por := coalesce(auth.uid(), new.movido_por);
      end if;
      -- O QUE A IA FEZ, SÓ A PONTE ESCREVE (044). O painel grava como
      -- `authenticated`: o que ele mandar nessas duas colunas é desfeito, e a
      -- etapa que uma pessoa muda perde o motivo da IA.
      if current_user in ('authenticated', 'anon') then
        if tg_op = 'INSERT' then
          new.ia_motivo := null;
          new.ia_leu_ate := null;
        else
          new.ia_leu_ate := old.ia_leu_ate;
          new.ia_motivo := case when new.etapa_id is distinct from old.etapa_id
                                then null else old.ia_motivo end;
        end if;
      end if;
      return new;
    end
    $function$
;

-- zorvin_cartao_historico()
CREATE OR REPLACE FUNCTION public.zorvin_cartao_historico()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    declare
      v_ia boolean;
    begin
      if tg_op = 'INSERT' then
        v_ia := auth.uid() is null and new.ia_motivo is not null;
        insert into public.zorvin_movimentos (contato_id, departamento_id, advogado_id, de_etapa, para_etapa, quem,
                                              pela_ia, motivo)
        values (new.contato_id, new.departamento_id, new.advogado_id, null, new.etapa_id, auth.uid(),
                v_ia, case when v_ia then new.ia_motivo end);
      elsif tg_op = 'UPDATE' then
        if new.etapa_id is distinct from old.etapa_id then
          v_ia := auth.uid() is null and new.ia_motivo is not null;
          insert into public.zorvin_movimentos (contato_id, departamento_id, advogado_id, de_etapa, para_etapa, quem,
                                                pela_ia, motivo)
          values (new.contato_id, new.departamento_id, new.advogado_id, old.etapa_id, new.etapa_id, auth.uid(),
                  v_ia, case when v_ia then new.ia_motivo end);
        end if;
      elsif tg_op = 'DELETE' then
        insert into public.zorvin_movimentos (contato_id, departamento_id, advogado_id, de_etapa, para_etapa, quem)
        values (old.contato_id, old.departamento_id, old.advogado_id, old.etapa_id, null, auth.uid());
      end if;
      return null;
    end
    $function$
;

-- zorvin_chave_da_etiqueta(p_nome text)
CREATE OR REPLACE FUNCTION public.zorvin_chave_da_etiqueta(p_nome text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
  select upper(btrim(regexp_replace(translate(coalesce(p_nome, ''),
           'áàâãäéèêëíìîïóòôõöúùûüçñÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇÑ',
           'aaaaaeeeeiiiiooooouuuucnAAAAAEEEEIIIIOOOOOUUUUCN'), '\s+', ' ', 'g')))
$function$
;

-- zorvin_chave_do_assunto(p_nome text)
CREATE OR REPLACE FUNCTION public.zorvin_chave_do_assunto(p_nome text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
      select lower(translate(btrim(coalesce(p_nome, '')),
                             'ÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇÑáàâãäéèêëíìîïóòôõöúùûüçñ',
                             'AAAAAEEEEIIIIOOOOOUUUUCNaaaaaeeeeiiiiooooouuuucn'))
    $function$
;

-- zorvin_chave_do_telefone(p_numero text)
CREATE OR REPLACE FUNCTION public.zorvin_chave_do_telefone(p_numero text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
  select case when length(d) < 10 then null else left(d, 2) || right(d, 8) end
    from (select case when length(x) in (12, 13) and left(x, 2) = '55' then substr(x, 3) else x end as d
            from (select regexp_replace(coalesce(p_numero, ''), '\D', '', 'g') as x) a) b
$function$
;

-- zorvin_clientes_sem_resposta()
CREATE OR REPLACE FUNCTION public.zorvin_clientes_sem_resposta()
 RETURNS TABLE(conversa_id uuid, advogado_id uuid, departamento_id bigint, protocolo text, aberto_em timestamp with time zone, responsavel_id uuid, minutos integer, limite integer, contato jsonb)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
      select c.id, c.advogado_id, a.departamento_id, z.protocolo, z.aberto_em,
             (to_jsonb(c) ->> 'responsavel_id')::uuid,
             m.minutos, coalesce(v.minutos, 30), to_jsonb(ct)
        from public.zorvin_atendimentos z
        join public.conversas c on c.id = z.conversa_id and c.protocolo = z.protocolo
        join public.advogados a on a.id = c.advogado_id
        join public.contatos ct on ct.id = c.contato_id
        left join public.zorvin_aviso_de_espera v on v.departamento_id = a.departamento_id
        left join public.zorvin_fora_do_horario f on f.departamento_id = a.departamento_id
        cross join lateral (
          select public.zorvin_minutos_no_expediente(f.semana, f.fuso, z.aberto_em, now()) as minutos
        ) m
       where z.origem = 'cliente'
         and z.primeira_resposta_em is null
         and z.finalizado_em is null
         and z.aberto_em > now() - interval '7 days'
         and coalesce(v.ligado, true)
         and a.ativo is distinct from false
         and not coalesce((to_jsonb(c) ->> 'arquivada')::boolean, false)
         and ct.numero not like 'grupo:%'
         and m.minutos >= coalesce(v.minutos, 30)
       order by m.minutos desc, z.aberto_em
    $function$
;

-- zorvin_contar_situacoes(p_telefone uuid, p_responsaveis uuid[], p_sem_responsavel boolean)
CREATE OR REPLACE FUNCTION public.zorvin_contar_situacoes(p_telefone uuid, p_responsaveis uuid[] DEFAULT NULL::uuid[], p_sem_responsavel boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
      select jsonb_build_object(
               'aguardando', count(*) filter (where c.situacao = 'aguardando'),
               'aberto',     count(*) filter (where c.situacao = 'aberto'),
               'finalizado', count(*) filter (where c.situacao = 'finalizado'),
               'nao_lidas',  jsonb_build_object(
                 'aguardando', count(*) filter (where c.situacao = 'aguardando' and coalesce(c.nao_lidas, 0) > 0),
                 'aberto',     count(*) filter (where c.situacao = 'aberto' and coalesce(c.nao_lidas, 0) > 0),
                 'finalizado', count(*) filter (where c.situacao = 'finalizado' and coalesce(c.nao_lidas, 0) > 0)))
        from public.conversas c
       where c.advogado_id = p_telefone
         and not coalesce((to_jsonb(c) ->> 'arquivada')::boolean, false)
         and exists (select 1 from public.mensagens m where m.conversa_id = c.id)
         and (   (coalesce(cardinality(p_responsaveis), 0) = 0 and not coalesce(p_sem_responsavel, false))
              or c.responsavel_id = any(p_responsaveis)
              or (coalesce(p_sem_responsavel, false) and c.responsavel_id is null))
    $function$
;

-- zorvin_controle_atendimento(p_dias integer, p_limite integer, p_finalizados integer)
CREATE OR REPLACE FUNCTION public.zorvin_controle_atendimento(p_dias integer DEFAULT 60, p_limite integer DEFAULT 3000, p_finalizados integer DEFAULT 500)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
declare
  v_linhas jsonb;
  v_dias   interval := make_interval(days => greatest(coalesce(p_dias, 60), 1));
begin
  with
  -- QUAIS CONVERSAS: as abertas e as finalizadas, cada grupo com o seu corte.
  -- Só os ids e a ordem; o resto é buscado uma vez só, mais abaixo.
  abertas as (
    select c.id, 0 as grupo,
           coalesce(c.esperando_desde, 'infinity'::timestamptz) as o1,
           -(extract(epoch from coalesce(c.ultima_atividade, '-infinity'::timestamptz))) as o2
      from conversas c
      join advogados a  on a.id = c.advogado_id
      join contatos  ct on ct.id = c.contato_id
     where coalesce(c.situacao, 'aberto') <> 'finalizado'
       and not coalesce(c.arquivada, false)
       and coalesce(a.ativo, true)
       and ct.numero not like 'grupo:%'
       -- TODA conversa esperando entra, por velha que seja a espera: é ela que
       -- a tela existe para mostrar. As outras, só com movimento recente.
       and (c.esperando_desde is not null or c.ultima_atividade >= now() - v_dias)
     order by 3, 4
     limit greatest(coalesce(p_limite, 3000), 1)
  ),
  finalizadas as (
    select c.id, 1 as grupo,
           'infinity'::timestamptz as o1,
           -(extract(epoch from coalesce(c.ultima_atividade, '-infinity'::timestamptz))) as o2
      from conversas c
      join advogados a  on a.id = c.advogado_id
      join contatos  ct on ct.id = c.contato_id
     where c.situacao = 'finalizado'
       and not coalesce(c.arquivada, false)
       and coalesce(a.ativo, true)
       and ct.numero not like 'grupo:%'
       and c.ultima_atividade >= now() - v_dias
     order by 4
     limit greatest(coalesce(p_finalizados, 500), 0)
  ),
  escolhidas as (
    select * from abertas
    union all
    select * from finalizadas
  ),
  -- AS ETIQUETAS DAS ESCOLHIDAS (033), juntadas de uma vez, sem repetir, em
  -- ordem alfabética e com a cor de cada uma. Ver o cabeçalho.
  etiquetas as (
    select x.conversa_id,
           jsonb_agg(jsonb_build_object('id', x.id, 'nome', x.nome, 'cor', x.cor)
                     order by lower(x.nome), x.id) as etiquetas
      from (select distinct cvt.conversa_id, t.id, t.nome, t.cor
              from conversa_tags cvt
              join tags t on t.id = cvt.tag_id
             where cvt.conversa_id in (select id from escolhidas)) x
     group by x.conversa_id
  )
  select coalesce(jsonb_agg(to_jsonb(l) - 'grupo' - 'o1' - 'o2'
                            order by l.grupo, l.o1, l.o2), '[]'::jsonb)
    into v_linhas
    from (
      select
        e.grupo, e.o1, e.o2,
        c.id                                   as conversa_id,
        c.situacao                             as situacao,
        c.esperando_desde                      as esperando_desde,
        c.ultima_atividade                     as ultima_atividade,
        coalesce(c.nao_lidas, 0)               as nao_lidas,
        r.nome                                 as responsavel,
        a.numero                               as linha_numero,
        a.nome                                 as linha_nome,
        -- O DEPARTAMENTO É O DO TELEFONE, como no painel.
        d.nome                                 as departamento,
        d.slug                                 as departamento_slug,
        d.ordem                                as departamento_ordem,
        ct.numero                              as contato_numero,
        coalesce(nullif(btrim(ct.vantoro_nome), ''), nullif(btrim(ct.nome_zorvin), ''),
                 nullif(btrim(ct.nome), ''))   as contato_nome,
        ct.vantoro_cliente_id::text            as vantoro_cliente_id,
        m.criado_em                            as ultima_em,
        m.origem                               as ultima_origem,
        case when m.origem = 'contato' then null
             else coalesce(nullif(btrim(u.nome), ''), nullif(btrim(m.enviado_por), '')) end
                                               as ultima_quem,
        (m.origem = 'advogado' and m.enviado_por_id is null
           and m.enviado_por = 'WhatsApp')     as ultima_pelo_celular,
        m.tipo                                 as ultima_tipo,
        left(m.texto, 200)                     as ultima_texto,
        -- QUANDO E POR QUEM FOI FINALIZADO: o protocolo de agora. Só preenche
        -- na conversa finalizada — na aberta, o protocolo ainda não fechou.
        case when c.situacao = 'finalizado' then za.finalizado_em end
                                               as finalizado_em,
        case when c.situacao = 'finalizado' then nullif(btrim(fu.nome), '') end
                                               as finalizado_por,
        -- AS ETIQUETAS DA CONVERSA (033), em ordem alfabética, com a cor de
        -- cada uma. Vazia é `[]`, e não nula: ver o cabeçalho.
        coalesce(et.etiquetas, '[]'::jsonb)    as etiquetas
      from escolhidas e
      join conversas c  on c.id = e.id
      join advogados a  on a.id = c.advogado_id
      join contatos  ct on ct.id = c.contato_id
      left join departamentos d on d.id = a.departamento_id
      left join usuarios r on r.id = c.responsavel_id
      left join zorvin_atendimentos za on za.protocolo = c.protocolo
      left join usuarios fu on fu.id = za.finalizado_por
      left join lateral (
        select mm.criado_em, mm.origem, mm.enviado_por, mm.enviado_por_id, mm.tipo, mm.texto
          from mensagens mm
         where mm.conversa_id = c.id
         order by mm.criado_em desc
         limit 1
      ) m on true
      left join usuarios u on u.id = m.enviado_por_id
      left join etiquetas et on et.conversa_id = c.id
    ) l;

  return jsonb_build_object('gerado_em', now(), 'conversas', v_linhas);
end
$function$
;

-- zorvin_conversa_tag_automatica_travada()
CREATE OR REPLACE FUNCTION public.zorvin_conversa_tag_automatica_travada()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare
  v_tag uuid := case when tg_op = 'DELETE' then old.tag_id else new.tag_id end;
begin
  if auth.uid() is null or pg_trigger_depth() > 1 then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if exists (select 1 from public.tags t where t.id = v_tag and t.automatica is not null)
     or (tg_op = 'UPDATE' and exists (select 1 from public.tags t where t.id = old.tag_id and t.automatica is not null)) then
    raise exception 'Esta etiqueta vem do Vantoro: o Zorvin a põe e a tira sozinho. Use-a só para filtrar.'
      using errcode = '42501';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end
$function$
;

-- zorvin_copiloto_aprendido_quem()
CREATE OR REPLACE FUNCTION public.zorvin_copiloto_aprendido_quem()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'auth'
AS $function$
    begin
      new.atualizado_em := now();
      if auth.uid() is not null and new.texto is distinct from old.texto
         and new.leu_ate is not distinct from old.leu_ate then
        new.editado_por := auth.uid();
        new.editado_em := now();
      end if;
      return new;
    end
    $function$
;

-- zorvin_copiloto_exemplos(p_conversa uuid, p_texto text, p_limite integer)
CREATE OR REPLACE FUNCTION public.zorvin_copiloto_exemplos(p_conversa uuid, p_texto text, p_limite integer DEFAULT 8)
 RETURNS TABLE(cliente text, equipe text, quando timestamp with time zone, telefone text, nomes text, atendente text, parecida real, principal boolean)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  with conv as (
    select c.advogado_id, a.departamento_id
      from public.conversas c join public.advogados a on a.id = c.advogado_id
     where c.id = p_conversa
  ),
  -- AS FONTES: o telefone da conversa e os do departamento dele. Principal é
  -- o que `zorvin_copiloto_fontes` diz; sem linha, o departamento inteiro.
  fontes as (
    select a.id, a.nome,
           case when exists (select 1 from public.zorvin_copiloto_fontes f where f.departamento_id = conv.departamento_id)
                then exists (select 1 from public.zorvin_copiloto_fontes f
                              where f.departamento_id = conv.departamento_id and f.advogado_id = a.id)
                else true end as principal
      from public.advogados a, conv
     where a.id = conv.advogado_id
        or (conv.departamento_id is not null and a.departamento_id = conv.departamento_id and a.ativo is not false)
  ),
  alvo as (select public.zorvin_sem_acento(left(coalesce(p_texto, ''), 400)) as t),
  parecidas as (
    select m.id, m.conversa_id, m.criado_em, f.principal, (extensions.similarity(public.zorvin_sem_acento(m.texto), alvo.t))::real as sim, 0 as grupo
      from alvo, public.mensagens m
      join public.conversas c on c.id = m.conversa_id
      join public.contatos k on k.id = c.contato_id and k.numero not like 'grupo:%'
      join fontes f on f.id = c.advogado_id
     where length(alvo.t) >= 6 and public.zorvin_sem_acento(m.texto) operator(extensions.%) alvo.t
       and m.origem = 'contato' and m.tipo = 'texto' and length(m.texto) between 4 and 1500
       and m.conversa_id <> p_conversa and m.criado_em > now() - interval '365 days'
     order by (extensions.similarity(public.zorvin_sem_acento(m.texto), alvo.t)) + case when f.principal then 0.15 else 0 end desc
     limit 200
  ),
  recentes as (
    select m.id, m.conversa_id, m.criado_em, f.principal, 0::real as sim, 1 as grupo
      from public.mensagens m
      join public.conversas c on c.id = m.conversa_id
      join public.contatos k on k.id = c.contato_id and k.numero not like 'grupo:%'
      join fontes f on f.id = c.advogado_id and f.principal
     where m.origem = 'contato' and m.tipo = 'texto' and length(m.texto) between 4 and 1500
       and m.conversa_id <> p_conversa and m.criado_em > now() - interval '30 days'
     order by m.criado_em desc
     limit 200
  ),
  -- O PAR: a primeira resposta da equipe depois da mensagem do cliente, em
  -- até 24 horas, escrita por gente (o aviso automático não é a equipe).
  pares as (
    select a.*, r.id as resp_id, r.criado_em as resp_em, r.enviado_por_id
      from (select * from parecidas union all select * from recentes) a
      cross join lateral (
        select x.id, x.criado_em, x.enviado_por_id from public.mensagens x
         where x.conversa_id = a.conversa_id and x.criado_em > a.criado_em
           and x.criado_em < a.criado_em + interval '24 hours'
           and x.origem = 'advogado' and x.tipo = 'texto' and x.automatica is not true
           and btrim(coalesce(x.texto, '')) <> ''
         order by x.criado_em, x.id limit 1) r
  ),
  um_por_conversa as (
    select distinct on (p.conversa_id) p.*
      from pares p
     order by p.conversa_id, p.grupo, p.sim + case when p.principal then 0.15 else 0 end desc, p.criado_em desc
  ),
  com_texto as (
    select u.*,
           -- O CLIENTE: a mensagem e as que ele mandou até a resposta (até três).
           (select string_agg(y.t, E'\n' order by y.criado_em, y.id) from (
              select case when x.tipo = 'audio' then '[áudio] ' || x.transcricao else x.texto end as t, x.criado_em, x.id
                from public.mensagens x
               where x.conversa_id = u.conversa_id and x.origem = 'contato'
                 and x.criado_em >= u.criado_em and x.criado_em < u.resp_em
                 and ((x.tipo = 'texto' and btrim(coalesce(x.texto, '')) <> '')
                      or (x.tipo = 'audio' and btrim(coalesce(x.transcricao, '')) <> ''))
               order by x.criado_em, x.id limit 3) y) as cliente,
           -- A EQUIPE: a resposta e as que ela mandou em seguida, sem o cliente
           -- no meio, em até 15 minutos (até três).
           (select string_agg(y.texto, E'\n' order by y.criado_em, y.id) from (
              select x.texto, x.criado_em, x.id
                from public.mensagens x
               where x.conversa_id = u.conversa_id and x.origem = 'advogado' and x.tipo = 'texto'
                 and x.automatica is not true and btrim(coalesce(x.texto, '')) <> ''
                 and x.criado_em >= u.resp_em and x.criado_em < u.resp_em + interval '15 minutes'
                 and not exists (select 1 from public.mensagens z
                                  where z.conversa_id = u.conversa_id and z.origem = 'contato'
                                    and z.criado_em > u.resp_em and z.criado_em < x.criado_em)
               order by x.criado_em, x.id limit 3) y) as equipe
      from um_por_conversa u
  ),
  sem_repetir as (
    select distinct on (left(public.zorvin_sem_acento(t.equipe), 160)) t.*
      from com_texto t
     where t.cliente is not null and t.equipe is not null
     order by left(public.zorvin_sem_acento(t.equipe), 160), t.grupo,
              t.sim + case when t.principal then 0.15 else 0 end desc, t.criado_em desc
  )
  select s.cliente, s.equipe, s.criado_em,
         (select f.nome from public.conversas c join fontes f on f.id = c.advogado_id where c.id = s.conversa_id),
         (select concat_ws(' ', to_jsonb(k) ->> 'nome', to_jsonb(k) ->> 'nome_zorvin', to_jsonb(k) ->> 'vantoro_nome')
            from public.conversas c join public.contatos k on k.id = c.contato_id where c.id = s.conversa_id),
         (select e.nome from public.equipe e where e.id = s.enviado_por_id),
         s.sim, s.principal
    from sem_repetir s
   order by s.grupo, s.sim + case when s.principal then 0.15 else 0 end desc, s.criado_em desc
   limit greatest(1, least(coalesce(p_limite, 8), 20))
$function$
;

-- zorvin_copiloto_ler_de_novo(p_id uuid)
CREATE OR REPLACE FUNCTION public.zorvin_copiloto_ler_de_novo(p_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    declare
      v_n integer;
    begin
      if not coalesce(public.zorvin_admin(), false) then
        raise exception 'Só quem administra pede para o copiloto ler tudo de novo.' using errcode = '42501';
      end if;
      update public.zorvin_copiloto_aprendido
         set texto = '', leu_ate = null, leu_ate_id = null, mensagens_lidas = 0, aprendido_em = null
       where id = p_id;
      get diagnostics v_n = row_count;
      update public.zorvin_copiloto_aprendido set editado_por = null, editado_em = null where id = p_id;
      return v_n > 0;
    end
    $function$
;

-- zorvin_copiloto_licao_quem()
CREATE OR REPLACE FUNCTION public.zorvin_copiloto_licao_quem()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'auth'
AS $function$
    begin
      if auth.uid() is not null and new.texto is distinct from old.texto then
        new.editada_por := auth.uid();
        new.editada_em := now();
      end if;
      return new;
    end
    $function$
;

-- zorvin_copiloto_para_aprender(p_minimo integer, p_horas integer)
CREATE OR REPLACE FUNCTION public.zorvin_copiloto_para_aprender(p_minimo integer DEFAULT 150, p_horas integer DEFAULT 24)
 RETURNS TABLE(id uuid, escopo text, advogado_id uuid, departamento_id bigint, pendentes integer, texto text, leu_ate timestamp with time zone, leu_ate_id uuid, mensagens_lidas integer, aprendido_em timestamp with time zone, atualizado_em timestamp with time zone)
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
    #variable_conflict use_column
    declare
      v_min integer := greatest(1, least(coalesce(p_minimo, 150), 5000));
    begin
      insert into public.zorvin_copiloto_aprendido (escopo, advogado_id)
        select 'telefone', a.id from public.advogados a
         where not exists (select 1 from public.zorvin_copiloto_aprendido x
                            where x.escopo = 'telefone' and x.advogado_id = a.id)
      on conflict do nothing;
      insert into public.zorvin_copiloto_aprendido (escopo, departamento_id)
        select 'departamento', d.id from public.departamentos d
         where exists (select 1 from public.advogados a where a.departamento_id = d.id)
           and not exists (select 1 from public.zorvin_copiloto_aprendido x
                            where x.escopo = 'departamento' and x.departamento_id = d.id)
      on conflict do nothing;

      return query
      with contas as (
        select x.id, x.escopo, x.advogado_id, x.departamento_id, x.texto, x.leu_ate, x.leu_ate_id,
               x.mensagens_lidas, x.aprendido_em, x.atualizado_em,
               (select count(*)::integer from (
                  select 1
                    from public.mensagens m
                    join public.conversas c on c.id = m.conversa_id
                    join public.advogados a on a.id = c.advogado_id
                   where case when x.escopo = 'telefone' then c.advogado_id = x.advogado_id
                              else a.departamento_id = x.departamento_id end
                     and (x.leu_ate is null or (m.criado_em, m.id) > (x.leu_ate, x.leu_ate_id))
                     and not coalesce(m.apagada, false) and not coalesce(m.automatica, false)
                     and (btrim(coalesce(m.texto, '')) <> '' or btrim(coalesce(m.transcricao, '')) <> '')
                   limit v_min) z) as pend
          from public.zorvin_copiloto_aprendido x
      )
      select k.id, k.escopo, k.advogado_id, k.departamento_id, k.pend, k.texto, k.leu_ate, k.leu_ate_id,
             k.mensagens_lidas, k.aprendido_em, k.atualizado_em
        from contas k
       where k.pend >= v_min
          or (k.pend > 0 and (k.aprendido_em is null
                              or k.aprendido_em < now() - make_interval(hours => greatest(1, coalesce(p_horas, 24)))))
       order by k.aprendido_em asc nulls first, k.id;
    end
    $function$
;

-- zorvin_copiloto_pedaco(p_aprendido uuid, p_limite integer)
CREATE OR REPLACE FUNCTION public.zorvin_copiloto_pedaco(p_aprendido uuid, p_limite integer DEFAULT 400)
 RETURNS TABLE(id uuid, conversa_id uuid, origem text, tipo text, texto text, transcricao text, midia_nome text, resposta_previa text, criado_em timestamp with time zone, telefone text, grupo boolean)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
      select m.id, m.conversa_id, m.origem, m.tipo, m.texto, m.transcricao, m.midia_nome,
             m.resposta_previa, m.criado_em, a.nome, coalesce(ct.numero like 'grupo:%', false)
        from public.zorvin_copiloto_aprendido x
        join public.advogados a
          on case when x.escopo = 'telefone' then a.id = x.advogado_id
                  else a.departamento_id = x.departamento_id end
        join public.conversas c on c.advogado_id = a.id
        left join public.contatos ct on ct.id = c.contato_id
        join public.mensagens m on m.conversa_id = c.id
       where x.id = p_aprendido
         and (x.leu_ate is null or (m.criado_em, m.id) > (x.leu_ate, x.leu_ate_id))
         and not coalesce(m.apagada, false) and not coalesce(m.automatica, false)
         and (btrim(coalesce(m.texto, '')) <> '' or btrim(coalesce(m.transcricao, '')) <> '')
       order by m.criado_em, m.id
       limit greatest(1, least(coalesce(p_limite, 400), 1000))
    $function$
;

-- zorvin_copiloto_quem()
CREATE OR REPLACE FUNCTION public.zorvin_copiloto_quem()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'auth'
AS $function$
    begin
      new.atualizado_em := now();
      new.atualizado_por := auth.uid();
      return new;
    end
    $function$
;

-- zorvin_devolver_a_quem_voltou(p_pessoa uuid)
CREATE OR REPLACE FUNCTION public.zorvin_devolver_a_quem_voltou(p_pessoa uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
    declare
      v_conversas bigint := 0;
      v_tarefas   bigint := 0;
    begin
      update public.conversas c
         set responsavel_id  = p_pessoa,
             responsavel_em  = coalesce(d.responsavel_em, now()),
             responsavel_por = d.responsavel_por
        from public.zorvin_devolvidas_na_saida d
       where d.pessoa_id = p_pessoa and d.voltou_em is null
         and d.conversa_id = c.id and c.responsavel_id is null
         and not exists (select 1 from public.zorvin_devolvidas_na_saida mais_nova
                          where mais_nova.conversa_id = d.conversa_id and mais_nova.id > d.id);
      get diagnostics v_conversas = row_count;

      update public.zorvin_tarefas t
         set para_quem = p_pessoa
        from public.zorvin_devolvidas_na_saida d
       where d.pessoa_id = p_pessoa and d.voltou_em is null
         and d.tarefa_id = t.id and t.para_quem is null and t.feita_em is null
         and not exists (select 1 from public.zorvin_devolvidas_na_saida mais_nova
                          where mais_nova.tarefa_id = d.tarefa_id and mais_nova.id > d.id);
      get diagnostics v_tarefas = row_count;

      -- O REGISTRO DESTA SAÍDA FECHA, voltando ou não: o que um colega pegou
      -- continua com ele, e uma próxima saída anota de novo.
      update public.zorvin_devolvidas_na_saida set voltou_em = now()
       where pessoa_id = p_pessoa and voltou_em is null;

      return jsonb_build_object('conversas', v_conversas, 'tarefas', v_tarefas);
    end
    $function$
;

-- zorvin_devolver_o_que_era_de(p_pessoa uuid)
CREATE OR REPLACE FUNCTION public.zorvin_devolver_o_que_era_de(p_pessoa uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
    declare
      v_conversas bigint := 0;
      v_tarefas   bigint := 0;
    begin
      with soltas as (
        update public.conversas c
           set responsavel_id = null, responsavel_em = null, responsavel_por = null
          from (select id, responsavel_em as em, responsavel_por as por
                  from public.conversas where responsavel_id = p_pessoa) antes
         where c.id = antes.id and c.responsavel_id = p_pessoa
        returning c.id, antes.em, antes.por
      )
      insert into public.zorvin_devolvidas_na_saida
             (pessoa_id, conversa_id, responsavel_em, responsavel_por)
      select p_pessoa, s.id, s.em, s.por from soltas s;
      get diagnostics v_conversas = row_count;

      with soltas as (
        update public.zorvin_tarefas t set para_quem = null
         where t.para_quem = p_pessoa and t.feita_em is null
        returning t.id
      )
      insert into public.zorvin_devolvidas_na_saida (pessoa_id, tarefa_id)
      select p_pessoa, s.id from soltas s;
      get diagnostics v_tarefas = row_count;

      return jsonb_build_object('conversas', v_conversas, 'tarefas', v_tarefas);
    end
    $function$
;

-- zorvin_distribuir_conversa(p_conversa uuid, p_id_uazapi text)
CREATE OR REPLACE FUNCTION public.zorvin_distribuir_conversa(p_conversa uuid, p_id_uazapi text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    declare
      v_conv      record;
      v_msg       record;
      v_primeira  timestamptz;
      v_dep       bigint;
      v_pessoa    record;
    begin
      select c.id, c.advogado_id, c.responsavel_id, ct.numero,
             a.ativo as linha_ativa, a.departamento_id
        into v_conv
        from public.conversas c
        join public.advogados a  on a.id  = c.advogado_id
        join public.contatos  ct on ct.id = c.contato_id
       where c.id = p_conversa;
      if not found then
        return jsonb_build_object('distribuiu', false, 'motivo', 'conversa_nao_achada');
      end if;
      if v_conv.responsavel_id is not null then
        return jsonb_build_object('distribuiu', false, 'motivo', 'ja_tem_responsavel');
      end if;
      if coalesce(v_conv.numero, '') like 'grupo:%' then
        return jsonb_build_object('distribuiu', false, 'motivo', 'grupo');
      end if;
      -- SÓ O `false` EXPLÍCITO DESATIVA — a régua da ponte para a linha.
      if v_conv.linha_ativa is false then
        return jsonb_build_object('distribuiu', false, 'motivo', 'linha_desativada');
      end if;
      v_dep := v_conv.departamento_id;
      if v_dep is null then
        return jsonb_build_object('distribuiu', false, 'motivo', 'sem_departamento');
      end if;
      if not exists (select 1 from public.zorvin_distribuicao d
                      where d.departamento_id = v_dep and d.ligada) then
        return jsonb_build_object('distribuiu', false, 'motivo', 'desligada');
      end if;

      -- A MENSAGEM QUE CHEGOU: do cliente, e recente.
      select m.origem, m.criado_em into v_msg
        from public.mensagens m
       where m.conversa_id = p_conversa and m.id_uazapi = p_id_uazapi
       limit 1;
      if not found then
        return jsonb_build_object('distribuiu', false, 'motivo', 'mensagem_nao_achada');
      end if;
      if v_msg.origem is distinct from 'contato' then
        return jsonb_build_object('distribuiu', false, 'motivo', 'nao_e_do_cliente');
      end if;
      if v_msg.criado_em < now() - interval '30 minutes' then
        return jsonb_build_object('distribuiu', false, 'motivo', 'mensagem_antiga');
      end if;

      -- CLIENTE NOVO: a equipe ainda não agiu, e a conversa começou há pouco.
      if exists (select 1 from public.mensagens m
                  where m.conversa_id = p_conversa and m.origem = 'advogado')
         or exists (select 1 from public.fila_envio f where f.conversa_id = p_conversa) then
        return jsonb_build_object('distribuiu', false, 'motivo', 'equipe_ja_agiu');
      end if;
      select min(m.criado_em) into v_primeira
        from public.mensagens m where m.conversa_id = p_conversa;
      if v_primeira < v_msg.criado_em - interval '30 minutes' then
        return jsonb_build_object('distribuiu', false, 'motivo', 'conversa_antiga');
      end if;

      -- A TRAVA DO DEPARTAMENTO: dois clientes novos no mesmo segundo não
      -- caem na mesma vez. E, depois dela, a pergunta do dono de novo — quem
      -- esperou na trava pode ter chegado depois de outra chamada pela mesma
      -- conversa.
      perform pg_advisory_xact_lock(hashtextextended('zorvin_distribuicao:' || v_dep::text, 0));
      if exists (select 1 from public.conversas c
                  where c.id = p_conversa and c.responsavel_id is not null) then
        return jsonb_build_object('distribuiu', false, 'motivo', 'ja_tem_responsavel');
      end if;

      -- A VEZ: quem recebeu há mais tempo neste departamento (quem nunca
      -- recebeu, primeiro), entre quem está ativo, recebe e vê o telefone.
      select u.id, u.nome into v_pessoa
        from public.usuarios u
        left join public.zorvin_rodizio r on r.usuario_id = u.id
       where u.ativo
         and coalesce(r.recebe, not u.admin)
         and public.zorvin_ve_o_telefone(u.id, v_conv.advogado_id)
       order by (select max(d.quando) from public.zorvin_distribuicoes d
                  where d.departamento_id = v_dep and d.usuario_id = u.id) asc nulls first,
                lower(coalesce(u.nome, '')), u.id
       limit 1;
      if not found then
        return jsonb_build_object('distribuiu', false, 'motivo', 'ninguem_no_rodizio',
                                  'departamento', v_dep);
      end if;

      update public.conversas
         set responsavel_id = v_pessoa.id, responsavel_em = now(), responsavel_por = null
       where id = p_conversa and responsavel_id is null;
      if not found then
        return jsonb_build_object('distribuiu', false, 'motivo', 'ja_tem_responsavel');
      end if;
      insert into public.zorvin_distribuicoes (conversa_id, departamento_id, usuario_id)
      values (p_conversa, v_dep, v_pessoa.id)
      on conflict (conversa_id) do nothing;

      return jsonb_build_object('distribuiu', true, 'para', v_pessoa.id, 'nome', v_pessoa.nome,
                                'departamento', v_dep);
    end
    $function$
;

-- zorvin_etiqueta_automatica_travada()
CREATE OR REPLACE FUNCTION public.zorvin_etiqueta_automatica_travada()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'auth'
AS $function$
begin
  if auth.uid() is null or pg_trigger_depth() > 1 then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if (tg_op <> 'INSERT' and old.automatica is not null)
     or (tg_op <> 'DELETE' and new.automatica is not null) then
    raise exception 'Esta etiqueta vem do Vantoro e é mantida sozinha pelo Zorvin: não se renomeia, não se apaga e não se cria aqui.'
      using errcode = '42501';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end
$function$
;

-- zorvin_etiqueta_nome_padrao()
CREATE OR REPLACE FUNCTION public.zorvin_etiqueta_nome_padrao()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'auth'
AS $function$
  begin
    new.nome := public.zorvin_nome_da_etiqueta(new.nome);
    if tg_op = 'UPDATE' and new is not distinct from old and auth.uid() is null then
      return null;  -- nada mudou: a gravação da ponte fica sem efeito
    end if;
    return new;
  end $function$
;

-- zorvin_etiquetas_do_vantoro(p_clientes jsonb, p_repasse_ok boolean)
CREATE OR REPLACE FUNCTION public.zorvin_etiquetas_do_vantoro(p_clientes jsonb, p_repasse_ok boolean DEFAULT NULL::boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_antes    integer;
  v_novos    integer;
  v_tiradas  integer;
  v_postas   integer;
  v_criadas  integer := 0;
  v_somem    integer;
  v_et       record;
  v_tag      uuid;
begin
  if p_clientes is null or jsonb_typeof(p_clientes) <> 'array' then
    raise exception 'a lista do Vantoro tem de ser uma lista' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtext('zorvin_etiquetas_do_vantoro'));

  drop table if exists zorvin_etiquetas_cli;
  create temp table zorvin_etiquetas_cli (id bigint, blindagem text, subs jsonb, tels jsonb, repasse text) on commit drop;
  create temp table if not exists zorvin_etiquetas_rotulo (cliente bigint, rotulo text) on commit drop;
  create temp table if not exists zorvin_etiquetas_tipo (rotulo text, nome text) on commit drop;
  create temp table if not exists zorvin_etiquetas_alvo (conversa_id uuid, tag_id uuid) on commit drop;
  truncate zorvin_etiquetas_cli, zorvin_etiquetas_rotulo, zorvin_etiquetas_tipo, zorvin_etiquetas_alvo;

  insert into zorvin_etiquetas_cli
  select distinct on ((e ->> 'id')::bigint) (e ->> 'id')::bigint,
         case when e ->> 'blindagem' in ('completa', 'parcial', 'pendente') then e ->> 'blindagem' end,
         case when jsonb_typeof(e -> 'subsidios') = 'array' then e -> 'subsidios' else '[]'::jsonb end,
         case when jsonb_typeof(e -> 'telefones') = 'array' then e -> 'telefones' else '[]'::jsonb end,
         case when p_repasse_ok is true and e ->> 'repasse' in ('aberto', 'pago') then e ->> 'repasse' end
    from jsonb_array_elements(p_clientes) e
   where jsonb_typeof(e) = 'object' and (e ->> 'id') ~ '^\d{1,15}$'
   order by (e ->> 'id')::bigint;

  -- OS RÓTULOS de cada cliente: a blindagem e cada tipo de subsídio (pela
  -- chave, para "SUBSÍDIO EMENDA" e "Subsidio Emenda" serem o mesmo).
  insert into zorvin_etiquetas_rotulo
  select c.id, 'blindagem:' || c.blindagem from zorvin_etiquetas_cli c where c.blindagem is not null
  union
  select c.id, 'repasse:' || c.repasse from zorvin_etiquetas_cli c where c.repasse is not null
  union
  select c.id, 'subsidio:' || public.zorvin_chave_da_etiqueta(s)
    from zorvin_etiquetas_cli c cross join jsonb_array_elements(c.subs) j
    cross join lateral (select j #>> '{}' as s) x
   where jsonb_typeof(j) = 'string' and public.zorvin_chave_da_etiqueta(s) <> '' and length(btrim(s)) <= 120;

  -- A régua do encolher conta só a blindagem e o subsídio (a do 075): o repasse
  -- depende do Andon, e tem a sua guarda (`p_repasse_ok`).
  select count(distinct cliente) into v_novos from zorvin_etiquetas_rotulo where rotulo not like 'repasse:%';
  select coalesce((select m.clientes from public.zorvin_etiquetas_marca m), 0) into v_antes;
  if v_antes >= 20 and v_novos * 2 < v_antes then
    return jsonb_build_object('trocada', false, 'antes', v_antes, 'novos', v_novos,
      'motivo', 'a lista encolheu mais da metade de uma vez; as etiquetas de antes continuam');
  end if;

  -- O NOME de cada tipo de subsídio: como o Vantoro escreveu (o primeiro, se
  -- duas escritas dão a mesma chave).
  insert into zorvin_etiquetas_tipo
  select distinct on (k) 'subsidio:' || k, regexp_replace(btrim(s), '\s+', ' ', 'g')
    from (select j #>> '{}' as s, public.zorvin_chave_da_etiqueta(j #>> '{}') as k
            from zorvin_etiquetas_cli c cross join jsonb_array_elements(c.subs) j
           where jsonb_typeof(j) = 'string') x
   where k <> '' and length(btrim(s)) <= 120
   order by k, s;

  -- AS ETIQUETAS: a marcada, ou a da equipe com o mesmo nome (aproveitada e
  -- renomeada), ou uma nova.
  for v_et in select * from (values ('blindagem:completa', 'Blindagem completa', '#43a047'),
                                 ('blindagem:parcial', 'Blindagem parcial', '#f9a825'),
                                 ('blindagem:pendente', 'Blindagem pendente', '#e53935'),
                                 ('repasse:aberto', 'Repasse em aberto', '#fb8c00'),
                                 ('repasse:pago', 'Repasse pago', '#00897b')) v(chave, nome, cor)
           union all
           select t.rotulo, t.nome, '#8e24aa' from zorvin_etiquetas_tipo t loop
    v_tag := null;
    select t.id into v_tag from public.tags t where t.automatica = v_et.chave;
    if v_tag is not null then
      update public.tags set nome = v_et.nome where id = v_tag and nome is distinct from v_et.nome;
    else
      select t.id into v_tag from public.tags t
       where t.automatica is null and public.zorvin_chave_da_etiqueta(t.nome) = public.zorvin_chave_da_etiqueta(v_et.nome)
       order by t.criado_em, t.id limit 1;
      if v_tag is null then
        insert into public.tags (nome, cor, automatica) values (v_et.nome, v_et.cor, v_et.chave);
        v_criadas := v_criadas + 1;
      else
        update public.tags set automatica = v_et.chave, nome = v_et.nome where id = v_tag;
      end if;
    end if;
  end loop;

  -- O TIPO DE SUBSÍDIO QUE SUMIU do Vantoro leva a etiqueta junto.
  delete from public.tags t
   where t.automatica like 'subsidio:%'
     and not exists (select 1 from zorvin_etiquetas_tipo x where x.rotulo = t.automatica);
  get diagnostics v_somem = row_count;

  with fones as (
    select distinct public.zorvin_chave_do_telefone(t) as chave, c.id as cliente
      from zorvin_etiquetas_cli c cross join jsonb_array_elements_text(c.tels) t
     where public.zorvin_chave_do_telefone(t) is not null
       and exists (select 1 from zorvin_etiquetas_rotulo r where r.cliente = c.id)
  ), ct as (
    select c.id, (to_jsonb(c) ->> 'vantoro_cliente_id') as vinculo, public.zorvin_chave_do_telefone(c.numero) as chave
      from public.contatos c where c.numero not like 'grupo:%'
  ), pelo_fone as (
    select ct.id as contato, f.cliente from ct join fones f on f.chave = ct.chave
     where not (coalesce(ct.vinculo, '') ~ '^\d{1,15}$')
  ), rotulo_do_contato as (
    -- LIGADO: o cadastro do vínculo, e só ele.
    select ct.id as contato, r.rotulo from ct join zorvin_etiquetas_rotulo r
        on ct.vinculo ~ '^\d{1,15}$' and r.cliente = ct.vinculo::bigint
    union
    -- SEM VÍNCULO: pelo telefone, só o que todos os cadastros dele têm.
    select p.contato, r.rotulo from pelo_fone p join zorvin_etiquetas_rotulo r on r.cliente = p.cliente
     group by p.contato, r.rotulo
    having count(distinct p.cliente) = (select count(distinct p2.cliente) from pelo_fone p2 where p2.contato = p.contato)
  )
  insert into zorvin_etiquetas_alvo (conversa_id, tag_id)
  select distinct cv.id, t.id
    from rotulo_do_contato e
    join public.conversas cv on cv.contato_id = e.contato
    join public.tags t on t.automatica = e.rotulo;

  delete from public.conversa_tags x
   using public.tags t
   where t.id = x.tag_id and t.automatica is not null
     -- SEM O ANDON (p_repasse_ok não verdadeiro), o repasse de antes fica.
     and (p_repasse_ok is true or t.automatica not like 'repasse:%')
     and not exists (select 1 from zorvin_etiquetas_alvo a where a.conversa_id = x.conversa_id and a.tag_id = x.tag_id);
  get diagnostics v_tiradas = row_count;

  insert into public.conversa_tags (conversa_id, tag_id)
  select a.conversa_id, a.tag_id from zorvin_etiquetas_alvo a
  on conflict do nothing;
  get diagnostics v_postas = row_count;

  insert into public.zorvin_etiquetas_marca (id, trocada_em, clientes) values (true, now(), v_novos)
  on conflict (id) do update set trocada_em = excluded.trocada_em, clientes = excluded.clientes;

  return jsonb_build_object('trocada', true, 'antes', v_antes, 'repasse_ok', coalesce(p_repasse_ok, false), 'clientes', v_novos,
    'postas', v_postas, 'tiradas', v_tiradas, 'etiquetas_criadas', v_criadas, 'etiquetas_que_sumiram', v_somem,
    'conversas', (select count(distinct conversa_id) from zorvin_etiquetas_alvo),
    'por_etiqueta', coalesce((select jsonb_object_agg(t.nome, n) from
       (select a.tag_id, count(*) as n from zorvin_etiquetas_alvo a group by a.tag_id) q
       join public.tags t on t.id = q.tag_id), '{}'::jsonb));
end
$function$
;

-- zorvin_expediente_do_dia(p_semana jsonb, p_dia date)
CREATE OR REPLACE FUNCTION public.zorvin_expediente_do_dia(p_semana jsonb, p_dia date)
 RETURNS time without time zone[]
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
    declare
      v_faixa jsonb;
      v_abre  time;
      v_fecha time;
    begin
      if p_semana is null or jsonb_typeof(p_semana) <> 'object' or p_dia is null then
        return null;
      end if;
      if exists (select 1 from public.zorvin_feriados where dia = p_dia) then
        return null;
      end if;
      v_faixa := p_semana -> (array['seg','ter','qua','qui','sex','sab','dom'])
                                [extract(isodow from p_dia)::int];
      if v_faixa is null or jsonb_typeof(v_faixa) <> 'array'
         or jsonb_array_length(v_faixa) <> 2 then
        return null;
      end if;
      begin
        v_abre := (v_faixa ->> 0)::time;
        v_fecha := (v_faixa ->> 1)::time;
      exception when others then
        return null;
      end;
      if v_abre is null or v_fecha is null or v_abre >= v_fecha then
        return null;
      end if;
      return array[v_abre, v_fecha];
    end
    $function$
;

-- zorvin_faxina_assunto(p_qual text)
CREATE OR REPLACE FUNCTION public.zorvin_faxina_assunto(p_qual text)
 RETURNS uuid
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select s.id from public.zorvin_assuntos s
   where public.zorvin_chave_do_assunto(s.nome)
         = case p_qual when 'tratada' then 'duvidas tratadas' when 'propaganda' then 'propaganda'
                       else 'sem retorno do cliente' end
   order by s.ativo desc, s.ordem
   limit 1
$function$
;

-- zorvin_faxina_confirmar(p_limite integer)
CREATE OR REPLACE FUNCTION public.zorvin_faxina_confirmar(p_limite integer DEFAULT 50)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  r       record;
  v_fin   integer := 0;
  v_sup   integer := 0;
  v_err   integer := 0;
  v_dias  integer;
begin
  for r in
    select q.id, q.conversa_id, q.cliente_ate_id, q.esperando_desde, fe.status as fila_status
      from public.zorvin_quazar_faxina q
      join public.fila_envio fe on fe.id = q.fila_id
     where q.status = 'retomada' and fe.status in ('enviada', 'erro', 'descartada', 'cancelada')
     order by q.retomada_em
     limit greatest(p_limite, 0)
  loop
    if r.fila_status = 'enviada' then
      v_dias := greatest(floor(extract(epoch from now() - r.esperando_desde) / 86400)::int, 0);
      if public.zorvin_faxina_finalizar(r.conversa_id, 'sem-retorno',
           format('Finalizada pelo Quazar: o cliente esperava resposta havia %s dias. Ele pediu desculpas pela demora '
                  'e perguntou se o cliente ainda precisa de ajuda; se o cliente responder, a conversa reabre.', v_dias),
           r.cliente_ate_id) then
        update public.zorvin_quazar_faxina set status = 'finalizada', finalizada_em = now() where id = r.id;
        v_fin := v_fin + 1;
      else
        update public.zorvin_quazar_faxina set status = 'superada' where id = r.id;
        v_sup := v_sup + 1;
      end if;
    else
      update public.zorvin_quazar_faxina set status = 'erro' where id = r.id;
      v_err := v_err + 1;
    end if;
  end loop;
  return jsonb_build_object('finalizadas', v_fin, 'superadas', v_sup, 'erros', v_err);
end
$function$
;

-- zorvin_faxina_finalizar(p_conversa uuid, p_qual text, p_obs text, p_cliente_ate_id uuid)
CREATE OR REPLACE FUNCTION public.zorvin_faxina_finalizar(p_conversa uuid, p_qual text, p_obs text, p_cliente_ate_id uuid DEFAULT NULL::uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_situacao text;
  v_espera   timestamptz;
  v_j        jsonb;
  v_ate      timestamptz;
  v_assunto  uuid;
  v_contato  uuid;
begin
  select c.situacao, c.esperando_desde, to_jsonb(c), c.contato_id into v_situacao, v_espera, v_j, v_contato
    from public.conversas c where c.id = p_conversa for update;
  if not found or v_situacao = 'finalizado' or coalesce((v_j ->> 'arquivada')::boolean, false) then
    return false;
  end if;
  -- A RETOMADA: o cliente esperava resposta. Sem a lista fresca, ou com o
  -- contato pedindo atenção, não finaliza.
  if p_qual = 'sem-retorno' and p_cliente_ate_id is not null
     and (not public.zorvin_atencao_fresca() or public.zorvin_pede_atencao(v_contato)) then
    return false;
  end if;
  if p_cliente_ate_id is null then
    if v_espera is not null then return false; end if;
    if exists (select 1 from (select m.origem from public.mensagens m where m.conversa_id = p_conversa
                                order by m.criado_em desc, m.id desc limit 1) u
                where u.origem <> 'advogado') then
      return false;
    end if;
  else
    select m.criado_em into v_ate from public.mensagens m
     where m.id = p_cliente_ate_id and m.conversa_id = p_conversa;
    if v_ate is null then return false; end if;
    if exists (select 1 from public.mensagens m
                where m.conversa_id = p_conversa and m.origem = 'contato'
                  and (m.criado_em, m.id) > (v_ate, p_cliente_ate_id)) then
      return false;
    end if;
  end if;
  if exists (select 1 from public.fila_envio f
              where f.conversa_id = p_conversa and f.status in ('pendente', 'enviando')) then
    return false;
  end if;
  v_assunto := coalesce(public.zorvin_faxina_assunto(p_qual), public.zorvin_faxina_assunto('sem-retorno'));
  if v_assunto is null then
    raise exception 'falta o assunto SEM RETORNO DO CLIENTE' using errcode = '22023';
  end if;
  insert into public.zorvin_tratamentos (conversa_id, assunto_id, quem, esperava_desde, observacao)
  values (p_conversa, v_assunto, null, v_espera,
          left(coalesce(nullif(btrim(p_obs), ''), 'Finalizada pelo Quazar.'), 500));
  return exists (select 1 from public.conversas where id = p_conversa and situacao = 'finalizado');
end
$function$
;

-- zorvin_faxina_para_ler(p_limite integer, p_dias integer)
CREATE OR REPLACE FUNCTION public.zorvin_faxina_para_ler(p_limite integer DEFAULT 10, p_dias integer DEFAULT 2)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
       order by c.esperando_desde
       limit greatest(least(p_limite, 2000), 0)
    ) x
$function$
;

-- zorvin_faxina_quietas(p_dias integer, p_limite integer)
CREATE OR REPLACE FUNCTION public.zorvin_faxina_quietas(p_dias integer DEFAULT 7, p_limite integer DEFAULT 50)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
       order by u.criado_em
       limit greatest(least(p_limite, 2000), 0)
    ) x
$function$
;

-- zorvin_faxina_retomadas_da_vez(p_por_hora integer, p_limite integer, p_dias integer)
CREATE OR REPLACE FUNCTION public.zorvin_faxina_retomadas_da_vez(p_por_hora integer DEFAULT 6, p_limite integer DEFAULT 10, p_dias integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_out    jsonb := '[]'::jsonb;
  r        record;
  v_aberto boolean;
  v_local  timestamp;
  v_ja     integer;
begin
  if not public.zorvin_atencao_fresca() then return v_out; end if;
  for r in
    select q.id, q.conversa_id, q.advogado_id, q.esperando_desde, q.nome_para_saudar,
           f.semana, coalesce(nullif(btrim(f.fuso), ''), 'America/Sao_Paulo') as fuso
      from public.zorvin_quazar_faxina q
      join public.conversas c on c.id = q.conversa_id
      join public.advogados a on a.id = c.advogado_id
      join public.zorvin_faxina_retomada rt on rt.departamento_id = a.departamento_id and rt.ligada
      left join public.zorvin_fora_do_horario f on f.departamento_id = a.departamento_id
      join public.mensagens um on um.id = q.cliente_ate_id
     where (q.status = 'retomar'
            or (q.status = 'pendente' and q.esperando_desde < now() - make_interval(days => greatest(p_dias, 1))))
       and c.situacao is distinct from 'finalizado'
       and coalesce((to_jsonb(c) ->> 'arquivada')::boolean, false) = false
       and c.esperando_desde is not null
       and a.ativo is not false
       and not exists (select 1 from public.mensagens m
                        where m.conversa_id = q.conversa_id and m.origem = 'contato'
                          and (m.criado_em, m.id) > (um.criado_em, um.id))
       and not exists (select 1 from public.fila_envio fe
                        where fe.conversa_id = q.conversa_id and fe.status in ('pendente', 'enviando'))
       and not public.zorvin_pede_atencao(c.contato_id)
       -- ONDE O QUAZAR RESPONDE (069), a resposta de verdade toma o lugar da retomada.
       and not exists (select 1 from public.zorvin_quazar_responde rs
                        where rs.departamento_id = a.departamento_id and rs.ligado)
     order by q.esperando_desde
  loop
    exit when jsonb_array_length(v_out) >= greatest(p_limite, 0);
    if r.semana is not null then
      v_aberto := coalesce((public.zorvin_horario_de(r.semana, r.fuso, now()) ->> 'aberto')::boolean, false);
    else
      v_local := now() at time zone 'America/Sao_Paulo';
      v_aberto := extract(isodow from v_local) between 1 and 5
                  and v_local::time >= time '08:00' and v_local::time < time '18:00'
                  and not exists (select 1 from public.zorvin_feriados h where h.dia = v_local::date);
    end if;
    continue when not v_aberto;
    select count(*) into v_ja from public.zorvin_quazar_faxina x
     where x.advogado_id = r.advogado_id and x.retomada_em > now() - interval '1 hour';
    v_ja := v_ja + (select count(*) from jsonb_array_elements(v_out) e
                     where e ->> 'advogado_id' = r.advogado_id::text);
    continue when v_ja >= greatest(p_por_hora, 0);
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'id', r.id, 'conversa_id', r.conversa_id, 'advogado_id', r.advogado_id,
      'esperando_desde', r.esperando_desde, 'nome', coalesce(r.nome_para_saudar, ''),
      'fuso', r.fuso));
  end loop;
  return v_out;
end
$function$
;

-- zorvin_fila_confere_quem_edita()
CREATE OR REPLACE FUNCTION public.zorvin_fila_confere_quem_edita()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
      begin
        if auth.uid() is null then return new; end if;
        if new.status = 'pendente' then
          if not (old.status = 'pendente'
                  and old.agendada_para is not null and old.agendada_para > now()
                  and new.agendada_para is not null and new.agendada_para > now()) then
            raise exception 'Esta mensagem não pode mais ser alterada: a hora dela já chegou, ou ela já não está esperando para sair.'
              using errcode = '42501';
          end if;
        end if;
        return new;
      end
      $function$
;

-- zorvin_fora_do_horario_confere()
CREATE OR REPLACE FUNCTION public.zorvin_fora_do_horario_confere()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
    declare
      v_dias constant text[] := array['seg','ter','qua','qui','sex','sab','dom'];
      v_nomes constant text[] := array['segunda','terça','quarta','quinta','sexta','sábado','domingo'];
      v_limpa jsonb := '{}'::jsonb;
      v_faixa jsonb;
      v_chave text;
      v_abre  time;
      v_fecha time;
      v_abertos int := 0;
      i int;
    begin
      new.texto := coalesce(new.texto, '');
      new.fuso := coalesce(nullif(btrim(new.fuso), ''), 'America/Sao_Paulo');
      begin
        perform now() at time zone new.fuso;
      exception when others then
        raise exception using errcode = '23514',
          message = format('Fuso horário desconhecido: %s.', new.fuso);
      end;

      if new.semana is null or jsonb_typeof(new.semana) <> 'object' then
        raise exception using errcode = '23514',
          message = 'O horário da semana precisa dizer, dia a dia, quando abre e quando fecha.';
      end if;
      for v_chave in select jsonb_object_keys(new.semana) loop
        if not v_chave = any (v_dias) then
          raise exception using errcode = '23514',
            message = format('Dia da semana desconhecido no horário: %s.', v_chave);
        end if;
      end loop;
      for i in 1..7 loop
        v_faixa := new.semana -> v_dias[i];
        if v_faixa is null or jsonb_typeof(v_faixa) = 'null' then
          v_limpa := v_limpa || jsonb_build_object(v_dias[i], null);
          continue;
        end if;
        begin
          if jsonb_typeof(v_faixa) <> 'array' or jsonb_array_length(v_faixa) <> 2 then
            raise exception 'forma';
          end if;
          v_abre := (v_faixa ->> 0)::time;
          v_fecha := (v_faixa ->> 1)::time;
        exception when others then
          raise exception using errcode = '23514',
            message = format('O horário de %s não se lê: escreva a hora de abrir e a de fechar.',
                             v_nomes[i]);
        end;
        if v_abre is null or v_fecha is null or v_abre >= v_fecha then
          raise exception using errcode = '23514',
            message = format('Em %s a hora de fechar precisa ser depois da de abrir.', v_nomes[i]);
        end if;
        v_limpa := v_limpa || jsonb_build_object(v_dias[i],
                     jsonb_build_array(to_char(v_abre, 'HH24:MI'), to_char(v_fecha, 'HH24:MI')));
        v_abertos := v_abertos + 1;
      end loop;
      new.semana := v_limpa;

      -- LIGADA SEM TEXTO OU SEM NENHUM DIA ABERTO não é uma resposta: o
      -- cliente receberia uma mensagem vazia, ou "voltamos" sem quando.
      if new.ligada and btrim(new.texto) = '' then
        raise exception using errcode = '23514',
          message = 'Para ligar a resposta automática, escreva o texto que o cliente vai receber.';
      end if;
      if new.ligada and v_abertos = 0 then
        raise exception using errcode = '23514',
          message = 'Para ligar a resposta automática, abra pelo menos um dia da semana.';
      end if;

      new.atualizada_em := now();
      new.atualizada_por := coalesce(auth.uid(), new.atualizada_por);
      return new;
    end
    $function$
;

-- zorvin_formatar_protocolo(p_numero bigint, p_quando timestamp with time zone)
CREATE OR REPLACE FUNCTION public.zorvin_formatar_protocolo(p_numero bigint, p_quando timestamp with time zone)
 RETURNS text
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
      select to_char(coalesce(p_quando, now()) at time zone 'America/Sao_Paulo', 'YYYY') || '-'
             || case when length(p_numero::text) < 6 then lpad(p_numero::text, 6, '0')
                     else p_numero::text end
    $function$
;

-- zorvin_funil_cliente_novo()
CREATE OR REPLACE FUNCTION public.zorvin_funil_cliente_novo()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    declare
      v_dep      bigint;
      v_etapa    uuid;
      v_dep_eta  bigint;
      v_telefone uuid;
      v_numero   text;
    begin
      begin
        select ct.numero into v_numero from public.contatos ct where ct.id = new.contato_id;
        if v_numero is null or v_numero like 'grupo:%' then return null; end if;

        if exists (select 1 from public.zorvin_funis f
                    where f.advogado_id = new.advogado_id and f.ativo) then
          v_telefone := new.advogado_id;
          select e.id, e.departamento_id into v_etapa, v_dep_eta
            from public.zorvin_etapas e
           where e.advogado_id = new.advogado_id and e.ativo
           order by e.ordem, e.criado_em
           limit 1;
        else
          select a.departamento_id into v_dep from public.advogados a where a.id = new.advogado_id;
          if v_dep is null then return null; end if;
          select e.id, e.departamento_id into v_etapa, v_dep_eta
            from public.zorvin_etapas e
           where e.departamento_id = v_dep and e.advogado_id is null and e.ativo
           order by e.ordem, e.criado_em
           limit 1;
        end if;
        if v_etapa is null then return null; end if;

        insert into public.zorvin_cartoes (contato_id, departamento_id, advogado_id, etapa_id)
        values (new.contato_id, v_dep_eta, v_telefone, v_etapa)
        on conflict (contato_id, departamento_id, advogado_id) do nothing;
      exception when others then
        raise warning 'Zorvin: o cliente novo não entrou no funil (%): %', sqlstate, sqlerrm;
      end;
      return null;
    end
    $function$
;

-- zorvin_funil_do_telefone(p_telefone uuid, p_ligar boolean)
CREATE OR REPLACE FUNCTION public.zorvin_funil_do_telefone(p_telefone uuid, p_ligar boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    declare
      v_dep      bigint;
      v_funil    uuid;
      v_ativo    boolean;
      v_etapas   integer := 0;
      v_cartoes  integer := 0;
      v_primeira uuid;
    begin
      if not public.zorvin_admin() then
        raise exception 'Só quem administra muda o funil de um telefone.' using errcode = '42501';
      end if;
      if not exists (select 1 from public.advogados a where a.id = p_telefone) then
        raise exception 'Este telefone não existe.' using errcode = '22023';
      end if;
      select f.id, f.ativo, f.departamento_id into v_funil, v_ativo, v_dep
        from public.zorvin_funis f where f.advogado_id = p_telefone;

      if p_ligar then
        if v_funil is null then
          select a.departamento_id into v_dep from public.advogados a where a.id = p_telefone;
          if v_dep is null then
            raise exception 'Este telefone não tem departamento — ponha-o num departamento antes.' using errcode = '22023';
          end if;
          insert into public.zorvin_funis (departamento_id, advogado_id, ativo, criado_por, mudado_em, mudado_por)
          values (v_dep, p_telefone, true, auth.uid(), now(), auth.uid())
          returning id into v_funil;
        elsif not v_ativo then
          update public.zorvin_funis set ativo = true, mudado_em = now(), mudado_por = auth.uid()
           where id = v_funil;
        end if;

        -- AS ETAPAS NASCEM COPIADAS das ativas do departamento, só se o funil
        -- do telefone ainda não tem nenhuma: ligar de novo não duplica nada,
        -- nem ressuscita a etapa que alguém tirou de uso.
        if not exists (select 1 from public.zorvin_etapas e where e.advogado_id = p_telefone) then
          insert into public.zorvin_etapas (departamento_id, advogado_id, nome, ordem, cor)
          select v_dep, p_telefone, e.nome, e.ordem, e.cor
            from public.zorvin_etapas e
           where e.departamento_id = v_dep and e.advogado_id is null and e.ativo;
          get diagnostics v_etapas = row_count;
          if v_etapas = 0 then
            insert into public.zorvin_etapas (departamento_id, advogado_id, nome, ordem, cor)
            select v_dep, p_telefone, v.nome, v.ordem, v.cor
              from (values ('Novo contato', 10, '#53bdeb'), ('Em atendimento', 20, '#00a884'),
                           ('Aguardando cliente', 30, '#ffb02e'), ('Proposta/acordo enviado', 40, '#a78bfa'),
                           ('Acordo fechado', 50, '#25d366'), ('Em execução', 60, '#0ea5e9'),
                           ('Encerrado', 70, '#8696a0')) as v(nome, ordem, cor);
            get diagnostics v_etapas = row_count;
          end if;
        end if;

        select e.id into v_primeira
          from public.zorvin_etapas e
         where e.advogado_id = p_telefone and e.ativo
         order by e.ordem, e.criado_em
         limit 1;
        -- OS CLIENTES: quem está no funil do departamento e conversa por este
        -- telefone, na etapa de MESMO NOME (sem acento nem maiúscula de
        -- diferença, ela é a mesma coluna). Quem foi tirado do funil, não.
        if v_primeira is not null then
          insert into public.zorvin_cartoes (contato_id, departamento_id, advogado_id, etapa_id)
          select k.contato_id, v_dep, p_telefone,
                 coalesce((select e2.id from public.zorvin_etapas e2
                            where e2.advogado_id = p_telefone and e2.ativo
                              and lower(btrim(e2.nome)) = lower(btrim(e1.nome))
                            order by e2.ordem limit 1),
                          v_primeira)
            from public.zorvin_cartoes k
            join public.zorvin_etapas e1 on e1.id = k.etapa_id
           where k.departamento_id = v_dep and k.advogado_id is null
             and exists (select 1 from public.conversas c
                          where c.contato_id = k.contato_id and c.advogado_id = p_telefone)
          on conflict (contato_id, departamento_id, advogado_id) do nothing;
          get diagnostics v_cartoes = row_count;
        end if;
        return jsonb_build_object('funil', v_funil, 'ativo', true, 'etapas', v_etapas, 'cartoes', v_cartoes);
      end if;

      -- DESLIGAR: o telefone volta ao funil do departamento.
      if v_funil is null or not v_ativo then
        return jsonb_build_object('funil', v_funil, 'ativo', false, 'etapas', 0, 'cartoes', 0);
      end if;
      update public.zorvin_funis set ativo = false, mudado_em = now(), mudado_por = auth.uid()
       where id = v_funil;
      select e.id into v_primeira
        from public.zorvin_etapas e
       where e.departamento_id = v_dep and e.advogado_id is null and e.ativo
       order by e.ordem, e.criado_em
       limit 1;
      -- Quem só tinha cartão no funil do telefone ganha um no do departamento,
      -- na etapa de mesmo nome. O cartão do telefone fica guardado.
      if v_primeira is not null then
        insert into public.zorvin_cartoes (contato_id, departamento_id, advogado_id, etapa_id)
        select k.contato_id, v_dep, null::uuid,
               coalesce((select e2.id from public.zorvin_etapas e2
                          where e2.departamento_id = v_dep and e2.advogado_id is null and e2.ativo
                            and lower(btrim(e2.nome)) = lower(btrim(e1.nome))
                          order by e2.ordem limit 1),
                        v_primeira)
          from public.zorvin_cartoes k
          join public.zorvin_etapas e1 on e1.id = k.etapa_id
         where k.advogado_id = p_telefone
        on conflict (contato_id, departamento_id, advogado_id) do nothing;
        get diagnostics v_cartoes = row_count;
      end if;
      return jsonb_build_object('funil', v_funil, 'ativo', false, 'etapas', 0, 'cartoes', v_cartoes);
    end
    $function$
;

-- zorvin_funil_para_a_ia(p_limite integer, p_quieto_min integer)
CREATE OR REPLACE FUNCTION public.zorvin_funil_para_a_ia(p_limite integer DEFAULT 5, p_quieto_min integer DEFAULT 10)
 RETURNS TABLE(cartao_id uuid, contato_id uuid, departamento_id bigint, telefone_id uuid, etapa_id uuid, movido_em timestamp with time zone, pessoa_decidiu_em timestamp with time zone, ia_leu_ate timestamp with time zone, ia_motivo text, ultima timestamp with time zone, conversas uuid[])
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
      select k.id, k.contato_id, k.departamento_id, k.advogado_id, k.etapa_id, k.movido_em,
             case when k.movido_por is not null and k.movido_em > k.criado_em then k.movido_em end,
             k.ia_leu_ate, k.ia_motivo, u.ultima, u.conversas
        from public.zorvin_cartoes k
        join public.zorvin_funis f
          on f.ia_ligada
         and f.departamento_id = k.departamento_id
         and f.advogado_id is not distinct from k.advogado_id
         and (f.advogado_id is null or f.ativo)
        join public.contatos ct on ct.id = k.contato_id and ct.numero not like 'grupo:%'
        cross join lateral (
          select max(c.ultima_atividade) as ultima,
                 array_agg(c.id order by c.ultima_atividade desc nulls last) as conversas
            from public.conversas c
            join public.advogados a on a.id = c.advogado_id
           where c.contato_id = k.contato_id
             and case when k.advogado_id is not null then c.advogado_id = k.advogado_id
                      else a.departamento_id = k.departamento_id
                           and not exists (select 1 from public.zorvin_funis g
                                            where g.advogado_id = a.id and g.ativo)
                 end
        ) u
       where u.ultima is not null
         and u.ultima < now() - make_interval(mins => greatest(coalesce(p_quieto_min, 10), 0))
         and (k.ia_leu_ate is null or u.ultima > k.ia_leu_ate)
         and not (k.movido_por is not null and k.movido_em > k.criado_em and k.movido_em >= u.ultima)
       order by u.ultima desc, k.id
       limit greatest(least(coalesce(p_limite, 5), 50), 1)
    $function$
;

-- zorvin_funil_trazer(p_departamento bigint, p_dias integer, p_telefone uuid)
CREATE OR REPLACE FUNCTION public.zorvin_funil_trazer(p_departamento bigint, p_dias integer DEFAULT 30, p_telefone uuid DEFAULT NULL::uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
    declare
      v_etapa uuid;
      v_dep   bigint;
      v_n     integer;
    begin
      if not public.zorvin_admin() then
        raise exception 'Só quem administra traz as conversas para o funil.' using errcode = '42501';
      end if;
      if p_dias is null or p_dias < 1 or p_dias > 3650 then
        raise exception 'Escolha de 1 a 3650 dias.' using errcode = '22023';
      end if;

      if p_telefone is not null then
        if not exists (select 1 from public.zorvin_funis f where f.advogado_id = p_telefone and f.ativo) then
          raise exception 'Este telefone usa o funil do departamento — traga as conversas por lá.' using errcode = '22023';
        end if;
        select e.id, e.departamento_id into v_etapa, v_dep
          from public.zorvin_etapas e
         where e.advogado_id = p_telefone and e.ativo
         order by e.ordem, e.criado_em
         limit 1;
        if v_etapa is null then
          raise exception 'O funil deste telefone ainda não tem etapa ativa.' using errcode = '22023';
        end if;
        insert into public.zorvin_cartoes (contato_id, departamento_id, advogado_id, etapa_id)
        select distinct c.contato_id, v_dep, p_telefone, v_etapa
          from public.conversas c
          join public.contatos ct on ct.id = c.contato_id
         where c.advogado_id = p_telefone
           and c.ultima_atividade >= now() - make_interval(days => p_dias)
           and coalesce(ct.numero, '') not like 'grupo:%'
        on conflict (contato_id, departamento_id, advogado_id) do nothing;
      else
        select e.id into v_etapa
          from public.zorvin_etapas e
         where e.departamento_id = p_departamento and e.advogado_id is null and e.ativo
         order by e.ordem, e.criado_em
         limit 1;
        if v_etapa is null then
          raise exception 'Este departamento ainda não tem etapa ativa no funil.' using errcode = '22023';
        end if;
        -- SÓ OS TELEFONES QUE USAM O FUNIL DO DEPARTAMENTO: os de funil
        -- próprio trazem os seus pelo funil deles.
        insert into public.zorvin_cartoes (contato_id, departamento_id, advogado_id, etapa_id)
        select distinct c.contato_id, p_departamento, null::uuid, v_etapa
          from public.conversas c
          join public.advogados a on a.id = c.advogado_id
          join public.contatos ct on ct.id = c.contato_id
         where a.departamento_id = p_departamento
           and not exists (select 1 from public.zorvin_funis f where f.advogado_id = a.id and f.ativo)
           and c.ultima_atividade >= now() - make_interval(days => p_dias)
           and coalesce(ct.numero, '') not like 'grupo:%'
        on conflict (contato_id, departamento_id, advogado_id) do nothing;
      end if;

      get diagnostics v_n = row_count;
      return v_n;
    end
    $function$
;

-- zorvin_gasto_da_ia(p_dias integer)
CREATE OR REPLACE FUNCTION public.zorvin_gasto_da_ia(p_dias integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
      select coalesce(jsonb_agg(jsonb_build_object(
               'dia', t.dia, 'rota', t.rota, 'modelo', t.modelo, 'chamadas', t.chamadas,
               'entrada', t.entrada, 'cache_escrita_5m', t.e5, 'cache_escrita_1h', t.e1,
               'cache_lida', t.lida, 'saida', t.saida, 'custo_usd', t.custo)
               order by t.dia desc, t.custo desc nulls last, t.rota, t.modelo), '[]'::jsonb)
        from (
          select (u.quando at time zone 'America/Sao_Paulo')::date as dia, u.rota, u.modelo,
                 count(*) as chamadas,
                 sum(u.entrada) as entrada, sum(u.cache_escrita_5m) as e5, sum(u.cache_escrita_1h) as e1,
                 sum(u.cache_lida) as lida, sum(u.saida) as saida, sum(u.custo_usd) as custo
            from public.zorvin_uso_da_ia u
           where u.quando >= ((now() at time zone 'America/Sao_Paulo')::date
                              - (greatest(1, least(coalesce(p_dias, 30), 366)) - 1))::timestamp
                             at time zone 'America/Sao_Paulo'
           group by 1, 2, 3
        ) t
    $function$
;

-- zorvin_horario_de(p_semana jsonb, p_fuso text, p_quando timestamp with time zone)
CREATE OR REPLACE FUNCTION public.zorvin_horario_de(p_semana jsonb, p_fuso text DEFAULT 'America/Sao_Paulo'::text, p_quando timestamp with time zone DEFAULT now())
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
    declare
      v_fuso  text := coalesce(nullif(btrim(p_fuso), ''), 'America/Sao_Paulo');
      v_local timestamp;
      v_hoje  date;
      v_agora time;
      v_faixa time[];
      v_dia   date;
      i       int;
      v_abre_em   timestamptz;
      v_fechou_em timestamptz;
    begin
      v_local := coalesce(p_quando, now()) at time zone v_fuso;
      v_hoje := v_local::date;
      v_agora := v_local::time;

      v_faixa := public.zorvin_expediente_do_dia(p_semana, v_hoje);
      if v_faixa is not null and v_agora >= v_faixa[1] and v_agora < v_faixa[2] then
        return jsonb_build_object(
          'aberto', true,
          'fecha_em', (v_hoje + v_faixa[2]) at time zone v_fuso,
          'abre_em', null, 'fechou_em', null);
      end if;

      for i in 0..31 loop
        v_dia := v_hoje + i;
        v_faixa := public.zorvin_expediente_do_dia(p_semana, v_dia);
        if v_faixa is not null and (i > 0 or v_agora < v_faixa[1]) then
          v_abre_em := (v_dia + v_faixa[1]) at time zone v_fuso;
          exit;
        end if;
      end loop;

      for i in 0..31 loop
        v_dia := v_hoje - i;
        v_faixa := public.zorvin_expediente_do_dia(p_semana, v_dia);
        if v_faixa is not null and (i > 0 or v_agora >= v_faixa[2]) then
          v_fechou_em := (v_dia + v_faixa[2]) at time zone v_fuso;
          exit;
        end if;
      end loop;

      return jsonb_build_object('aberto', false, 'fecha_em', null,
                                'abre_em', v_abre_em, 'fechou_em', v_fechou_em);
    end
    $function$
;

-- zorvin_ia_do_funil(p_departamento bigint, p_telefone uuid, p_ligar boolean, p_de_novo boolean)
CREATE OR REPLACE FUNCTION public.zorvin_ia_do_funil(p_departamento bigint, p_telefone uuid DEFAULT NULL::uuid, p_ligar boolean DEFAULT true, p_de_novo boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    declare
      v_funil  uuid;
      v_dep    bigint;
      v_antes  boolean;
      v_n      integer := 0;
    begin
      if not coalesce(public.zorvin_admin(), false) then
        raise exception 'Só quem administra liga a IA no funil.' using errcode = '42501';
      end if;
      if p_telefone is not null then
        select f.id, f.departamento_id, f.ia_ligada into v_funil, v_dep, v_antes
          from public.zorvin_funis f where f.advogado_id = p_telefone and f.ativo;
        if v_funil is null then
          raise exception 'Este telefone usa o funil do departamento — ligue a IA por lá.' using errcode = '22023';
        end if;
      else
        if not exists (select 1 from public.departamentos d where d.id = p_departamento) then
          raise exception 'Este departamento não existe.' using errcode = '22023';
        end if;
        v_dep := p_departamento;
        select f.id, f.ia_ligada into v_funil, v_antes
          from public.zorvin_funis f where f.departamento_id = p_departamento and f.advogado_id is null;
      end if;

      -- SEM PARA ONDE MOVER, NÃO LIGA: com menos de duas etapas em uso a IA
      -- só teria a etapa de agora para escolher.
      if p_ligar and (select count(*) from public.zorvin_etapas e
                       where e.departamento_id = v_dep
                         and e.advogado_id is not distinct from p_telefone and e.ativo) < 2 then
        raise exception 'Este funil precisa de pelo menos duas etapas em uso para a IA ter para onde mover.'
          using errcode = '22023';
      end if;

      if v_funil is null then
        insert into public.zorvin_funis (departamento_id, advogado_id, ativo, criado_por, ia_ligada)
        values (v_dep, null, true, auth.uid(), false)
        returning id, ia_ligada into v_funil, v_antes;
      end if;

      update public.zorvin_funis
         set ia_ligada = p_ligar, ia_mudada_em = now(), ia_mudada_por = auth.uid()
       where id = v_funil;

      -- A PASSADA: ao ligar (quem estava desligado) ou ao pedir de novo.
      if p_ligar and (not coalesce(v_antes, false) or p_de_novo) then
        update public.zorvin_cartoes k
           set ia_leu_ate = null
         where k.departamento_id = v_dep
           and k.advogado_id is not distinct from p_telefone
           and k.ia_leu_ate is not null;
      end if;
      if p_ligar then
        select count(*) into v_n
          from public.zorvin_cartoes k
         where k.departamento_id = v_dep
           and k.advogado_id is not distinct from p_telefone
           and k.ia_leu_ate is null
           and exists (select 1 from public.conversas c
                         join public.advogados a on a.id = c.advogado_id
                        where c.contato_id = k.contato_id
                          and case when p_telefone is not null then c.advogado_id = p_telefone
                                   else a.departamento_id = v_dep
                                        and not exists (select 1 from public.zorvin_funis g
                                                         where g.advogado_id = a.id and g.ativo)
                              end)
           and not exists (select 1 from public.contatos ct
                            where ct.id = k.contato_id and ct.numero like 'grupo:%');
      end if;
      return jsonb_build_object('ligada', p_ligar, 'clientes', v_n);
    end
    $function$
;

-- zorvin_linha_caida_desde(p_advogado uuid)
CREATE OR REPLACE FUNCTION public.zorvin_linha_caida_desde(p_advogado uuid)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_erro timestamptz;
begin
  select max(fe.criado_em) into v_erro
    from public.fila_envio fe
    join public.conversas c on c.id = fe.conversa_id
   where c.advogado_id = p_advogado
     and fe.status = 'erro'
     and fe.criado_em > now() - interval '30 days'
     and (coalesce(to_jsonb(fe) ->> 'erro_motivo', '') || ' ' || coalesce(to_jsonb(fe) ->> 'erro_detalhe', ''))
         ~* '(desconect|disconnected|not connected|reconectar)';
  if v_erro is null then return null; end if;
  -- SINAL DE VIDA 1: saiu alguma coisa por ela depois do erro.
  if exists (select 1 from public.fila_envio f2
               join public.conversas c2 on c2.id = f2.conversa_id
              where c2.advogado_id = p_advogado and f2.status = 'enviada'
                and coalesce((to_jsonb(f2) ->> 'enviado_em')::timestamptz, f2.criado_em) > v_erro) then
    return null;
  end if;
  -- SINAL DE VIDA 2: chegou alguma coisa por ela depois do erro.
  if exists (select 1 from public.mensagens m
               join public.conversas c3 on c3.id = m.conversa_id
              where c3.advogado_id = p_advogado and m.criado_em > v_erro) then
    return null;
  end if;
  return v_erro;
end
$function$
;

-- zorvin_marcar_espera()
CREATE OR REPLACE FUNCTION public.zorvin_marcar_espera()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare
  nossa     timestamptz;
  carencia  interval;
begin
  -- DENTRO DO BLOCO, e não na declaração: o `exception` lá de baixo não
  -- protege a declaração das variáveis (auditoria de 07/10).
  carencia := public.zorvin_carencia_da_espera();
  if new.origem = 'contato' then
    -- A CONVERSA ARQUIVADA NÃO ENTRA NA FILA DE ESPERA (057): ela está
    -- finalizada, e quase sempre é propaganda.
    if exists (select 1 from public.conversas c
                where c.id = new.conversa_id and c.arquivada) then
      return null;
    end if;
    if exists (select 1 from public.mensagens m
                where m.conversa_id = new.conversa_id
                  and m.origem = 'advogado' and not m.automatica
                  and m.criado_em >= new.criado_em)
       or exists (select 1 from public.conversas c
                   where c.id = new.conversa_id
                     and c.tratada_em >= new.criado_em) then
      return null;
    end if;

    select greatest(
             (select max(m.criado_em) from public.mensagens m
               where m.conversa_id = new.conversa_id
                 and m.origem = 'advogado' and not m.automatica),
             c.tratada_em)
      into nossa
      from public.conversas c
     where c.id = new.conversa_id;

    if nossa is null or new.criado_em > nossa + carencia then
      update public.conversas
         set esperando_desde = case
               when esperando_desde is null then new.criado_em
               when nossa is not null
                    and esperando_desde <= nossa + carencia then new.criado_em
               else least(esperando_desde, new.criado_em)
             end
       where id = new.conversa_id;
    else
      update public.conversas
         set esperando_desde = coalesce(esperando_desde, new.criado_em)
       where id = new.conversa_id;
    end if;

  elsif new.origem = 'advogado' and not coalesce(new.automatica, false) then
    update public.conversas
       set esperando_desde = null,
           tratada_em = null
     where id = new.conversa_id
       and coalesce(esperando_desde, tratada_em) <= new.criado_em;
  end if;
  return null;
exception when others then
  raise warning 'zorvin_espera: %', sqlerrm;
  return null;
end
$function$
;

-- zorvin_mensagens_da_equipe(p_desde date, p_limite integer)
CREATE OR REPLACE FUNCTION public.zorvin_mensagens_da_equipe(p_desde date DEFAULT NULL::date, p_limite integer DEFAULT 20000)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
declare
  -- SEM DATA, os últimos 30 dias de Brasília. A porta sempre manda a data; o
  -- padrão é para quem chamar à mão no editor.
  v_desde  date    := coalesce(p_desde, (now() at time zone 'America/Sao_Paulo')::date - 30);
  v_limite integer := greatest(coalesce(p_limite, 20000), 1);
  v_linhas jsonb;
  v_cortou boolean;
begin
  with
  -- AS MENSAGENS DE GENTE DA EQUIPE desde a meia-noite de Brasília de
  -- `v_desde`. Cada condição está explicada no cabeçalho.
  candidatas as (
    select m.id, m.conversa_id, m.criado_em, m.enviado_por, m.enviado_por_id,
           (m.criado_em at time zone 'America/Sao_Paulo')::date as dia
      from mensagens m
     where m.criado_em >= (v_desde::timestamp at time zone 'America/Sao_Paulo')
       and m.origem = 'advogado'
       and not coalesce(m.automatica, false)
       and not coalesce(m.pelo_quazar, false)
       and not coalesce(m.apagada, false)
       and (m.enviado_por_id is not null or nullif(btrim(m.enviado_por), '') is not null)
       and not exists (select 1 from zorvin_respostas_automaticas ra
                        where ra.id_uazapi = m.id_uazapi)
  ),
  -- A PRIMEIRA DE CADA CONVERSA EM CADA DIA. O id desempata duas no mesmo
  -- instante, para a resposta não mudar de uma chamada para outra.
  primeiras as (
    select distinct on (conversa_id, dia) id, conversa_id, dia, criado_em, enviado_por, enviado_por_id
      from candidatas
     order by conversa_id, dia, criado_em, id
  ),
  -- UMA A MAIS que o limite: é ela que diz se o limite cortou.
  escolhidas as (
    select p.*, c.advogado_id, ct.numero as contato_numero, ct.vantoro_cliente_id,
           row_number() over (order by p.criado_em, p.conversa_id, p.id) as n
      from primeiras p
      join conversas c  on c.id = p.conversa_id
      join contatos  ct on ct.id = c.contato_id
     where ct.numero not like 'grupo:%'
     order by p.criado_em, p.conversa_id, p.id
     limit v_limite + 1
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'conversa_id',        e.conversa_id,
           'linha_numero',       a.numero,
           'contato_numero',     e.contato_numero,
           'vantoro_cliente_id', e.vantoro_cliente_id::text,
           'dia',                e.dia,
           'primeira_em',        e.criado_em,
           -- O MESMO `ultima_quem` DO RESUMO (033): o nome de hoje de quem
           -- mandou pelo painel, ou o rótulo gravado ("WhatsApp").
           'quem',               coalesce(nullif(btrim(u.nome), ''), nullif(btrim(e.enviado_por), '')),
           -- E O MESMO `ultima_pelo_celular`.
           'pelo_celular',       (e.enviado_por_id is null and e.enviado_por = 'WhatsApp')
         ) order by e.n) filter (where e.n <= v_limite), '[]'::jsonb),
         count(*) > v_limite
    into v_linhas, v_cortou
    from escolhidas e
    left join advogados a on a.id = e.advogado_id
    left join usuarios  u on u.id = e.enviado_por_id;

  return jsonb_build_object('gerado_em', now(), 'desde', v_desde,
                            'completo', not coalesce(v_cortou, false), 'mensagens', v_linhas);
end
$function$
;

-- zorvin_minutos_no_expediente(p_semana jsonb, p_fuso text, p_desde timestamp with time zone, p_ate timestamp with time zone)
CREATE OR REPLACE FUNCTION public.zorvin_minutos_no_expediente(p_semana jsonb, p_fuso text, p_desde timestamp with time zone, p_ate timestamp with time zone DEFAULT now())
 RETURNS integer
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
    declare
      v_fuso  text := coalesce(nullif(btrim(p_fuso), ''), 'America/Sao_Paulo');
      v_ate   timestamptz := coalesce(p_ate, now());
      v_dia   date;
      v_fim   date;
      v_faixa time[];
      v_abre  timestamptz;
      v_fecha timestamptz;
      v_seg   numeric := 0;
    begin
      if p_desde is null or p_desde >= v_ate then
        return 0;
      end if;
      if p_semana is null or jsonb_typeof(p_semana) <> 'object' then
        return floor(extract(epoch from v_ate - p_desde) / 60)::int;
      end if;
      v_dia := (p_desde at time zone v_fuso)::date;
      v_fim := (v_ate at time zone v_fuso)::date;
      if v_fim - v_dia > 62 then
        v_dia := v_fim - 62;
      end if;
      while v_dia <= v_fim loop
        v_faixa := public.zorvin_expediente_do_dia(p_semana, v_dia);
        if v_faixa is not null then
          v_abre := (v_dia + v_faixa[1]) at time zone v_fuso;
          v_fecha := (v_dia + v_faixa[2]) at time zone v_fuso;
          v_seg := v_seg + greatest(0, extract(epoch from least(v_ate, v_fecha) - greatest(p_desde, v_abre)));
        end if;
        v_dia := v_dia + 1;
      end loop;
      return floor(v_seg / 60)::int;
    end
    $function$
;

-- zorvin_nome_da_etiqueta(p_nome text)
CREATE OR REPLACE FUNCTION public.zorvin_nome_da_etiqueta(p_nome text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  declare
    v text;
    r record;
  begin
    if p_nome is null then return null; end if;
    v := upper(left(btrim(p_nome), 1)) || lower(substr(btrim(p_nome), 2));
    for r in select palavra, forma from public.zorvin_etiqueta_palavras loop
      v := regexp_replace(v, '\m' || r.palavra || '\M', r.forma, 'gi');
    end loop;
    return v;
  end $function$
;

-- zorvin_nome_em_maiusculas()
CREATE OR REPLACE FUNCTION public.zorvin_nome_em_maiusculas()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
  declare
    j jsonb := to_jsonb(new);
    v text;
  begin
    if j ? 'nome_zorvin' then
      v := nullif(upper(btrim(j ->> 'nome_zorvin')), '');
      if v is distinct from (j ->> 'nome_zorvin') then
        new := jsonb_populate_record(new, jsonb_build_object('nome_zorvin', v));
      end if;
    end if;
    if j ? 'vantoro_nome' then
      v := nullif(upper(btrim(j ->> 'vantoro_nome')), '');
      if v is distinct from (j ->> 'vantoro_nome') then
        new := jsonb_populate_record(new, jsonb_build_object('vantoro_nome', v));
      end if;
    end if;
    return new;
  exception when others then
    -- Gravar o contato vale mais do que a caixa do nome.
    raise warning 'Zorvin: o nome em maiúsculas não foi aplicado (%).', sqlerrm;
    return new;
  end $function$
;

-- zorvin_ordenar_assuntos()
CREATE OR REPLACE FUNCTION public.zorvin_ordenar_assuntos()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
    begin
      perform pg_advisory_xact_lock(hashtextextended('zorvin_ordenar_assuntos', 0));
      update public.zorvin_assuntos a
         set ordem = x.posicao
        from (select s.id,
                     row_number() over (
                       order by s.fica_no_fim,
                                public.zorvin_chave_do_assunto(s.nome) collate "C",
                                s.nome collate "C", s.id) as posicao
                from public.zorvin_assuntos s) x
       where a.id = x.id
         and a.ordem is distinct from x.posicao;
    end
    $function$
;

-- zorvin_pede_atencao(p_contato uuid)
CREATE OR REPLACE FUNCTION public.zorvin_pede_atencao(p_contato uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_array_length(public.zorvin_atencao_do_contato(p_contato)) > 0
$function$
;

-- zorvin_prazo_dos_protocolos(p_ids uuid[], p_agora timestamp with time zone)
CREATE OR REPLACE FUNCTION public.zorvin_prazo_dos_protocolos(p_ids uuid[], p_agora timestamp with time zone DEFAULT now())
 RETURNS TABLE(id uuid, departamento_id bigint, limite integer, acao_em timestamp with time zone, min_acao integer, min_resposta integer)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
      with alvos as materialized (
        -- SÓ O QUE O CLIENTE ABRIU: na conversa começada por nós e no Reabrir
        -- não houve cliente esperando.
        select z.id, a.departamento_id,
               coalesce(v.minutos, 30) as limite,
               z.aberto_em,
               least(z.primeira_resposta_em, z.finalizado_em) as acao_em,
               -- SEM AÇÃO, CONTA ATÉ AGORA: é assim que se sabe se o prazo já
               -- venceu para quem ainda espera.
               coalesce(least(z.primeira_resposta_em, z.finalizado_em), p_agora) as fim_acao,
               z.primeira_resposta_em as fim_resposta,
               -- A SEMANA E O FUSO DO DEPARTAMENTO (021). Sem a semana, conta
               -- o relógio inteiro — a régua de `zorvin_minutos_no_expediente`.
               case when jsonb_typeof(f.semana) = 'object' then f.semana end as semana,
               coalesce(nullif(btrim(f.fuso), ''), 'America/Sao_Paulo') as fuso
          from public.zorvin_atendimentos z
          join public.conversas c on c.id = z.conversa_id
          left join public.advogados a on a.id = c.advogado_id
          left join public.zorvin_aviso_de_espera v on v.departamento_id = a.departamento_id
          left join public.zorvin_fora_do_horario f on f.departamento_id = a.departamento_id
         where z.id = any (p_ids)
           and z.origem = 'cliente'
      ),
      pontas as materialized (
        -- O DIA DE CADA PONTA, no fuso do departamento. E o primeiro dia que
        -- conta: no máximo 62 dias antes do fim, a régua do 041.
        select x.id, x.aberto_em, x.fim_acao, x.fim_resposta, x.semana, x.fuso,
               (x.aberto_em at time zone x.fuso)::date as dia_aberto,
               greatest((x.aberto_em at time zone x.fuso)::date,
                        (x.fim_acao at time zone x.fuso)::date - 62) as ini_acao,
               case when x.fim_resposta is not null
                    then greatest((x.aberto_em at time zone x.fuso)::date,
                                  (x.fim_resposta at time zone x.fuso)::date - 62) end as ini_resposta,
               greatest((x.fim_acao at time zone x.fuso)::date,
                        coalesce((x.fim_resposta at time zone x.fuso)::date,
                                 (x.fim_acao at time zone x.fuso)::date)) as dia_fim
          from alvos x
         where x.semana is not null
      ),
      dias as (
        -- CADA DIA DE CADA PROTOCOLO, com a faixa da semana daquele dia.
        select p.id, d::date as dia, p.semana, p.fuso,
               p.semana -> (array['seg','ter','qua','qui','sex','sab','dom'])[extract(isodow from d)::int] as faixa
          from pontas p
          cross join lateral generate_series(p.ini_acao::timestamp, p.dia_fim::timestamp, interval '1 day') d
      ),
      janelas as (
        -- QUANDO O DEPARTAMENTO ABRE E FECHA NAQUELE DIA. A hora só é lida
        -- depois de a forma ser conferida (o `case` garante a ordem): uma
        -- semana com lixo não pode derrubar o Painel. Feriado não abre.
        select j.id, j.dia,
               case when j.ok then ((j.dia + (j.faixa ->> 0)::time) at time zone j.fuso) end as abre,
               case when j.ok then ((j.dia + (j.faixa ->> 1)::time) at time zone j.fuso) end as fecha
          from (select d.*,
                       -- `case`, e não `and`: o banco não promete a ordem de um `and`,
                       -- e o tamanho de algo que não é lista estoura.
                       case when jsonb_typeof(d.faixa) is distinct from 'array' then false
                            when jsonb_array_length(d.faixa) <> 2 then false
                            else coalesce((d.faixa ->> 0) ~ '^(([01]?[0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?|24:00(:00)?)$'
                                          and (d.faixa ->> 1) ~ '^(([01]?[0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?|24:00(:00)?)$',
                                          false)
                                 and not exists (select 1 from public.zorvin_feriados h where h.dia = d.dia)
                            end as ok
                  from dias d) j
      ),
      somas as (
        select j.id,
               sum(case when j.dia >= p.ini_acao
                        then greatest(0, extract(epoch from least(p.fim_acao, j.fecha) - greatest(p.aberto_em, j.abre)))
                        else 0 end) as s_acao,
               sum(case when p.fim_resposta is not null and j.dia >= p.ini_resposta
                        then greatest(0, extract(epoch from least(p.fim_resposta, j.fecha) - greatest(p.aberto_em, j.abre)))
                        else 0 end) as s_resposta
          from janelas j
          join pontas p on p.id = j.id
         where j.abre is not null and j.abre < j.fecha
         group by j.id
      )
      select x.id, x.departamento_id, x.limite, x.acao_em,
             (case when x.semana is null
                   then floor(greatest(0, extract(epoch from x.fim_acao - x.aberto_em)) / 60)
                   else floor(coalesce(s.s_acao, 0) / 60) end)::integer,
             (case when x.fim_resposta is null then null
                   when x.semana is null
                   then floor(greatest(0, extract(epoch from x.fim_resposta - x.aberto_em)) / 60)
                   else floor(coalesce(s.s_resposta, 0) / 60) end)::integer
        from alvos x
        left join somas s on s.id = x.id
    $function$
;

-- zorvin_proximo_protocolo(p_quando timestamp with time zone)
CREATE OR REPLACE FUNCTION public.zorvin_proximo_protocolo(p_quando timestamp with time zone)
 RETURNS text
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
      select public.zorvin_formatar_protocolo(nextval('public.zorvin_protocolo_seq'), p_quando)
    $function$
;

-- zorvin_quazar_de_dia_pendentes(p_limite integer, p_quieto_s integer)
CREATE OR REPLACE FUNCTION public.zorvin_quazar_de_dia_pendentes(p_limite integer DEFAULT 5, p_quieto_s integer DEFAULT 60)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_out jsonb := '[]'::jsonb;
  r     record;
  v_h   jsonb;
begin
  for r in
    select c.id as conversa_id, c.advogado_id, a.nome as telefone, d.nome as departamento, qd.modo,
           f.semana, coalesce(f.fuso, 'America/Sao_Paulo') as fuso, m.id as msg_id, m.criado_em as msg_em
      from public.conversas c
      join public.zorvin_quazar_de_dia qd on qd.advogado_id = c.advogado_id and qd.modo in ('ensaio', 'valendo')
      join public.contatos ct on ct.id = c.contato_id
      join public.advogados a on a.id = c.advogado_id
      left join public.departamentos d on d.id = a.departamento_id
      left join public.zorvin_fora_do_horario f on f.departamento_id = a.departamento_id
      cross join lateral (
        select m.id, m.criado_em, m.origem
          from public.mensagens m
         where m.conversa_id = c.id
         order by m.criado_em desc, m.id desc
         limit 1) m
     where c.situacao = 'aguardando'
       and not coalesce((to_jsonb(c) ->> 'arquivada')::boolean, false)
       and ct.numero not like 'grupo:%'
       and coalesce(a.ativo = false, false) = false
       and m.origem = 'contato'
       and m.criado_em > now() - interval '12 hours'
       and m.criado_em <= now() - make_interval(secs => greatest(coalesce(p_quieto_s, 60), 0))
       and not exists (select 1 from public.zorvin_quazar_noturno q
                        where q.conversa_id = c.id and q.cliente_ate >= m.criado_em and q.periodo = 'dia')
       and not exists (select 1 from public.fila_envio fe
                        where fe.conversa_id = c.id and not fe.pelo_quazar
                          and fe.status in ('pendente', 'enviando')
                          and (to_jsonb(fe) ->> 'agendada_para') is null)
       -- VALENDO, a linha caída (070) fica de fora: a mensagem não sairia, e
       -- a IA seria paga à toa. Ela volta quando a linha der sinal de vida.
       and (qd.modo <> 'valendo' or public.zorvin_linha_caida_desde(c.advogado_id) is null)
     order by m.criado_em
  loop
    exit when jsonb_array_length(v_out) >= greatest(coalesce(p_limite, 5), 1);
    if r.semana is not null then
      v_h := public.zorvin_horario_de(r.semana, r.fuso, now());
      continue when not coalesce((v_h ->> 'aberto')::boolean, false);
    end if;
    v_out := v_out || jsonb_build_object(
      'conversa_id', r.conversa_id,
      'advogado_id', r.advogado_id,
      'telefone', r.telefone,
      'departamento', r.departamento,
      'modo', r.modo,
      'fuso', r.fuso,
      'cliente_ate', r.msg_em,
      'cliente_ate_id', r.msg_id);
  end loop;
  return v_out;
end
$function$
;

-- zorvin_quazar_noturno_avaliado()
CREATE OR REPLACE FUNCTION public.zorvin_quazar_noturno_avaliado()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
    begin
      if new.avaliacao is distinct from old.avaliacao or new.comentario is distinct from old.comentario then
        new.comentario := nullif(btrim(coalesce(new.comentario, '')), '');
        if new.avaliacao is null then
          new.avaliada_por := null;
          new.avaliada_em := null;
        else
          new.avaliada_por := auth.uid();
          new.avaliada_em := now();
        end if;
      end if;
      return new;
    end
    $function$
;

-- zorvin_quazar_noturno_pendentes(p_limite integer, p_quieto_s integer)
CREATE OR REPLACE FUNCTION public.zorvin_quazar_noturno_pendentes(p_limite integer DEFAULT 5, p_quieto_s integer DEFAULT 60)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_out      jsonb := '[]'::jsonb;
  v_carencia interval := interval '30 minutes';
  r          record;
  v_h        jsonb;
  v_fechou   timestamptz;
  v_ate      timestamptz;
  v_nossa    timestamptz;
begin
  begin
    v_carencia := coalesce(public.zorvin_carencia_da_espera(), interval '30 minutes');
  exception when undefined_function then
    v_carencia := interval '30 minutes';
  end;

  for r in
    select c.id as conversa_id, c.advogado_id, a.departamento_id, d.nome as departamento,
           f.semana, f.fuso, f.quazar, m.id as msg_id, m.criado_em as msg_em
      from public.conversas c
      join public.contatos ct on ct.id = c.contato_id
      join public.advogados a on a.id = c.advogado_id
      join public.departamentos d on d.id = a.departamento_id
      join public.zorvin_fora_do_horario f on f.departamento_id = a.departamento_id
      cross join lateral (
        select m.id, m.criado_em, m.origem
          from public.mensagens m
         where m.conversa_id = c.id
         order by m.criado_em desc, m.id desc
         limit 1) m
     where f.quazar <> 'desligado'
       -- A ARQUIVADA NÃO É CLIENTE ESPERANDO (057).
       and not coalesce((to_jsonb(c) ->> 'arquivada')::boolean, false)
       and c.ultima_atividade > now() - interval '12 hours'
       and ct.numero not like 'grupo:%'
       and coalesce(a.ativo = false, false) = false
       and m.origem = 'contato'
       and m.criado_em > now() - interval '12 hours'
       and m.criado_em <= now() - make_interval(secs => greatest(coalesce(p_quieto_s, 60), 0))
       -- SÓ O QUE O QUAZAR ESCREVEU À NOITE cobre a mensagem (061): o
       -- ensaio de dia não foi ao cliente.
       and not exists (select 1 from public.zorvin_quazar_noturno q
                        where q.conversa_id = c.id and q.cliente_ate >= m.criado_em
                          and q.periodo = 'noite')
     order by m.criado_em
  loop
    exit when jsonb_array_length(v_out) >= greatest(coalesce(p_limite, 5), 1);

    -- FECHADO AGORA, e o cliente escreveu depois do fechamento.
    v_h := public.zorvin_horario_de(r.semana, r.fuso, now());
    continue when coalesce((v_h ->> 'aberto')::boolean, false);
    v_ate := (v_h ->> 'abre_em')::timestamptz;
    continue when v_ate is null;
    v_fechou := (v_h ->> 'fechou_em')::timestamptz;
    continue when r.msg_em < coalesce(v_fechou, now() - interval '12 hours');

    -- A EQUIPE NA CONVERSA: a mensagem nossa (inclui o celular) ou o pedido
    -- na fila (a agendada que espera a hora não conta). A RESPOSTA DO PRÓPRIO
    -- QUAZAR (059) NÃO É A EQUIPE: com ela contada, o cliente que escreve de
    -- novo depois da primeira resposta dele ficaria sem resposta.
    select greatest(
             (select max(m.criado_em) from public.mensagens m
               where m.conversa_id = r.conversa_id and m.origem = 'advogado' and not m.pelo_quazar),
             (select max(fe.criado_em) from public.fila_envio fe
               where fe.conversa_id = r.conversa_id and not fe.pelo_quazar
                 and (to_jsonb(fe) ->> 'agendada_para') is null))
      into v_nossa;
    continue when v_nossa >= coalesce(v_fechou, r.msg_em - interval '12 hours');
    continue when v_nossa >= r.msg_em - v_carencia;

    v_out := v_out || jsonb_build_object(
      'conversa_id', r.conversa_id,
      'advogado_id', r.advogado_id,
      'departamento_id', r.departamento_id,
      'departamento', r.departamento,
      'modo', r.quazar,
      'fuso', r.fuso,
      'ate', v_ate,
      'fechou_em', v_fechou,
      'cliente_ate', r.msg_em,
      'cliente_ate_id', r.msg_id);
  end loop;
  return v_out;
end
$function$
;

-- zorvin_quazar_responde_confirmar(p_limite integer)
CREATE OR REPLACE FUNCTION public.zorvin_quazar_responde_confirmar(p_limite integer DEFAULT 50)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  r      record;
  v_fez  boolean;
  v_fin  integer := 0;
  v_abr  integer := 0;
  v_nao  integer := 0;
  v_cai  integer := 0;
begin
  for r in
    select q.id, q.conversa_id, q.cliente_ate_id, q.resposta_resolveu, q.resposta_resumo,
           q.resposta_fila_id, fe.status as fila_status, c.contato_id,
           (coalesce(to_jsonb(fe) ->> 'erro_motivo', '') || ' ' || coalesce(to_jsonb(fe) ->> 'erro_detalhe', ''))
             ~* '(desconect|disconnected|not connected|reconectar)' as linha_caiu
      from public.zorvin_quazar_faxina q
      join public.fila_envio fe on fe.id = q.resposta_fila_id
      join public.conversas c on c.id = q.conversa_id
     where q.resposta = 'na_fila'
       and fe.status in ('enviada', 'erro', 'descartada', 'cancelada')
     order by q.respondida_em
     limit greatest(least(p_limite, 500), 0)
  loop
    if r.fila_status <> 'enviada' then
      if r.fila_status = 'erro' and r.linha_caiu then
        -- A LINHA CAIU: a resposta não foi ao cliente por causa do telefone, e não
        -- dele. Devolve a vez, e ela é tentada de novo quando a linha voltar.
        update public.zorvin_quazar_faxina
           set resposta = null, resposta_em = null, respondida_em = null, resposta_fila_id = null,
               resposta_resolveu = null, resposta_resumo = null
         where id = r.id and resposta = 'na_fila';
        v_cai := v_cai + 1;
      else
        update public.zorvin_quazar_faxina set resposta = 'nao_saiu', resposta_em = now()
         where id = r.id and resposta = 'na_fila';
        v_nao := v_nao + 1;
      end if;
      continue;
    end if;
    -- SAIU: as bolhas vermelhas antigas do Quazar nesta conversa saem da tela.
    update public.fila_envio fe set status = 'descartada'
     where fe.conversa_id = r.conversa_id and fe.status = 'erro' and fe.id <> r.resposta_fila_id
       and coalesce((to_jsonb(fe) ->> 'pelo_quazar')::boolean, false);
    v_fez := false;
    if coalesce(r.resposta_resolveu, false) then
      continue when not public.zorvin_atencao_fresca();
      if not public.zorvin_pede_atencao(r.contato_id) then
        v_fez := public.zorvin_faxina_finalizar(r.conversa_id, 'tratada',
                   left('Respondida e finalizada pelo Quazar: '
                        || coalesce(nullif(btrim(r.resposta_resumo), ''), 'a dúvida do cliente foi respondida.'), 500),
                   r.cliente_ate_id);
      end if;
    end if;
    if v_fez then
      update public.zorvin_quazar_faxina
         set resposta = 'finalizou', resposta_em = now(), status = 'finalizada', finalizada_em = now()
       where id = r.id and resposta = 'na_fila';
      v_fin := v_fin + 1;
    else
      update public.zorvin_quazar_faxina set resposta = 'saiu', resposta_em = now()
       where id = r.id and resposta = 'na_fila';
      v_abr := v_abr + 1;
    end if;
  end loop;
  return jsonb_build_object('finalizadas', v_fin, 'abertas', v_abr, 'nao_saiu', v_nao, 'linha_caida', v_cai);
end
$function$
;

-- zorvin_quazar_responde_pendentes(p_limite integer, p_por_hora integer)
CREATE OR REPLACE FUNCTION public.zorvin_quazar_responde_pendentes(p_limite integer DEFAULT 10, p_por_hora integer DEFAULT 10)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_out    jsonb := '[]'::jsonb;
  v_linhas jsonb := '{}'::jsonb;
  r        record;
  v_aberto boolean;
  v_local  timestamp;
  v_ja     integer;
  v_caida  timestamptz;
  v_estado text;
begin
  for r in
    select q.id, q.conversa_id, q.advogado_id, q.cliente_ate_id, um.criado_em as cliente_ate,
           c.esperando_desde, c.contato_id, q.nome_para_saudar, d.nome as departamento,
           f.semana, coalesce(nullif(btrim(f.fuso), ''), 'America/Sao_Paulo') as fuso
      from public.zorvin_quazar_faxina q
      join public.conversas c on c.id = q.conversa_id
      join public.advogados a on a.id = c.advogado_id
      join public.departamentos d on d.id = a.departamento_id
      join public.contatos ct on ct.id = c.contato_id
      -- SÓ ONDE O QUAZAR RESPONDE (sem linha, não responde).
      join public.zorvin_quazar_responde rs on rs.departamento_id = a.departamento_id and rs.ligado
      left join public.zorvin_fora_do_horario f on f.departamento_id = a.departamento_id
      join public.mensagens um on um.id = q.cliente_ate_id
     where q.status in ('pendente', 'retomar')
       and q.resposta is null
       and c.situacao is distinct from 'finalizado'
       and coalesce((to_jsonb(c) ->> 'arquivada')::boolean, false) = false
       -- O CLIENTE AINDA ESPERA: a equipe que respondeu tirou a conversa da espera.
       and c.esperando_desde is not null
       and ct.numero not like 'grupo:%'
       and a.ativo is not false
       -- A ÚLTIMA MENSAGEM DO CLIENTE é a que o Quazar leu: a nova, a faxina lê primeiro.
       and not exists (select 1 from public.mensagens m
                        where m.conversa_id = q.conversa_id and m.origem = 'contato'
                          and (m.criado_em, m.id) > (um.criado_em, um.id))
       -- O QUAZAR JÁ FALOU depois da última mensagem do cliente (à noite, 059): não fala de novo.
       and not exists (select 1 from public.mensagens mq
                        where mq.conversa_id = q.conversa_id and mq.origem = 'advogado'
                          and coalesce((to_jsonb(mq) ->> 'pelo_quazar')::boolean, false)
                          and (mq.criado_em, mq.id) > (um.criado_em, um.id))
       and not exists (select 1 from public.fila_envio fe
                        where fe.conversa_id = q.conversa_id and fe.status in ('pendente', 'enviando'))
       -- UMA RESPOSTA POR ESPERA — menos quando ela pediu o nome completo e o
       -- CPF (071) e o cliente mandou um CPF depois: aí o Quazar fala de novo,
       -- até três vezes na mesma espera.
       and not exists (select 1 from public.zorvin_quazar_faxina g
                        where g.conversa_id = q.conversa_id and g.resposta = 'pensando')
       and (select count(*) from public.zorvin_quazar_faxina g
             where g.conversa_id = q.conversa_id
               and g.respondida_em is not null and g.respondida_em >= c.esperando_desde) < 3
       and not exists (select 1 from public.zorvin_quazar_faxina g
                        where g.conversa_id = q.conversa_id
                          and g.respondida_em is not null and g.respondida_em >= c.esperando_desde
                          and not (g.pediu_identificacao
                                   and exists (select 1 from public.mensagens mc
                                                where mc.conversa_id = q.conversa_id and mc.origem = 'contato'
                                                  and mc.criado_em > g.respondida_em
                                                  and (coalesce(mc.texto, '') || ' ' || coalesce(to_jsonb(mc) ->> 'transcricao', ''))
                                                      ~ '[0-9]{3}[.[:space:]-]?[0-9]{3}[.[:space:]-]?[0-9]{3}[.[:space:]-]?[0-9]{2}')))
     order by c.esperando_desde, q.id
  loop
    exit when jsonb_array_length(v_out) >= greatest(p_limite, 0);
    if r.semana is not null then
      v_aberto := coalesce((public.zorvin_horario_de(r.semana, r.fuso, now()) ->> 'aberto')::boolean, false);
    else
      v_local := now() at time zone 'America/Sao_Paulo';
      v_aberto := extract(isodow from v_local) between 1 and 5
                  and v_local::time >= time '08:00' and v_local::time < time '18:00'
                  and not exists (select 1 from public.zorvin_feriados h where h.dia = v_local::date);
    end if;
    continue when not v_aberto;
    -- A LINHA CAÍDA (070): uma pergunta por telefone, guardada nesta chamada.
    v_estado := v_linhas ->> r.advogado_id::text;
    if v_estado is null then
      v_caida := public.zorvin_linha_caida_desde(r.advogado_id);
      v_estado := case when v_caida is null then 'viva'
                       when v_caida > now() - interval '1 hour' then 'caida'
                       else 'sondar' end;
      v_linhas := v_linhas || jsonb_build_object(r.advogado_id::text, v_estado);
    end if;
    continue when v_estado = 'caida';
    -- A SONDA: uma conversa só, e nenhuma enquanto outra da linha está a caminho.
    continue when v_estado = 'sondar'
                  and (exists (select 1 from public.zorvin_quazar_faxina x
                                where x.advogado_id = r.advogado_id and x.resposta in ('pensando', 'na_fila'))
                       or exists (select 1 from jsonb_array_elements(v_out) e
                                   where e ->> 'advogado_id' = r.advogado_id::text));
    select count(*) into v_ja from public.zorvin_quazar_faxina x
     where x.advogado_id = r.advogado_id
       and (x.resposta = 'pensando' or x.respondida_em > now() - interval '1 hour');
    v_ja := v_ja + (select count(*) from jsonb_array_elements(v_out) e
                     where e ->> 'advogado_id' = r.advogado_id::text);
    continue when v_ja >= greatest(p_por_hora, 0);
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'id', r.id, 'conversa_id', r.conversa_id, 'advogado_id', r.advogado_id,
      'cliente_ate_id', r.cliente_ate_id, 'cliente_ate', r.cliente_ate,
      'esperando_desde', r.esperando_desde,
      'dias', floor(extract(epoch from now() - r.esperando_desde) / 86400)::int,
      'nome', coalesce(r.nome_para_saudar, ''), 'departamento', r.departamento,
      'pede_atencao', public.zorvin_pede_atencao(r.contato_id)));
  end loop;
  return v_out;
end
$function$
;

-- zorvin_quem_sai_devolve()
CREATE OR REPLACE FUNCTION public.zorvin_quem_sai_devolve()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
    begin
      if new.ativo is false and old.ativo is not false then
        begin
          perform public.zorvin_devolver_o_que_era_de(new.id);
        exception when others then
          raise warning 'Zorvin: % foi desligado, e as conversas e tarefas dele NÃO voltaram para "Sem responsável" (%: %)',
            new.id, sqlstate, sqlerrm;
        end;
      elsif old.ativo is false and new.ativo is not false then
        begin
          perform public.zorvin_devolver_a_quem_voltou(new.id);
        exception when others then
          raise warning 'Zorvin: % foi religado, e o que era dele NÃO voltou (%: %)',
            new.id, sqlstate, sqlerrm;
        end;
      end if;
      return null;
    end
    $function$
;

-- zorvin_recontar_espera(p_conversa uuid)
CREATE OR REPLACE FUNCTION public.zorvin_recontar_espera(p_conversa uuid DEFAULT NULL::uuid)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
declare n integer;
begin
  with certo as (
    select c.id,
           -- A ARQUIVADA NÃO ESPERA (057).
           case when c.arquivada then null else coalesce(
             (select min(m.criado_em)
                from public.mensagens m
               where m.conversa_id = c.id
                 and m.origem = 'contato'
                 and m.criado_em > coalesce(nossa.quando, '-infinity'::timestamptz)
                 and (nossa.quando is null
                      or m.criado_em > nossa.quando
                                       + public.zorvin_carencia_da_espera())),
             (select min(m.criado_em)
                from public.mensagens m
               where m.conversa_id = c.id
                 and m.origem = 'contato'
                 and m.criado_em > coalesce(nossa.quando, '-infinity'::timestamptz))
           ) end as quando
      from public.conversas c
      cross join lateral (
        select greatest(
                 (select max(m2.criado_em) from public.mensagens m2
                   where m2.conversa_id = c.id and m2.origem = 'advogado' and not m2.automatica),
                 c.tratada_em) as quando
      ) nossa
     where p_conversa is null or c.id = p_conversa
  )
  update public.conversas c
     set esperando_desde = certo.quando
    from certo
   where c.id = certo.id
     and c.esperando_desde is distinct from certo.quando;
  get diagnostics n = row_count;
  return n;
end
$function$
;

-- zorvin_recontar_situacao(p_conversa uuid)
CREATE OR REPLACE FUNCTION public.zorvin_recontar_situacao(p_conversa uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_prot    text;
  v_id      uuid;
  v_aberto  timestamptz;
  v_fim     timestamptz;
  v_resp    timestamptz;
  v_t       timestamptz;
  v_sit     text;
  z         record;
  v_arq     boolean;
begin
  select c.arquivada into v_arq from public.conversas c where c.id = p_conversa for update;
  if not found then return null; end if;
  v_arq := coalesce(v_arq, false);

  -- O ATENDIMENTO DE AGORA É O MAIS RECENTE da conversa, e não o que a
  -- conversa diz ter: é justamente quando os dois discordam que esta
  -- função é chamada.
  select a.id, a.protocolo, a.aberto_em, a.finalizado_em, a.primeira_resposta_em
    into v_id, v_prot, v_aberto, v_fim, v_resp
    from public.zorvin_atendimentos a
   where a.conversa_id = p_conversa
   order by a.aberto_em desc, a.protocolo desc
   limit 1;

  if v_id is null then
    for z in select * from public.zorvin_atendimento_ciclos(p_conversa) loop
      select o_id, o_protocolo into v_id, v_prot
        from public.zorvin_atendimento_abre(p_conversa, z.aberto_em, z.origem, null, z.primeira_resposta_em);
      update public.zorvin_atendimentos
         set finalizado_em = z.finalizado_em, finalizado_por = z.finalizado_por
       where id = v_id;
      if z.cliques is not null then
        update public.zorvin_tratamentos set atendimento_id = v_id
         where conversa_id = p_conversa and desfeito_em is null and quando = any (z.cliques);
      end if;
      v_fim := z.finalizado_em;
    end loop;
    if v_id is null then
      -- SEM MENSAGEM NEM CLIQUE: não há atendimento a montar, e um
      -- protocolo que aponta para o nada sai.
      update public.conversas set protocolo = null
       where id = p_conversa and protocolo is not null;
      -- A ARQUIVADA SEM ATENDIMENTO NENHUM fica finalizada, e fora da fila (057).
      if v_arq then
        update public.conversas set situacao = 'finalizado', esperando_desde = null
         where id = p_conversa
           and (situacao is distinct from 'finalizado' or esperando_desde is not null);
      end if;
      return (select c.situacao from public.conversas c where c.id = p_conversa);
    end if;
  elsif v_fim is not null then
    select min(m.criado_em) into v_t
      from public.mensagens m
     where m.conversa_id = p_conversa and m.origem = 'contato' and m.criado_em > v_fim;
    -- A ARQUIVADA NÃO ABRE PROTOCOLO pelo que o cliente escreveu (057).
    if v_t is not null and not v_arq then
      select o_id, o_protocolo into v_id, v_prot
        from public.zorvin_atendimento_abre(p_conversa, v_t, 'cliente', null,
               (select min(m.criado_em) from public.mensagens m
                 where m.conversa_id = p_conversa and m.origem = 'advogado' and not m.automatica and m.criado_em >= v_t));
      v_fim := null;
    end if;
  elsif v_resp is null then
    update public.zorvin_atendimentos
       set primeira_resposta_em = (select min(m.criado_em) from public.mensagens m
                                    where m.conversa_id = p_conversa and m.origem = 'advogado' and not m.automatica
                                      and m.criado_em >= v_aberto)
     where id = v_id;
  end if;

  -- A ARQUIVADA QUE FICOU COM O ATENDIMENTO ABERTO é finalizada agora, sem
  -- ninguém: o banco não sabe quando ela foi arquivada (057).
  if v_arq and v_fim is null then
    v_fim := now();
    update public.zorvin_atendimentos
       set finalizado_em = greatest(v_fim, aberto_em), finalizado_por = null
     where id = v_id and finalizado_em is null;
  end if;

  v_sit := case when v_fim is not null then 'finalizado'
                else public.zorvin_aberta_ou_aguardando(p_conversa) end;
  update public.conversas set situacao = v_sit, protocolo = v_prot
   where id = p_conversa
     and (situacao is distinct from v_sit or protocolo is distinct from v_prot);
  -- E A FINALIZADA FICA FORA DA FILA DE ESPERA, pela régua do clique.
  if v_fim is not null then
    update public.conversas
       set tratada_em = greatest(tratada_em, v_fim), esperando_desde = null
     where id = p_conversa and esperando_desde is not null;
  end if;
  return v_sit;
end
$function$
;

-- zorvin_relatorio_atendimentos(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer)
CREATE OR REPLACE FUNCTION public.zorvin_relatorio_atendimentos(p_desde timestamp with time zone DEFAULT NULL::timestamp with time zone, p_ate timestamp with time zone DEFAULT NULL::timestamp with time zone, p_quem uuid DEFAULT NULL::uuid, p_fuso text DEFAULT 'America/Campo_Grande'::text, p_telefone uuid DEFAULT NULL::uuid, p_departamento bigint DEFAULT NULL::bigint, p_limite integer DEFAULT 500)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
declare
  v_ate    timestamptz := coalesce(p_ate, now());
  v_desde  timestamptz := coalesce(p_desde, '-infinity'::timestamptz);
  v_agora  timestamptz := now();
  v_antes  timestamptz;
  v_tmp    timestamptz;
  v_quem   uuid := p_quem;
  v_so_meu boolean := p_quem is not null;
  v_fuso   text := coalesce(p_fuso, 'America/Campo_Grande');
  v_lim    integer := least(greatest(coalesce(p_limite, 500), 1), 2000);
  v_saida  jsonb;
begin
  if to_regclass('public.zorvin_atendimentos') is null then
    return jsonb_build_object('falta', '028');
  end if;

  -- QUEM NÃO ADMINISTRA NÃO ESCOLHE. Aqui, e não no navegador. E sem
  -- sessão (`auth.uid()` nulo) o recorte continua ligado: nulo não é
  -- "todo mundo".
  if to_regprocedure('public.zorvin_admin()') is not null then
    if not public.zorvin_admin() then
      v_quem := auth.uid();
      v_so_meu := true;
    end if;
  end if;

  -- Fuso inválido derrubaria a tela com "time zone not recognized".
  if not exists (select 1 from pg_timezone_names where name = v_fuso) then
    v_fuso := 'America/Campo_Grande';
  end if;

  if v_desde > v_ate then
    v_tmp := v_desde; v_desde := v_ate; v_ate := v_tmp;
  end if;
  -- O PERÍODO ANTERIOR, do mesmo tamanho e encostado neste. Sem começo
  -- escolhido não há anterior — e `-infinity` menos um intervalo estoura.
  v_antes := case when isfinite(v_desde) then v_desde - (v_ate - v_desde) else v_desde end;

  with base as (
    -- OS PROTOCOLOS DOS DOIS PERÍODOS, já recortados por lugar. A conversa
    -- passa pela regra de acesso de `conversas`, no papel de quem chama.
    select a.id, a.protocolo, a.conversa_id, a.aberto_em, a.origem, a.aberto_por,
           a.primeira_resposta_em, a.finalizado_em, a.finalizado_por,
           c.advogado_id, c.contato_id, ad.departamento_id,
           -- A INTERAÇÃO HUMANA COMEÇOU: a resposta, a finalização, ou a
           -- equipe abrindo o protocolo ela mesma.
           (a.primeira_resposta_em is not null or a.finalizado_em is not null
              or a.origem <> 'cliente') as iniciado,
           a.aberto_em >= v_desde as no_periodo
      from public.zorvin_atendimentos a
      join public.conversas c on c.id = a.conversa_id
      left join public.advogados ad on ad.id = c.advogado_id
     where a.aberto_em >= v_antes and a.aberto_em <= v_ate
       -- A ARQUIVADA NÃO CONTA (057): quase sempre é propaganda.
       and not coalesce(c.arquivada, false)
       and (p_telefone is null or c.advogado_id = p_telefone)
       and (p_departamento is null or ad.departamento_id = p_departamento)
  ),
  autoria as (
    -- QUEM MANDOU A PRIMEIRA RESPOSTA, uma ida pelo índice por protocolo.
    select b.*, r.por_id, r.rotulo
      from base b
      left join lateral (
        select nullif(y.x ->> 'enviado_por_id', '')::uuid as por_id,
               nullif(btrim(y.x ->> 'enviado_por'), '') as rotulo
          from (select to_jsonb(m) as x
                  from public.mensagens m
                 where m.conversa_id = b.conversa_id
                   and m.origem = 'advogado'
                   and m.criado_em = b.primeira_resposta_em
                 order by m.id
                 limit 1) y
      ) r on true
  ),
  prazos as materialized (
    -- O PRAZO DE CADA PROTOCOLO QUE O CLIENTE ABRIU, de uma vez (1, acima).
    select * from public.zorvin_prazo_dos_protocolos(
      (select coalesce(array_agg(b.id), '{}'::uuid[]) from base b where b.origem = 'cliente'),
      v_agora)
  ),
  completa as (
    select g.*, p.min_acao, p.min_resposta, p.limite,
           case when g.origem <> 'cliente' or p.id is null then null
                when g.primeira_resposta_em is not null or g.finalizado_em is not null
                then case when p.min_acao < p.limite then 'no_prazo' else 'atrasado' end
                -- A RÉGUA DO AVISO (041): ele toca quando os minutos chegam ao prazo.
                when p.min_acao >= p.limite then 'sem_acao'
                else 'aguardando' end as prazo
      from autoria g
      left join prazos p on p.id = g.id
  ),
  meus as (
    select * from completa
     where not v_so_meu
        or v_quem = por_id or v_quem = finalizado_por or v_quem = aberto_por
  ),
  agora as (
    select * from meus where no_periodo
  )
  select jsonb_build_object(
    'so_meu', v_so_meu,
    'desde', case when isfinite(v_desde) then v_desde end,
    'ate', v_ate,
    'total', jsonb_build_object(
      'atendimentos',   (select count(*) from agora where iniciado),
      'em_atendimento', (select count(*) from agora where iniciado and finalizado_em is null),
      'finalizados',    (select count(*) from agora where finalizado_em is not null),
      'sem_resposta',   case when v_so_meu then null
                             else (select count(*) from agora where not iniciado) end,
      'do_cliente',     case when v_so_meu then null
                             else (select count(*) from agora where origem = 'cliente') end
    ),
    -- O PRAZO É DA EQUIPE (ver o cabeçalho): com uma pessoa, nulo.
    'prazo', case when v_so_meu then null else (
      select jsonb_build_object(
               'no_prazo',   count(*) filter (where prazo = 'no_prazo'),
               'atrasados',  count(*) filter (where prazo = 'atrasado'),
               'sem_acao',   count(*) filter (where prazo = 'sem_acao'),
               'aguardando', count(*) filter (where prazo = 'aguardando'),
               'limite_min', min(limite) filter (where prazo is not null),
               'limite_max', max(limite) filter (where prazo is not null))
        from agora) end,
    'tempos', jsonb_build_object(
      'primeira_resposta', (
        select jsonb_build_object('mediana', percentile_cont(0.5) within group (order by x.s),
                                  'media', avg(x.s), 'quantos', count(*),
                                  'mediana_expediente', percentile_cont(0.5) within group (order by x.se),
                                  'media_expediente', avg(x.se))
          from (select greatest(0, extract(epoch from (g.primeira_resposta_em - g.aberto_em))) as s,
                       g.min_resposta * 60 as se
                  from agora g
                 where g.origem = 'cliente' and g.primeira_resposta_em is not null
                   and (not v_so_meu or g.por_id = v_quem)) x),
      'finalizar', (
        select jsonb_build_object('mediana', percentile_cont(0.5) within group (order by x.s),
                                  'media', avg(x.s), 'quantos', count(*))
          from (select greatest(0, extract(epoch from (g.finalizado_em - g.aberto_em))) as s
                  from agora g
                 where g.finalizado_em is not null
                   and (not v_so_meu or g.finalizado_por = v_quem)) x)
    ),
    'antes', jsonb_build_object(
      'existe', isfinite(v_desde),
      'atendimentos', (select count(*) from meus where not no_periodo and iniciado),
      -- O PRAZO COMPARA BEM: os dois períodos são julgados do mesmo jeito.
      'prazo', case when v_so_meu or not isfinite(v_desde) then null else (
        select jsonb_build_object(
                 'no_prazo',   count(*) filter (where prazo = 'no_prazo'),
                 'atrasados',  count(*) filter (where prazo = 'atrasado'),
                 'sem_acao',   count(*) filter (where prazo = 'sem_acao'),
                 'aguardando', count(*) filter (where prazo = 'aguardando'))
          from meus where not no_periodo) end
    ),
    'por_departamento', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', x.departamento_id,
               'nome', coalesce(dp.nome, '(sem departamento)'),
               'atendimentos', x.atendimentos,
               'em_atendimento', x.em_atendimento,
               'finalizados', x.finalizados,
               'sem_resposta', case when v_so_meu then null else x.sem_resposta end,
               'primeira_mediana_expediente', x.mediana_expediente,
               'prazo', case when v_so_meu then null else jsonb_build_object(
                          'no_prazo', x.no_prazo, 'atrasados', x.atrasados,
                          'sem_acao', x.sem_acao, 'aguardando', x.aguardando,
                          'limite', x.limite) end)
             order by x.atendimentos desc, coalesce(dp.nome, ''))
        from (select g.departamento_id,
                     count(*) filter (where g.iniciado) as atendimentos,
                     count(*) filter (where g.iniciado and g.finalizado_em is null) as em_atendimento,
                     count(*) filter (where g.finalizado_em is not null) as finalizados,
                     count(*) filter (where not g.iniciado) as sem_resposta,
                     count(*) filter (where g.prazo = 'no_prazo') as no_prazo,
                     count(*) filter (where g.prazo = 'atrasado') as atrasados,
                     count(*) filter (where g.prazo = 'sem_acao') as sem_acao,
                     count(*) filter (where g.prazo = 'aguardando') as aguardando,
                     max(g.limite) as limite,
                     percentile_cont(0.5) within group (order by g.min_resposta * 60)
                       filter (where g.origem = 'cliente' and g.primeira_resposta_em is not null
                                 and (not v_so_meu or g.por_id = v_quem)) as mediana_expediente
                from agora g
               group by g.departamento_id) x
        left join public.departamentos dp on dp.id = x.departamento_id), '[]'::jsonb),
    -- TODO MUNDO, mesmo quando o resto está recortado numa pessoa: é para
    -- comparar, como o "por atendente" do Painel. Duas contas por pessoa,
    -- cada uma do seu gesto: as primeiras respostas (nos protocolos que o
    -- cliente abriu) e as finalizações.
    'por_pessoa', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', z.id, 'tipo', z.tipo,
               'nome', coalesce(e.nome, z.rotulo, '(sem nome)'),
               'primeiras', z.primeiras, 'primeira_mediana', z.primeira_mediana,
               'primeira_mediana_expediente', z.primeira_mediana_expediente,
               'finalizou', z.finalizou, 'finalizar_mediana', z.finalizar_mediana)
             order by (z.primeiras + z.finalizou) desc, coalesce(e.nome, z.rotulo, ''))
        from (select w.chave, w.id, w.tipo, max(w.rotulo) as rotulo,
                     count(*) filter (where w.papel = 'primeira') as primeiras,
                     percentile_cont(0.5) within group (order by w.s)
                       filter (where w.papel = 'primeira') as primeira_mediana,
                     percentile_cont(0.5) within group (order by w.se)
                       filter (where w.papel = 'primeira') as primeira_mediana_expediente,
                     count(*) filter (where w.papel = 'finalizou') as finalizou,
                     percentile_cont(0.5) within group (order by w.s)
                       filter (where w.papel = 'finalizou') as finalizar_mediana
                from (select case when g.por_id is not null then g.por_id::text
                                  when g.rotulo = 'WhatsApp' then 'celular'
                                  when g.rotulo is not null then 'rotulo:' || lower(g.rotulo)
                                  else 'desconhecido' end as chave,
                             g.por_id as id,
                             case when g.por_id is not null then 'pessoa'
                                  when g.rotulo = 'WhatsApp' then 'celular'
                                  when g.rotulo is not null then 'rotulo'
                                  else 'desconhecido' end as tipo,
                             case when g.por_id is not null then null
                                  when g.rotulo = 'WhatsApp' then 'Pelo celular'
                                  else g.rotulo end as rotulo,
                             'primeira' as papel,
                             greatest(0, extract(epoch from (g.primeira_resposta_em - g.aberto_em))) as s,
                             g.min_resposta * 60 as se
                        from completa g
                       where g.no_periodo and g.origem = 'cliente' and g.primeira_resposta_em is not null
                      union all
                      select coalesce(g.finalizado_por::text, 'desconhecido'), g.finalizado_por,
                             case when g.finalizado_por is not null then 'pessoa' else 'desconhecido' end,
                             null, 'finalizou',
                             greatest(0, extract(epoch from (g.finalizado_em - g.aberto_em))),
                             null
                        from completa g
                       where g.no_periodo and g.finalizado_em is not null) w
               group by w.chave, w.id, w.tipo) z
        -- OS NOMES DE HOJE, pela vista `equipe` — a das bolhas. `usuarios`
        -- direto não serve: a regra dela mostra a quem não administra só a
        -- própria linha, e o "por pessoa" viraria "(sem nome)".
        left join public.equipe e on e.id = z.id), '[]'::jsonb),
    'por_dia', coalesce((
      select jsonb_agg(jsonb_build_object(
               'quando', x.dia, 'atendimentos', x.a, 'sem_resposta', x.s,
               'finalizados', x.f,
               'no_prazo', case when v_so_meu then null else x.np end,
               'prazo_julgados', case when v_so_meu then null else x.pj end)
             order by x.dia)
        from (select (g.aberto_em at time zone v_fuso)::date as dia,
                     count(*) filter (where g.iniciado) as a,
                     count(*) filter (where not g.iniciado) as s,
                     count(*) filter (where g.finalizado_em is not null) as f,
                     count(*) filter (where g.prazo = 'no_prazo') as np,
                     count(*) filter (where g.prazo in ('no_prazo', 'atrasado', 'sem_acao')) as pj
                from agora g group by 1) x), '[]'::jsonb),
    'total_registros', (select count(*) from agora),
    'registros', coalesce((
      select jsonb_agg(y.r order by y.aberto_em desc, y.protocolo desc)
        from (select g.aberto_em, g.protocolo, jsonb_build_object(
                       'protocolo', g.protocolo,
                       'conversa_id', g.conversa_id,
                       'advogado_id', g.advogado_id,
                       'contato', jsonb_build_object(
                          'nome', ct.nome, 'numero', ct.numero,
                          'nome_zorvin', to_jsonb(ct) ->> 'nome_zorvin',
                          'vantoro_nome', to_jsonb(ct) ->> 'vantoro_nome'),
                       'origem', g.origem,
                       'aberto_em', g.aberto_em,
                       'aberto_por', g.aberto_por,
                       'aberto_por_nome', ea.nome,
                       'primeira_resposta_em', g.primeira_resposta_em,
                       'respondeu_por', g.por_id,
                       'respondeu_nome', case when g.primeira_resposta_em is null then null
                                              when g.por_id is not null then coalesce(er.nome, '(sem nome)')
                                              when g.rotulo = 'WhatsApp' then 'Pelo celular'
                                              else g.rotulo end,
                       'pelo_celular', coalesce(g.por_id is null and g.rotulo = 'WhatsApp', false),
                       'finalizado_em', g.finalizado_em,
                       'finalizado_por', g.finalizado_por,
                       'finalizado_nome', ef.nome,
                       'estado', case when g.finalizado_em is not null then 'finalizado'
                                      when g.iniciado then 'em_atendimento'
                                      else 'sem_resposta' end,
                       'prazo', g.prazo,
                       'minutos_ate_acao', g.min_acao,
                       'limite', g.limite) as r
                from agora g
                left join public.contatos ct on ct.id = g.contato_id
                left join public.equipe ea on ea.id = g.aberto_por
                left join public.equipe er on er.id = g.por_id
                left join public.equipe ef on ef.id = g.finalizado_por
               order by g.aberto_em desc, g.protocolo desc
               limit v_lim) y), '[]'::jsonb)
  ) into v_saida;

  return v_saida;
end
$function$
;

-- zorvin_relatorio_funil(p_desde timestamp with time zone, p_ate timestamp with time zone, p_departamento bigint, p_telefone uuid)
CREATE OR REPLACE FUNCTION public.zorvin_relatorio_funil(p_desde timestamp with time zone DEFAULT NULL::timestamp with time zone, p_ate timestamp with time zone DEFAULT NULL::timestamp with time zone, p_departamento bigint DEFAULT NULL::bigint, p_telefone uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
declare
  v_desde timestamptz := coalesce(p_desde, now() - interval '30 days');
  v_ate   timestamptz := coalesce(p_ate, now());
  v_dep_do_telefone bigint;
  v_tel_tem_funil   boolean := false;
  v_saida jsonb;
begin
  if p_telefone is not null then
    select a.departamento_id into v_dep_do_telefone from public.advogados a where a.id = p_telefone;
    v_tel_tem_funil := exists (select 1 from public.zorvin_funis f
                                where f.advogado_id = p_telefone and f.ativo);
  end if;

  with
  com_funil as (
    select f.advogado_id from public.zorvin_funis f
     where f.ativo and f.advogado_id is not null
  ),
  funis as (
    select d.id as departamento_id, d.nome, d.ordem, null::uuid as telefone_id,
           null::text as telefone, 0 as tipo
      from public.departamentos d
     where exists (select 1 from public.zorvin_etapas e
                    where e.departamento_id = d.id and e.advogado_id is null)
       and (p_departamento is null or d.id = p_departamento)
       and (p_telefone is null or (not v_tel_tem_funil and d.id = v_dep_do_telefone))
       and exists (select 1 from public.conversas c
                     join public.advogados a on a.id = c.advogado_id
                    where a.departamento_id = d.id
                      and a.id not in (select advogado_id from com_funil))
    union all
    select f.departamento_id, d.nome, d.ordem, f.advogado_id, a.nome, 1
      from public.zorvin_funis f
      join public.departamentos d on d.id = f.departamento_id
      join public.advogados a on a.id = f.advogado_id
     where f.ativo and f.advogado_id is not null
       and exists (select 1 from public.zorvin_etapas e where e.advogado_id = f.advogado_id)
       and (p_departamento is null or f.departamento_id = p_departamento)
       and (p_telefone is null or f.advogado_id = p_telefone)
       and exists (select 1 from public.conversas c where c.advogado_id = f.advogado_id)
  ),
  cartoes as (
    select k.etapa_id, k.departamento_id, k.advogado_id, k.movido_em
      from public.zorvin_cartoes k
      join funis f on f.departamento_id = k.departamento_id
                  and f.telefone_id is not distinct from k.advogado_id
     where (p_telefone is null or exists (
             select 1 from public.conversas c
              where c.contato_id = k.contato_id and c.advogado_id = p_telefone))
       -- O CLIENTE SÓ COM CONVERSA ARQUIVADA NESTE FUNIL NÃO CONTA (057):
       -- quase sempre é propaganda.
       and exists (select 1 from public.conversas c
                     join public.advogados a on a.id = c.advogado_id
                    where c.contato_id = k.contato_id and not c.arquivada
                      and a.departamento_id = k.departamento_id
                      and case when k.advogado_id is null
                               then a.id not in (select advogado_id from com_funil)
                               else c.advogado_id = k.advogado_id end)
  ),
  movs as (
    select m.*
      from public.zorvin_movimentos m
      join funis f on f.departamento_id = m.departamento_id
                  and f.telefone_id is not distinct from m.advogado_id
     where m.quando >= v_desde and m.quando < v_ate
       and (p_telefone is null or exists (
             select 1 from public.conversas c
              where c.contato_id = m.contato_id and c.advogado_id = p_telefone))
       -- O CLIENTE SÓ COM CONVERSA ARQUIVADA NESTE FUNIL NÃO CONTA (057):
       -- quase sempre é propaganda.
       and exists (select 1 from public.conversas c
                     join public.advogados a on a.id = c.advogado_id
                    where c.contato_id = m.contato_id and not c.arquivada
                      and a.departamento_id = m.departamento_id
                      and case when m.advogado_id is null
                               then a.id not in (select advogado_id from com_funil)
                               else c.advogado_id = m.advogado_id end)
  ),
  passagens as (
    select s.de_etapa as etapa_id,
           extract(epoch from s.quando - (
             select max(c.quando) from public.zorvin_movimentos c
              where c.contato_id = s.contato_id
                and c.departamento_id = s.departamento_id
                and c.para_etapa = s.de_etapa
                and c.quando <= s.quando)) as segundos
      from movs s
     where s.de_etapa is not null
  ),
  por_etapa as (
    select e.id, e.departamento_id, e.advogado_id, e.nome, e.cor, e.ordem, e.ativo,
           (select count(*) from cartoes k where k.etapa_id = e.id)                         as agora,
           (select percentile_cont(0.5) within group (order by extract(epoch from now() - k.movido_em))
              from cartoes k where k.etapa_id = e.id)                                       as agora_mediana_s,
           (select min(k.movido_em) from cartoes k where k.etapa_id = e.id)                 as mais_antigo,
           (select count(*) from movs m where m.para_etapa = e.id)                          as entraram,
           (select count(*) from movs m where m.de_etapa = e.id)                            as sairam,
           (select percentile_cont(0.5) within group (order by p.segundos)
              from passagens p where p.etapa_id = e.id and p.segundos is not null)          as tempo_mediana_s,
           (select avg(p.segundos)
              from passagens p where p.etapa_id = e.id and p.segundos is not null)          as tempo_media_s,
           (select count(*) from passagens p where p.etapa_id = e.id and p.segundos is not null) as tempo_quantos
      from public.zorvin_etapas e
      join funis f on f.departamento_id = e.departamento_id
                  and f.telefone_id is not distinct from e.advogado_id
  )
  select jsonb_build_object(
    'desde', v_desde,
    'ate', v_ate,
    'agora', now(),
    'departamentos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', f.departamento_id,
               'nome', f.nome,
               'telefone_id', f.telefone_id,
               'telefone', f.telefone,
               'agora', (select count(*) from cartoes k
                          where k.departamento_id = f.departamento_id
                            and k.advogado_id is not distinct from f.telefone_id),
               'entraram_no_funil', (select count(*) from movs m
                                      where m.departamento_id = f.departamento_id
                                        and m.advogado_id is not distinct from f.telefone_id
                                        and m.de_etapa is null),
               'sairam_do_funil', (select count(*) from movs m
                                    where m.departamento_id = f.departamento_id
                                      and m.advogado_id is not distinct from f.telefone_id
                                      and m.para_etapa is null),
               'movimentos', (select count(*) from movs m
                               where m.departamento_id = f.departamento_id
                                 and m.advogado_id is not distinct from f.telefone_id),
               'etapas', coalesce((
                 select jsonb_agg(jsonb_build_object(
                          'id', p.id, 'nome', p.nome, 'cor', p.cor, 'ordem', p.ordem,
                          'ativo', p.ativo, 'agora', p.agora,
                          'agora_mediana_s', round(p.agora_mediana_s::numeric),
                          'mais_antigo', p.mais_antigo,
                          'entraram', p.entraram, 'sairam', p.sairam,
                          'tempo_mediana_s', round(p.tempo_mediana_s::numeric),
                          'tempo_media_s', round(p.tempo_media_s::numeric),
                          'tempo_quantos', p.tempo_quantos)
                        order by p.ordem, p.nome)
                   from por_etapa p
                  where p.departamento_id = f.departamento_id
                    and p.advogado_id is not distinct from f.telefone_id
                    and (p.ativo or p.agora > 0 or p.entraram > 0 or p.sairam > 0)), '[]'::jsonb))
             order by f.ordem, f.nome, f.tipo, f.telefone)
        from funis f), '[]'::jsonb)
  ) into v_saida;

  return v_saida;
end
$function$
;

-- zorvin_relatorio_responsaveis(p_telefone uuid, p_departamento bigint, p_fuso text)
CREATE OR REPLACE FUNCTION public.zorvin_relatorio_responsaveis(p_telefone uuid DEFAULT NULL::uuid, p_departamento bigint DEFAULT NULL::bigint, p_fuso text DEFAULT 'America/Campo_Grande'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
AS $function$
declare
  v_eu    uuid := auth.uid();
  v_admin boolean := true;
  v_fuso  text := coalesce(p_fuso, 'America/Campo_Grande');
  v_hoje  date;
  -- A RÉGUA DAS ATRASADAS: a mesma da tela "Esperando resposta" (02/11).
  v_dias  constant integer := 2;
  v_saida jsonb;
begin
  -- SEM O SCRIPT 008 não há o que contar. Diz qual falta, em vez de devolver
  -- uma lista vazia — que a tela leria como "ninguém tem conversa".
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'conversas'
                    and column_name = 'responsavel_id') then
    return jsonb_build_object('falta', '008');
  end if;

  if to_regprocedure('public.zorvin_admin()') is not null then
    v_admin := public.zorvin_admin();
  end if;

  if not exists (select 1 from pg_timezone_names where name = v_fuso) then
    v_fuso := 'America/Campo_Grande';
  end if;
  v_hoje := (now() at time zone v_fuso)::date;

  with base as (
    -- As colunas que vieram de scripts posteriores entram por `to_jsonb`, e
    -- não pelo nome: num banco sem o 004 a função continua de pé, com a
    -- espera zerada, em vez de morrer com "column does not exist".
    select (to_jsonb(c) ->> 'responsavel_id')::uuid                 as resp,
           (to_jsonb(c) ->> 'esperando_desde')::timestamptz         as espera,
           coalesce((to_jsonb(c) ->> 'nao_lidas')::int, 0)          as nao_lidas
      from public.conversas c
      left join public.advogados a on a.id = c.advogado_id
     -- ARQUIVADA E TELEFONE DESATIVADO ficam fora: não são trabalho de ninguém
     -- agora, e contá-los faria a carteira parecer maior do que a fila real.
     where coalesce((to_jsonb(c) ->> 'arquivada')::boolean, false) = false
       -- `ativo` PELO NOME, e NUNCA `to_jsonb(a)`: `to_jsonb` de uma linha lê
       -- TODAS as colunas dela, e em `advogados` quem entrou não pode ler a
       -- chave da Uazapi. O pedido inteiro morria com "permission denied for
       -- table advogados" — o que o 011 fez em produção (ver o 012).
       -- Só o `false` explícito desativa (a régua da ponte).
       and a.ativo is distinct from false
       and (p_telefone is null or c.advogado_id = p_telefone)
       and (p_departamento is null or a.departamento_id = p_departamento)
  ),
  por_dono as (
    select resp,
           count(*)                                                   as conversas,
           count(*) filter (where espera is not null)                 as esperando,
           -- DIAS DE CALENDÁRIO, no fuso do escritório: a mesma conta da
           -- tela "Esperando resposta" e do rótulo "esperando há N dias" da
           -- lista. Quem escreveu anteontem às 23h entra hoje.
           count(*) filter (where espera is not null
                              and v_hoje - (espera at time zone v_fuso)::date >= v_dias) as atrasadas,
           min(espera)                                                as mais_antiga,
           sum(nao_lidas)                                             as nao_lidas
      from base
     group by resp
  ),
  visiveis as (
    -- QUEM NÃO ADMINISTRA vê a própria carteira e a fila sem dono.
    select * from por_dono
     where v_admin or resp is null or resp = v_eu
  )
  select jsonb_build_object(
    'so_meu', not v_admin,
    'agora', now(),
    -- A RÉGUA QUE ESTA RESPOSTA USOU: é dela que sai o rótulo "Há +2 dias".
    'dias_atrasada', v_dias,
    'linhas', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', v.resp,
               'nome', e.nome,
               'conversas', v.conversas,
               'esperando', v.esperando,
               'atrasadas', v.atrasadas,
               'mais_antiga', v.mais_antiga,
               'nao_lidas', v.nao_lidas)
             -- Quem tem cliente esperando há mais tempo vem primeiro: é a
             -- pergunta que esta tela existe para responder.
             order by v.atrasadas desc, v.esperando desc, v.conversas desc, e.nome)
        from visiveis v
        left join public.equipe e on e.id = v.resp
       where v.resp is not null), '[]'::jsonb),
    'sem_responsavel', (
      select jsonb_build_object(
               'conversas', v.conversas, 'esperando', v.esperando,
               'atrasadas', v.atrasadas, 'mais_antiga', v.mais_antiga,
               'nao_lidas', v.nao_lidas)
        from visiveis v where v.resp is null),
    'total', (
      select jsonb_build_object(
               'conversas', coalesce(sum(conversas), 0),
               'esperando', coalesce(sum(esperando), 0),
               'atrasadas', coalesce(sum(atrasadas), 0))
        from visiveis)
  ) into v_saida;

  return v_saida;
end
$function$
;

-- zorvin_relatorio_sugestoes(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint)
CREATE OR REPLACE FUNCTION public.zorvin_relatorio_sugestoes(p_desde timestamp with time zone DEFAULT NULL::timestamp with time zone, p_ate timestamp with time zone DEFAULT NULL::timestamp with time zone, p_quem uuid DEFAULT NULL::uuid, p_fuso text DEFAULT 'America/Sao_Paulo'::text, p_telefone uuid DEFAULT NULL::uuid, p_departamento bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
declare
  v_ate   timestamptz := coalesce(p_ate, now());
  v_desde timestamptz := coalesce(p_desde, now() - interval '30 days');
  v_antes timestamptz;
  v_quem  uuid := p_quem;
  v_so_meu boolean := false;
  v_fuso  text := coalesce(p_fuso, 'America/Sao_Paulo');
  v_saida jsonb;
begin
  if not public.zorvin_admin() then v_quem := auth.uid(); v_so_meu := true; end if;
  if not exists (select 1 from pg_timezone_names where name = v_fuso) then v_fuso := 'America/Sao_Paulo'; end if;
  v_antes := v_desde - (v_ate - v_desde);

  with msgs as (
    select m.enviado_por_id as quem, m.criado_em as quando, m.sugestao_quazar as marca
      from public.mensagens m
      join public.conversas c on c.id = m.conversa_id
      left join public.advogados a on a.id = c.advogado_id
     where m.criado_em >= v_antes and m.criado_em <= v_ate
       and m.origem = 'advogado' and m.tipo = 'texto'
       and m.enviado_por_id is not null and not coalesce(m.automatica, false)
       and not coalesce(c.arquivada, false)
       and (p_telefone is null or c.advogado_id = p_telefone)
       and (p_departamento is null or a.departamento_id = p_departamento)
       and (v_quem is null or m.enviado_por_id = v_quem)
  ),
  peds as (
    select s.quem, s.quando, s.tipo
      from public.zorvin_sugestoes s
      join public.conversas c on c.id = s.conversa_id
      left join public.advogados a on a.id = c.advogado_id
     where s.quando >= v_antes and s.quando <= v_ate
       and not coalesce(c.arquivada, false)
       and (p_telefone is null or c.advogado_id = p_telefone)
       and (p_departamento is null or a.departamento_id = p_departamento)
       and (v_quem is null or s.quem = v_quem)
  ),
  agora_m as (select * from msgs where quando >= v_desde),
  agora_p as (select * from peds where quando >= v_desde),
  pessoas as (
    select quem from agora_m where marca is not null
    union select quem from agora_p where quem is not null
  )
  select jsonb_build_object(
    'so_meu', v_so_meu,
    'total', jsonb_build_object(
      'pedidas',    (select count(*) from agora_p where tipo = 'sugerir'),
      'ajustes',    (select count(*) from agora_p where tipo = 'ajustar'),
      'melhorias',  (select count(*) from agora_p where tipo = 'melhorar'),
      'usadas',     (select count(*) from agora_m where marca in ('igual', 'editada')),
      'iguais',     (select count(*) from agora_m where marca = 'igual'),
      'editadas',   (select count(*) from agora_m where marca = 'editada'),
      'melhoradas', (select count(*) from agora_m where marca = 'melhorada'),
      'escritas',   (select count(*) from agora_m)),
    'antes', case when p_desde is null then null else jsonb_build_object(
      'pedidas',    (select count(*) from peds where quando < v_desde and tipo = 'sugerir'),
      'usadas',     (select count(*) from msgs where quando < v_desde and marca in ('igual', 'editada')),
      'melhoradas', (select count(*) from msgs where quando < v_desde and marca = 'melhorada')) end,
    'por_pessoa', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.quem, 'nome', coalesce(u.nome, '(sem nome)'),
               'pedidas',    (select count(*) from agora_p x where x.quem = p.quem and x.tipo = 'sugerir'),
               'ajustes',    (select count(*) from agora_p x where x.quem = p.quem and x.tipo = 'ajustar'),
               'melhorias',  (select count(*) from agora_p x where x.quem = p.quem and x.tipo = 'melhorar'),
               'usadas',     (select count(*) from agora_m x where x.quem = p.quem and x.marca in ('igual', 'editada')),
               'iguais',     (select count(*) from agora_m x where x.quem = p.quem and x.marca = 'igual'),
               'editadas',   (select count(*) from agora_m x where x.quem = p.quem and x.marca = 'editada'),
               'melhoradas', (select count(*) from agora_m x where x.quem = p.quem and x.marca = 'melhorada'),
               'escritas',   (select count(*) from agora_m x where x.quem = p.quem))
             order by (select count(*) from agora_m x where x.quem = p.quem and x.marca is not null) desc,
                      coalesce(u.nome, ''))
        from pessoas p left join public.usuarios u on u.id = p.quem), '[]'::jsonb),
    'por_dia', coalesce((
      select jsonb_agg(jsonb_build_object('dia', d.dia, 'pedidas', d.pedidas, 'iguais', d.iguais,
                                          'editadas', d.editadas, 'melhoradas', d.melhoradas) order by d.dia)
        from (select dia, sum(pedidas)::int as pedidas, sum(iguais)::int as iguais, sum(editadas)::int as editadas,
                     sum(melhoradas)::int as melhoradas
                from (select (quando at time zone v_fuso)::date as dia, 0 as pedidas,
                             (marca = 'igual')::int as iguais, (marca = 'editada')::int as editadas,
                             (marca = 'melhorada')::int as melhoradas
                        from agora_m where marca is not null
                      union all
                      select (quando at time zone v_fuso)::date, 1, 0, 0, 0 from agora_p where tipo = 'sugerir') z
               group by dia) d), '[]'::jsonb)
  ) into v_saida;
  return v_saida;
end
$function$
;

-- zorvin_relatorio_tratados(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer)
CREATE OR REPLACE FUNCTION public.zorvin_relatorio_tratados(p_desde timestamp with time zone DEFAULT NULL::timestamp with time zone, p_ate timestamp with time zone DEFAULT NULL::timestamp with time zone, p_quem uuid DEFAULT NULL::uuid, p_fuso text DEFAULT 'America/Campo_Grande'::text, p_telefone uuid DEFAULT NULL::uuid, p_departamento bigint DEFAULT NULL::bigint, p_limite integer DEFAULT 500)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
AS $function$
declare
  v_ate   timestamptz := coalesce(p_ate, now());
  v_desde timestamptz := coalesce(p_desde, '-infinity'::timestamptz);
  v_quem  uuid := p_quem;
  v_fuso  text := coalesce(p_fuso, 'America/Campo_Grande');
  v_lim   integer := least(greatest(coalesce(p_limite, 500), 1), 2000);
  v_saida jsonb;
begin
  if to_regprocedure('public.zorvin_admin()') is not null then
    if not public.zorvin_admin() then v_quem := auth.uid(); end if;
  end if;

  if not exists (select 1 from pg_timezone_names where name = v_fuso) then
    v_fuso := 'America/Campo_Grande';
  end if;

  with base as (
    select t.id, t.conversa_id, t.assunto_id, t.quem, t.quando,
           t.esperava_desde, t.desfeito_em,
           to_jsonb(t) ->> 'observacao' as observacao,
           c.advogado_id, c.contato_id
      from public.zorvin_tratamentos t
      join public.conversas c on c.id = t.conversa_id
      left join public.advogados a on a.id = c.advogado_id
     where t.quando >= v_desde and t.quando <= v_ate
       -- A ARQUIVADA NÃO CONTA (057).
       and not coalesce(c.arquivada, false)
       and (p_telefone is null or c.advogado_id = p_telefone)
       and (p_departamento is null or a.departamento_id = p_departamento)
  ),
  eventos as (
    select conversa_id, quem, quando, advogado_id, contato_id,
           bool_or(desfeito_em is not null)                         as desfeito,
           max(desfeito_em)                                         as desfeito_em,
           min(esperava_desde)                                      as esperava_desde,
           array_agg(distinct assunto_id)                           as assuntos,
           string_agg(observacao, ' · ') filter (where observacao is not null) as observacao
      from base
     group by conversa_id, quem, quando, advogado_id, contato_id
  ),
  meus as (
    select * from eventos where v_quem is null or quem = v_quem
  ),
  valendo as (
    select * from meus where not desfeito
  ),
  nomes as (
    select id, nome from public.equipe
  )
  select jsonb_build_object(
    'so_meu', v_quem is not null,
    'total', jsonb_build_object(
      'tratamentos', (select count(*) from valendo),
      'conversas',   (select count(distinct conversa_id) from valendo),
      'marcacoes',   (select count(*) from base b
                       where b.desfeito_em is null and (v_quem is null or b.quem = v_quem)),
      'desfeitos',   (select count(*) from meus where desfeito),
      'espera_mediana_dias', (select percentile_cont(0.5) within group (
                                 order by extract(epoch from (quando - esperava_desde)) / 86400.0)
                                from valendo where esperava_desde is not null),
      'com_espera', (select count(*) from valendo where esperava_desde is not null)
    ),
    'por_assunto', coalesce((
      select jsonb_agg(jsonb_build_object('id', x.assunto_id, 'nome', x.nome,
                                          'ativo', x.ativo, 'vezes', x.vezes)
                       order by x.vezes desc, x.nome)
        from (select b.assunto_id, s.nome, s.ativo, count(*) as vezes
                from base b
                join public.zorvin_assuntos s on s.id = b.assunto_id
               where b.desfeito_em is null and (v_quem is null or b.quem = v_quem)
               group by b.assunto_id, s.nome, s.ativo) x), '[]'::jsonb),
    'por_pessoa', coalesce((
      select jsonb_agg(jsonb_build_object('id', x.quem, 'nome', x.nome, 'tratamentos', x.n)
                       order by x.n desc, x.nome)
        from (select e.quem, coalesce(n.nome, '(sem nome)') as nome, count(*) as n
                from eventos e left join nomes n on n.id = e.quem
               where not e.desfeito
               group by e.quem, n.nome) x), '[]'::jsonb),
    'por_dia', coalesce((
      select jsonb_agg(jsonb_build_object('quando', x.dia, 'tratamentos', x.n) order by x.dia)
        from (select (quando at time zone v_fuso)::date as dia, count(*) as n
                from valendo group by 1) x), '[]'::jsonb),
    'total_registros', (select count(*) from meus),
    'registros', coalesce((
      select jsonb_agg(r order by r ->> 'quando' desc)
        from (select jsonb_build_object(
                       'quando', e.quando,
                       'quem', e.quem,
                       'quem_nome', n.nome,
                       'conversa_id', e.conversa_id,
                       'advogado_id', e.advogado_id,
                       'contato', jsonb_build_object(
                          'nome', ct.nome, 'numero', ct.numero,
                          'nome_zorvin', to_jsonb(ct) ->> 'nome_zorvin',
                          'vantoro_nome', to_jsonb(ct) ->> 'vantoro_nome'),
                       'assuntos', (select jsonb_agg(s.nome order by s.ordem, s.nome)
                                      from public.zorvin_assuntos s
                                     where s.id = any(e.assuntos)),
                       'observacao', e.observacao,
                       'esperava_desde', e.esperava_desde,
                       'desfeito', e.desfeito,
                       'desfeito_em', e.desfeito_em) as r
                from meus e
                left join nomes n on n.id = e.quem
                left join public.contatos ct on ct.id = e.contato_id
               order by e.quando desc
               limit v_lim) y), '[]'::jsonb)
  ) into v_saida;

  return v_saida;
end
$function$
;

-- zorvin_responder_fora_do_horario(p_conversa uuid, p_id_uazapi text)
CREATE OR REPLACE FUNCTION public.zorvin_responder_fora_do_horario(p_conversa uuid, p_id_uazapi text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    declare
      v_msg      record;
      v_conv     record;
      v_cfg      public.zorvin_fora_do_horario;
      v_horario  jsonb;
      v_ate      timestamptz;
      v_fechou   timestamptz;
      v_nossa    timestamptz;
      v_carencia interval := interval '30 minutes';
      v_id       uuid;
    begin
      select m.origem, m.criado_em into v_msg
        from public.mensagens m
       where m.conversa_id = p_conversa and m.id_uazapi = p_id_uazapi
       limit 1;
      if not found then
        return jsonb_build_object('responde', false, 'motivo', 'mensagem_nao_achada');
      end if;
      if v_msg.origem is distinct from 'contato' then
        return jsonb_build_object('responde', false, 'motivo', 'nao_e_do_cliente');
      end if;
      -- O PASSADO NÃO SE RESPONDE: importação de histórico, reenvio atrasado.
      if v_msg.criado_em < now() - interval '30 minutes' then
        return jsonb_build_object('responde', false, 'motivo', 'mensagem_antiga');
      end if;

      -- `a.ativo` PELO NOME, e nunca `to_jsonb(a)`: `advogados` guarda a
      -- chave da Uazapi em colunas fechadas (a régua do 012). SÓ O `false`
      -- EXPLÍCITO desativa — a régua da fila de envio.
      select c.id, ct.numero, a.departamento_id,
             coalesce(a.ativo = false, false) as desativada
        into v_conv
        from public.conversas c
        join public.contatos ct on ct.id = c.contato_id
        join public.advogados a on a.id = c.advogado_id
       where c.id = p_conversa;
      if not found then
        return jsonb_build_object('responde', false, 'motivo', 'conversa_nao_achada');
      end if;
      if v_conv.numero like 'grupo:%' then
        return jsonb_build_object('responde', false, 'motivo', 'grupo');
      end if;
      if v_conv.desativada then
        return jsonb_build_object('responde', false, 'motivo', 'linha_desativada');
      end if;
      if v_conv.departamento_id is null then
        return jsonb_build_object('responde', false, 'motivo', 'sem_departamento');
      end if;

      select * into v_cfg from public.zorvin_fora_do_horario
       where departamento_id = v_conv.departamento_id;
      if not found or not v_cfg.ligada or btrim(v_cfg.texto) = '' then
        return jsonb_build_object('responde', false, 'motivo', 'desligada');
      end if;

      v_horario := public.zorvin_horario_de(v_cfg.semana, v_cfg.fuso, v_msg.criado_em);
      if (v_horario ->> 'aberto')::boolean then
        return jsonb_build_object('responde', false, 'motivo', 'no_horario');
      end if;
      v_ate := (v_horario ->> 'abre_em')::timestamptz;
      v_fechou := (v_horario ->> 'fechou_em')::timestamptz;
      if v_ate is null then
        return jsonb_build_object('responde', false, 'motivo', 'sem_dia_aberto');
      end if;

      -- QUANDO A EQUIPE AGIU POR ÚLTIMO NESTA CONVERSA: a mensagem nossa já
      -- gravada (inclui quem respondeu pelo celular, que também é
      -- `advogado`) ou o pedido que ainda está na fila — quem apertou Enviar
      -- há dois segundos está conversando, e a mensagem dele ainda não
      -- chegou a `mensagens`. A agendada que espera a hora não conta; a
      -- coluna é lida por `to_jsonb` porque nasceu no 013, e a fila de uma
      -- base sem ele não tem a coluna.
      select greatest(
               (select max(m.criado_em) from public.mensagens m
                 where m.conversa_id = p_conversa and m.origem = 'advogado'),
               (select max(f.criado_em) from public.fila_envio f
                 where f.conversa_id = p_conversa
                   and (to_jsonb(f) ->> 'agendada_para') is null))
        into v_nossa;

      -- ALGUÉM DA EQUIPE ESCREVEU DEPOIS DO FECHAMENTO: a conversa está
      -- sendo atendida (quem fez hora extra, ou chegou antes de abrir). Sem
      -- fechamento conhecido, as últimas 12 horas. (A regra do 021.)
      if v_nossa >= coalesce(v_fechou, v_msg.criado_em - interval '12 hours') then
        return jsonb_build_object('responde', false, 'motivo', 'equipe_respondeu');
      end if;

      -- A CONVERSA EM ANDAMENTO: a equipe agiu nos 30 minutos antes desta
      -- mensagem, mesmo que antes do fechamento — o cliente está respondendo
      -- àquela conversa. (A regra do 022.) A carência é a do 006, lida aqui
      -- dentro e protegida: sem a função valem os mesmos 30 minutos, e um
      -- "function does not exist" que escapasse faria a ponte desligar a
      -- resposta automática achando que o 021 não existe.
      begin
        v_carencia := coalesce(public.zorvin_carencia_da_espera(), interval '30 minutes');
      exception when undefined_function then
        v_carencia := interval '30 minutes';
      end;
      if v_nossa >= v_msg.criado_em - v_carencia then
        return jsonb_build_object('responde', false, 'motivo', 'conversa_em_andamento');
      end if;

      -- A RESERVA DA VEZ: uma por período fechado e por conversa. Quem chega
      -- depois esbarra na chave e não manda.
      insert into public.zorvin_respostas_automaticas
             (conversa_id, id_uazapi_cliente, ate, texto)
      values (p_conversa, p_id_uazapi, v_ate, v_cfg.texto)
      on conflict (conversa_id, ate) do nothing
      returning id into v_id;
      if v_id is null then
        return jsonb_build_object('responde', false, 'motivo', 'ja_respondida');
      end if;
      return jsonb_build_object('responde', true, 'id', v_id, 'texto', v_cfg.texto, 'ate', v_ate);
    end
    $function$
;

-- zorvin_rodizio_carimbo()
CREATE OR REPLACE FUNCTION public.zorvin_rodizio_carimbo()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
    begin
      new.atualizada_em := now();
      new.atualizada_por := coalesce(auth.uid(), new.atualizada_por);
      return new;
    end
    $function$
;

-- zorvin_rodizio_pessoas()
CREATE OR REPLACE FUNCTION public.zorvin_rodizio_pessoas()
 RETURNS TABLE(usuario_id uuid, nome text, foto_url text, administra boolean, recebe boolean, escolhido boolean, departamentos bigint[], ultima_em timestamp with time zone, hoje integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    #variable_conflict use_column
    begin
      if not public.zorvin_admin() then
        raise exception using errcode = '42501',
          message = 'Só quem administra o Zorvin vê quem recebe as conversas novas.';
      end if;
      return query
      with pessoas as (
        select u.id, u.nome, to_jsonb(u) ->> 'foto_url' as foto, coalesce(u.admin, false) as adm,
               r.recebe as escolha
          from public.usuarios u
          left join public.zorvin_rodizio r on r.usuario_id = u.id
         where u.ativo
      ), deps as (
        select p.id as pessoa, array_agg(distinct a.departamento_id order by a.departamento_id) as lista
          from pessoas p
          join public.advogados a on a.departamento_id is not null and a.ativo is not false
         where public.zorvin_ve_o_telefone(p.id, a.id)
         group by p.id
      )
      select p.id, p.nome, p.foto, p.adm,
             coalesce(p.escolha, not p.adm),
             p.escolha is not null,
             d.lista,
             (select max(x.quando) from public.zorvin_distribuicoes x where x.usuario_id = p.id),
             (select count(*)::int from public.zorvin_distribuicoes x
               where x.usuario_id = p.id
                 and x.quando >= (date_trunc('day', now() at time zone 'America/Sao_Paulo')
                                  at time zone 'America/Sao_Paulo'))
        from pessoas p
        join deps d on d.pessoa = p.id
       order by lower(coalesce(p.nome, '')), p.id;
    end
    $function$
;

-- zorvin_saude()
CREATE OR REPLACE FUNCTION public.zorvin_saude()
 RETURNS TABLE(sinal text, quantas integer, desde timestamp with time zone, detalhe text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  return query
  select 'fila_parada'::text, count(*)::int, min(f.criado_em), null::text
    from fila_envio f
   where f.status = 'pendente'
     and f.criado_em < now() - interval '5 minutes'
     and (f.tentar_em is null or f.tentar_em < now() - interval '1 minute')
  having count(*) > 0;

  return query
  select 'fila_travada'::text, count(*)::int, min(f.enviando_em), null::text
    from fila_envio f
   where f.status = 'enviando'
     and f.enviando_em < now() - interval '6 minutes'
  having count(*) > 0;

  -- A LINHA SÓ CONTA COMO CAÍDA SE NÃO DEU SINAL DE VIDA DEPOIS DO ERRO.
  return query
  with erros as (
    select c.advogado_id, max(f.criado_em) as ultimo_erro
      from fila_envio f
      join conversas c on c.id = f.conversa_id
     where f.status = 'erro'
       and f.criado_em > now() - interval '30 minutes'
       and (coalesce(f.erro_motivo, '') || ' ' || coalesce(f.erro_detalhe, ''))
           ~* '(desconect|disconnected|not connected|reconectar)'
     group by c.advogado_id
  ),
  vivas as (
    select e.advogado_id from erros e
     where exists (select 1 from fila_envio f2
                     join conversas c2 on c2.id = f2.conversa_id
                    where c2.advogado_id = e.advogado_id
                      and f2.status = 'enviada'
                      and f2.enviado_em > e.ultimo_erro)
    union
    select e.advogado_id from erros e
     where exists (select 1 from mensagens m
                     join conversas c3 on c3.id = m.conversa_id
                    where c3.advogado_id = e.advogado_id
                      and m.criado_em > e.ultimo_erro)
  )
  select 'linhas_caidas'::text,
         count(distinct a.id)::int,
         min(e.ultimo_erro),
         string_agg(distinct coalesce(a.nome, a.numero), ', ')
    from erros e
    join advogados a on a.id = e.advogado_id
   where e.advogado_id not in (select advogado_id from vivas)
  having count(*) > 0;

  if to_regclass('public.eventos_recebidos') is not null then
    return query execute $q$
      select 'eventos_desistidos'::text, count(*)::int, min(recebido_em), null::text
        from eventos_recebidos
       where processado_em is null and tentativas >= 5
      having count(*) > 0
    $q$;

    return query execute $q$
      select 'eventos_pendentes'::text, count(*)::int, min(recebido_em), null::text
        from eventos_recebidos
       where processado_em is null
         and tentativas < 5
         and recebido_em < now() - interval '2 minutes'
      having count(*) > 0
    $q$;
  end if;
end $function$
;

-- zorvin_sem_acento(t text)
CREATE OR REPLACE FUNCTION public.zorvin_sem_acento(t text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'extensions', 'pg_catalog'
AS $function$ select lower(unaccent(coalesce(t, ''))) $function$
;

-- zorvin_situacao_da_mensagem()
CREATE OR REPLACE FUNCTION public.zorvin_situacao_da_mensagem()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_prot    text;
  v_sit     text;
  v_id      uuid;
  v_aberto  timestamptz;
  v_fim     timestamptz;
  v_resp    timestamptz;
  v_novo    text;
  v_arq     boolean;
begin
  begin
    -- O AVISO AUTOMÁTICO não abre atendimento, não é primeira resposta e
    -- não muda a aba (037): é o escritório avisando, e não a equipe
    -- atendendo.
    if new.origem is null or new.origem not in ('contato', 'advogado')
       or coalesce(new.automatica, false) then
      return null;
    end if;

    select c.protocolo, c.situacao, c.arquivada into v_prot, v_sit, v_arq
      from public.conversas c where c.id = new.conversa_id for update;
    if not found then return null; end if;
    -- A CONVERSA ARQUIVADA FICA FINALIZADA (057): a mensagem entra, e não
    -- abre protocolo nem muda a aba. Quem desarquiva traz a conversa de
    -- volta, e a mensagem seguinte do cliente abre o protocolo novo.
    if coalesce(v_arq, false) then return null; end if;

    select a.id, a.aberto_em, a.finalizado_em, a.primeira_resposta_em
      into v_id, v_aberto, v_fim, v_resp
      from public.zorvin_atendimentos a where a.protocolo = v_prot;

    if new.origem = 'contato' then
      if v_id is null then
        select o_protocolo into v_novo
          from public.zorvin_atendimento_abre(new.conversa_id, new.criado_em, 'cliente', null, null);
        update public.conversas
           set situacao = public.zorvin_aberta_ou_aguardando(new.conversa_id), protocolo = v_novo
         where id = new.conversa_id;
      elsif v_fim is not null and new.criado_em > v_fim then
        select o_protocolo into v_novo
          from public.zorvin_atendimento_abre(new.conversa_id, new.criado_em, 'cliente', null, null);
        update public.conversas set situacao = 'aberto', protocolo = v_novo
         where id = new.conversa_id;
      end if;
    else
      if v_id is null then
        select o_protocolo into v_novo
          from public.zorvin_atendimento_abre(new.conversa_id, new.criado_em, 'equipe', null, new.criado_em);
        update public.conversas set situacao = 'aberto', protocolo = v_novo
         where id = new.conversa_id;
      elsif v_fim is null then
        if v_resp is null and new.criado_em >= v_aberto then
          update public.zorvin_atendimentos set primeira_resposta_em = new.criado_em where id = v_id;
        end if;
        if v_sit is distinct from 'aberto' then
          update public.conversas set situacao = 'aberto' where id = new.conversa_id;
        end if;
      end if;
    end if;
  exception when others then
    raise warning 'Zorvin: a situação da conversa não acompanhou a mensagem (%): %', sqlstate, sqlerrm;
  end;
  return null;
end
$function$
;

-- zorvin_situacao_desfeita()
CREATE OR REPLACE FUNCTION public.zorvin_situacao_desfeita()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_prot  text;
  v_id    uuid;
  v_fim   timestamptz;
  v_q     timestamptz;
  v_quem  uuid;
begin
  begin
    if old.desfeito_em is not null or new.desfeito_em is null then return null; end if;

    select c.protocolo into v_prot
      from public.conversas c where c.id = new.conversa_id for update;
    -- A ARQUIVADA FICA FINALIZADA (057): o clique desfeito sai do
    -- relatório, e a conversa não volta para a fila.
    if exists (select 1 from public.conversas c
                where c.id = new.conversa_id and c.arquivada) then
      return null;
    end if;
    select a.id, a.finalizado_em into v_id, v_fim
      from public.zorvin_atendimentos a where a.protocolo = v_prot;
    if v_id is null or v_fim is null or new.atendimento_id is distinct from v_id then
      return null;
    end if;

    select t.quando, t.quem into v_q, v_quem
      from public.zorvin_tratamentos t
     where t.atendimento_id = v_id and t.desfeito_em is null
     order by t.quando
     limit 1;

    if v_q is not null then
      update public.zorvin_atendimentos set finalizado_em = v_q, finalizado_por = v_quem
       where id = v_id and finalizado_em is distinct from v_q;
    else
      update public.zorvin_atendimentos set finalizado_em = null, finalizado_por = null
       where id = v_id;
      update public.conversas
         set situacao = public.zorvin_aberta_ou_aguardando(new.conversa_id)
       where id = new.conversa_id;
    end if;
  exception when others then
    raise warning 'Zorvin: o "Já tratei" desfeito não reabriu a conversa (%): %', sqlstate, sqlerrm;
  end;
  return null;
end
$function$
;

-- zorvin_situacao_do_clique()
CREATE OR REPLACE FUNCTION public.zorvin_situacao_do_clique()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    declare
      v_prot    text;
      v_id      uuid;
      v_aberto  timestamptz;
      v_fim     timestamptz;
      v_quando  timestamptz;
      v_quem    uuid;
    begin
      begin
        -- DENTRO DO BLOCO, e não na declaração: o `exception` lá de baixo
        -- não protege a declaração (a lição do 020).
        v_quando := coalesce(new.quando, now());
        v_quem := coalesce(auth.uid(), new.quem);
        if new.desfeito_em is not null then return new; end if;

        select c.protocolo into v_prot
          from public.conversas c where c.id = new.conversa_id for update;
        if not found then return new; end if;

        select a.id, a.aberto_em, a.finalizado_em into v_id, v_aberto, v_fim
          from public.zorvin_atendimentos a where a.protocolo = v_prot;

        if v_id is null then
          -- A CONVERSA SEM ATENDIMENTO NENHUM (sem mensagem): o clique abre e
          -- fecha um, para o registro ter onde se prender.
          select o_id, o_protocolo into v_id, v_prot
            from public.zorvin_atendimento_abre(new.conversa_id, v_quando, 'equipe', null, null);
          v_aberto := v_quando;
        end if;

        new.atendimento_id := v_id;

        if v_fim is null then
          -- O RELÓGIO DE QUEM ESCREVEU pode estar um tico à frente do banco:
          -- o fim nunca vem antes do começo.
          update public.zorvin_atendimentos
             set finalizado_em = greatest(v_quando, v_aberto), finalizado_por = v_quem
           where id = v_id;
          update public.conversas
             set situacao = 'finalizado', protocolo = v_prot,
                 tratada_em = now(), esperando_desde = null
           where id = new.conversa_id;
        end if;
      exception when others then
        raise warning 'Zorvin: o "Já tratei" não finalizou a conversa (%): %', sqlstate, sqlerrm;
      end;
      return new;
    end
    $function$
;

-- zorvin_situacao_fora_da_regra(p_conversa uuid)
CREATE OR REPLACE FUNCTION public.zorvin_situacao_fora_da_regra(p_conversa uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case
           -- A ARQUIVADA (057): finalizada, fora da fila, e o atendimento de
           -- agora fechado. O que o cliente escreveu depois não conta.
           when c.arquivada then
             c.situacao is distinct from 'finalizado'
             or c.esperando_desde is not null
             or (a.id is null and c.protocolo is not null)
             or (a.id is not null
                 and (a.conversa_id <> c.id
                      or a.finalizado_em is null
                      or exists (select 1 from public.zorvin_atendimentos b
                                  where b.conversa_id = c.id and b.aberto_em > a.aberto_em)))
           when a.id is null then
             c.protocolo is not null
             or exists (select 1 from public.mensagens m
                         where m.conversa_id = c.id and m.origem in ('contato', 'advogado') and not m.automatica)
           else
             a.conversa_id <> c.id
             or exists (select 1 from public.zorvin_atendimentos b
                         where b.conversa_id = c.id and b.aberto_em > a.aberto_em)
             or (a.finalizado_em is not null and c.situacao <> 'finalizado')
             or (a.finalizado_em is null
                 and c.situacao <> public.zorvin_aberta_ou_aguardando(c.id))
             or (a.finalizado_em is not null
                 and exists (select 1 from public.mensagens m
                              where m.conversa_id = c.id and m.origem = 'contato'
                                and m.criado_em > a.finalizado_em))
             or (a.finalizado_em is not null and c.esperando_desde is not null)
         end
    from public.conversas c
    left join public.zorvin_atendimentos a on a.protocolo = c.protocolo
   where c.id = p_conversa
$function$
;

-- zorvin_situacao_guardada()
CREATE OR REPLACE FUNCTION public.zorvin_situacao_guardada()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_prot text;
begin
  if new.situacao is not distinct from old.situacao
     and new.protocolo is not distinct from old.protocolo then
    return new;
  end if;
  if pg_trigger_depth() > 1 or auth.uid() is null then
    return new;
  end if;
  -- A ARQUIVADA FICA FINALIZADA (057): para reabrir, desarquive antes.
  if old.situacao = 'finalizado' and new.situacao = 'aberto'
     and coalesce(new.arquivada, false) then
    raise exception 'Esta conversa está arquivada: desarquive antes de reabrir.'
      using errcode = '42501';
  end if;
  if old.situacao = 'finalizado' and new.situacao = 'aberto'
     and new.protocolo is not distinct from old.protocolo then
    select o_protocolo into v_prot
      from public.zorvin_atendimento_abre(new.id, now(), 'reabertura', auth.uid(), null);
    new.protocolo := v_prot;
    return new;
  end if;
  raise exception 'A situação da conversa é do banco: ela muda com as mensagens, com o “Já tratei” e com o Reabrir.'
    using errcode = '42501';
end
$function$
;

-- zorvin_tarefa_quem()
CREATE OR REPLACE FUNCTION public.zorvin_tarefa_quem()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
    begin
      if tg_op = 'INSERT' then
        new.criada_por := coalesce(auth.uid(), new.criada_por);
        new.criada_em := now();
        if new.feita_em is not null then
          new.feita_por := coalesce(auth.uid(), new.feita_por);
        end if;
      else
        new.criada_por := old.criada_por;
        new.criada_em := old.criada_em;
        if new.feita_em is null then
          new.feita_por := null;
        elsif old.feita_em is null then
          new.feita_por := coalesce(auth.uid(), new.feita_por);
        else
          new.feita_por := old.feita_por;
          new.feita_em := old.feita_em;
        end if;
      end if;
      return new;
    end
    $function$
;

-- zorvin_tratada_no_relogio_do_banco()
CREATE OR REPLACE FUNCTION public.zorvin_tratada_no_relogio_do_banco()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
      begin
        begin
          if new.tratada_em is distinct from old.tratada_em
             and new.tratada_em is not null and new.tratada_em > now() then
            new.tratada_em := now();
          end if;
        exception when others then
          raise warning 'zorvin_tratada_em: %', sqlerrm;
        end;
        return new;
      end
      $function$
;

-- zorvin_tratamento_quem()
CREATE OR REPLACE FUNCTION public.zorvin_tratamento_quem()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
      begin
        if auth.uid() is null then return new; end if;
        if tg_op = 'INSERT' then
          new.quem := auth.uid();
        elsif new.desfeito_em is not null and old.desfeito_em is null then
          new.desfeito_por := auth.uid();
        elsif new.desfeito_em is not distinct from old.desfeito_em then
          new.desfeito_por := old.desfeito_por;
        end if;
        return new;
      end
      $function$
;

-- zorvin_usuario_novo()
CREATE OR REPLACE FUNCTION public.zorvin_usuario_novo()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare
  ninguem_ainda boolean;
  apelido text;
begin
  apelido := split_part(coalesce(new.email, ''), '@', 1);

  -- "É o primeiro?" é lido DENTRO da transação que cria a conta, então duas
  -- contas criadas ao mesmo tempo não viram dois administradores por engano:
  -- a segunda enxerga a linha da primeira ou espera por ela.
  select not exists (select 1 from public.usuarios) into ninguem_ainda;

  insert into public.usuarios (id, login, nome, email, admin, ativo, visto_em)
  values (
    new.id,
    apelido,
    coalesce(nullif(new.raw_user_meta_data ->> 'nome', ''), apelido),
    lower(coalesce(new.email, '')),
    ninguem_ainda,
    true,
    now()
  )
  on conflict (id) do nothing;

  return new;
exception when others then
  -- DESISTIR EM SILÊNCIO É O CERTO AQUI, e só aqui. Estourar faria a criação
  -- da conta falhar junto, e aí ninguém entra — em troca de um campo de nome.
  -- Fica no log do banco para quem for investigar.
  raise warning 'zorvin_usuario_novo não escreveu a linha de % (%)', new.id, sqlerrm;
  return new;
end;
$function$
;

-- zorvin_ve_no_funil(p_contato uuid, p_departamento bigint)
CREATE OR REPLACE FUNCTION public.zorvin_ve_no_funil(p_contato uuid, p_departamento bigint)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
      select exists (
        select 1
          from public.conversas c
          join public.advogados a on a.id = c.advogado_id
         where c.contato_id = p_contato
           and a.departamento_id = p_departamento
      )
    $function$
;

-- zorvin_ve_no_funil(p_contato uuid, p_departamento bigint, p_telefone uuid)
CREATE OR REPLACE FUNCTION public.zorvin_ve_no_funil(p_contato uuid, p_departamento bigint, p_telefone uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
      select exists (
        select 1
          from public.conversas c
          join public.advogados a on a.id = c.advogado_id
         where c.contato_id = p_contato
           and case when p_telefone is not null then a.id = p_telefone
                    else a.departamento_id = p_departamento
                         and not exists (select 1 from public.zorvin_funis f
                                          where f.advogado_id = a.id and f.ativo)
               end
      )
    $function$
;

-- zorvin_ve_o_telefone(p_usuario uuid, p_telefone uuid)
CREATE OR REPLACE FUNCTION public.zorvin_ve_o_telefone(p_usuario uuid, p_telefone uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
      select coalesce((select u.admin and u.ativo from public.usuarios u where u.id = p_usuario), false)
          or exists (
            select 1
              from public.permissoes p
              join public.advogados a on a.id = p_telefone
             where p.usuario_id = p_usuario
               and (p.departamento_id is null or p.departamento_id = a.departamento_id)
               and (p.telefone_id     is null or p.telefone_id     = p_telefone))
    $function$
;

-- advogados
create table public.advogados (
  id uuid default gen_random_uuid() not null,
  nome text not null,
  numero text not null,
  instancia text not null,
  token text,
  ativo boolean default true not null,
  criado_em timestamp with time zone default now() not null,
  servidor text default 'https://novaera.uazapi.com'::text,
  foto_url text,
  setor text default 'acordos'::text not null,
  frente_fixa text,
  departamento_id bigint
);

-- alteracoes
create table public.alteracoes (
  id uuid default gen_random_uuid() not null,
  contato_id uuid,
  conversa_id uuid,
  tipo text not null,
  alvo text,
  antes text,
  depois text,
  autor text,
  autor_id uuid,
  criado_em timestamp with time zone default now() not null
);

-- atendentes_de_para
create table public.atendentes_de_para (
  nome_antigo text not null,
  usuario_id uuid,
  nome_novo text,
  e_pessoa boolean default true not null,
  criado_em timestamp with time zone default now()
);

-- contatos
create table public.contatos (
  id uuid default gen_random_uuid() not null,
  numero text not null,
  nome text,
  foto_url text,
  criado_em timestamp with time zone default now() not null,
  frente text,
  frente_em timestamp with time zone,
  vantoro_cliente_id bigint,
  vantoro_nome text,
  nome_zorvin text,
  busca text generated always as (zorvin_sem_acento(((((((COALESCE(nome, ''::text) || ' '::text) || COALESCE(vantoro_nome, ''::text)) || ' '::text) || COALESCE(nome_zorvin, ''::text)) || ' '::text) || COALESCE(numero, ''::text)))) stored
);

-- conversa_tags
create table public.conversa_tags (
  conversa_id uuid not null,
  tag_id uuid not null
);

-- conversas
create table public.conversas (
  id uuid default gen_random_uuid() not null,
  advogado_id uuid not null,
  contato_id uuid not null,
  ultima_mensagem text,
  ultima_atividade timestamp with time zone default now() not null,
  nao_lidas integer default 0 not null,
  arquivada boolean default false not null,
  criado_em timestamp with time zone default now() not null,
  atendendo_por text,
  atendendo_em timestamp with time zone,
  digitando_ate timestamp with time zone,
  favorita boolean default false not null,
  frente text,
  fixada boolean default false,
  esperando_desde timestamp with time zone,
  tratada_em timestamp with time zone,
  responsavel_id uuid,
  responsavel_em timestamp with time zone,
  responsavel_por uuid,
  situacao text default 'aberto'::text not null,
  protocolo text
);

-- departamentos
create table public.departamentos (
  id bigint generated always as identity,
  nome text not null,
  slug text not null,
  cor text default '#7b8794'::text not null,
  ordem integer default 100 not null,
  ativo boolean default true not null,
  criado_em timestamp with time zone default now() not null
);

-- eventos_recebidos
create table public.eventos_recebidos (
  id bigint default nextval('eventos_recebidos_id_seq'::regclass) not null,
  corpo jsonb not null,
  recebido_em timestamp with time zone default now() not null,
  processado_em timestamp with time zone,
  processando_em timestamp with time zone,
  tentativas integer default 0 not null,
  erro text
);

-- figurinhas_favoritas
create table public.figurinhas_favoritas (
  id uuid default gen_random_uuid() not null,
  midia_url text not null,
  midia_mime text,
  adicionada_por text,
  criado_em timestamp with time zone default now() not null
);

-- fila_envio
create table public.fila_envio (
  id uuid default gen_random_uuid() not null,
  conversa_id uuid not null,
  texto text not null,
  status text default 'pendente'::text not null,
  erro_detalhe text,
  tentativas integer default 0 not null,
  criado_em timestamp with time zone default now() not null,
  enviado_em timestamp with time zone,
  responder_id_uazapi text,
  resposta_previa text,
  resposta_autor text,
  tipo text default 'texto'::text,
  midia_url text,
  midia_mime text,
  midia_nome text,
  enviado_por text,
  enviado_por_foto text,
  aviso_vantoro_id bigint,
  enviado_por_id uuid,
  enviando_em timestamp with time zone,
  erro_motivo text,
  tentar_em timestamp with time zone,
  agendada_para timestamp with time zone,
  cancelada_em timestamp with time zone,
  cancelada_por uuid,
  editada_em timestamp with time zone,
  editada_por uuid,
  responsavel_login text,
  pelo_quazar boolean default false not null,
  sugestao_quazar text
);

-- juntada_contatos_log
create table public.juntada_contatos_log (
  id bigint default nextval('juntada_contatos_log_id_seq'::regclass) not null,
  em timestamp with time zone default now() not null,
  celular text,
  ficou_id text,
  ficou_nome text,
  ficou_numero text,
  saiu_id text,
  saiu_nome text,
  saiu_numero text,
  conversas integer,
  mensagens integer,
  detalhe text
);

-- mensagens
create table public.mensagens (
  id uuid default gen_random_uuid() not null,
  conversa_id uuid not null,
  origem text not null,
  tipo text default 'texto'::text not null,
  texto text,
  midia_url text,
  midia_mime text,
  id_uazapi text,
  status text default 'recebida'::text,
  criado_em timestamp with time zone default now() not null,
  responder_id_uazapi text,
  resposta_previa text,
  resposta_autor text,
  enviado_por text,
  enviado_por_foto text,
  reacoes jsonb,
  editada boolean default false,
  fixada boolean default false,
  favorita boolean default false,
  apagada boolean default false,
  apagada_pelo_contato boolean default false,
  enviado_por_id uuid,
  midia_segundos integer,
  midia_nome text,
  midia_erro text,
  transcricao text,
  transcrita_em timestamp with time zone,
  automatica boolean default false not null,
  pelo_quazar boolean default false not null,
  sugestao_quazar text
);

-- mensagens_rapidas
create table public.mensagens_rapidas (
  id uuid default gen_random_uuid() not null,
  titulo text not null,
  texto text not null,
  criado_em timestamp with time zone default now() not null,
  midia_url text,
  midia_tipo text,
  midia_mime text,
  midia_nome text
);

-- notas
create table public.notas (
  id uuid default gen_random_uuid() not null,
  conversa_id uuid not null,
  texto text not null,
  autor text,
  criado_em timestamp with time zone default now() not null,
  autor_id uuid,
  editada_em timestamp with time zone,
  editada_por text,
  apagada_em timestamp with time zone,
  apagada_por text,
  apagada_por_id uuid,
  processo_id bigint,
  processo_numero text,
  vantoro_atividade_id bigint,
  processo_reu text,
  atualizado_em timestamp with time zone default now(),
  autor_foto text,
  midia_url text,
  midia_tipo text,
  midia_mime text,
  midia_nome text
);

-- permissoes
create table public.permissoes (
  id bigint generated always as identity,
  usuario_id uuid not null,
  departamento_id bigint,
  telefone_id uuid,
  criado_em timestamp with time zone default now() not null
);

-- tags
create table public.tags (
  id uuid default gen_random_uuid() not null,
  nome text not null,
  cor text default '#42a5f5'::text not null,
  criado_em timestamp with time zone default now() not null,
  automatica text
);

-- usuarios
create table public.usuarios (
  id uuid not null,
  login text not null,
  nome text default ''::text not null,
  email text default ''::text not null,
  admin boolean default false not null,
  ativo boolean default true not null,
  visto_em timestamp with time zone,
  permissao_inicial_em timestamp with time zone,
  foto_url text,
  acesso jsonb
);

-- zorvin_acompanhamentos
create table public.zorvin_acompanhamentos (
  id uuid default gen_random_uuid() not null,
  etapa_id uuid not null,
  dias integer not null,
  texto text not null,
  criado_em timestamp with time zone default now() not null,
  criado_por uuid,
  vale_desde timestamp with time zone default now() not null,
  mudado_em timestamp with time zone,
  mudado_por uuid
);

-- zorvin_acompanhamentos_feitos
create table public.zorvin_acompanhamentos_feitos (
  id uuid default gen_random_uuid() not null,
  cartao_id uuid not null,
  acompanhamento_id uuid,
  desde timestamp with time zone not null,
  tarefa_id uuid,
  para_quem uuid,
  pulado text,
  criado_em timestamp with time zone default now() not null
);

-- zorvin_assuntos
create table public.zorvin_assuntos (
  id uuid default gen_random_uuid() not null,
  nome text not null,
  ordem integer default 0 not null,
  ativo boolean default true not null,
  criado_em timestamp with time zone default now() not null,
  pede_descricao boolean default false not null,
  fica_no_fim boolean default false not null
);

-- zorvin_atencao
create table public.zorvin_atencao (
  cliente_id bigint not null,
  ordem_servico jsonb,
  blindagem jsonb,
  telefones text[] default '{}'::text[] not null,
  atualizado_em timestamp with time zone default now() not null
);

-- zorvin_atencao_avisos
create table public.zorvin_atencao_avisos (
  id uuid default gen_random_uuid() not null,
  conversa_id uuid not null,
  cliente_id bigint not null,
  motivo text not null,
  referencia text not null,
  nota_id uuid,
  criado_em timestamp with time zone default now() not null
);

-- zorvin_atencao_chaves
create table public.zorvin_atencao_chaves (
  chave text not null,
  cliente_id bigint not null
);

-- zorvin_atencao_marca
create table public.zorvin_atencao_marca (
  id boolean default true not null,
  trocada_em timestamp with time zone default now() not null,
  clientes integer default 0 not null,
  sem_vantoro boolean default false not null
);

-- zorvin_atencao_tarefas
create table public.zorvin_atencao_tarefas (
  id uuid default gen_random_uuid() not null,
  cliente_id bigint not null,
  motivo text not null,
  referencia text not null,
  para_quem uuid,
  tarefa_id uuid,
  conversa_id uuid,
  criado_em timestamp with time zone default now() not null,
  fechada_em timestamp with time zone
);

-- zorvin_atendimentos
create table public.zorvin_atendimentos (
  id uuid default gen_random_uuid() not null,
  protocolo text not null,
  conversa_id uuid not null,
  aberto_em timestamp with time zone default now() not null,
  origem text not null,
  aberto_por uuid,
  primeira_resposta_em timestamp with time zone,
  finalizado_em timestamp with time zone,
  finalizado_por uuid
);

-- zorvin_aviso_de_espera
create table public.zorvin_aviso_de_espera (
  departamento_id bigint not null,
  ligado boolean default true not null,
  minutos integer default 30 not null
);

-- zorvin_cartoes
create table public.zorvin_cartoes (
  id uuid default gen_random_uuid() not null,
  contato_id uuid not null,
  departamento_id bigint not null,
  etapa_id uuid not null,
  criado_em timestamp with time zone default now() not null,
  movido_em timestamp with time zone default now() not null,
  movido_por uuid,
  advogado_id uuid,
  ia_leu_ate timestamp with time zone,
  ia_motivo text
);

-- zorvin_copiloto
create table public.zorvin_copiloto (
  id boolean default true not null,
  instrucoes text default ''::text not null,
  atualizado_em timestamp with time zone default now() not null,
  atualizado_por uuid,
  nome_do_escritorio text
);

-- zorvin_copiloto_aprendido
create table public.zorvin_copiloto_aprendido (
  id uuid default gen_random_uuid() not null,
  escopo text not null,
  advogado_id uuid,
  departamento_id bigint,
  texto text default ''::text not null,
  leu_ate timestamp with time zone,
  leu_ate_id uuid,
  mensagens_lidas integer default 0 not null,
  aprendido_em timestamp with time zone,
  atualizado_em timestamp with time zone default now() not null,
  editado_por uuid,
  editado_em timestamp with time zone
);

-- zorvin_copiloto_aprendido_antes_054
create table public.zorvin_copiloto_aprendido_antes_054 (
  aprendido_id uuid not null,
  escopo text,
  advogado_id uuid,
  departamento_id bigint,
  texto text,
  mensagens_lidas integer,
  leu_ate timestamp with time zone,
  editado_por uuid,
  editado_em timestamp with time zone,
  guardado_em timestamp with time zone default now() not null
);

-- zorvin_copiloto_fontes
create table public.zorvin_copiloto_fontes (
  departamento_id bigint not null,
  advogado_id uuid not null,
  criada_em timestamp with time zone default now() not null
);

-- zorvin_copiloto_licoes
create table public.zorvin_copiloto_licoes (
  id uuid default gen_random_uuid() not null,
  texto text not null,
  pedido text,
  conversa_id uuid,
  criada_por uuid,
  criada_em timestamp with time zone default now() not null,
  editada_por uuid,
  editada_em timestamp with time zone
);

-- zorvin_devolvidas_na_saida
create table public.zorvin_devolvidas_na_saida (
  id bigint generated always as identity,
  pessoa_id uuid not null,
  conversa_id uuid,
  tarefa_id uuid,
  responsavel_em timestamp with time zone,
  responsavel_por uuid,
  devolvida_em timestamp with time zone default now() not null,
  voltou_em timestamp with time zone
);

-- zorvin_distribuicao
create table public.zorvin_distribuicao (
  departamento_id bigint not null,
  ligada boolean default false not null,
  atualizada_em timestamp with time zone default now() not null,
  atualizada_por uuid
);

-- zorvin_distribuicoes
create table public.zorvin_distribuicoes (
  id bigint generated always as identity,
  conversa_id uuid not null,
  departamento_id bigint,
  usuario_id uuid,
  quando timestamp with time zone default now() not null
);

-- zorvin_etapas
create table public.zorvin_etapas (
  id uuid default gen_random_uuid() not null,
  departamento_id bigint not null,
  nome text not null,
  ordem integer default 0 not null,
  cor text,
  ativo boolean default true not null,
  criado_em timestamp with time zone default now() not null,
  advogado_id uuid,
  descricao text
);

-- zorvin_etiqueta_palavras
create table public.zorvin_etiqueta_palavras (
  palavra text not null,
  forma text not null
);

-- zorvin_etiquetas_marca
create table public.zorvin_etiquetas_marca (
  id boolean default true not null,
  trocada_em timestamp with time zone default now() not null,
  clientes integer default 0 not null
);

-- zorvin_faxina_retomada
create table public.zorvin_faxina_retomada (
  departamento_id bigint not null,
  ligada boolean default false not null,
  atualizado_em timestamp with time zone default now() not null
);

-- zorvin_feriados
create table public.zorvin_feriados (
  dia date not null,
  nome text default ''::text not null,
  criado_em timestamp with time zone default now() not null
);

-- zorvin_fora_do_horario
create table public.zorvin_fora_do_horario (
  departamento_id bigint not null,
  ligada boolean default false not null,
  texto text default ''::text not null,
  semana jsonb default '{"dom": null, "qua": ["08:00", "18:00"], "qui": ["08:00", "18:00"], "sab": null, "seg": ["08:00", "18:00"], "sex": ["08:00", "18:00"], "ter": ["08:00", "18:00"]}'::jsonb not null,
  fuso text default 'America/Sao_Paulo'::text not null,
  atualizada_em timestamp with time zone default now() not null,
  atualizada_por uuid,
  quazar text default 'desligado'::text not null
);

-- zorvin_funis
create table public.zorvin_funis (
  id uuid default gen_random_uuid() not null,
  departamento_id bigint not null,
  advogado_id uuid,
  ativo boolean default true not null,
  criado_em timestamp with time zone default now() not null,
  criado_por uuid,
  mudado_em timestamp with time zone,
  mudado_por uuid,
  ia_ligada boolean default false not null,
  ia_mudada_em timestamp with time zone,
  ia_mudada_por uuid
);

-- zorvin_movimentos
create table public.zorvin_movimentos (
  id uuid default gen_random_uuid() not null,
  contato_id uuid not null,
  departamento_id bigint not null,
  de_etapa uuid,
  para_etapa uuid,
  quem uuid,
  quando timestamp with time zone default now() not null,
  advogado_id uuid,
  pela_ia boolean default false not null,
  motivo text
);

-- zorvin_palavras
create table public.zorvin_palavras (
  id boolean default true not null,
  singular text default 'advogado'::text not null,
  plural text default 'advogados'::text not null,
  genero text default 'm'::text not null,
  atualizado timestamp with time zone default now() not null
);

-- zorvin_quazar_de_dia
create table public.zorvin_quazar_de_dia (
  advogado_id uuid not null,
  modo text default 'desligado'::text not null,
  atualizado_em timestamp with time zone default now() not null,
  atualizado_por uuid
);

-- zorvin_quazar_faxina
create table public.zorvin_quazar_faxina (
  id uuid default gen_random_uuid() not null,
  conversa_id uuid not null,
  advogado_id uuid,
  cliente_ate_id uuid not null,
  esperando_desde timestamp with time zone,
  status text default 'pensando'::text not null,
  motivo text,
  nome_para_saudar text,
  fila_id uuid,
  criada_em timestamp with time zone default now() not null,
  decidida_em timestamp with time zone,
  retomada_em timestamp with time zone,
  finalizada_em timestamp with time zone,
  resposta text,
  resposta_em timestamp with time zone,
  respondida_em timestamp with time zone,
  resposta_fila_id uuid,
  resposta_resolveu boolean,
  resposta_resumo text,
  pediu_identificacao boolean default false not null,
  resposta_contexto text
);

-- zorvin_quazar_noturno
create table public.zorvin_quazar_noturno (
  id uuid default gen_random_uuid() not null,
  conversa_id uuid not null,
  modo text default 'ensaio'::text not null,
  ate timestamp with time zone not null,
  cliente_ate timestamp with time zone not null,
  cliente_ate_id uuid not null,
  status text default 'pensando'::text not null,
  texto text,
  resumo text,
  motivo text,
  erro text,
  modelo text,
  criada_em timestamp with time zone default now() not null,
  pronta_em timestamp with time zone,
  avaliacao text,
  comentario text,
  avaliada_por uuid,
  avaliada_em timestamp with time zone,
  fila_id text,
  periodo text default 'noite'::text not null,
  contexto text
);

-- zorvin_quazar_responde
create table public.zorvin_quazar_responde (
  departamento_id bigint not null,
  ligado boolean default false not null,
  atualizado_em timestamp with time zone default now() not null
);

-- zorvin_quazar_voz
create table public.zorvin_quazar_voz (
  id boolean default true not null,
  voz_id text not null,
  nome text not null,
  descricao text,
  escolhida_em timestamp with time zone default now() not null,
  escolhida_por uuid
);

-- zorvin_respostas_automaticas
create table public.zorvin_respostas_automaticas (
  id uuid default gen_random_uuid() not null,
  conversa_id uuid not null,
  id_uazapi_cliente text,
  ate timestamp with time zone not null,
  texto text not null,
  status text default 'enviando'::text not null,
  id_uazapi text,
  erro text,
  criada_em timestamp with time zone default now() not null,
  enviada_em timestamp with time zone
);

-- zorvin_rodizio
create table public.zorvin_rodizio (
  usuario_id uuid not null,
  recebe boolean not null,
  atualizada_em timestamp with time zone default now() not null,
  atualizada_por uuid
);

-- zorvin_sementes
create table public.zorvin_sementes (
  chave text not null,
  plantada_em timestamp with time zone default now() not null
);

-- zorvin_sugestoes
create table public.zorvin_sugestoes (
  id bigint generated always as identity,
  quando timestamp with time zone default now() not null,
  quem uuid,
  conversa_id uuid,
  tipo text default 'sugerir'::text not null
);

-- zorvin_tarefas
create table public.zorvin_tarefas (
  id uuid default gen_random_uuid() not null,
  conversa_id uuid not null,
  texto text not null,
  vence_em timestamp with time zone not null,
  para_quem uuid,
  criada_por uuid,
  criada_em timestamp with time zone default now() not null,
  feita_em timestamp with time zone,
  feita_por uuid,
  mensagem text
);

-- zorvin_tratamentos
create table public.zorvin_tratamentos (
  id uuid default gen_random_uuid() not null,
  conversa_id uuid not null,
  assunto_id uuid not null,
  quem uuid,
  quando timestamp with time zone default now() not null,
  esperava_desde timestamp with time zone,
  desfeito_em timestamp with time zone,
  desfeito_por uuid,
  observacao text,
  atendimento_id uuid,
  sugestao_ia jsonb
);

-- zorvin_uso_da_ia
create table public.zorvin_uso_da_ia (
  id bigint generated always as identity,
  quando timestamp with time zone default now() not null,
  rota text not null,
  modelo text not null,
  entrada integer default 0 not null,
  cache_escrita_5m integer default 0 not null,
  cache_escrita_1h integer default 0 not null,
  cache_lida integer default 0 not null,
  saida integer default 0 not null,
  custo_usd numeric(12,6),
  ms integer,
  status integer
);

-- eventos_recebidos_id_seq
alter sequence public.eventos_recebidos_id_seq owned by public.eventos_recebidos.id;

-- juntada_contatos_log_id_seq
alter sequence public.juntada_contatos_log_id_seq owned by public.juntada_contatos_log.id;

-- advogados.advogados_pkey
alter table public.advogados add constraint advogados_pkey PRIMARY KEY (id);

-- alteracoes.alteracoes_pkey
alter table public.alteracoes add constraint alteracoes_pkey PRIMARY KEY (id);

-- atendentes_de_para.atendentes_de_para_pkey
alter table public.atendentes_de_para add constraint atendentes_de_para_pkey PRIMARY KEY (nome_antigo);

-- contatos.contatos_pkey
alter table public.contatos add constraint contatos_pkey PRIMARY KEY (id);

-- conversa_tags.conversa_tags_pkey
alter table public.conversa_tags add constraint conversa_tags_pkey PRIMARY KEY (conversa_id, tag_id);

-- conversas.conversas_pkey
alter table public.conversas add constraint conversas_pkey PRIMARY KEY (id);

-- departamentos.departamentos_pkey
alter table public.departamentos add constraint departamentos_pkey PRIMARY KEY (id);

-- eventos_recebidos.eventos_recebidos_pkey
alter table public.eventos_recebidos add constraint eventos_recebidos_pkey PRIMARY KEY (id);

-- figurinhas_favoritas.figurinhas_favoritas_pkey
alter table public.figurinhas_favoritas add constraint figurinhas_favoritas_pkey PRIMARY KEY (id);

-- fila_envio.fila_envio_pkey
alter table public.fila_envio add constraint fila_envio_pkey PRIMARY KEY (id);

-- juntada_contatos_log.juntada_contatos_log_pkey
alter table public.juntada_contatos_log add constraint juntada_contatos_log_pkey PRIMARY KEY (id);

-- mensagens.mensagens_pkey
alter table public.mensagens add constraint mensagens_pkey PRIMARY KEY (id);

-- mensagens_rapidas.mensagens_rapidas_pkey
alter table public.mensagens_rapidas add constraint mensagens_rapidas_pkey PRIMARY KEY (id);

-- notas.notas_pkey
alter table public.notas add constraint notas_pkey PRIMARY KEY (id);

-- permissoes.permissoes_pkey
alter table public.permissoes add constraint permissoes_pkey PRIMARY KEY (id);

-- tags.tags_pkey
alter table public.tags add constraint tags_pkey PRIMARY KEY (id);

-- usuarios.usuarios_pkey
alter table public.usuarios add constraint usuarios_pkey PRIMARY KEY (id);

-- zorvin_acompanhamentos.zorvin_acompanhamentos_pkey
alter table public.zorvin_acompanhamentos add constraint zorvin_acompanhamentos_pkey PRIMARY KEY (id);

-- zorvin_acompanhamentos_feitos.zorvin_acompanhamentos_feitos_pkey
alter table public.zorvin_acompanhamentos_feitos add constraint zorvin_acompanhamentos_feitos_pkey PRIMARY KEY (id);

-- zorvin_assuntos.zorvin_assuntos_pkey
alter table public.zorvin_assuntos add constraint zorvin_assuntos_pkey PRIMARY KEY (id);

-- zorvin_atencao.zorvin_atencao_pkey
alter table public.zorvin_atencao add constraint zorvin_atencao_pkey PRIMARY KEY (cliente_id);

-- zorvin_atencao_avisos.zorvin_atencao_avisos_pkey
alter table public.zorvin_atencao_avisos add constraint zorvin_atencao_avisos_pkey PRIMARY KEY (id);

-- zorvin_atencao_chaves.zorvin_atencao_chaves_pkey
alter table public.zorvin_atencao_chaves add constraint zorvin_atencao_chaves_pkey PRIMARY KEY (chave, cliente_id);

-- zorvin_atencao_marca.zorvin_atencao_marca_pkey
alter table public.zorvin_atencao_marca add constraint zorvin_atencao_marca_pkey PRIMARY KEY (id);

-- zorvin_atencao_tarefas.zorvin_atencao_tarefas_pkey
alter table public.zorvin_atencao_tarefas add constraint zorvin_atencao_tarefas_pkey PRIMARY KEY (id);

-- zorvin_atendimentos.zorvin_atendimentos_pkey
alter table public.zorvin_atendimentos add constraint zorvin_atendimentos_pkey PRIMARY KEY (id);

-- zorvin_aviso_de_espera.zorvin_aviso_de_espera_pkey
alter table public.zorvin_aviso_de_espera add constraint zorvin_aviso_de_espera_pkey PRIMARY KEY (departamento_id);

-- zorvin_cartoes.zorvin_cartoes_pkey
alter table public.zorvin_cartoes add constraint zorvin_cartoes_pkey PRIMARY KEY (id);

-- zorvin_copiloto.zorvin_copiloto_pkey
alter table public.zorvin_copiloto add constraint zorvin_copiloto_pkey PRIMARY KEY (id);

-- zorvin_copiloto_aprendido.zorvin_copiloto_aprendido_pkey
alter table public.zorvin_copiloto_aprendido add constraint zorvin_copiloto_aprendido_pkey PRIMARY KEY (id);

-- zorvin_copiloto_aprendido_antes_054.zorvin_copiloto_aprendido_antes_054_pkey
alter table public.zorvin_copiloto_aprendido_antes_054 add constraint zorvin_copiloto_aprendido_antes_054_pkey PRIMARY KEY (aprendido_id);

-- zorvin_copiloto_fontes.zorvin_copiloto_fontes_pkey
alter table public.zorvin_copiloto_fontes add constraint zorvin_copiloto_fontes_pkey PRIMARY KEY (departamento_id, advogado_id);

-- zorvin_copiloto_licoes.zorvin_copiloto_licoes_pkey
alter table public.zorvin_copiloto_licoes add constraint zorvin_copiloto_licoes_pkey PRIMARY KEY (id);

-- zorvin_devolvidas_na_saida.zorvin_devolvidas_na_saida_pkey
alter table public.zorvin_devolvidas_na_saida add constraint zorvin_devolvidas_na_saida_pkey PRIMARY KEY (id);

-- zorvin_distribuicao.zorvin_distribuicao_pkey
alter table public.zorvin_distribuicao add constraint zorvin_distribuicao_pkey PRIMARY KEY (departamento_id);

-- zorvin_distribuicoes.zorvin_distribuicoes_pkey
alter table public.zorvin_distribuicoes add constraint zorvin_distribuicoes_pkey PRIMARY KEY (id);

-- zorvin_etapas.zorvin_etapas_pkey
alter table public.zorvin_etapas add constraint zorvin_etapas_pkey PRIMARY KEY (id);

-- zorvin_etiqueta_palavras.zorvin_etiqueta_palavras_pkey
alter table public.zorvin_etiqueta_palavras add constraint zorvin_etiqueta_palavras_pkey PRIMARY KEY (palavra);

-- zorvin_etiquetas_marca.zorvin_etiquetas_marca_pkey
alter table public.zorvin_etiquetas_marca add constraint zorvin_etiquetas_marca_pkey PRIMARY KEY (id);

-- zorvin_faxina_retomada.zorvin_faxina_retomada_pkey
alter table public.zorvin_faxina_retomada add constraint zorvin_faxina_retomada_pkey PRIMARY KEY (departamento_id);

-- zorvin_feriados.zorvin_feriados_pkey
alter table public.zorvin_feriados add constraint zorvin_feriados_pkey PRIMARY KEY (dia);

-- zorvin_fora_do_horario.zorvin_fora_do_horario_pkey
alter table public.zorvin_fora_do_horario add constraint zorvin_fora_do_horario_pkey PRIMARY KEY (departamento_id);

-- zorvin_funis.zorvin_funis_pkey
alter table public.zorvin_funis add constraint zorvin_funis_pkey PRIMARY KEY (id);

-- zorvin_movimentos.zorvin_movimentos_pkey
alter table public.zorvin_movimentos add constraint zorvin_movimentos_pkey PRIMARY KEY (id);

-- zorvin_palavras.zorvin_palavras_pkey
alter table public.zorvin_palavras add constraint zorvin_palavras_pkey PRIMARY KEY (id);

-- zorvin_quazar_de_dia.zorvin_quazar_de_dia_pkey
alter table public.zorvin_quazar_de_dia add constraint zorvin_quazar_de_dia_pkey PRIMARY KEY (advogado_id);

-- zorvin_quazar_faxina.zorvin_quazar_faxina_pkey
alter table public.zorvin_quazar_faxina add constraint zorvin_quazar_faxina_pkey PRIMARY KEY (id);

-- zorvin_quazar_noturno.zorvin_quazar_noturno_pkey
alter table public.zorvin_quazar_noturno add constraint zorvin_quazar_noturno_pkey PRIMARY KEY (id);

-- zorvin_quazar_responde.zorvin_quazar_responde_pkey
alter table public.zorvin_quazar_responde add constraint zorvin_quazar_responde_pkey PRIMARY KEY (departamento_id);

-- zorvin_quazar_voz.zorvin_quazar_voz_pkey
alter table public.zorvin_quazar_voz add constraint zorvin_quazar_voz_pkey PRIMARY KEY (id);

-- zorvin_respostas_automaticas.zorvin_respostas_automaticas_pkey
alter table public.zorvin_respostas_automaticas add constraint zorvin_respostas_automaticas_pkey PRIMARY KEY (id);

-- zorvin_rodizio.zorvin_rodizio_pkey
alter table public.zorvin_rodizio add constraint zorvin_rodizio_pkey PRIMARY KEY (usuario_id);

-- zorvin_sementes.zorvin_sementes_pkey
alter table public.zorvin_sementes add constraint zorvin_sementes_pkey PRIMARY KEY (chave);

-- zorvin_sugestoes.zorvin_sugestoes_pkey
alter table public.zorvin_sugestoes add constraint zorvin_sugestoes_pkey PRIMARY KEY (id);

-- zorvin_tarefas.zorvin_tarefas_pkey
alter table public.zorvin_tarefas add constraint zorvin_tarefas_pkey PRIMARY KEY (id);

-- zorvin_tratamentos.zorvin_tratamentos_pkey
alter table public.zorvin_tratamentos add constraint zorvin_tratamentos_pkey PRIMARY KEY (id);

-- zorvin_uso_da_ia.zorvin_uso_da_ia_pkey
alter table public.zorvin_uso_da_ia add constraint zorvin_uso_da_ia_pkey PRIMARY KEY (id);

-- advogados.advogados_instancia_key
alter table public.advogados add constraint advogados_instancia_key UNIQUE (instancia);

-- contatos.contatos_numero_key
alter table public.contatos add constraint contatos_numero_key UNIQUE (numero);

-- conversas.conversas_advogado_id_contato_id_key
alter table public.conversas add constraint conversas_advogado_id_contato_id_key UNIQUE (advogado_id, contato_id);

-- departamentos.departamentos_slug_key
alter table public.departamentos add constraint departamentos_slug_key UNIQUE (slug);

-- figurinhas_favoritas.figurinhas_favoritas_midia_url_key
alter table public.figurinhas_favoritas add constraint figurinhas_favoritas_midia_url_key UNIQUE (midia_url);

-- usuarios.usuarios_login_key
alter table public.usuarios add constraint usuarios_login_key UNIQUE (login);

-- zorvin_acompanhamentos_feitos.zorvin_acompanhamentos_feitos_cartao_id_acompanhamento_id_d_key
alter table public.zorvin_acompanhamentos_feitos add constraint zorvin_acompanhamentos_feitos_cartao_id_acompanhamento_id_d_key UNIQUE (cartao_id, acompanhamento_id, desde);

-- zorvin_atencao_avisos.zorvin_atencao_avisos_conversa_id_cliente_id_motivo_referen_key
alter table public.zorvin_atencao_avisos add constraint zorvin_atencao_avisos_conversa_id_cliente_id_motivo_referen_key UNIQUE (conversa_id, cliente_id, motivo, referencia);

-- zorvin_atendimentos.zorvin_atendimentos_protocolo_key
alter table public.zorvin_atendimentos add constraint zorvin_atendimentos_protocolo_key UNIQUE (protocolo);

-- zorvin_distribuicoes.zorvin_distribuicoes_conversa_id_key
alter table public.zorvin_distribuicoes add constraint zorvin_distribuicoes_conversa_id_key UNIQUE (conversa_id);

-- zorvin_quazar_faxina.zorvin_quazar_faxina_conversa_id_cliente_ate_id_key
alter table public.zorvin_quazar_faxina add constraint zorvin_quazar_faxina_conversa_id_cliente_ate_id_key UNIQUE (conversa_id, cliente_ate_id);

-- zorvin_quazar_noturno.zorvin_quazar_noturno_conversa_id_cliente_ate_id_key
alter table public.zorvin_quazar_noturno add constraint zorvin_quazar_noturno_conversa_id_cliente_ate_id_key UNIQUE (conversa_id, cliente_ate_id);

-- zorvin_respostas_automaticas.zorvin_respostas_automaticas_conversa_id_ate_key
alter table public.zorvin_respostas_automaticas add constraint zorvin_respostas_automaticas_conversa_id_ate_key UNIQUE (conversa_id, ate);

-- conversas.conversas_situacao_check
alter table public.conversas add constraint conversas_situacao_check CHECK ((situacao = ANY (ARRAY['aguardando'::text, 'aberto'::text, 'finalizado'::text])));

-- fila_envio.fila_envio_status_check
alter table public.fila_envio add constraint fila_envio_status_check CHECK ((status = ANY (ARRAY['pendente'::text, 'enviando'::text, 'enviada'::text, 'erro'::text, 'descartada'::text, 'cancelada'::text])));

-- fila_envio.fila_envio_sugestao_quazar_valida
alter table public.fila_envio add constraint fila_envio_sugestao_quazar_valida CHECK (((sugestao_quazar IS NULL) OR (sugestao_quazar = ANY (ARRAY['igual'::text, 'editada'::text, 'melhorada'::text]))));

-- mensagens.mensagens_origem_check
alter table public.mensagens add constraint mensagens_origem_check CHECK ((origem = ANY (ARRAY['contato'::text, 'advogado'::text])));

-- mensagens.mensagens_status_check
alter table public.mensagens add constraint mensagens_status_check CHECK ((status = ANY (ARRAY['recebida'::text, 'enviada'::text, 'entregue'::text, 'lida'::text, 'erro'::text])));

-- mensagens.mensagens_sugestao_quazar_valida
alter table public.mensagens add constraint mensagens_sugestao_quazar_valida CHECK (((sugestao_quazar IS NULL) OR (sugestao_quazar = ANY (ARRAY['igual'::text, 'editada'::text, 'melhorada'::text]))));

-- mensagens.mensagens_tipo_check
alter table public.mensagens add constraint mensagens_tipo_check CHECK ((tipo = ANY (ARRAY['texto'::text, 'imagem'::text, 'audio'::text, 'video'::text, 'documento'::text, 'figurinha'::text, 'outro'::text])));

-- mensagens_rapidas.mensagens_rapidas_midia_junta
alter table public.mensagens_rapidas add constraint mensagens_rapidas_midia_junta CHECK (((midia_url IS NULL) = (midia_tipo IS NULL)));

-- mensagens_rapidas.mensagens_rapidas_midia_tipo_conhecido
alter table public.mensagens_rapidas add constraint mensagens_rapidas_midia_tipo_conhecido CHECK (((midia_tipo IS NULL) OR (midia_tipo = ANY (ARRAY['video'::text, 'imagem'::text, 'documento'::text, 'audio'::text]))));

-- notas.notas_midia_junta
alter table public.notas add constraint notas_midia_junta CHECK (((midia_url IS NULL) = (midia_tipo IS NULL)));

-- notas.notas_midia_tipo_conhecido
alter table public.notas add constraint notas_midia_tipo_conhecido CHECK (((midia_tipo IS NULL) OR (midia_tipo = ANY (ARRAY['imagem'::text, 'video'::text, 'audio'::text, 'documento'::text]))));

-- zorvin_acompanhamentos.zorvin_acompanhamentos_dias_check
alter table public.zorvin_acompanhamentos add constraint zorvin_acompanhamentos_dias_check CHECK (((dias >= 1) AND (dias <= 60)));

-- zorvin_acompanhamentos.zorvin_acompanhamentos_texto_check
alter table public.zorvin_acompanhamentos add constraint zorvin_acompanhamentos_texto_check CHECK (((length(btrim(texto)) >= 1) AND (length(btrim(texto)) <= 1000)));

-- zorvin_atencao_avisos.zorvin_atencao_avisos_motivo_check
alter table public.zorvin_atencao_avisos add constraint zorvin_atencao_avisos_motivo_check CHECK ((motivo = ANY (ARRAY['os'::text, 'blindagem'::text])));

-- zorvin_atencao_marca.zorvin_atencao_marca_id_check
alter table public.zorvin_atencao_marca add constraint zorvin_atencao_marca_id_check CHECK (id);

-- zorvin_atencao_tarefas.zorvin_atencao_tarefas_motivo_check
alter table public.zorvin_atencao_tarefas add constraint zorvin_atencao_tarefas_motivo_check CHECK ((motivo = ANY (ARRAY['os'::text, 'blindagem'::text])));

-- zorvin_atendimentos.zorvin_atendimentos_origem_check
alter table public.zorvin_atendimentos add constraint zorvin_atendimentos_origem_check CHECK ((origem = ANY (ARRAY['cliente'::text, 'equipe'::text, 'reabertura'::text])));

-- zorvin_aviso_de_espera.zorvin_aviso_de_espera_minutos_check
alter table public.zorvin_aviso_de_espera add constraint zorvin_aviso_de_espera_minutos_check CHECK (((minutos >= 5) AND (minutos <= 480)));

-- zorvin_cartoes.zorvin_cartoes_ia_motivo_tamanho
alter table public.zorvin_cartoes add constraint zorvin_cartoes_ia_motivo_tamanho CHECK (((ia_motivo IS NULL) OR (length(ia_motivo) <= 300)));

-- zorvin_copiloto.zorvin_copiloto_id_check
alter table public.zorvin_copiloto add constraint zorvin_copiloto_id_check CHECK (id);

-- zorvin_copiloto.zorvin_copiloto_instrucoes_check
alter table public.zorvin_copiloto add constraint zorvin_copiloto_instrucoes_check CHECK ((length(instrucoes) <= 8000));

-- zorvin_copiloto.zorvin_copiloto_nome_do_escritorio_check
alter table public.zorvin_copiloto add constraint zorvin_copiloto_nome_do_escritorio_check CHECK (((nome_do_escritorio IS NULL) OR (length(nome_do_escritorio) <= 120)));

-- zorvin_copiloto_aprendido.zorvin_copiloto_aprendido_escopo
alter table public.zorvin_copiloto_aprendido add constraint zorvin_copiloto_aprendido_escopo CHECK ((((escopo = 'telefone'::text) AND (advogado_id IS NOT NULL) AND (departamento_id IS NULL)) OR ((escopo = 'departamento'::text) AND (departamento_id IS NOT NULL) AND (advogado_id IS NULL))));

-- zorvin_copiloto_aprendido.zorvin_copiloto_aprendido_escopo_check
alter table public.zorvin_copiloto_aprendido add constraint zorvin_copiloto_aprendido_escopo_check CHECK ((escopo = ANY (ARRAY['telefone'::text, 'departamento'::text])));

-- zorvin_copiloto_aprendido.zorvin_copiloto_aprendido_mensagens_lidas_check
alter table public.zorvin_copiloto_aprendido add constraint zorvin_copiloto_aprendido_mensagens_lidas_check CHECK ((mensagens_lidas >= 0));

-- zorvin_copiloto_aprendido.zorvin_copiloto_aprendido_ponto
alter table public.zorvin_copiloto_aprendido add constraint zorvin_copiloto_aprendido_ponto CHECK (((leu_ate IS NULL) = (leu_ate_id IS NULL)));

-- zorvin_copiloto_aprendido.zorvin_copiloto_aprendido_texto_check
alter table public.zorvin_copiloto_aprendido add constraint zorvin_copiloto_aprendido_texto_check CHECK ((length(texto) <= 8000));

-- zorvin_copiloto_licoes.zorvin_copiloto_licoes_pedido_check
alter table public.zorvin_copiloto_licoes add constraint zorvin_copiloto_licoes_pedido_check CHECK (((pedido IS NULL) OR (length(pedido) <= 500)));

-- zorvin_copiloto_licoes.zorvin_copiloto_licoes_texto_check
alter table public.zorvin_copiloto_licoes add constraint zorvin_copiloto_licoes_texto_check CHECK (((length(btrim(texto)) >= 1) AND (length(btrim(texto)) <= 500)));

-- zorvin_devolvidas_na_saida.zorvin_devolvidas_uma_coisa_so
alter table public.zorvin_devolvidas_na_saida add constraint zorvin_devolvidas_uma_coisa_so CHECK (((conversa_id IS NULL) <> (tarefa_id IS NULL)));

-- zorvin_etapas.zorvin_etapas_descricao_tamanho
alter table public.zorvin_etapas add constraint zorvin_etapas_descricao_tamanho CHECK (((descricao IS NULL) OR (length(descricao) <= 500)));

-- zorvin_etapas.zorvin_etapas_nome_check
alter table public.zorvin_etapas add constraint zorvin_etapas_nome_check CHECK (((length(btrim(nome)) >= 1) AND (length(btrim(nome)) <= 60)));

-- zorvin_etiqueta_palavras.zorvin_etiqueta_palavras_check
alter table public.zorvin_etiqueta_palavras add constraint zorvin_etiqueta_palavras_check CHECK ((lower(forma) = palavra));

-- zorvin_etiqueta_palavras.zorvin_etiqueta_palavras_palavra_check
alter table public.zorvin_etiqueta_palavras add constraint zorvin_etiqueta_palavras_palavra_check CHECK (((palavra = lower(palavra)) AND (palavra ~ '^[[:alpha:]]+$'::text)));

-- zorvin_etiquetas_marca.zorvin_etiquetas_marca_id_check
alter table public.zorvin_etiquetas_marca add constraint zorvin_etiquetas_marca_id_check CHECK (id);

-- zorvin_feriados.zorvin_feriados_nome_check
alter table public.zorvin_feriados add constraint zorvin_feriados_nome_check CHECK ((length(nome) <= 80));

-- zorvin_fora_do_horario.zorvin_fora_do_horario_quazar_check
alter table public.zorvin_fora_do_horario add constraint zorvin_fora_do_horario_quazar_check CHECK ((quazar = ANY (ARRAY['desligado'::text, 'ensaio'::text, 'valendo'::text])));

-- zorvin_fora_do_horario.zorvin_fora_do_horario_texto_check
alter table public.zorvin_fora_do_horario add constraint zorvin_fora_do_horario_texto_check CHECK ((length(texto) <= 1000));

-- zorvin_palavras.zorvin_palavras_genero_check
alter table public.zorvin_palavras add constraint zorvin_palavras_genero_check CHECK ((genero = ANY (ARRAY['m'::text, 'f'::text])));

-- zorvin_palavras.zorvin_palavras_id_check
alter table public.zorvin_palavras add constraint zorvin_palavras_id_check CHECK (id);

-- zorvin_quazar_de_dia.zorvin_quazar_de_dia_modo_valido
alter table public.zorvin_quazar_de_dia add constraint zorvin_quazar_de_dia_modo_valido CHECK ((modo = ANY (ARRAY['desligado'::text, 'ensaio'::text, 'valendo'::text])));

-- zorvin_quazar_faxina.zorvin_quazar_faxina_motivo_check
alter table public.zorvin_quazar_faxina add constraint zorvin_quazar_faxina_motivo_check CHECK (((motivo IS NULL) OR (length(motivo) <= 400)));

-- zorvin_quazar_faxina.zorvin_quazar_faxina_nome_para_saudar_check
alter table public.zorvin_quazar_faxina add constraint zorvin_quazar_faxina_nome_para_saudar_check CHECK (((nome_para_saudar IS NULL) OR (length(nome_para_saudar) <= 40)));

-- zorvin_quazar_faxina.zorvin_quazar_faxina_resposta_check
alter table public.zorvin_quazar_faxina add constraint zorvin_quazar_faxina_resposta_check CHECK ((resposta = ANY (ARRAY['pensando'::text, 'na_fila'::text, 'calada'::text, 'saiu'::text, 'finalizou'::text, 'nao_saiu'::text])));

-- zorvin_quazar_faxina.zorvin_quazar_faxina_resposta_resumo_check
alter table public.zorvin_quazar_faxina add constraint zorvin_quazar_faxina_resposta_resumo_check CHECK ((length(resposta_resumo) <= 1000));

-- zorvin_quazar_faxina.zorvin_quazar_faxina_status_check
alter table public.zorvin_quazar_faxina add constraint zorvin_quazar_faxina_status_check CHECK ((status = ANY (ARRAY['pensando'::text, 'pendente'::text, 'retomar'::text, 'retomada'::text, 'finalizada'::text, 'superada'::text, 'erro'::text])));

-- zorvin_quazar_noturno.zorvin_quazar_noturno_avaliacao_check
alter table public.zorvin_quazar_noturno add constraint zorvin_quazar_noturno_avaliacao_check CHECK ((avaliacao = ANY (ARRAY['boa'::text, 'ruim'::text])));

-- zorvin_quazar_noturno.zorvin_quazar_noturno_comentario_check
alter table public.zorvin_quazar_noturno add constraint zorvin_quazar_noturno_comentario_check CHECK ((length(comentario) <= 500));

-- zorvin_quazar_noturno.zorvin_quazar_noturno_contexto_check
alter table public.zorvin_quazar_noturno add constraint zorvin_quazar_noturno_contexto_check CHECK (((contexto IS NULL) OR (length(contexto) <= 300)));

-- zorvin_quazar_noturno.zorvin_quazar_noturno_erro_check
alter table public.zorvin_quazar_noturno add constraint zorvin_quazar_noturno_erro_check CHECK ((length(erro) <= 500));

-- zorvin_quazar_noturno.zorvin_quazar_noturno_modo_check
alter table public.zorvin_quazar_noturno add constraint zorvin_quazar_noturno_modo_check CHECK ((modo = ANY (ARRAY['ensaio'::text, 'valendo'::text])));

-- zorvin_quazar_noturno.zorvin_quazar_noturno_motivo_check
alter table public.zorvin_quazar_noturno add constraint zorvin_quazar_noturno_motivo_check CHECK ((length(motivo) <= 500));

-- zorvin_quazar_noturno.zorvin_quazar_noturno_periodo_check
alter table public.zorvin_quazar_noturno add constraint zorvin_quazar_noturno_periodo_check CHECK ((periodo = ANY (ARRAY['noite'::text, 'dia'::text])));

-- zorvin_quazar_noturno.zorvin_quazar_noturno_resumo_check
alter table public.zorvin_quazar_noturno add constraint zorvin_quazar_noturno_resumo_check CHECK ((length(resumo) <= 1000));

-- zorvin_quazar_noturno.zorvin_quazar_noturno_status_check
alter table public.zorvin_quazar_noturno add constraint zorvin_quazar_noturno_status_check CHECK ((status = ANY (ARRAY['pensando'::text, 'pronta'::text, 'calada'::text, 'falhou'::text, 'enviada'::text])));

-- zorvin_quazar_noturno.zorvin_quazar_noturno_texto_check
alter table public.zorvin_quazar_noturno add constraint zorvin_quazar_noturno_texto_check CHECK ((length(texto) <= 4000));

-- zorvin_quazar_voz.zorvin_quazar_voz_descricao_check
alter table public.zorvin_quazar_voz add constraint zorvin_quazar_voz_descricao_check CHECK (((descricao IS NULL) OR (length(descricao) <= 1000)));

-- zorvin_quazar_voz.zorvin_quazar_voz_id_check
alter table public.zorvin_quazar_voz add constraint zorvin_quazar_voz_id_check CHECK (id);

-- zorvin_quazar_voz.zorvin_quazar_voz_nome_check
alter table public.zorvin_quazar_voz add constraint zorvin_quazar_voz_nome_check CHECK (((length(nome) >= 1) AND (length(nome) <= 100)));

-- zorvin_quazar_voz.zorvin_quazar_voz_voz_id_check
alter table public.zorvin_quazar_voz add constraint zorvin_quazar_voz_voz_id_check CHECK (((length(voz_id) >= 1) AND (length(voz_id) <= 100)));

-- zorvin_respostas_automaticas.zorvin_respostas_automaticas_status_check
alter table public.zorvin_respostas_automaticas add constraint zorvin_respostas_automaticas_status_check CHECK ((status = ANY (ARRAY['enviando'::text, 'enviada'::text, 'erro'::text])));

-- zorvin_sugestoes.zorvin_sugestoes_tipo_valido
alter table public.zorvin_sugestoes add constraint zorvin_sugestoes_tipo_valido CHECK ((tipo = ANY (ARRAY['sugerir'::text, 'ajustar'::text, 'melhorar'::text])));

-- zorvin_tarefas.zorvin_tarefas_mensagem_tamanho
alter table public.zorvin_tarefas add constraint zorvin_tarefas_mensagem_tamanho CHECK (((mensagem IS NULL) OR (length(mensagem) <= 2000)));

-- zorvin_tarefas.zorvin_tarefas_texto_check
alter table public.zorvin_tarefas add constraint zorvin_tarefas_texto_check CHECK (((length(btrim(texto)) >= 1) AND (length(btrim(texto)) <= 500)));

-- zorvin_tratamentos.zorvin_tratamentos_observacao_tamanho
alter table public.zorvin_tratamentos add constraint zorvin_tratamentos_observacao_tamanho CHECK (((observacao IS NULL) OR (char_length(observacao) <= 500)));

-- zorvin_tratamentos.zorvin_tratamentos_sugestao_ia_forma
alter table public.zorvin_tratamentos add constraint zorvin_tratamentos_sugestao_ia_forma CHECK (((sugestao_ia IS NULL) OR ((jsonb_typeof(sugestao_ia) = 'object'::text) AND (length((sugestao_ia)::text) <= 2000))));

-- zorvin_uso_da_ia.zorvin_uso_da_ia_cache_escrita_1h_check
alter table public.zorvin_uso_da_ia add constraint zorvin_uso_da_ia_cache_escrita_1h_check CHECK ((cache_escrita_1h >= 0));

-- zorvin_uso_da_ia.zorvin_uso_da_ia_cache_escrita_5m_check
alter table public.zorvin_uso_da_ia add constraint zorvin_uso_da_ia_cache_escrita_5m_check CHECK ((cache_escrita_5m >= 0));

-- zorvin_uso_da_ia.zorvin_uso_da_ia_cache_lida_check
alter table public.zorvin_uso_da_ia add constraint zorvin_uso_da_ia_cache_lida_check CHECK ((cache_lida >= 0));

-- zorvin_uso_da_ia.zorvin_uso_da_ia_entrada_check
alter table public.zorvin_uso_da_ia add constraint zorvin_uso_da_ia_entrada_check CHECK ((entrada >= 0));

-- zorvin_uso_da_ia.zorvin_uso_da_ia_modelo_check
alter table public.zorvin_uso_da_ia add constraint zorvin_uso_da_ia_modelo_check CHECK ((length(modelo) <= 80));

-- zorvin_uso_da_ia.zorvin_uso_da_ia_rota_check
alter table public.zorvin_uso_da_ia add constraint zorvin_uso_da_ia_rota_check CHECK ((length(rota) <= 40));

-- zorvin_uso_da_ia.zorvin_uso_da_ia_saida_check
alter table public.zorvin_uso_da_ia add constraint zorvin_uso_da_ia_saida_check CHECK ((saida >= 0));

-- equipe
create view public.equipe with (security_invoker=false) as
 SELECT id,
    nome,
    foto_url,
    ativo
   FROM usuarios;

-- painel_mensagens
create view public.painel_mensagens with (security_invoker=true) as
 WITH pessoa_por_nome AS (
         SELECT lower(btrim(usuarios.nome)) AS chave,
            (array_agg(usuarios.id))[1] AS id
           FROM usuarios
          WHERE (COALESCE(btrim(usuarios.nome), ''::text) <> ''::text)
          GROUP BY (lower(btrim(usuarios.nome)))
         HAVING (count(*) = 1)
        ), id_pelo_rotulo AS (
         SELECT lower(btrim(mensagens.enviado_por)) AS chave,
            (array_agg(mensagens.enviado_por_id))[1] AS id
           FROM mensagens
          WHERE ((mensagens.origem = 'advogado'::text) AND (mensagens.enviado_por_id IS NOT NULL) AND (COALESCE(btrim(mensagens.enviado_por), ''::text) <> ''::text))
          GROUP BY (lower(btrim(mensagens.enviado_por)))
         HAVING (count(DISTINCT mensagens.enviado_por_id) = 1)
        )
 SELECT m.id,
    m.conversa_id,
    c.advogado_id,
    m.criado_em,
    m.origem,
    COALESCE(NULLIF(btrim(m.enviado_por), ''::text), '(sem nome)'::text) AS rotulo,
    COALESCE(m.enviado_por_id, ir.id, irn.id, dp.usuario_id, pn.id) AS quem_id,
    COALESCE(NULLIF(btrim(dp.nome_novo), ''::text), NULLIF(btrim(m.enviado_por), ''::text)) AS quem_nome,
    (COALESCE(NULLIF(btrim(m.enviado_por), ''::text), '(sem nome)'::text) = 'WhatsApp'::text) AS e_aparelho,
    ((dp.e_pessoa IS NOT NULL) AND (dp.e_pessoa = false) AND (m.enviado_por_id IS NULL)) AS e_rotulo
   FROM (((((mensagens m
     JOIN conversas c ON ((c.id = m.conversa_id)))
     LEFT JOIN atendentes_de_para dp ON ((lower(btrim(dp.nome_antigo)) = lower(COALESCE(NULLIF(btrim(m.enviado_por), ''::text), '(sem nome)'::text)))))
     LEFT JOIN id_pelo_rotulo ir ON ((ir.chave = lower(COALESCE(NULLIF(btrim(m.enviado_por), ''::text), '(sem nome)'::text)))))
     LEFT JOIN id_pelo_rotulo irn ON ((irn.chave = lower(btrim(dp.nome_novo)))))
     LEFT JOIN pessoa_por_nome pn ON ((pn.chave = lower(btrim(COALESCE(NULLIF(btrim(dp.nome_novo), ''::text), COALESCE(NULLIF(btrim(m.enviado_por), ''::text), '(sem nome)'::text)))))))
  WHERE (NOT COALESCE(c.arquivada, false));

-- advogados_departamento_idx
CREATE INDEX advogados_departamento_idx ON public.advogados USING btree (departamento_id);

-- alteracoes_contato_idx
CREATE INDEX alteracoes_contato_idx ON public.alteracoes USING btree (contato_id, criado_em DESC);

-- alteracoes_conversa_idx
CREATE INDEX alteracoes_conversa_idx ON public.alteracoes USING btree (conversa_id, criado_em DESC);

-- contatos_busca_idx
CREATE INDEX contatos_busca_idx ON public.contatos USING gin (busca extensions.gin_trgm_ops);

-- conversas_esperando
CREATE INDEX conversas_esperando ON public.conversas USING btree (advogado_id, esperando_desde) WHERE (esperando_desde IS NOT NULL);

-- conversas_frente_idx
CREATE INDEX conversas_frente_idx ON public.conversas USING btree (frente);

-- conversas_nao_lidas_por_telefone
CREATE INDEX conversas_nao_lidas_por_telefone ON public.conversas USING btree (advogado_id) WHERE (nao_lidas > 0);

-- conversas_responsavel_idx
CREATE INDEX conversas_responsavel_idx ON public.conversas USING btree (advogado_id, responsavel_id) WHERE (responsavel_id IS NOT NULL);

-- conversas_situacao
CREATE INDEX conversas_situacao ON public.conversas USING btree (advogado_id, situacao);

-- eventos_pendentes
CREATE INDEX eventos_pendentes ON public.eventos_recebidos USING btree (recebido_em) WHERE (processado_em IS NULL);

-- fila_agendadas_da_conversa
CREATE INDEX fila_agendadas_da_conversa ON public.fila_envio USING btree (conversa_id, agendada_para) WHERE ((status = 'pendente'::text) AND (agendada_para IS NOT NULL));

-- fila_envio_aviso_unico
CREATE UNIQUE INDEX fila_envio_aviso_unico ON public.fila_envio USING btree (aviso_vantoro_id) WHERE (aviso_vantoro_id IS NOT NULL);

-- fila_envio_enviando
CREATE INDEX fila_envio_enviando ON public.fila_envio USING btree (enviando_em) WHERE (status = 'enviando'::text);

-- fila_envio_erro_da_conversa
CREATE INDEX fila_envio_erro_da_conversa ON public.fila_envio USING btree (conversa_id, criado_em) WHERE (status = 'erro'::text);

-- fila_pendentes_prontos
CREATE INDEX fila_pendentes_prontos ON public.fila_envio USING btree (tentar_em) WHERE (status = 'pendente'::text);

-- idx_conversas_atividade
CREATE INDEX idx_conversas_atividade ON public.conversas USING btree (advogado_id, ultima_atividade DESC);

-- idx_fila_pendente
CREATE INDEX idx_fila_pendente ON public.fila_envio USING btree (status, criado_em) WHERE (status = 'pendente'::text);

-- idx_mensagens_conversa
CREATE INDEX idx_mensagens_conversa ON public.mensagens USING btree (conversa_id, criado_em);

-- mensagens_audio_por_transcrever
CREATE INDEX mensagens_audio_por_transcrever ON public.mensagens USING btree (criado_em DESC) WHERE ((tipo = 'audio'::text) AND (transcricao IS NULL) AND (transcrita_em IS NULL));

-- mensagens_busca_idx
CREATE INDEX mensagens_busca_idx ON public.mensagens USING gin (zorvin_sem_acento(texto) extensions.gin_trgm_ops);

-- mensagens_conversa_criado_idx
CREATE INDEX mensagens_conversa_criado_idx ON public.mensagens USING btree (conversa_id, criado_em DESC);

-- mensagens_conversa_id_uazapi_key
CREATE UNIQUE INDEX mensagens_conversa_id_uazapi_key ON public.mensagens USING btree (conversa_id, id_uazapi);

-- mensagens_conversa_tempo
CREATE INDEX mensagens_conversa_tempo ON public.mensagens USING btree (conversa_id, criado_em);

-- mensagens_criado_em
CREATE INDEX mensagens_criado_em ON public.mensagens USING btree (criado_em);

-- mensagens_enviado_por_id_idx
CREATE INDEX mensagens_enviado_por_id_idx ON public.mensagens USING btree (enviado_por_id, criado_em DESC);

-- mensagens_quem_conversa
CREATE INDEX mensagens_quem_conversa ON public.mensagens USING btree (enviado_por_id, conversa_id) WHERE (enviado_por_id IS NOT NULL);

-- mensagens_quem_conversa_nome
CREATE INDEX mensagens_quem_conversa_nome ON public.mensagens USING btree (zorvin_sem_acento(enviado_por), conversa_id) WHERE ((enviado_por_id IS NULL) AND (enviado_por IS NOT NULL));

-- mensagens_rotulo_identificado
CREATE INDEX mensagens_rotulo_identificado ON public.mensagens USING btree (enviado_por, enviado_por_id) WHERE ((origem = 'advogado'::text) AND (enviado_por_id IS NOT NULL));

-- mensagens_sugestao_quazar_idx
CREATE INDEX mensagens_sugestao_quazar_idx ON public.mensagens USING btree (criado_em) WHERE (sugestao_quazar IS NOT NULL);

-- mensagens_transcricao_busca_idx
CREATE INDEX mensagens_transcricao_busca_idx ON public.mensagens USING gin (zorvin_sem_acento(transcricao) extensions.gin_trgm_ops) WHERE (transcricao IS NOT NULL);

-- notas_atualizado_idx
CREATE INDEX notas_atualizado_idx ON public.notas USING btree (atualizado_em DESC);

-- notas_processo_idx
CREATE INDEX notas_processo_idx ON public.notas USING btree (processo_id) WHERE (processo_id IS NOT NULL);

-- permissoes_usuario_idx
CREATE INDEX permissoes_usuario_idx ON public.permissoes USING btree (usuario_id);

-- tags_automatica_uma
CREATE UNIQUE INDEX tags_automatica_uma ON public.tags USING btree (automatica) WHERE (automatica IS NOT NULL);

-- zorvin_acompanhamentos_feitos_do_dia
CREATE INDEX zorvin_acompanhamentos_feitos_do_dia ON public.zorvin_acompanhamentos_feitos USING btree (criado_em) WHERE (pulado IS NULL);

-- zorvin_acompanhamentos_feitos_tarefa
CREATE INDEX zorvin_acompanhamentos_feitos_tarefa ON public.zorvin_acompanhamentos_feitos USING btree (tarefa_id) WHERE (tarefa_id IS NOT NULL);

-- zorvin_acompanhamentos_um_por_dia
CREATE UNIQUE INDEX zorvin_acompanhamentos_um_por_dia ON public.zorvin_acompanhamentos USING btree (etapa_id, dias);

-- zorvin_assuntos_nome_ativo
CREATE UNIQUE INDEX zorvin_assuntos_nome_ativo ON public.zorvin_assuntos USING btree (lower(nome)) WHERE ativo;

-- zorvin_atencao_tarefas_do_dia
CREATE INDEX zorvin_atencao_tarefas_do_dia ON public.zorvin_atencao_tarefas USING btree (criado_em);

-- zorvin_atencao_tarefas_uma_por_pessoa
CREATE UNIQUE INDEX zorvin_atencao_tarefas_uma_por_pessoa ON public.zorvin_atencao_tarefas USING btree (cliente_id, motivo, referencia, para_quem) NULLS NOT DISTINCT;

-- zorvin_atendimentos_aberto
CREATE INDEX zorvin_atendimentos_aberto ON public.zorvin_atendimentos USING btree (aberto_em);

-- zorvin_atendimentos_conversa
CREATE INDEX zorvin_atendimentos_conversa ON public.zorvin_atendimentos USING btree (conversa_id, aberto_em DESC);

-- zorvin_cartoes_etapa
CREATE INDEX zorvin_cartoes_etapa ON public.zorvin_cartoes USING btree (departamento_id, etapa_id, movido_em DESC);

-- zorvin_cartoes_telefone
CREATE INDEX zorvin_cartoes_telefone ON public.zorvin_cartoes USING btree (advogado_id, etapa_id, movido_em DESC) WHERE (advogado_id IS NOT NULL);

-- zorvin_cartoes_um_por_funil
CREATE UNIQUE INDEX zorvin_cartoes_um_por_funil ON public.zorvin_cartoes USING btree (contato_id, departamento_id, advogado_id) NULLS NOT DISTINCT;

-- zorvin_copiloto_aprendido_departamento
CREATE UNIQUE INDEX zorvin_copiloto_aprendido_departamento ON public.zorvin_copiloto_aprendido USING btree (departamento_id) WHERE (escopo = 'departamento'::text);

-- zorvin_copiloto_aprendido_telefone
CREATE UNIQUE INDEX zorvin_copiloto_aprendido_telefone ON public.zorvin_copiloto_aprendido USING btree (advogado_id) WHERE (escopo = 'telefone'::text);

-- zorvin_copiloto_licoes_recentes
CREATE INDEX zorvin_copiloto_licoes_recentes ON public.zorvin_copiloto_licoes USING btree (criada_em DESC);

-- zorvin_devolvidas_por_conversa
CREATE INDEX zorvin_devolvidas_por_conversa ON public.zorvin_devolvidas_na_saida USING btree (conversa_id, id) WHERE (conversa_id IS NOT NULL);

-- zorvin_devolvidas_por_pessoa
CREATE INDEX zorvin_devolvidas_por_pessoa ON public.zorvin_devolvidas_na_saida USING btree (pessoa_id) WHERE (voltou_em IS NULL);

-- zorvin_devolvidas_por_tarefa
CREATE INDEX zorvin_devolvidas_por_tarefa ON public.zorvin_devolvidas_na_saida USING btree (tarefa_id, id) WHERE (tarefa_id IS NOT NULL);

-- zorvin_distribuicoes_pessoa
CREATE INDEX zorvin_distribuicoes_pessoa ON public.zorvin_distribuicoes USING btree (usuario_id, quando DESC);

-- zorvin_distribuicoes_vez
CREATE INDEX zorvin_distribuicoes_vez ON public.zorvin_distribuicoes USING btree (departamento_id, usuario_id, quando DESC);

-- zorvin_etapas_departamento
CREATE INDEX zorvin_etapas_departamento ON public.zorvin_etapas USING btree (departamento_id, ordem);

-- zorvin_etapas_nome_no_funil
CREATE UNIQUE INDEX zorvin_etapas_nome_no_funil ON public.zorvin_etapas USING btree (departamento_id, advogado_id, lower(nome)) NULLS NOT DISTINCT WHERE ativo;

-- zorvin_etapas_telefone
CREATE INDEX zorvin_etapas_telefone ON public.zorvin_etapas USING btree (advogado_id, ordem) WHERE (advogado_id IS NOT NULL);

-- zorvin_funis_um_por_departamento
CREATE UNIQUE INDEX zorvin_funis_um_por_departamento ON public.zorvin_funis USING btree (departamento_id) WHERE (advogado_id IS NULL);

-- zorvin_funis_um_por_telefone
CREATE UNIQUE INDEX zorvin_funis_um_por_telefone ON public.zorvin_funis USING btree (advogado_id) WHERE (advogado_id IS NOT NULL);

-- zorvin_movimentos_chegada
CREATE INDEX zorvin_movimentos_chegada ON public.zorvin_movimentos USING btree (contato_id, departamento_id, para_etapa, quando DESC);

-- zorvin_movimentos_contato
CREATE INDEX zorvin_movimentos_contato ON public.zorvin_movimentos USING btree (contato_id, departamento_id, quando DESC);

-- zorvin_movimentos_periodo
CREATE INDEX zorvin_movimentos_periodo ON public.zorvin_movimentos USING btree (departamento_id, quando);

-- zorvin_quazar_faxina_respondida
CREATE INDEX zorvin_quazar_faxina_respondida ON public.zorvin_quazar_faxina USING btree (advogado_id, respondida_em) WHERE (respondida_em IS NOT NULL);

-- zorvin_quazar_faxina_retomada
CREATE INDEX zorvin_quazar_faxina_retomada ON public.zorvin_quazar_faxina USING btree (advogado_id, retomada_em);

-- zorvin_quazar_faxina_status
CREATE INDEX zorvin_quazar_faxina_status ON public.zorvin_quazar_faxina USING btree (status);

-- zorvin_quazar_noturno_conversa
CREATE INDEX zorvin_quazar_noturno_conversa ON public.zorvin_quazar_noturno USING btree (conversa_id, cliente_ate DESC);

-- zorvin_quazar_noturno_recentes
CREATE INDEX zorvin_quazar_noturno_recentes ON public.zorvin_quazar_noturno USING btree (criada_em DESC);

-- zorvin_sugestoes_quando
CREATE INDEX zorvin_sugestoes_quando ON public.zorvin_sugestoes USING btree (quando);

-- zorvin_tarefas_abertas_por_pessoa
CREATE INDEX zorvin_tarefas_abertas_por_pessoa ON public.zorvin_tarefas USING btree (para_quem, vence_em) WHERE (feita_em IS NULL);

-- zorvin_tarefas_da_conversa
CREATE INDEX zorvin_tarefas_da_conversa ON public.zorvin_tarefas USING btree (conversa_id, vence_em);

-- zorvin_tratamentos_atendimento
CREATE INDEX zorvin_tratamentos_atendimento ON public.zorvin_tratamentos USING btree (atendimento_id);

-- zorvin_tratamentos_conversa
CREATE INDEX zorvin_tratamentos_conversa ON public.zorvin_tratamentos USING btree (conversa_id, quando DESC);

-- zorvin_tratamentos_quando
CREATE INDEX zorvin_tratamentos_quando ON public.zorvin_tratamentos USING btree (quando DESC);

-- zorvin_uso_da_ia_quando
CREATE INDEX zorvin_uso_da_ia_quando ON public.zorvin_uso_da_ia USING btree (quando DESC);

-- advogados.advogados_departamento_id_fkey
alter table public.advogados add constraint advogados_departamento_id_fkey FOREIGN KEY (departamento_id) REFERENCES departamentos(id);

-- conversa_tags.conversa_tags_conversa_id_fkey
alter table public.conversa_tags add constraint conversa_tags_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- conversa_tags.conversa_tags_tag_id_fkey
alter table public.conversa_tags add constraint conversa_tags_tag_id_fkey FOREIGN KEY (tag_id) REFERENCES tags(id) ON DELETE CASCADE;

-- conversas.conversas_advogado_id_fkey
alter table public.conversas add constraint conversas_advogado_id_fkey FOREIGN KEY (advogado_id) REFERENCES advogados(id) ON DELETE CASCADE;

-- conversas.conversas_contato_id_fkey
alter table public.conversas add constraint conversas_contato_id_fkey FOREIGN KEY (contato_id) REFERENCES contatos(id) ON DELETE CASCADE;

-- conversas.conversas_responsavel_fk
alter table public.conversas add constraint conversas_responsavel_fk FOREIGN KEY (responsavel_id) REFERENCES usuarios(id) ON DELETE SET NULL;

-- fila_envio.fila_envio_conversa_id_fkey
alter table public.fila_envio add constraint fila_envio_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- mensagens.mensagens_conversa_id_fkey
alter table public.mensagens add constraint mensagens_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- notas.notas_conversa_id_fkey
alter table public.notas add constraint notas_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- permissoes.permissoes_departamento_id_fkey
alter table public.permissoes add constraint permissoes_departamento_id_fkey FOREIGN KEY (departamento_id) REFERENCES departamentos(id) ON DELETE CASCADE;

-- permissoes.permissoes_telefone_id_fkey
alter table public.permissoes add constraint permissoes_telefone_id_fkey FOREIGN KEY (telefone_id) REFERENCES advogados(id) ON DELETE CASCADE;

-- permissoes.permissoes_usuario_id_fkey
alter table public.permissoes add constraint permissoes_usuario_id_fkey FOREIGN KEY (usuario_id) REFERENCES usuarios(id) ON DELETE CASCADE;

-- usuarios.usuarios_id_fkey
alter table public.usuarios add constraint usuarios_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE;

-- zorvin_acompanhamentos.zorvin_acompanhamentos_etapa_id_fkey
alter table public.zorvin_acompanhamentos add constraint zorvin_acompanhamentos_etapa_id_fkey FOREIGN KEY (etapa_id) REFERENCES zorvin_etapas(id) ON DELETE CASCADE;

-- zorvin_acompanhamentos_feitos.zorvin_acompanhamentos_feitos_acompanhamento_id_fkey
alter table public.zorvin_acompanhamentos_feitos add constraint zorvin_acompanhamentos_feitos_acompanhamento_id_fkey FOREIGN KEY (acompanhamento_id) REFERENCES zorvin_acompanhamentos(id) ON DELETE SET NULL;

-- zorvin_acompanhamentos_feitos.zorvin_acompanhamentos_feitos_cartao_id_fkey
alter table public.zorvin_acompanhamentos_feitos add constraint zorvin_acompanhamentos_feitos_cartao_id_fkey FOREIGN KEY (cartao_id) REFERENCES zorvin_cartoes(id) ON DELETE CASCADE;

-- zorvin_acompanhamentos_feitos.zorvin_acompanhamentos_feitos_tarefa_id_fkey
alter table public.zorvin_acompanhamentos_feitos add constraint zorvin_acompanhamentos_feitos_tarefa_id_fkey FOREIGN KEY (tarefa_id) REFERENCES zorvin_tarefas(id) ON DELETE SET NULL;

-- zorvin_atencao_avisos.zorvin_atencao_avisos_conversa_id_fkey
alter table public.zorvin_atencao_avisos add constraint zorvin_atencao_avisos_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- zorvin_atencao_avisos.zorvin_atencao_avisos_nota_id_fkey
alter table public.zorvin_atencao_avisos add constraint zorvin_atencao_avisos_nota_id_fkey FOREIGN KEY (nota_id) REFERENCES notas(id) ON DELETE SET NULL;

-- zorvin_atencao_chaves.zorvin_atencao_chaves_cliente_id_fkey
alter table public.zorvin_atencao_chaves add constraint zorvin_atencao_chaves_cliente_id_fkey FOREIGN KEY (cliente_id) REFERENCES zorvin_atencao(cliente_id) ON DELETE CASCADE;

-- zorvin_atencao_tarefas.zorvin_atencao_tarefas_conversa_id_fkey
alter table public.zorvin_atencao_tarefas add constraint zorvin_atencao_tarefas_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE SET NULL;

-- zorvin_atencao_tarefas.zorvin_atencao_tarefas_para_quem_fkey
alter table public.zorvin_atencao_tarefas add constraint zorvin_atencao_tarefas_para_quem_fkey FOREIGN KEY (para_quem) REFERENCES usuarios(id) ON DELETE SET NULL;

-- zorvin_atencao_tarefas.zorvin_atencao_tarefas_tarefa_id_fkey
alter table public.zorvin_atencao_tarefas add constraint zorvin_atencao_tarefas_tarefa_id_fkey FOREIGN KEY (tarefa_id) REFERENCES zorvin_tarefas(id) ON DELETE SET NULL;

-- zorvin_atendimentos.zorvin_atendimentos_conversa_id_fkey
alter table public.zorvin_atendimentos add constraint zorvin_atendimentos_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- zorvin_aviso_de_espera.zorvin_aviso_de_espera_departamento_id_fkey
alter table public.zorvin_aviso_de_espera add constraint zorvin_aviso_de_espera_departamento_id_fkey FOREIGN KEY (departamento_id) REFERENCES departamentos(id) ON DELETE CASCADE;

-- zorvin_cartoes.zorvin_cartoes_advogado_id_fkey
alter table public.zorvin_cartoes add constraint zorvin_cartoes_advogado_id_fkey FOREIGN KEY (advogado_id) REFERENCES advogados(id) ON DELETE CASCADE;

-- zorvin_cartoes.zorvin_cartoes_contato_id_fkey
alter table public.zorvin_cartoes add constraint zorvin_cartoes_contato_id_fkey FOREIGN KEY (contato_id) REFERENCES contatos(id) ON DELETE CASCADE;

-- zorvin_cartoes.zorvin_cartoes_departamento_id_fkey
alter table public.zorvin_cartoes add constraint zorvin_cartoes_departamento_id_fkey FOREIGN KEY (departamento_id) REFERENCES departamentos(id) ON DELETE CASCADE;

-- zorvin_cartoes.zorvin_cartoes_etapa_id_fkey
alter table public.zorvin_cartoes add constraint zorvin_cartoes_etapa_id_fkey FOREIGN KEY (etapa_id) REFERENCES zorvin_etapas(id);

-- zorvin_copiloto.zorvin_copiloto_atualizado_por_fkey
alter table public.zorvin_copiloto add constraint zorvin_copiloto_atualizado_por_fkey FOREIGN KEY (atualizado_por) REFERENCES usuarios(id) ON DELETE SET NULL;

-- zorvin_copiloto_aprendido.zorvin_copiloto_aprendido_advogado_id_fkey
alter table public.zorvin_copiloto_aprendido add constraint zorvin_copiloto_aprendido_advogado_id_fkey FOREIGN KEY (advogado_id) REFERENCES advogados(id) ON DELETE CASCADE;

-- zorvin_copiloto_aprendido.zorvin_copiloto_aprendido_departamento_id_fkey
alter table public.zorvin_copiloto_aprendido add constraint zorvin_copiloto_aprendido_departamento_id_fkey FOREIGN KEY (departamento_id) REFERENCES departamentos(id) ON DELETE CASCADE;

-- zorvin_copiloto_aprendido.zorvin_copiloto_aprendido_editado_por_fkey
alter table public.zorvin_copiloto_aprendido add constraint zorvin_copiloto_aprendido_editado_por_fkey FOREIGN KEY (editado_por) REFERENCES usuarios(id) ON DELETE SET NULL;

-- zorvin_copiloto_fontes.zorvin_copiloto_fontes_advogado_id_fkey
alter table public.zorvin_copiloto_fontes add constraint zorvin_copiloto_fontes_advogado_id_fkey FOREIGN KEY (advogado_id) REFERENCES advogados(id) ON DELETE CASCADE;

-- zorvin_copiloto_fontes.zorvin_copiloto_fontes_departamento_id_fkey
alter table public.zorvin_copiloto_fontes add constraint zorvin_copiloto_fontes_departamento_id_fkey FOREIGN KEY (departamento_id) REFERENCES departamentos(id) ON DELETE CASCADE;

-- zorvin_copiloto_licoes.zorvin_copiloto_licoes_conversa_id_fkey
alter table public.zorvin_copiloto_licoes add constraint zorvin_copiloto_licoes_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE SET NULL;

-- zorvin_copiloto_licoes.zorvin_copiloto_licoes_criada_por_fkey
alter table public.zorvin_copiloto_licoes add constraint zorvin_copiloto_licoes_criada_por_fkey FOREIGN KEY (criada_por) REFERENCES usuarios(id) ON DELETE SET NULL;

-- zorvin_copiloto_licoes.zorvin_copiloto_licoes_editada_por_fkey
alter table public.zorvin_copiloto_licoes add constraint zorvin_copiloto_licoes_editada_por_fkey FOREIGN KEY (editada_por) REFERENCES usuarios(id) ON DELETE SET NULL;

-- zorvin_devolvidas_na_saida.zorvin_devolvidas_na_saida_conversa_id_fkey
alter table public.zorvin_devolvidas_na_saida add constraint zorvin_devolvidas_na_saida_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- zorvin_devolvidas_na_saida.zorvin_devolvidas_na_saida_pessoa_id_fkey
alter table public.zorvin_devolvidas_na_saida add constraint zorvin_devolvidas_na_saida_pessoa_id_fkey FOREIGN KEY (pessoa_id) REFERENCES usuarios(id) ON DELETE CASCADE;

-- zorvin_devolvidas_na_saida.zorvin_devolvidas_na_saida_tarefa_id_fkey
alter table public.zorvin_devolvidas_na_saida add constraint zorvin_devolvidas_na_saida_tarefa_id_fkey FOREIGN KEY (tarefa_id) REFERENCES zorvin_tarefas(id) ON DELETE CASCADE;

-- zorvin_distribuicao.zorvin_distribuicao_departamento_id_fkey
alter table public.zorvin_distribuicao add constraint zorvin_distribuicao_departamento_id_fkey FOREIGN KEY (departamento_id) REFERENCES departamentos(id) ON DELETE CASCADE;

-- zorvin_distribuicoes.zorvin_distribuicoes_conversa_id_fkey
alter table public.zorvin_distribuicoes add constraint zorvin_distribuicoes_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- zorvin_distribuicoes.zorvin_distribuicoes_departamento_id_fkey
alter table public.zorvin_distribuicoes add constraint zorvin_distribuicoes_departamento_id_fkey FOREIGN KEY (departamento_id) REFERENCES departamentos(id) ON DELETE SET NULL;

-- zorvin_distribuicoes.zorvin_distribuicoes_usuario_id_fkey
alter table public.zorvin_distribuicoes add constraint zorvin_distribuicoes_usuario_id_fkey FOREIGN KEY (usuario_id) REFERENCES usuarios(id) ON DELETE SET NULL;

-- zorvin_etapas.zorvin_etapas_advogado_id_fkey
alter table public.zorvin_etapas add constraint zorvin_etapas_advogado_id_fkey FOREIGN KEY (advogado_id) REFERENCES advogados(id) ON DELETE CASCADE;

-- zorvin_etapas.zorvin_etapas_departamento_id_fkey
alter table public.zorvin_etapas add constraint zorvin_etapas_departamento_id_fkey FOREIGN KEY (departamento_id) REFERENCES departamentos(id) ON DELETE CASCADE;

-- zorvin_faxina_retomada.zorvin_faxina_retomada_departamento_id_fkey
alter table public.zorvin_faxina_retomada add constraint zorvin_faxina_retomada_departamento_id_fkey FOREIGN KEY (departamento_id) REFERENCES departamentos(id) ON DELETE CASCADE;

-- zorvin_fora_do_horario.zorvin_fora_do_horario_departamento_id_fkey
alter table public.zorvin_fora_do_horario add constraint zorvin_fora_do_horario_departamento_id_fkey FOREIGN KEY (departamento_id) REFERENCES departamentos(id) ON DELETE CASCADE;

-- zorvin_funis.zorvin_funis_advogado_id_fkey
alter table public.zorvin_funis add constraint zorvin_funis_advogado_id_fkey FOREIGN KEY (advogado_id) REFERENCES advogados(id) ON DELETE CASCADE;

-- zorvin_funis.zorvin_funis_departamento_id_fkey
alter table public.zorvin_funis add constraint zorvin_funis_departamento_id_fkey FOREIGN KEY (departamento_id) REFERENCES departamentos(id) ON DELETE CASCADE;

-- zorvin_quazar_de_dia.zorvin_quazar_de_dia_advogado_id_fkey
alter table public.zorvin_quazar_de_dia add constraint zorvin_quazar_de_dia_advogado_id_fkey FOREIGN KEY (advogado_id) REFERENCES advogados(id) ON DELETE CASCADE;

-- zorvin_quazar_faxina.zorvin_quazar_faxina_conversa_id_fkey
alter table public.zorvin_quazar_faxina add constraint zorvin_quazar_faxina_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- zorvin_quazar_noturno.zorvin_quazar_noturno_conversa_id_fkey
alter table public.zorvin_quazar_noturno add constraint zorvin_quazar_noturno_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- zorvin_quazar_responde.zorvin_quazar_responde_departamento_id_fkey
alter table public.zorvin_quazar_responde add constraint zorvin_quazar_responde_departamento_id_fkey FOREIGN KEY (departamento_id) REFERENCES departamentos(id) ON DELETE CASCADE;

-- zorvin_quazar_voz.zorvin_quazar_voz_escolhida_por_fkey
alter table public.zorvin_quazar_voz add constraint zorvin_quazar_voz_escolhida_por_fkey FOREIGN KEY (escolhida_por) REFERENCES usuarios(id) ON DELETE SET NULL;

-- zorvin_respostas_automaticas.zorvin_respostas_automaticas_conversa_id_fkey
alter table public.zorvin_respostas_automaticas add constraint zorvin_respostas_automaticas_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- zorvin_rodizio.zorvin_rodizio_usuario_id_fkey
alter table public.zorvin_rodizio add constraint zorvin_rodizio_usuario_id_fkey FOREIGN KEY (usuario_id) REFERENCES usuarios(id) ON DELETE CASCADE;

-- zorvin_sugestoes.zorvin_sugestoes_conversa_id_fkey
alter table public.zorvin_sugestoes add constraint zorvin_sugestoes_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- zorvin_sugestoes.zorvin_sugestoes_quem_fkey
alter table public.zorvin_sugestoes add constraint zorvin_sugestoes_quem_fkey FOREIGN KEY (quem) REFERENCES usuarios(id) ON DELETE SET NULL;

-- zorvin_tarefas.zorvin_tarefas_conversa_id_fkey
alter table public.zorvin_tarefas add constraint zorvin_tarefas_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- zorvin_tarefas.zorvin_tarefas_para_quem_fkey
alter table public.zorvin_tarefas add constraint zorvin_tarefas_para_quem_fkey FOREIGN KEY (para_quem) REFERENCES usuarios(id) ON DELETE SET NULL;

-- zorvin_tratamentos.zorvin_tratamentos_assunto_id_fkey
alter table public.zorvin_tratamentos add constraint zorvin_tratamentos_assunto_id_fkey FOREIGN KEY (assunto_id) REFERENCES zorvin_assuntos(id);

-- zorvin_tratamentos.zorvin_tratamentos_atendimento_id_fkey
alter table public.zorvin_tratamentos add constraint zorvin_tratamentos_atendimento_id_fkey FOREIGN KEY (atendimento_id) REFERENCES zorvin_atendimentos(id) ON DELETE SET NULL;

-- zorvin_tratamentos.zorvin_tratamentos_conversa_id_fkey
alter table public.zorvin_tratamentos add constraint zorvin_tratamentos_conversa_id_fkey FOREIGN KEY (conversa_id) REFERENCES conversas(id) ON DELETE CASCADE;

-- contatos.zorvin_nome_em_maiusculas
CREATE TRIGGER zorvin_nome_em_maiusculas BEFORE INSERT OR UPDATE ON public.contatos FOR EACH ROW EXECUTE FUNCTION zorvin_nome_em_maiusculas();

-- conversa_tags.zorvin_conversa_tag_automatica_travada
CREATE TRIGGER zorvin_conversa_tag_automatica_travada BEFORE INSERT OR DELETE OR UPDATE ON public.conversa_tags FOR EACH ROW EXECUTE FUNCTION zorvin_conversa_tag_automatica_travada();

-- conversas.zorvin_arquivada_fica_finalizada
CREATE TRIGGER zorvin_arquivada_fica_finalizada BEFORE UPDATE OF arquivada ON public.conversas FOR EACH ROW EXECUTE FUNCTION zorvin_arquivada_fica_finalizada();

-- conversas.zorvin_funil_cliente_novo
CREATE TRIGGER zorvin_funil_cliente_novo AFTER INSERT ON public.conversas FOR EACH ROW EXECUTE FUNCTION zorvin_funil_cliente_novo();

-- conversas.zorvin_situacao_guardada
CREATE TRIGGER zorvin_situacao_guardada BEFORE UPDATE OF situacao, protocolo ON public.conversas FOR EACH ROW EXECUTE FUNCTION zorvin_situacao_guardada();

-- conversas.zorvin_tratada_no_relogio_do_banco
CREATE TRIGGER zorvin_tratada_no_relogio_do_banco BEFORE UPDATE OF tratada_em ON public.conversas FOR EACH ROW EXECUTE FUNCTION zorvin_tratada_no_relogio_do_banco();

-- fila_envio.zorvin_fila_confere_quem_edita
CREATE TRIGGER zorvin_fila_confere_quem_edita BEFORE UPDATE ON public.fila_envio FOR EACH ROW EXECUTE FUNCTION zorvin_fila_confere_quem_edita();

-- mensagens.trg_atualizar_conversa
CREATE TRIGGER trg_atualizar_conversa AFTER INSERT ON public.mensagens FOR EACH ROW EXECUTE FUNCTION atualizar_conversa_apos_mensagem();

-- mensagens.zorvin_espera
CREATE TRIGGER zorvin_espera AFTER INSERT ON public.mensagens FOR EACH ROW EXECUTE FUNCTION zorvin_marcar_espera();

-- mensagens.zorvin_situacao_da_mensagem
CREATE TRIGGER zorvin_situacao_da_mensagem AFTER INSERT ON public.mensagens FOR EACH ROW EXECUTE FUNCTION zorvin_situacao_da_mensagem();

-- notas.notas_carimbar
CREATE TRIGGER notas_carimbar BEFORE UPDATE ON public.notas FOR EACH ROW EXECUTE FUNCTION notas_carimbar_atualizado_em();

-- tags.zorvin_etiqueta_automatica_travada
CREATE TRIGGER zorvin_etiqueta_automatica_travada BEFORE INSERT OR DELETE OR UPDATE ON public.tags FOR EACH ROW EXECUTE FUNCTION zorvin_etiqueta_automatica_travada();

-- tags.zorvin_etiqueta_nome_padrao
CREATE TRIGGER zorvin_etiqueta_nome_padrao BEFORE INSERT OR UPDATE ON public.tags FOR EACH ROW EXECUTE FUNCTION zorvin_etiqueta_nome_padrao();

-- users.zorvin_usuario_novo
CREATE TRIGGER zorvin_usuario_novo AFTER INSERT ON auth.users FOR EACH ROW EXECUTE FUNCTION zorvin_usuario_novo();

-- usuarios.zorvin_quem_sai_devolve
CREATE TRIGGER zorvin_quem_sai_devolve AFTER UPDATE OF ativo ON public.usuarios FOR EACH ROW WHEN ((old.ativo IS DISTINCT FROM new.ativo)) EXECUTE FUNCTION zorvin_quem_sai_devolve();

-- zorvin_acompanhamentos.zorvin_acompanhamento_quem
CREATE TRIGGER zorvin_acompanhamento_quem BEFORE INSERT OR UPDATE ON public.zorvin_acompanhamentos FOR EACH ROW EXECUTE FUNCTION zorvin_acompanhamento_quem();

-- zorvin_assuntos.zorvin_assuntos_em_ordem
CREATE TRIGGER zorvin_assuntos_em_ordem AFTER INSERT OR UPDATE OF nome, fica_no_fim ON public.zorvin_assuntos FOR EACH STATEMENT EXECUTE FUNCTION zorvin_assuntos_em_ordem();

-- zorvin_cartoes.zorvin_cartao_confere
CREATE TRIGGER zorvin_cartao_confere BEFORE INSERT OR UPDATE ON public.zorvin_cartoes FOR EACH ROW EXECUTE FUNCTION zorvin_cartao_confere();

-- zorvin_cartoes.zorvin_cartao_historico
CREATE TRIGGER zorvin_cartao_historico AFTER INSERT OR DELETE OR UPDATE ON public.zorvin_cartoes FOR EACH ROW EXECUTE FUNCTION zorvin_cartao_historico();

-- zorvin_copiloto.zorvin_copiloto_quem
CREATE TRIGGER zorvin_copiloto_quem BEFORE UPDATE ON public.zorvin_copiloto FOR EACH ROW EXECUTE FUNCTION zorvin_copiloto_quem();

-- zorvin_copiloto_aprendido.zorvin_copiloto_aprendido_quem
CREATE TRIGGER zorvin_copiloto_aprendido_quem BEFORE UPDATE ON public.zorvin_copiloto_aprendido FOR EACH ROW EXECUTE FUNCTION zorvin_copiloto_aprendido_quem();

-- zorvin_copiloto_licoes.zorvin_copiloto_licao_quem
CREATE TRIGGER zorvin_copiloto_licao_quem BEFORE UPDATE ON public.zorvin_copiloto_licoes FOR EACH ROW EXECUTE FUNCTION zorvin_copiloto_licao_quem();

-- zorvin_distribuicao.zorvin_distribuicao_carimbo
CREATE TRIGGER zorvin_distribuicao_carimbo BEFORE INSERT OR UPDATE ON public.zorvin_distribuicao FOR EACH ROW EXECUTE FUNCTION zorvin_rodizio_carimbo();

-- zorvin_fora_do_horario.zorvin_fora_do_horario_confere
CREATE TRIGGER zorvin_fora_do_horario_confere BEFORE INSERT OR UPDATE ON public.zorvin_fora_do_horario FOR EACH ROW EXECUTE FUNCTION zorvin_fora_do_horario_confere();

-- zorvin_quazar_noturno.zorvin_quazar_noturno_avaliado
CREATE TRIGGER zorvin_quazar_noturno_avaliado BEFORE UPDATE ON public.zorvin_quazar_noturno FOR EACH ROW EXECUTE FUNCTION zorvin_quazar_noturno_avaliado();

-- zorvin_rodizio.zorvin_rodizio_carimbo
CREATE TRIGGER zorvin_rodizio_carimbo BEFORE INSERT OR UPDATE ON public.zorvin_rodizio FOR EACH ROW EXECUTE FUNCTION zorvin_rodizio_carimbo();

-- zorvin_tarefas.zorvin_tarefa_quem
CREATE TRIGGER zorvin_tarefa_quem BEFORE INSERT OR UPDATE ON public.zorvin_tarefas FOR EACH ROW EXECUTE FUNCTION zorvin_tarefa_quem();

-- zorvin_tratamentos.zorvin_situacao_desfeita
CREATE TRIGGER zorvin_situacao_desfeita AFTER UPDATE OF desfeito_em ON public.zorvin_tratamentos FOR EACH ROW EXECUTE FUNCTION zorvin_situacao_desfeita();

-- zorvin_tratamentos.zorvin_situacao_do_clique
CREATE TRIGGER zorvin_situacao_do_clique BEFORE INSERT ON public.zorvin_tratamentos FOR EACH ROW EXECUTE FUNCTION zorvin_situacao_do_clique();

-- zorvin_tratamentos.zorvin_tratamento_quem
CREATE TRIGGER zorvin_tratamento_quem BEFORE INSERT OR UPDATE ON public.zorvin_tratamentos FOR EACH ROW EXECUTE FUNCTION zorvin_tratamento_quem();

-- advogados
alter table public.advogados enable row level security;

-- alteracoes
alter table public.alteracoes enable row level security;

-- atendentes_de_para
alter table public.atendentes_de_para enable row level security;

-- contatos
alter table public.contatos enable row level security;

-- conversa_tags
alter table public.conversa_tags enable row level security;

-- conversas
alter table public.conversas enable row level security;

-- departamentos
alter table public.departamentos enable row level security;

-- eventos_recebidos
alter table public.eventos_recebidos enable row level security;

-- figurinhas_favoritas
alter table public.figurinhas_favoritas enable row level security;

-- fila_envio
alter table public.fila_envio enable row level security;

-- juntada_contatos_log
alter table public.juntada_contatos_log enable row level security;

-- mensagens
alter table public.mensagens enable row level security;

-- mensagens_rapidas
alter table public.mensagens_rapidas enable row level security;

-- notas
alter table public.notas enable row level security;

-- permissoes
alter table public.permissoes enable row level security;

-- tags
alter table public.tags enable row level security;

-- usuarios
alter table public.usuarios enable row level security;

-- zorvin_acompanhamentos
alter table public.zorvin_acompanhamentos enable row level security;

-- zorvin_acompanhamentos_feitos
alter table public.zorvin_acompanhamentos_feitos enable row level security;

-- zorvin_assuntos
alter table public.zorvin_assuntos enable row level security;

-- zorvin_atencao
alter table public.zorvin_atencao enable row level security;

-- zorvin_atencao_avisos
alter table public.zorvin_atencao_avisos enable row level security;

-- zorvin_atencao_chaves
alter table public.zorvin_atencao_chaves enable row level security;

-- zorvin_atencao_marca
alter table public.zorvin_atencao_marca enable row level security;

-- zorvin_atencao_tarefas
alter table public.zorvin_atencao_tarefas enable row level security;

-- zorvin_atendimentos
alter table public.zorvin_atendimentos enable row level security;

-- zorvin_aviso_de_espera
alter table public.zorvin_aviso_de_espera enable row level security;

-- zorvin_cartoes
alter table public.zorvin_cartoes enable row level security;

-- zorvin_copiloto
alter table public.zorvin_copiloto enable row level security;

-- zorvin_copiloto_aprendido
alter table public.zorvin_copiloto_aprendido enable row level security;

-- zorvin_copiloto_aprendido_antes_054
alter table public.zorvin_copiloto_aprendido_antes_054 enable row level security;

-- zorvin_copiloto_fontes
alter table public.zorvin_copiloto_fontes enable row level security;

-- zorvin_copiloto_licoes
alter table public.zorvin_copiloto_licoes enable row level security;

-- zorvin_devolvidas_na_saida
alter table public.zorvin_devolvidas_na_saida enable row level security;

-- zorvin_distribuicao
alter table public.zorvin_distribuicao enable row level security;

-- zorvin_distribuicoes
alter table public.zorvin_distribuicoes enable row level security;

-- zorvin_etapas
alter table public.zorvin_etapas enable row level security;

-- zorvin_etiqueta_palavras
alter table public.zorvin_etiqueta_palavras enable row level security;

-- zorvin_etiquetas_marca
alter table public.zorvin_etiquetas_marca enable row level security;

-- zorvin_faxina_retomada
alter table public.zorvin_faxina_retomada enable row level security;

-- zorvin_feriados
alter table public.zorvin_feriados enable row level security;

-- zorvin_fora_do_horario
alter table public.zorvin_fora_do_horario enable row level security;

-- zorvin_funis
alter table public.zorvin_funis enable row level security;

-- zorvin_movimentos
alter table public.zorvin_movimentos enable row level security;

-- zorvin_palavras
alter table public.zorvin_palavras enable row level security;

-- zorvin_quazar_de_dia
alter table public.zorvin_quazar_de_dia enable row level security;

-- zorvin_quazar_faxina
alter table public.zorvin_quazar_faxina enable row level security;

-- zorvin_quazar_noturno
alter table public.zorvin_quazar_noturno enable row level security;

-- zorvin_quazar_responde
alter table public.zorvin_quazar_responde enable row level security;

-- zorvin_quazar_voz
alter table public.zorvin_quazar_voz enable row level security;

-- zorvin_respostas_automaticas
alter table public.zorvin_respostas_automaticas enable row level security;

-- zorvin_rodizio
alter table public.zorvin_rodizio enable row level security;

-- zorvin_sementes
alter table public.zorvin_sementes enable row level security;

-- zorvin_sugestoes
alter table public.zorvin_sugestoes enable row level security;

-- zorvin_tarefas
alter table public.zorvin_tarefas enable row level security;

-- zorvin_tratamentos
alter table public.zorvin_tratamentos enable row level security;

-- zorvin_uso_da_ia
alter table public.zorvin_uso_da_ia enable row level security;

-- public.advogados.advogados_admin
create policy advogados_admin on public.advogados as PERMISSIVE for ALL to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.advogados.advogados_leitura
create policy advogados_leitura on public.advogados as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.advogados.logado le advogados
create policy "logado le advogados" on public.advogados as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.advogados.zorvin_setor_advogados
create policy zorvin_setor_advogados on public.advogados as RESTRICTIVE for SELECT to authenticated
  using (((COALESCE(setor, 'acordos'::text) <> 'gestao'::text) OR is_gestor()));

-- public.alteracoes.alteracoes_insercao
create policy alteracoes_insercao on public.alteracoes as PERMISSIVE for INSERT to authenticated
  with check (true);

-- public.alteracoes.alteracoes_leitura
create policy alteracoes_leitura on public.alteracoes as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.atendentes_de_para.de_para_leitura
create policy de_para_leitura on public.atendentes_de_para as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.contatos.contatos_atualizacao
create policy contatos_atualizacao on public.contatos as PERMISSIVE for UPDATE to authenticated
  using (true)
  with check (true);

-- public.contatos.contatos_insert_import
create policy contatos_insert_import on public.contatos as PERMISSIVE for INSERT to authenticated
  with check (true);

-- public.contatos.contatos_update_import
create policy contatos_update_import on public.contatos as PERMISSIVE for UPDATE to authenticated
  using (true)
  with check (true);

-- public.contatos.logado le contatos
create policy "logado le contatos" on public.contatos as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.conversa_tags.ctags_ler
create policy ctags_ler on public.conversa_tags as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.conversa_tags.ctags_tudo
create policy ctags_tudo on public.conversa_tags as PERMISSIVE for ALL to authenticated
  using (true)
  with check (true);

-- public.conversa_tags.zorvin_setor_conversa_tags
create policy zorvin_setor_conversa_tags on public.conversa_tags as RESTRICTIVE for SELECT to authenticated
  using ((EXISTS ( SELECT 1
   FROM (conversas c
     JOIN advogados a ON ((a.id = c.advogado_id)))
  WHERE ((c.id = conversa_tags.conversa_id) AND ((COALESCE(a.setor, 'acordos'::text) <> 'gestao'::text) OR is_gestor())))));

-- public.conversas.conversas_escrita
create policy conversas_escrita on public.conversas as PERMISSIVE for UPDATE to authenticated
  using ((( SELECT zorvin_admin() AS zorvin_admin) OR (advogado_id = ANY (( SELECT meus_telefones() AS meus_telefones)::uuid[]))))
  with check (pode_ver_conversa(advogado_id));

-- public.conversas.conversas_insercao
create policy conversas_insercao on public.conversas as PERMISSIVE for INSERT to authenticated
  with check (pode_ver_conversa(advogado_id));

-- public.conversas.conversas_leitura
create policy conversas_leitura on public.conversas as PERMISSIVE for SELECT to authenticated
  using ((( SELECT zorvin_admin() AS zorvin_admin) OR (advogado_id = ANY (( SELECT meus_telefones() AS meus_telefones)::uuid[]))));

-- public.departamentos.departamentos_admin
create policy departamentos_admin on public.departamentos as PERMISSIVE for ALL to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.departamentos.departamentos_leitura
create policy departamentos_leitura on public.departamentos as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.figurinhas_favoritas.figurinhas_exclusao
create policy figurinhas_exclusao on public.figurinhas_favoritas as PERMISSIVE for DELETE to authenticated
  using (true);

-- public.figurinhas_favoritas.figurinhas_insercao
create policy figurinhas_insercao on public.figurinhas_favoritas as PERMISSIVE for INSERT to authenticated
  with check (true);

-- public.figurinhas_favoritas.figurinhas_leitura
create policy figurinhas_leitura on public.figurinhas_favoritas as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.fila_envio.fila_envio_cancelar_agendada
create policy fila_envio_cancelar_agendada on public.fila_envio as PERMISSIVE for UPDATE to authenticated
  using (((status = 'pendente'::text) AND (agendada_para IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = fila_envio.conversa_id)))))
  with check (((status = 'cancelada'::text) AND (agendada_para IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = fila_envio.conversa_id)))));

-- public.fila_envio.fila_envio_descartar
create policy fila_envio_descartar on public.fila_envio as PERMISSIVE for UPDATE to authenticated
  using (((status = 'erro'::text) AND (EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = fila_envio.conversa_id)))))
  with check (((status = 'descartada'::text) AND (EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = fila_envio.conversa_id)))));

-- public.fila_envio.fila_envio_editar_agendada
create policy fila_envio_editar_agendada on public.fila_envio as PERMISSIVE for UPDATE to authenticated
  using (((status = 'pendente'::text) AND (agendada_para IS NOT NULL) AND (agendada_para > now()) AND (EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = fila_envio.conversa_id)))))
  with check (((status = 'pendente'::text) AND (agendada_para IS NOT NULL) AND (agendada_para > now()) AND (EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = fila_envio.conversa_id)))));

-- public.fila_envio.fila_envio_insercao
create policy fila_envio_insercao on public.fila_envio as PERMISSIVE for INSERT to authenticated
  with check ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = fila_envio.conversa_id))));

-- public.fila_envio.fila_envio_leitura
create policy fila_envio_leitura on public.fila_envio as PERMISSIVE for SELECT to authenticated
  using ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = fila_envio.conversa_id))));

-- public.fila_envio.painel dispensa aviso de falha
create policy "painel dispensa aviso de falha" on public.fila_envio as PERMISSIVE for UPDATE to authenticated
  using ((status = 'erro'::text))
  with check ((status = 'descartada'::text));

-- public.mensagens.mensagens_atualizacao
create policy mensagens_atualizacao on public.mensagens as PERMISSIVE for UPDATE to authenticated
  using ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = mensagens.conversa_id))))
  with check ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = mensagens.conversa_id))));

-- public.mensagens.mensagens_insercao
create policy mensagens_insercao on public.mensagens as PERMISSIVE for INSERT to authenticated
  with check ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = mensagens.conversa_id))));

-- public.mensagens.mensagens_leitura
create policy mensagens_leitura on public.mensagens as PERMISSIVE for SELECT to authenticated
  using ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = mensagens.conversa_id))));

-- public.mensagens_rapidas.rapidas_ler
create policy rapidas_ler on public.mensagens_rapidas as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.mensagens_rapidas.rapidas_tudo
create policy rapidas_tudo on public.mensagens_rapidas as PERMISSIVE for ALL to authenticated
  using (true)
  with check (true);

-- public.notas.notas_apagar
create policy notas_apagar on public.notas as PERMISSIVE for DELETE to authenticated
  using (true);

-- public.notas.notas_atualizacao
create policy notas_atualizacao on public.notas as PERMISSIVE for UPDATE to authenticated
  using (true)
  with check (true);

-- public.notas.notas_criar
create policy notas_criar on public.notas as PERMISSIVE for INSERT to authenticated
  with check (true);

-- public.notas.notas_ler
create policy notas_ler on public.notas as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.notas.zorvin_setor_notas
create policy zorvin_setor_notas on public.notas as RESTRICTIVE for SELECT to authenticated
  using ((EXISTS ( SELECT 1
   FROM (conversas c
     JOIN advogados a ON ((a.id = c.advogado_id)))
  WHERE ((c.id = notas.conversa_id) AND ((COALESCE(a.setor, 'acordos'::text) <> 'gestao'::text) OR is_gestor())))));

-- public.permissoes.permissoes_admin
create policy permissoes_admin on public.permissoes as PERMISSIVE for ALL to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.permissoes.permissoes_leitura
create policy permissoes_leitura on public.permissoes as PERMISSIVE for SELECT to authenticated
  using (((usuario_id = auth.uid()) OR zorvin_admin()));

-- public.tags.tags_ler
create policy tags_ler on public.tags as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.tags.tags_tudo
create policy tags_tudo on public.tags as PERMISSIVE for ALL to authenticated
  using (true)
  with check (true);

-- public.usuarios.usuarios_admin
create policy usuarios_admin on public.usuarios as PERMISSIVE for ALL to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.usuarios.usuarios_leitura
create policy usuarios_leitura on public.usuarios as PERMISSIVE for SELECT to authenticated
  using (((id = auth.uid()) OR zorvin_admin()));

-- public.zorvin_acompanhamentos.zorvin_acompanhamentos_apagar
create policy zorvin_acompanhamentos_apagar on public.zorvin_acompanhamentos as PERMISSIVE for DELETE to authenticated
  using (zorvin_admin());

-- public.zorvin_acompanhamentos.zorvin_acompanhamentos_criar
create policy zorvin_acompanhamentos_criar on public.zorvin_acompanhamentos as PERMISSIVE for INSERT to authenticated
  with check (zorvin_admin());

-- public.zorvin_acompanhamentos.zorvin_acompanhamentos_leitura
create policy zorvin_acompanhamentos_leitura on public.zorvin_acompanhamentos as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_acompanhamentos.zorvin_acompanhamentos_mudar
create policy zorvin_acompanhamentos_mudar on public.zorvin_acompanhamentos as PERMISSIVE for UPDATE to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.zorvin_assuntos.zorvin_assuntos_criar
create policy zorvin_assuntos_criar on public.zorvin_assuntos as PERMISSIVE for INSERT to authenticated
  with check (zorvin_admin());

-- public.zorvin_assuntos.zorvin_assuntos_editar
create policy zorvin_assuntos_editar on public.zorvin_assuntos as PERMISSIVE for UPDATE to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.zorvin_assuntos.zorvin_assuntos_leitura
create policy zorvin_assuntos_leitura on public.zorvin_assuntos as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_atendimentos.zorvin_atendimentos_leitura
create policy zorvin_atendimentos_leitura on public.zorvin_atendimentos as PERMISSIVE for SELECT to authenticated
  using ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = zorvin_atendimentos.conversa_id))));

-- public.zorvin_aviso_de_espera.zorvin_aviso_de_espera_criar
create policy zorvin_aviso_de_espera_criar on public.zorvin_aviso_de_espera as PERMISSIVE for INSERT to authenticated
  with check (zorvin_admin());

-- public.zorvin_aviso_de_espera.zorvin_aviso_de_espera_editar
create policy zorvin_aviso_de_espera_editar on public.zorvin_aviso_de_espera as PERMISSIVE for UPDATE to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.zorvin_aviso_de_espera.zorvin_aviso_de_espera_leitura
create policy zorvin_aviso_de_espera_leitura on public.zorvin_aviso_de_espera as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_cartoes.zorvin_cartoes_criar
create policy zorvin_cartoes_criar on public.zorvin_cartoes as PERMISSIVE for INSERT to authenticated
  with check (zorvin_ve_no_funil(contato_id, departamento_id, advogado_id));

-- public.zorvin_cartoes.zorvin_cartoes_leitura
create policy zorvin_cartoes_leitura on public.zorvin_cartoes as PERMISSIVE for SELECT to authenticated
  using (zorvin_ve_no_funil(contato_id, departamento_id, advogado_id));

-- public.zorvin_cartoes.zorvin_cartoes_mover
create policy zorvin_cartoes_mover on public.zorvin_cartoes as PERMISSIVE for UPDATE to authenticated
  using (zorvin_ve_no_funil(contato_id, departamento_id, advogado_id))
  with check (zorvin_ve_no_funil(contato_id, departamento_id, advogado_id));

-- public.zorvin_cartoes.zorvin_cartoes_tirar
create policy zorvin_cartoes_tirar on public.zorvin_cartoes as PERMISSIVE for DELETE to authenticated
  using (zorvin_ve_no_funil(contato_id, departamento_id, advogado_id));

-- public.zorvin_copiloto.zorvin_copiloto_escrita
create policy zorvin_copiloto_escrita on public.zorvin_copiloto as PERMISSIVE for UPDATE to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.zorvin_copiloto.zorvin_copiloto_leitura
create policy zorvin_copiloto_leitura on public.zorvin_copiloto as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_copiloto_aprendido.zorvin_copiloto_aprendido_leitura
create policy zorvin_copiloto_aprendido_leitura on public.zorvin_copiloto_aprendido as PERMISSIVE for SELECT to authenticated
  using (zorvin_admin());

-- public.zorvin_copiloto_aprendido.zorvin_copiloto_aprendido_texto
create policy zorvin_copiloto_aprendido_texto on public.zorvin_copiloto_aprendido as PERMISSIVE for UPDATE to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.zorvin_copiloto_fontes.zorvin_copiloto_fontes_admin_apaga
create policy zorvin_copiloto_fontes_admin_apaga on public.zorvin_copiloto_fontes as PERMISSIVE for DELETE to authenticated
  using (( SELECT zorvin_admin() AS zorvin_admin));

-- public.zorvin_copiloto_fontes.zorvin_copiloto_fontes_admin_cria
create policy zorvin_copiloto_fontes_admin_cria on public.zorvin_copiloto_fontes as PERMISSIVE for INSERT to authenticated
  with check (( SELECT zorvin_admin() AS zorvin_admin));

-- public.zorvin_copiloto_fontes.zorvin_copiloto_fontes_leitura
create policy zorvin_copiloto_fontes_leitura on public.zorvin_copiloto_fontes as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_copiloto_licoes.zorvin_copiloto_licoes_apagar
create policy zorvin_copiloto_licoes_apagar on public.zorvin_copiloto_licoes as PERMISSIVE for DELETE to authenticated
  using ((zorvin_admin() OR (criada_por = auth.uid())));

-- public.zorvin_copiloto_licoes.zorvin_copiloto_licoes_leitura
create policy zorvin_copiloto_licoes_leitura on public.zorvin_copiloto_licoes as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_copiloto_licoes.zorvin_copiloto_licoes_texto
create policy zorvin_copiloto_licoes_texto on public.zorvin_copiloto_licoes as PERMISSIVE for UPDATE to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.zorvin_distribuicao.zorvin_distribuicao_criar
create policy zorvin_distribuicao_criar on public.zorvin_distribuicao as PERMISSIVE for INSERT to authenticated
  with check (zorvin_admin());

-- public.zorvin_distribuicao.zorvin_distribuicao_editar
create policy zorvin_distribuicao_editar on public.zorvin_distribuicao as PERMISSIVE for UPDATE to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.zorvin_distribuicao.zorvin_distribuicao_leitura
create policy zorvin_distribuicao_leitura on public.zorvin_distribuicao as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_distribuicoes.zorvin_distribuicoes_leitura
create policy zorvin_distribuicoes_leitura on public.zorvin_distribuicoes as PERMISSIVE for SELECT to authenticated
  using (zorvin_admin());

-- public.zorvin_etapas.zorvin_etapas_criar
create policy zorvin_etapas_criar on public.zorvin_etapas as PERMISSIVE for INSERT to authenticated
  with check (zorvin_admin());

-- public.zorvin_etapas.zorvin_etapas_editar
create policy zorvin_etapas_editar on public.zorvin_etapas as PERMISSIVE for UPDATE to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.zorvin_etapas.zorvin_etapas_leitura
create policy zorvin_etapas_leitura on public.zorvin_etapas as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_feriados.zorvin_feriados_apagar
create policy zorvin_feriados_apagar on public.zorvin_feriados as PERMISSIVE for DELETE to authenticated
  using (zorvin_admin());

-- public.zorvin_feriados.zorvin_feriados_criar
create policy zorvin_feriados_criar on public.zorvin_feriados as PERMISSIVE for INSERT to authenticated
  with check (zorvin_admin());

-- public.zorvin_feriados.zorvin_feriados_editar
create policy zorvin_feriados_editar on public.zorvin_feriados as PERMISSIVE for UPDATE to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.zorvin_feriados.zorvin_feriados_leitura
create policy zorvin_feriados_leitura on public.zorvin_feriados as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_fora_do_horario.zorvin_fora_do_horario_criar
create policy zorvin_fora_do_horario_criar on public.zorvin_fora_do_horario as PERMISSIVE for INSERT to authenticated
  with check (zorvin_admin());

-- public.zorvin_fora_do_horario.zorvin_fora_do_horario_editar
create policy zorvin_fora_do_horario_editar on public.zorvin_fora_do_horario as PERMISSIVE for UPDATE to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.zorvin_fora_do_horario.zorvin_fora_do_horario_leitura
create policy zorvin_fora_do_horario_leitura on public.zorvin_fora_do_horario as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_funis.zorvin_funis_criar
create policy zorvin_funis_criar on public.zorvin_funis as PERMISSIVE for INSERT to authenticated
  with check (zorvin_admin());

-- public.zorvin_funis.zorvin_funis_leitura
create policy zorvin_funis_leitura on public.zorvin_funis as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_funis.zorvin_funis_mudar
create policy zorvin_funis_mudar on public.zorvin_funis as PERMISSIVE for UPDATE to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.zorvin_movimentos.zorvin_movimentos_leitura
create policy zorvin_movimentos_leitura on public.zorvin_movimentos as PERMISSIVE for SELECT to authenticated
  using (
CASE
    WHEN (advogado_id IS NULL) THEN zorvin_ve_no_funil(contato_id, departamento_id)
    ELSE zorvin_ve_no_funil(contato_id, departamento_id, advogado_id)
END);

-- public.zorvin_palavras.zorvin_palavras_escrita
create policy zorvin_palavras_escrita on public.zorvin_palavras as PERMISSIVE for UPDATE to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.zorvin_palavras.zorvin_palavras_leitura
create policy zorvin_palavras_leitura on public.zorvin_palavras as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_quazar_de_dia.zorvin_quazar_de_dia_leitura
create policy zorvin_quazar_de_dia_leitura on public.zorvin_quazar_de_dia as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_quazar_noturno.zorvin_quazar_noturno_avaliar
create policy zorvin_quazar_noturno_avaliar on public.zorvin_quazar_noturno as PERMISSIVE for UPDATE to authenticated
  using (((status = ANY (ARRAY['pronta'::text, 'calada'::text, 'enviada'::text])) AND (EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = zorvin_quazar_noturno.conversa_id)))))
  with check ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = zorvin_quazar_noturno.conversa_id))));

-- public.zorvin_quazar_noturno.zorvin_quazar_noturno_leitura
create policy zorvin_quazar_noturno_leitura on public.zorvin_quazar_noturno as PERMISSIVE for SELECT to authenticated
  using ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = zorvin_quazar_noturno.conversa_id))));

-- public.zorvin_respostas_automaticas.zorvin_respostas_automaticas_leitura
create policy zorvin_respostas_automaticas_leitura on public.zorvin_respostas_automaticas as PERMISSIVE for SELECT to authenticated
  using ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = zorvin_respostas_automaticas.conversa_id))));

-- public.zorvin_rodizio.zorvin_rodizio_criar
create policy zorvin_rodizio_criar on public.zorvin_rodizio as PERMISSIVE for INSERT to authenticated
  with check (zorvin_admin());

-- public.zorvin_rodizio.zorvin_rodizio_editar
create policy zorvin_rodizio_editar on public.zorvin_rodizio as PERMISSIVE for UPDATE to authenticated
  using (zorvin_admin())
  with check (zorvin_admin());

-- public.zorvin_rodizio.zorvin_rodizio_leitura
create policy zorvin_rodizio_leitura on public.zorvin_rodizio as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_sugestoes.zorvin_sugestoes_leitura
create policy zorvin_sugestoes_leitura on public.zorvin_sugestoes as PERMISSIVE for SELECT to authenticated
  using ((zorvin_admin() OR (quem = auth.uid())));

-- public.zorvin_tarefas.zorvin_tarefas_apagar
create policy zorvin_tarefas_apagar on public.zorvin_tarefas as PERMISSIVE for DELETE to authenticated
  using ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = zorvin_tarefas.conversa_id))));

-- public.zorvin_tarefas.zorvin_tarefas_criar
create policy zorvin_tarefas_criar on public.zorvin_tarefas as PERMISSIVE for INSERT to authenticated
  with check ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = zorvin_tarefas.conversa_id))));

-- public.zorvin_tarefas.zorvin_tarefas_editar
create policy zorvin_tarefas_editar on public.zorvin_tarefas as PERMISSIVE for UPDATE to authenticated
  using ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = zorvin_tarefas.conversa_id))))
  with check ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = zorvin_tarefas.conversa_id))));

-- public.zorvin_tarefas.zorvin_tarefas_leitura
create policy zorvin_tarefas_leitura on public.zorvin_tarefas as PERMISSIVE for SELECT to authenticated
  using ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = zorvin_tarefas.conversa_id))));

-- public.zorvin_tratamentos.zorvin_tratamentos_criar
create policy zorvin_tratamentos_criar on public.zorvin_tratamentos as PERMISSIVE for INSERT to authenticated
  with check ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = zorvin_tratamentos.conversa_id))));

-- public.zorvin_tratamentos.zorvin_tratamentos_desfazer
create policy zorvin_tratamentos_desfazer on public.zorvin_tratamentos as PERMISSIVE for UPDATE to authenticated
  using ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = zorvin_tratamentos.conversa_id))))
  with check ((EXISTS ( SELECT 1
   FROM conversas c
  WHERE (c.id = zorvin_tratamentos.conversa_id))));

-- public.zorvin_tratamentos.zorvin_tratamentos_leitura
create policy zorvin_tratamentos_leitura on public.zorvin_tratamentos as PERMISSIVE for SELECT to authenticated
  using (true);

-- public.zorvin_uso_da_ia.zorvin_uso_da_ia_leitura
create policy zorvin_uso_da_ia_leitura on public.zorvin_uso_da_ia as PERMISSIVE for SELECT to authenticated
  using (zorvin_admin());

-- storage.objects.anexos_atendentes_leem
create policy anexos_atendentes_leem on storage.objects as PERMISSIVE for SELECT to authenticated
  using ((bucket_id = 'anexos'::text));

-- storage.objects.anexos_atendentes_mandam
create policy anexos_atendentes_mandam on storage.objects as PERMISSIVE for INSERT to authenticated
  with check ((bucket_id = 'anexos'::text));

-- storage.objects.anexos_atendentes_regravam
create policy anexos_atendentes_regravam on storage.objects as PERMISSIVE for UPDATE to authenticated
  using ((bucket_id = 'anexos'::text))
  with check ((bucket_id = 'anexos'::text));

-- advogados
revoke all on table public.advogados from public, anon, authenticated, service_role;

-- alteracoes
revoke all on table public.alteracoes from public, anon, authenticated, service_role;

-- atendentes_de_para
revoke all on table public.atendentes_de_para from public, anon, authenticated, service_role;

-- contatos
revoke all on table public.contatos from public, anon, authenticated, service_role;

-- conversa_tags
revoke all on table public.conversa_tags from public, anon, authenticated, service_role;

-- conversas
revoke all on table public.conversas from public, anon, authenticated, service_role;

-- departamentos
revoke all on table public.departamentos from public, anon, authenticated, service_role;

-- departamentos_id_seq
revoke all on sequence public.departamentos_id_seq from public, anon, authenticated, service_role;

-- equipe
revoke all on table public.equipe from public, anon, authenticated, service_role;

-- eventos_recebidos
revoke all on table public.eventos_recebidos from public, anon, authenticated, service_role;

-- eventos_recebidos_id_seq
revoke all on sequence public.eventos_recebidos_id_seq from public, anon, authenticated, service_role;

-- figurinhas_favoritas
revoke all on table public.figurinhas_favoritas from public, anon, authenticated, service_role;

-- fila_envio
revoke all on table public.fila_envio from public, anon, authenticated, service_role;

-- juntada_contatos_log
revoke all on table public.juntada_contatos_log from public, anon, authenticated, service_role;

-- juntada_contatos_log_id_seq
revoke all on sequence public.juntada_contatos_log_id_seq from public, anon, authenticated, service_role;

-- mensagens
revoke all on table public.mensagens from public, anon, authenticated, service_role;

-- mensagens_rapidas
revoke all on table public.mensagens_rapidas from public, anon, authenticated, service_role;

-- notas
revoke all on table public.notas from public, anon, authenticated, service_role;

-- painel_mensagens
revoke all on table public.painel_mensagens from public, anon, authenticated, service_role;

-- permissoes
revoke all on table public.permissoes from public, anon, authenticated, service_role;

-- permissoes_id_seq
revoke all on sequence public.permissoes_id_seq from public, anon, authenticated, service_role;

-- tags
revoke all on table public.tags from public, anon, authenticated, service_role;

-- usuarios
revoke all on table public.usuarios from public, anon, authenticated, service_role;

-- zorvin_acompanhamentos
revoke all on table public.zorvin_acompanhamentos from public, anon, authenticated, service_role;

-- zorvin_acompanhamentos_feitos
revoke all on table public.zorvin_acompanhamentos_feitos from public, anon, authenticated, service_role;

-- zorvin_assuntos
revoke all on table public.zorvin_assuntos from public, anon, authenticated, service_role;

-- zorvin_atencao
revoke all on table public.zorvin_atencao from public, anon, authenticated, service_role;

-- zorvin_atencao_avisos
revoke all on table public.zorvin_atencao_avisos from public, anon, authenticated, service_role;

-- zorvin_atencao_chaves
revoke all on table public.zorvin_atencao_chaves from public, anon, authenticated, service_role;

-- zorvin_atencao_marca
revoke all on table public.zorvin_atencao_marca from public, anon, authenticated, service_role;

-- zorvin_atencao_tarefas
revoke all on table public.zorvin_atencao_tarefas from public, anon, authenticated, service_role;

-- zorvin_atendimentos
revoke all on table public.zorvin_atendimentos from public, anon, authenticated, service_role;

-- zorvin_aviso_de_espera
revoke all on table public.zorvin_aviso_de_espera from public, anon, authenticated, service_role;

-- zorvin_cartoes
revoke all on table public.zorvin_cartoes from public, anon, authenticated, service_role;

-- zorvin_copiloto
revoke all on table public.zorvin_copiloto from public, anon, authenticated, service_role;

-- zorvin_copiloto_aprendido
revoke all on table public.zorvin_copiloto_aprendido from public, anon, authenticated, service_role;

-- zorvin_copiloto_aprendido_antes_054
revoke all on table public.zorvin_copiloto_aprendido_antes_054 from public, anon, authenticated, service_role;

-- zorvin_copiloto_fontes
revoke all on table public.zorvin_copiloto_fontes from public, anon, authenticated, service_role;

-- zorvin_copiloto_licoes
revoke all on table public.zorvin_copiloto_licoes from public, anon, authenticated, service_role;

-- zorvin_devolvidas_na_saida
revoke all on table public.zorvin_devolvidas_na_saida from public, anon, authenticated, service_role;

-- zorvin_devolvidas_na_saida_id_seq
revoke all on sequence public.zorvin_devolvidas_na_saida_id_seq from public, anon, authenticated, service_role;

-- zorvin_distribuicao
revoke all on table public.zorvin_distribuicao from public, anon, authenticated, service_role;

-- zorvin_distribuicoes
revoke all on table public.zorvin_distribuicoes from public, anon, authenticated, service_role;

-- zorvin_distribuicoes_id_seq
revoke all on sequence public.zorvin_distribuicoes_id_seq from public, anon, authenticated, service_role;

-- zorvin_etapas
revoke all on table public.zorvin_etapas from public, anon, authenticated, service_role;

-- zorvin_etiqueta_palavras
revoke all on table public.zorvin_etiqueta_palavras from public, anon, authenticated, service_role;

-- zorvin_etiquetas_marca
revoke all on table public.zorvin_etiquetas_marca from public, anon, authenticated, service_role;

-- zorvin_faxina_retomada
revoke all on table public.zorvin_faxina_retomada from public, anon, authenticated, service_role;

-- zorvin_feriados
revoke all on table public.zorvin_feriados from public, anon, authenticated, service_role;

-- zorvin_fora_do_horario
revoke all on table public.zorvin_fora_do_horario from public, anon, authenticated, service_role;

-- zorvin_funis
revoke all on table public.zorvin_funis from public, anon, authenticated, service_role;

-- zorvin_movimentos
revoke all on table public.zorvin_movimentos from public, anon, authenticated, service_role;

-- zorvin_palavras
revoke all on table public.zorvin_palavras from public, anon, authenticated, service_role;

-- zorvin_protocolo_seq
revoke all on sequence public.zorvin_protocolo_seq from public, anon, authenticated, service_role;

-- zorvin_quazar_de_dia
revoke all on table public.zorvin_quazar_de_dia from public, anon, authenticated, service_role;

-- zorvin_quazar_faxina
revoke all on table public.zorvin_quazar_faxina from public, anon, authenticated, service_role;

-- zorvin_quazar_noturno
revoke all on table public.zorvin_quazar_noturno from public, anon, authenticated, service_role;

-- zorvin_quazar_responde
revoke all on table public.zorvin_quazar_responde from public, anon, authenticated, service_role;

-- zorvin_quazar_voz
revoke all on table public.zorvin_quazar_voz from public, anon, authenticated, service_role;

-- zorvin_respostas_automaticas
revoke all on table public.zorvin_respostas_automaticas from public, anon, authenticated, service_role;

-- zorvin_rodizio
revoke all on table public.zorvin_rodizio from public, anon, authenticated, service_role;

-- zorvin_sementes
revoke all on table public.zorvin_sementes from public, anon, authenticated, service_role;

-- zorvin_sugestoes
revoke all on table public.zorvin_sugestoes from public, anon, authenticated, service_role;

-- zorvin_sugestoes_id_seq
revoke all on sequence public.zorvin_sugestoes_id_seq from public, anon, authenticated, service_role;

-- zorvin_tarefas
revoke all on table public.zorvin_tarefas from public, anon, authenticated, service_role;

-- zorvin_tratamentos
revoke all on table public.zorvin_tratamentos from public, anon, authenticated, service_role;

-- zorvin_uso_da_ia
revoke all on table public.zorvin_uso_da_ia from public, anon, authenticated, service_role;

-- zorvin_uso_da_ia_id_seq
revoke all on sequence public.zorvin_uso_da_ia_id_seq from public, anon, authenticated, service_role;

-- advogados:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.advogados to service_role;

-- alteracoes:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.alteracoes to authenticated;

-- alteracoes:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.alteracoes to service_role;

-- atendentes_de_para:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.atendentes_de_para to authenticated;

-- atendentes_de_para:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.atendentes_de_para to service_role;

-- contatos:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.contatos to authenticated;

-- contatos:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.contatos to service_role;

-- conversa_tags:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.conversa_tags to authenticated;

-- conversa_tags:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.conversa_tags to service_role;

-- conversas:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.conversas to authenticated;

-- conversas:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.conversas to service_role;

-- departamentos:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.departamentos to authenticated;

-- departamentos:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.departamentos to service_role;

-- departamentos_id_seq:authenticated
grant SELECT, UPDATE, USAGE on sequence public.departamentos_id_seq to authenticated;

-- departamentos_id_seq:service_role
grant SELECT, UPDATE, USAGE on sequence public.departamentos_id_seq to service_role;

-- equipe:authenticated
grant SELECT on table public.equipe to authenticated;

-- equipe:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.equipe to service_role;

-- eventos_recebidos:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.eventos_recebidos to service_role;

-- eventos_recebidos_id_seq:authenticated
grant SELECT, UPDATE, USAGE on sequence public.eventos_recebidos_id_seq to authenticated;

-- eventos_recebidos_id_seq:service_role
grant SELECT, UPDATE, USAGE on sequence public.eventos_recebidos_id_seq to service_role;

-- figurinhas_favoritas:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.figurinhas_favoritas to authenticated;

-- figurinhas_favoritas:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.figurinhas_favoritas to service_role;

-- fila_envio:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.fila_envio to authenticated;

-- fila_envio:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.fila_envio to service_role;

-- juntada_contatos_log:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.juntada_contatos_log to authenticated;

-- juntada_contatos_log:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.juntada_contatos_log to service_role;

-- juntada_contatos_log_id_seq:authenticated
grant SELECT, UPDATE, USAGE on sequence public.juntada_contatos_log_id_seq to authenticated;

-- juntada_contatos_log_id_seq:service_role
grant SELECT, UPDATE, USAGE on sequence public.juntada_contatos_log_id_seq to service_role;

-- mensagens:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.mensagens to authenticated;

-- mensagens:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.mensagens to service_role;

-- mensagens_rapidas:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.mensagens_rapidas to authenticated;

-- mensagens_rapidas:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.mensagens_rapidas to service_role;

-- notas:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.notas to authenticated;

-- notas:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.notas to service_role;

-- painel_mensagens:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.painel_mensagens to authenticated;

-- painel_mensagens:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.painel_mensagens to service_role;

-- permissoes:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.permissoes to authenticated;

-- permissoes:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.permissoes to service_role;

-- permissoes_id_seq:authenticated
grant SELECT, UPDATE, USAGE on sequence public.permissoes_id_seq to authenticated;

-- permissoes_id_seq:service_role
grant SELECT, UPDATE, USAGE on sequence public.permissoes_id_seq to service_role;

-- tags:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.tags to authenticated;

-- tags:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.tags to service_role;

-- usuarios:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.usuarios to authenticated;

-- usuarios:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.usuarios to service_role;

-- zorvin_acompanhamentos:authenticated
grant DELETE, INSERT, SELECT, UPDATE on table public.zorvin_acompanhamentos to authenticated;

-- zorvin_acompanhamentos:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_acompanhamentos to service_role;

-- zorvin_acompanhamentos_feitos:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_acompanhamentos_feitos to service_role;

-- zorvin_assuntos:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_assuntos to authenticated;

-- zorvin_assuntos:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_assuntos to service_role;

-- zorvin_atencao:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_atencao to service_role;

-- zorvin_atencao_avisos:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_atencao_avisos to service_role;

-- zorvin_atencao_chaves:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_atencao_chaves to service_role;

-- zorvin_atencao_marca:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_atencao_marca to service_role;

-- zorvin_atencao_tarefas:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_atencao_tarefas to service_role;

-- zorvin_atendimentos:authenticated
grant SELECT on table public.zorvin_atendimentos to authenticated;

-- zorvin_atendimentos:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_atendimentos to service_role;

-- zorvin_aviso_de_espera:authenticated
grant INSERT, SELECT, UPDATE on table public.zorvin_aviso_de_espera to authenticated;

-- zorvin_aviso_de_espera:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_aviso_de_espera to service_role;

-- zorvin_cartoes:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_cartoes to authenticated;

-- zorvin_cartoes:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_cartoes to service_role;

-- zorvin_copiloto:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_copiloto to authenticated;

-- zorvin_copiloto:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_copiloto to service_role;

-- zorvin_copiloto_aprendido:authenticated
grant SELECT on table public.zorvin_copiloto_aprendido to authenticated;

-- zorvin_copiloto_aprendido:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_copiloto_aprendido to service_role;

-- zorvin_copiloto_aprendido_antes_054:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_copiloto_aprendido_antes_054 to service_role;

-- zorvin_copiloto_fontes:authenticated
grant DELETE, INSERT, SELECT on table public.zorvin_copiloto_fontes to authenticated;

-- zorvin_copiloto_fontes:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_copiloto_fontes to service_role;

-- zorvin_copiloto_licoes:authenticated
grant DELETE, SELECT on table public.zorvin_copiloto_licoes to authenticated;

-- zorvin_copiloto_licoes:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_copiloto_licoes to service_role;

-- zorvin_devolvidas_na_saida:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_devolvidas_na_saida to service_role;

-- zorvin_devolvidas_na_saida_id_seq:service_role
grant SELECT, UPDATE, USAGE on sequence public.zorvin_devolvidas_na_saida_id_seq to service_role;

-- zorvin_distribuicao:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_distribuicao to authenticated;

-- zorvin_distribuicao:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_distribuicao to service_role;

-- zorvin_distribuicoes:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_distribuicoes to authenticated;

-- zorvin_distribuicoes:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_distribuicoes to service_role;

-- zorvin_distribuicoes_id_seq:authenticated
grant SELECT, UPDATE, USAGE on sequence public.zorvin_distribuicoes_id_seq to authenticated;

-- zorvin_distribuicoes_id_seq:service_role
grant SELECT, UPDATE, USAGE on sequence public.zorvin_distribuicoes_id_seq to service_role;

-- zorvin_etapas:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_etapas to authenticated;

-- zorvin_etapas:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_etapas to service_role;

-- zorvin_etiqueta_palavras:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_etiqueta_palavras to service_role;

-- zorvin_etiquetas_marca:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_etiquetas_marca to service_role;

-- zorvin_faxina_retomada:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_faxina_retomada to service_role;

-- zorvin_feriados:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_feriados to authenticated;

-- zorvin_feriados:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_feriados to service_role;

-- zorvin_fora_do_horario:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_fora_do_horario to authenticated;

-- zorvin_fora_do_horario:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_fora_do_horario to service_role;

-- zorvin_funis:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_funis to authenticated;

-- zorvin_funis:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_funis to service_role;

-- zorvin_movimentos:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_movimentos to authenticated;

-- zorvin_movimentos:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_movimentos to service_role;

-- zorvin_palavras:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_palavras to authenticated;

-- zorvin_palavras:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_palavras to service_role;

-- zorvin_protocolo_seq:service_role
grant SELECT, UPDATE, USAGE on sequence public.zorvin_protocolo_seq to service_role;

-- zorvin_quazar_de_dia:authenticated
grant SELECT on table public.zorvin_quazar_de_dia to authenticated;

-- zorvin_quazar_de_dia:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_quazar_de_dia to service_role;

-- zorvin_quazar_faxina:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_quazar_faxina to service_role;

-- zorvin_quazar_noturno:authenticated
grant SELECT on table public.zorvin_quazar_noturno to authenticated;

-- zorvin_quazar_noturno:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_quazar_noturno to service_role;

-- zorvin_quazar_responde:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_quazar_responde to service_role;

-- zorvin_quazar_voz:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_quazar_voz to service_role;

-- zorvin_respostas_automaticas:authenticated
grant REFERENCES, SELECT, TRIGGER, TRUNCATE on table public.zorvin_respostas_automaticas to authenticated;

-- zorvin_respostas_automaticas:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_respostas_automaticas to service_role;

-- zorvin_rodizio:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_rodizio to authenticated;

-- zorvin_rodizio:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_rodizio to service_role;

-- zorvin_sementes:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_sementes to service_role;

-- zorvin_sugestoes:authenticated
grant SELECT on table public.zorvin_sugestoes to authenticated;

-- zorvin_sugestoes:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_sugestoes to service_role;

-- zorvin_sugestoes_id_seq:authenticated
grant SELECT, UPDATE, USAGE on sequence public.zorvin_sugestoes_id_seq to authenticated;

-- zorvin_sugestoes_id_seq:service_role
grant SELECT, UPDATE, USAGE on sequence public.zorvin_sugestoes_id_seq to service_role;

-- zorvin_tarefas:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_tarefas to authenticated;

-- zorvin_tarefas:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_tarefas to service_role;

-- zorvin_tratamentos:authenticated
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_tratamentos to authenticated;

-- zorvin_tratamentos:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_tratamentos to service_role;

-- zorvin_uso_da_ia:authenticated
grant SELECT on table public.zorvin_uso_da_ia to authenticated;

-- zorvin_uso_da_ia:service_role
grant DELETE, INSERT, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.zorvin_uso_da_ia to service_role;

-- zorvin_uso_da_ia_id_seq:authenticated
grant SELECT, UPDATE, USAGE on sequence public.zorvin_uso_da_ia_id_seq to authenticated;

-- zorvin_uso_da_ia_id_seq:service_role
grant SELECT, UPDATE, USAGE on sequence public.zorvin_uso_da_ia_id_seq to service_role;

-- advogados.ativo:authenticated
grant SELECT (ativo) on public.advogados to authenticated;

-- advogados.departamento_id:authenticated
grant SELECT (departamento_id), UPDATE (departamento_id) on public.advogados to authenticated;

-- advogados.foto_url:authenticated
grant SELECT (foto_url) on public.advogados to authenticated;

-- advogados.id:authenticated
grant SELECT (id) on public.advogados to authenticated;

-- advogados.nome:authenticated
grant SELECT (nome) on public.advogados to authenticated;

-- advogados.numero:authenticated
grant SELECT (numero) on public.advogados to authenticated;

-- advogados.setor:authenticated
grant SELECT (setor) on public.advogados to authenticated;

-- zorvin_copiloto_aprendido.texto:authenticated
grant UPDATE (texto) on public.zorvin_copiloto_aprendido to authenticated;

-- zorvin_copiloto_licoes.texto:authenticated
grant UPDATE (texto) on public.zorvin_copiloto_licoes to authenticated;

-- zorvin_quazar_noturno.avaliacao:authenticated
grant UPDATE (avaliacao) on public.zorvin_quazar_noturno to authenticated;

-- zorvin_quazar_noturno.comentario:authenticated
grant UPDATE (comentario) on public.zorvin_quazar_noturno to authenticated;

-- zorvin_tratamentos.desfeito_em:authenticated
grant UPDATE (desfeito_em) on public.zorvin_tratamentos to authenticated;

-- zorvin_tratamentos.desfeito_por:authenticated
grant UPDATE (desfeito_por) on public.zorvin_tratamentos to authenticated;

-- atendentes_do_telefone(p_advogado uuid, p_todos_os_telefones boolean)
revoke all on function public.atendentes_do_telefone(p_advogado uuid, p_todos_os_telefones boolean) from public, anon, authenticated, service_role;

-- atualizar_conversa_apos_mensagem()
revoke all on function public.atualizar_conversa_apos_mensagem() from public, anon, authenticated, service_role;

-- buscar_conversas(p_advogado uuid, p_termo text, p_limite integer, p_todos_os_telefones boolean)
revoke all on function public.buscar_conversas(p_advogado uuid, p_termo text, p_limite integer, p_todos_os_telefones boolean) from public, anon, authenticated, service_role;

-- conversas_por_atendente(p_advogado uuid, p_usuarios uuid[], p_todos boolean, p_limite integer, p_todos_os_telefones boolean)
revoke all on function public.conversas_por_atendente(p_advogado uuid, p_usuarios uuid[], p_todos boolean, p_limite integer, p_todos_os_telefones boolean) from public, anon, authenticated, service_role;

-- is_gestor()
revoke all on function public.is_gestor() from public, anon, authenticated, service_role;

-- limpar_eventos_recebidos()
revoke all on function public.limpar_eventos_recebidos() from public, anon, authenticated, service_role;

-- meus_telefones()
revoke all on function public.meus_telefones() from public, anon, authenticated, service_role;

-- nao_lidas_por_telefone(p_advogado text, p_telefones text[])
revoke all on function public.nao_lidas_por_telefone(p_advogado text, p_telefones text[]) from public, anon, authenticated, service_role;

-- notas_carimbar_atualizado_em()
revoke all on function public.notas_carimbar_atualizado_em() from public, anon, authenticated, service_role;

-- painel_dashboard(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_janela_horas numeric, p_telefone uuid, p_departamento bigint)
revoke all on function public.painel_dashboard(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_janela_horas numeric, p_telefone uuid, p_departamento bigint) from public, anon, authenticated, service_role;

-- painel_numeros(p_desde timestamp with time zone)
revoke all on function public.painel_numeros(p_desde timestamp with time zone) from public, anon, authenticated, service_role;

-- pode_ver_conversa(p_telefone_id uuid)
revoke all on function public.pode_ver_conversa(p_telefone_id uuid) from public, anon, authenticated, service_role;

-- salvar_minha_foto(p_url text)
revoke all on function public.salvar_minha_foto(p_url text) from public, anon, authenticated, service_role;

-- zorvin_aberta_ou_aguardando(p_conversa uuid)
revoke all on function public.zorvin_aberta_ou_aguardando(p_conversa uuid) from public, anon, authenticated, service_role;

-- zorvin_acompanhamento_quem()
revoke all on function public.zorvin_acompanhamento_quem() from public, anon, authenticated, service_role;

-- zorvin_acompanhar_funil(p_limite integer, p_por_pessoa integer)
revoke all on function public.zorvin_acompanhar_funil(p_limite integer, p_por_pessoa integer) from public, anon, authenticated, service_role;

-- zorvin_admin()
revoke all on function public.zorvin_admin() from public, anon, authenticated, service_role;

-- zorvin_arquivada_fica_finalizada()
revoke all on function public.zorvin_arquivada_fica_finalizada() from public, anon, authenticated, service_role;

-- zorvin_assuntos_em_ordem()
revoke all on function public.zorvin_assuntos_em_ordem() from public, anon, authenticated, service_role;

-- zorvin_atencao_avisar(p_limite integer, p_por_pessoa integer, p_por_volta integer)
revoke all on function public.zorvin_atencao_avisar(p_limite integer, p_por_pessoa integer, p_por_volta integer) from public, anon, authenticated, service_role;

-- zorvin_atencao_do_contato(p_contato uuid)
revoke all on function public.zorvin_atencao_do_contato(p_contato uuid) from public, anon, authenticated, service_role;

-- zorvin_atencao_fresca(p_horas integer)
revoke all on function public.zorvin_atencao_fresca(p_horas integer) from public, anon, authenticated, service_role;

-- zorvin_atencao_trocar(p_clientes jsonb, p_sem_vantoro boolean)
revoke all on function public.zorvin_atencao_trocar(p_clientes jsonb, p_sem_vantoro boolean) from public, anon, authenticated, service_role;

-- zorvin_atendimento_abre(p_conversa uuid, p_quando timestamp with time zone, p_origem text, p_por uuid, p_resposta timestamp with time zone, OUT o_id uuid, OUT o_protocolo text)
revoke all on function public.zorvin_atendimento_abre(p_conversa uuid, p_quando timestamp with time zone, p_origem text, p_por uuid, p_resposta timestamp with time zone, OUT o_id uuid, OUT o_protocolo text) from public, anon, authenticated, service_role;

-- zorvin_atendimento_ciclos(p_conversa uuid)
revoke all on function public.zorvin_atendimento_ciclos(p_conversa uuid) from public, anon, authenticated, service_role;

-- zorvin_aviso_passa_ao_advogado(p_conversa uuid, p_login text)
revoke all on function public.zorvin_aviso_passa_ao_advogado(p_conversa uuid, p_login text) from public, anon, authenticated, service_role;

-- zorvin_carencia_da_espera()
revoke all on function public.zorvin_carencia_da_espera() from public, anon, authenticated, service_role;

-- zorvin_cartao_confere()
revoke all on function public.zorvin_cartao_confere() from public, anon, authenticated, service_role;

-- zorvin_cartao_historico()
revoke all on function public.zorvin_cartao_historico() from public, anon, authenticated, service_role;

-- zorvin_chave_da_etiqueta(p_nome text)
revoke all on function public.zorvin_chave_da_etiqueta(p_nome text) from public, anon, authenticated, service_role;

-- zorvin_chave_do_assunto(p_nome text)
revoke all on function public.zorvin_chave_do_assunto(p_nome text) from public, anon, authenticated, service_role;

-- zorvin_chave_do_telefone(p_numero text)
revoke all on function public.zorvin_chave_do_telefone(p_numero text) from public, anon, authenticated, service_role;

-- zorvin_clientes_sem_resposta()
revoke all on function public.zorvin_clientes_sem_resposta() from public, anon, authenticated, service_role;

-- zorvin_contar_situacoes(p_telefone uuid, p_responsaveis uuid[], p_sem_responsavel boolean)
revoke all on function public.zorvin_contar_situacoes(p_telefone uuid, p_responsaveis uuid[], p_sem_responsavel boolean) from public, anon, authenticated, service_role;

-- zorvin_controle_atendimento(p_dias integer, p_limite integer, p_finalizados integer)
revoke all on function public.zorvin_controle_atendimento(p_dias integer, p_limite integer, p_finalizados integer) from public, anon, authenticated, service_role;

-- zorvin_conversa_tag_automatica_travada()
revoke all on function public.zorvin_conversa_tag_automatica_travada() from public, anon, authenticated, service_role;

-- zorvin_copiloto_aprendido_quem()
revoke all on function public.zorvin_copiloto_aprendido_quem() from public, anon, authenticated, service_role;

-- zorvin_copiloto_exemplos(p_conversa uuid, p_texto text, p_limite integer)
revoke all on function public.zorvin_copiloto_exemplos(p_conversa uuid, p_texto text, p_limite integer) from public, anon, authenticated, service_role;

-- zorvin_copiloto_ler_de_novo(p_id uuid)
revoke all on function public.zorvin_copiloto_ler_de_novo(p_id uuid) from public, anon, authenticated, service_role;

-- zorvin_copiloto_licao_quem()
revoke all on function public.zorvin_copiloto_licao_quem() from public, anon, authenticated, service_role;

-- zorvin_copiloto_para_aprender(p_minimo integer, p_horas integer)
revoke all on function public.zorvin_copiloto_para_aprender(p_minimo integer, p_horas integer) from public, anon, authenticated, service_role;

-- zorvin_copiloto_pedaco(p_aprendido uuid, p_limite integer)
revoke all on function public.zorvin_copiloto_pedaco(p_aprendido uuid, p_limite integer) from public, anon, authenticated, service_role;

-- zorvin_copiloto_quem()
revoke all on function public.zorvin_copiloto_quem() from public, anon, authenticated, service_role;

-- zorvin_devolver_a_quem_voltou(p_pessoa uuid)
revoke all on function public.zorvin_devolver_a_quem_voltou(p_pessoa uuid) from public, anon, authenticated, service_role;

-- zorvin_devolver_o_que_era_de(p_pessoa uuid)
revoke all on function public.zorvin_devolver_o_que_era_de(p_pessoa uuid) from public, anon, authenticated, service_role;

-- zorvin_distribuir_conversa(p_conversa uuid, p_id_uazapi text)
revoke all on function public.zorvin_distribuir_conversa(p_conversa uuid, p_id_uazapi text) from public, anon, authenticated, service_role;

-- zorvin_etiqueta_automatica_travada()
revoke all on function public.zorvin_etiqueta_automatica_travada() from public, anon, authenticated, service_role;

-- zorvin_etiqueta_nome_padrao()
revoke all on function public.zorvin_etiqueta_nome_padrao() from public, anon, authenticated, service_role;

-- zorvin_etiquetas_do_vantoro(p_clientes jsonb, p_repasse_ok boolean)
revoke all on function public.zorvin_etiquetas_do_vantoro(p_clientes jsonb, p_repasse_ok boolean) from public, anon, authenticated, service_role;

-- zorvin_expediente_do_dia(p_semana jsonb, p_dia date)
revoke all on function public.zorvin_expediente_do_dia(p_semana jsonb, p_dia date) from public, anon, authenticated, service_role;

-- zorvin_faxina_assunto(p_qual text)
revoke all on function public.zorvin_faxina_assunto(p_qual text) from public, anon, authenticated, service_role;

-- zorvin_faxina_confirmar(p_limite integer)
revoke all on function public.zorvin_faxina_confirmar(p_limite integer) from public, anon, authenticated, service_role;

-- zorvin_faxina_finalizar(p_conversa uuid, p_qual text, p_obs text, p_cliente_ate_id uuid)
revoke all on function public.zorvin_faxina_finalizar(p_conversa uuid, p_qual text, p_obs text, p_cliente_ate_id uuid) from public, anon, authenticated, service_role;

-- zorvin_faxina_para_ler(p_limite integer, p_dias integer)
revoke all on function public.zorvin_faxina_para_ler(p_limite integer, p_dias integer) from public, anon, authenticated, service_role;

-- zorvin_faxina_quietas(p_dias integer, p_limite integer)
revoke all on function public.zorvin_faxina_quietas(p_dias integer, p_limite integer) from public, anon, authenticated, service_role;

-- zorvin_faxina_retomadas_da_vez(p_por_hora integer, p_limite integer, p_dias integer)
revoke all on function public.zorvin_faxina_retomadas_da_vez(p_por_hora integer, p_limite integer, p_dias integer) from public, anon, authenticated, service_role;

-- zorvin_fila_confere_quem_edita()
revoke all on function public.zorvin_fila_confere_quem_edita() from public, anon, authenticated, service_role;

-- zorvin_fora_do_horario_confere()
revoke all on function public.zorvin_fora_do_horario_confere() from public, anon, authenticated, service_role;

-- zorvin_formatar_protocolo(p_numero bigint, p_quando timestamp with time zone)
revoke all on function public.zorvin_formatar_protocolo(p_numero bigint, p_quando timestamp with time zone) from public, anon, authenticated, service_role;

-- zorvin_funil_cliente_novo()
revoke all on function public.zorvin_funil_cliente_novo() from public, anon, authenticated, service_role;

-- zorvin_funil_do_telefone(p_telefone uuid, p_ligar boolean)
revoke all on function public.zorvin_funil_do_telefone(p_telefone uuid, p_ligar boolean) from public, anon, authenticated, service_role;

-- zorvin_funil_para_a_ia(p_limite integer, p_quieto_min integer)
revoke all on function public.zorvin_funil_para_a_ia(p_limite integer, p_quieto_min integer) from public, anon, authenticated, service_role;

-- zorvin_funil_trazer(p_departamento bigint, p_dias integer, p_telefone uuid)
revoke all on function public.zorvin_funil_trazer(p_departamento bigint, p_dias integer, p_telefone uuid) from public, anon, authenticated, service_role;

-- zorvin_gasto_da_ia(p_dias integer)
revoke all on function public.zorvin_gasto_da_ia(p_dias integer) from public, anon, authenticated, service_role;

-- zorvin_horario_de(p_semana jsonb, p_fuso text, p_quando timestamp with time zone)
revoke all on function public.zorvin_horario_de(p_semana jsonb, p_fuso text, p_quando timestamp with time zone) from public, anon, authenticated, service_role;

-- zorvin_ia_do_funil(p_departamento bigint, p_telefone uuid, p_ligar boolean, p_de_novo boolean)
revoke all on function public.zorvin_ia_do_funil(p_departamento bigint, p_telefone uuid, p_ligar boolean, p_de_novo boolean) from public, anon, authenticated, service_role;

-- zorvin_linha_caida_desde(p_advogado uuid)
revoke all on function public.zorvin_linha_caida_desde(p_advogado uuid) from public, anon, authenticated, service_role;

-- zorvin_marcar_espera()
revoke all on function public.zorvin_marcar_espera() from public, anon, authenticated, service_role;

-- zorvin_mensagens_da_equipe(p_desde date, p_limite integer)
revoke all on function public.zorvin_mensagens_da_equipe(p_desde date, p_limite integer) from public, anon, authenticated, service_role;

-- zorvin_minutos_no_expediente(p_semana jsonb, p_fuso text, p_desde timestamp with time zone, p_ate timestamp with time zone)
revoke all on function public.zorvin_minutos_no_expediente(p_semana jsonb, p_fuso text, p_desde timestamp with time zone, p_ate timestamp with time zone) from public, anon, authenticated, service_role;

-- zorvin_nome_da_etiqueta(p_nome text)
revoke all on function public.zorvin_nome_da_etiqueta(p_nome text) from public, anon, authenticated, service_role;

-- zorvin_nome_em_maiusculas()
revoke all on function public.zorvin_nome_em_maiusculas() from public, anon, authenticated, service_role;

-- zorvin_ordenar_assuntos()
revoke all on function public.zorvin_ordenar_assuntos() from public, anon, authenticated, service_role;

-- zorvin_pede_atencao(p_contato uuid)
revoke all on function public.zorvin_pede_atencao(p_contato uuid) from public, anon, authenticated, service_role;

-- zorvin_prazo_dos_protocolos(p_ids uuid[], p_agora timestamp with time zone)
revoke all on function public.zorvin_prazo_dos_protocolos(p_ids uuid[], p_agora timestamp with time zone) from public, anon, authenticated, service_role;

-- zorvin_proximo_protocolo(p_quando timestamp with time zone)
revoke all on function public.zorvin_proximo_protocolo(p_quando timestamp with time zone) from public, anon, authenticated, service_role;

-- zorvin_quazar_de_dia_pendentes(p_limite integer, p_quieto_s integer)
revoke all on function public.zorvin_quazar_de_dia_pendentes(p_limite integer, p_quieto_s integer) from public, anon, authenticated, service_role;

-- zorvin_quazar_noturno_avaliado()
revoke all on function public.zorvin_quazar_noturno_avaliado() from public, anon, authenticated, service_role;

-- zorvin_quazar_noturno_pendentes(p_limite integer, p_quieto_s integer)
revoke all on function public.zorvin_quazar_noturno_pendentes(p_limite integer, p_quieto_s integer) from public, anon, authenticated, service_role;

-- zorvin_quazar_responde_confirmar(p_limite integer)
revoke all on function public.zorvin_quazar_responde_confirmar(p_limite integer) from public, anon, authenticated, service_role;

-- zorvin_quazar_responde_pendentes(p_limite integer, p_por_hora integer)
revoke all on function public.zorvin_quazar_responde_pendentes(p_limite integer, p_por_hora integer) from public, anon, authenticated, service_role;

-- zorvin_quem_sai_devolve()
revoke all on function public.zorvin_quem_sai_devolve() from public, anon, authenticated, service_role;

-- zorvin_recontar_espera(p_conversa uuid)
revoke all on function public.zorvin_recontar_espera(p_conversa uuid) from public, anon, authenticated, service_role;

-- zorvin_recontar_situacao(p_conversa uuid)
revoke all on function public.zorvin_recontar_situacao(p_conversa uuid) from public, anon, authenticated, service_role;

-- zorvin_relatorio_atendimentos(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer)
revoke all on function public.zorvin_relatorio_atendimentos(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer) from public, anon, authenticated, service_role;

-- zorvin_relatorio_funil(p_desde timestamp with time zone, p_ate timestamp with time zone, p_departamento bigint, p_telefone uuid)
revoke all on function public.zorvin_relatorio_funil(p_desde timestamp with time zone, p_ate timestamp with time zone, p_departamento bigint, p_telefone uuid) from public, anon, authenticated, service_role;

-- zorvin_relatorio_responsaveis(p_telefone uuid, p_departamento bigint, p_fuso text)
revoke all on function public.zorvin_relatorio_responsaveis(p_telefone uuid, p_departamento bigint, p_fuso text) from public, anon, authenticated, service_role;

-- zorvin_relatorio_sugestoes(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint)
revoke all on function public.zorvin_relatorio_sugestoes(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint) from public, anon, authenticated, service_role;

-- zorvin_relatorio_tratados(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer)
revoke all on function public.zorvin_relatorio_tratados(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer) from public, anon, authenticated, service_role;

-- zorvin_responder_fora_do_horario(p_conversa uuid, p_id_uazapi text)
revoke all on function public.zorvin_responder_fora_do_horario(p_conversa uuid, p_id_uazapi text) from public, anon, authenticated, service_role;

-- zorvin_rodizio_carimbo()
revoke all on function public.zorvin_rodizio_carimbo() from public, anon, authenticated, service_role;

-- zorvin_rodizio_pessoas()
revoke all on function public.zorvin_rodizio_pessoas() from public, anon, authenticated, service_role;

-- zorvin_saude()
revoke all on function public.zorvin_saude() from public, anon, authenticated, service_role;

-- zorvin_sem_acento(t text)
revoke all on function public.zorvin_sem_acento(t text) from public, anon, authenticated, service_role;

-- zorvin_situacao_da_mensagem()
revoke all on function public.zorvin_situacao_da_mensagem() from public, anon, authenticated, service_role;

-- zorvin_situacao_desfeita()
revoke all on function public.zorvin_situacao_desfeita() from public, anon, authenticated, service_role;

-- zorvin_situacao_do_clique()
revoke all on function public.zorvin_situacao_do_clique() from public, anon, authenticated, service_role;

-- zorvin_situacao_fora_da_regra(p_conversa uuid)
revoke all on function public.zorvin_situacao_fora_da_regra(p_conversa uuid) from public, anon, authenticated, service_role;

-- zorvin_situacao_guardada()
revoke all on function public.zorvin_situacao_guardada() from public, anon, authenticated, service_role;

-- zorvin_tarefa_quem()
revoke all on function public.zorvin_tarefa_quem() from public, anon, authenticated, service_role;

-- zorvin_tratada_no_relogio_do_banco()
revoke all on function public.zorvin_tratada_no_relogio_do_banco() from public, anon, authenticated, service_role;

-- zorvin_tratamento_quem()
revoke all on function public.zorvin_tratamento_quem() from public, anon, authenticated, service_role;

-- zorvin_usuario_novo()
revoke all on function public.zorvin_usuario_novo() from public, anon, authenticated, service_role;

-- zorvin_ve_no_funil(p_contato uuid, p_departamento bigint)
revoke all on function public.zorvin_ve_no_funil(p_contato uuid, p_departamento bigint) from public, anon, authenticated, service_role;

-- zorvin_ve_no_funil(p_contato uuid, p_departamento bigint, p_telefone uuid)
revoke all on function public.zorvin_ve_no_funil(p_contato uuid, p_departamento bigint, p_telefone uuid) from public, anon, authenticated, service_role;

-- zorvin_ve_o_telefone(p_usuario uuid, p_telefone uuid)
revoke all on function public.zorvin_ve_o_telefone(p_usuario uuid, p_telefone uuid) from public, anon, authenticated, service_role;

-- atendentes_do_telefone(p_advogado uuid, p_todos_os_telefones boolean):authenticated
grant execute on function public.atendentes_do_telefone(p_advogado uuid, p_todos_os_telefones boolean) to authenticated;

-- atendentes_do_telefone(p_advogado uuid, p_todos_os_telefones boolean):service_role
grant execute on function public.atendentes_do_telefone(p_advogado uuid, p_todos_os_telefones boolean) to service_role;

-- atualizar_conversa_apos_mensagem():authenticated
grant execute on function public.atualizar_conversa_apos_mensagem() to authenticated;

-- atualizar_conversa_apos_mensagem():public
grant execute on function public.atualizar_conversa_apos_mensagem() to public;

-- atualizar_conversa_apos_mensagem():service_role
grant execute on function public.atualizar_conversa_apos_mensagem() to service_role;

-- buscar_conversas(p_advogado uuid, p_termo text, p_limite integer, p_todos_os_telefones boolean):authenticated
grant execute on function public.buscar_conversas(p_advogado uuid, p_termo text, p_limite integer, p_todos_os_telefones boolean) to authenticated;

-- buscar_conversas(p_advogado uuid, p_termo text, p_limite integer, p_todos_os_telefones boolean):service_role
grant execute on function public.buscar_conversas(p_advogado uuid, p_termo text, p_limite integer, p_todos_os_telefones boolean) to service_role;

-- conversas_por_atendente(p_advogado uuid, p_usuarios uuid[], p_todos boolean, p_limite integer, p_todos_os_telefones boolean):authenticated
grant execute on function public.conversas_por_atendente(p_advogado uuid, p_usuarios uuid[], p_todos boolean, p_limite integer, p_todos_os_telefones boolean) to authenticated;

-- conversas_por_atendente(p_advogado uuid, p_usuarios uuid[], p_todos boolean, p_limite integer, p_todos_os_telefones boolean):service_role
grant execute on function public.conversas_por_atendente(p_advogado uuid, p_usuarios uuid[], p_todos boolean, p_limite integer, p_todos_os_telefones boolean) to service_role;

-- is_gestor():authenticated
grant execute on function public.is_gestor() to authenticated;

-- is_gestor():public
grant execute on function public.is_gestor() to public;

-- is_gestor():service_role
grant execute on function public.is_gestor() to service_role;

-- limpar_eventos_recebidos():service_role
grant execute on function public.limpar_eventos_recebidos() to service_role;

-- meus_telefones():authenticated
grant execute on function public.meus_telefones() to authenticated;

-- meus_telefones():service_role
grant execute on function public.meus_telefones() to service_role;

-- nao_lidas_por_telefone(p_advogado text, p_telefones text[]):authenticated
grant execute on function public.nao_lidas_por_telefone(p_advogado text, p_telefones text[]) to authenticated;

-- nao_lidas_por_telefone(p_advogado text, p_telefones text[]):public
grant execute on function public.nao_lidas_por_telefone(p_advogado text, p_telefones text[]) to public;

-- nao_lidas_por_telefone(p_advogado text, p_telefones text[]):service_role
grant execute on function public.nao_lidas_por_telefone(p_advogado text, p_telefones text[]) to service_role;

-- notas_carimbar_atualizado_em():authenticated
grant execute on function public.notas_carimbar_atualizado_em() to authenticated;

-- notas_carimbar_atualizado_em():public
grant execute on function public.notas_carimbar_atualizado_em() to public;

-- notas_carimbar_atualizado_em():service_role
grant execute on function public.notas_carimbar_atualizado_em() to service_role;

-- painel_dashboard(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_janela_horas numeric, p_telefone uuid, p_departamento bigint):authenticated
grant execute on function public.painel_dashboard(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_janela_horas numeric, p_telefone uuid, p_departamento bigint) to authenticated;

-- painel_dashboard(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_janela_horas numeric, p_telefone uuid, p_departamento bigint):public
grant execute on function public.painel_dashboard(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_janela_horas numeric, p_telefone uuid, p_departamento bigint) to public;

-- painel_dashboard(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_janela_horas numeric, p_telefone uuid, p_departamento bigint):service_role
grant execute on function public.painel_dashboard(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_janela_horas numeric, p_telefone uuid, p_departamento bigint) to service_role;

-- painel_numeros(p_desde timestamp with time zone):authenticated
grant execute on function public.painel_numeros(p_desde timestamp with time zone) to authenticated;

-- painel_numeros(p_desde timestamp with time zone):public
grant execute on function public.painel_numeros(p_desde timestamp with time zone) to public;

-- painel_numeros(p_desde timestamp with time zone):service_role
grant execute on function public.painel_numeros(p_desde timestamp with time zone) to service_role;

-- pode_ver_conversa(p_telefone_id uuid):authenticated
grant execute on function public.pode_ver_conversa(p_telefone_id uuid) to authenticated;

-- pode_ver_conversa(p_telefone_id uuid):service_role
grant execute on function public.pode_ver_conversa(p_telefone_id uuid) to service_role;

-- salvar_minha_foto(p_url text):authenticated
grant execute on function public.salvar_minha_foto(p_url text) to authenticated;

-- salvar_minha_foto(p_url text):service_role
grant execute on function public.salvar_minha_foto(p_url text) to service_role;

-- zorvin_aberta_ou_aguardando(p_conversa uuid):service_role
grant execute on function public.zorvin_aberta_ou_aguardando(p_conversa uuid) to service_role;

-- zorvin_acompanhamento_quem():service_role
grant execute on function public.zorvin_acompanhamento_quem() to service_role;

-- zorvin_acompanhar_funil(p_limite integer, p_por_pessoa integer):service_role
grant execute on function public.zorvin_acompanhar_funil(p_limite integer, p_por_pessoa integer) to service_role;

-- zorvin_admin():authenticated
grant execute on function public.zorvin_admin() to authenticated;

-- zorvin_admin():service_role
grant execute on function public.zorvin_admin() to service_role;

-- zorvin_arquivada_fica_finalizada():service_role
grant execute on function public.zorvin_arquivada_fica_finalizada() to service_role;

-- zorvin_assuntos_em_ordem():authenticated
grant execute on function public.zorvin_assuntos_em_ordem() to authenticated;

-- zorvin_assuntos_em_ordem():service_role
grant execute on function public.zorvin_assuntos_em_ordem() to service_role;

-- zorvin_atencao_avisar(p_limite integer, p_por_pessoa integer, p_por_volta integer):service_role
grant execute on function public.zorvin_atencao_avisar(p_limite integer, p_por_pessoa integer, p_por_volta integer) to service_role;

-- zorvin_atencao_do_contato(p_contato uuid):service_role
grant execute on function public.zorvin_atencao_do_contato(p_contato uuid) to service_role;

-- zorvin_atencao_fresca(p_horas integer):service_role
grant execute on function public.zorvin_atencao_fresca(p_horas integer) to service_role;

-- zorvin_atencao_trocar(p_clientes jsonb, p_sem_vantoro boolean):service_role
grant execute on function public.zorvin_atencao_trocar(p_clientes jsonb, p_sem_vantoro boolean) to service_role;

-- zorvin_atendimento_abre(p_conversa uuid, p_quando timestamp with time zone, p_origem text, p_por uuid, p_resposta timestamp with time zone, OUT o_id uuid, OUT o_protocolo text):service_role
grant execute on function public.zorvin_atendimento_abre(p_conversa uuid, p_quando timestamp with time zone, p_origem text, p_por uuid, p_resposta timestamp with time zone, OUT o_id uuid, OUT o_protocolo text) to service_role;

-- zorvin_atendimento_ciclos(p_conversa uuid):service_role
grant execute on function public.zorvin_atendimento_ciclos(p_conversa uuid) to service_role;

-- zorvin_aviso_passa_ao_advogado(p_conversa uuid, p_login text):service_role
grant execute on function public.zorvin_aviso_passa_ao_advogado(p_conversa uuid, p_login text) to service_role;

-- zorvin_carencia_da_espera():authenticated
grant execute on function public.zorvin_carencia_da_espera() to authenticated;

-- zorvin_carencia_da_espera():service_role
grant execute on function public.zorvin_carencia_da_espera() to service_role;

-- zorvin_cartao_confere():authenticated
grant execute on function public.zorvin_cartao_confere() to authenticated;

-- zorvin_cartao_confere():public
grant execute on function public.zorvin_cartao_confere() to public;

-- zorvin_cartao_confere():service_role
grant execute on function public.zorvin_cartao_confere() to service_role;

-- zorvin_cartao_historico():service_role
grant execute on function public.zorvin_cartao_historico() to service_role;

-- zorvin_chave_da_etiqueta(p_nome text):authenticated
grant execute on function public.zorvin_chave_da_etiqueta(p_nome text) to authenticated;

-- zorvin_chave_da_etiqueta(p_nome text):service_role
grant execute on function public.zorvin_chave_da_etiqueta(p_nome text) to service_role;

-- zorvin_chave_do_assunto(p_nome text):authenticated
grant execute on function public.zorvin_chave_do_assunto(p_nome text) to authenticated;

-- zorvin_chave_do_assunto(p_nome text):service_role
grant execute on function public.zorvin_chave_do_assunto(p_nome text) to service_role;

-- zorvin_chave_do_telefone(p_numero text):authenticated
grant execute on function public.zorvin_chave_do_telefone(p_numero text) to authenticated;

-- zorvin_chave_do_telefone(p_numero text):service_role
grant execute on function public.zorvin_chave_do_telefone(p_numero text) to service_role;

-- zorvin_clientes_sem_resposta():authenticated
grant execute on function public.zorvin_clientes_sem_resposta() to authenticated;

-- zorvin_clientes_sem_resposta():service_role
grant execute on function public.zorvin_clientes_sem_resposta() to service_role;

-- zorvin_contar_situacoes(p_telefone uuid, p_responsaveis uuid[], p_sem_responsavel boolean):authenticated
grant execute on function public.zorvin_contar_situacoes(p_telefone uuid, p_responsaveis uuid[], p_sem_responsavel boolean) to authenticated;

-- zorvin_contar_situacoes(p_telefone uuid, p_responsaveis uuid[], p_sem_responsavel boolean):service_role
grant execute on function public.zorvin_contar_situacoes(p_telefone uuid, p_responsaveis uuid[], p_sem_responsavel boolean) to service_role;

-- zorvin_controle_atendimento(p_dias integer, p_limite integer, p_finalizados integer):service_role
grant execute on function public.zorvin_controle_atendimento(p_dias integer, p_limite integer, p_finalizados integer) to service_role;

-- zorvin_conversa_tag_automatica_travada():service_role
grant execute on function public.zorvin_conversa_tag_automatica_travada() to service_role;

-- zorvin_copiloto_aprendido_quem():service_role
grant execute on function public.zorvin_copiloto_aprendido_quem() to service_role;

-- zorvin_copiloto_exemplos(p_conversa uuid, p_texto text, p_limite integer):authenticated
grant execute on function public.zorvin_copiloto_exemplos(p_conversa uuid, p_texto text, p_limite integer) to authenticated;

-- zorvin_copiloto_exemplos(p_conversa uuid, p_texto text, p_limite integer):service_role
grant execute on function public.zorvin_copiloto_exemplos(p_conversa uuid, p_texto text, p_limite integer) to service_role;

-- zorvin_copiloto_ler_de_novo(p_id uuid):authenticated
grant execute on function public.zorvin_copiloto_ler_de_novo(p_id uuid) to authenticated;

-- zorvin_copiloto_ler_de_novo(p_id uuid):service_role
grant execute on function public.zorvin_copiloto_ler_de_novo(p_id uuid) to service_role;

-- zorvin_copiloto_licao_quem():service_role
grant execute on function public.zorvin_copiloto_licao_quem() to service_role;

-- zorvin_copiloto_para_aprender(p_minimo integer, p_horas integer):service_role
grant execute on function public.zorvin_copiloto_para_aprender(p_minimo integer, p_horas integer) to service_role;

-- zorvin_copiloto_pedaco(p_aprendido uuid, p_limite integer):service_role
grant execute on function public.zorvin_copiloto_pedaco(p_aprendido uuid, p_limite integer) to service_role;

-- zorvin_copiloto_quem():authenticated
grant execute on function public.zorvin_copiloto_quem() to authenticated;

-- zorvin_copiloto_quem():public
grant execute on function public.zorvin_copiloto_quem() to public;

-- zorvin_copiloto_quem():service_role
grant execute on function public.zorvin_copiloto_quem() to service_role;

-- zorvin_devolver_a_quem_voltou(p_pessoa uuid):service_role
grant execute on function public.zorvin_devolver_a_quem_voltou(p_pessoa uuid) to service_role;

-- zorvin_devolver_o_que_era_de(p_pessoa uuid):service_role
grant execute on function public.zorvin_devolver_o_que_era_de(p_pessoa uuid) to service_role;

-- zorvin_distribuir_conversa(p_conversa uuid, p_id_uazapi text):service_role
grant execute on function public.zorvin_distribuir_conversa(p_conversa uuid, p_id_uazapi text) to service_role;

-- zorvin_etiqueta_automatica_travada():service_role
grant execute on function public.zorvin_etiqueta_automatica_travada() to service_role;

-- zorvin_etiqueta_nome_padrao():service_role
grant execute on function public.zorvin_etiqueta_nome_padrao() to service_role;

-- zorvin_etiquetas_do_vantoro(p_clientes jsonb, p_repasse_ok boolean):service_role
grant execute on function public.zorvin_etiquetas_do_vantoro(p_clientes jsonb, p_repasse_ok boolean) to service_role;

-- zorvin_expediente_do_dia(p_semana jsonb, p_dia date):authenticated
grant execute on function public.zorvin_expediente_do_dia(p_semana jsonb, p_dia date) to authenticated;

-- zorvin_expediente_do_dia(p_semana jsonb, p_dia date):service_role
grant execute on function public.zorvin_expediente_do_dia(p_semana jsonb, p_dia date) to service_role;

-- zorvin_faxina_assunto(p_qual text):service_role
grant execute on function public.zorvin_faxina_assunto(p_qual text) to service_role;

-- zorvin_faxina_confirmar(p_limite integer):service_role
grant execute on function public.zorvin_faxina_confirmar(p_limite integer) to service_role;

-- zorvin_faxina_finalizar(p_conversa uuid, p_qual text, p_obs text, p_cliente_ate_id uuid):service_role
grant execute on function public.zorvin_faxina_finalizar(p_conversa uuid, p_qual text, p_obs text, p_cliente_ate_id uuid) to service_role;

-- zorvin_faxina_para_ler(p_limite integer, p_dias integer):service_role
grant execute on function public.zorvin_faxina_para_ler(p_limite integer, p_dias integer) to service_role;

-- zorvin_faxina_quietas(p_dias integer, p_limite integer):service_role
grant execute on function public.zorvin_faxina_quietas(p_dias integer, p_limite integer) to service_role;

-- zorvin_faxina_retomadas_da_vez(p_por_hora integer, p_limite integer, p_dias integer):service_role
grant execute on function public.zorvin_faxina_retomadas_da_vez(p_por_hora integer, p_limite integer, p_dias integer) to service_role;

-- zorvin_fila_confere_quem_edita():authenticated
grant execute on function public.zorvin_fila_confere_quem_edita() to authenticated;

-- zorvin_fila_confere_quem_edita():public
grant execute on function public.zorvin_fila_confere_quem_edita() to public;

-- zorvin_fila_confere_quem_edita():service_role
grant execute on function public.zorvin_fila_confere_quem_edita() to service_role;

-- zorvin_fora_do_horario_confere():authenticated
grant execute on function public.zorvin_fora_do_horario_confere() to authenticated;

-- zorvin_fora_do_horario_confere():public
grant execute on function public.zorvin_fora_do_horario_confere() to public;

-- zorvin_fora_do_horario_confere():service_role
grant execute on function public.zorvin_fora_do_horario_confere() to service_role;

-- zorvin_formatar_protocolo(p_numero bigint, p_quando timestamp with time zone):authenticated
grant execute on function public.zorvin_formatar_protocolo(p_numero bigint, p_quando timestamp with time zone) to authenticated;

-- zorvin_formatar_protocolo(p_numero bigint, p_quando timestamp with time zone):service_role
grant execute on function public.zorvin_formatar_protocolo(p_numero bigint, p_quando timestamp with time zone) to service_role;

-- zorvin_funil_cliente_novo():service_role
grant execute on function public.zorvin_funil_cliente_novo() to service_role;

-- zorvin_funil_do_telefone(p_telefone uuid, p_ligar boolean):authenticated
grant execute on function public.zorvin_funil_do_telefone(p_telefone uuid, p_ligar boolean) to authenticated;

-- zorvin_funil_do_telefone(p_telefone uuid, p_ligar boolean):service_role
grant execute on function public.zorvin_funil_do_telefone(p_telefone uuid, p_ligar boolean) to service_role;

-- zorvin_funil_para_a_ia(p_limite integer, p_quieto_min integer):service_role
grant execute on function public.zorvin_funil_para_a_ia(p_limite integer, p_quieto_min integer) to service_role;

-- zorvin_funil_trazer(p_departamento bigint, p_dias integer, p_telefone uuid):authenticated
grant execute on function public.zorvin_funil_trazer(p_departamento bigint, p_dias integer, p_telefone uuid) to authenticated;

-- zorvin_funil_trazer(p_departamento bigint, p_dias integer, p_telefone uuid):service_role
grant execute on function public.zorvin_funil_trazer(p_departamento bigint, p_dias integer, p_telefone uuid) to service_role;

-- zorvin_gasto_da_ia(p_dias integer):authenticated
grant execute on function public.zorvin_gasto_da_ia(p_dias integer) to authenticated;

-- zorvin_gasto_da_ia(p_dias integer):service_role
grant execute on function public.zorvin_gasto_da_ia(p_dias integer) to service_role;

-- zorvin_horario_de(p_semana jsonb, p_fuso text, p_quando timestamp with time zone):authenticated
grant execute on function public.zorvin_horario_de(p_semana jsonb, p_fuso text, p_quando timestamp with time zone) to authenticated;

-- zorvin_horario_de(p_semana jsonb, p_fuso text, p_quando timestamp with time zone):service_role
grant execute on function public.zorvin_horario_de(p_semana jsonb, p_fuso text, p_quando timestamp with time zone) to service_role;

-- zorvin_ia_do_funil(p_departamento bigint, p_telefone uuid, p_ligar boolean, p_de_novo boolean):authenticated
grant execute on function public.zorvin_ia_do_funil(p_departamento bigint, p_telefone uuid, p_ligar boolean, p_de_novo boolean) to authenticated;

-- zorvin_ia_do_funil(p_departamento bigint, p_telefone uuid, p_ligar boolean, p_de_novo boolean):service_role
grant execute on function public.zorvin_ia_do_funil(p_departamento bigint, p_telefone uuid, p_ligar boolean, p_de_novo boolean) to service_role;

-- zorvin_linha_caida_desde(p_advogado uuid):service_role
grant execute on function public.zorvin_linha_caida_desde(p_advogado uuid) to service_role;

-- zorvin_marcar_espera():authenticated
grant execute on function public.zorvin_marcar_espera() to authenticated;

-- zorvin_marcar_espera():public
grant execute on function public.zorvin_marcar_espera() to public;

-- zorvin_marcar_espera():service_role
grant execute on function public.zorvin_marcar_espera() to service_role;

-- zorvin_mensagens_da_equipe(p_desde date, p_limite integer):service_role
grant execute on function public.zorvin_mensagens_da_equipe(p_desde date, p_limite integer) to service_role;

-- zorvin_minutos_no_expediente(p_semana jsonb, p_fuso text, p_desde timestamp with time zone, p_ate timestamp with time zone):authenticated
grant execute on function public.zorvin_minutos_no_expediente(p_semana jsonb, p_fuso text, p_desde timestamp with time zone, p_ate timestamp with time zone) to authenticated;

-- zorvin_minutos_no_expediente(p_semana jsonb, p_fuso text, p_desde timestamp with time zone, p_ate timestamp with time zone):service_role
grant execute on function public.zorvin_minutos_no_expediente(p_semana jsonb, p_fuso text, p_desde timestamp with time zone, p_ate timestamp with time zone) to service_role;

-- zorvin_nome_da_etiqueta(p_nome text):authenticated
grant execute on function public.zorvin_nome_da_etiqueta(p_nome text) to authenticated;

-- zorvin_nome_da_etiqueta(p_nome text):service_role
grant execute on function public.zorvin_nome_da_etiqueta(p_nome text) to service_role;

-- zorvin_nome_em_maiusculas():service_role
grant execute on function public.zorvin_nome_em_maiusculas() to service_role;

-- zorvin_ordenar_assuntos():authenticated
grant execute on function public.zorvin_ordenar_assuntos() to authenticated;

-- zorvin_ordenar_assuntos():service_role
grant execute on function public.zorvin_ordenar_assuntos() to service_role;

-- zorvin_pede_atencao(p_contato uuid):service_role
grant execute on function public.zorvin_pede_atencao(p_contato uuid) to service_role;

-- zorvin_prazo_dos_protocolos(p_ids uuid[], p_agora timestamp with time zone):authenticated
grant execute on function public.zorvin_prazo_dos_protocolos(p_ids uuid[], p_agora timestamp with time zone) to authenticated;

-- zorvin_prazo_dos_protocolos(p_ids uuid[], p_agora timestamp with time zone):service_role
grant execute on function public.zorvin_prazo_dos_protocolos(p_ids uuid[], p_agora timestamp with time zone) to service_role;

-- zorvin_proximo_protocolo(p_quando timestamp with time zone):service_role
grant execute on function public.zorvin_proximo_protocolo(p_quando timestamp with time zone) to service_role;

-- zorvin_quazar_de_dia_pendentes(p_limite integer, p_quieto_s integer):service_role
grant execute on function public.zorvin_quazar_de_dia_pendentes(p_limite integer, p_quieto_s integer) to service_role;

-- zorvin_quazar_noturno_avaliado():service_role
grant execute on function public.zorvin_quazar_noturno_avaliado() to service_role;

-- zorvin_quazar_noturno_pendentes(p_limite integer, p_quieto_s integer):service_role
grant execute on function public.zorvin_quazar_noturno_pendentes(p_limite integer, p_quieto_s integer) to service_role;

-- zorvin_quazar_responde_confirmar(p_limite integer):service_role
grant execute on function public.zorvin_quazar_responde_confirmar(p_limite integer) to service_role;

-- zorvin_quazar_responde_pendentes(p_limite integer, p_por_hora integer):service_role
grant execute on function public.zorvin_quazar_responde_pendentes(p_limite integer, p_por_hora integer) to service_role;

-- zorvin_quem_sai_devolve():service_role
grant execute on function public.zorvin_quem_sai_devolve() to service_role;

-- zorvin_recontar_espera(p_conversa uuid):authenticated
grant execute on function public.zorvin_recontar_espera(p_conversa uuid) to authenticated;

-- zorvin_recontar_espera(p_conversa uuid):service_role
grant execute on function public.zorvin_recontar_espera(p_conversa uuid) to service_role;

-- zorvin_recontar_situacao(p_conversa uuid):service_role
grant execute on function public.zorvin_recontar_situacao(p_conversa uuid) to service_role;

-- zorvin_relatorio_atendimentos(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer):authenticated
grant execute on function public.zorvin_relatorio_atendimentos(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer) to authenticated;

-- zorvin_relatorio_atendimentos(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer):service_role
grant execute on function public.zorvin_relatorio_atendimentos(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer) to service_role;

-- zorvin_relatorio_funil(p_desde timestamp with time zone, p_ate timestamp with time zone, p_departamento bigint, p_telefone uuid):authenticated
grant execute on function public.zorvin_relatorio_funil(p_desde timestamp with time zone, p_ate timestamp with time zone, p_departamento bigint, p_telefone uuid) to authenticated;

-- zorvin_relatorio_funil(p_desde timestamp with time zone, p_ate timestamp with time zone, p_departamento bigint, p_telefone uuid):service_role
grant execute on function public.zorvin_relatorio_funil(p_desde timestamp with time zone, p_ate timestamp with time zone, p_departamento bigint, p_telefone uuid) to service_role;

-- zorvin_relatorio_responsaveis(p_telefone uuid, p_departamento bigint, p_fuso text):authenticated
grant execute on function public.zorvin_relatorio_responsaveis(p_telefone uuid, p_departamento bigint, p_fuso text) to authenticated;

-- zorvin_relatorio_responsaveis(p_telefone uuid, p_departamento bigint, p_fuso text):service_role
grant execute on function public.zorvin_relatorio_responsaveis(p_telefone uuid, p_departamento bigint, p_fuso text) to service_role;

-- zorvin_relatorio_sugestoes(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint):authenticated
grant execute on function public.zorvin_relatorio_sugestoes(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint) to authenticated;

-- zorvin_relatorio_sugestoes(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint):service_role
grant execute on function public.zorvin_relatorio_sugestoes(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint) to service_role;

-- zorvin_relatorio_tratados(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer):authenticated
grant execute on function public.zorvin_relatorio_tratados(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer) to authenticated;

-- zorvin_relatorio_tratados(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer):service_role
grant execute on function public.zorvin_relatorio_tratados(p_desde timestamp with time zone, p_ate timestamp with time zone, p_quem uuid, p_fuso text, p_telefone uuid, p_departamento bigint, p_limite integer) to service_role;

-- zorvin_responder_fora_do_horario(p_conversa uuid, p_id_uazapi text):service_role
grant execute on function public.zorvin_responder_fora_do_horario(p_conversa uuid, p_id_uazapi text) to service_role;

-- zorvin_rodizio_carimbo():authenticated
grant execute on function public.zorvin_rodizio_carimbo() to authenticated;

-- zorvin_rodizio_carimbo():public
grant execute on function public.zorvin_rodizio_carimbo() to public;

-- zorvin_rodizio_carimbo():service_role
grant execute on function public.zorvin_rodizio_carimbo() to service_role;

-- zorvin_rodizio_pessoas():authenticated
grant execute on function public.zorvin_rodizio_pessoas() to authenticated;

-- zorvin_rodizio_pessoas():service_role
grant execute on function public.zorvin_rodizio_pessoas() to service_role;

-- zorvin_saude():authenticated
grant execute on function public.zorvin_saude() to authenticated;

-- zorvin_saude():service_role
grant execute on function public.zorvin_saude() to service_role;

-- zorvin_sem_acento(t text):authenticated
grant execute on function public.zorvin_sem_acento(t text) to authenticated;

-- zorvin_sem_acento(t text):public
grant execute on function public.zorvin_sem_acento(t text) to public;

-- zorvin_sem_acento(t text):service_role
grant execute on function public.zorvin_sem_acento(t text) to service_role;

-- zorvin_situacao_da_mensagem():service_role
grant execute on function public.zorvin_situacao_da_mensagem() to service_role;

-- zorvin_situacao_desfeita():service_role
grant execute on function public.zorvin_situacao_desfeita() to service_role;

-- zorvin_situacao_do_clique():service_role
grant execute on function public.zorvin_situacao_do_clique() to service_role;

-- zorvin_situacao_fora_da_regra(p_conversa uuid):service_role
grant execute on function public.zorvin_situacao_fora_da_regra(p_conversa uuid) to service_role;

-- zorvin_situacao_guardada():service_role
grant execute on function public.zorvin_situacao_guardada() to service_role;

-- zorvin_tarefa_quem():authenticated
grant execute on function public.zorvin_tarefa_quem() to authenticated;

-- zorvin_tarefa_quem():public
grant execute on function public.zorvin_tarefa_quem() to public;

-- zorvin_tarefa_quem():service_role
grant execute on function public.zorvin_tarefa_quem() to service_role;

-- zorvin_tratada_no_relogio_do_banco():authenticated
grant execute on function public.zorvin_tratada_no_relogio_do_banco() to authenticated;

-- zorvin_tratada_no_relogio_do_banco():public
grant execute on function public.zorvin_tratada_no_relogio_do_banco() to public;

-- zorvin_tratada_no_relogio_do_banco():service_role
grant execute on function public.zorvin_tratada_no_relogio_do_banco() to service_role;

-- zorvin_tratamento_quem():authenticated
grant execute on function public.zorvin_tratamento_quem() to authenticated;

-- zorvin_tratamento_quem():public
grant execute on function public.zorvin_tratamento_quem() to public;

-- zorvin_tratamento_quem():service_role
grant execute on function public.zorvin_tratamento_quem() to service_role;

-- zorvin_usuario_novo():service_role
grant execute on function public.zorvin_usuario_novo() to service_role;

-- zorvin_ve_no_funil(p_contato uuid, p_departamento bigint):authenticated
grant execute on function public.zorvin_ve_no_funil(p_contato uuid, p_departamento bigint) to authenticated;

-- zorvin_ve_no_funil(p_contato uuid, p_departamento bigint):public
grant execute on function public.zorvin_ve_no_funil(p_contato uuid, p_departamento bigint) to public;

-- zorvin_ve_no_funil(p_contato uuid, p_departamento bigint):service_role
grant execute on function public.zorvin_ve_no_funil(p_contato uuid, p_departamento bigint) to service_role;

-- zorvin_ve_no_funil(p_contato uuid, p_departamento bigint, p_telefone uuid):authenticated
grant execute on function public.zorvin_ve_no_funil(p_contato uuid, p_departamento bigint, p_telefone uuid) to authenticated;

-- zorvin_ve_no_funil(p_contato uuid, p_departamento bigint, p_telefone uuid):service_role
grant execute on function public.zorvin_ve_no_funil(p_contato uuid, p_departamento bigint, p_telefone uuid) to service_role;

-- zorvin_ve_o_telefone(p_usuario uuid, p_telefone uuid):service_role
grant execute on function public.zorvin_ve_o_telefone(p_usuario uuid, p_telefone uuid) to service_role;

-- conversa_tags
alter publication supabase_realtime add table public.conversa_tags;

-- conversas
alter publication supabase_realtime add table public.conversas;

-- fila_envio
alter publication supabase_realtime add table public.fila_envio;

-- mensagens
alter publication supabase_realtime add table public.mensagens;

-- notas
alter publication supabase_realtime add table public.notas;

-- tags
alter publication supabase_realtime add table public.tags;

-- anexos
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values ('anexos', 'anexos', 't'::boolean, null, null) on conflict (id) do nothing;

-- avatares
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values ('avatares', 'avatares', 't'::boolean, null, null) on conflict (id) do nothing;

-- A HERANÇA FECHADA (o 032): tabela, sequência e função novas não nascem
-- abertas para quem não entrou, e função nova não nasce executável por todos.
alter default privileges for role postgres in schema public revoke all on tables from anon;
alter default privileges for role postgres in schema public revoke all on sequences from anon;
alter default privileges for role postgres in schema public revoke all on functions from anon;
alter default privileges for role postgres revoke execute on functions from public;

-- AS SEMENTES: o pouco que um banco novo precisa já ter, igual para qualquer
-- negócio. Nada do escritório vem para cá: nem assuntos dele, nem o manual
-- do Quazar dele, nem departamentos, telefones ou pessoas.

-- As palavras da casa (o 003): a linha existe sempre, com os padrões.
insert into public.zorvin_palavras (id) values (true) on conflict (id) do nothing;

-- O manual do Quazar (o 024): um começo genérico, que cada cliente reescreve
-- na aba Quazar de Departamentos e acessos.
insert into public.zorvin_copiloto (id, instrucoes) values (true, $manual$QUEM SOMOS
Somos a equipe de atendimento da empresa. Pelo WhatsApp, respondemos clientes sobre pedidos, serviços, agendamentos, documentos e pagamentos.

COMO ESCREVEMOS
- Cordial e direto, como numa conversa de WhatsApp: frases curtas e sem termos técnicos.
- Chamamos o cliente pelo primeiro nome.
- Cumprimentamos só na primeira mensagem do dia.
- No máximo um emoji, e só se o cliente usou.

QUANDO O CLIENTE MANDA DOCUMENTO, FOTO OU ÁUDIO
Confirmamos que recebemos. Se ainda for preciso conferir, dizemos que vamos verificar e retornar.

O QUE NÃO FAZEMOS
- Prometer prazo, valor ou resultado que a equipe não confirmou.
- Passar informação que não está nesta conversa ou neste manual.

QUANDO NÃO SABEMOS
Dizemos que vamos verificar e retornar, sem prometer um prazo que não temos.$manual$)
on conflict (id) do nothing;

-- Os assuntos do "Já tratei": os quatro que o próprio Zorvin usa (a faxina
-- finaliza em SEM RETORNO DO CLIENTE, DÚVIDAS TRATADAS e PROPAGANDA), e o
-- OUTROS, que pede o que foi tratado e fica no fim. O resto, cada cliente cria.
insert into public.zorvin_assuntos (nome, ordem, pede_descricao, fica_no_fim) values
  ('DÚVIDAS TRATADAS', 1, false, false),
  ('PROPAGANDA', 2, false, false),
  ('SEM RETORNO DO CLIENTE', 3, false, false),
  ('OUTROS', 4, true, true);

-- Os feriados nacionais (o 021). Carnaval e Corpus Christi ficam de fora:
-- são ponto facultativo, e quem fecha nesses dias acrescenta pela tela.
insert into public.zorvin_feriados (dia, nome) values
  ('2026-12-25', 'Natal'),
  ('2027-01-01', 'Confraternização Universal'),
  ('2027-03-26', 'Sexta-feira Santa'),
  ('2027-04-21', 'Tiradentes'),
  ('2027-05-01', 'Dia do Trabalho'),
  ('2027-09-07', 'Independência'),
  ('2027-10-12', 'Nossa Senhora Aparecida'),
  ('2027-11-02', 'Finados'),
  ('2027-11-15', 'Proclamação da República'),
  ('2027-11-20', 'Consciência Negra'),
  ('2027-12-25', 'Natal'),
  ('2028-01-01', 'Confraternização Universal'),
  ('2028-04-14', 'Sexta-feira Santa'),
  ('2028-04-21', 'Tiradentes'),
  ('2028-05-01', 'Dia do Trabalho'),
  ('2028-09-07', 'Independência'),
  ('2028-10-12', 'Nossa Senhora Aparecida'),
  ('2028-11-02', 'Finados'),
  ('2028-11-15', 'Proclamação da República'),
  ('2028-11-20', 'Consciência Negra'),
  ('2028-12-25', 'Natal')
on conflict (dia) do nothing;

-- A CONFERÊNCIA
select (select count(*) from pg_tables where schemaname = 'public') as tabelas,
       (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public') as funcoes,
       (select count(*) from pg_policies where schemaname = 'public') as politicas,
       to_regprocedure('public.zorvin_admin()') is not null as tem_a_regra_de_quem_administra,
       exists (select 1 from pg_trigger where tgname = 'zorvin_usuario_novo') as primeira_conta_nasce_administradora,
       (select count(*) from public.zorvin_assuntos) as assuntos_do_ja_tratei;
