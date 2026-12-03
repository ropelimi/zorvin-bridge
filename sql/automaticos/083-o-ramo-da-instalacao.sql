-- ============================================================
--  O RAMO DA INSTALAÇÃO (03/12)
--
--  Pedido do Rodrigo, para vender o Zorvin: os textos e o Quazar sem o jeito
--  de advocacia numa instalação nova, e o escritório como está. E: "ao invés
--  de 'advogado' poderia mudar para um padrão do tipo 'usuário' ou
--  'telefone'".
--
--  ------------------------------------------------------------
--  O QUE ESTE SCRIPT FAZ
--
--  1. `zorvin_copiloto.ramo` ('advocacia' ou 'geral'), padrão 'geral'. A
--     ponte lê o ramo antes de cada pedido à IA: em 'geral', as regras do
--     Quazar saem sem processo, juiz, gov.br, honorários e "escritório de
--     advocacia" (`noRamo`, no index.js). Em 'advocacia', exatamente como
--     hoje. SEM A COLUNA (um banco antes deste script), a ponte vale como
--     'advocacia': nada muda no escritório por causa da ordem da publicação.
--  2. NA RODADA QUE CRIA A COLUNA, decide o ramo da linha que já existe:
--     - o banco montado pela instalação do zero (`zorvin_scripts_aplicados`
--       com `origem = 'instalacao'`) fica 'geral';
--     - qualquer outro (o do escritório, montado pela história) fica
--       'advocacia'.
--     E na instalação do zero, as palavras da casa (003) que continuam as de
--     fábrica ('advogado') viram 'telefone'. O painel diz então "Escolha um
--     telefone na barra lateral" em vez de "um advogado".
--  3. Rodar de novo não muda nada (regra 5 do LEIA-ME): o ramo e as palavras
--     só são decididos na rodada que cria a coluna. Trocar depois é pelo
--     conector, ou pela tela de palavras da casa.
--
--  Sem a tabela do Quazar (024), não faz nada e diz.
-- ============================================================

do $ramo$
declare
  v_nova boolean;
  v_instalacao boolean := false;
begin
  drop table if exists zorvin_conferencia_083;
  create temp table zorvin_conferencia_083 (item text, resposta text);

  if to_regclass('public.zorvin_copiloto') is null then
    insert into zorvin_conferencia_083 values ('sem a tabela do Quazar', 'rode o 024 antes: o ramo não foi criado');
    raise notice 'Zorvin: sem zorvin_copiloto (024) — o script 083 não criou o ramo.';
    return;
  end if;

  v_nova := not exists (select 1 from information_schema.columns
                         where table_schema = 'public' and table_name = 'zorvin_copiloto' and column_name = 'ramo');
  if to_regclass('public.zorvin_scripts_aplicados') is not null then
    execute $q$select exists (select 1 from public.zorvin_scripts_aplicados where origem = 'instalacao')$q$
      into v_instalacao;
  end if;

  if v_nova then
    execute $x$alter table public.zorvin_copiloto add column ramo text not null default 'geral'
                 check (ramo in ('advocacia', 'geral'))$x$;
    execute $x$comment on column public.zorvin_copiloto.ramo is
      'O ramo da instalação: advocacia (o escritório) ou geral. Muda as regras do Quazar.'$x$;
    if not v_instalacao then
      execute $x$update public.zorvin_copiloto set ramo = 'advocacia' where true$x$;
    elsif to_regclass('public.zorvin_palavras') is not null then
      execute $x$update public.zorvin_palavras set singular = 'telefone', plural = 'telefones', genero = 'm'
                   where singular = 'advogado' and plural = 'advogados'$x$;
    end if;
  end if;

  insert into zorvin_conferencia_083
  select 'o ramo existe', 'true'
  union all
  select 'o ramo desta instalação', coalesce((select ramo from public.zorvin_copiloto limit 1), '(sem a linha do Quazar: vale geral)')
  union all
  select 'decidido nesta rodada', case when v_nova then 'sim' else 'não (já existia: nada mudou)' end;
end
$ramo$;

select * from zorvin_conferencia_083;
