-- ============================================================
--  095 — O LEGALMAIL PEDE PELO DIA (14/12)
-- ============================================================
--
--  Pedido do Victor (LegalMail), aprovado pelo Rodrigo: a LEA lê todo dia os
--  documentos que os clientes mandaram no dia anterior e os salva no Advbox.
--  A ponte ganhou `GET /legalmail/documentos?data=AAAA-MM-DD` (só os clientes
--  com ficha no Vantoro). Cada pergunta continua anotada em
--  `zorvin_legalmail_acessos`, e a regra do tipo da busca (092) passa a
--  aceitar 'data'. A regra nasceu sem nome no 092: sai toda regra da tabela
--  que fala de `busca`, e entra uma com nome.
--
--  Rode de novo sem medo.
-- ============================================================

create temp table if not exists _conferencia_095 (a_tabela_existe boolean) on commit drop;

do $$
declare r record;
begin
  if to_regclass('public.zorvin_legalmail_acessos') is null then
    raise notice '095: sem a tabela do 092; nada a fazer.';
    return;
  end if;
  for r in select conname from pg_constraint
            where conrelid = 'public.zorvin_legalmail_acessos'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) ilike '%busca%'
  loop
    execute format('alter table public.zorvin_legalmail_acessos drop constraint %I', r.conname);
  end loop;
  alter table public.zorvin_legalmail_acessos
    add constraint zorvin_legalmail_acessos_busca_valida check (busca in ('cpf', 'processo', 'data'));
end $$;

insert into _conferencia_095 values (to_regclass('public.zorvin_legalmail_acessos') is not null);

select
  (select a_tabela_existe from _conferencia_095 limit 1) as a_tabela_existe,
  exists (select 1 from pg_constraint
           where conname = 'zorvin_legalmail_acessos_busca_valida'
             and pg_get_constraintdef(oid) ilike '%data%') as a_busca_aceita_data;
