-- ============================================================
--  087 — AS LIGAÇÕES FICAM REGISTRADAS (07/12)
--
--  Pedido do Rodrigo: "Tem como saber o histórico de ligações, igual existe
--  no WhatsApp Web? Vou precisar dos dados de ligações também: a quantidade
--  de ligações feitas por dia, a média de tempo em ligação, etc." E, para o
--  caminho: "Pode seguir com o jeito 1" (o Zorvin registra cada ligação que
--  passa por ele).
--
--  Quem liga é o navegador de quem atende (JsSIP, pela Nvoip), e é ele que
--  registra: a linha nasce quando a ligação começa, e ganha a hora em que
--  foi atendida e a do fim. A ponte não faz nada com isso.
--
--  zorvin_ligacoes, uma linha por ligação:
--    - direcao ('saida' ou 'entrada'), numero (os algarismos discados ou o
--      número de quem ligou), conversa_id e contato_id (quando a ligação saiu
--      de uma conversa), advogado_id (o telefone da conversa: é por ele que
--      os filtros de telefone e departamento do Painel recortam);
--    - quem (a pessoa da equipe, sempre quem entrou, pelo gatilho);
--    - iniciada_em, atendida_em, terminada_em, duracao_s (do atendimento ao
--      fim, pelo gatilho), desfecho ('em_andamento', 'atendida',
--      'nao_atendida', 'ocupado', 'recusada', 'falhou'), codigo_sip, motivo.
--
--  AS REGRAS:
--    - grava quem entrou, sempre como ela mesma (o gatilho escreve `quem`);
--    - muda só a própria linha, e só o fim (atendida_em, terminada_em,
--      desfecho, codigo_sip, motivo): quem ligou e para quem não se reescreve;
--    - lê: quem administra, tudo; quem atende, as próprias e as das conversas
--      que vê;
--    - ninguém apaga, e quem não entrou não alcança nada.
--
--  zorvin_relatorio_ligacoes(p_desde, p_ate, p_quem, p_fuso, p_telefone,
--  p_departamento): as somas do período (feitas, atendidas, não atendidas,
--  recebidas, o tempo total e a média e a mediana das atendidas), o período
--  anterior do mesmo tamanho, por dia e por pessoa. Quem não administra
--  recebe só a si mesmo. `security invoker`.
-- ============================================================

do $lig$
declare
  v_anon boolean := exists (select 1 from pg_roles where rolname = 'anon');
  v_auth boolean := exists (select 1 from pg_roles where rolname = 'authenticated');
  v_srv  boolean := exists (select 1 from pg_roles where rolname = 'service_role');
begin
  drop table if exists zorvin_conferencia_087;
  create temp table zorvin_conferencia_087 (item text, resposta text);

  if to_regclass('public.conversas') is null or to_regclass('public.usuarios') is null
     or to_regclass('public.advogados') is null or to_regclass('public.contatos') is null
     or to_regprocedure('public.zorvin_admin()') is null then
    insert into zorvin_conferencia_087 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    raise notice 'Zorvin: sem as tabelas do Zorvin — script 087 não fez nada.';
    return;
  end if;

  create table if not exists public.zorvin_ligacoes (
    id            uuid primary key default gen_random_uuid(),
    direcao       text not null default 'saida',
    numero        text not null default '',
    conversa_id   uuid references public.conversas(id) on delete set null,
    contato_id    uuid references public.contatos(id) on delete set null,
    advogado_id   uuid references public.advogados(id) on delete set null,
    quem          uuid references public.usuarios(id) on delete set null,
    iniciada_em   timestamptz not null default now(),
    atendida_em   timestamptz,
    terminada_em  timestamptz,
    duracao_s     integer,
    desfecho      text not null default 'em_andamento',
    codigo_sip    integer,
    motivo        text,
    constraint zorvin_ligacoes_direcao check (direcao in ('saida', 'entrada')),
    constraint zorvin_ligacoes_desfecho check (desfecho in ('em_andamento', 'atendida', 'nao_atendida', 'ocupado', 'recusada', 'falhou')),
    constraint zorvin_ligacoes_numero check (char_length(numero) <= 40),
    constraint zorvin_ligacoes_motivo check (motivo is null or char_length(motivo) <= 300)
  );
  create index if not exists zorvin_ligacoes_quando on public.zorvin_ligacoes (iniciada_em desc);
  create index if not exists zorvin_ligacoes_conversa on public.zorvin_ligacoes (conversa_id, iniciada_em desc);
  alter table public.zorvin_ligacoes enable row level security;

  -- O GATILHO: quem é sempre quem entrou; a duração sai das horas; e, na
  -- mudança, quem ligou e para quem ficam como estavam.
  execute $f$
