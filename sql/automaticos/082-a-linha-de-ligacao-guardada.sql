-- ============================================================
--  A LINHA DE LIGAÇÃO GUARDADA NO ZORVIN (03/12)
--
--  Pedido do Rodrigo: "Pode fazer para guardar a senha SIP no Zorvin". Até
--  aqui a conta da Nvoip (o usuário SIP e a senha) era digitada em toda guia
--  nova do Zorvin, por cada pessoa, e a senha morava só na memória da guia.
--  Agora quem administra guarda a conta uma vez, e o Zorvin conecta sozinho
--  quando alguém da equipe clica no telefone de uma conversa.
--
--  ------------------------------------------------------------
--  POR QUE A EQUIPE LÊ A SENHA, e é decisão (dita ao Rodrigo)
--
--  Quem fala SIP com a Nvoip é o NAVEGADOR de quem liga (a biblioteca JsSIP,
--  ver `useLinhaSip.js` no painel): ele precisa da senha para responder ao
--  desafio do servidor. Então quem pode ligar lê a senha — era assim também
--  quando cada pessoa a digitava. O que este script garante:
--
--  - lê só quem entrou E está ativo: quem saiu do escritório (047, 048) não
--    alcança a linha, nem com uma sessão aberta;
--  - grava e apaga só quem administra (`zorvin_admin()`, que já exige admin
--    e ativo);
--  - quem não entrou (`anon`) não alcança nada;
--  - quem mudou e quando são do gatilho, nunca da tela;
--  - a ponte não lê a senha (nada no código dela usa esta tabela).
--
--  ------------------------------------------------------------
--  UMA LINHA SÓ (`check (id)`), como o manual do Quazar (024) e as palavras
--  da casa (003): a linha é a conta da equipe. Ela NÃO nasce aqui: sem linha
--  é "ninguém guardou ainda", e o painel pede a conta como antes. Guardar
--  pela tela é um `upsert`, e "Apagar a conta guardada" apaga a linha.
--
--  Sem as tabelas do Zorvin (a prova 51l-bis, ou um cliente novo antes da
--  instalação), desiste em silêncio. Rodar de novo não muda nada.
-- ============================================================

