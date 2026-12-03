// MONTA O SCRIPT DE INSTALAÇÃO A PARTIR DA ESTRUTURA LIDA DO BANCO.
//
//   node sql/instalacao/montar.mjs estrutura.json
//
// `estrutura.json` é a resposta de `a-estrutura-do-banco.sql`, rodada no
// banco de referência (uma lista de {ord, nome, sql}). O script sai em
// `000-o-zorvin-do-zero.sql`, ao lado deste arquivo. Ver o LEIA-ME.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const aqui = path.dirname(fileURLToPath(import.meta.url));
const pecas = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
if (!Array.isArray(pecas) || !pecas.length) throw new Error("a estrutura não veio: confira a resposta da consulta");

// Até qual script automático esta estrutura já contém: o último da pasta.
const automaticos = fs.readdirSync(path.join(aqui, "..", "automaticos")).filter((n) => /^\d+-.*\.sql$/.test(n)).sort();
const incluiAte = automaticos[automaticos.length - 1].match(/^(\d+)/)[1];

// A TABELA DE CONTROLE DOS SCRIPTS fica de fora: quem a cria é a ponte, antes
// de rodar a instalação, e criá-la de novo aqui faria a instalação estourar.
const daPonte = (p) => /(^|[.:|])zorvin_scripts_aplicados([.:(]|$)/.test(p.nome);

// AS FUNÇÕES VÊM ANTES DAS TABELAS: uma coluna calculada (`contatos.busca`)
// chama uma função, e com `check_function_bodies` desligado as funções nascem
// sem conferir o corpo, que cita tabelas ainda por criar.
const posicao = (o) => (o === 40 ? 15 : o);
const lista = pecas.filter((p) => !daPonte(p))
  .sort((a, b) => posicao(a.ord) - posicao(b.ord) || (a.nome < b.nome ? -1 : a.nome > b.nome ? 1 : 0));

// MAINTAIN (o Postgres 17) não entra: ninguém do painel faz manutenção de
// tabela, e sem ele o mesmo script roda no Postgres 16 das provas.
const semMaintain = (sql) => sql.replace(/, MAINTAIN|MAINTAIN, /g, "");

const corpo = lista.map((p) => `-- ${p.nome}\n${semMaintain(p.sql).trim().replace(/;?$/, ";")}`).join("\n\n");

const sementes = fs.readFileSync(path.join(aqui, "as-sementes.sql"), "utf8");

const script = `-- inclui-ate: ${incluiAte}
-- O ZORVIN DO ZERO: o banco inteiro de um cliente novo, de uma vez.
--
-- GERADO por sql/instalacao/montar.mjs a partir da estrutura do banco do
-- escritório (só a estrutura: nenhuma linha de dado veio de lá). Não edite à
-- mão: gere de novo. Ver sql/instalacao/LEIA-ME.md.
--
-- Contém o resultado dos scripts automáticos até o ${incluiAte}. A ponte o roda
-- numa transação só, e só com INSTALAR_DO_ZERO=sim num banco SEM o Zorvin; em
-- seguida anota de 001 a ${incluiAte} como aplicados pela instalação, e os
-- seguintes rodam como sempre.

-- A TRAVA: num banco que já tem o Zorvin, nada acontece.
do $trava$ begin
  if to_regclass('public.conversas') is not null then
    raise exception 'Este banco já tem o Zorvin: a instalação do zero não roda aqui.';
  end if;
end $trava$;

set local check_function_bodies = off;
set local search_path = public, extensions;

create extension if not exists pg_trgm schema extensions;
create extension if not exists unaccent schema extensions;
create extension if not exists pgcrypto schema extensions;
create extension if not exists "uuid-ossp" schema extensions;

${corpo}

-- A HERANÇA FECHADA (o 032): tabela, sequência e função novas não nascem
-- abertas para quem não entrou, e função nova não nasce executável por todos.
alter default privileges for role postgres in schema public revoke all on tables from anon;
alter default privileges for role postgres in schema public revoke all on sequences from anon;
alter default privileges for role postgres in schema public revoke all on functions from anon;
alter default privileges for role postgres revoke execute on functions from public;

${sementes.trim()}

-- A CONFERÊNCIA
select (select count(*) from pg_tables where schemaname = 'public') as tabelas,
       (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public') as funcoes,
       (select count(*) from pg_policies where schemaname = 'public') as politicas,
       to_regprocedure('public.zorvin_admin()') is not null as tem_a_regra_de_quem_administra,
       exists (select 1 from pg_trigger where tgname = 'zorvin_usuario_novo') as primeira_conta_nasce_administradora,
       (select count(*) from public.zorvin_assuntos) as assuntos_do_ja_tratei;
`;
fs.writeFileSync(path.join(aqui, "000-o-zorvin-do-zero.sql"), script);
console.log(`000-o-zorvin-do-zero.sql: ${lista.length} peças, inclui até o ${incluiAte}, ${script.length} caracteres.`);
