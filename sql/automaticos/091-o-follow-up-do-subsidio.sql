-- ============================================================
--  091 — O FOLLOW-UP DO QUAZAR PARA O SUBSÍDIO EM ABERTO (10/12)
-- ============================================================
--
--  Pedido do Rodrigo: para os clientes com tarefa de SUBSÍDIO aberta no
--  Vantoro, o Quazar puxa a conversa sozinho e pede o que a tarefa pede; se o
--  cliente não responder em 12 horas, manda um novo lembrete ("um follow-up
--  inteligente"), só no horário comercial (9h às 18h, segunda a sexta), até 3
--  vezes sem resposta. Cada mensagem dele conta como tentativa de contato no
--  Vantoro, marcada como automática. Só no Zorvin do escritório.
--
--  O QUE ESTE SCRIPT FAZ
--
--  1. `fila_envio.quazar_subsidio` e `mensagens.quazar_subsidio` (falsas por
--     padrão): a marca da mensagem do follow-up. A ponte copia da fila para a
--     mensagem (`gravarEnviadaNoHistorico`), e ela entra também `automatica` e
--     `pelo_quazar` (059): não tira o cliente da fila de espera nem muda a aba.
--
--  2. `zorvin_quazar_subsidio`: o registro de cada mensagem (e de cada vez que
--     o Quazar ficou calado ou parou). Só a ponte alcança.
--
--  3. `zorvin_quazar_subsidio_pendentes(p_limite, p_por_hora, p_horas,
--     p_maximo)`: quem o Quazar procura agora. Só a ponte chama.
--       • um contato com conversa marcada com a etiqueta automática de um
--         subsídio (075, `tags.automatica like 'subsidio:%'`), num
--         departamento em que o Quazar responde (069), linha ativa e de pé
--         (070), sem grupo nem arquivada;
--       • a conversa escolhida é a da nossa mensagem mais recente, senão a de
--         atividade mais recente;
--       • O CLIENTE NÃO ESTÁ ESPERANDO: a última mensagem dele (em qualquer
--         conversa do contato) é mais velha que a nossa. Quem espera é da
--         equipe (ou do 069);
--       • SÓ QUEM JÁ ESCREVEU AO ESCRITÓRIO alguma vez, e ninguém que pediu
--         para parar de receber mensagens (nos últimos 180 dias);
--       • a nossa última mensagem (de gente ou do Quazar;
--         o aviso automático de audiência não conta) tem `p_horas` ou mais;
--       • nada saindo, nem agendado, na fila de nenhuma conversa do contato;
--       • até `p_maximo` mensagens do Quazar desde a última do cliente. Depois
--         da última, passadas as `p_horas`, a ação é PARAR (uma nota interna,
--         uma vez). A conta recomeça quando o cliente escreve;
--       • só de segunda a sexta, das 9h às 18h de Brasília, fora dos feriados;
--       • até `p_por_hora` por telefone por hora e `p_por_dia` por dia (os
--         telefones do escritório já são quentes: não há aquecimento). O espaço
--         sorteado entre duas mensagens do mesmo telefone é da ponte;
--       • calado há menos de 24 horas, ou com a mensagem que não saiu há menos
--         de 1 hora, espera.
--
--  4. `zorvin_quazar_subsidio_confirmar()`: a mensagem que saiu (ou não), e a
--     reserva presa (a ponte caiu) que sai depois de 10 minutos.
--
--  5. `zorvin_mensagens_da_equipe` (a do 074) passa a trazer também a
--     mensagem do follow-up, com `quem` = 'Quazar' e `quazar_subsidio: true`:
--     é por ela que o Vantoro marca a tentativa. As outras mensagens do Quazar
--     continuam de fora. A versão de referência da função passa a ser a do 091.
--
--  Rodável de novo. Depende do 059, 069, 070, 074 e 075.
-- ============================================================

do $s$
declare
  v_anon boolean := exists (select 1 from pg_roles where rolname = 'anon');
  v_auth boolean := exists (select 1 from pg_roles where rolname = 'authenticated');
  v_srv  boolean := exists (select 1 from pg_roles where rolname = 'service_role');
  f text;
begin
  if to_regclass('public.conversas') is null or to_regclass('public.fila_envio') is null
     or to_regclass('public.mensagens') is null then
    raise notice 'Zorvin: sem as tabelas do Zorvin — script 091 não fez nada.';
    return;
  end if;
  -- 1. AS MARCAS, antes da guarda: as mensagens da equipe (abaixo) as leem,
  --    e o Vantoro não pode perder as tentativas por falta de outro script.
  execute 'alter table public.fila_envio add column if not exists quazar_subsidio boolean not null default false';
  execute 'alter table public.mensagens  add column if not exists quazar_subsidio boolean not null default false';

  if to_regclass('public.zorvin_quazar_responde') is null
     or to_regprocedure('public.zorvin_linha_caida_desde(uuid)') is null
     or not exists (select 1 from information_schema.columns where table_schema = 'public'
                     and table_name = 'tags' and column_name = 'automatica')
     or not exists (select 1 from information_schema.columns where table_schema = 'public'
                     and table_name = 'mensagens' and column_name = 'pelo_quazar') then
    raise notice 'Zorvin: script 091 precisa do 059, 069, 070 e 075.';
    return;
  end if;

  -- 2. O REGISTRO.
  execute $t$
    create table if not exists public.zorvin_quazar_subsidio (
      id            bigserial primary key,
      contato_id    uuid not null references public.contatos(id) on delete cascade,
      conversa_id   uuid references public.conversas(id) on delete set null,
      advogado_id   uuid,
      status        text not null check (status in ('pensando', 'na_fila', 'saiu', 'nao_saiu', 'calada', 'parou')),
      fila_id       uuid,
      motivo        text check (motivo is null or length(motivo) <= 1000),
      contexto      text check (contexto is null or length(contexto) <= 400),
      criado_em     timestamptz not null default now(),
      atualizado_em timestamptz not null default now()
    )$t$;
  execute 'create unique index if not exists zorvin_quazar_subsidio_uma_vez
             on public.zorvin_quazar_subsidio (contato_id) where status in (''pensando'', ''na_fila'')';
  execute 'create index if not exists zorvin_quazar_subsidio_contato
             on public.zorvin_quazar_subsidio (contato_id, criado_em)';
  execute 'create index if not exists zorvin_quazar_subsidio_telefone
             on public.zorvin_quazar_subsidio (advogado_id, criado_em)';
  execute 'alter table public.zorvin_quazar_subsidio enable row level security';
  execute 'revoke all on public.zorvin_quazar_subsidio from public';
  if v_anon then execute 'revoke all on public.zorvin_quazar_subsidio from anon'; end if;
  if v_auth then execute 'revoke all on public.zorvin_quazar_subsidio from authenticated'; end if;
  if v_anon then execute 'revoke all on sequence public.zorvin_quazar_subsidio_id_seq from anon'; end if;
  if v_auth then execute 'revoke all on sequence public.zorvin_quazar_subsidio_id_seq from authenticated'; end if;
  if v_srv then
    execute 'grant all on public.zorvin_quazar_subsidio to service_role';
    execute 'grant all on sequence public.zorvin_quazar_subsidio_id_seq to service_role';
  end if;

  -- 3. QUEM O QUAZAR PROCURA AGORA. (`p_agora` é só para a prova.)
  execute 'drop function if exists public.zorvin_quazar_subsidio_pendentes(integer, integer, integer, integer)';
  execute 'drop function if exists public.zorvin_quazar_subsidio_pendentes(integer, integer, integer, integer, timestamptz)';
  execute $x$
create or replace function public.zorvin_quazar_subsidio_pendentes(
  p_limite integer default 3, p_por_hora integer default 6,
  p_horas integer default 12, p_maximo integer default 3,
  p_agora timestamptz default null, p_por_dia integer default 40)
returns jsonb language plpgsql stable security definer set search_path = public as $f$
declare
  v_agora  timestamptz := coalesce(p_agora, now());
  v_local  timestamp := coalesce(p_agora, now()) at time zone 'America/Sao_Paulo';
  v_out    jsonb := '[]'::jsonb;
  v_caidas jsonb := '{}'::jsonb;
  v_caida  text;
  v_ja     integer;
  r        record;
begin
  -- SÓ NO HORÁRIO COMERCIAL: de segunda a sexta, das 9h às 18h, fora dos feriados.
  if extract(isodow from v_local) not between 1 and 5
     or v_local::time < time '09:00' or v_local::time >= time '18:00'
     or exists (select 1 from public.zorvin_feriados h where h.dia = v_local::date) then
    return v_out;
  end if;

  for r in
    with elegiveis as (
      select distinct c.id, c.contato_id, c.advogado_id, c.ultima_atividade
        from public.conversa_tags ctg
        join public.tags t on t.id = ctg.tag_id and t.automatica like 'subsidio:%'
        join public.conversas c on c.id = ctg.conversa_id
        join public.advogados a on a.id = c.advogado_id and a.ativo is not false
        join public.zorvin_quazar_responde rs on rs.departamento_id = a.departamento_id and rs.ligado
        join public.contatos ct on ct.id = c.contato_id and ct.numero not like 'grupo:%'
       where coalesce((to_jsonb(c) ->> 'arquivada')::boolean, false) = false
    ),
    contatos_alvo as (select distinct contato_id from elegiveis),
    tempos as (
      select ca.contato_id,
             max(m.criado_em) filter (where m.origem = 'contato') as ultima_cliente,
             max(m.criado_em) filter (where m.origem = 'advogado'
                                        and not coalesce(m.apagada, false)
                                        and (not coalesce(m.automatica, false) or coalesce(m.pelo_quazar, false))) as ultima_nossa
        from contatos_alvo ca
        join public.conversas c2 on c2.contato_id = ca.contato_id
        left join public.mensagens m on m.conversa_id = c2.id
       group by ca.contato_id
    ),
    escolhida as (
      select distinct on (e.contato_id) e.contato_id, e.id as conversa_id, e.advogado_id
        from elegiveis e
       order by e.contato_id,
                (select max(m.criado_em) from public.mensagens m
                  where m.conversa_id = e.id and m.origem = 'advogado') desc nulls last,
                e.ultima_atividade desc nulls last, e.id
    )
    select es.contato_id, es.conversa_id, es.advogado_id, tp.ultima_cliente, tp.ultima_nossa,
           (select count(*) from public.zorvin_quazar_subsidio q
             where q.contato_id = es.contato_id and q.status in ('pensando', 'na_fila', 'saiu')
               and q.criado_em > coalesce(tp.ultima_cliente, '-infinity'::timestamptz)) as tentativas
      from escolhida es
      join tempos tp on tp.contato_id = es.contato_id
     where
       -- SÓ QUEM JÁ ESCREVEU AO ESCRITÓRIO (tem o número; mensagem a quem nunca
       -- falou conosco é o que mais leva a denúncia e bloqueio).
       tp.ultima_cliente is not null
       -- NINGUÉM QUE PEDIU PARA PARAR (em qualquer conversa, nos últimos 180 dias).
       and not exists (select 1 from public.mensagens mx join public.conversas cx on cx.id = mx.conversa_id
                        where cx.contato_id = es.contato_id and mx.origem = 'contato'
                          and mx.criado_em > v_agora - interval '180 days'
                          and mx.texto ~* '(n[aã]o (quero|desejo) (mais )?receber|pare de (me )?(mandar|enviar)|parem de (me )?(mandar|enviar)|me (tire|tira|remova|exclua) d|descadastr|n[aã]o me (mande|envie|chame) mais|bloquear (esse|este) n)')
       -- O CLIENTE NÃO ESTÁ ESPERANDO (quem espera é da equipe, ou do 069).
       and (tp.ultima_nossa is not null and tp.ultima_nossa > tp.ultima_cliente)
       -- A NOSSA ÚLTIMA TEM AS HORAS.
       and (tp.ultima_nossa <= v_agora - make_interval(hours => greatest(p_horas, 1)))
       -- NADA SAINDO NEM AGENDADO EM NENHUMA CONVERSA DO CONTATO.
       and not exists (select 1 from public.fila_envio fe join public.conversas c3 on c3.id = fe.conversa_id
                        where c3.contato_id = es.contato_id and fe.status in ('pendente', 'enviando'))
       -- UMA VEZ SÓ: nada reservado nem a caminho.
       and not exists (select 1 from public.zorvin_quazar_subsidio q
                        where q.contato_id = es.contato_id and q.status in ('pensando', 'na_fila'))
       -- PAROU (depois das três sem resposta): até o cliente escrever.
       and not exists (select 1 from public.zorvin_quazar_subsidio q
                        where q.contato_id = es.contato_id and q.status = 'parou'
                          and q.criado_em > coalesce(tp.ultima_cliente, '-infinity'::timestamptz))
       -- CALADO HÁ MENOS DE 24 HORAS, OU A QUE NÃO SAIU HÁ MENOS DE 1 HORA: espera.
       and not exists (select 1 from public.zorvin_quazar_subsidio q
                        where q.contato_id = es.contato_id
                          and ((q.status = 'calada' and q.criado_em > v_agora - interval '24 hours')
                            or (q.status = 'nao_saiu' and q.criado_em > v_agora - interval '1 hour')))
     order by tp.ultima_nossa nulls first, es.contato_id
  loop
    exit when jsonb_array_length(v_out) >= greatest(p_limite, 0);
    -- A LINHA CAÍDA (070): nada sai por ela.
    v_caida := v_caidas ->> r.advogado_id::text;
    if v_caida is null then
      v_caida := case when public.zorvin_linha_caida_desde(r.advogado_id) is null then 'viva' else 'caida' end;
      v_caidas := v_caidas || jsonb_build_object(r.advogado_id::text, v_caida);
    end if;
    continue when v_caida = 'caida';
    -- O TETO POR TELEFONE POR HORA (a parada não conta: ela não manda nada).
    if r.tentativas < p_maximo then
      select count(*) into v_ja from public.zorvin_quazar_subsidio q
       where q.advogado_id = r.advogado_id and q.status in ('pensando', 'na_fila', 'saiu')
         and q.criado_em > v_agora - interval '1 hour';
      v_ja := v_ja + (select count(*) from jsonb_array_elements(v_out) e
                       where e ->> 'advogado_id' = r.advogado_id::text and e ->> 'acao' = 'escrever');
      continue when v_ja >= greatest(p_por_hora, 0);
      -- O TETO POR TELEFONE POR DIA (no dia de Brasília).
      select count(*) into v_ja from public.zorvin_quazar_subsidio q
       where q.advogado_id = r.advogado_id and q.status in ('pensando', 'na_fila', 'saiu')
         and (q.criado_em at time zone 'America/Sao_Paulo')::date = v_local::date;
      v_ja := v_ja + (select count(*) from jsonb_array_elements(v_out) e
                       where e ->> 'advogado_id' = r.advogado_id::text and e ->> 'acao' = 'escrever');
      continue when v_ja >= greatest(p_por_dia, 0);
    end if;
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'contato_id', r.contato_id, 'conversa_id', r.conversa_id, 'advogado_id', r.advogado_id,
      'ultima_cliente', r.ultima_cliente, 'ultima_nossa', r.ultima_nossa,
      'tentativas', r.tentativas,
      'acao', case when r.tentativas >= p_maximo then 'parar' else 'escrever' end));
  end loop;
  return v_out;