create or replace function public.zorvin_ligacao_confere()
returns trigger language plpgsql security definer set search_path = public as $g$
begin
  if tg_op = 'INSERT' then
    if auth.uid() is not null then new.quem := auth.uid(); end if;
    new.iniciada_em := coalesce(new.iniciada_em, now());
    if new.iniciada_em > now() + interval '5 minutes' then new.iniciada_em := now(); end if;
  else
    new.id := old.id; new.direcao := old.direcao; new.numero := old.numero;
    new.conversa_id := old.conversa_id; new.contato_id := old.contato_id; new.advogado_id := old.advogado_id;
    new.quem := old.quem; new.iniciada_em := old.iniciada_em;
  end if;
  if new.atendida_em is not null and new.atendida_em < new.iniciada_em then new.atendida_em := new.iniciada_em; end if;
  if new.terminada_em is not null and new.terminada_em < new.iniciada_em then new.terminada_em := new.iniciada_em; end if;
  new.duracao_s := case when new.atendida_em is not null and new.terminada_em is not null
                        then greatest(0, round(extract(epoch from new.terminada_em - new.atendida_em)))::int end;
  if new.desfecho = 'em_andamento' and new.terminada_em is not null then
    new.desfecho := case when new.atendida_em is not null then 'atendida' else 'nao_atendida' end;
  end if;
  return new;
end
$g$
  $f$;
  drop trigger if exists zorvin_ligacao_confere on public.zorvin_ligacoes;
  create trigger zorvin_ligacao_confere before insert or update on public.zorvin_ligacoes
    for each row execute function public.zorvin_ligacao_confere();
  execute 'revoke all on function public.zorvin_ligacao_confere() from public';
  if v_anon then execute 'revoke all on function public.zorvin_ligacao_confere() from anon'; end if;
  if v_auth then execute 'revoke all on function public.zorvin_ligacao_confere() from authenticated'; end if;

  -- QUEM ALCANÇA: a herança sai inteira antes de dar só o que a tela usa.
  execute 'revoke all on table public.zorvin_ligacoes from public';
  if v_anon then execute 'revoke all on table public.zorvin_ligacoes from anon'; end if;
  if v_auth then
    execute 'revoke all on table public.zorvin_ligacoes from authenticated';
    execute 'grant select, insert, update on table public.zorvin_ligacoes to authenticated';
  end if;
  if v_srv then execute 'grant all on table public.zorvin_ligacoes to service_role'; end if;

  drop policy if exists zorvin_ligacoes_ler on public.zorvin_ligacoes;
  drop policy if exists zorvin_ligacoes_criar on public.zorvin_ligacoes;
  drop policy if exists zorvin_ligacoes_mudar on public.zorvin_ligacoes;
  create policy zorvin_ligacoes_ler on public.zorvin_ligacoes for select to authenticated
    using (public.zorvin_admin() or quem = auth.uid()
           or (conversa_id is not null and exists (select 1 from public.conversas c where c.id = conversa_id)));
  create policy zorvin_ligacoes_criar on public.zorvin_ligacoes for insert to authenticated
    with check (auth.uid() is not null and exists (select 1 from public.usuarios u where u.id = auth.uid() and coalesce(u.ativo, true)));
  create policy zorvin_ligacoes_mudar on public.zorvin_ligacoes for update to authenticated
    using (quem = auth.uid()) with check (quem = auth.uid());

  -- O RELATÓRIO.
  drop function if exists public.zorvin_relatorio_ligacoes(timestamptz, timestamptz, uuid, text, uuid, bigint);
  execute $x$
