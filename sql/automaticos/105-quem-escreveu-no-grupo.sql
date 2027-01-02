-- ============================================================
--  105 — O NÚMERO DE QUEM ESCREVEU NO GRUPO (02/01)
-- ============================================================
--
--  Pedido do Rodrigo: nos grupos, mostrar o nome que ele salvou, e não o do
--  perfil do WhatsApp. A mensagem de grupo só guardava o nome do perfil
--  (`enviado_por`), que a pessoa troca quando quer e que duas podem ter igual.
--
--  `mensagens.autor_numero`: o número de quem escreveu, só dígitos, só nas
--  RECEBIDAS em grupo. A ponte grava daqui em diante; o nome salvo é o painel
--  que busca, na hora de mostrar. `enviado_por` não muda.
--
--  AS ANTIGAS ganham o número por dois caminhos, nesta ordem:
--    1. o evento guardado na caixa de entrada (30 dias), que traz o número;
--    2. o nome do perfil, quando só uma pessoa do grupo o tem
--       (`zorvin_participantes_do_grupo`, script 093).
--  Quem não casar fica sem número, e continua com o nome do perfil.
--
--  Rode de novo sem medo: só preenche o que está vazio.
-- ============================================================

do $autor105$
begin
  drop table if exists zorvin_conferencia_105;
  create temp table zorvin_conferencia_105 (item text, resposta text);

  if to_regclass('public.mensagens') is null or to_regclass('public.conversas') is null or to_regclass('public.contatos') is null then
    insert into zorvin_conferencia_105 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    return;
  end if;

  alter table public.mensagens add column if not exists autor_numero text;

  if to_regclass('public.eventos_recebidos') is not null then
    update public.mensagens m set autor_numero = x.numero
    from (
      select distinct on (e.corpo->'message'->>'messageid', lower(split_part(e.corpo->'message'->>'chatid', '@', 1)))
             e.corpo->'message'->>'messageid' id,
             'grupo:' || lower(split_part(e.corpo->'message'->>'chatid', '@', 1)) grupo,
             regexp_replace(split_part(e.corpo->'message'->>'sender_pn', '@', 1), '\D', '', 'g') numero
      from public.eventos_recebidos e
      where e.corpo->'message'->>'isGroup' = 'true'
        and coalesce(e.corpo->'message'->>'fromMe', 'false') <> 'true'
        and regexp_replace(split_part(coalesce(e.corpo->'message'->>'sender_pn', ''), '@', 1), '\D', '', 'g') ~ '^[0-9]{8,20}$'
    ) x
    join public.contatos ct on ct.numero = x.grupo
    join public.conversas c on c.contato_id = ct.id
    where m.conversa_id = c.id and m.id_uazapi = x.id and m.origem = 'contato' and m.autor_numero is null;
  end if;

  if to_regclass('public.zorvin_participantes_do_grupo') is not null then
    update public.mensagens m set autor_numero = p.numero
    from (select contato_id, nome, min(numero) numero from public.zorvin_participantes_do_grupo
          where nome is not null group by contato_id, nome having count(*) = 1) p
    join public.conversas c on c.contato_id = p.contato_id
    where m.conversa_id = c.id and m.origem = 'contato' and m.autor_numero is null and btrim(m.enviado_por) = p.nome;
  end if;

  insert into zorvin_conferencia_105
  select 'mensagens recebidas em grupos', count(*)::text from public.mensagens m
    join public.conversas c on c.id = m.conversa_id join public.contatos ct on ct.id = c.contato_id
   where ct.numero like 'grupo:%' and m.origem = 'contato'
  union all
  select 'com o número de quem escreveu', count(*)::text from public.mensagens where autor_numero is not null
  union all
  select 'quem entra lê o número',
         case when to_regrole('authenticated') is null or has_column_privilege('authenticated', 'public.mensagens', 'autor_numero', 'select')
              then 'sim' else 'NÃO' end;
end $autor105$;

select item, resposta from zorvin_conferencia_105;