end
$f$$x$;

  -- 4. A MENSAGEM QUE SAIU, E A RESERVA PRESA.
  execute $x$
create or replace function public.zorvin_quazar_subsidio_confirmar()
returns jsonb language plpgsql volatile security definer set search_path = public as $f$
declare
  v_saiu integer; v_nao integer; v_presas integer;
begin
  with u as (
    update public.zorvin_quazar_subsidio q
       set status = case when fe.status = 'enviada' then 'saiu' else 'nao_saiu' end,
           motivo = case when fe.status = 'enviada' then q.motivo
                         else coalesce(nullif(left(coalesce(fe.erro_detalhe, ''), 900), ''), 'a mensagem não saiu') end,
           atualizado_em = now()
      from public.fila_envio fe
     where q.status = 'na_fila' and fe.id = q.fila_id
       and fe.status in ('enviada', 'erro', 'descartada', 'cancelada')
    returning q.status
  )
  select count(*) filter (where status = 'saiu'), count(*) filter (where status = 'nao_saiu')
    into v_saiu, v_nao from u;
  -- O ITEM DA FILA QUE SUMIU também não saiu.
  update public.zorvin_quazar_subsidio q set status = 'nao_saiu', motivo = 'o item da fila sumiu', atualizado_em = now()
   where q.status = 'na_fila' and q.criado_em < now() - interval '10 minutes'
     and not exists (select 1 from public.fila_envio fe where fe.id = q.fila_id);
  -- A RESERVA PRESA (a ponte caiu no meio): sai depois de 10 minutos.
  delete from public.zorvin_quazar_subsidio q
   where q.status = 'pensando' and q.criado_em < now() - interval '10 minutes';
  get diagnostics v_presas = row_count;
  return jsonb_build_object('saiu', v_saiu, 'nao_saiu', v_nao, 'presas', v_presas);
