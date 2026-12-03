# A instalação do zero

Para o Zorvin de um **cliente novo**: o banco inteiro dele, de uma vez, num
projeto da Supabase recém-criado. O banco do escritório nunca passa por aqui.

## Por que existe

A pasta `sql/` é a história do escritório (55 scripts colados à mão, alguns
desfeitos pelos seguintes), e partes do banco foram feitas à mão e não estão em
arquivo nenhum (o gatilho da prévia e das não lidas, algumas colunas). Os
scripts de `sql/automaticos/` supõem esse banco. Um banco vazio não tinha como
virar Zorvin.

`000-o-zorvin-do-zero.sql` é a estrutura do banco do escritório, **lida do
catálogo** (tabelas, funções, vistas, índices, gatilhos, regras de acesso,
permissões, tempo real e depósitos), mais as sementes genéricas de
`as-sementes.sql`. **Nenhuma linha de dado vem do escritório.**

## Como a ponte a roda

Com `SCRIPTS_AUTOMATICOS=aplicar` **e** `INSTALAR_DO_ZERO=sim` na Render, num
banco **sem** o Zorvin e sem registro de script nenhum, a ponte:

1. roda o script inteiro numa transação só;
2. anota a instalação e os scripts automáticos que ela já contém (a primeira
   linha diz até qual: `-- inclui-ate: 081`) com `origem = 'instalacao'`;
3. segue a rodada de sempre: os automáticos de número maior rodam por cima.

As travas: sem a variável, nada; num banco que já tem `conversas`, nada (a
ponte diz que a variável pode sair, e o próprio script estoura se chegar a
rodar ali). Quebrando no meio, a transação desfaz tudo.

Depois da primeira subida, `INSTALAR_DO_ZERO` pode sair da Render.

## Como gerar de novo

Quando valer a pena (muitos automáticos novos depois do `inclui-ate`), com o
token **só de leitura** da Supabase no ambiente da sessão:

1. rode `a-estrutura-do-banco.sql` no banco do escritório (só lê) e guarde a
   resposta em JSON;
2. `node sql/instalacao/montar.mjs <a resposta.json>` reescreve o
   `000-o-zorvin-do-zero.sql`, com o `inclui-ate` do último automático da pasta;
3. confira num Postgres vazio, com o que a Supabase traz (ver a seção 51-inst
   da prova), que a estrutura montada é igual à lida.

Não edite o `000` à mão: gere de novo. As sementes moram em `as-sementes.sql`.
