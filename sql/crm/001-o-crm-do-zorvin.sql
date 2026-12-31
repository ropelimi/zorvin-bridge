-- ============================================================
--  CRM 001 — OS CONTATOS SALVOS NO CELULAR, DENTRO DO ZORVIN (30/12)
--
--  Pedido do Rodrigo, para a instalação da Ropelimi, que não tem sistema de
--  CRM: ver no Zorvin os contatos com o nome que ele salvou no iPhone, e ter a
--  ficha de cada um ali dentro.
--
--  ESTE ARQUIVO NÃO É AUTOMÁTICO, e é de propósito. Os de `sql/automaticos`
--  rodam sozinhos em TODOS os clientes; o CRM é só de quem o liga. Ele se roda
--  uma vez no banco do cliente, e depois se põe `CRM_PROPRIO=ligado` na ponte.
--  Ver o LEIA-ME desta pasta.
--
--  ------------------------------------------------------------
--  O NOME DA AGENDA MORA EM `contatos.nome`, e não numa coluna nova
--
--  `contatos.nome` é o que toda tela, toda busca e toda função já lê. Uma
--  coluna a mais teria de entrar em cada uma delas, nos três clientes. Então o
--  que muda é QUEM manda nela: num contato que está na agenda, um gatilho
--  recusa o nome do perfil do WhatsApp (que chega a cada mensagem) e o guarda
--  em `nome_perfil`. O nome escrito à mão no Zorvin (`nome_zorvin`) continua
--  na frente dos dois.
--
--  ------------------------------------------------------------
--  QUEM VÊ O CONTATO VÊ A FICHA, por construção
--
--  As regras daqui perguntam só "você enxerga este contato?" — a resposta é a
--  regra de `contatos`. No dia em que existir a permissão por usuário para ver
--  todos os contatos ou não, ela muda lá, e a ficha obedece sem mudar nada aqui.
--
--  Rodar de novo não muda nada.
-- ============================================================