end
$f$$x$;

  foreach f in array array[
    'public.zorvin_quazar_subsidio_pendentes(integer, integer, integer, integer, timestamptz, integer)',
    'public.zorvin_quazar_subsidio_confirmar()'] loop
    execute format('revoke all on function %s from public', f);
    if v_anon then execute format('revoke all on function %s from anon', f); end if;
    if v_auth then execute format('revoke all on function %s from authenticated', f); end if;
    if v_srv then execute format('grant execute on function %s to service_role', f); end if;
  end loop;
end
$s$;

-- ------------------------------------------------------------
-- 5. AS MENSAGENS DA EQUIPE, COM O FOLLOW-UP (a do 074, mais a mensagem do
--    Quazar marcada `quazar_subsidio`, com `quem` = 'Quazar').
-- ------------------------------------------------------------
do $limpa$
declare r record;
begin
  for r in select oid::regprocedure as f from pg_proc
            where proname = 'zorvin_mensagens_da_equipe'
              and pronamespace = 'public'::regnamespace
  loop execute 'drop function ' || r.f; end loop;
end
$limpa$;

create function public.zorvin_mensagens_da_equipe(
  p_desde  date    default null,
  p_limite integer default 20000
) returns jsonb
language plpgsql
stable
set search_path = public
as $fn$
declare
  v_desde  date    := coalesce(p_desde, (now() at time zone 'America/Sao_Paulo')::date - 30);
  v_limite integer := greatest(coalesce(p_limite, 20000), 1);
  v_linhas jsonb;
  v_cortou boolean;