create function public.zorvin_relatorio_ligacoes(
  p_desde        timestamptz default null,
  p_ate          timestamptz default null,
  p_quem         uuid        default null,
  p_fuso         text        default 'America/Sao_Paulo',
  p_telefone     uuid        default null,
  p_departamento bigint      default null
)
returns jsonb language plpgsql stable security invoker set search_path = public as $fn$
declare
  v_ate    timestamptz := coalesce(p_ate, now());
  v_desde  timestamptz := coalesce(p_desde, now() - interval '1 day');
  v_quem   uuid := p_quem;
  v_so_meu boolean := false;
  v_fuso   text := coalesce(p_fuso, 'America/Sao_Paulo');
  v_antes  timestamptz;
  v_r      jsonb;
begin
  if not public.zorvin_admin() then v_quem := auth.uid(); v_so_meu := true; end if;
  if not exists (select 1 from pg_timezone_names where name = v_fuso) then v_fuso := 'America/Sao_Paulo'; end if;
  if v_ate - v_desde > interval '400 days' then v_desde := v_ate - interval '400 days'; end if;
  v_antes := v_desde - (v_ate - v_desde);

  with l as (
    select g.*, (g.iniciada_em >= v_desde) as agora
      from public.zorvin_ligacoes g
      left join public.advogados a on a.id = g.advogado_id
     where g.iniciada_em >= v_antes and g.iniciada_em <= v_ate
       and (v_quem is null or g.quem = v_quem)
       and (p_telefone is null or g.advogado_id = p_telefone)
       and (p_departamento is null or a.departamento_id = p_departamento)
  ),
  soma as (
    select agora,
           count(*) filter (where direcao = 'saida') as feitas,
           count(*) filter (where direcao = 'entrada') as recebidas,
           count(*) filter (where desfecho = 'atendida') as atendidas,
           count(*) filter (where desfecho <> 'atendida' and desfecho <> 'em_andamento') as nao_atendidas,
           coalesce(sum(duracao_s), 0) as segundos,
           round(avg(duracao_s) filter (where desfecho = 'atendida')) as media_s,
           percentile_cont(0.5) within group (order by duracao_s) filter (where desfecho = 'atendida') as mediana_s
      from l group by agora
  )
  select jsonb_build_object(
    'so_meu', v_so_meu, 'desde', v_desde, 'ate', v_ate,
    'total', coalesce((select to_jsonb(s) - 'agora' from soma s where s.agora), jsonb_build_object('feitas', 0, 'recebidas', 0, 'atendidas', 0, 'nao_atendidas', 0, 'segundos', 0)),
    'antes', (select to_jsonb(s) - 'agora' from soma s where not s.agora),
    'por_dia', coalesce((select jsonb_agg(jsonb_build_object('dia', d.dia, 'ligacoes', d.ligacoes, 'atendidas', d.atendidas,
                                                             'nao_atendidas', d.nao_atendidas, 'segundos', d.segundos) order by d.dia)
                           from (select (iniciada_em at time zone v_fuso)::date as dia,
                                        count(*) as ligacoes, count(*) filter (where desfecho = 'atendida') as atendidas,
                                        count(*) filter (where desfecho <> 'atendida' and desfecho <> 'em_andamento') as nao_atendidas,
                                        coalesce(sum(duracao_s), 0) as segundos
                                   from l where agora group by 1) d), '[]'::jsonb),
    'por_pessoa', coalesce((select jsonb_agg(jsonb_build_object('id', p.quem, 'nome', coalesce(u.nome, '(sem nome)'),
                                     'ligacoes', p.ligacoes, 'feitas', p.feitas, 'recebidas', p.recebidas,
                                     'atendidas', p.atendidas, 'nao_atendidas', p.nao_atendidas, 'segundos', p.segundos,
                                     'media_s', p.media_s, 'mediana_s', p.mediana_s)
                                     order by p.ligacoes desc, u.nome)
                              from (select quem, count(*) as ligacoes,
                                           count(*) filter (where direcao = 'saida') as feitas,
                                           count(*) filter (where direcao = 'entrada') as recebidas,
                                           count(*) filter (where desfecho = 'atendida') as atendidas,
                                           count(*) filter (where desfecho <> 'atendida' and desfecho <> 'em_andamento') as nao_atendidas,
                                           coalesce(sum(duracao_s), 0) as segundos,
                                           round(avg(duracao_s) filter (where desfecho = 'atendida')) as media_s,
                                           percentile_cont(0.5) within group (order by duracao_s) filter (where desfecho = 'atendida') as mediana_s
                                      from l where agora and quem is not null group by quem) p
                              left join public.usuarios u on u.id = p.quem), '[]'::jsonb)
  ) into v_r;
  return v_r;