do $linha$
begin
  drop table if exists zorvin_conferencia_082;
  create temp table zorvin_conferencia_082 (item text, resposta text);

  if to_regclass('public.usuarios') is null or to_regclass('public.conversas') is null
     or to_regprocedure('public.zorvin_admin()') is null
     or not exists (select 1 from information_schema.columns
                    where table_schema = 'public' and table_name = 'usuarios' and column_name = 'ativo') then
    insert into zorvin_conferencia_082
      values ('sem as tabelas do Zorvin', 'a linha de ligação não foi criada');
    raise notice 'Zorvin: sem as tabelas do Zorvin — o script 082 não criou a linha de ligação.';
    return;
  end if;

  execute $x$
    create table if not exists public.zorvin_linha_de_ligacao (
      id              boolean primary key default true check (id),
      wss             text check (wss is null or length(wss) <= 300),
      usuario         text not null check (length(usuario) between 1 and 200),
      senha           text not null check (length(senha) between 1 and 200),
      dominio         text check (dominio is null or length(dominio) <= 200),
      atualizado_em   timestamptz not null default now(),
      atualizado_por  uuid references public.usuarios(id) on delete set null
    )
  $x$;
  execute $x$
    comment on table public.zorvin_linha_de_ligacao is
      'A conta da Nvoip (usuário e senha SIP) que a equipe usa para ligar pelo Zorvin. '
      'Uma linha só. Lê quem entrou e está ativo; grava quem administra.'
  $x$;

  -- QUEM MUDOU E QUANDO: do gatilho, nunca da tela.
  execute $x$
    create or replace function public.zorvin_linha_de_ligacao_quem() returns trigger
      language plpgsql set search_path = public, auth as $f$
    begin
      new.atualizado_em := now();
      new.atualizado_por := auth.uid();
      return new;
    end
    $f$
  $x$;
  execute 'drop trigger if exists zorvin_linha_de_ligacao_quem on public.zorvin_linha_de_ligacao';
  execute 'create trigger zorvin_linha_de_ligacao_quem before insert or update on public.zorvin_linha_de_ligacao
             for each row execute function public.zorvin_linha_de_ligacao_quem()';

  execute 'alter table public.zorvin_linha_de_ligacao enable row level security';
  -- A HERANÇA DA SUPABASE SAI INTEIRA antes de dar só o que a tela usa (a
  -- armadilha nº 5): `truncate` não passa pela regra de acesso.
  execute 'revoke all on public.zorvin_linha_de_ligacao from public';
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on public.zorvin_linha_de_ligacao from anon';
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'revoke all on public.zorvin_linha_de_ligacao from authenticated';
    execute 'drop policy if exists zorvin_linha_de_ligacao_leitura on public.zorvin_linha_de_ligacao';
    execute 'create policy zorvin_linha_de_ligacao_leitura on public.zorvin_linha_de_ligacao
               for select to authenticated
               using (exists (select 1 from public.usuarios u
                               where u.id = auth.uid() and u.ativo is not false))';
    -- ESCRITA SEPARADA DA LEITURA, e não `for all` (a régua do 003).
    execute 'drop policy if exists zorvin_linha_de_ligacao_criar on public.zorvin_linha_de_ligacao';
    execute 'create policy zorvin_linha_de_ligacao_criar on public.zorvin_linha_de_ligacao
               for insert to authenticated with check (public.zorvin_admin())';
    execute 'drop policy if exists zorvin_linha_de_ligacao_mudar on public.zorvin_linha_de_ligacao';
    execute 'create policy zorvin_linha_de_ligacao_mudar on public.zorvin_linha_de_ligacao
               for update to authenticated
               using (public.zorvin_admin()) with check (public.zorvin_admin())';
    execute 'drop policy if exists zorvin_linha_de_ligacao_apagar on public.zorvin_linha_de_ligacao';
    execute 'create policy zorvin_linha_de_ligacao_apagar on public.zorvin_linha_de_ligacao
               for delete to authenticated using (public.zorvin_admin())';
    execute 'grant select, insert, update, delete on public.zorvin_linha_de_ligacao to authenticated';
  end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'grant select on public.zorvin_linha_de_ligacao to service_role';
  end if;

  insert into zorvin_conferencia_082
  select 'a linha de ligação existe', (to_regclass('public.zorvin_linha_de_ligacao') is not null)::text
  union all
  select 'conta guardada', case when exists (select 1 from public.zorvin_linha_de_ligacao) then 'sim' else 'ainda não' end;
end
$linha$;

-- ----------------------------------------------------------
--  A CONFERÊNCIA NO PAPEL DE QUEM ATENDE (a régua do 012): quem entrou lê a
--  tabela sem "permission denied", quem não administra não grava, e quem não
--  entrou não alcança nada. Tudo dentro do bloco, desfeito junto.
-- ----------------------------------------------------------
do $conf$
declare
  v_gravou boolean := false;
begin
  if to_regclass('public.zorvin_linha_de_ligacao') is null
     or not exists (select 1 from pg_roles where rolname = 'authenticated') then
    return;
  end if;
  begin
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('role', 'authenticated', true);
    perform count(*) from public.zorvin_linha_de_ligacao;
    begin
      insert into public.zorvin_linha_de_ligacao (id, usuario, senha) values (true, 'x', 'x')
        on conflict (id) do nothing;
      v_gravou := found;
    exception when insufficient_privilege then
      v_gravou := false;
    end;
    execute 'reset role';
    insert into zorvin_conferencia_082 values ('quem entrou lê a linha sem erro', 'true');
    insert into zorvin_conferencia_082 values ('só quem administra grava a conta',
      case when v_gravou then 'NÃO — quem não administra conseguiu gravar' else 'true' end);
  exception when others then
    insert into zorvin_conferencia_082
      values ('quem entrou lê a linha sem erro', 'NÃO — ' || sqlerrm || ' (código ' || sqlstate || ')');
  end;
  if exists (select 1 from pg_roles where rolname = 'anon') then
    insert into zorvin_conferencia_082 values ('quem não entrou não alcança a linha',
      case when has_table_privilege('anon', 'public.zorvin_linha_de_ligacao', 'select')
           then 'NÃO — anon tem select' else 'true' end);
  end if;
end
$conf$;

select * from zorvin_conferencia_082;
