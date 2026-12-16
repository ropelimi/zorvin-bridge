-- ============================================================
--  097 — A PRIMEIRA MENSAGEM DA CAPTAÇÃO, ESCRITA NO ZORVIN (16/12)
--
--  Pedido do Rodrigo: "Faça o Zorvin usar um texto próprio na UNG". A
--  mensagem do Concurso de Bolsas vinha pronta do sistema da UNG, e terminava
--  em "é só responder esta mensagem". Para o WhatsApp não bloquear o número de
--  novo, a primeira mensagem tem de pedir uma resposta fácil (uma pergunta de
--  sim ou não), e depois o Quazar segue a conversa.
--
--  zorvin_captacao_ritmo.mensagem: o texto, com as variáveis {nome} (o
--  primeiro nome do aluno; sem nome, "Oi, {nome}!" vira "Oi!"). Nulo
--  = vale a mensagem que vem do sistema da UNG, como antes. A ponte o lê a
--  cada rodada: trocar o texto é uma linha de SQL, sem publicar nada.
--
--  O escritório não tem captação, e esta coluna não muda nada nele.
-- ============================================================

do $msg$
begin
  drop table if exists zorvin_conferencia_097;
  create temp table zorvin_conferencia_097 (item text, resposta text);

  if to_regclass('public.zorvin_captacao_ritmo') is null then
    insert into zorvin_conferencia_097 values ('sem o ritmo da captação (090)', 'nada a fazer aqui');
    raise notice 'Zorvin: sem o ritmo da captação (090) — script 097 não fez nada.';
    return;
  end if;

  alter table public.zorvin_captacao_ritmo add column if not exists mensagem text;
  if not exists (select 1 from pg_constraint where conname = 'zorvin_captacao_ritmo_mensagem_teto') then
    alter table public.zorvin_captacao_ritmo add constraint zorvin_captacao_ritmo_mensagem_teto
      check (mensagem is null or char_length(mensagem) between 1 and 1000);
  end if;

  insert into zorvin_conferencia_097 values
    ('a coluna da mensagem existe',
     exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'zorvin_captacao_ritmo' and column_name = 'mensagem')::text),
    ('a mensagem própria está escrita',
     coalesce((select (mensagem is not null)::text from public.zorvin_captacao_ritmo limit 1), 'sem linha do ritmo'));
end
$msg$;

select * from zorvin_conferencia_097;
