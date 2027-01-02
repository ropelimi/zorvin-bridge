-- ============================================================
--  104 — A RESPOSTA A UM STATUS APARECE COMO NO WHATSAPP (02/01)
-- ============================================================
--
--  Pedido do Rodrigo: "Quando alguém responder um stories, precisa na conversa
--  do Zorvin aparecer igual aparece no WhatsApp."
--
--  Três colunas novas, e as respostas que já estavam no banco:
--
--  1. `mensagens.resposta_status`: a mensagem cita um status, e não outra
--     mensagem da conversa.
--  2. `mensagens.resposta_miniatura`: a miniatura que o WhatsApp manda dentro
--     do próprio aviso (uns 10 KB). Fica com a mensagem, e por isso continua
--     aparecendo depois que o status sai do ar, em 24 horas.
--  3. `fila_envio.resposta_status`: a resposta que NÓS damos pelo Zorvin.
--
--  AS DE ANTES são completadas pelo aviso guardado em `eventos_recebidos`. Só
--  elas são escritas; a citação comum continua como estava.
--
--  Rode de novo sem medo: só preenche o que está vazio.
-- ============================================================

do $resposta104$
declare
  v_achadas int := 0;
  v_feitas int := 0;
begin
  drop table if exists zorvin_conferencia_104;
  create temp table zorvin_conferencia_104 (item text, resposta text);

  if to_regclass('public.mensagens') is null or to_regclass('public.fila_envio') is null then
    insert into zorvin_conferencia_104 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    return;
  end if;

  alter table public.mensagens add column if not exists resposta_status boolean;
  alter table public.mensagens add column if not exists resposta_miniatura text;
  alter table public.fila_envio add column if not exists resposta_status boolean;

  if to_regclass('public.eventos_recebidos') is not null then
    drop table if exists zorvin_respostas_104;
    create temp table zorvin_respostas_104 as
    select distinct on (msg, citada) msg, citada, mini
      from (
        select corpo->'message'->>'messageid' as msg,
               ctx->>'stanzaID' as citada,
               coalesce(ctx->'quotedMessage'->'imageMessage'->>'JPEGThumbnail',
                        ctx->'quotedMessage'->'videoMessage'->>'JPEGThumbnail') as mini
          from (select corpo, corpo->'message'->'content'->'contextInfo' as ctx
                  from public.eventos_recebidos) e
         where ctx->>'remoteJID' = 'status@broadcast'
      ) r
     where msg is not null and citada is not null
     order by msg, citada, mini nulls last;
    select count(*) into v_achadas from zorvin_respostas_104;

    -- O `chr(59)` é o ponto e vírgula do endereço da imagem: escrito solto, a
    -- prova 137 (nenhum UPDATE sem WHERE) leria o comando como acabado ali.
    update public.mensagens m
       set resposta_status = true,
           resposta_miniatura = case
             when length(r.mini) <= 60000 and r.mini ~ '^/9j/[A-Za-z0-9+/=]+$' then 'data:image/jpeg' || chr(59) || 'base64,' || r.mini
           end
      from zorvin_respostas_104 r
     where m.id_uazapi = r.msg and m.responder_id_uazapi = r.citada and m.resposta_status is null;
    get diagnostics v_feitas = row_count;
    drop table zorvin_respostas_104;
  end if;

  insert into zorvin_conferencia_104
  select 'as três colunas existem',
         case when (select count(*) from information_schema.columns
                     where table_schema = 'public'
                       and (table_name, column_name) in (('mensagens', 'resposta_status'),
                            ('mensagens', 'resposta_miniatura'), ('fila_envio', 'resposta_status'))) = 3
              then 'sim' else 'NÃO' end;
  insert into zorvin_conferencia_104 values ('respostas a status nos avisos guardados', v_achadas::text);
  insert into zorvin_conferencia_104 values ('completadas agora', v_feitas::text);
  insert into zorvin_conferencia_104
  select 'com miniatura', count(*)::text from public.mensagens where resposta_status and resposta_miniatura is not null;
end $resposta104$;

select item, resposta from zorvin_conferencia_104;
