-- ============================================================
--  101 — FINALIZAR SEM ASSUNTO, ONDE SE ESCOLHE (31/12)
-- ============================================================
--
--  Pedido do Rodrigo: "Apenas para o cliente Ropelimi, ao finalizar uma
--  conversa, não precisa ter o assunto tratado, não precisa de um motivo,
--  apenas finalizar e reabrir."
--
--  1. `zorvin_palavras.finalizar_pede_assunto`: nasce VERDADEIRA em todo
--     cliente, e o "Finalizar" continua pedindo o assunto como sempre. Falsa, o
--     painel finaliza no clique, sem janela, e reabre no clique.
--
--     Desligar numa instalação é pelo conector:
--       update zorvin_palavras set finalizar_pede_assunto = false where true;
--
--  2. `zorvin_tratamentos.assunto_id` passa a aceitar nulo: é o registro da
--     finalização sem assunto. O REGISTRO CONTINUA EXISTINDO, porque é ele que
--     finaliza (o gatilho do 028) e é dele que saem os relatórios. Inventar um
--     assunto só para preencher a coluna poria no relatório um motivo que
--     ninguém escolheu.
--
--  3. Onde a chave está ligada, o registro sem assunto continua RECUSADO, com o
--     mesmo código de antes (23502). Sem isto, tirar o `not null` afrouxaria o
--     banco do escritório e da UNG por causa de outro cliente.
--
--  Os relatórios (057 e 085/086) já contam a finalização por conversa, pessoa e
--  instante; a sem assunto entra nas contas e fica fora do "por assunto".
--
--  DEPENDE DE: 003 (zorvin_palavras) e 005 (o "Já tratei"). Rode de novo sem medo.
-- ============================================================

do $fin101$
begin
  drop table if exists zorvin_conferencia_101;
  create temp table zorvin_conferencia_101 (item text, resposta text);

  if to_regclass('public.zorvin_palavras') is null or to_regclass('public.zorvin_tratamentos') is null then
    insert into zorvin_conferencia_101 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    return;
  end if;

  alter table public.zorvin_palavras
    add column if not exists finalizar_pede_assunto boolean not null default true;
  comment on column public.zorvin_palavras.finalizar_pede_assunto is
    'Falsa: finalizar e reabrir são um clique, sem assunto nem janela (101).';

  -- Lê a chave com o poder do dono: o gatilho dispara no papel de quem grava.
  -- Sem a linha das palavras, vale o de sempre: pede.
  create or replace function public.zorvin_tratamento_sem_assunto()
  returns trigger language plpgsql security definer set search_path = public as $f$
  begin
    if new.assunto_id is null
       and coalesce((select bool_and(finalizar_pede_assunto) from public.zorvin_palavras), true) then
      raise exception 'Escolha o assunto que foi tratado.' using errcode = '23502';
    end if;
    return new;
  end $f$;

  revoke all on function public.zorvin_tratamento_sem_assunto() from public;
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on function public.zorvin_tratamento_sem_assunto() from anon';
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'revoke all on function public.zorvin_tratamento_sem_assunto() from authenticated';
  end if;

  -- O GATILHO ANTES DE SOLTAR A COLUNA: nunca há um instante sem nenhum dos dois.
  drop trigger if exists zorvin_tratamento_sem_assunto on public.zorvin_tratamentos;
  create trigger zorvin_tratamento_sem_assunto
    before insert or update of assunto_id on public.zorvin_tratamentos
    for each row execute function public.zorvin_tratamento_sem_assunto();

  alter table public.zorvin_tratamentos alter column assunto_id drop not null;

  insert into zorvin_conferencia_101
  select 'finalizar pede o assunto',
         case when coalesce((select bool_and(finalizar_pede_assunto) from public.zorvin_palavras), true)
              then 'sim' else 'desligado: finaliza no clique' end;
  insert into zorvin_conferencia_101
  select 'o gatilho existe',
         (exists (select 1 from pg_trigger where tgname = 'zorvin_tratamento_sem_assunto'
                   and tgrelid = 'public.zorvin_tratamentos'::regclass))::text;
end $fin101$;

select item, resposta from zorvin_conferencia_101;
