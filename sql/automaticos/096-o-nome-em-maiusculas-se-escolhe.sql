-- ============================================================
--  096. O NOME EM MAIÚSCULAS SE ESCOLHE (15/12)
--
--  >>> A PONTE APLICA SOZINHA (sql/automaticos). <<<
--  Pode rodar de novo sem medo — a pasta inteira, na ordem (regra 5).
--
--  ------------------------------------------------------------
--  O PEDIDO
--
--  "Preciso que o nome do contato seja o mesmo da ficha do contato" (Rodrigo,
--  15/12, com a foto de uma conversa da UNG: o alto dizia "Ester", e a Ficha
--  do contato "Ana Ester Teixeira dos Santos"). A ponte passa a pôr o nome da
--  ficha em contatos.nome_zorvin, e o gatilho do 076 o gravaria em
--  maiúsculas ("ANA ESTER TEIXEIRA DOS SANTOS"): de novo diferente da ficha.
--
--  ------------------------------------------------------------
--  O QUE ESTE SCRIPT FAZ
--
--    zorvin_palavras.nome_em_maiusculas   padrão VERDADEIRO: o escritório
--                                         continua com as maiúsculas do 076.
--    zorvin_nome_em_maiusculas()          o gatilho do 076, que agora lê a
--                                         chave. Desligada, só tira os espaços
--                                         das pontas (e o vazio vira nulo).
--
--  Desligar numa instalação é pelo conector:
--    update zorvin_palavras set nome_em_maiusculas = false where true;
--  Os nomes já gravados em maiúsculas continuam como estão.
--
--  A versão de referência do gatilho passa a ser a deste script (regra 5).
--
--  DEPENDE DE: 003 (zorvin_palavras) e 076.
-- ============================================================

do $nome096$
begin
  drop table if exists zorvin_conferencia_096;
  create temp table zorvin_conferencia_096 (item text, resposta text);

  if to_regclass('public.contatos') is null or to_regclass('public.zorvin_palavras') is null then
    insert into zorvin_conferencia_096 values ('sem as tabelas do Zorvin', 'nada a fazer aqui');
    return;
  end if;

  alter table public.zorvin_palavras add column if not exists nome_em_maiusculas boolean not null default true;

  -- Lê a chave com o poder do dono: o gatilho dispara no papel de quem grava.
  create or replace function public.zorvin_nome_em_maiusculas()
  returns trigger language plpgsql security definer set search_path = public as $f$
  declare
    j jsonb := to_jsonb(new);
    v text;
    v_maiusc boolean;
  begin
    select coalesce(bool_and(nome_em_maiusculas), true) into v_maiusc from public.zorvin_palavras;
    v_maiusc := coalesce(v_maiusc, true);
    if j ? 'nome_zorvin' then
      v := nullif(btrim(j ->> 'nome_zorvin'), '');
      if v_maiusc then v := upper(v); end if;
      if v is distinct from (j ->> 'nome_zorvin') then
        new := jsonb_populate_record(new, jsonb_build_object('nome_zorvin', v));
      end if;
    end if;
    if j ? 'vantoro_nome' then
      v := nullif(btrim(j ->> 'vantoro_nome'), '');
      if v_maiusc then v := upper(v); end if;
      if v is distinct from (j ->> 'vantoro_nome') then
        new := jsonb_populate_record(new, jsonb_build_object('vantoro_nome', v));
      end if;
    end if;
    return new;
  exception when others then
    raise warning 'Zorvin: o nome do contato não foi arrumado (%).', sqlerrm;
    return new;
  end $f$;

  revoke all on function public.zorvin_nome_em_maiusculas() from public;
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on function public.zorvin_nome_em_maiusculas() from anon';
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'revoke all on function public.zorvin_nome_em_maiusculas() from authenticated';
  end if;

  drop trigger if exists zorvin_nome_em_maiusculas on public.contatos;
  create trigger zorvin_nome_em_maiusculas
    before insert or update on public.contatos
    for each row execute function public.zorvin_nome_em_maiusculas();

  insert into zorvin_conferencia_096
  select 'o nome em maiúsculas (a chave)', coalesce(bool_and(nome_em_maiusculas)::text, 'sem linha: maiúsculas')
    from public.zorvin_palavras;
  insert into zorvin_conferencia_096
  select 'o gatilho existe',
         (exists (select 1 from pg_trigger where tgname = 'zorvin_nome_em_maiusculas'
                   and tgrelid = 'public.contatos'::regclass))::text;
end $nome096$;

select * from zorvin_conferencia_096;
