-- ============================================================
--  089 — A COMPARAÇÃO DOS MODELOS (09/12)
--
--  Pedido do Rodrigo: "Pode montar a comparação dos modelos." O Quazar que
--  responde quem espera (069) escreve com o Sonnet. Para decidir se o Haiku,
--  vinte vezes mais barato, serve, a ponte pede a MESMA resposta aos dois:
--  a do Sonnet vai ao cliente, como sempre; a do Haiku fica guardada aqui,
--  e NUNCA sai. Quem administra lê as duas lado a lado, sem saber qual é
--  qual, e escolhe a melhor (tela "Comparação dos modelos" do painel).
--
--  zorvin_quazar_comparacao, uma linha por resposta comparada:
--    - conversa_id, rota ('responde'), criada_em;
--    - a e b: o modelo, o texto (vazio quando ficou calado), se responderia,
--      se resolveu, o porquê de não responder e o custo em dólares;
--    - ordem ('ab' ou 'ba'): de que lado cada uma aparece na tela, sorteado
--      pela ponte, para quem escolhe não saber qual é qual;
--    - escolha ('a', 'b', 'iguais' ou 'nenhuma'), comentario, e quem
--      escolheu e quando (do gatilho).
--
--  AS REGRAS: só a ponte grava a linha; quem administra lê e escolhe (só a
--  escolha e o comentário); quem atende e quem não entrou não alcançam nada;
--  ninguém apaga pela tela.
-- ============================================================

do $cmp$
declare
  v_anon boolean := exists (select 1 from pg_roles where rolname = 'anon');
  v_auth boolean := exists (select 1 from pg_roles where rolname = 'authenticated');
  v_srv  boolean := exists (select 1 from pg_roles where rolname = 'service_role');
begin
  drop table if exists zorvin_conferencia_089;
  create temp table zorvin_conferencia_089 (item text, resposta text);

  if to_regclass('public.conversas') is null or to_regclass('public.usuarios') is null
     or to_regprocedure('public.zorvin_admin()') is null then
    insert into zorvin_conferencia_089 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    raise notice 'Zorvin: sem as tabelas do Zorvin — script 089 não fez nada.';
    return;
  end if;

  create table if not exists public.zorvin_quazar_comparacao (
    id            uuid primary key default gen_random_uuid(),
    conversa_id   uuid references public.conversas(id) on delete cascade,
    rota          text not null default 'responde',
    criada_em     timestamptz not null default now(),
    modelo_a      text not null,
    texto_a       text not null default '',
    responder_a   boolean not null default false,
    resolveu_a    boolean not null default false,
    motivo_a      text,
    custo_a       numeric,
    modelo_b      text not null,
    texto_b       text not null default '',
    responder_b   boolean not null default false,
    resolveu_b    boolean not null default false,
    motivo_b      text,
    custo_b       numeric,
    ordem         text not null default 'ab',
    escolha       text,
    comentario    text,
    escolhida_por uuid references public.usuarios(id) on delete set null,
    escolhida_em  timestamptz,
    constraint zorvin_comparacao_ordem check (ordem in ('ab', 'ba')),
    constraint zorvin_comparacao_escolha check (escolha is null or escolha in ('a', 'b', 'iguais', 'nenhuma')),
    constraint zorvin_comparacao_textos check (char_length(texto_a) <= 4000 and char_length(texto_b) <= 4000),
    constraint zorvin_comparacao_motivos check ((motivo_a is null or char_length(motivo_a) <= 500)
                                                and (motivo_b is null or char_length(motivo_b) <= 500)),
    constraint zorvin_comparacao_comentario check (comentario is null or char_length(comentario) <= 500)
  );
  create index if not exists zorvin_quazar_comparacao_recentes on public.zorvin_quazar_comparacao (criada_em desc);
  alter table public.zorvin_quazar_comparacao enable row level security;

  -- O GATILHO: pela tela, só a escolha e o comentário mudam, e quem
  -- escolheu e quando são escritos aqui.
  execute $f$
create or replace function public.zorvin_comparacao_confere()
returns trigger language plpgsql security definer set search_path = public as $g$
begin
  if auth.uid() is not null then
    new.id := old.id; new.conversa_id := old.conversa_id; new.rota := old.rota; new.criada_em := old.criada_em;
    new.modelo_a := old.modelo_a; new.texto_a := old.texto_a; new.responder_a := old.responder_a;
    new.resolveu_a := old.resolveu_a; new.motivo_a := old.motivo_a; new.custo_a := old.custo_a;
    new.modelo_b := old.modelo_b; new.texto_b := old.texto_b; new.responder_b := old.responder_b;
    new.resolveu_b := old.resolveu_b; new.motivo_b := old.motivo_b; new.custo_b := old.custo_b;
    new.ordem := old.ordem;
    new.escolhida_por := case when new.escolha is null then null else auth.uid() end;
    new.escolhida_em := case when new.escolha is null then null else now() end;
  end if;
  return new;
end
$g$
  $f$;
  drop trigger if exists zorvin_comparacao_confere on public.zorvin_quazar_comparacao;
  create trigger zorvin_comparacao_confere before update on public.zorvin_quazar_comparacao
    for each row execute function public.zorvin_comparacao_confere();
  execute 'revoke all on function public.zorvin_comparacao_confere() from public';
  if v_anon then execute 'revoke all on function public.zorvin_comparacao_confere() from anon'; end if;
  if v_auth then execute 'revoke all on function public.zorvin_comparacao_confere() from authenticated'; end if;

  -- QUEM ALCANÇA: a herança sai inteira antes de dar só o que a tela usa.
  execute 'revoke all on table public.zorvin_quazar_comparacao from public';
  if v_anon then execute 'revoke all on table public.zorvin_quazar_comparacao from anon'; end if;
  if v_auth then
    execute 'revoke all on table public.zorvin_quazar_comparacao from authenticated';
    execute 'grant select, update on table public.zorvin_quazar_comparacao to authenticated';
  end if;
  if v_srv then execute 'grant all on table public.zorvin_quazar_comparacao to service_role'; end if;

  drop policy if exists zorvin_comparacao_ler on public.zorvin_quazar_comparacao;
  drop policy if exists zorvin_comparacao_escolher on public.zorvin_quazar_comparacao;
  create policy zorvin_comparacao_ler on public.zorvin_quazar_comparacao for select to authenticated
    using (public.zorvin_admin());
  create policy zorvin_comparacao_escolher on public.zorvin_quazar_comparacao for update to authenticated
    using (public.zorvin_admin()) with check (public.zorvin_admin());

  insert into zorvin_conferencia_089 values
    ('a tabela da comparação existe', (to_regclass('public.zorvin_quazar_comparacao') is not null)::text),
    ('quem entrou não grava linha nova',
     (not has_table_privilege('authenticated', 'public.zorvin_quazar_comparacao', 'INSERT'))::text),
    ('quem não entrou não alcança',
     (not v_anon or not has_table_privilege('anon', 'public.zorvin_quazar_comparacao', 'SELECT'))::text),
    ('comparações guardadas', (select count(*)::text from public.zorvin_quazar_comparacao));
end
$cmp$;

select * from zorvin_conferencia_089;