create table if not exists public.zorvin_crm_pessoas (
  id           uuid primary key default gen_random_uuid(),
  nome_agenda  text,                    -- como está salvo no celular
  agenda_em    timestamptz,             -- quando veio de lá pela última vez
  tipo         text check (tipo is null or tipo in ('cliente','interessado','fornecedor','pessoal')),
  empresa      text check (char_length(empresa) <= 200),
  email        text check (char_length(email) <= 200),
  observacoes  text check (char_length(observacoes) <= 5000),
  criado_em    timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

-- Um contato do Zorvin é UM NÚMERO; uma pessoa pode ter vários.
create table if not exists public.zorvin_crm_telefones (
  contato_id  uuid primary key references public.contatos(id) on delete cascade,
  pessoa_id   uuid not null references public.zorvin_crm_pessoas(id) on delete cascade,
  nome_perfil text                      -- o nome que a pessoa pôs no WhatsApp dela
);
create index if not exists zorvin_crm_telefones_pessoa on public.zorvin_crm_telefones (pessoa_id);

create table if not exists public.zorvin_crm_estado (
  id         boolean primary key default true check (id),
  trazida_em timestamptz,               -- a primeira vez; sem ela, nada se atualiza sozinho
  ultima_em  timestamptz,
  origem     text,
  resumo     jsonb
);
insert into public.zorvin_crm_estado (id) values (true) on conflict do nothing;

-- O MESMO CELULAR, DE QUALQUER FORMA QUE ESTEJA ESCRITO: a conta de
-- `chaveDoNumero` (numeros.js do painel), sem o 55 e sempre com o nono dígito.
create or replace function public.zorvin_crm_chave(p_numero text) returns text
language sql immutable set search_path = '' as $f$
  select case when length(n) = 10 and substr(n, 3, 1) in ('6','7','8','9')
              then substr(n, 1, 2) || '9' || substr(n, 3) else n end
  from (select case when d like '55%' and length(d) in (12, 13) then substr(d, 3) else d end as n
          from (select regexp_replace(coalesce(p_numero, ''), '\D', '', 'g') as d) a) b
$f$;

-- ------------------------------------------------------------
--  TODO CONTATO TEM FICHA. O que já existia ganha agora; o novo, ao nascer.
--  Uma falha aqui NUNCA segura a mensagem de um cliente: vira aviso no log.
-- ------------------------------------------------------------
create or replace function public.zorvin_crm_contato_novo() returns trigger
language plpgsql security definer set search_path = 'public' as $f$
declare v uuid;
begin
  if new.numero like 'grupo:%' then return null; end if;
  insert into zorvin_crm_pessoas default values returning id into v;
  insert into zorvin_crm_telefones (contato_id, pessoa_id) values (new.id, v);
  return null;
exception when others then
  raise warning 'Zorvin (CRM): o contato novo ficou sem ficha (%).', sqlerrm;
  return null;
end $f$;
drop trigger if exists zorvin_crm_contato_novo on public.contatos;
create trigger zorvin_crm_contato_novo after insert on public.contatos
  for each row execute function public.zorvin_crm_contato_novo();

create or replace function public.zorvin_crm_o_nome_da_agenda_fica() returns trigger
language plpgsql security definer set search_path = 'public' as $f$
declare v text;
begin
  select p.nome_agenda into v from zorvin_crm_telefones t
    join zorvin_crm_pessoas p on p.id = t.pessoa_id where t.contato_id = new.id;
  if v is null or new.nome is not distinct from v then return new; end if;
  if nullif(btrim(new.nome), '') is not null then
    update zorvin_crm_telefones set nome_perfil = new.nome
     where contato_id = new.id and nome_perfil is distinct from new.nome;
  end if;
  new.nome := v;
  return new;
exception when others then
  raise warning 'Zorvin (CRM): não conferi o nome da agenda (%).', sqlerrm;
  return new;
end $f$;
drop trigger if exists zorvin_crm_o_nome_da_agenda_fica on public.contatos;
create trigger zorvin_crm_o_nome_da_agenda_fica before update of nome on public.contatos
  for each row execute function public.zorvin_crm_o_nome_da_agenda_fica();

-- A ficha de quem falta (os que já existiam, e o que um aviso acima deixou).
create or replace function public.zorvin_crm_completar() returns integer
language plpgsql security definer set search_path = 'public' as $f$
declare r record; v uuid; n integer := 0;
begin
  for r in select c.id from contatos c left join zorvin_crm_telefones t on t.contato_id = c.id
            where t.contato_id is null and c.numero not like 'grupo:%' loop
    insert into zorvin_crm_pessoas default values returning id into v;
    insert into zorvin_crm_telefones (contato_id, pessoa_id) values (r.id, v);
    n := n + 1;
  end loop;
  return n;
end $f$;
select public.zorvin_crm_completar();

-- ------------------------------------------------------------
--  TRAZER A AGENDA — e a MESMA conta serve para conferir antes
--
--  `p_itens`: [{ "nome", "numeros": ["5511…"], "empresa", "email" }], já com o
--  código do país (quem limpa é a ponte). `p_aplicar = false` só responde o que
--  mudaria. Tudo numa transação: ou entra inteiro, ou não entra nada.
--
--  O que nunca acontece: apagar contato, trocar nome escrito à mão no Zorvin,
--  juntar conversas, ou passar por cima de empresa e e-mail já preenchidos.
-- ------------------------------------------------------------
create or replace function public.zorvin_crm_trazer(p_itens jsonb, p_origem text, p_aplicar boolean default false)
returns jsonb language plpgsql security definer set search_path = 'public' as $f$
declare v jsonb; v_repetidos integer; r record; v_fica uuid;
begin
  if p_origem not in ('whatsapp', 'arquivo') then raise exception 'origem desconhecida'; end if;
  -- Duas rodadas ao mesmo tempo (o botão e a do dia) criariam contato em dobro.
  perform pg_advisory_xact_lock(823005077);

  drop table if exists pg_temp.crm_itens, pg_temp.crm_nums, pg_temp.crm_alvo;
  create temp table crm_itens on commit drop as
    select o::int as item,
           left(btrim(regexp_replace(coalesce(i ->> 'nome', ''), '\s+', ' ', 'g')), 120) as nome,
           left(nullif(btrim(i ->> 'empresa'), ''), 200) as empresa,
           left(nullif(btrim(i ->> 'email'), ''), 200) as email,
           i -> 'numeros' as numeros
      from jsonb_array_elements(coalesce(p_itens, '[]'::jsonb)) with ordinality x(i, o);
  delete from crm_itens where nome = '' or jsonb_typeof(numeros) is distinct from 'array';

  -- O número salvo duas vezes (com e sem o 9, ou em dois cartões) conta uma.
  create temp table crm_nums on commit drop as
    select distinct on (chave) chave, item, ordem, numero from (
      select zorvin_crm_chave(n) as chave, i.item, o as ordem, regexp_replace(n, '\D', '', 'g') as numero
        from crm_itens i, jsonb_array_elements_text(i.numeros) with ordinality y(n, o)) q
     where length(numero) between 8 and 15 order by chave, item, ordem;
  select (select count(*) from crm_itens i, jsonb_array_elements_text(i.numeros) n
           where length(regexp_replace(n, '\D', '', 'g')) between 8 and 15)
         - (select count(*) from crm_nums) into v_repetidos;

  create temp table crm_alvo on commit drop as
    select n.chave, n.numero, n.item, n.ordem, i.nome, c.id as contato_id, c.nome as antes, c.nome_zorvin,
           c.numero as numero_do_contato
      from crm_nums n join crm_itens i using (item)
      left join (select id, nome, nome_zorvin, numero, zorvin_crm_chave(numero) as chave
                   from contatos where numero not like 'grupo:%') c on c.chave = n.chave;

  select jsonb_build_object(
    'pessoas',   (select count(distinct item) from crm_alvo),
    'numeros',   (select count(distinct chave) from crm_alvo),
    'novos',     (select count(*) from crm_alvo where contato_id is null),
    'trocam',    (select count(*) from crm_alvo where contato_id is not null and nome_zorvin is null and antes is distinct from nome),
    'mantidos',  (select count(*) from crm_alvo where nome_zorvin is not null),
    'iguais',    (select count(*) from crm_alvo where contato_id is not null and nome_zorvin is null and antes is not distinct from nome),
    'repetidos', v_repetidos,
    'amostra',   coalesce((select jsonb_agg(jsonb_build_object('antes', coalesce(nullif(antes, ''), '+' || numero_do_contato), 'depois', nome) order by nome)
                   from (select * from crm_alvo where contato_id is not null and nome_zorvin is null and antes is distinct from nome
                          order by nome limit 200) a), '[]'::jsonb)) into v;
  if not coalesce(p_aplicar, false) then return v || jsonb_build_object('aplicado', false); end if;

  insert into contatos (numero, nome) select numero, nome from crm_alvo where contato_id is null
    on conflict (numero) do nothing;
  update crm_alvo a set contato_id = c.id from contatos c where a.contato_id is null and c.numero = a.numero;
  perform zorvin_crm_completar();

  -- O nome do perfil que estava na tela não se perde: vai para a ficha.
  update zorvin_crm_telefones t set nome_perfil = a.antes from crm_alvo a, zorvin_crm_pessoas p
   where t.contato_id = a.contato_id and p.id = t.pessoa_id and p.nome_agenda is null
     and t.nome_perfil is null and nullif(btrim(a.antes), '') is not null and a.antes is distinct from a.nome;

  -- OS NÚMEROS DO MESMO CARTÃO SÃO UMA PESSOA SÓ. Só o arquivo sabe disso; o
  -- WhatsApp devolve número por número, e nome igual não prova que é a mesma.
  if p_origem = 'arquivo' then
    for r in select a.item, array_agg(distinct t.pessoa_id) as pessoas from crm_alvo a
               join zorvin_crm_telefones t on t.contato_id = a.contato_id
              group by a.item having count(distinct t.pessoa_id) > 1 loop
      select id into v_fica from zorvin_crm_pessoas where id = any(r.pessoas)
       order by (tipo is null and empresa is null and email is null and observacoes is null), criado_em, id limit 1;
      update zorvin_crm_pessoas f set
          tipo = coalesce(f.tipo, o.tipo), empresa = coalesce(f.empresa, o.empresa), email = coalesce(f.email, o.email),
          observacoes = left(nullif(concat_ws(E'\n', f.observacoes, o.observacoes), ''), 5000)
        from (select max(tipo) tipo, max(empresa) empresa, max(email) email, string_agg(observacoes, E'\n') observacoes
                from zorvin_crm_pessoas where id = any(r.pessoas) and id <> v_fica) o
       where f.id = v_fica;
      update zorvin_crm_telefones t set pessoa_id = v_fica from crm_alvo a
       where a.item = r.item and t.contato_id = a.contato_id;
      -- Só sai a ficha que ficou sem número nenhum: a que ainda tem outro fica.
      delete from zorvin_crm_pessoas p where p.id = any(r.pessoas) and p.id <> v_fica
         and not exists (select 1 from zorvin_crm_telefones t where t.pessoa_id = p.id);
    end loop;
  end if;

  update zorvin_crm_pessoas p set nome_agenda = q.nome, agenda_em = now(),
         empresa = coalesce(p.empresa, q.empresa), email = coalesce(p.email, q.email)
    from (select distinct on (t.pessoa_id) t.pessoa_id, a.nome, i.empresa, i.email
            from crm_alvo a join crm_itens i using (item) join zorvin_crm_telefones t on t.contato_id = a.contato_id
           order by t.pessoa_id, a.item, a.ordem) q
   where p.id = q.pessoa_id;
  update contatos c set nome = p.nome_agenda from zorvin_crm_telefones t, zorvin_crm_pessoas p
   where t.contato_id = c.id and p.id = t.pessoa_id and p.nome_agenda is not null
     and c.nome is distinct from p.nome_agenda;

  update zorvin_crm_estado set trazida_em = coalesce(trazida_em, now()), ultima_em = now(),
         origem = p_origem, resumo = v - 'amostra' where id;
  return v || jsonb_build_object('aplicado', true);
end $f$;

-- O nome da agenda que vem JUNTO COM A MENSAGEM: o contato que ele acabou de
-- salvar aparece certo na próxima mensagem, sem esperar a rodada do dia.
-- Com mais de um telefone ligado, a mensagem só preenche o que está vazio (dois
-- celulares podem ter a mesma pessoa com nomes diferentes, e o nome ficaria
-- trocando a cada mensagem); quem muda é a rodada do dia.
create or replace function public.zorvin_crm_nome_da_mensagem(p_contato uuid, p_nome text)
returns boolean language plpgsql security definer set search_path = 'public' as $f$
declare v text := left(btrim(regexp_replace(coalesce(p_nome, ''), '\s+', ' ', 'g')), 120); v_pessoa uuid; v_atual text;
begin
  if v = '' or not exists (select 1 from zorvin_crm_estado where trazida_em is not null) then return false; end if;
  select p.id, p.nome_agenda into v_pessoa, v_atual from zorvin_crm_telefones t
    join zorvin_crm_pessoas p on p.id = t.pessoa_id where t.contato_id = p_contato;
  if v_pessoa is null or v_atual is not distinct from v then return false; end if;
  if v_atual is not null and (select count(*) from advogados where coalesce(ativo, true)) > 1 then return false; end if;
  update zorvin_crm_telefones t set nome_perfil = c.nome from contatos c
   where t.contato_id = p_contato and c.id = p_contato and v_atual is null and nullif(btrim(c.nome), '') is not null;
  update zorvin_crm_pessoas set nome_agenda = v, agenda_em = now() where id = v_pessoa;
  update contatos c set nome = v from zorvin_crm_telefones t where t.pessoa_id = v_pessoa and c.id = t.contato_id;
  return true;
end $f$;

create or replace function public.zorvin_crm_marcar_a_hora() returns trigger
language plpgsql set search_path = '' as $f$ begin new.atualizado_em := now(); return new; end $f$;
drop trigger if exists zorvin_crm_marcar_a_hora on public.zorvin_crm_pessoas;
create trigger zorvin_crm_marcar_a_hora before update on public.zorvin_crm_pessoas
  for each row execute function public.zorvin_crm_marcar_a_hora();

-- ------------------------------------------------------------
--  AS PERMISSÕES. Tabela e função novas em `public` nascem abertas na
--  Supabase: primeiro fecha tudo, depois abre só o que a tela usa.
-- ------------------------------------------------------------
alter table public.zorvin_crm_pessoas   enable row level security;
alter table public.zorvin_crm_telefones enable row level security;
alter table public.zorvin_crm_estado    enable row level security;
revoke all on public.zorvin_crm_pessoas, public.zorvin_crm_telefones, public.zorvin_crm_estado from public, anon, authenticated;
grant all on public.zorvin_crm_pessoas, public.zorvin_crm_telefones, public.zorvin_crm_estado to service_role;
grant select on public.zorvin_crm_pessoas, public.zorvin_crm_telefones, public.zorvin_crm_estado to authenticated;
grant update (tipo, empresa, email, observacoes) on public.zorvin_crm_pessoas to authenticated;

drop policy if exists "crm: quem ve o contato ve o telefone" on public.zorvin_crm_telefones;
create policy "crm: quem ve o contato ve o telefone" on public.zorvin_crm_telefones for select to authenticated
  using (exists (select 1 from public.contatos c where c.id = contato_id));
drop policy if exists "crm: quem ve o contato ve a ficha" on public.zorvin_crm_pessoas;
create policy "crm: quem ve o contato ve a ficha" on public.zorvin_crm_pessoas for select to authenticated
  using (exists (select 1 from public.zorvin_crm_telefones t where t.pessoa_id = zorvin_crm_pessoas.id));
drop policy if exists "crm: quem ve a ficha a preenche" on public.zorvin_crm_pessoas;
create policy "crm: quem ve a ficha a preenche" on public.zorvin_crm_pessoas for update to authenticated
  using (exists (select 1 from public.zorvin_crm_telefones t where t.pessoa_id = zorvin_crm_pessoas.id))
  with check (exists (select 1 from public.zorvin_crm_telefones t where t.pessoa_id = zorvin_crm_pessoas.id));
drop policy if exists "crm: todos leem o estado" on public.zorvin_crm_estado;
create policy "crm: todos leem o estado" on public.zorvin_crm_estado for select to authenticated using (true);

revoke all on function public.zorvin_crm_trazer(jsonb, text, boolean), public.zorvin_crm_completar(),
  public.zorvin_crm_nome_da_mensagem(uuid, text), public.zorvin_crm_contato_novo(),
  public.zorvin_crm_o_nome_da_agenda_fica(), public.zorvin_crm_marcar_a_hora(), public.zorvin_crm_chave(text)
  from public, anon, authenticated;
grant execute on function public.zorvin_crm_trazer(jsonb, text, boolean), public.zorvin_crm_completar(),
  public.zorvin_crm_nome_da_mensagem(uuid, text), public.zorvin_crm_chave(text) to service_role;

select (select count(*) from public.zorvin_crm_telefones) as contatos_com_ficha,
       (select count(*) from public.contatos c where c.numero not like 'grupo:%'
          and not exists (select 1 from public.zorvin_crm_telefones t where t.contato_id = c.id)) as sem_ficha;
