# Instalar o Zorvin de um cliente novo

> O passo a passo para montar o Ropelimi Zorvin de outra empresa. Escrito para
> o Rodrigo (o que ele faz no navegador) e para a sessão do Claude Code que o
> ajuda em cada cliente (o que ela confere).

**O banco do escritório não é tocado em momento nenhum.** Cada cliente tem os
seus próprios serviços: o projeto da Supabase, a ponte e o painel na Render, e
uma instância da Uazapi por telefone. O código é o mesmo para todos.

**A marca não muda:** é sempre Ropelimi Zorvin, e o assistente é sempre o
Quazar. O que muda por cliente é o que eles dizem.

**Nenhuma senha, token ou chave vai para o chat.** Cada valor é copiado de um
site e colado direto no campo de outro (quase sempre na Render). A sessão do
Claude pergunta só se já foi feito, nunca o valor.

## O que o cliente recebe sem fazer nada

A primeira subida da ponte monta o banco inteiro sozinha, pelo
`sql/instalacao/000-o-zorvin-do-zero.sql` (ver o `LEIA-ME.md` da pasta). Ela
cria:

- as tabelas, as regras de acesso e as funções;
- o tempo real (as mensagens aparecem sem recarregar);
- os depósitos de arquivos (`anexos` e `avatares`);
- as sementes genéricas:
  - a palavra "telefone" no lugar de "advogado";
  - um manual do Quazar para "a empresa";
  - os assuntos do Finalizar;
  - os feriados nacionais até 2028.

**Já vem desligado tudo o que é do jeito do escritório:**

- o Vantoro;
- o jeito de advocacia nas regras do Quazar (script 083);
- a faxina do Quazar (script 084);
- a resposta fora do horário, a distribuição e o Quazar respondendo sozinho.
  Esses têm uma chave por departamento ou por telefone, e todas nascem
  desligadas.

Não há tabela para criar nem SQL para colar.

## Antes de começar

Uma lista do que o cliente precisa ter, cada coisa numa conta DELE:

| o quê | onde | para quê |
|---|---|---|
| uma conta na Supabase | supabase.com | o banco e o login |
| uma conta na Render | render.com | a ponte e o painel |
| uma instância da Uazapi por telefone de WhatsApp | o servidor da Uazapi | ligar cada WhatsApp ao Zorvin |
| (opcional) uma chave da Anthropic | console.anthropic.com | o Quazar |
| (opcional) uma chave do Groq | console.groq.com | transcrever os áudios |
| (opcional) uma chave da ElevenLabs | elevenlabs.io | a voz do Quazar |

**A Render é sempre no plano gratuito (Free), e numa conta só deste cliente.**
O plano gratuito dá 750 horas de máquina por mês para a conta inteira, somadas
entre os serviços. A ponte, mantida acordada o mês inteiro (passo 2b), gasta
umas 744. Por isso a conta da Render deste cliente tem só a ponte e o painel
dele: o painel é um site estático e não conta horas. Duas pontes na mesma conta
esgotam as horas por volta do dia 20, e a Render suspende todos os serviços da
conta até o mês seguinte. O plano pago não é usado.

## Passo 1 — o projeto da Supabase

1. **Novo projeto**, na região **South America (São Paulo)**. Guarde a senha do
   banco num lugar seguro (ela vai para a Render no passo 2).
2. **Authentication → Sign In / Providers → Email**: desligue **Confirm
   email**. O Zorvin não manda e-mail de confirmação, e com isso ligado
   ninguém entraria.
3. Deixe aberta a página **Connect** (botão no alto do projeto) e
   **Project Settings → API**. Os valores do passo 2 saem dali.

Não rode nenhum SQL. O banco fica vazio até a ponte subir.

## Passo 2 — a ponte na Render

**New → Web Service**, ligado ao repositório `ropelimi/zorvin-bridge`:

| campo | valor |
|---|---|
| Branch | `main` |
| Build Command | `npm install` |
| Start Command | `npm start` |
| Instance Type | **Free** (sempre) |

**Environment**, uma variável por linha:

| variável | de onde vem |
|---|---|
| `SUPABASE_URL` | Project Settings → API → Project URL |
| `SUPABASE_SERVICE_KEY` | Project Settings → API → a chave **service_role** (secreta) |
| `SUPABASE_JWT_SECRET` | Project Settings → API → JWT Secret (opcional, mas recomendado: deixa o login funcionando se o serviço de login da Supabase cair) |
| `DATABASE_URL` | Connect → **Session pooler** (não a "Direct connection", que a Render não alcança). Pode colar como vem, com `[YOUR-PASSWORD]` dentro |
| `DATABASE_PASSWORD` | a senha do banco do passo 1 |
| `SCRIPTS_AUTOMATICOS` | `aplicar` |
| `INSTALAR_DO_ZERO` | `sim` |
| `IMPORT_TOKEN` | uma senha forte inventada na hora (protege as portas de manutenção) |