begin
  with
  candidatas as (
    select m.id, m.conversa_id, m.criado_em, m.enviado_por, m.enviado_por_id,
           coalesce(m.quazar_subsidio, false) as quazar_subsidio,
           (m.criado_em at time zone 'America/Sao_Paulo')::date as dia
      from mensagens m
     where m.criado_em >= (v_desde::timestamp at time zone 'America/Sao_Paulo')
       and m.origem = 'advogado'
       and not coalesce(m.apagada, false)
       and (
         -- A MENSAGEM DE GENTE (as regras do 074).
         (not coalesce(m.automatica, false)
          and not coalesce(m.pelo_quazar, false)
          and (m.enviado_por_id is not null or nullif(btrim(m.enviado_por), '') is not null)
          and not exists (select 1 from zorvin_respostas_automaticas ra where ra.id_uazapi = m.id_uazapi))
         -- O FOLLOW-UP DO QUAZAR PARA O SUBSÍDIO (091): conta como tentativa automática.
         or coalesce(m.quazar_subsidio, false)
       )
  ),
  -- A PRIMEIRA DE CADA CONVERSA EM CADA DIA; a de gente vem antes da do Quazar.
  primeiras as (
    select distinct on (conversa_id, dia) id, conversa_id, dia, criado_em, enviado_por, enviado_por_id, quazar_subsidio
      from candidatas
     order by conversa_id, dia, quazar_subsidio, criado_em, id
  ),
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
           'quem',               case when e.quazar_subsidio then 'Quazar'
                                      else coalesce(nullif(btrim(u.nome), ''), nullif(btrim(e.enviado_por), '')) end,
           'pelo_celular',       (not e.quazar_subsidio and e.enviado_por_id is null and e.enviado_por = 'WhatsApp'),
           'quazar_subsidio',    e.quazar_subsidio
         ) order by e.n) filter (where e.n <= v_limite), '[]'::jsonb),
         count(*) > v_limite
    into v_linhas, v_cortou
    from escolhidas e
    left join advogados a on a.id = e.advogado_id
    left join usuarios  u on u.id = e.enviado_por_id;

  return jsonb_build_object('gerado_em', now(), 'desde', v_desde,
                            'completo', not coalesce(v_cortou, false), 'mensagens', v_linhas);
