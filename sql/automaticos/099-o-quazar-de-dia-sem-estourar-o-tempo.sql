-- ============================================================
--  099 — O QUAZAR DE DIA SEM ESTOURAR O TEMPO DO BANCO (22/12)
--
--  Relato do Rodrigo, com a foto da aba "Novas" do SAC: dois clientes de
--  18/12 sem resposta, e a pergunta "O Quazar não está respondendo?".
--
--  MEDIDO EM 22/12, nos registros do Supabase: desde 25/11 (o 072) o Quazar
--  de dia não escreveu nada. A pergunta da ponte, `zorvin_quazar_de_dia_
--  pendentes`, levava uns 30 segundos, e o banco desiste de toda pergunta da
--  ponte em 8 (o `statement_timeout` do papel que fala pelo PostgREST): em
--  18/12, das 12h às 19h de Brasília, ela voltou com erro 1.672 vezes.
--
--  A CAUSA: a guarda da linha caída (070), `zorvin_linha_caida_desde`, era
--  chamada NO MEIO da consulta, uma vez por conversa em "Novas" dos telefones
--  que valem (73 em 22/12), e cada chamada custa uns 0,2 s (ela varre a fila
--  de envio). O banco a avaliava antes dos filtros baratos.
--
--  O QUE MUDA: as mesmas regras, em duas etapas.
--    1. as conversas que passam em todas as regras baratas (as do 072);
--    2. a linha caída perguntada UMA vez por telefone, e só para os
--       telefones que valem e têm alguma conversa da etapa 1.
--  Medido em produção, a consulta caiu de 30 s para uns 2 s.
--
--  A VERSÃO DE REFERÊNCIA de `zorvin_quazar_de_dia_pendentes` passa a ser a
--  deste script (regra 5 do LEIA-ME). O 072 rodado de novo depois dele põe a
--  versão lenta de volta; a pasta na ordem traz esta.
--
--  ------------------------------------------------------------
--  DEPENDE DE JÁ TER RODADO
--    061, 070 e 072. Sem eles, não faz nada, e diz por quê.
-- ============================================================

do $rapido$
declare
  v_auth boolean := exists (select 1 from pg_roles where rolname = 'authenticated');
  v_anon boolean := exists (select 1 from pg_roles where rolname = 'anon');
  v_srv  boolean := exists (select 1 from pg_roles where rolname = 'service_role');
  f      text := 'public.zorvin_quazar_de_dia_pendentes(integer, integer)';
begin
  -- A TABELA DA CONFERÊNCIA NASCE ANTES DA GUARDA — a lição do 006 e do 007.
  drop table if exists zorvin_conferencia_099;
  create temp table zorvin_conferencia_099 (item text, resposta text);

  if to_regclass('public.conversas') is null or to_regclass('public.mensagens') is null
     or to_regclass('public.advogados') is null then
    insert into zorvin_conferencia_099 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    raise notice 'Zorvin: sem as tabelas do Zorvin — script 099 não fez nada.';
    return;
  end if;
  if to_regclass('public.zorvin_quazar_de_dia') is null or to_regprocedure(f) is null
     or to_regprocedure('public.zorvin_linha_caida_desde(uuid)') is null
     or not exists (select 1 from pg_constraint where conname = 'zorvin_quazar_de_dia_modo_valido') then
    insert into zorvin_conferencia_099 values ('NÃO — falta o 061, o 070 ou o 072', 'rode-os antes');
    raise notice 'Zorvin: script 099 precisa do 061, do 070 e do 072.';
    return;
  end if;

  execute $x$
create or replace function public.zorvin_quazar_de_dia_pendentes(
  p_limite integer default 5, p_quieto_s integer default 60)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare
  v_out jsonb := '[]'::jsonb;
  r     record;
  v_h   jsonb;
begin
  for r in
    with candidatas as materialized (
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
                            and (to_jsonb(fe) ->> 'agendada_para') is null)),
    -- A LINHA CAÍDA (070), uma vez por telefone que vale e tem candidata.
    -- VALENDO, ela fica de fora: a mensagem não sairia, e a IA seria paga à
    -- toa. No ensaio, nada vai ao cliente, e ela nem é perguntada.
    caidas as materialized (
      select t.advogado_id, public.zorvin_linha_caida_desde(t.advogado_id) as desde
        from (select distinct advogado_id from candidatas where modo = 'valendo') t)
    select k.* from candidatas k
      left join caidas l on l.advogado_id = k.advogado_id
     where k.modo <> 'valendo' or l.desde is null
     order by k.msg_em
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
$f$
  $x$;
  -- SÓ A PONTE CHAMA (ditas de novo pela armadilha nº 5).
  execute format('revoke all on function %s from public', f);
  if v_anon then execute format('revoke all on function %s from anon', f); end if;
  if v_auth then execute format('revoke all on function %s from authenticated', f); end if;
  if v_srv then execute format('grant execute on function %s to service_role', f); end if;

  insert into zorvin_conferencia_099
  select 'a linha caída é perguntada uma vez por telefone',
         (pg_get_functiondef(f::regprocedure) ~ 'caidas as materialized')::text;
  if v_auth then
    insert into zorvin_conferencia_099 values
      ('quem entrou não alcança a função', (not has_function_privilege('authenticated', f, 'execute'))::text);
  end if;
  if v_anon then
    insert into zorvin_conferencia_099 values
      ('quem não entrou não alcança', (not has_function_privilege('anon', f, 'execute'))::text);
  end if;
end
$rapido$;

-- A RESPOSTA DE "DEU CERTO?", na última linha, que é a que o editor mostra.
select * from zorvin_conferencia_099;