Salve. A primeira subida leva alguns minutos e monta o banco.

**Conferir:** no log da Render aparece a instalação do zero, e depois a rodada
dos scripts. Abrindo o endereço da ponte (`https://<nome>.onrender.com`), a
página diz `Zorvin bridge online`. Copie esse endereço: ele vai no passo 3 e no
passo 5.

**Depois de a primeira subida dar certo**, `INSTALAR_DO_ZERO` pode sair (num
banco que já tem o Zorvin ela não faz nada, e o log diz isso).

## Passo 2b — manter a ponte sempre acordada (cron-job.org)

No plano gratuito, a ponte **dorme** depois de 15 minutos sem receber nada.
Dormindo, a fila de envio para (uma mensagem agendada sai atrasada) e a
primeira mensagem que chega espera ela acordar. Para não dormir, um serviço
gratuito a chama a cada 10 minutos:

1. Crie uma conta em **cron-job.org**, com o e-mail do cliente.
2. **Create cronjob**:

| campo | valor |
|---|---|
| Title | `Zorvin <cliente> — manter acordada` |
| URL | o endereço da ponte, com a barra no fim (`https://<nome>.onrender.com/`) |
| Execution schedule | a cada 10 minutos |
| Notify on failure | ligado (avisa por e-mail se a ponte cair) |

**Conferir:** na lista de tarefas do cron-job.org, o **History** mostra cada
chamada com `200 OK`.

