-- ============================================================
--  093 — A ASSINATURA E AS MENÇÕES NOS GRUPOS (10/12)
-- ============================================================
--
--  Pedido do Rodrigo: nos grupos (de qualquer telefone) e em todas as
--  conversas do departamento Acordos, a mensagem que a equipe manda sai com o
--  nome de quem escreveu na primeira linha. E, só nos grupos, dá para marcar
--  alguém com "@", como no WhatsApp. Quem assina e troca o "@Nome" pelo número
--  é a ponte (`textoQueSai`); aqui ficam três peças:
--
--  1. `departamentos.assinar_mensagens`: o departamento cujas conversas
--     assinam. Nasce falso, e o Acordos (slug `acordos`) é ligado uma vez só
--     (a semente `assinatura:acordos-093`): desligado depois, rodar de novo não
--     religa (regra 5 do LEIA-ME). Os grupos assinam sempre, sem chave.
--  2. `fila_envio.mencoes`: quem a mensagem marca, `[{numero, nome}]`, gravado
--     pelo painel.
--  3. `zorvin_participantes_do_grupo`: quem está em cada grupo, para o "@" do
--     painel oferecer. Sai de quem escreveu no grupo (a ponte anota a cada
--     mensagem: o número, a identidade nova do WhatsApp e o nome). A lista é do
--     GRUPO (o contato), e não da conversa: o mesmo grupo em dois telefones é a
--     mesma gente. Lê quem vê alguma conversa do grupo; escreve só a ponte.
--     Nasce com quem escreveu nos grupos nos últimos 30 dias (a caixa de
--     entrada guarda 30 dias).
--
--  Rode de novo sem medo.
-- ============================================================

create temporary table if not exists conferencia_093 (item text, valor text) on commit drop;
truncate conferencia_093;

do $$
begin
  if to_regclass('public.departamentos') is null or to_regclass('public.fila_envio') is null
     or to_regclass('public.contatos') is null or to_regclass('public.conversas') is null then
    insert into conferencia_093 values ('banco sem o Zorvin', 'nada a fazer');
    return;
  end if;

  -- 1. o departamento que assina
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'departamentos' and column_name = 'assinar_mensagens') then
    alter table public.departamentos add column assinar_mensagens boolean not null default false;
  end if;
  if to_regclass('public.zorvin_sementes') is not null then
    if not exists (select 1 from public.zorvin_sementes where chave = 'assinatura:acordos-093') then
      update public.departamentos set assinar_mensagens = true where slug = 'acordos';
      insert into public.zorvin_sementes (chave) values ('assinatura:acordos-093');
    end if;
  end if;

  -- 2. quem a mensagem marca
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'fila_envio' and column_name = 'mencoes') then
    alter table public.fila_envio add column mencoes jsonb;
    alter table public.fila_envio add constraint fila_envio_mencoes_lista
      check (mencoes is null or jsonb_typeof(mencoes) = 'array');
  end if;

  -- 3. quem está no grupo
  if to_regclass('public.zorvin_participantes_do_grupo') is null then
    create table public.zorvin_participantes_do_grupo (
      contato_id uuid not null references public.contatos(id) on delete cascade,
      numero text not null check (numero ~ '^[0-9]{8,20}$'),
      lid text check (lid is null or lid ~ '^[0-9]{5,30}$'),
      nome text check (nome is null or length(nome) <= 80),
      visto_em timestamptz not null default now(),
      primary key (contato_id, numero)
    );
    create index zorvin_participantes_do_grupo_lid on public.zorvin_participantes_do_grupo (contato_id, lid);

    -- quem escreveu nos grupos nos últimos 30 dias, o mais recente vence
    if to_regclass('public.eventos_recebidos') is not null then
      insert into public.zorvin_participantes_do_grupo (contato_id, numero, lid, nome, visto_em)
      select distinct on (ct.id, x.numero) ct.id, x.numero, nullif(x.lid, ''),
             case when x.nome ~ '^\+?[0-9][0-9 ()-]*$' or x.nome = '' then null else left(x.nome, 80) end,
             x.quando
      from (
        select lower(split_part(e.corpo->'message'->>'chatid', '@', 1)) jid,
               regexp_replace(split_part(e.corpo->'message'->>'sender_pn', '@', 1), '\D', '', 'g') numero,
               regexp_replace(split_part(e.corpo->'message'->>'sender_lid', '@', 1), '\D', '', 'g') lid,
               btrim(coalesce(e.corpo->'message'->>'senderName', '')) nome,
               e.recebido_em quando
        from public.eventos_recebidos e
        where e.corpo->'message'->>'isGroup' = 'true'
          and coalesce(e.corpo->'message'->>'fromMe', 'false') <> 'true'
      ) x
      join public.contatos ct on ct.numero = 'grupo:' || x.jid
      where x.numero ~ '^[0-9]{8,20}$' and (x.lid = '' or x.lid ~ '^[0-9]{5,30}$')
      order by ct.id, x.numero, x.quando desc
      on conflict do nothing;
    end if;
  end if;

  alter table public.zorvin_participantes_do_grupo enable row level security;
  revoke all on table public.zorvin_participantes_do_grupo from anon, authenticated, public;
  grant select on table public.zorvin_participantes_do_grupo to authenticated;
  grant select, insert, update, delete on table public.zorvin_participantes_do_grupo to service_role;
  drop policy if exists participantes_quem_ve_o_grupo on public.zorvin_participantes_do_grupo;
  -- a regra de acesso de `conversas` vale dentro da pergunta: só quem vê
  -- alguma conversa do grupo vê quem está nele
  create policy participantes_quem_ve_o_grupo on public.zorvin_participantes_do_grupo
    for select to authenticated
    using (exists (select 1 from public.conversas c where c.contato_id = zorvin_participantes_do_grupo.contato_id));

  insert into conferencia_093 values
    ('o Acordos assina', (select coalesce(bool_or(assinar_mensagens), false)::text from public.departamentos where slug = 'acordos')),
    ('departamentos que assinam', (select count(*)::text from public.departamentos where assinar_mensagens)),
    ('a fila guarda as menções', (exists (select 1 from information_schema.columns where table_schema = 'public'
                                          and table_name = 'fila_envio' and column_name = 'mencoes'))::text),
    ('participantes conhecidos', (select count(*)::text from public.zorvin_participantes_do_grupo)),
    ('grupos com participantes', (select count(distinct contato_id)::text from public.zorvin_participantes_do_grupo)),
    ('quem não entrou não lê', (not has_table_privilege('anon', 'public.zorvin_participantes_do_grupo', 'select'))::text),
    ('quem entra não escreve', (not has_table_privilege('authenticated', 'public.zorvin_participantes_do_grupo', 'insert'))::text);
end $$;

select item, valor from conferencia_093;