end
$fn$;

comment on function public.zorvin_mensagens_da_equipe(date, integer) is
  'Para cada conversa e cada dia (Brasília) desde p_desde, a primeira mensagem que uma '
  'pessoa da equipe mandou ao cliente, ou o follow-up do Quazar para o subsídio (091, '
  'quem = Quazar, quazar_subsidio = true). Alimenta as tentativas de contato dos subsídios '
  'no Vantoro. Só a ponte chama (service_role): devolve todos os telefones.';

revoke all on function public.zorvin_mensagens_da_equipe(date, integer) from public;
do $grant$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on function public.zorvin_mensagens_da_equipe(date, integer) from anon';
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'revoke all on function public.zorvin_mensagens_da_equipe(date, integer) from authenticated';
  end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'grant execute on function public.zorvin_mensagens_da_equipe(date, integer) to service_role';
  end if;
end
$grant$;

-- ------------------------------------------------------------
--  A CONFERÊNCIA
-- ------------------------------------------------------------
do $conf$
declare v_resp jsonb;
begin
  drop table if exists zorvin_conferencia_091;
  create temp table zorvin_conferencia_091 (item text, resposta text);
  if to_regclass('public.zorvin_quazar_subsidio') is null then
    insert into zorvin_conferencia_091 values ('o registro do follow-up', 'NÃO — o script não rodou (falta o Zorvin, o 059, o 069, o 070 ou o 075)');
    return;
  end if;
  insert into zorvin_conferencia_091 select 'as marcas na fila e na mensagem',
    ((select count(*) from information_schema.columns where table_schema = 'public'
       and table_name in ('fila_envio', 'mensagens') and column_name = 'quazar_subsidio') = 2)::text;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    insert into zorvin_conferencia_091 select 'quem entrou não alcança o registro nem as funções',
      (not has_table_privilege('authenticated', 'public.zorvin_quazar_subsidio', 'select')
       and not has_function_privilege('authenticated', 'public.zorvin_quazar_subsidio_pendentes(integer, integer, integer, integer, timestamptz, integer)', 'execute')
       and not has_function_privilege('authenticated', 'public.zorvin_quazar_subsidio_confirmar()', 'execute'))::text;
  end if;
  begin
    v_resp := public.zorvin_quazar_subsidio_pendentes(1000, 1000, 12, 3);
    insert into zorvin_conferencia_091 values ('a lista responde',
      'sim · ' || jsonb_array_length(v_resp) || ' agora (vazia fora do horário comercial)');
  exception when others then
    insert into zorvin_conferencia_091 values ('a lista responde', 'NÃO — ' || sqlerrm || ' (código ' || sqlstate || ')');
  end;
  begin
    v_resp := public.zorvin_mensagens_da_equipe((now() at time zone 'America/Sao_Paulo')::date - 7, 20000);
    insert into zorvin_conferencia_091 values ('as mensagens da equipe respondem', 'sim');
  exception when others then
    insert into zorvin_conferencia_091 values ('as mensagens da equipe respondem', 'NÃO — ' || sqlerrm || ' (código ' || sqlstate || ')');
  end;
end
$conf$;

select * from zorvin_conferencia_091;
