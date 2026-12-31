-- ============================================================
--  102 — A FOTO DO NÚMERO VEM DO WHATSAPP (31/12)
-- ============================================================
--
--  Pedido do Rodrigo: "A foto do contato, por padrão deve vir com a imagem de
--  perfil que já existe no WhatsApp, e nas configurações precisa ter a opção
--  de fazer upload de uma nova, para ser usada apenas no sistema. (...) Para o
--  cliente Canaverde e Aguiar, já possuem imagens que foram enviadas via
--  upload, mantenha elas."
--
--  UMA COLUNA SÓ, e nenhuma linha muda de valor.
--
--  `advogados.foto_url` continua sendo a foto que a tela mostra. A coluna nova,
--  `foto_do_whatsapp`, guarda o endereço da NOSSA cópia da foto do WhatsApp. A
--  regra que separa as duas é a comparação:
--
--    foto_url vazia, ou igual a foto_do_whatsapp  →  é a do WhatsApp, e a ponte
--                                                    a troca quando ela mudar;
--    foto_url com qualquer outro endereço         →  alguém a escolheu, e a
--                                                    ponte nunca a toca.
--
--  As fotos do escritório caem na segunda linha sozinhas, sem marca nenhuma. E
--  a que for posta à mão no banco, também.
--
--  QUEM LÊ: só a ponte. A leitura de `advogados` pelo painel é dada coluna a
--  coluna, e esta não é dada (o painel recebe o que precisa pela ponte).
--
--  Rode de novo sem medo.
-- ============================================================

do $foto102$
begin
  drop table if exists zorvin_conferencia_102;
  create temp table zorvin_conferencia_102 (item text, resposta text);

  if to_regclass('public.advogados') is null then
    insert into zorvin_conferencia_102 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    return;
  end if;

  alter table public.advogados add column if not exists foto_do_whatsapp text;

  insert into zorvin_conferencia_102
  select 'a coluna da foto do WhatsApp',
         case when exists (select 1 from information_schema.columns
                            where table_schema = 'public' and table_name = 'advogados'
                              and column_name = 'foto_do_whatsapp') then 'sim' else 'NÃO' end;
  insert into zorvin_conferencia_102
  select 'telefones com foto escolhida, que continua', count(*)::text
    from public.advogados
   where coalesce(foto_url, '') <> '' and foto_url is distinct from foto_do_whatsapp;
end $foto102$;

select item, resposta from zorvin_conferencia_102;
