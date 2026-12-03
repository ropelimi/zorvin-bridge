-- ============================================================
--  A FAXINA SÓ ONDE SE ESCOLHE (03/12)
--
--  Pedido do Rodrigo, para vender o Zorvin: as funções que são só do jeito do
--  escritório nascem desligadas numa instalação nova.
--
--  Medido nas rotinas da ponte em 03/12: quase todas já nascem desligadas
--  numa instalação nova (dependem do Vantoro, de uma chave por departamento
--  ou de uma configuração que ninguém fez). A exceção era a FAXINA DO QUAZAR
--  (064): ela liga sozinha e finaliza as conversas paradas há 7 dias e as que
--  o Quazar lê como encerradas. Foi pedido do escritório para zerar o SAC; numa
--  empresa nova, seria uma ação que ninguém escolheu.
--
--  1. `zorvin_copiloto.faxina` (padrão falso). A ponte lê antes de cada volta
--     da faxina: falso, nada é finalizado sozinho. SEM A COLUNA (um banco antes
--     deste script), a faxina roda, como sempre.
--  2. NA RODADA QUE CRIA A COLUNA: o banco montado pela instalação do zero
--     (`origem = 'instalacao'` em `zorvin_scripts_aplicados`) fica desligado;
--     qualquer outro (o do escritório) fica LIGADO, como está hoje.
--  3. Rodar de novo não muda a chave (regra 5). Ligar numa instalação é pelo
--     conector (`update zorvin_copiloto set faxina = true where true`).
--
--  Sem a tabela do Quazar (024), não faz nada e diz.
-- ============================================================

do $faxina$
declare
  v_nova boolean;
  v_instalacao boolean := false;
begin
  drop table if exists zorvin_conferencia_084;
  create temp table zorvin_conferencia_084 (item text, resposta text);

  if to_regclass('public.zorvin_copiloto') is null then
    insert into zorvin_conferencia_084 values ('sem a tabela do Quazar', 'rode o 024 antes: a chave da faxina não foi criada');
    raise notice 'Zorvin: sem zorvin_copiloto (024) — o script 084 não criou a chave da faxina.';
    return;
  end if;

  v_nova := not exists (select 1 from information_schema.columns
                         where table_schema = 'public' and table_name = 'zorvin_copiloto' and column_name = 'faxina');
  if to_regclass('public.zorvin_scripts_aplicados') is not null then
    execute $q$select exists (select 1 from public.zorvin_scripts_aplicados where origem = 'instalacao')$q$
      into v_instalacao;
  end if;

  if v_nova then
    execute $x$alter table public.zorvin_copiloto add column faxina boolean not null default false$x$;
    execute $x$comment on column public.zorvin_copiloto.faxina is
      'A faxina do Quazar (064) finaliza sozinha as conversas paradas. Falso: nada é finalizado sozinho.'$x$;
    if not v_instalacao then
      execute $x$update public.zorvin_copiloto set faxina = true where true$x$;
    end if;
  end if;

  insert into zorvin_conferencia_084
  select 'a chave da faxina existe', 'true'
  union all
  select 'a faxina nesta instalação', coalesce((select case when faxina then 'ligada' else 'desligada' end
                                                  from public.zorvin_copiloto limit 1), '(sem a linha do Quazar: desligada)')
  union all
  select 'decidido nesta rodada', case when v_nova then 'sim' else 'não (já existia: nada mudou)' end;
end
$faxina$;

select * from zorvin_conferencia_084;
