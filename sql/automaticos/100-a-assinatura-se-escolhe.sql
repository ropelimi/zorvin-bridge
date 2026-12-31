-- ============================================================
--  100 — A ASSINATURA SE ESCOLHE (30/12)
-- ============================================================
--
--  Pedido do Rodrigo, depois de ver a assinatura num grupo da Ropelimi: "Por
--  padrão não pode aparecer a assinatura, pois isso é personalizado para o
--  cliente Canaverde e Aguiar. (...) nas configurações podemos ativar ou
--  desativar essa opção (...), com a opção também de ativar só em grupos ou só
--  nas conversas, ou os dois."
--
--  Até aqui o grupo assinava SEMPRE, em qualquer cliente (093), sem chave.
--
--  AS QUATRO ESCOLHAS: 'nenhuma', 'grupos', 'conversas' e 'todas' (as duas).
--
--  1. `zorvin_palavras.assinatura`: a do Zorvin inteiro. Nasce 'nenhuma'. Vale
--     também para o telefone sem departamento (a UNG não tem departamento).
--  2. `departamentos.assinatura`: a do departamento, quando ele é diferente do
--     Zorvin inteiro. Nula = igual ao Zorvin inteiro.
--
--  O ESCRITÓRIO CONTINUA COMO ESTAVA: onde algum departamento já assinava
--  (`departamentos.assinar_mensagens`, que só o Acordos do escritório tem
--  ligada), a geral vira 'grupos' e a dele vira 'todas'. É o que o 093 fazia:
--  todo grupo, e todas as conversas do Acordos. Onde ninguém assinava, tudo
--  nasce desligado, inclusive nos grupos.
--
--  A herança só roda na vez que CRIA as colunas (regra 5): depois, quem manda é
--  a tela, e rodar de novo não desfaz a escolha.
--
--  `departamentos.assinar_mensagens` fica no banco e ninguém mais a lê, a não
--  ser a ponte que ainda não recebeu este script.
--
--  QUEM LÊ E QUEM ESCREVE: as regras das duas tabelas já servem (lê quem
--  entrou; grava só quem administra, por `zorvin_admin()`).
--
--  DEPENDE DE: 003 (zorvin_palavras) e 093. Rode de novo sem medo.
-- ============================================================

do $ass100$
declare
  v_nova boolean;
begin
  drop table if exists zorvin_conferencia_100;
  create temp table zorvin_conferencia_100 (item text, resposta text);

  if to_regclass('public.zorvin_palavras') is null or to_regclass('public.departamentos') is null then
    insert into zorvin_conferencia_100 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    return;
  end if;

  v_nova := not exists (select 1 from information_schema.columns
                         where table_schema = 'public' and table_name = 'zorvin_palavras' and column_name = 'assinatura');

  alter table public.zorvin_palavras add column if not exists assinatura text not null default 'nenhuma';
  alter table public.departamentos  add column if not exists assinatura text;

  alter table public.zorvin_palavras drop constraint if exists zorvin_palavras_assinatura_valida;
  alter table public.zorvin_palavras add constraint zorvin_palavras_assinatura_valida
    check (assinatura in ('nenhuma', 'grupos', 'conversas', 'todas'));
  alter table public.departamentos drop constraint if exists departamentos_assinatura_valida;
  alter table public.departamentos add constraint departamentos_assinatura_valida
    check (assinatura is null or assinatura in ('nenhuma', 'grupos', 'conversas', 'todas'));

  if v_nova and exists (select 1 from information_schema.columns
                         where table_schema = 'public' and table_name = 'departamentos' and column_name = 'assinar_mensagens') then
    if exists (select 1 from public.departamentos where assinar_mensagens) then
      update public.departamentos set assinatura = 'todas' where assinar_mensagens;
      update public.zorvin_palavras set assinatura = 'grupos' where id;
    end if;
  end if;

  insert into zorvin_conferencia_100
  select 'a assinatura no Zorvin inteiro', coalesce((select assinatura from public.zorvin_palavras limit 1), 'NÃO — falta a linha do 003');
  insert into zorvin_conferencia_100
  select 'departamentos com escolha própria',
         coalesce((select string_agg(nome || ': ' || assinatura, ', ' order by nome)
                     from public.departamentos where assinatura is not null), 'nenhum');
end $ass100$;

select item, resposta from zorvin_conferencia_100;
