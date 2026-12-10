-- ============================================================
--  A FILA RESTRITA: QUEM SÓ VÊ AS CONVERSAS PASSADAS A ELA (10/12)
--
--  Pedido da UNG (o Caio, pelo Rodrigo): a equipe da captação qualifica o
--  aluno e passa a conversa ao "núcleo" da UNG, que pede os documentos e
--  manda o boleto. As moças do núcleo têm de ver SÓ essas conversas, com o
--  histórico inteiro, e nenhuma outra. Decidido com o Rodrigo: uma fila (o
--  núcleo inteiro vê, e qualquer uma assume), a equipe que passou continua
--  vendo, e o Quazar para de responder sozinho na conversa passada.
--
--  ------------------------------------------------------------
--  O QUE ESTE SCRIPT CRIA, e tudo nasce DESLIGADO
--
--  - `zorvin_palavras.nome_da_fila_restrita`: o nome da fila ("núcleo"). Nulo
--    = o recurso não existe neste Zorvin, e o painel não mostra nada. No
--    escritório fica nulo;
--  - `conversas.encaminhada_em` e `encaminhada_por`: a conversa está na fila;
--  - `usuarios.so_encaminhadas`: a pessoa vê só as conversas da fila (falso
--    por padrão: ninguém perde nada com este script);
--  - `zorvin_so_encaminhadas()`: quem pergunta é dessas pessoas?
--  - REGRAS RESTRITIVAS (somam por "e"): para quem tem a marca, `conversas`
--    só mostra e só deixa mudar as da fila, e não deixa tirar da fila; as
--    tabelas lidas por todos com `true` (notas, etiquetas da conversa, "Já
--    tratei", alterações e contatos) só mostram o que é das conversas que ela
--    vê. As que já perguntam a `conversas` (mensagens, fila de envio,
--    atendimentos, tarefas…) seguem sozinhas.
--
--  Para quem não tem a marca, cada regra nova é `not zorvin_so_encaminhadas()`
--  → verdadeira, e nada muda. A função não lê `conversas` (seria um círculo).
--
--  Sem as tabelas do Zorvin, desiste em silêncio. Rodar de novo não muda
--  nada, nem a marca de ninguém, nem a fila.
-- ============================================================

do $fila$
begin
  drop table if exists zorvin_conferencia_094;
  create temp table zorvin_conferencia_094 (item text, resposta text);

  if to_regclass('public.usuarios') is null or to_regclass('public.conversas') is null
     or to_regclass('public.zorvin_palavras') is null then
    insert into zorvin_conferencia_094
      values ('sem as tabelas do Zorvin', 'a fila restrita não foi criada');
    raise notice 'Zorvin: sem as tabelas do Zorvin — o script 094 não criou a fila restrita.';
    return;
  end if;

  execute 'alter table public.zorvin_palavras add column if not exists nome_da_fila_restrita text';
  execute 'alter table public.conversas add column if not exists encaminhada_em timestamptz';
  execute 'alter table public.conversas add column if not exists encaminhada_por uuid';
  execute 'alter table public.usuarios add column if not exists so_encaminhadas boolean not null default false';
  execute 'create index if not exists conversas_encaminhadas_idx on public.conversas (encaminhada_em)
             where encaminhada_em is not null';

  execute $x$
    create or replace function public.zorvin_so_encaminhadas() returns boolean
      language sql stable security definer set search_path = public, auth as $f$
      select coalesce((select u.so_encaminhadas from public.usuarios u where u.id = auth.uid()), false)
    $f$
  $x$;
  execute 'revoke all on function public.zorvin_so_encaminhadas() from public';
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on function public.zorvin_so_encaminhadas() from anon';
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'grant execute on function public.zorvin_so_encaminhadas() to authenticated';
  end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'grant execute on function public.zorvin_so_encaminhadas() to service_role';
  end if;

  -- AS CONVERSAS: só as da fila, e quem tem a marca não tira da fila.
  execute 'drop policy if exists zorvin_fila_restrita_ler on public.conversas';
  execute 'create policy zorvin_fila_restrita_ler on public.conversas as restrictive
             for select to authenticated
             using (not (select public.zorvin_so_encaminhadas()) or encaminhada_em is not null)';
  execute 'drop policy if exists zorvin_fila_restrita_mudar on public.conversas';
  execute 'create policy zorvin_fila_restrita_mudar on public.conversas as restrictive
             for update to authenticated
             using (not (select public.zorvin_so_encaminhadas()) or encaminhada_em is not null)
             with check (not (select public.zorvin_so_encaminhadas()) or encaminhada_em is not null)';

  -- AS TABELAS LIDAS POR TODOS: só o que é das conversas que a pessoa vê.
  declare
    t text;
  begin
    foreach t in array array['notas', 'conversa_tags', 'zorvin_tratamentos', 'alteracoes'] loop
      if to_regclass('public.' || t) is not null and exists (
           select 1 from information_schema.columns
            where table_schema = 'public' and table_name = t and column_name = 'conversa_id') then
        execute format('drop policy if exists zorvin_fila_restrita_ler on public.%I', t);
        execute format('create policy zorvin_fila_restrita_ler on public.%I as restrictive
                          for select to authenticated
                          using (not (select public.zorvin_so_encaminhadas())
                                 or exists (select 1 from public.conversas c where c.id = %I.conversa_id))', t, t);
      end if;
    end loop;
  end;
  if to_regclass('public.contatos') is not null then
    execute 'drop policy if exists zorvin_fila_restrita_ler on public.contatos';
    execute 'create policy zorvin_fila_restrita_ler on public.contatos as restrictive
               for select to authenticated
               using (not (select public.zorvin_so_encaminhadas())
                      or exists (select 1 from public.conversas c where c.contato_id = contatos.id))';
  end if;

  insert into zorvin_conferencia_094
  select 'a fila restrita existe',
         (exists (select 1 from information_schema.columns where table_schema = 'public'
                   and table_name = 'conversas' and column_name = 'encaminhada_em'))::text
  union all
  select 'o nome da fila', coalesce((select nome_da_fila_restrita from public.zorvin_palavras limit 1),
                                    'nenhum (o recurso fica desligado)')
  union all
  select 'conversas na fila', (select count(*) from public.conversas where encaminhada_em is not null)::text
  union all
  select 'pessoas que só veem a fila', (select count(*) from public.usuarios where so_encaminhadas)::text;
end
$fila$;

-- ----------------------------------------------------------
--  A CONFERÊNCIA NO PAPEL DE QUEM ATENDE (a régua do 012): uma pessoa que só
--  vê a fila não vê conversa fora dela, e quem não tem a marca vê o mesmo de
--  antes. A marca é posta e desfeita aqui dentro (o erro de propósito no fim
--  desfaz tudo).
-- ----------------------------------------------------------
do $conf$
declare
  v_quem uuid;
  v_fora bigint;
  v_antes bigint;
  v_depois bigint;
  v_res text;
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'public'
                  and table_name = 'usuarios' and column_name = 'so_encaminhadas')
     or not exists (select 1 from pg_roles where rolname = 'authenticated') then
    return;
  end if;
  select id into v_quem from public.usuarios order by admin, id limit 1;
  if v_quem is null then
    insert into zorvin_conferencia_094 values ('quem só vê a fila não vê o resto', 'sem ninguém para conferir');
    return;
  end if;
  begin
    perform set_config('request.jwt.claim.sub', v_quem::text, true);
    perform set_config('role', 'authenticated', true);
    select count(*) into v_antes from public.conversas;
    execute 'reset role';
    update public.usuarios set so_encaminhadas = true where id = v_quem;
    perform set_config('role', 'authenticated', true);
    select count(*) into v_fora from public.conversas where encaminhada_em is null;
    select count(*) into v_depois from public.conversas;
    if to_regclass('public.notas') is not null then
      execute 'select count(*) from public.notas';
    end if;
    execute 'select count(*) from public.contatos';
    execute 'reset role';
    -- O RESULTADO VAI NUMA VARIÁVEL, e é gravado depois do bloco: o erro de
    -- propósito desfaz tudo o que foi gravado aqui dentro, inclusive a linha.
    v_res := case when v_fora = 0 then 'true' else 'NÃO — viu ' || v_fora || ' conversa(s) fora da fila' end;
    raise exception using errcode = 'P0001', message = 'desfazer a conferência 094',
      detail = v_antes::text;
  exception
    when raise_exception then
      if sqlerrm <> 'desfazer a conferência 094' then
        v_res := 'NÃO — ' || sqlerrm;
      end if;
    when others then
      v_res := 'NÃO — ' || sqlerrm || ' (código ' || sqlstate || ')';
  end;
  insert into zorvin_conferencia_094 values ('quem só vê a fila não vê o resto', coalesce(v_res, 'NÃO — a conferência não chegou ao fim'));
  if exists (select 1 from pg_roles where rolname = 'anon') then
    insert into zorvin_conferencia_094 values ('quem não entrou não chama a função',
      case when has_function_privilege('anon', 'public.zorvin_so_encaminhadas()', 'execute')
           then 'NÃO — anon chama' else 'true' end);
  end if;
end
$conf$;

select * from zorvin_conferencia_094;
