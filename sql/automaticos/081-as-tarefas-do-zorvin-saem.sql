-- AS TAREFAS DO ZORVIN SAEM (02/12). Pedido do Rodrigo: "Essas tarefas eu
-- prefiro que sejam zeradas todas as que existem atualmente, e que elas de
-- alguma forma sejam vinculadas às tarefas que temos no Vantoro." Decidido com
-- ele: APAGAR todas, tirar o "Lembrar" e a tela de Tarefas do painel, e
-- mostrar, ao abrir a conversa, um lembrete quando a OS do cliente no Vantoro
-- tem tarefa com o prazo vencido (o painel lê isso da ficha; nada no banco).
--
-- Medido em 02/12, só contando: 602 tarefas, 582 abertas e todas atrasadas;
-- 566 criadas pelo Quazar (507 por OS aberta, 59 por blindagem, a rodada do
-- 068) e 16 pela equipe.
--
-- O que este script faz:
--   1. APAGA todas as linhas de `zorvin_tarefas`, UMA VEZ (a semente
--      `tarefas:apagar-todas-081`, regra 5): rodar a pasta de novo não apaga
--      nada. A tabela fica (o histórico de saída e o acompanhamento apontam
--      para ela), sem uso. O registro das tarefas do Quazar
--      (`zorvin_atencao_tarefas`) também sai, inteiro.
--   2. `zorvin_atencao_avisar` (a do 068) passa a deixar SÓ A NOTA: a conversa
--      de quem tem OS aberta ou precisa blindar, com o cliente esperando, ganha
--      a nota do Quazar dizendo por que não foi finalizada e com quem está a
--      OS, e nenhuma tarefa nasce. A resposta continua com as mesmas chaves
--      ({notas, tarefas: 0, adiadas: 0, fechadas: 0}): a ponte não muda.
--      É a versão de referência da função daqui para a frente.
--
-- Todo DELETE leva WHERE (a régua do 067).
do $ate$
declare
  v_anon boolean := exists (select 1 from pg_roles where rolname = 'anon');
  v_auth boolean := exists (select 1 from pg_roles where rolname = 'authenticated');
  v_srv  boolean := exists (select 1 from pg_roles where rolname = 'service_role');
  v_apagadas bigint := 0;
begin
  drop table if exists zorvin_conferencia_081;
  create temp table zorvin_conferencia_081 (item text, resposta text);

  if to_regclass('public.conversas') is null or to_regclass('public.zorvin_tarefas') is null then
    insert into zorvin_conferencia_081 values ('sem as tabelas do Zorvin (ou sem o 018)', 'nada a fazer aqui');
    raise notice 'Zorvin: script 081 não fez nada (sem as tabelas).';
    return;
  end if;

  -- 1. APAGAR, uma vez.
  if to_regclass('public.zorvin_sementes') is not null then
    if not exists (select 1 from public.zorvin_sementes where chave = 'tarefas:apagar-todas-081') then
      if to_regclass('public.zorvin_atencao_tarefas') is not null then
        execute 'delete from public.zorvin_atencao_tarefas where true';
      end if;
      delete from public.zorvin_tarefas where true;
      get diagnostics v_apagadas = row_count;
      insert into public.zorvin_sementes (chave) values ('tarefas:apagar-todas-081');
    end if;
  else
    if to_regclass('public.zorvin_atencao_tarefas') is not null then
      execute 'delete from public.zorvin_atencao_tarefas where true';
    end if;
    delete from public.zorvin_tarefas where true;
    get diagnostics v_apagadas = row_count;
  end if;
  insert into zorvin_conferencia_081 values ('tarefas apagadas nesta rodada', v_apagadas::text);

  -- 2. A RODADA DOS AVISOS: só a nota.
  if to_regclass('public.zorvin_atencao') is null or to_regclass('public.zorvin_atencao_avisos') is null
     or to_regclass('public.zorvin_quazar_faxina') is null
     or to_regprocedure('public.zorvin_atencao_avisar(integer,integer,integer)') is null then
    insert into zorvin_conferencia_081 values ('a rodada dos avisos (068)', 'não existe aqui: nada a trocar');
  else
    execute $x$
create or replace function public.zorvin_atencao_avisar(p_limite integer default 20, p_por_pessoa integer default 20,
                                                        p_por_volta integer default 5)
returns jsonb language plpgsql security definer set search_path = public as $f$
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
$f$$x$;
    execute 'revoke all on function public.zorvin_atencao_avisar(integer, integer, integer) from public';
    if v_anon then execute 'revoke all on function public.zorvin_atencao_avisar(integer, integer, integer) from anon'; end if;
    if v_auth then execute 'revoke all on function public.zorvin_atencao_avisar(integer, integer, integer) from authenticated'; end if;
    if v_srv then execute 'grant execute on function public.zorvin_atencao_avisar(integer, integer, integer) to service_role'; end if;
    insert into zorvin_conferencia_081 values ('a rodada dos avisos deixa só a nota',
      (position('zorvin_tarefas' in pg_get_functiondef('public.zorvin_atencao_avisar(integer,integer,integer)'::regprocedure)) = 0)::text);
  end if;

  insert into zorvin_conferencia_081 values ('tarefas que sobraram', (select count(*) from public.zorvin_tarefas)::text);
end
$ate$;

select * from zorvin_conferencia_081;