**Não ponha a ponte de outro cliente nesta conta da Render**: com duas pontes
acordadas, as 750 horas do mês acabam por volta do dia 20 (ver "Antes de
começar").

## Passo 3 — o painel na Render

**New → Static Site**, ligado ao repositório `ropelimi/zorvin-painel`:

| campo | valor |
|---|---|
| Branch | `main` |
| Build Command | `npm install && npm run build` |
| Publish Directory | `dist` |

**Environment:**

| variável | valor |
|---|---|
| `VITE_SUPABASE_URL` | a mesma `SUPABASE_URL` da ponte |
| `VITE_SUPABASE_ANON_KEY` | Project Settings → API → a chave **anon** (pública) |
| `VITE_BRIDGE_URL` | o endereço da ponte, sem barra no fim |
| `VITE_VANTORO` | `desligado` (o cliente não tem Vantoro) |

Na ponte, acrescente `PAINEL_ORIGEM` com o endereço do painel
(`https://<nome>.onrender.com`, sem barra no fim). É opcional: sem ela a ponte
aceita qualquer origem.

**Atenção à ordem:** o painel grava as variáveis na hora de montar. Variável
posta depois só vale com uma publicação nova do painel.

## Passo 4 — a primeira conta, que administra

1. Supabase → **Authentication → Users → Add user**: o e-mail e a senha de
   quem vai administrar o Zorvin do cliente. Marque **Auto Confirm User**.
2. Entre no painel com esse e-mail e essa senha.

**A primeira conta do banco nasce administradora** (script 001). As outras
pessoas da equipe são cadastradas pelo próprio painel: Departamentos e acessos
→ Atendentes → **Adicionar pessoa**, onde também se marca quem administra e o
que cada um vê.

## Passo 5 — os telefones (a Uazapi)

**Na Uazapi**, para cada telefone de WhatsApp:

1. crie a instância e leia o QR Code no celular dessa linha;
2. em **Webhook**, ponha `https://<ponte>.onrender.com/webhook`, com os eventos
   de mensagens (`messages`), de atualização de mensagens (`messages_update`) e
   de presença (`presence`). **Desligue** "excluir mensagens enviadas pela
   API", se a Uazapi oferecer: a ponte precisa do eco para confirmar o envio.

**No Zorvin**, o telefone entra no banco, porque ainda não há tela para
cadastrar a linha. Quem faz é a sessão do Claude, pelo conector da Supabase
**do cliente**, com estes dados:

- o nome que aparece na barra;
- o número com DDI e DDD, só dígitos (ex.: `5511999998888`);
- o nome da instância;
- o servidor da Uazapi.

**O token da instância nunca passa pelo chat.** A sessão cria a linha sem ele,
e o Rodrigo cola o token direto na Supabase (Table Editor → `advogados` →
coluna `token`).

Os departamentos se criam pelo painel (Departamentos e acessos), e cada
telefone é posto no seu departamento ali mesmo.

## Passo 6 — o que se liga depois, se o cliente quiser

| o quê | como |
|---|---|
| o nome da empresa, com que o Quazar se apresenta à noite | `update zorvin_copiloto set nome_do_escritorio = '…' where true;` pelo conector |
| o Quazar (sugerir, melhorar, resumir) | `ANTHROPIC_API_KEY` na ponte |
| transcrever os áudios | `GROQ_API_KEY` na ponte |
| "Marcar como lida" valendo também no WhatsApp (o contato vê os tiques azuis) | `LIDA_NO_WHATSAPP` = `ligado` na ponte |
| a voz do Quazar | `ELEVENLABS_API_KEY` na ponte, e a voz escolhida em Departamentos e acessos → Quazar |
| o manual do Quazar, do jeito da empresa | Departamentos e acessos → Quazar |
| a resposta fora do horário e o Quazar à noite | Departamentos e acessos → Fora do horário, por departamento |
| a distribuição das conversas novas | Departamentos e acessos → Distribuição |
| a faxina do Quazar (finalizar sozinho o que parou) | `update zorvin_copiloto set faxina = true where true;` pelo conector (script 084) |
| as palavras da casa ("telefone", "advogado", "corretor"…) | Departamentos e acessos → Departamentos e telefones |
| o Quazar respondendo sozinho os contatos novos, de dia | `insert into zorvin_quazar_de_dia (advogado_id, modo) values ('<id do telefone>', 'valendo') on conflict (advogado_id) do update set modo = 'valendo';` pelo conector (072) |
| **a captação de alunos** (o cliente tem um sistema que manda a mensagem pronta de cada aluno, como o da UNG) | ver logo abaixo |

### A captação de alunos (script 088)

Para o cliente com um sistema de captação (o primeiro foi a UNG Itaquá, com o
Concurso de Bolsas): o sistema dele diz quais alunos já têm a mensagem pronta,
e a ponte manda pelo WhatsApp, sozinha, e devolve o que aconteceu.

1. **No sistema do cliente**, um administrador cria o token da integração
   (no da UNG: aba **Equipe** → Integração → criar token; começa com `cbu_`).
   O token é mostrado uma vez só: copie direto para a Render, e não para o chat.
2. **Na ponte do cliente** (Render → Environment):

| variável | valor |
|---|---|
| `CAPTACAO_API_URL` | o endereço do sistema do cliente com `/api/integracao/v1` no fim (ex.: `https://concurso-bolsas-ung.onrender.com/api/integracao/v1`), sem barra no fim |
| `CAPTACAO_API_TOKEN` | o token do passo 1 |
| `CAPTACAO_TELEFONE` | opcional: o número (ou o nome) do telefone que manda. Sem ela, vale o único telefone ativo |
| `CAPTACAO_POR_HORA` | opcional, padrão 30: quantas mensagens por hora, no máximo |
| `CAPTACAO_DE` e `CAPTACAO_ATE` | opcional, padrão 8 e 20: o horário de Brasília em que as mensagens saem (de segunda a sábado; domingo só com `CAPTACAO_DOMINGO=sim`) |

Conferir: no log da ponte aparece *"Captação: N mensagem(ns) de bolsa na fila"*,
e no sistema do cliente a coluna Mensagem passa a dizer "enviada".

**Comece devagar**: um número novo mandando muitas mensagens seguidas a quem não
o tem na agenda pode ser bloqueado pelo WhatsApp. Os 30 por hora são o teto; nos
primeiros dias, 10 a 15 por hora é mais seguro.

## Para a sessão do Claude Code que ajuda a instalar

- **Comece numa sessão nova**, com o conector da Supabase apontado para o
  projeto DO CLIENTE. Antes de rodar qualquer SQL, confira com
  `select count(*) from public.conversas` que é um banco novo (o do escritório
  tem milhares de conversas). Nunca rode nada no projeto do escritório
  (`xnhcffdlbggihbvpifcf`) durante uma instalação.
- **Não peça valor de chave, senha ou token no chat.** Pergunte só se foi
  colado, e confira pelo efeito: a página da ponte, o log, a aba Atualizações
  do banco do painel.
- **Conferências depois do passo 2**:
  - `select origem, count(*) from zorvin_scripts_aplicados group by 1;`: as
    linhas `instalacao` são as que a instalação já contém (até o `inclui-ate`),
    e as de número maior rodaram por cima, na mesma subida;
  - `select ramo, faxina from zorvin_copiloto;` tem de dizer `geral` e
    `false`;
  - `select singular from zorvin_palavras;` tem de dizer `telefone`.
- **O telefone** (passo 5), pelo conector do cliente:

  ```sql
  insert into public.advogados (nome, numero, instancia, servidor)
  values ('Atendimento', '5511999998888', 'nome-da-instancia', 'https://<servidor>.uazapi.com')
  returning id;
  ```

  O token fica para o Rodrigo colar no Table Editor.
- **Uma publicação vale para todos os clientes.** Os serviços de cada cliente
  apontam para o mesmo `main`, e a Render publica sozinha em cada um. Um script
  novo de `sql/automaticos/` roda no banco de cada cliente na subida, e por isso
  tem de servir a um banco sem os dados do escritório (as guardas de sempre, a
  regra 5 do LEIA-ME da pasta).
- **O que ainda não tem tela**, e por isso vai pelo conector: o telefone (e o
  token dele), o nome da empresa e a chave da faxina.