end
$fn$
  $x$;
  execute 'revoke all on function public.zorvin_relatorio_ligacoes(timestamptz, timestamptz, uuid, text, uuid, bigint) from public';
  if v_anon then execute 'revoke all on function public.zorvin_relatorio_ligacoes(timestamptz, timestamptz, uuid, text, uuid, bigint) from anon'; end if;
  if v_auth then execute 'grant execute on function public.zorvin_relatorio_ligacoes(timestamptz, timestamptz, uuid, text, uuid, bigint) to authenticated'; end if;
  if v_srv then execute 'grant execute on function public.zorvin_relatorio_ligacoes(timestamptz, timestamptz, uuid, text, uuid, bigint) to service_role'; end if;

  insert into zorvin_conferencia_087 values
    ('a tabela das ligações existe', (to_regclass('public.zorvin_ligacoes') is not null)::text),
    ('o relatório existe', (to_regprocedure('public.zorvin_relatorio_ligacoes(timestamptz, timestamptz, uuid, text, uuid, bigint)') is not null)::text),
    ('quem não entrou não alcança as ligações',
     (not v_anon or not has_table_privilege('anon', 'public.zorvin_ligacoes', 'select'))::text),
    ('quem entrou não apaga ligação',
     (not v_auth or not has_table_privilege('authenticated', 'public.zorvin_ligacoes', 'delete'))::text);
end
$lig$;

-- ----------------------------------------------------------
--  NO PAPEL DE QUEM ATENDE — a régua 4 do LEIA-ME.
-- ----------------------------------------------------------
do $conf$
declare
  v_quem uuid;
  v_r    jsonb;
  v_resposta text;
begin
  if to_regclass('pg_temp.zorvin_conferencia_087') is null
     or to_regclass('public.zorvin_ligacoes') is null
     or not exists (select 1 from pg_roles where rolname = 'authenticated') then
    return;
  end if;
  select id into v_quem from public.usuarios where not admin and coalesce(ativo, true) limit 1;
  begin
    perform set_config('request.jwt.claim.sub', coalesce(v_quem::text, ''), true);
    perform set_config('role', 'authenticated', true);
    execute 'select count(*) from public.zorvin_ligacoes';
    execute 'select public.zorvin_relatorio_ligacoes(now() - interval ''7 days'', now(), null, ''America/Sao_Paulo'', null, null)' into v_r;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    v_resposta := case when (v_r ->> 'so_meu')::boolean then 'true' else 'NÃO — a resposta não veio recortada' end;
  exception when others then
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    v_resposta := 'NÃO — ' || sqlerrm || ' (código ' || sqlstate || ')';
  end;
  insert into zorvin_conferencia_087 values ('quem atende lê as ligações e o relatório, só com o que é dela', v_resposta);
end
$conf$;

select * from zorvin_conferencia_087;
