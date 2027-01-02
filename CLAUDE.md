# CLAUDE.md — Zorvin Bridge (a ponte)

> Contexto do projeto para o Claude Code. Leia antes de qualquer alteração.

## Quem é o usuário

Rodrigo (@ropelimi), gerente comercial de um escritório de advocacia. **Não é desenvolvedor** — se descreve como leigo. Explique em linguagem simples, evite jargão, e prefira dar o passo a passo em vez de assumir conhecimento de terminal, Git ou infraestrutura. Fala português (pt-BR).

## O que é o Zorvin

Central de atendimento de WhatsApp da equipe de **Acordos e Execução** do escritório, sob a marca **Ropelimi**. Permite que qualquer atendente da equipe veja e responda as conversas de WhatsApp de **vários advogados** (hoje ~8, pode crescer até 20) num único painel, estilo WhatsApp Web.

Sistema **separado** do Vantoro (o dashboard comercial do mesmo usuário). Não compartilham banco, login nem código.

## Arquitetura (3 peças)

```
WhatsApp ⇄ Uazapi ⇄ [zorvin-bridge] ⇄ Supabase ⇄ [zorvin-painel]
                     (este repo)                   (repo separado)
```

- **zorvin-bridge** (ESTE REPO) — Node.js + Express. Recebe webhooks da Uazapi e grava no Supabase; processa a `fila_envio` e envia mensagens via Uazapi. Hospedado no **Render** como Web Service, no plano free: dorme 15 minutos depois da última chamada, e o cronjob que a mantinha acordada parou em 05/08 — ver "A ponte dorme à noite" abaixo.
- **zorvin-painel** — Vite + React. Interface estilo WhatsApp Web. Hospedado no Render como **Static Site**.
- **Supabase** — banco Postgres + Auth + Realtime + Storage. Projeto **separado** do Vantoro.

## Este repositório

```
index.js          — todo o código da ponte
package.json      — deps: express, @supabase/supabase-js, pg
sql/              — história: os 55 scripts já rodados à mão
sql/automaticos/  — daqui para a frente: a ponte aplica sozinha
```

Variáveis de ambiente (no Render):
- `SUPABASE_URL`
- `SUPABASE_SERVICE_KEY` — chave **service_role** (ignora RLS, é o que permite a ponte escrever)
- `SUPABASE_JWT_SECRET` — o **JWT Secret** do projeto (Supabase → Settings → API → JWT Secret).
  **Opcional.** Sem ela a entrada funciona como sempre funcionou; com ela, a ponte
  consegue assinar a sessão sozinha quando o Auth do Supabase está fora do ar, e
  confere as sessões sem sair da máquina. Ver "A entrada" abaixo.
- `IMPORT_TOKEN` — a senha da porta `/importar-historico`, que relê pela Uazapi o
  passado de uma conversa ou de um grupo. **Sem ela a porta recusa TUDO**, inclusive
  quem tem direito de usá-la. Ela faltava nesta lista, e foi por isso que nunca foi
  criada no Render: em 02/09 o resgate do histórico de um grupo esbarrou aqui, e a
  resposta da época mandava procurar erro de digitação num token que estava certo.
- `VANTORO_LENTA_MS` — a partir de quantos milissegundos uma ida ao Vantoro merece
  uma linha no log. **Opcional**, padrão 3000. Ver "Quanto o Vantoro demora" abaixo.
- `VANTORO_429_ESPERA_MS`, `VANTORO_429_TETO_MS` e `VANTORO_PAUSA_MS` — quanto
  esperar quando a hospedagem do Vantoro pede uma pausa sem dizer quanto (padrão
  2 s), acima de quanto não esperar (8 s) e quanto as rodadas automáticas ficam
  paradas depois (1 min). **Opcionais**, para a bancada. Ver "O Vantoro pediu uma
  pausa (429, 05/11)" abaixo.
- `VANTORO_ACORDADO_DE`, `VANTORO_ACORDADO_ATE`, `VANTORO_ACORDADO_SABADO` e
  `VANTORO_ACORDADO_DOMINGO` — a janela em que a ponte mantém o Vantoro
  acordado (padrão: das 7h às 20h, sábado sim, domingo não). **Opcionais.** Ver
  "A prova da janela do Vantoro reprovava todo domingo (01/11)".
- `PAINEL_ORIGEM` — o endereço do painel, para a ponte só aceitar pedidos de
  lá. **Opcional: sem ela, aceita qualquer origem.**
- `DATABASE_URL` — o endereço do **Session Pooler** do Supabase, para a ponte
  aplicar sozinha os scripts de `sql/automaticos/`. **Opcional: sem ela, tudo
  como antes** e as mudanças de banco continuam sendo coladas à mão. Ver "Os
  scripts que se aplicam sozinhos" abaixo. Pode ir **como a Supabase mostra**,
  com `[YOUR-PASSWORD]` dentro. **No escritório ela está ligada desde 08/10**,
  com `SCRIPTS_AUTOMATICOS=aplicar` — ver "Ligado em produção".
- `DATABASE_PASSWORD` — a senha do banco, à parte do endereço. **Opcional**, e é
  o jeito recomendado: senha com `@`, `#`, `/` ou `?` escrita crua dentro do
  endereço o parte no lugar errado.
- `SCRIPTS_AUTOMATICOS` — `conferir` (padrão) ou `aplicar`. **Opcional.**
- `INSTALAR_DO_ZERO` — `sim` faz a ponte montar o banco inteiro de um **cliente
  novo**, num projeto da Supabase vazio, pelo `sql/instalacao/`. **Só num banco
  sem o Zorvin**: no do escritório ela nunca é posta, e se fosse, nada
  aconteceria. Ver "A instalação do zero (03/12)".
- `SCRIPTS_RODADOS_A_MAO` — o número do último script de `sql/automaticos/` que
  já foi colado à mão (ex.: `020`). **Só vale na primeira vez**, com a tabela de
  controle vazia. Ver "O marco" abaixo.
- `ANTHROPIC_API_KEY` — a chave da Anthropic, para o copiloto ("Sugerir
  resposta"). **Opcional: sem ela o botão não aparece** e a rota diz qual
  variável falta. Ver "O copiloto", abaixo.
- `COPILOTO_MODELO` — o modelo do copiloto. **Opcional**, padrão
  `claude-haiku-5-5`. Trocar aqui não pede publicação.
- `COPILOTO_PESQUISA` — `desligada` tira a pesquisa na internet do "Sugerir
  resposta". **Opcional: sem ela, a IA pesquisa quando a pergunta do cliente é
  de fora do que o escritório sabe.** Ver "O "Sugerir resposta" pesquisa na
  internet (19/11)".
- `QUAZAR_DIA` — `desligado` faz o Quazar de dia parar: nem o ensaio, nem a
  resposta aos contatos novos dos telefones que valem. **Opcional: sem ela, ele
  escreve nos telefones em ensaio e responde nos que valem** (e só com
  `ANTHROPIC_API_KEY`). `QUAZAR_DIA_INTERVALO_MS`, `QUAZAR_DIA_PRIMEIRA_MS` e
  `QUAZAR_DIA_QUIETO_S` são para a bancada. Ver "O Quazar de dia no SAC, em
  ensaio (script 061, 19/11)" e "O Quazar de dia, valendo: os contatos novos
  (script 072, 25/11)".
- `QUAZAR_MODELO_BASTIDORES` — o modelo das tarefas de bastidor do Quazar
  (ler as conversas para aprender e ler as respostas aos avisos). **Opcional**,
  padrão `claude-haiku-5-5`. Ver "O gasto do Quazar (script 058, 08/11)".
- `QUAZAR_MODELO_REVISADO` — o modelo do que a equipe lê antes de enviar: o
  "Sugerir resposta", o "Pedir uma mudança" e o "Melhorar o texto".
  **Opcional**, padrão `claude-haiku-5-5`. Pôr `claude-sonnet-5-5` desfaz a
  troca sem publicar nada. Ver "O que a equipe revisa vai para o Haiku (22/12)".
- `ANEXO_TETO_MB` — acima de quantos MB um anexo recebido não é baixado.
  **Opcional**, padrão 50, que é o que a memória da ponte aguenta com folga.
  Ver "A memória da ponte", abaixo.
- `PERMISSOES_INTERVALO_MS` e `PERMISSOES_PRIMEIRA_MS` — de quanto em quanto
  a rodada das permissões roda (padrão 3 min) e quando é a primeira (20 s
  depois de subir). **Opcionais**, para a bancada. Ver "A auditoria de 27/10".
- `GROQ_API_KEY` — a chave do Groq, para transcrever os áudios (no clique e
  sozinho). **Sem ela, nada é transcrito** e o botão diz qual variável falta.
  `GROQ_API_URL` e `GROQ_MODELO` são opcionais. Ver "Transcrever um áudio".
- `TRANSCRICAO_AUTOMATICA` — `desligada` volta a transcrição a ser só no
  clique, sem mexer no código. **Opcional: sem ela, os áudios são
  transcritos sozinhos.** `TRANSCRICAO_INTERVALO_MS` e
  `TRANSCRICAO_PRIMEIRA_MS` (os dois com padrão de 20 s) são para a bancada.
- `ELEVENLABS_API_KEY` — a chave da ElevenLabs, para a voz do Quazar (ele lê o
  resumo da conversa em voz alta). **Opcional: sem ela, o botão de ouvir o
  resumo não aparece**, e a tela de escolher a voz diz qual variável falta.
  `ELEVENLABS_API_URL` (a bancada aponta para uma ElevenLabs de mentira),
  `QUAZAR_VOZ_MODELO` (padrão `eleven_multilingual_v2`, o que fala) e
  `QUAZAR_VOZ_DESENHO` (padrão `eleven_multilingual_ttv_v2`, o que desenha a voz)
  são opcionais. Ver "A voz do Quazar (script 062, 24/11)".
- `FUNIL_IA` — `desligada` faz a IA não mover o funil, mesmo nos funis com a
  chave ligada. **Opcional: sem ela, a IA move os funis em que quem
  administra ligou a chave** (e só com `ANTHROPIC_API_KEY`).
  `FUNIL_IA_INTERVALO_MS`, `FUNIL_IA_PRIMEIRA_MS` e `FUNIL_IA_QUIETO_MIN` são
  para a bancada. Ver "A IA move o funil (script 044, 02/11)".
- `ACOMPANHAMENTO` — `desligado` faz nenhum lembrete de acompanhamento nascer
  sozinho. **Opcional: sem ela, os lembretes nascem pelas regras que quem
  administra escreveu em cada etapa.** `ACOMPANHAMENTO_INTERVALO_MS` (padrão
  10 min) e `ACOMPANHAMENTO_PRIMEIRA_MS` (2 min) são para a bancada. Ver "O
  acompanhamento por etapa (script 045, 02/11)".
- `COPILOTO_APRENDER` — `desligado` faz o copiloto não ler as conversas (as
  notas param de crescer; as lições da equipe continuam valendo). **Opcional:
  sem ela, a ponte lê um pedaço de conversas por minuto** (e só com
  `ANTHROPIC_API_KEY`). `COPILOTO_APRENDER_INTERVALO_MS` (padrão 1 min),
  `COPILOTO_APRENDER_PRIMEIRA_MS` (3 min) e `COPILOTO_APRENDER_MINIMO` (150)
  são para a bancada. Ver "O copiloto aprende (script 050, 05/11)".
- `QUAZAR_NOITE` — `desligado` faz o Quazar não escrever as respostas da
  noite (e, nos departamentos que valem, a mensagem pronta volta a sair).
  **Opcional: sem ela, ele escreve nos departamentos em ensaio e responde nos
  que valem** (e só com `ANTHROPIC_API_KEY`). `QUAZAR_NOITE_INTERVALO_MS`
  (padrão 15 s), `QUAZAR_NOITE_PRIMEIRA_MS` (90 s) e `QUAZAR_NOITE_QUIETO_S`
  (60: o minuto que o Rodrigo pediu) são para a bancada. Ver "O Quazar à
  noite, em ensaio (script 055, 06/11)" e "O Quazar à noite, valendo (script
  059, 18/11)".
- `FAXINA` — `desligada` faz a faxina do Quazar parar inteira (o silêncio de 7
  dias, a leitura e a retomada). **Opcional: sem ela, a faxina roda de 5 em 5
  minutos**; sem `ANTHROPIC_API_KEY`, só o silêncio de 3 dias (eram 7 até 19/12). `FAXINA_INTERVALO_MS`
  (padrão 5 min), `FAXINA_PRIMEIRA_MS` (3 min) e `FAXINA_PAUSA_MS` (400 ms) são
  para a bancada. Ver "A faxina do Quazar (script 064, 25/11)".
- `ATENCAO_INTERVALO_MS` e `ATENCAO_PRIMEIRA_MS` — de quanto em quanto a ponte
  traz do Vantoro a lista de quem pede atenção (padrão 15 min, na janela) e
  quando é a primeira (20 s depois de subir). **Opcionais**, para a bancada. Ver
  "Quem pede atenção não é finalizado (script 066, 25/11)".
- `ATENCAO_AVISOS` — `desligado` faz o Quazar não avisar a equipe (nota e
  tarefa) de quem pede atenção e espera resposta. **Opcional: sem ela, avisa.**
  `ATENCAO_AVISOS_INTERVALO_MS` (padrão 10 min) e `ATENCAO_AVISOS_PRIMEIRA_MS`
  (3 min) são para a bancada. Ver "Só quem espera resposta fica, e a equipe é
  avisada (script 068, 25/11)".
- `QUAZAR_RESPONDE` — `desligado` faz o Quazar não responder, de dia, o
  cliente que espera há dias. **Opcional: sem ela, ele responde nos
  departamentos ligados** (e só com `ANTHROPIC_API_KEY`).
  `QUAZAR_RESPONDE_INTERVALO_MS` (padrão 30 s) e `QUAZAR_RESPONDE_PRIMEIRA_MS`
  (2 min) são para a bancada. Ver "O Quazar responde quem espera (script 069,
  25/11)".
- `CASO_PRAZO_MS` — quanto o Quazar espera o caso do Vantoro à noite e em quem
  espera (padrão 15 s). **Opcional**, para a bancada. Ver "O caso mais
  completo, e a noite lê o caso (script 073, 26/11)".
- `ETIQUETAS_INTERVALO_MS` e `ETIQUETAS_PRIMEIRA_MS` — de quanto em quanto a
  ponte traz do Vantoro a lista inteira das etiquetas da blindagem e do subsídio
  (padrão 1 h: desde 01/01/2027 ela é só a conferência) e quando é a primeira
  (1 min depois de subir). `ETIQUETAS_JUNTAR_MS` (500) e `ETIQUETAS_TUDO_MS`
  (5 min) são do aviso na hora. **Opcionais**, para a bancada. Ver "As etiquetas
  que vêm do Vantoro (script 075, 27/11)" e "As etiquetas na hora (01/01/2027)".
- `QUAZAR_DOCUMENTOS` — `desligado` tira do Quazar a leitura do documento do
  andamento pelo LegalMail (a ferramenta e as marcas no caso). **Opcional: sem
  ela, ele lê quando precisa**, até um por resposta; o teto do dia mora no
  Vantoro (`QUAZAR_DOCUMENTOS_POR_DIA`, na Fly, padrão 20).
  `QUAZAR_DOCUMENTO_ORIGEM_DE_TESTE` é só da bancada. Ver "O Quazar lê o
  documento do andamento pelo LegalMail (26/11)".
- `QUAZAR_COMPARAR` — `desligado` para a comparação dos modelos. **Opcional:
  sem ela, cada resposta do Quazar a quem espera é pedida também ao modelo de
  comparação**, só para guardar (nada vai ao cliente).
  `QUAZAR_MODELO_COMPARACAO` (padrão o Haiku 5.5) é o modelo comparado. Ver "A
  comparação dos modelos (script 089, 09/12)".
- `QUAZAR_SUBSIDIO` — `desligado` para o follow-up do subsídio. **Opcional: sem
  ela, o Quazar pede ao cliente o que a tarefa de subsídio pede, nos
  departamentos em que ele responde** (e só com `ANTHROPIC_API_KEY` e o
  Vantoro). `QUAZAR_SUBSIDIO_HORAS` (12), `QUAZAR_SUBSIDIO_MAXIMO` (3),
  `QUAZAR_SUBSIDIO_POR_HORA` (6) e `QUAZAR_SUBSIDIO_POR_DIA` (40) mudam a régua;
  `QUAZAR_SUBSIDIO_ESPACO_MS` fixa o espaço entre duas mensagens do mesmo
  telefone (sem ela, de 3 a 8 minutos, sorteado); `QUAZAR_SUBSIDIO_INTERVALO_MS`
  e `QUAZAR_SUBSIDIO_PRIMEIRA_MS` são para a bancada. Ver "O follow-up do Quazar
  para o subsídio (script 091, 10/12)".
- `QUAZAR_NUMERO_NOVO` — `desligado` faz o Quazar não acrescentar à ficha o
  número de quem disse que é o novo. **Opcional: sem ela, acrescenta.**
  `NUMERO_NOVO_INTERVALO_MS` (padrão 1 min), `NUMERO_NOVO_PRIMEIRA_MS` (90 s) e
  `NUMERO_NOVO_RECENTE_MIN` (30) são para a bancada. Ver "O cliente que diz
  "este é o meu número novo" (23/12)".
- `LIDA_NO_WHATSAPP` — `desligado` faz "Marcar como lida" valer só no Zorvin.
  **Opcional: sem ela, ligado** (desde 31/12): a marca vai também ao WhatsApp (o
  contato vê os tiques azuis, se a confirmação de leitura do aparelho estiver
  ligada), e a resposta com anexo marca também, como a de texto. Ver "Marcar como
  lida também no WhatsApp (30/12)".
- `STATUS` — `desligado` tira o status do WhatsApp (ver e postar); o ícone some
  do painel. **Opcional: sem ela, ligado.** Ver "O status do WhatsApp (30/12)".
- `STATUS_POSTAR` — `equipe` deixa postar e apagar status quem alcança o
  telefone. **Opcional: sem ela, só quem administra.** `STATUS_LEMBRA_MS`
  (padrão 90 s) é para a bancada.
- `LEGALMAIL_TOKEN` — a senha da porta `/legalmail/documentos`, que deixa o
  LegalMail ler os documentos que o cliente mandou. **Opcional: sem ela, a
  porta recusa tudo (503).** Quem a cria é o Rodrigo, longa e aleatória, e
  passa direto ao LegalMail; nunca vai para o chat. `LEGALMAIL_DIAS` (padrão
  180) é a janela. Ver "O LegalMail lê os documentos do cliente (script 092,
  10/12)".

## Marcar como lida também no WhatsApp (30/12)

Pedido do Rodrigo: *"Quando eu marcar uma mensagem como lida no Zorvin, dá para
fazer ela ser lida também no WhatsApp?"* E, do celular para cá: *"Apenas quando
eu responder, não vale para conversa aberta"*, que é o que o webhook já fazia
("RESPONDEU PELO CELULAR? ENTÃO JÁ LEU").

- `POST /conversa/lida { conversa_id }`, chamada pelo painel **depois** de o
  banco aceitar a marca. Vai a `POST /chat/read { number, read: true }` da
  Uazapi (docs.uazapi.com, 3.1.8). `number` é o endereço inteiro:
  `…@s.whatsapp.net`, ou `…@g.us` no grupo.
- **Ligado em todos desde 31/12**: ele testou no celular ("Funcionou tudo") e
  disse *"Pode ligar em todos, e deixar como padrão para novos clientes
  também"*. `LIDA_NO_WHATSAPP=desligado` tira. O `/vantoro/status` diz
  `lida_no_whatsapp: true`, e só aí o painel chama.
- **A mensagem que chegou depois do clique não é dada como lida**: a ponte relê
  `nao_lidas` antes de avisar.
- **O 404 tenta a outra forma do nono dígito**; qualquer outra recusa para. A
  falha não mexe na marca do Zorvin.
- **O Quazar não marca**: o texto e o anexo dele saem sem `readchat`.
- **"Marcar como não lida" vai também** (`lida: false` → `read: false`). O
  contato não vê, e o tique azul já visto não volta.
- **E do celular para cá, só o "não lida"** (`marcadaNoCelular`): precisa do
  evento **Conversas** (`chats`) ligado no webhook da instância. Medido em
  30/12: marcar no aparelho manda `wa_unreadCount: 1` em segundos. A régua é
  estreita de propósito (exatamente um, sem mensagem recente, sem marca nossa
  há 15 s, e não mais de cinco conversas do telefone em 10 s: o aparelho que se
  reconecta manda várias juntas), e o zero não faz nada: abrir no celular também zera. Esse evento
  não vai para `eventos_recebidos`.

## A assinatura nos grupos e no Acordos, e o "@" nos grupos (script 093, 10/12)

Pedido do Rodrigo: *"Para os grupos, somente para os grupos, em todos os
telefones e também em todas as conversas do departamento Acordos, preciso que
toda a mensagem enviada apareça com a assinatura de quem é o usuário que está
conversando"* ("Rodrigo Sousa:" na primeira linha), e, só nos grupos, marcar
alguém com "@", como no WhatsApp.

| peça | o quê |
|---|---|
| `departamentos.assinar_mensagens` (093) | o departamento cujas conversas assinavam. **Desde o 100 ninguém mais a lê** (só a ponte num banco sem o 100): quem manda é `departamentos.assinatura` |
| `fila_envio.mencoes` (093) | quem a mensagem marca: `[{numero, nome}]`, escrito pelo painel |
| `zorvin_participantes_do_grupo` (093) | quem está em cada grupo (o contato do grupo, o número, o lid e o nome), anotado pela ponte a cada mensagem de grupo e semeado da caixa de entrada. Quem entrou lê os dos grupos que vê; só a ponte grava |

**A assinatura** (`deveAssinar`, `textoQueSai`, no `index.js`):
- **em negrito** (`*Nome:*`, o negrito do WhatsApp), a pedido do Rodrigo
  depois do primeiro teste (10/12);
- só a mensagem de gente pelo painel (`enviado_por_id` e `enviado_por`); o
  Quazar, o aviso de audiência, a captação e a mandada pelo celular não;
- no texto, na legenda do anexo e na correção (a edição troca o texto inteiro);
  o anexo sem legenda ganha o nome sozinho; o áudio e a figurinha, nada;
- **onde assina se escolhe no painel** desde 30/12 (script 100): ver "A
  assinatura se escolhe", logo abaixo;
- **só o que vai ao WhatsApp muda**: o histórico guarda o texto como foi
  escrito (a bolha já diz quem mandou), e o eco do envio é conferido contra as
  formas possíveis (`textosPossiveisDoItem`).

**A menção:** o painel escreve "@Nome" no texto e manda `mencoes`; a ponte
troca cada "@Nome" (o mais longo primeiro) por "@<número>" e manda os números
no campo `mentions` da Uazapi, separados por vírgula. **O formato do campo não
foi conferido na documentação** (docs.uazapi.com não abre desta sessão): é o
que se sabe dela, e precisa de um teste num grupo de verdade. **A menção que
chega** vem pela identidade nova (`mentionedJID` com `@lid`, medido: as 41 dos
últimos 30 dias), e o "@<lid>" do texto vira "@Nome" quando o nome é conhecido
(`nomesNasMencoes`). Sem a tabela, a lista para até reiniciar, com uma linha
no log.

**A menção na legenda de um anexo (11/12)**: o painel passou a mandar
`mencoes` também na foto, no vídeo e no documento, e o `/send/media` leva
`mentions` como o texto (a legenda já saía com "@<número>").

Prova: seção 175 (o grupo assinado com a menção em número e `mentions`, a foto com a menção na legenda, o
Comercial sem assinar, o Acordos assinando, o Quazar e a mensagem sem autor
sem assinar, o anexo sem legenda, o texto guardado como foi escrito, o
participante anotado, o "@lid" virando o nome, e sem o 100).

### A assinatura se escolhe (script 100, 30/12)

Pedido do Rodrigo, ao ver a assinatura num grupo da Ropelimi: *"Por padrão não
pode aparecer a assinatura, pois isso é personalizado para o cliente Canaverde e
Aguiar"*, com uma opção nas configurações: desligada, só em grupos, só nas
conversas, ou os dois. O grupo assinava **sempre**, em qualquer cliente.

| onde | o quê |
|---|---|
| `zorvin_palavras.assinatura` | a do Zorvin inteiro: `nenhuma` (o padrão), `grupos`, `conversas` ou `todas`. Vale também para o telefone sem departamento |
| `departamentos.assinatura` | a do departamento, quando é diferente. Nula = igual ao Zorvin inteiro |

- **O escritório ficou como estava**: geral `grupos`, Acordos `todas`. O script
  herda isso de `assinar_mensagens` só na vez que cria as colunas; nos outros
  clientes, e em todo cliente novo, nasce desligada.
- A ponte relê a escolha a cada **10 segundos** (`ASSINATURA_RELER_MS`), e a tela
  diz isso. Vale a escolha **da hora de sair**: a agendada, a que espera na fila
  e a correção seguem o que estiver marcado naquele momento. Corrigir, com a
  assinatura já desligada, uma mensagem que saiu assinada a deixa sem.
- O eco é conferido com e sem a assinatura, qualquer que seja a escolha.
- Sem o 100, a régua do 093. Banco fora na primeira leitura: a mensagem da
  equipe espera na fila (`tentarDeNovoMaisTarde`), em vez de sair do jeito errado.
- A tela: "Assinatura nas mensagens", em Departamentos e acessos
  (`AssinaturaDasMensagens.jsx`, no painel).

Prova: seção 184.

## Finalizar sem assunto, onde se escolhe (script 101, 31/12)

Pedido do Rodrigo: *"Apenas para o cliente Ropelimi, ao finalizar uma conversa,
não precisa ter o assunto tratado, não precisa de um motivo, apenas finalizar e
reabrir."*

| peça | o quê |
|---|---|
| `zorvin_palavras.finalizar_pede_assunto` | nasce **verdadeira** em todo cliente. Falsa, o painel finaliza e reabre no clique, sem janela. Só a Ropelimi a tem desligada |
| `zorvin_tratamentos.assunto_id` | aceita nulo: a finalização sem assunto |
| `zorvin_tratamento_sem_assunto` (gatilho) | onde a chave está ligada, o registro sem assunto continua recusado (23502) |

- **O registro continua existindo**: é ele que finaliza (028) e é dele que saem
  os relatórios. A finalização sem assunto conta em tudo e fica fora do "por
  assunto" — nenhum assunto é inventado para preencher a coluna.
- Desligar é pelo conector: `update zorvin_palavras set finalizar_pede_assunto =
  false where true;`. Rodar o script de novo não religa.

Prova: seção 186 (o banco inteiro de um cliente, num Postgres de verdade).

## A fila restrita: o núcleo da UNG (script 094, 10/12)

Pedido do Caio (UNG), repassado pelo Rodrigo com um áudio: os clientes
qualificados vão para uma área do **núcleo**, cujas pessoas só finalizam a
matrícula (pedem documentos, mandam o boleto) e **veem só as conversas que a
equipe passou para elas**, com o histórico inteiro. Decidido com o Rodrigo: uma
**fila** (o botão "Passar para o núcleo", e qualquer pessoa do núcleo assume);
a equipe da captação **continua vendo tudo**; e o **Quazar para** de responder
sozinho nas conversas passadas.

**Genérico e desligado por padrão**: o recurso só existe com o nome da fila no
banco (`zorvin_palavras.nome_da_fila_restrita`). O escritório não tem nome, e
nada muda para ele.

`sql/automaticos/094-a-fila-restrita.sql`:

| peça | o quê |
|---|---|
| `zorvin_palavras.nome_da_fila_restrita` | o nome ("núcleo"); nulo = o recurso não existe |
| `conversas.encaminhada_em`, `encaminhada_por` | a conversa está na fila, desde quando e por quem |
| `usuarios.so_encaminhadas` | a pessoa só vê a fila (padrão falso) |
| `zorvin_so_encaminhadas()` | lê a marca de quem entrou (`security definer`, só de quem entrou) |
| regras RESTRITIVAS | em `conversas` (ler e mudar: quem só vê a fila não vê, nem tira da fila, o que está fora dela), e em `notas`, `conversa_tags`, `zorvin_tratamentos`, `alteracoes` e `contatos`, que têm leitura aberta. `mensagens`, `fila_envio`, atendimentos e tarefas já leem pela regra de `conversas` |

- **A conferência faz de alguém da equipe uma pessoa do núcleo, numa transação
  desfeita no fim**, e conta, no papel de quem entrou, as conversas fora da fila
  que ela veria: tem de dar zero.
- **A ponte**: as três rodadas do Quazar que falam com o cliente (a noite, o
  dia e quem espera) tiram da vez as conversas passadas (`semAsDaFilaRestrita`).
  Sem a coluna, a lista passa como veio; a leitura que falha pula a volta.
- **A aba Atendentes (sem Vantoro)** ganhou a chave "Só vê as conversas do
  núcleo" (`so_encaminhadas` em `/permissoes/atendente`), e a lista diz a marca
  de cada um (`lerAEquipeDaqui`, que lê de novo sem a coluna num banco sem o 094).

**Ligar numa instalação** (pelo conector): `update zorvin_palavras set
nome_da_fila_restrita = 'núcleo' where true;`, e a chave de cada pessoa do
núcleo pela tela.

**Quem é do núcleo não usa o Quazar (11/12)**, pedido do Rodrigo: o painel
esconde os botões, e a ponte recusa (403) as seis rotas do assistente
(`/copiloto/sugerir`, `ajustar`, `melhorar`, `resumir`, `ouvir` e
`voz/falar`) a quem tem `usuarios.so_encaminhadas` (`soVeAFila`), sem ir à IA.
A leitura que falha deixa passar: não saber não tira o Quazar da equipe.
Prova: seção 178.

Prova: seção 176, num Postgres de verdade (o banco limpo; a conferência; sem a
marca vê tudo; com a marca só a conversa da fila, a nota, a etiqueta e o
contato dela, sem poder tirá-la da fila nem mexer nas outras; a equipe vê tudo;
rodar de novo).

## O status do WhatsApp (30/12)

Pedido do Rodrigo: *"ver os status dos contatos, e poder postar status também,
igual funciona no WhatsApp Web"*, para os três clientes.

**Nada passa pelo banco nem pelo depósito, e é a decisão principal.** Um status
dura 24 horas; copiar foto e vídeo de todos os contatos estouraria o espaço do
plano grátis e a cota de tráfego que o escritório divide com o Vantoro. A
Uazapi já guarda os status por 24 horas, e o navegador baixa o arquivo direto
do servidor dela, **só quando alguém abre aquele status**. Não há tabela nem
script. O que se posta sobe na própria chamada (até 10 MB) e segue à Uazapi.

| rota | faz | quem |
|---|---|---|
| `GET /status/estado` | a ponte tem status? quem posta? | sem login |
| `GET /status/:linha` | a lista, por contato (lembrada 90 s por telefone) | quem alcança o telefone |
| `POST /status/:linha/arquivo` | o endereço da foto, do vídeo ou do áudio | idem |
| `POST /status/:linha` | posta texto, foto ou vídeo | quem administra |
| `POST /status/:linha/apagar` | apaga um nosso | quem administra |

- **Quem só vê a fila restrita (094) não vê status**: seria a lista de contatos
  que o banco esconde dela.
- **O arquivo e o apagar só aceitam um id da lista de status**: as rotas da
  Uazapi por baixo servem para qualquer mensagem do telefone.
- **A postagem sem resposta não é tentada de novo.** O status pode ter saído, e
  repetir seria mandá-lo duas vezes a todos. A tela manda conferir.
- **Quem recebe é dito sempre** (`para: "todos"` ou os números). `todos` segue a
  privacidade de status do celular, que a API não muda. A documentação avisa que
  o WhatsApp pode barrar o envio a milhares de contatos.
- **O visto vale nos dois lados** (script 103): ver logo abaixo.
  Desligado, o dono do status não é avisado de que ele foi visto.
- **O webhook recusa guardar status** (`ehEventoDeStatus`): se um dia alguém
  assinar `status_posts`, o aviso não enche a caixa de entrada nem vira conversa.

- **O apagado continua vindo na lista da Uazapi**, só com `status: "Deleted"`
  (31/12: sumiu do celular e ficou no Zorvin). `lerStatus` o tira, e a ponte
  lembra o que foi apagado por ela, para a pergunta feita logo em seguida.

**Visto na Ropelimi em 31/12:** a lista vem sem o webhook assinar
`status_posts`, postar um texto para um escolhido chega, e apagar tira do
celular de quem recebeu. **Ainda não visto em número de verdade:** o formato da
cor (`backgroundArgb`), postar foto e vídeo, e se a resposta citando o status
(`replyid`) sai com a citação. Prova: seção 185.

### O status visto, nos dois sentidos (01/01, script 103)

Pedido do Rodrigo: *"quando eu ver uma atualização de status no Zorvin, precisa
marcar como vista no WhatsApp, e vice e versa."*

- **Ligado nos três e nos clientes novos** (*"Publicar, visto nos três"*): o
  contato vê que o número viu o status dele. Desliga-se por empresa: `update
  zorvin_palavras set status_visto_no_whatsapp = false where true;`. A ponte
  relê em um minuto.
- **O visto é do número, e não da pessoa**, como no WhatsApp: o que um atendente
  viu está visto para os colegas. Fica em `zorvin_status_vistos` (telefone, id e
  hora; nada do contato), porque a memória da ponte some a cada publicação.
- **Do Zorvin para o WhatsApp**: `POST /status/:linha/visto { ids }` responde na
  hora, e a ponte chama `POST /message/markread { id: [...] }` até três vezes.
  Recusado até o fim, volta a "não visto". Só aceita status de contato da lista.
- **Do WhatsApp para o Zorvin**, dois caminhos: o `messages_update` de leitura
  nossa em `status@broadcast` (que não entra na caixa de entrada) e o
  `status: "Read"` da lista. **A documentação da Uazapi (3.1.8) não diz se algum
  dos dois vale para status.** `GET /status/estado` conta, só em números, por
  onde chegou (`visto.pelo_aviso`, `visto.situacoes`).

Prova: seção 188.

## Conectar o telefone pelo Zorvin — o QR Code da Uazapi (11/12)

Pedido do Rodrigo: *"Para a leitura do QRCode, da Uazapi, dá para colocar essa
opção dentro do Zorvin, para não precisarmos sair do Zorvin para fazer a
conexão."* A tela é do painel (Departamentos e acessos → **Conexão do
WhatsApp**, e o "Reconectar" da faixa vermelha da linha caída); quem fala com a
Uazapi é a ponte, com a chave de cada telefone (`advogados.token`), que **nunca
sai daqui**.

| rota | quem | o quê |
|---|---|---|
| `GET /linha/:id/conexao` | quem administra (`soAdmin`) | pergunta `GET /instance/status` e devolve `{ estado, conectado_como }` |
| `POST /linha/:id/conectar` | quem administra | `POST /instance/connect`: sem corpo, devolve o QR; com `{ telefone }` (10 a 13 dígitos), o código de pareamento |

- **O estado é um de cinco** (`lerConexaoDaUazapi`): `conectado`, `conectando`,
  `desconectado`, `hibernando` e `desconhecido`;
- **o QR volta como imagem** (`qrcode`, com o `data:image/png;base64,` posto
  quando a Uazapi manda o base64 cru) **ou como texto** (`qr_texto`, o "2@…" do
  WhatsApp, que o painel desenha); o código, em `paircode`;
- **a linha já conectada não pede código**: a resposta diz `conectado`, sem
  chamar o connect (um connect numa linha de pé pode derrubar a sessão);
- **sem QR nem código na resposta, a ponte pergunta o estado** uma vez, e devolve
  o que vier dali;
- **a chave recusada pela Uazapi (401/403)** vira 502 com a frase de conferir a
  chave do telefone; o telefone que não existe, 404; o sem chave, 409;
- **no log, só o nome da linha e o estado**: nem a chave, nem o QR, nem o código.

**O formato da Uazapi não foi conferido na documentação** (docs.uazapi.com não
abre desta sessão): a leitura é defensiva (`instance.qrcode`, `qrcode`,
`instance.paircode`, `status.connected`…), e o primeiro teste de verdade é numa
linha caída (Comercial, Subsídio Emenda). Se a Uazapi responder em outro
formato, a tela diz "A Uazapi não mandou o QR Code nem o código", e a ponte é
que se ajusta.

Prova: seção 177 (as duas rotas com uma Uazapi de mentira: o QR em base64 cru e
com o prefixo, o texto, o código com o telefone, o telefone inválido, a linha já
conectada sem connect, a chave recusada, quem não administra e a chave fora da
resposta e do log). A sabotagem que tira a guarda da linha conectada e a que
tira a conferência de quem administra são pegas.

## O LegalMail lê os documentos do cliente (script 092, 10/12)

Pedido do Rodrigo: o Vitor, da LegalMail, precisa ler os documentos que o
cliente mandou pelo WhatsApp, para usá-los no cumprimento das emendas.
Decidido com ele: busca **por CPF ou por número do processo**, e só **as
fotos e os PDFs que o CLIENTE mandou nos últimos 180 dias**: nenhum texto de
mensagem, nenhum áudio, nada que a equipe mandou.

`GET /legalmail/documentos?cpf=…` ou `?processo=…`, com
`Authorization: Bearer <LEGALMAIL_TOKEN>`:

| resposta | quando |
|---|---|
| 200 `{ok, cliente:{id,nome}, desde, documentos:[{id, data, tipo:'foto'\|'documento', mime, nome, url}], completo}` | achou o cliente (a lista pode vir vazia) |
| 400 | CPF que não tem 11 dígitos (ou 14, CNPJ), ou processo com menos de 10 |
| 401 / 503 | a senha falta ou está errada / a ponte não tem `LEGALMAIL_TOKEN` |
| 404 / 409 | ninguém no cadastro / o processo tem mais de um cliente (procure pelo CPF) |
| 429 | mais de 60 pedidos num minuto |
| 502 | o Vantoro não respondeu |

- **O cliente é achado no Vantoro** (`cpf-existe`, ou a busca pelo processo),
  e os contatos dele no Zorvin são os ligados à ficha (`vantoro_cliente_id`)
  e os de qualquer telefone da ficha (com e sem o 55 e o nono dígito). Grupo
  nunca;
- **só `origem = 'contato'`, `tipo` imagem ou documento**, com arquivo de
  verdade (a miniatura `data:` e a apagada ficam de fora), até 300, os mais
  recentes primeiro (`completo` falso quando cortou);
- **o endereço é o do depósito público** (`anexos`), o mesmo que o painel usa;
- **a senha é comparada em tempo constante**;
- **cada pergunta fica anotada** em `zorvin_legalmail_acessos` (092: quando, o
  tipo da busca, o cliente, quantos documentos, o resultado), **sem o CPF nem o
  processo**. Só a ponte alcança a tabela. Sem ela, um aviso no log, e a porta
  responde assim mesmo. O log diz só quantos e o tipo da busca.

**E pelo dia (14/12).** Pedido do Victor (LegalMail): a LEA lê todo dia os
documentos que chegaram no dia anterior e os salva no Advbox. Aprovado pelo
Rodrigo, **só com os clientes que têm ficha no Vantoro**:
`GET /legalmail/documentos?data=AAAA-MM-DD` (o dia de Brasília, -03:00), com a
mesma senha. Devolve `{ok, data, desde, ate, completo, documentos:[{id, data,
tipo, mime, nome, url, cliente:{id, nome}}]}`.

- **o cliente é o da ficha ligada ao contato** (`vantoro_cliente_id`, e o nome
  é `vantoro_nome`); o contato sem ficha e o grupo ficam de fora. Nenhuma ida ao
  Vantoro;
- **as mesmas regras**: só o que o cliente mandou, foto ou documento com arquivo,
  sem texto nem áudio; até 1000 por dia (`completo` falso quando cortou);
- **a data errada, a do futuro e a de fora dos 180 dias**: 400;
- **a pergunta fica anotada** com `busca = 'data'` (script 095, que abre a regra
  do tipo da busca). Num banco sem o 095, só a anotação falha (um aviso no log),
  e a resposta sai assim mesmo;
- **medido em 14/12, só contando:** num dia útil chegam de 45 a 85 documentos de
  clientes, uns 90% de contatos com ficha.

Prova: seção 174 (a senha, o CPF com os dois contatos, o dia (174i a 174k: só os com ficha, sem o grupo, o dia de Brasília nas duas pontas, as datas recusadas, a anotação), o processo, os dois
clientes, o não achado, o CPF incompleto, a anotação sem o CPF e sem a senha
na ponte). A sabotagem que tira o filtro do cliente e o do grupo é pega por 3.

## Quanto o Vantoro demora — `/vantoro/tempos?token=…`

Relato de 14/09: "está demorando para aparecer o resultado do Vantoro". Demora
quanto? Não estava escrito em lugar nenhum, e havia três explicações plausíveis à
mão — o Vantoro hibernando, a consulta do cadastro, a própria ponte.

A ponte cronometra cada ida ao Vantoro e guarda **duas** medidas por rota:

- `ponte GET /vantoro/buscar` — o pedido inteiro, que é o que o navegador espera;
- `vantoro GET /clientes/buscar` — só a ida ao Vantoro, por dentro dele.

Se as duas são parecidas, o tempo é do Vantoro. Se a de cima é muito maior, é a
ponte. A janela abre no navegador, com o mesmo `IMPORT_TOKEN` das outras portas de
manutenção, e responde em texto (`&formato=json` para JSON).

Duas coisas que valem lembrar antes de mexer nisso:

- **o que foi perguntado não é guardado.** A busca vai na consulta do endereço
  (`?q=NOME`, `?cpf=…`), e a chave guarda só o caminho, com os números virando
  `:id`. Uma janela de diagnóstico que vaza cadastro é pior do que não existir;
- **a conta vive na memória e zera a cada reinício da Render.** Publicar reinicia.
  Números pequenos podem só querer dizer que a ponte subiu faz pouco — e a própria
  janela diz isso.
- **a prova da chamada que não volta (49e) segura a porta.** Ela abria um
  servidor e o fechava logo ("agora ninguém atende ali"), e em 08/10, na
  integração contínua, outro servidor da bancada pegou a porta solta: a ponte
  chamou a si mesma no lugar do Vantoro e a prova leu o 404 dela, com a conta
  dizendo zero falhas. Reproduzido fazendo a porta "morta" responder 404 — as
  mesmas duas reprovações, com os mesmos números. Hoje o servidor fica de pé
  até o fim da cena, derrubando cada conexão. **Porta "livre" que a prova solta
  não é de ninguém — é de quem pegar primeiro.**

## O Vantoro pediu uma pausa (429, 05/11)

Relato do Rodrigo, com a foto da ficha: *"Quando clico em Ficha no Vantoro,
está apresentando esse erro"* — **"O Vantoro respondeu 429 com uma página
HTML, em vez dos dados."** Voltou sozinho, e voltou a acontecer às 18:10.

**Quem devolve esse 429 não é o Vantoro.** Lido no código dele em 05/11: o único
429 do Django é o do limite de tentativas de senha (`autenticar`, em
`core/api.py`), e ele vem em JSON. Uma PÁGINA com 429 é a hospedagem: a Render
limita os pedidos que chegam a cada serviço, e o limite do plano gratuito, onde
o Vantoro está, é bem mais baixo que o dos pagos. Todo pedido do Zorvin ao
Vantoro sai da ponte, de um endereço só: as fichas de oito pessoas, as buscas e
as rodadas automáticas somam ali. **Não deu para conferir na fonte**: a página
de limites da Render e o painel do Vantoro não abrem desta sessão (o proxy
recusa os dois), e o pedido que levou o 429 não fica guardado em lugar nenhum.

| o caso | a ponte |
|---|---|
| leitura (GET) com 429 em página | espera o que a hospedagem pediu (`Retry-After`), ou 2 s sem ele, e tenta **uma** vez |
| a hospedagem pede mais de 8 s | não espera: quem está olhando a ficha não espera tanto, e a frase diz o que fazer |
| gravação (POST, PATCH, DELETE) | não repete: o 429 é recusa antes de processar, mas a régua da gravação é a do sono, logo abaixo — quem pediu decide |
| o 429 de novo | a frase: *"O Vantoro está recebendo pedidos demais agora, e a hospedagem dele pediu uma pausa (429). Espere um minuto e tente de novo…"* |
| o 429 em JSON (o da senha) | passa como veio: não espera, não tenta, não pausa nada |

**As rodadas automáticas ficam paradas** depois de um 429 (`vantoroEmPausa`):
a da equipe e das permissões, a dos avisos de audiência, a das respostas a
eles e a batida que mantém o Vantoro acordado. Por um minuto, ou pelo que a
hospedagem pediu, se for mais. O que é de quem está atendendo passa na frente:
a ficha continua sendo perguntada na pausa. **O 429 dos avisos de audiência
também pausa**: é o mesmo serviço.

**O log diz quem recusou**, uma linha por minuto no máximo: o caminho (sem os
valores da consulta: ela leva telefone, CPF e nome), o `retry-after`, o
`server`, o `cf-ray`, o tipo e o título da página. Sem isso, a próxima vez seria
outra investigação às cegas. **A janela `/vantoro/tempos` conta os pedidos de
pausa** e diz até quando as rodadas estão paradas.

**O conserto que não depende disto é pago, e é decisão do Rodrigo:** o
Vantoro num plano pago da Render, que tem o limite mais alto e não dorme. Esta
mudança faz o Zorvin pedir menos e se refazer sozinho do soluço; ela não muda o
limite.

**Fica de fora da prova, e é decisão:** a pausa nas respostas aos avisos e na
batida que acorda o Vantoro. É a mesma pergunta de uma linha das outras duas
rodadas, e a cena de cada uma pediria um aviso plantado e esperado ou uma
janela de dez minutos.

Prova: seção 105, 30 conferências, com o Vantoro de mentira devolvendo a página
da Render (`recusaAsPrimeiras`, `recusaRetryAfter`, `recusaSo`).

**18 sabotagens e 18 pegas**, todas limpas, rodadas em cópias e lidas uma a
uma:

- a ponte de antes inteira (19 reprovações — é o relato reproduzido);
- **a espera:** sem esperar e tentar de novo; sem o `Retry-After`; tentando
  uma segunda vez (o laço); sem o teto de 8 s; repetindo também a gravação;
- **a frase:** sem a frase do 429 (volta "uma página HTML, em vez dos
  dados"); o 429 em JSON tratado como pausa da hospedagem;
- **a pausa:** sem pausar as rodadas; a pausa sem o que a hospedagem pediu;
  sem a guarda na rodada da equipe; sem a guarda nos avisos; os avisos sem
  anotar o 429;
- **o log e a janela:** o log com a consulta inteira (o telefone procurado
  ia junto); sem o freio de um minuto; sem a pista de quem recusou; a janela
  dos tempos sem as recusas, em texto e em JSON.

**A primeira escrita da cena 105h contava a rodada que já estava no meio**
quando o 429 chegou, e reprovou uma vez em três. A pausa vale para a rodada
seguinte, e não para a que já começou: hoje a cena conta depois de a rodada em
voo terminar, e passou três vezes seguidas antes das sabotagens.

## A entrada (login) — e por que ela tem dois caminhos

Em **19/08/2026** o serviço de autenticação do Supabase (`/auth/v1/*`) ficou fora do
ar por horas, enquanto o banco do mesmo projeto respondia em 168ms. O escritório
inteiro ficou sem entrar numa manhã de expediente.

A entrada é: o Vantoro confere a senha → a ponte acha/cria a conta → a ponte abre a
sessão. Só o último passo dependia do Auth, e bastava ele para ninguém entrar.

Hoje há dois caminhos, e a resposta traz os dois quando ambos estão disponíveis:

1. **`token_hash`** — o bilhete de uso único do Auth (`generateLink`); o painel troca
   por uma sessão com `verifyOtp`. É o preferido: a sessão que sai dele se renova
   sozinha e a pessoa fica entrada o quanto quiser.
2. **`sessao`** — a ponte assina o bilhete com `SUPABASE_JWT_SECRET`. Vale **12 horas**
   e **não se renova** (não há credencial de renovação, de propósito). O painel guarda
   direto no armazenamento do `supabase-js` e recarrega — `setSession` não serve, ela
   também chama o Auth por baixo.

`exigirLogin` também confere o bilhete **localmente** com o mesmo segredo, em vez de
chamar `auth.getUser` a cada pedido. Vale para os bilhetes que a ponte assina e para
os que o Auth emite, porque o segredo é o mesmo.

**Sem a variável, tudo isso fica desligado** e a entrada é exatamente a de antes.

Fica de fora: quem **nunca entrou** precisa que a conta nasça no Auth (`createUser`),
e isso não tem como ser contornado. Numa queda, só a primeira entrada da vida de
alguém falha.

Rotas:
- `GET /` → health check ("Zorvin bridge online"), que o cronjob chamava até 05/08
- `POST /webhook` → recebe mensagens da Uazapi

Envio: `setInterval` a cada 3s lê `fila_envio` (status `pendente`), envia e marca como `enviada`/`erro`.

## O controle de atendimento do Vantoro — `POST /vantoro/atendimento` (21/10)

A tela **Controle de atendimento** do Vantoro mostra as conversas abertas pela
ordem de quem espera há mais tempo, com quando foi e quem mandou a última
mensagem. O Vantoro **não lê o banco do Zorvin**: ele pede o resumo a esta
porta, e a ponte responde com a função `zorvin_controle_atendimento` (script
`sql/automaticos/030`).

- **Assinada** como `nota-mudou` e `cliente-mudou`: HMAC-SHA256 do corpo com
  `VANTORO_WEBHOOK_SECRET` no cabeçalho `X-Vantoro-Assinatura`. Sem o segredo,
  recusa tudo.
- **O pedido vence em 5 minutos** (`pedido_em` no corpo assinado). As outras
  duas portas escrevem; esta LÊ a lista de conversas, e um pedido assinado
  guardado não pode abri-la para sempre. Relógio da Render e do Vantoro
  desencontrados em mais de 5 minutos fazem a porta recusar — o log diz.
- **Devolve todos os telefones.** Quem vê o quê é decidido no Vantoro, com a
  mesma permissão que ele manda para cá em `/usuarios`. Por isso a função do
  banco só é executável pela `service_role` — liberada para quem entrou no
  painel, ela seria um atalho por cima das permissões.
- A espera é `conversas.esperando_desde` (a mesma do painel, com a carência e o
  "Já tratei"); quem mandou por último vem da última linha de `mensagens`.
- Provas: seções 69 (a porta) e 70 (a função, num Postgres de verdade).
- **Desde o 031 (22/10)** o resumo traz também o **departamento** de cada
  conversa (nome, `slug`, `ordem`) e as **finalizadas** dos últimos `p_dias`,
  com quando e por quem foram finalizadas (o protocolo de agora) — a tela do
  Vantoro passou a ter as abas Novos / Em atendimento / Finalizados e a
  fileira de departamentos, como o painel. As finalizadas têm o seu próprio
  limite (`p_finalizados`, padrão 500), para nunca empurrarem uma aberta para
  fora. A porta não mudou: o argumento novo tem padrão. Prova: seção 71.
- **Desde o 033 (23/10)** cada conversa traz também as **etiquetas** dela
  (`etiquetas`: `[{id, nome, cor}]`, de `conversa_tags` + `tags`, em ordem
  alfabética) — a tela do Vantoro mostra as etiquetas em cada linha e filtra
  por elas. Sem etiqueta, a lista vem **vazia (`[]`), e não nula**: o Vantoro
  sabe que a ponte ainda não manda as etiquetas pela AUSÊNCIA da chave, e
  avisa na tela. A porta não mudou: ela já repassa cada conversa como vem.
  Prova: seção 74.

## O nome do cliente em maiúsculas (script 076, 27/11)

Pedido do Rodrigo: *"Nome do cliente sempre deve ser com todas as letras
maiúsculas, isso deve ser padrão dentro do Zorvin e Vantoro. Mesmo se algum
usuário salvar com letras minúsculas, os sistemas devem alterar para
maiúsculas."* No Vantoro, `Cliente.save()` grava em maiúsculas (migração 0156).

`sql/automaticos/076-o-nome-do-cliente-em-maiusculas.sql`:

- **um gatilho em `contatos`** (`zorvin_nome_em_maiusculas`, antes de gravar)
  passa `nome_zorvin` (o lápis de renomear) e `vantoro_nome` (o do cadastro)
  para maiúsculas, sem os espaços das pontas; vazio vira nulo. Vale para quem
  grava: o painel, a ponte, o conector;
- **converte os de antes** (medido em 27/11: 13 nomes da equipe e 11 do
  cadastro, de 1.659 contatos), só os que não estão em maiúsculas;
- **o nome do WhatsApp (`contatos.nome`) não muda**, e é decisão: é o que o
  cliente pôs no perfil, e a ponte o regrava a cada mensagem;
- as colunas são lidas por `to_jsonb` (nasceram à mão), e o gatilho que
  tropeçar deixa o contato ser gravado assim mesmo;
- **a ponte compara o nome do Vantoro sem olhar maiúscula** (a ligação do
  contato ao cadastro), senão regravaria a cada leitura.

Prova: seção 157, num Postgres de verdade (9 conferências). A sabotagem que
tira o `upper` do nome da equipe reprova 5.

### As mensagens da equipe, dia a dia — `POST /vantoro/mensagens-da-equipe` (script 074, 26/11)

As tarefas de **subsídio** do Vantoro contam as **tentativas de contato** com
o cliente: conta a mensagem que uma **pessoa** da equipe mandou no Zorvin
(painel ou celular), sobre qualquer assunto, **uma por dia**. O resumo acima
só traz a ÚLTIMA mensagem, e com ela a tentativa de terça some quando alguém
escreve na quarta. Esta porta entrega os **dias**: para cada conversa e cada
dia de Brasília desde `desde`, a **primeira** mensagem de gente da equipe
(`zorvin_mensagens_da_equipe(p_desde, p_limite)`, do 074).

- **A mesma tranca** da porta do resumo: assinatura do corpo, pedido que vence
  em 5 minutos, função só da `service_role` (e não `security definer`).
- **Pedido:** `{pedido_em, desde: "AAAA-MM-DD", limite}`. `desde` é
  obrigatório (escrito errado: 400); mais de 400 dias atrás vira 400 dias, e a
  resposta diz a data que valeu. `limite` vai de 1 a 20000 (padrão 20000).
- **Resposta:** `{ok, gerado_em, desde, completo, mensagens: [{conversa_id,
  linha_numero, contato_numero, vantoro_cliente_id, dia, primeira_em, quem,
  pelo_celular}]}`, do mais antigo para o mais novo. `quem` e `pelo_celular`
  são a mesma conta de `ultima_quem` e `ultima_pelo_celular`. O limite corta o
  FIM, e `completo: false` diz que cortou: o Vantoro pede de novo a partir do
  último dia recebido.
- **O que é "gente"** é a régua de `ehDaEquipeDeVerdade` (origem `advogado`,
  sem `automatica`, sem `pelo_quazar`) mais: com autor (`enviado_por_id` ou
  `enviado_por`), não apagada, e fora de `zorvin_respostas_automaticas` pelo
  id do WhatsApp. Ficam de fora o aviso de audiência, o Quazar, a resposta
  fora do horário, o passado trazido por `/importar-historico` (chega sem
  autor) e o grupo; entram a conversa finalizada, a arquivada e a de telefone
  desativado depois. O porquê de cada uma está no cabeçalho do 074. **A
  apagada de fora é decisão minha, a confirmar com o escritório.** A
  automática do próprio WhatsApp Business do celular não tem como ser
  separada: entra como "WhatsApp".
- Sem o 074, 503 com *"(script 074)"*. Provas: seções 151 (a porta) e 152 (a
  função, num Postgres de verdade).

## A entrada de mensagens — a caixa de entrada do webhook

O "OK" que a ponte responde à Uazapi é uma **promessa**: dali em diante ela considera a
mensagem entregue e não manda de novo. Por isso o evento cru é gravado em
`eventos_recebidos` **antes** do "OK". Se o tratamento não terminar (uma publicação, o
banco fora por um minuto), uma rodada a cada 30s encontra o evento pendente e termina o
serviço — a mensagem entra com atraso, em vez de não entrar.

Três regras que sustentam isso, e que não podem ser desfeitas sem quebrar a garantia:

1. **Não guardou, não promete.** Falhando a gravação, o webhook responde `503` — a
   mensagem continua sendo da Uazapi para reentregar.
2. **Falha de banco no meio do tratamento SOBE** (`throw`), em vez de virar `return`.
   Um `return` faz a caixa marcar o evento como resolvido com a mensagem fora do banco —
   a perda, agora com um registro dizendo que deu tudo certo.
3. **Sem a tabela, tudo funciona como antes.** A ponte descobre sozinha, avisa uma vez no
   log e segue. Fazer o webhook depender de uma tabela que talvez não exista trocaria uma
   perda rara por uma parada total.

SQL: `sql/2026-09-a-caixa-de-entrada-do-webhook.sql`. Variável **opcional**
`CAIXA_INTERVALO_MS` (padrão 30s), que existe para a bancada encurtar a rodada.

**A limpeza da caixa nunca rodava, e quando rodou, levou o que faltava resgatar
(26/10).** `limpar_eventos_recebidos` (que guardava sete dias; desde o 035,
trinta) morava depois de um "não há
pendente? então volta", e só rodava na volta em que algum evento tinha ficado
pela metade. Ver "O que não entrava no histórico (26/10)", logo abaixo da
seção das rápidas com anexo.

**Fechar vem DEPOIS de tratar, e a prova espera por isso (13/10).** A ponte
grava a mensagem, ainda pergunta ao banco pela distribuição e pela resposta
fora do horário, e só então marca `processado_em`. A conferência "a linha é
fechada" olhava no instante em que a mensagem aparecia — o meio do caminho —
e, com a máquina ocupada por sabotagens em paralelo, caiu ali. Hoje ela espera
até 5 segundos pelo fechamento: se a ponte nunca fechar, continua reprovando.

### A conversa arquivada continua arquivada (04/11)

Pedido do Rodrigo: *"No Zorvin, as conversas arquivadas devem sempre
permanecer arquivadas."* Até aqui a mensagem do contato **desarquivava** a
conversa (um `update arquivada = false` logo depois de gravar a mensagem), que
é o jeito de fábrica do WhatsApp. O escritório escolheu o outro jeito do
WhatsApp, o **"Manter conversas arquivadas"**: arquivar é decisão de quem
atende, e quem a desfaz é quem atende (o "Desarquivar" do painel).

**Era o único lugar que desarquivava.** Conferido nos dois repositórios e nos
scripts: o painel só arquiva e desarquiva pelo gesto da pessoa, e nenhum
gatilho dos arquivos mexe em `arquivada`.

**A mensagem não se perde:**

- ela entra na conversa como qualquer outra e soma nas não lidas. **Desde
  06/11 ela não abre protocolo nem entra na fila de espera**: a arquivada fica
  finalizada (ver "A conversa arquivada fica finalizada, e fora dos números
  (script 057, 06/11)");
- a linha "Arquivadas" do painel mostra quantas conversas de lá têm mensagem
  por ler;
- o aviso de mensagem nova (som e tarja) segue as regras dele, sem mudança.

**O que muda, e foi dito ao Rodrigo:** a conversa arquivada não aparece em
Novos e Em Atendimento, nem no número dessas abas, nem nos clientes sem
resposta do aviso de espera (041), nem no Controle de atendimento do Vantoro.
Todos esses já deixavam as arquivadas de fora. A diferença é que, antes, a
mensagem do cliente tirava a conversa da pasta e ela voltava a aparecer neles.

Prova: seção 96 — a mensagem entra e a conversa continua arquivada, nas duas
primeiras mensagens; a conversa que não estava arquivada continua fora da
pasta (o contraste, sem o qual uma ponte que não grava nada passaria); a ponte
não escreve `arquivada` em nenhum pedido; e o log não diz que ela saiu. **2
sabotagens e 2 pegas**: a ponte de antes (4 reprovações) e um desarquivar
escondido num `upsert` da conversa (pego só pela conferência dos pedidos — o
valor final continuava certo).

## A fila de envio — quando a ponte insiste sozinha, e quando não

Uma falha, e a mensagem morria ali: virava bolha vermelha e só saía se alguém
estivesse com aquela conversa aberta para tocar em reenviar. Hoje a ponte tenta
de novo sozinha, com espera crescente (30s, 2min, 5min, 15min) e no máximo cinco
vezes.

**A régua não é "deu erro, tenta de novo"** — é *só tenta sozinha quando a falha
prova que nada chegou ao cliente*. Reenviar uma mensagem que talvez tenha saído é
o cliente recebendo duas vezes, e disso não há desfazer. Então:

- **insiste**: 429 (a Uazapi dizendo que não processou) e a conexão que nunca
  abriu (`ECONNREFUSED`, `ENOTFOUND`, `EAI_AGAIN`);
- **não insiste, vira erro na tela**: número que não existe, cliente que
  bloqueou, arquivo grande demais — insistir não mudaria nada;
- **não insiste, de propósito**: linha do escritório caída (pede uma pessoa para
  reconectar o aparelho, e insistir só adiaria o aviso) e **tempo limite,
  `ECONNRESET`, 5xx** — nesses o pedido pode ter chegado inteiro e só a resposta
  ter se perdido. Saber quais são seguros depende de medir o comportamento da
  Uazapi, e é uma pergunta ainda em aberto.

Esgotadas as cinco, a bolha diz que já tentamos várias vezes **e** guarda o
motivo técnico — sem ele, quem investiga perde a única pista do porquê.

O código da falha de rede (`cause.code`) vinha do Node e era descartado; sem ele
não há como separar "não falei com o servidor" de "falei e a resposta se perdeu",
que é exatamente a diferença entre poder insistir e não poder.

**O tempo limite foi medido em 26/10, e ele quase sempre SAIU.** Das seis
mensagens que acabaram em "This operation was aborted" desde setembro, as seis
chegaram ao cliente: o eco do WhatsApp veio de 56 a 104 segundos depois de o
item entrar na fila. Três foram reenviadas pela equipe, e o cliente recebeu duas
vezes. A régua de não insistir no tempo limite estava certa; a frase que
mandava reenviar, não. Ver "O que não entrava no histórico (26/10)".

SQL: `sql/2026-09-a-mensagem-que-nao-saiu-tenta-de-novo.sql` (coluna
`fila_envio.tentar_em`). **Sem ela tudo funciona como antes** — a ponte descobre
sozinha, avisa uma vez no log, e a fila continua enviando.

### A mensagem agendada (script 013, 02/10)

Pedido do Rodrigo: agendar mensagem, texto e anexo, que sai na hora marcada
mesmo que o cliente escreva antes. `sql/automaticos/013-a-mensagem-agendada.sql`
acrescenta `fila_envio.agendada_para` (mais `cancelada_em`/`cancelada_por`) e a
política que deixa quem entrou virar uma agendada pendente em `cancelada` — e
nenhuma outra passagem.

**É um item da fila como qualquer outro.** O painel grava a hora em
`agendada_para` E em `tentar_em`, então a leitura de sempre já o deixa de
fora, e o `fila_parada` de `zorvin_saude()` também. A ponte tem **a sua
guarda por cima**, e não é redundância: `esperaDesligada` liga sozinho e não
desliga até a ponte reiniciar, e sem a guarda própria a mensagem de amanhã
sairia agora. São duas: a leitura filtra `agendada_para` (senão dez agendadas
ocupariam os dez lugares da leitura e a fila do dia pararia) e o laço confere
item a item (`aindaNaoEhAHora`).

**Cancelar e a ponte pegar o item na mesma hora se resolve sozinho**: as duas
gravações exigem `status = 'pendente'`, e só a primeira acha a linha assim.

**Sem a coluna, tudo como antes**: a ponte avisa uma vez no log e lê sem a
regra; o painel não oferece agendar.

Conferido num Postgres 16 de verdade: banco limpo, banco com as tabelas,
reaplicação, e a política no papel `authenticated` (cancela a agendada, não
cancela a comum, não devolve a cancelada à fila). Prova: seção 55.

**E o banco do escritório recusava 'cancelada'.** A conferência do 013
perguntou e respondeu `false`: há em `fila_envio` uma regra (CHECK) com a
lista fechada de status, feita à mão no começo do projeto e que não está em
arquivo nenhum. `sql/automaticos/014-a-fila-aceita-cancelada.sql` refaz cada
regra dessas com a MESMA lista mais 'cancelada' — **só se ela for apenas uma
lista**; com qualquer outra coisa dentro, não mexe e mostra a regra na
conferência. O 013 não foi editado: script aplicado não se edita.

**Duas armadilhas da primeira escrita, pegas num Postgres de verdade antes de
ir ao Rodrigo:** o Postgres escreve a lista de dois jeitos (`ARRAY['a'::text,
…]` e `'{a,b}'::text[]`), e a regra refeita no segundo jeito não tinha
`'cancelada'` entre aspas — a conferência dizia `false` logo depois de
consertar, e a segunda rodada corrompia a lista. Hoje a leitura abre os dois
jeitos, a regra é refeita no primeiro, e "já tem cancelada" se pergunta pela
PALAVRA, não pelas aspas. **Script que se diz "rode de novo sem medo" se
testa rodando duas vezes.**

**Editar a agendada (script 016, 05/10).** Pedido do Rodrigo: mudar o texto
(ou a legenda) e a hora de uma agendada. `016-editar-a-mensagem-agendada.sql`
cria `editada_em`/`editada_por` e a política `fila_envio_editar_agendada`:
mexe só na agendada **pendente cuja hora ainda não chegou**, e ela tem de
continuar pendente e no futuro. **A primeira metade fecha a corrida com a
ponte sem mudar uma linha dela:** a fila só lê a agendada depois da hora, e a
partir da hora a edição é recusada — não há instante em que a ponte mande o
texto antigo enquanto alguém grava o novo. A segunda impede usar a edição para
mandar agora (hora no passado) ou tirar da fila por fora. **Recusada, a
edição dá ERRO (42501), e não zero linhas**: a regra do cancelar alcança a
mesma linha, e a checagem de saída de nenhuma das duas passa. Conferido num
Postgres 16.

## Transcrever um áudio — `POST /transcrever` (02/10) e sozinho (31/10)

Pedido da equipe: transcrição dos áudios. Decidido com o Rodrigo: pelo
**Groq** (Whisper `whisper-large-v3-turbo`, ~US$ 0,04 por hora de áudio) e
**ao clicar**. ~~Nada é transcrito sozinho.~~ **Desde 31/10, também
sozinho** — ver "Sozinho, assim que chega", logo abaixo. A chave é `GROQ_API_KEY`, na
Render; `GROQ_API_URL` e `GROQ_MODELO` são opcionais (a bancada aponta para um
Groq de mentira).

**A mensagem é lida COMO QUEM PEDIU** (`bancoComo(jwt)`: a chave de serviço no
`apikey`, o bilhete da pessoa no `Authorization`), então a regra de acesso do
banco decide — ninguém lê pela transcrição o áudio de um telefone que não
atende. "Não achei" e "não é sua" são a mesma resposta, de propósito.

**O texto fica guardado** em `mensagens.transcricao`
(`sql/automaticos/015-a-transcricao-do-audio.sql`): a segunda pessoa recebe o
guardado, sem nova ida ao Groq. Sem a coluna, transcreve e não guarda. **Dois
cliques juntos são uma ida só** (`transcricoesEmVoo`). A língua vai dita
(`pt`): sem ela um "alô" curto vira espanhol.

Prova: seção 56, 24 conferências, **6 sabotagens e 6 pegas** (ler com a chave
da ponte; sem a língua; sem devolver o guardado; sem juntar os cliques; sem a
chave no cabeçalho; sem guardar).

### Sozinho, assim que chega (31/10)

Pedido do Rodrigo, da lista de recomendações: *"Vamos trabalhar nas suas
recomendações! Pode mandar bala na primeira"* — transcrever todo áudio sozinho,
assim que chega. **A decisão de 02/10 caiu pela medição:** nos 14 dias até
31/10 chegaram 388 áudios de clientes (2 h 12 min de fala, uns US$ 0,10 no
Groq), e 161 deles (41%) já tinham sido transcritos no clique. O "não pagar
pelo que ninguém precisou ler" custava centavos, e a equipe clicava em quase
metade.

**A rodada** (`transcreverOsQueChegaram`, no `index.js`): de 20 em 20 segundos,
os áudios dos **últimos sete dias** ainda sem texto, **os mais novos
primeiro**, no máximo **cinco por volta**, um de cada vez. Do cliente e da
equipe, de conversa e de grupo — a busca e o copiloto precisam também do que a
equipe disse. **O apagado não é transcrito.** Na primeira subida eram uns 170
pendentes (medido em 31/10), e a fila anda em uns doze minutos.

**Vinte segundos, e não quinze, para sobrar vez ao clique.** O limite de
pedidos por minuto do Groq vale para a rodada e para o botão juntos, e cinco
por volta de 15 em 15 segundos seriam 20 por minuto — o que o plano gratuito
dele aceitava pela documentação que eu conhecia. **Não foi conferido:** a
página de limites não abriu daqui em 31/10 (o proxy da sessão não alcança
`console.groq.com`), e o plano da conta do escritório não se vê. De 20 em 20
são 15 por minuto, e passando do limite a rodada para pelo tempo que o Groq
pedir.

**Uma escrita só para o clique e a rodada** (`transcreverEGuardar`). A
promessa fica em `transcricoesEmVoo` até o texto estar GUARDADO: o clique que
chega no meio da rodada espera a resposta dela, sem segunda ida ao Groq, e
recebe `guardada` certo.

**O que fica no banco e o que fica na memória** — e essa é a decisão que
segura o resto:

| desfecho | o que acontece |
|---|---|
| texto | guardado em `transcricao` |
| sem fala (o Groq leu e não há fala) | só `transcrita_em`: a marca de "já tentei", que impede pagar de novo pelo mesmo silêncio |
| grande demais (mais de 25 MB) | só `transcrita_em`; o tamanho é conferido pelo `Content-Length` ANTES de ler (a memória de 22/10) |
| chave recusada (401/403) | a rodada para por 30 minutos, com uma linha no log |
| limite do Groq (429) | a rodada para pelo tempo que ele pedir (`retry-after`, de 30 s a 10 min): o clique usa a mesma cota |
| qualquer outra falha | tenta de novo depois de 1, 5 e 30 minutos, e depois fica para o clique — **só na memória** |

**Nenhuma recusa do Groq nem do depósito vira "desisti" no banco.** Um 400
tanto pode ser o arquivo quanto um modelo trocado na Render, e um 404 do
depósito, um balde fechado: guardar a desistência marcaria de uma vez todos os
áudios da semana, que ninguém transcreveria depois do conserto. A memória da
ponte esquece ao reiniciar, e aí ela tenta de novo. **O painel só olha
`transcricao`**: o áudio marcado como "sem fala" continua com o botão.

**O prazo vale até o fim do corpo** (`pedirComPrazo`). `fetchComTimeout` solta
o relógio quando chegam os cabeçalhos, e um arquivo que parasse no meio
prenderia a rodada inteira até a ponte reiniciar.

**O que para a rodada:** sem `GROQ_API_KEY`; `TRANSCRICAO_AUTOMATICA=desligada`;
e **sem a coluna do 015** — sem guardar, ela pagaria pelo mesmo áudio a cada
volta. O clique continua nos três casos em que pode.

**A primeira volta espera 20 segundos:** numa publicação, a ponte velha ainda
termina o que começou, e as duas não podem pegar o mesmo áudio. **Nada do que
foi dito vai para o log**: só quantos áudios e quantos segundos.

**O risco que fica dito:** o Whisper às vezes "ouve" uma frase pronta num áudio
de silêncio ou só de barulho (em português, "Legendas pela comunidade
Amara.org" é a conhecida). Já acontecia no clique; sozinho, acontece sem
ninguém ter pedido. Se aparecer na tela, o caminho é filtrar essas frases
conhecidas, depois de medir quantas existem.

**E a busca acha o que foi dito** — `sql/automaticos/040-o-que-foi-dito-nos-audios-entra-na-busca.sql`:

- **`buscar_conversas` procura também em `transcricao`**, numa pergunta à
  parte (`casadas_no_audio`), e não num `or`, que não usaria nenhum dos dois
  índices. A conversa achada por um áudio volta com o motivo **`'audio'`** e o
  trecho falado; vale a mais recente da conversa, escrita ou falada; o nome
  continua vencendo. **A assinatura e as colunas são as mesmas**: `create or
  replace`, sem o instante em que a função não existe;
- **só troca a busca que existe** — ela nasceu num script colado à mão;
- **dois índices**: o trigrama só nas linhas com transcrição
  (`mensagens_transcricao_busca_idx`), e o da rodada
  (`mensagens_audio_por_transcrever`), com o predicado escrito igual à
  pergunta da ponte — é só assim que o banco aceita usar um índice parcial. O
  `m.transcricao is not null` da função é o que deixa o primeiro servir;
- **a conferência chama a busca no papel de quem atende** (regra 4).

Provas: seção 84 (a rodada, 39 conferências, com um Groq de mentira que
também serve os arquivos — o "grande" anuncia 30 MB, o "parado" para no meio)
e seção 85 (o 040 num Postgres de verdade, 28, montado pelos dois scripts de
agosto a partir dos próprios arquivos). **29 sabotagens e 29 pegas**, todas
limpas, rodadas em cópias e lidas uma a uma:

- **a rodada:** que nunca começa; sem a janela de 7 dias; transcrevendo o
  apagado; sem a escrita única (na rodada, e no clique); os mais velhos
  primeiro; sem o teto de cinco; o "sem fala" fora do banco; sem conferir o
  tamanho anunciado; a falha passageira virando desistência; o limite que não
  pausa, e sem o `retry-after`; a chave recusada que não pausa; o prazo só até
  os cabeçalhos; desligada que não desliga; sem a chave rodando assim mesmo;
  sem a coluna pagando de novo a cada volta; o log levando o que foi dito; a
  promessa saindo de `transcricoesEmVoo` antes de guardar;
- **o 040:** sem o áudio na busca; o áudio com acento; a escrita sempre
  vencendo o áudio; o áudio com o motivo 'mensagem'; o áudio de outro
  telefone; o áudio vencendo o nome; o índice da rodada com outra pergunta; a
  busca sem o `is not null` (pega pelo `auto_explain`, que mostra o plano de
  DENTRO da função — o `explain` de fora só vê "Function Scan"); criando a
  busca que não existia; sem a guarda das colunas do 015.

**As provas que não são desta rotina empurram a rodada para daqui a uma hora**
(em `subirTudo`), como o resgate dos anexos: na seção 56, que liga a chave do
Groq para o clique, a rodada pegaria sozinha os áudios da cena e a conta de
idas ao Groq mudaria de assunto.

## A busca procura em todos os telefones (script 049, 04/11)

Pedido do Rodrigo, com duas fotos: um lead sem ficha no Vantoro tem conversa
só no telefone do SAC. Procurando o nome dele no SAC, a conversa aparecia;
no telefone de Audiências, a lista dizia "Nada encontrado para essa busca".
*"Não importa em qual telefone o usuário esteja, a busca deve encontrar todas
as conversas, com ou sem ficha do Vantoro."*

`buscar_conversas` recortava no telefone aberto (`c.advogado_id =
p_advogado`) nas quatro perguntas que faz: o nome, o número, o que foi
escrito e o que foi dito nos áudios.
`sql/automaticos/049-a-busca-procura-em-todos-os-telefones.sql`:

| | |
|---|---|
| `p_todos_os_telefones` (padrão falso) | verdadeiro, a busca não recorta no telefone. Cada pessoa continua achando só o que a regra de acesso de `conversas` deixa ver: a função é `security invoker` |
| a coluna `advogado_id` na resposta | de qual telefone é cada conversa achada, para a tela dizer e abrir nele |
| o telefone aberto primeiro | a resposta tem teto (80 no painel), e com os telefones todos uma palavra comum o enche: ele corta primeiro as conversas dos outros telefones |

- **Um argumento, e não `p_advogado` nulo.** Com a função de antes, um
  telefone nulo não acha nada e não dá erro: a tela leria "nada encontrado".
  Com o argumento novo, a função de antes não é achada (PGRST202), e o painel
  sabe que tem de procurar só no telefone aberto.
- **A função é apagada e criada de novo**, porque a resposta muda de forma.
  A ponte aplica cada script numa transação só, e ninguém vê o instante sem a
  função. **A chamada do painel de antes continua valendo**: o argumento novo
  tem padrão, e a coluna a mais ele não lê.
- **Uma função só.** Duas buscas divergiriam no primeiro conserto, e duas com
  o mesmo nome fariam a chamada de três argumentos morrer com "is not unique".
  O 040, rodado de novo depois (a pasta inteira, na ordem), não acha a de três
  argumentos e não a recria. **O 049 é a versão de referência da busca** (a
  regra 5 do LEIA-ME).
- **Quem não entrou não chama a busca**, e quem atende chama: ditos no
  script, e não supostos pela herança (a armadilha nº 5).
- **Só troca a busca que existe**, como o 040. Sem as colunas do 015, não
  mexe e diz qual script falta.

**A ponte não faz nada com isso**: é banco e painel. A tela está no CLAUDE.md
do painel ("A busca procura em todos os telefones").

Prova: seção 99, num Postgres de verdade, com a busca montada como na seção 85
(os dois scripts de agosto, o 015 e o 040, a partir dos próprios arquivos) e a
regra de acesso de `conversas` por telefone. 40 conferências, **16
sabotagens e 16 pegas**, todas limpas, rodadas em cópias e lidas uma a uma:

- **o recorte:** o de antes nas quatro perguntas; e em cada uma sozinha (o
  nome, o número, o que foi escrito, o que foi dito);
- **a resposta:** com o telefone aberto no lugar do da conversa; sem o
  telefone aberto primeiro;
- **a função:** sem apagar a de antes (duas com o mesmo nome: "is not
  unique"); a chamada de antes deixando de valer (sem os padrões); com o poder
  de dono (a regra de acesso deixa de valer); sem tirar de quem não entrou; sem
  dar a quem atende;
- **as guardas:** sem a do 015; sem a da busca que existe; a tabela da
  conferência depois da guarda;
- **e a conferência** chamando a busca como dona do banco, pega pela cena em
  que a busca falha só para quem atende.

**Uma sabotagem da primeira escrita não era um defeito possível**: tirar o
padrão só do quarto argumento é recusado pelo próprio Postgres ("input
parameters after one with a default value must also have defaults"). Ela foi
trocada pelo defeito real (a chamada de antes deixando de valer), e a rodada,
refeita inteira.

## O anexo que não vem mais — "não consegui agora" e "não existe" são diferentes

MEDIDO em 11/09, resgatando os anexos vazios do escritório. A rota que serve
neste servidor é `POST /message/download`, e ela respondeu:

```
400 {"error":"Message does not contain downloadable media"}
```

Isso **não é a rota falhando** — é a rota funcionando e dizendo que aquela
mensagem não tem arquivo. A resposta não muda daqui a cinco minutos. E a ponte
insistia assim mesmo: mais três rodadas de seis pedidos, **24 chamadas para
ouvir a mesma frase**, num serviço com limite de uso de onde vem o 429 que faz a
fila segurar a mensagem que o atendente escreveu.

**A régua: insiste-se em quem não respondeu, não em quem disse não.** Só as
frases de `RECUSAS_DEFINITIVAS` param a insistência; qualquer outra continua
sendo tentada, porque parar por engano é desistir de um documento que viria.

O motivo vai para `mensagens.midia_erro`, e é dele que a tela se serve para dizer
"não veio — peça para reenviar" em vez de "indisponível" para sempre.

SQL: `sql/2026-09-o-anexo-que-nao-vem-mais.sql`. **Sem a coluna, tudo como
antes** — a ponte avisa uma vez no log e segue.

**E parte do que "se perdeu" nunca foi anexo.** Uma sessão anterior mediu isso
em 11/09 e consertou seis tipos (link com prévia, contato, localização, modelo,
interativa, indecifrável) que a regra `if (m.type === 'media') return 'documento'`
pegava por descarte. Em **12/09** apareceu o que faltava, e ele é de outra
natureza: `ButtonsResponseMessage` — o cliente **tocou num botão**, e o
escritório via "Documento — indisponível". Não é arquivo perdido: é **resposta
de cliente que nunca apareceu na tela**. A forma foi medida no evento cru
(`type: "media"`, `mediaType: "buttons_response"`, texto em `content.Response`).
Ao aparecer um tipo novo de mensagem, a pergunta certa é *"isto é anexo?"* antes
de *"por que o anexo não veio?"*.

**Números de 11/09**, sobre 1.237 anexos de 10 dias: 96,9% chegam com o arquivo,
**nenhum** fica só na miniatura, e 38 ficam vazios — 20 documentos e 5 imagens
entre eles. O tamanho do `id_uazapi` **não** é a causa (todos os tamanhos baixam
na maioria das vezes); a explicação é a que a própria Uazapi deu.

## A memória da ponte — o anexo grande que a derrubou (22/10)

E-mail da Render, 22/10 às 11:13: *"Web Service zorvin-bridge exceeded its
memory limit"*. O plano gratuito tem **512 MB**, e a Render derruba e religa o
serviço que passa disso.

**Medido no Supabase, só lendo** — os registros do portão da API com a chave da
ponte, `storage.objects` e `eventos_recebidos`, só números e nomes de campos:

- às 11:13:19 um **PDF de 19,9 MB** foi mandado num **grupo com cinco telefones
  do escritório**. Chegaram cinco avisos da mesma mensagem em 365 ms, com
  `fileLength` = 20.889.483 nos cinco;
- a ponte subiu o arquivo ao depósito às 11:13:33 e morreu antes de ligá-lo às
  mensagens. A nova subiu às 11:13:44. **É a cadência da caixa de entrada que dá
  a hora exata:** ela lê `eventos_recebidos` de 30 em 30 segundos desde que o
  processo sobe, e o compasso muda de fase quando sobe outro;
- as cinco cópias ficaram **sem arquivo**, com o arquivo no depósito.

**Reproduzido na bancada**, com o `index.js` de verdade:

| a cena | antes | depois (três medidas) |
|---|---|---|
| 1 telefone, PDF de 20 MB | 202 MB | 173 a 188 MB |
| 5 telefones, o mesmo PDF de 20 MB (arquivo dentro do JSON) | **586 MB**, o arquivo pedido 5 vezes | **175 a 182 MB**, pedido 1 vez |
| 5 telefones, o mesmo PDF (por endereço) | **500 MB** | 151 a 174 MB |
| 4 PDFs diferentes de 20 MB juntos | **569 MB** | 217 a 234 MB |
| 1 arquivo de 48 MB | 462 MB | 307 a 372 MB |

Cada MB de arquivo custava seis a oito MB de memória, todos ao mesmo tempo: os
bytes da resposta da Uazapi, o texto deles, a cópia do `JSON.parse` e o arquivo
decodificado. **Não se sabe em qual dos dois formatos a Uazapi do escritório
responde** (a resposta não fica guardada em lugar nenhum), e por isso a
bancada mede os dois.

**As regras** (`index.js`, "UM DOWNLOAD POR MENSAGEM, E UM ARQUIVO GRANDE POR VEZ"):

1. **Um download por mensagem** (`umaVezPorMensagem`). O mesmo id da Uazapi
   pedido por cinco telefones é um arquivo só: os outros esperam o primeiro, e
   `trocarMiniaturaPeloArquivo` já põe o arquivo nas cinco cópias. Vale também
   para o resgate pelo `FileURL`, que espera o download em curso em vez de
   baixar uma segunda cópia por fora.
2. **O arquivo grande baixa sozinho** (`naVez`, com três vagas). O pequeno ocupa
   uma vaga, e o grande ocupa as três. Grande é **10 MB ou mais pelo
   `fileLength` do aviso**, ou o que chega **sem tamanho**: não saber é o caso
   em que o arquivo pode ter qualquer tamanho. É uma fila de verdade: o grande
   na frente segura os pequenos de trás, senão uma sequência de fotos o deixaria
   esperando para sempre. **O envio em base64 da fila de envio** (a segunda
   tentativa de mandar um anexo) entra na mesma fila, porque também põe o
   arquivo inteiro na memória.
3. **Acima de 50 MB, não baixa** (`ANEXO_TETO_MB`, opcional, padrão 50). É o
   que a memória da ponte aguenta com folga: um arquivo de 48 MB já a leva a
   uns 370 MB dos 512 da Render (ver a tabela logo abaixo). **Uma correção do
   que ficou escrito em 22/10:** este parágrafo dizia que 50 MB era o teto do
   depósito no plano gratuito do Supabase — e o Zorvin está no plano **Pro**,
   onde o teto do depósito é uma configuração do projeto, que não se lê pelo
   SQL (o balde `anexos` não tem teto próprio: `file_size_limit` nulo). A
   razão do número é a memória da ponte, e não o depósito, e a frase que vai
   para `midia_erro` passou a dizer isso: *"acima dos 50 MB que o Zorvin
   baixa"*, e não mais *"que o depósito do Zorvin aceita"*. O tamanho é
   conferido de dois jeitos:
   - pelo tamanho do aviso, antes de pedir;
   - sem tamanho no aviso, **lendo com teto** (`lerComTeto`): a leitura para
     quando passa dele, em vez de descobrir depois de ter tudo na memória.

   A mensagem ganha `midia_erro` com a frase do tamanho, e a recusa é
   **definitiva**: está em `RECUSAS_DEFINITIVAS`, e a ponte não tenta de novo.
4. **O arquivo que vem dentro do JSON é decodificado direto dos bytes da
   resposta** (`arquivoDentroDoJson`), aos pedaços de 256 KB, quando a
   resposta passa de 1 MB. Duas coisas voltam ao `JSON.parse` inteiro de
   sempre: uma barra invertida dentro do campo e um JSON que não fecha. Com o
   tamanho no cabeçalho, a leitura enche **um buffer só**, sem a segunda cópia
   do `concat`.

   **O campo é conferido depois do corte**: tem de ser o que o `JSON.parse`
   de sempre escolheria, o primeiro dos nomes com valor e no **primeiro
   nível** do JSON. A busca pelos bytes acha o nome em qualquer lugar, e uma
   miniatura num campo de dentro com o mesmo nome seria guardada no lugar do
   arquivo, com cara de certo. Não sendo o mesmo campo, o `dados` já lido
   segue para o caminho de sempre, sem um segundo `JSON.parse`. **A leitura
   direta muda a memória, e nunca quais bytes são guardados.**

   **O ganho aqui é menor do que eu supus, e foi medido assim.** O Node guarda
   fora do heap o texto grande feito só de letras simples, e o `JSON.parse`
   não copia o campo. Por isso, com um arquivo de 48 MB, o jeito de sempre deu
   picos de 403 a 413 MB, contra 368 a 372 da leitura direta. **O que pesa é a
   letra fora do latim**: com um travessão no nome do arquivo, o texto inteiro
   vai para o heap a dois bytes por letra, o que dá 128 MB para um arquivo de
   48. Com o heap limitado a 96 MB, o jeito de sempre derrubou a ponte
   (*"Reached heap limit"*), e a leitura direta passou.

   **Os pedaços são de 256 KB, e não de 1 MB**: a partir de ~1 MB o Node guarda
   cada pedaço fora do heap, e o lixo do tamanho do arquivo inteiro fica
   esperando o coletor. Com 1 MB, os picos foram de 369 a 431 MB.

**O que cabe na memória, por isto, medido:**

| a cena | o pico |
|---|---|
| os cinco telefones com o PDF de 20 MB | 175 a 210 MB |
| quatro PDFs diferentes de 20 MB | 215 a 235 MB |
| um arquivo de 48 MB sozinho | até uns 370 MB |
| a ponte parada | uns 75 MB |

As faixas juntam as duas medições: a da tabela de cima (a mesma régua do
"antes", feita à parte com a bancada) e a que a seção 72 imprime, com bytes
aleatórios e o download mais lento. O pico depende do coletor de lixo, e por
isso a prova não confere um número exato: ela exige menos de 400 MB, e confere
o que não depende de sorte — quantas vezes o arquivo foi pedido, quantos
downloads estiveram no ar juntos, e a impressão digital do que chegou.

**E a régua sai do uso.** Desde 08/09 chegaram 5.599 anexos com tamanho no
aviso. 32 passavam de 10 MB e nenhum de 50; o maior tinha 25,7 MB. E **nos
últimos 30 dias, 36 anexos chegaram a cinco telefones de uma vez**: o grupo de
22/10 não é caso único. Em 21/10 um PDF de 10,3 MB passou pelo mesmo grupo sem
derrubar nada.

### O resgate depois de subir

As tentativas de novo de um anexo (20 s, 1 min, 5 min) moram em relógios do
processo, e a queda os leva junto. Foi o que deixou as cinco cópias de 22/10
dizendo "indisponível", com o arquivo guardado.

**Um minuto depois de subir** (`RESGATE_AO_SUBIR_MS`, opcional), a ponte procura
o que o processo anterior deixou:

- anexos dos **últimos dois dias**, sem arquivo;
- chegados **antes desta subida**: os de depois têm a perseguição deste processo
  cuidando deles;
- **sem recusa definitiva** em `midia_erro`;
- até trinta.

**Ela pergunta primeiro ao depósito** (`arquivoJaNoDeposito`, um HEAD no endereço
que o download teria dado, com a mesma `extensaoDoArquivo`). Foi o caso de
22/10: o arquivo estava lá. Conferido no banco antes de escrever: o objeto é
`recebidos/{id}.pdf`, com os 20.889.483 bytes, e as cinco linhas têm
`application/pdf` e um nome terminado em `.pdf` — o HEAD acerta o endereço.

**A Uazapi, só para o que a queda cortou.** Ao depósito pergunta-se pelos dois
dias, porque um HEAD não custa nada. À Uazapi, só pelo que chegou dentro da
**janela da perseguição** antes da subida: as esperas somadas (20 s, 1 min e
5 min) mais dez minutos de folga, uns **16 minutos**. Um processo que caiu antes
disso ainda estava perseguindo o anexo; depois disso, ele já tinha tentado até
o fim.

E é a ponte que dorme que obriga a isso. Ela sobe a cada mensagem que a acorda
de madrugada, e sem a janela pediria à Uazapi, a cada acordada, os mesmos
anexos que já não vieram, para ouvir a mesma resposta. **Medido em 22/10:** nos
14 dias anteriores, cinco anexos ficaram sem arquivo e sem recusa definitiva
(13 linhas, porque dois deles vieram por grupos de cinco telefones); só o de
22/10 estava no depósito. O que fica de fora da janela é contado à parte no log
(`deixados`), e não como falha: ninguém pediu e ouviu "não". E continua ao
alcance da porta `/anexos/resgatar`, que pergunta por tudo.

**É o mesmo caminho da porta `/anexos/resgatar`** (`resgatarAnexosVazios`). Ela
também passou a pedir **uma vez por mensagem**, e não uma por cópia: num grupo
de cinco telefones, eram cinco downloads do mesmo arquivo. A conta continua
sendo de linhas, que é o que a tela mostra. A porta pergunta inclusive pelo que
já teve recusa definitiva, porque alguém a abriu de propósito.

**A bancada empurra o resgate para daqui a uma hora** (em `subirTudo`). Uma prova
longa veria, no meio dela, a ponte indo atrás de um anexo vazio que a própria
prova plantou. A seção 72, que é a dele, encurta.

### O que não mudou, e é decisão

- **Um arquivo perto de 50 MB ainda chega a uns 370 MB.** A ponte em produção
  começa um pouco acima dos 75 MB da bancada. Abaixar o teto recusaria arquivos
  que hoje chegam: já houve um de 38 MB. E, se um dia estourar, a ponte se
  refaz sozinha: a caixa de entrada termina o aviso, e o resgate depois de
  subir completa o arquivo.
- **`NODE_OPTIONS=--max-old-space-size` não entrou.** O que pesava eram arquivos
  inteiros na memória ao mesmo tempo, e um teto do Node só trocaria a queda da
  Render por um *"heap out of memory"*.
- **A bolha do painel para o arquivo grande demais ainda diz "não veio — peça
  para reenviar"**, com a frase certa só no `title`. Nunca aconteceu (nenhum
  acima de 50 MB em seis semanas). Quando acontecer, o certo é o painel dizer
  "abra no celular", e isso é mudança no painel.

### Três armadilhas da bancada que este conserto achou

**O depósito de mentira estragava todo arquivo binário.** Ele montava o corpo
com `corpo += pedaço`, que passa cada pedaço por UTF-8, e guardava só o tamanho.
Ninguém via. Hoje ele guarda os bytes e a impressão digital (`digitais`), e a
prova confere que o arquivo chegou igual. Sem isso, um base64 decodificado com o
corte no lugar errado passaria: o tamanho é o mesmo.

**E uma cena minha media a ordem errada.** O "OK" do aviso sai antes de a ponte
tratá-lo. Por isso o envio que a cena pôs na fila entrou antes de o download
grande começar, e saiu primeiro, como a fila manda. Hoje a cena espera o
download estar no ar antes de pôr o envio na fila.

**E a ponte que estoura o heap passava por viva.** Na primeira rodada, a
sabotagem que desliga a leitura direta vazou: com o arquivo em letras simples,
o caminho de sempre também cabia. A cena ganhou um nome de arquivo com
travessão (o texto vai para o heap) e o heap limitado a 96 MB, e a ponte de
antes morreu ali — mas a conferência *"a ponte continua de pé"* passava com
ela morta. **O Node que estoura o heap morre por SINAL** (`signalCode`), e a
cena olhava só o código de saída (`exitCode`), que fica nulo. Hoje ela olha os
dois.

### Duas coisas que só apareceram relendo o código antes do commit

Com a seção 72 inteira passando e as 17 sabotagens da época pegas:

- **a leitura direta podia guardar uma miniatura no lugar do arquivo.** Ela acha
  o nome do campo pelos bytes, em qualquer lugar do JSON, e o caminho de sempre
  só olha o primeiro nível. Nenhuma prova via isso, porque a Uazapi de mentira
  nunca mandou um campo de dentro com o mesmo nome. Hoje há a conferência do
  campo (regra 4) e três cenas com iscas;
- **o resgate da subida martelaria a Uazapi a cada acordada da ponte**. Ver "A
  Uazapi, só para o que a queda cortou", acima.

**A régua de sempre, com outra roupa: prova que passa mostra o que foi
perguntado, e não o que faltou perguntar.**

### Uma observação do mesmo dia, que não é deste conserto

**A ponte dorme.** Na madrugada de 22/10 ela ficou de pé em janelas de **15
minutos exatos**, e às 09:55 dormiu **5 minutos** em pleno expediente. É o plano
gratuito da Render: 15 minutos sem ninguém chamar, e o serviço para. O
`cronjob` de 10 minutos que impedia isso **parou em 05/08**, e religá-lo como
era estouraria a franquia da Render — ver "A ponte dorme à noite", logo
abaixo. Nenhuma mensagem da equipe ficou esperando
naquela manhã: ninguém mandou nada naqueles 5 minutos. Mas, enquanto ela
dorme, a fila de envio para, e uma agendada da madrugada sai só quando alguém
acorda a ponte.

Prova: seção 72, 51 conferências, **23 sabotagens e 23 pegas**, todas limpas,
rodadas em cópias e lidas uma a uma:

- **um download por mensagem**: sem `umaVezPorMensagem`; o resgate pelo
  `FileURL` baixando por fora;
- **a fila**: sem a fila; tudo exclusivo (as fotos uma por uma); o envio em
  base64 fora da fila;
- **o teto**: sem conferir o tamanho do aviso; sem o teto ao ler; a recusa
  do grande demais deixando de ser definitiva;
- **a leitura direta**: desligada (a ponte morre com o heap em 96 MB); o
  corte fora do múltiplo de 4; sem voltar ao `JSON.parse` com barra
  invertida; sem conferir o campo; conferindo só os nomes de antes; conferindo
  só o primeiro nível;
- **o resgate da subida**: sem ele; sem perguntar ao depósito; a janela antes
  do depósito; sem a janela (na função e na chamada); perguntando pelo
  recusado; sem a hora da subida; trinta dias no lugar de dois; um pedido por
  cópia.

**O tempo da seção, medido antes de mandar:** 41 s numa máquina parada, que é
mais lenta que a do GitHub (a suíte inteira, 11min27s aqui; a rodada da `main`
de 22/10, sem a seção 72, 6min50s lá). O teto da integração contínua era de 10
minutos (`provas.yml`), e a conta dava uns 7min30s. Em 27/10 ele foi para 20:
ver "O teto da rodada foi de 10 para 20 minutos (27/10)".

## A ponte dorme à noite — e por que o cronjob não volta como era (22/10)

Um dos três pedidos do Rodrigo em 22/10: *investigar por que o cron-job.org não
está mantendo a ponte acordada, e consertar.*

**Medido nos registros do Supabase, só lendo.** Acordada, a ponte pergunta à
caixa de entrada a cada 30 segundos e à fila a cada 3, então cada minuto em
que ela está de pé deixa pedidos com a chave dela (`service_role`) nos
registros do portão da API. Minuto sem pedido dela é minuto dormindo.

| período | minutos acordada |
|---|---|
| até 05/08 | **1.440 de 1.440 por dia** — de pé o dia inteiro |
| a partir das 20h de 05/08 | dorme 15 minutos depois de cada acordada |
| semana de 15 a 21/10 | de 490 a 897 por dia útil, 176 no domingo — **~83 h na semana** |

**O cronjob parou de bater às 20h de 05/08** (23:00 UTC; a ponte dormiu às
20:15). Não houve commit da ponte nesse dia: a mudança foi fora do código — o
job foi desligado no cron-job.org, ou passou a chamar um endereço que não é o
dela. O painel do cron-job.org não se alcança daqui.

**De madrugada, quem acorda a ponte é a mensagem do cliente, e ela entra.**
Em 22/10, cada acordada da madrugada coincide com um evento novo na caixa de
entrada, gravado no minuto em que a ponte subiu (a Render segura o pedido
enquanto ela acorda). O que fica parado enquanto ela dorme:

- a fila de envio — uma agendada da madrugada sai quando algo acordar a ponte.
  Nos 30 dias até 22/10 não houve nenhuma agendada fora do expediente;
- os avisos de audiência do Vantoro.

### Religar o cronjob como era estouraria a franquia

A Render dá **750 horas de máquina por mês para o workspace inteiro**, somadas
entre os serviços gratuitos, e suspende TODOS eles quando elas acabam, até o
mês seguinte. O workspace tem dois serviços gratuitos — a ponte e o Vantoro
(`plan: free` no `render.yaml` dele; e a ponte o mantém acordado de dia, em
"MANTER O VANTORO ACORDADO", no `index.js`):

| | horas por mês |
|---|---|
| a ponte, como está hoje (medido) | ~356 |
| o Vantoro, acordado das 7h às 20h de segunda a sábado (estimado) | ~338 |
| **total hoje** | **~694 de 750** |
| a ponte de pé 24 horas, com o cronjob de antes | ~744 |
| **total com o cronjob de antes** | **~1.080 — a franquia acabaria por volta do dia 21** |

**Religar o cronjob de 10 minutos trocaria a ponte que dorme de madrugada pela
ponte E o Vantoro suspensos nos últimos dez dias de cada mês.** É o que não se
faz. Fica escrito porque o conserto "óbvio" é religar o job, e ele parece
grátis.

**O conserto que não divide a franquia é pago:** o plano Starter da Render
para a ponte, US$ 7 por mês. Ela deixa de dormir, as horas dela deixam de sair
das 750, e o cronjob deixa de ser preciso. **A decisão é do Rodrigo**; enquanto
ela não vem, a ponte dorme de madrugada, e é seguro — o que chega a acorda.

**Uma suposição, dita como tal:** a conta supõe o Vantoro no mesmo workspace e
no plano gratuito, como diz o comentário do `index.js`. Quem confirma é a
página de cobrança da Render ("Free usage", com as horas do mês).

### A prova da janela do Vantoro reprovava todo domingo (01/11)

A batida que mantém o Vantoro acordado (`dentroDoHorarioDeTrabalho`) fecha o
domingo **por escrito**, e as cenas da "janela escancarada" (das 0h às 24h)
esperavam a batida em qualquer dia. Todo domingo, duas conferências
reprovavam sem defeito nenhum: *"dentro da janela, a ponte bate"* e *"o ping
não leva o token"*. Achado no domingo de 01/11, rodando a suíte inteira antes
da entrega do "Resumir". Ninguém tinha visto porque a rodada semanal é na
segunda e quase nenhuma PR é feita no domingo.

Entrou `VANTORO_ACORDADO_DOMINGO`, **opcional e desligada** (o domingo continua
fechado no escritório; ligá-la custa as horas da franquia acima). As duas cenas
a ligam, e uma cena nova confere a regra do domingo **no domingo**: sem a
variável, a janela das 0h às 24h não bate. Nos outros dias, a mesma cena
confere que bate. Uma meia-noite no meio dela vale qualquer um dos dois.

Prova: na seção 20. **3 sabotagens e 3 pegas**, rodadas num domingo, em
cópias, e lidas uma a uma: a variável ignorada (é o código de antes, e
reproduz as duas reprovações), o domingo ligado por padrão, e a regra do
domingo tirada. **Ao escrever uma cena que depende do dia, pense no dia em que
ela vai rodar sem você olhando.**

## Desativar um telefone — o que ele para de fazer, e o que continua

`advogados.ativo = false` só tirava a linha do **seletor do painel**. Nada mais
olhava para ela: nem a fila de envio, nem o caminho automático dos avisos de
audiência. Uma linha que o escritório considera desligada continuava mandando
mensagem para cliente — e no pior formato, porque ninguém escolheu aquilo e
ninguém vê: o telefone sumiu da tela, então não há para onde olhar.

Hoje, uma linha desativada:

- **não envia**, nem o que já estava na fila. Desativar é uma decisão de parar;
  honrá-la só daí para a frente deixaria sair justamente o que ninguém está
  olhando. A bolha diz que a linha está desativada e o que fazer.
- **não avisa cliente de audiência.** Este é o caminho automático — o Vantoro
  pede, a ponte escolhe a linha e manda, sem ninguém no meio —, e o motivo
  **volta para o Vantoro** em vez de o aviso sumir: calando aqui, o cliente
  faltaria à audiência sem ninguém saber por quê.
- **continua RECEBENDO, e isso é decisão, não esquecimento.** Perder mensagem de
  cliente é o pior desfecho deste sistema, e um número desativado continua sendo
  um número para onde clientes escrevem.

**Só o `false` explícito desativa.** Numa base antiga a coluna pode vir nula, e
tratar nulo como desativado calaria o escritório inteiro de uma vez — o oposto
do que isto existe para fazer.

**A consequência disto já foi fechada, do lado do painel:** as conversas de uma
linha desativada ficavam gravadas e **invisíveis**, porque o seletor a escondia.
Hoje elas voltam numa seção separada da barra, **só para quem administra**, e com
a caixa de escrever trocada por uma explicação — a linha continua fora de tudo o
que a tela oferece, que é o que esta recusa aqui na ponte exige. Ver "A linha
desativada não some", no CLAUDE.md do painel.

Variável **opcional** `AVISOS_INTERVALO_MS` (padrão 5 min), para a bancada
encurtar a rodada dos avisos. Junto entrou uma rodada 4s depois de subir: só
havia o intervalo, então toda publicação empurrava o primeiro aviso do dia
cinco minutos adiante.

## A resposta do cliente ao aviso de audiência (26/10)

Pedido do escritório, pelo Vantoro: *"Se o cliente responder a mensagem
concordando, marcar como 'cliente confirmou'."* Todo aviso termina pedindo
para "confirmar ciência e comparecimento", e a resposta chega aqui. **Quem lê
e decide é o Vantoro** (`audiencias/respostas.py`, rota
`POST /audiencias/api/v1/avisos/<id>/resposta`); a ponte diz **o que o cliente
respondeu, e a qual aviso** — `repassarRespostasDosAvisos`, no `index.js`.

**Qual mensagem é resposta ao aviso.** A conversa com a linha das audiências
continua depois do aviso, e um "ok" pode ser para outra coisa. Conta:

- a mensagem de texto do cliente que **cita** a do aviso — e a que cita outra
  mensagem não conta, por mais perto do aviso que esteja;
- a que não cita nada e chegou quando **a última coisa dita pelo escritório**
  naquela conversa era o aviso. Se alguém da equipe escreveu no meio, o "ok" é
  para essa pessoa. O aviso que saiu e não entrou no histórico conta pela hora
  do envio (`fila_envio.enviado_em`);
- a **reação do cliente** na mensagem do aviso. A chave dela é a mensagem e o
  emoji: trocar 👍 por ❤️ é outra resposta.

Não conta o que não é texto (nem a legenda de foto), o que veio antes do
aviso, o aviso que falhou e o aviso de mais de 15 dias. **A resposta
automática fora do horário não atrapalha**: ela não vira linha em `mensagens`.

**Fora do webhook, de propósito.** A mensagem do cliente entra como sempre; a
rodada corre na toada dos avisos (`AVISOS_INTERVALO_MS`, 5 min), olha as
conversas dos avisos dos últimos 15 dias e o que o cliente mandou nas últimas
48 horas, e repassa o que ainda não repassou. Esperar o Vantoro dentro do
webhook seria segurar a mensagem do cliente pelo meio minuto em que ele acorda.

**O que acontece quando dá errado:**

| o Vantoro responde | a ponte |
|---|---|
| 200 | anota que repassou e não manda de novo |
| 400 ou 404 **em JSON** (aviso que não existe, resposta que não serve) | anota e não insiste |
| 404 **sem JSON** — a rota que ainda não existe | tenta na próxima rodada |
| 5xx, página de erro, sem resposta (dormindo) | para a rodada e tenta na próxima |

O 404 sem JSON é o caso da **ponte publicada antes do Vantoro**: sem esta
diferença, cada resposta daquele intervalo seria dada por perdida.

**Repassar duas vezes não faz mal.** A memória do que já foi é da ponte
(`respostasRepassadas`) e some quando ela reinicia; aí as respostas das
últimas 48 horas vão de novo, e o Vantoro não registra a mesma mensagem duas
vezes — a chave é o id dela no WhatsApp.

**O log diz o número do aviso e o que o Vantoro entendeu, nunca o que o
cliente escreveu.**

**Nenhum SQL e nenhuma variável nova.** Usa `fila_envio.aviso_vantoro_id`,
`status` e `enviado_em`, `mensagens.responder_id_uazapi` e `reacoes` (sem a
coluna das reações, lê sem ela e a resposta escrita continua valendo), e o
`VANTORO_API_URL`/`VANTORO_API_TOKEN` dos avisos — a chave já grava, porque os
avisos já mandam `/enviado` e `/erro`.

**As provas são a seção 76** de `testes/prova.mjs`: onze conversas, uma por
caso; o Vantoro acordando; a rota que ainda não existe e o aviso que o
Vantoro não conhece; e o caminho inteiro, do aviso saindo pela fila à resposta
chegando pelo webhook.

### A IA lê as douradas (26/10)

*"Pode usar a IA para as douradas."* A resposta que a regra do Vantoro não
entende volta de lá como `OUTRA` — na tela dele, dourada, "leia e marque".
Quando o Vantoro diz também `lida_pela_ia: false`, a ponte manda essa resposta
ao **Claude do copiloto** (`lerRespostaComIA`), com o texto do aviso ao lado, e
repassa a mesma mensagem de novo com a leitura em `leitura_ia`: `CONFIRMOU`,
`NAO_VAI` ou `OUTRA`. O que fazer com ela, quem decide é o Vantoro — a leitura
só vale para a dourada, e com as mesmas condições de marcar.

- **A mesma chave e o mesmo modelo do copiloto** (`ANTHROPIC_API_KEY`,
  `COPILOTO_MODELO`, pelo `pedirAoClaude`). Sem a chave, nada muda.
- **Esforço baixo e a resposta presa às três leituras** (`output_config` com o
  esquema): é uma escolha entre três. Na dúvida, a regra manda dizer `OUTRA`.
- **O aviso e a resposta vão entre etiquetas**, e a etiqueta que o cliente
  escreve sai do texto dele antes — a régua de `semAEtiqueta`, do copiloto.
- **Nem a que a regra entendeu, nem reação.** Um Vantoro que não diz
  `lida_pela_ia` (mais velho que a leitura) também não faz a ponte perguntar.
- **A IA que não responde ganha três tentativas**, uma por rodada; depois, a
  resposta fica para a equipe. A que se recusa a ler devolve `OUTRA`.
- **No log, a leitura e o número do aviso** — nunca o texto do cliente nem o
  que a IA devolveu.

As provas são a **seção 78**: o Claude de mentira lê a resposta no pedido e
devolve a leitura de uma tabela; o Vantoro de mentira diz quais não entende.

## O aviso de audiência vai para o contato que já existe (27/10)

Relato do Rodrigo: "as mensagens enviadas para os clientes, sobre audiência,
estão criando conversa duplicada" — a GIRLEIS RIBEIRO MATOS aparecia em
(77) 8154-5221 e em (77) 98154-5221, e a EDNALVA NUNES SILVA em
(75) 9905-2309 e em (75) 99905-2309.

**A causa:** o cadastro do Vantoro guarda o celular com o nono dígito, e o
WhatsApp de muitos clientes antigos é a forma sem ele. O laço dos avisos
(`buscarAvisosDeAudiencia`) fazia `upsert` do contato pelo número EXATO, e
nascia um segundo contato, com uma conversa só de avisos. O cliente continuava
respondendo na antiga — e a resposta ao aviso, longe da conversa do aviso,
também não chegava ao Vantoro para marcar o "Cliente confirmou?".

Era a lacuna anotada na auditoria de 07/10 ("os avisos de audiência sem as
variantes do nono dígito"): a entrada de mensagens já procurava as duas formas
desde o caso da MARIA DE JESUS DA SILVA; o aviso não.

**A correção (`contatoDoAviso`):**

- procura o contato nas formas de `variantesDoNumero` — com e sem o 55, com e
  sem o nono dígito — e usa o que existe, **sem mudar o número dele**: quem
  acerta o número pelo WhatsApp é a entrada de mensagens;
- só cria contato quando nenhuma forma existe, com o número do cadastro;
- se as duas formas já existem (o duplicado de antes), vai a que teve conversa
  mais recente — a régua de `sql/2026-08-juntar-duplicados-nono-digito.sql` —
  e o log manda usar "Juntar duas conversas";
- fixo não ganha nono dígito (a régua de `variantesDoNumero`).

**Os duplicados que já existiam** foram juntados depois, a pedido do Rodrigo,
pelo script automático 036 (a seção seguinte). O de agosto
(`sql/2026-08-juntar-duplicados-nono-digito.sql`) não serve mais para isso.

As provas são a **seção 79**; com o laço antigo, 6 das 11 conferências reprovam.

## Os duplicados do nono dígito, juntos (script 036, 27/10)

Pedido do Rodrigo, depois da correção dos avisos: *"Junta as conversas
duplicadas que já existem."*

`sql/automaticos/036-os-contatos-do-nono-digito-juntos.sql` faz no banco, uma
vez, para todo celular com mais de um contato (as formas com e sem o nono
dígito, com e sem o 55), o que o "Juntar duas conversas" do painel faz uma a uma.

**Quem fica:** o contato por onde o cliente **escreve** — o da mensagem mais
recente dele. É a forma que o WhatsApp usa. Sem mensagem do cliente em nenhum,
fica o mais antigo. **O número de quem fica não muda.**

**O que vai junto:**

- as conversas do mesmo telefone do escritório viram uma: mensagem, nota,
  envio da fila, tarefa, "Já tratei", etiqueta e resposta automática. O que
  bateria de frente (a mesma etiqueta, o mesmo aviso gravado nas duas) sai em
  vez de duplicar. As não lidas se somam, a última mensagem é a mais recente
  das duas, e a espera (005) e a situação (028) são recontadas;
- a conversa de um telefone que quem fica não tinha só muda de dono;
- o cartão do funil, com o histórico (o painel apagava o cartão junto com o
  contato);
- o nome, a foto e o cliente do Vantoro que só o contato que sai tinha;
- o histórico de alterações (cadastro e notas).

**O que não vai:** o "Já tratei" da conversa que sai não vira o da que fica.
O clique tratou aquela conversa, e levá-lo poderia tirar da fila uma pergunta
do cliente que ninguém respondeu. A distribuição e os atendimentos contados na
conversa que sai vão com ela, como no painel.

**Por que não o script de agosto:** ele apagava o cartão do funil (a cascata
do 017), perdia o nome e o cliente do Vantoro do contato que saía, trocava o
número de quem ficava pela forma com o nono dígito, e movia toda tabela com
`conversa_id` — inclusive a da distribuição, que aceita uma linha por conversa
(023).

**Tudo ou nada:** a ponte roda cada script numa transação. Um índice único de
expressão que bata faz o banco recusar a junção inteira, em vez de o script
apagar o que não sabe comparar. Rodável de novo; num banco sem o Zorvin, sai
cedo. O registro fica em `juntada_contatos_log`, e a conferência na janela de
scripts do painel: quantos saíram, e se sobrou algum celular com dois contatos.

As provas são a **seção 81**, num Postgres de verdade, com os gatilhos de
produção que a junção dispara. Os 16 defeitos plantados um a um (quem fica,
o que bate de frente, o funil, o número, o fixo, a espera, o histórico, a
resposta automática, o índice de expressão, o "Já tratei", as não lidas, a
última mensagem) são todos reprovados.

## Os scripts que se aplicam sozinhos

Até 14/09, **toda** mudança de banco foi rodada à mão: 55 arquivos em `sql/`,
colados um a um no editor do Supabase, oito só em setembro. Funciona porque é um
escritório só e porque o Rodrigo está por perto na hora de publicar — e as duas
coisas param de valer no dia em que houver um segundo cliente.

Daqui para a frente, **script novo vai para `sql/automaticos/`** e a ponte o
aplica sozinha ao subir, uma vez cada, na ordem do nome. `sql/` vira história:
nada ali é reaplicado, e **não se move um arquivo de lá para cá** — no banco do
escritório ele já rodou, e a ponte não tem como saber disso.

A biblioteca do Supabase não serve para isto: ela fala PostgREST, que lê e
escreve LINHAS. `create table` não passa por ali — não é permissão, a porta não
existe. Por isso entrou o `pg`, falando direto com o Postgres, e por isso o
endereço é o do **Session Pooler** (armadilha nº 1: o direto é IPv6 e a Render
não alcança).

**As quatro regras, e nenhuma é enfeite:**

1. **Sem `DATABASE_URL`, tudo como antes.** Uma linha no log e nada mais.
2. **O padrão é `conferir`, não `aplicar`.** Com o endereço e nada mais, a ponte
   só DIZ o que rodaria. Rodar DDL sozinha, a cada publicação, num banco que
   atende oito pessoas, é coisa que se escolhe de propósito.
3. **Falha não derruba a ponte.** Script quebrado não pode calar o WhatsApp do
   escritório: a ponte anota a falha na tabela, grita no log e segue atendendo —
   mas **para nos seguintes**, porque o próximo quase sempre supõe o anterior.
4. **Cada script numa transação.** Meio script aplicado é o pior dos mundos: o
   banco num estado que nenhum arquivo descreve. Quem precisa do contrário
   (`create index concurrently`) escreve `-- sem-transacao` na primeira linha.

**A impressão digital recusa, em vez de avisar.** De cada script aplicado fica o
`sha256`. Mudando o arquivo depois, o banco e o código passam a discordar sobre o
que está lá dentro — e isso se descobriria como defeito estranho semanas depois.
Então a ponte **para** e diz qual arquivo mudou. Script aplicado não se edita: o
conserto é o próximo número.

**A trava existe por causa da própria Render.** Toda publicação sobe a ponte nova
enquanto a velha ainda está saindo (é o que o desligamento com calma faz, de
propósito). Por alguns segundos há duas pontes vivas, e as duas acordariam
querendo aplicar o mesmo script. `pg_try_advisory_lock` faz a segunda desistir.

**A tabela `zorvin_scripts_aplicados` nasce com RLS ligada e SEM política** — só
a ponte (`service_role`) a alcança. É a armadilha nº 5 aplicada na origem. O
painel não a lê: ele pergunta à ponte (`GET /scripts/estado`, ver "Ligar no
escritório", logo abaixo).

**O que isto NÃO resolve ainda:** um cliente novo, com banco vazio, continua sem
um caminho — os 37 scripts estruturais de `sql/` descrevem a história, não o
estado final, e alguns criam o que os seguintes destroem. O ponto de partida de
um banco zerado é problema separado, e ainda em aberto.

**O primeiro script que passou por aqui** é
`sql/automaticos/001-quem-entra-vira-gente.sql`: um gatilho em `auth.users` que
cria a linha de `usuarios` junto com a conta, e faz a **primeira conta do banco
nascer administradora**. Ele existe por causa da entrada sem Vantoro (ver o
CLAUDE.md do painel): sem Vantoro, ninguém escreveria `usuarios.admin`, e as
telas de administração ficariam trancadas para todo mundo — inclusive para o
dono, sem jeito de destrancar por dentro.

**O corpo inteiro dele vive dentro de um `exception when others`, e isso não é
excesso de cuidado.** No caminho COM Vantoro é a ponte que cria a conta no Auth
(`createUser`) na primeira entrada da vida de alguém; um gatilho que estoure ali
faz a criação inteira falhar, e o sintoma é "fulano não entra de jeito nenhum",
no dia em que fulano foi contratado. Falhando, ele desiste em silêncio (com
`raise warning` no log do banco) e a conta nasce assim mesmo — a situação de
antes do script, e não uma pior.

A prova 51l-bis aponta para a **pasta de verdade** e confere que tudo o que está
lá aplica num banco limpo. Vale para todo script futuro: erro de digitação em
SQL passa por revisão de código sem ninguém notar e só aparece na hora de
instalar.

**E ela conferia o começo da pasta, e não a pasta (27/10).** `pontComScripts`
volta 400 ms depois da primeira linha da rodada, e falando direto com o banco
essa linha (*"falei com o banco"*) sai antes do primeiro script. Com um ou dois
scripts, como quando a cena nasceu, isso bastava. Com 34, não:

- medido com a máquina parada: a conferência *"todos os scripts da pasta
  aplicaram sem falha"* aprovou com **2 dos 34** anotados, e a ponte foi
  derrubada no fim da cena depois do 11º. Os outros 23 nunca rodaram ali;
- com a máquina quente, a mesma cena via os 34. A cobertura dependia da sorte;
- em 26/10, na suíte inteira, o `drop table` da cena trombou com o 032
  (*"tuple concurrently updated"*) e derrubou a prova toda.

Hoje a cena espera o banco anotar todos os `.sql` da pasta, ou um falhar, e
confere pelos **nomes**. Reproduzido numa cópia, com a ponte atrasando 80 ms
por script, que é o que faz uma máquina ocupada:

| a cópia | a cena de antes | a de hoje |
|---|---|---|
| um script quebrado no fim da pasta | passava, conferindo com 5 de 35 | reprova, com o nome e o erro dele |
| a ponte parando calada depois do 10º | passava, com 10 anotados e todos certos | reprova: "10 de 34 anotados" |
| só a ponte lenta | — | passa |

E as duas partes do conserto fazem falta, medido tirando uma de cada vez: sem
a espera, a ponte lenta reprova com 4 de 34 anotados; contando linhas no lugar
dos nomes, a ponte que para calada passa. **Esperar o primeiro sinal de um
trabalho não é esperar o trabalho.**

Variável **opcional** `SCRIPTS_PASTA`, para a bancada apontar scripts de mentira
sem escrever dentro do repositório — mesma linha de `CAIXA_INTERVALO_MS`. Prova:
seção 51, que sobe um **Postgres de verdade** (a integração contínua traz um), e
**reprova se ele faltar** em vez de se pular em silêncio.

### Ligar no escritório (08/10) — o marco, a guarda, a senha e a janela

Pedido do Rodrigo: *"pode seguir com os scripts automáticos"* — parar de colar
SQL. A automação estava escrita e provada desde 14/09, e **ligá-la como estava
seria um estrago**: `zorvin_scripts_aplicados` não existe no banco do
escritório, então a primeira subida rodaria de 001 a 020 de novo. A pasta
inteira, na ordem, aguenta isso — mas não de graça (regra 5 do LEIA-ME: o 009
recria o "OUTROS" renomeado ou desativado). Entraram cinco coisas antes do
interruptor.

**O marco — `SCRIPTS_RODADOS_A_MAO=020`.** Na primeira vez, com a tabela sem
registro nenhum, a ponte anota de 001 a 020 com `origem = 'a_mao'` **sem rodar
nenhum** — numa transação, porque metade do marco anotada faria a subida
seguinte achar que há histórico e rodar a outra metade. Três cuidados:

- o número vai **como no nome do arquivo**. "02" lido como número seria o 002, e
  a ponte rodaria de novo de 003 a 020 achando que obedecia: valor que não é o
  número de um arquivo da pasta é recusado, e **nada** roda;
- **só vale na primeira vez**. Com histórico ele é ignorado, e o log diz que a
  variável pode sair da Render: trocar o número depois não pode pular calado um
  script que nunca rodou;
- **"0" quer dizer nenhum** — para quem montou o Zorvin pelos scripts de `sql/`.

**A guarda.** Sem registro e sem o marco, num banco que já tem `conversas`, a
ponte **não aplica nada** e diz o que falta. Esquecer a variável não pode ser o
jeito de rodar os vinte de novo. Banco sem o Zorvin (um cliente novo, a bancada,
a 51l-bis) segue como sempre seguiu.

**A senha à parte (`DATABASE_PASSWORD`).** O endereço da Supabase vem com
`[YOUR-PASSWORD]`, e trocar à mão tem uma armadilha que ninguém vê: senha com
`@`, `#`, `/` ou `?` precisa ir **codificada** dentro de um endereço, e crua ela
o parte no lugar errado — o banco diz "senha errada" para a senha certa. A ponte
agora **lê o endereço ela mesma** e passa cada pedaço ao `pg` como valor: quem
separa a senha do servidor é o **último** `@`. A senha crua dentro do endereço
também serve; à parte é o recomendado.

**As frases de quem não é do ramo.** Senha errada (*"é a senha do BANCO, e não a
de entrar no site"*), usuário sem o código do projeto (`Tenant or user not
found`), endereço DIRETO (só IPv6), servidor que não existe, banco que não
existe — cada um vira a frase do que mudar, com o motivo técnico à parte. O
pooler de **transação** (porta 6543) é **recusado antes de tentar**: nele a
trava de sessão se soltaria, e ele "funcionaria" — por isso mesmo não pode ser
tentado. **Nenhuma frase repete o endereço**: ele tem a senha dentro.

**Tentar de novo sozinha** — só no que passa sozinho: a trava presa por outra
ponte (numa publicação há duas vivas, e a que desiste é a que FICA no ar) e o
banco que não respondeu. A espera dobra de 30s até 10 min. **Senha errada não
insiste:** a Supabase bloqueia o endereço de quem erra a senha muitas vezes
seguidas, e insistir trocaria um aviso por um bloqueio.

**A janela do painel — `GET /scripts/estado`**, só para quem administra (`admin`
E `ativo`; a conferência de quem pede falhando vira 502 com a frase, e não "você
não administra"). Devolve a situação (`desligado`, `rodando`, `em_dia`,
`pendentes`, `falhou`, `mudou`, `sem_marco`, `marco_invalido`, `nao_conectou`,
`outra_ponte`, `sem_pg`), a frase, o detalhe técnico, o que entrou nesta subida,
a próxima tentativa e a lista do que está anotado no banco. **Por uma rota da
ponte, e não por `zorvin_saude()`** como estava escrito aqui: os defeitos mais
prováveis — senha, endereço — acontecem antes de a ponte chegar ao banco, e o
banco não tem como contar o que nunca chegou a ele. **O desfecho só vai para a
janela depois de a tabela ser relida**: publicado antes, "em dia" sairia ao lado
da lista de antes da rodada, sem o script que acabou de entrar.

**A conferência de cada script fica guardada** (`conferencia`, jsonb, a coluna
nova ao lado de `origem`): é a última linha dele, o `select` que respondia "deu
certo?" no editor da Supabase. Agora ninguém vê o script rodar, então a ponte
guarda a resposta e marca `false`, "NÃO…" e "rode o script…" — a convenção desta
pasta, escrita no LEIA-ME. Contagem e nome não pesam.

**E `SCRIPTS_AUTOMATICOS` escrito errado** ("aplica") vale como `conferir`, que
é o seguro — e a frase diz que foi isso, em vez de deixar a pessoa achando que
ligou.

Prova: seção 51, de 51m a 51z, mais 51h e 51i conferindo a janela — a seção foi
a **94 conferências**, com **21 sabotagens e 21 pegas**, todas limpas (nenhuma
"pegou" estourando a prova). Duas lições da bancada: o papel do banco com a
senha cheia de símbolos é **sorteado por rodada** — papel é do servidor inteiro,
e com nome fixo as sabotagens em paralelo brigavam pelo mesmo `alter role` e a
prova estourava com *"tuple concurrently updated"*, falando de outro assunto; e
a primeira rodada de sabotagens reprovou, de passagem, uma cena que a sabotagem
nem tocava (51w) — era um descompasso de verdade: a próxima tentativa era
apagada DEPOIS de a rodada voltar, e quem perguntasse no meio lia "em dia" ao
lado de uma tentativa marcada. Hoje ela se apaga no começo da rodada. Uma variável
própria para a bancada: `SCRIPTS_TENTAR_DE_NOVO_MS` (a primeira espera).

### Ligado em produção (08/10) — e o marco que eu ia dar errado

**Antes de pôr o marco, ele foi MEDIDO.** Eu vinha afirmando que de 001 a 020
tinham sido colados à mão — e uma consulta só de leitura, que procura no banco
o que cada script deixa (uma coluna, uma tabela, uma função, o gatilho),
respondeu que **o 001 e o 002 nunca tinham sido colados**. Os dois nasceram em
14/09 para quem compra sem Vantoro, e nenhum pedido de SQL ao Rodrigo os
incluiu. Com `SCRIPTS_RODADOS_A_MAO=020` sem a conferência, os dois ficariam
anotados como aplicados sem estar no banco — e nunca mais rodariam, calados.

**Os dois foram colados à mão antes do marco**, num bloco só com a conferência
no fim (dois `true`). No escritório eles não mudam nada para a equipe: o 002 é
uma coluna que só o caminho sem Vantoro usa, e o gatilho do 001 cria a linha
de `usuarios` que a entrada com Vantoro sobrescreve logo depois — conferido no
código (`upsert(..., { onConflict: 'id' })` em `/auth/login`) e num Postgres
de teste, rodando o bloco duas vezes.

Depois, na Render: `DATABASE_URL` (Session pooler, com `[YOUR-PASSWORD]`),
`DATABASE_PASSWORD`, `SCRIPTS_RODADOS_A_MAO=020` e `SCRIPTS_AUTOMATICOS=aplicar`.
A primeira subida, às 15:53, disse na aba do painel: **"Em dia"** e **"20
scripts colados à mão antes de a ponte aplicar sozinha (001 a 020)"**.
`SCRIPTS_RODADOS_A_MAO` ficou na Render: com histórico ela é ignorada.

**A régua que fica: o marco é uma afirmação sobre o banco, e afirmação sobre o
banco se MEDE antes de virar configuração.** A consulta custou uma colada; o
palpite custaria dois scripts sumidos sem nenhum aviso — a armadilha nº 2 com
outra roupa, no lugar onde ninguém olharia de novo.

## A instalação do zero (03/12)

Pedido do Rodrigo: *"Chegou a hora de preparar o Zorvin para também ser
comercializado, sem perder todo o trabalho que já foi desenvolvido … Dá para
fazermos isso sem comprometer os dados?"* Decidido com ele: **cada cliente tem
a sua instalação** (o seu projeto da Supabase, a sua ponte e o seu painel na
Render, a sua instância da Uazapi), com o mesmo código; o banco do escritório
não é dividido nem tocado. **O primeiro passo é o banco do zero**, e quem
instala é ele, com a ajuda de uma sessão nova do Claude Code por cliente.

**O que faltava:** um banco vazio não virava Zorvin. Os 55 scripts de `sql/`
são a história do escritório, e partes do banco foram feitas à mão (o gatilho
da prévia e das não lidas, colunas como `arquivada`).

**`sql/instalacao/000-o-zorvin-do-zero.sql`** é a estrutura do banco do
escritório **lida do catálogo** (`a-estrutura-do-banco.sql`, só leitura, pelo
token da Supabase só de leitura) e montada por `montar.mjs`, mais as sementes
genéricas (`as-sementes.sql`): as palavras da casa, um manual do Quazar para
"a empresa", os quatro assuntos que o próprio Zorvin usa (DÚVIDAS TRATADAS,
PROPAGANDA, SEM RETORNO DO CLIENTE e OUTROS) e os feriados nacionais até 2028.
**Nenhuma linha de dado do escritório.** Ficam de fora a tabela de controle
dos scripts (a ponte a cria antes) e o privilégio MAINTAIN (do Postgres 17;
ninguém do painel faz manutenção de tabela).

**Conferido em 03/12, num Postgres 16 com o que a Supabase traz:** a estrutura
montada, lida pela mesma consulta, é **igual** à do escritório nas 1.134 peças;
as 106 funções passam com a conferência do corpo ligada; a primeira conta nasce
administradora e a segunda não; a mensagem do cliente cai em "Novos" com
protocolo, não lida e na fila de espera; e as abas, a busca e a regra de quem
administra respondem no papel de quem entrou.

**A ponte** (`instalarDoZero`, em `rodarOsScripts`): com
`SCRIPTS_AUTOMATICOS=aplicar` e `INSTALAR_DO_ZERO=sim`, num banco **sem**
`conversas` e sem registro de script, roda o script numa transação só, anota
a instalação e os automáticos até o `inclui-ate` com `origem = 'instalacao'`,
e segue a rodada de sempre (os de número maior rodam por cima). Num banco com
o Zorvin, diz que a variável pode sair e não faz nada; no modo `conferir`, só
diz. **O próprio script estoura se `conversas` existir**, a terceira trava.
A janela de scripts ganhou `instalacao` (`inclui_ate`, `anotados`).

**Regenerar** quando houver muitos automáticos depois do `inclui-ate` (ver o
LEIA-ME da pasta). Não é obrigatório: os novos rodam por cima da instalação.

Prova: seção 51-inst (a instalação num banco vazio, a ponte subindo de novo, o
banco que já tem o Zorvin, sem a variável, o modo conferir e a instalação que
quebra no meio).

**O que vem depois, na ordem combinada:** ~~os textos e o Quazar sem o jeito de
advocacia~~ (feito: ver "O ramo da instalação (script 083, 03/12)", logo
abaixo), ~~as funções só do escritório desligadas por padrão~~ (feito: ver "A
faxina só onde se escolhe (script 084, 03/12)"), e ~~o passo a passo de
instalação de um cliente~~ (feito: `INSTALAR-UM-CLIENTE.md`, na raiz deste
repositório, 03/12). Ele diz o que o Rodrigo faz em cada site (a Supabase, a
ponte e o painel na Render, a primeira conta, a Uazapi), as variáveis de cada
serviço, o que a sessão do Claude confere pelo conector do cliente, e o que
ainda vai pelo conector por falta de tela (o telefone e o token dele, o nome da
empresa, a chave da faxina). **Ao mudar uma variável de ambiente ou um passo da
instalação, mude o guia junto.** **Desde 29/12 o guia diz: a Render
de cada cliente é sempre no plano gratuito, numa conta só dele (a ponte e o
painel), com a ponte mantida acordada pelo cron-job.org a cada 10 minutos**
(o passo 2b). Pedido do Rodrigo: *"a Render tem que ser sempre o plano
gratuito, e usamos aquele esquema de manter o servidor sempre acordado"*. A
conta é por cliente porque uma ponte acordada gasta umas 744 das 750 horas do
mês. A ponte do escritório é outro caso: ver "A ponte dorme à noite". Duas variáveis que faltavam nas listas e o
guia diz: `VITE_BRIDGE_URL` no painel (sem ela, nada do painel fala com a
ponte) e `PAINEL_ORIGEM` na ponte (opcional).

**O que já vem ligado num cliente novo (30/12).** Pedido do Rodrigo: sem o botão
de ligação (*"não é uma função que vamos comercializar"*), a transcrição já
funcionando, o Quazar sem responder sozinho, e o "Sugerir resposta" e o
"Melhorar o texto" funcionando. Nada mudou no `index.js`: a transcrição e o
Quazar já nascem ligados quando a ponte tem `GROQ_API_KEY` e `ANTHROPIC_API_KEY`,
e o guia passou a pedir as duas na instalação (eram opcionais); as respostas
automáticas já nascem desligadas no banco, e o guia ganhou a conferência. O
telefone some por uma variável do painel (`VITE_LIGACOES=desligado`), que o
escritório e a UNG não têm. O guia também passou a mandar desligar o cadastro
aberto da Supabase.

**A marca NÃO muda, e é decisão do Rodrigo (03/12):** *"A marca sempre será
Ropelimi Zorvin, porque é o nome do sistema. Assim como Quazar, que não deve
mudar o nome."* Não proponha marca configurável: todo cliente usa o Ropelimi
Zorvin e o Quazar. O que muda por cliente é o que eles dizem, e não o nome.

## O ramo da instalação (script 083, 03/12)

Pedido do Rodrigo: *"Sim, comece pela opção 1, sendo que ao invés de
'advogado' poderia mudar para um padrão do tipo 'usuário' ou 'telefone'."* Os
textos e o Quazar sem o jeito de advocacia numa instalação nova, e o
escritório como está.

`sql/automaticos/083-o-ramo-da-instalacao.sql`:

| peça | o quê |
|---|---|
| `zorvin_copiloto.ramo` | `advocacia` ou `geral` (padrão `geral`) |
| na rodada que cria a coluna | o banco montado pela instalação do zero (`origem = 'instalacao'` em `zorvin_scripts_aplicados`) fica `geral`; qualquer outro (o do escritório) fica `advocacia` |
| as palavras da casa (003) | na instalação do zero, as de fábrica ("advogado") viram "telefone"; a palavra que alguém já trocou fica |
| rodar de novo | não muda o ramo nem as palavras (regra 5) |

**As regras do Quazar continuam escritas UMA vez, para o escritório.** No ramo
`geral`, `noRamo` (no `index.js`, chamado em `pedirAoClaude`, por onde passa
todo pedido à IA) faz duas coisas, na hora:

1. **troca frases conhecidas** (`TROCAS_DO_RAMO_GERAL`, na ordem): "um
   escritório de advocacia" vira "uma empresa", "juridiquês" vira "termos
   técnicos", "orientação jurídica… honorários" vira "orientação técnica…
   preço", "Não invente número de processo…" vira "Não invente número de
   pedido, valor, data, prazo nem nome", "o escritório" vira "a empresa", com a
   concordância ("a empresa está aberta");
2. **tira as linhas** que ainda falam de processo, andamento, intimação, juiz,
   tribunal, subsídio, LegalMail, gov.br, Serasa, audiência, advocacia ou
   honorários (`LINHA_DO_RAMO_ADVOCACIA`), e duas seções inteiras
   (`SECOES_DO_RAMO_ADVOCACIA`): o caso do cliente (Vantoro) e quem não tem
   cadastro (sem o Vantoro, o Quazar pediria o CPF de todo cliente novo à
   toa). Sem deixar linha em branco a mais.

- **Só o que a ponte escreveu muda**: o que está dentro das etiquetas do
  pedido (a conversa, os exemplos, o manual, as rápidas, as lições, as notas, o
  caso) é do cliente e da equipe, e passa como veio. O manual de uma escola que
  diga "processo de matrícula" continua dizendo.
- **No ramo `advocacia`, `noRamo` devolve o texto sem tocar**: o escritório
  recebe as regras byte a byte como antes, e o cache também.
- **O ramo é lido de `zorvin_copiloto`** no máximo de 5 em 5 minutos
  (`ramoDoZorvin`). Sem a coluna (um banco antes do 083), `advocacia`: a ordem
  da publicação não muda nada no escritório. A leitura que falha fica com o que
  já se sabia, ou `advocacia`.
- **Sem o Vantoro, o pedido não leva o bloco `<caso>`** (`casoNoVantoro`
  devolve `semVantoro`): antes ele dizia "o caso NÃO foi lido (o Zorvin não está
  ligado ao Vantoro)" a cada pedido. Vale nos dois ramos; o escritório tem o
  Vantoro, e nada muda para ele.
- **Trocar o ramo** é pelo conector (`update zorvin_copiloto set ramo = …`);
  não há tela, e é decisão: é coisa de instalação.

**Fica de fora, e é decisão:** a descrição dos campos do formato da resposta
(o `output_config` de algumas rotas) não passa pela troca, e a leitura das
respostas aos avisos de audiência só existe com o Vantoro.

Prova: seção 164 (o 083 num Postgres de verdade, e a ponte: no ramo `geral` as
regras da sugestão e do resumo sem processo, juiz, gov.br nem escritório, as
regras gerais de pé, o manual, as lições e a conversa como vieram; sem o ramo,
o pedido igual ao do ramo `advocacia`).

## A faxina só onde se escolhe (script 084, 03/12)

Pedido do Rodrigo, a segunda parte do plano de venda: as funções que são só do
jeito do escritório nascem desligadas numa instalação nova.

**Medido nas rotinas da ponte em 03/12:** quase todas já nascem desligadas numa
instalação nova, sem mudar nada:

| rotina | numa instalação nova |
|---|---|
| avisos de audiência, etiquetas, quem pede atenção, a identificação pelo CPF, o caso do cliente | só com o Vantoro (`VANTORO_API_URL`) |
| resposta fora do horário, distribuição, Quazar à noite, de dia e em quem espera, a retomada | uma chave por departamento ou telefone, que nasce desligada (as sementes do escritório não rodam numa instalação do zero) |
| funil pela IA, acompanhamento por etapa | uma chave por funil ou regras que ninguém escreveu |
| transcrição, aprender com as conversas | servem a qualquer empresa, e ficam |
| **a faxina do Quazar (064)** | **ligava sozinha**, e finalizava as conversas paradas há 7 dias |

`sql/automaticos/084-a-faxina-so-onde-se-escolhe.sql` cria
`zorvin_copiloto.faxina` (padrão falso). Na rodada que cria a coluna, o banco da
instalação do zero (`origem = 'instalacao'`) fica desligado, e qualquer outro (o
do escritório) **ligado, como está**. Rodar de novo não muda a chave (regra 5).

- **A ponte lê a chave antes de cada volta** (`configDaInstalacao`, a mesma
  leitura do ramo, de 5 em 5 minutos): desligada, a faxina não pergunta nada ao
  banco, nada é finalizado sozinho, e o log diz uma vez.
- **Sem a coluna (um banco antes do 084), a faxina roda**: a ordem da publicação
  não muda nada no escritório. A leitura que falha fica com o de fábrica (ligada).
- **Ligar numa instalação** é pelo conector:
  `update zorvin_copiloto set faxina = true where true`. `FAXINA=desligada`
  continua desligando em qualquer banco.

Prova: seção 165 (o 084 num Postgres de verdade, e a ponte: desligada, nenhuma
pergunta ao banco e uma linha no log; ligada e sem a coluna, roda).

## A captação de alunos — o sistema da UNG (script 088, 08/12)

O primeiro cliente do Zorvin fora do escritório é a **UNG Itaquá**, com o
Concurso de Bolsas. O sistema dela (repositório `caiooliveirabit/concurso-bolsas-ung`,
na Render da UNG) já calcula a bolsa e escreve a mensagem de cada aluno, e tem
uma porta de integração (`server/integracao.js`): `GET /api/integracao/v1/alunos?situacao=pendente`
e `POST /api/integracao/v1/alunos/:id/envio` (`enviada`, `falhou`, `respondeu`,
`sair`), com `Authorization: Bearer <token>` (criado por um administrador de lá,
prefixo `cbu_`; 120 pedidos por minuto). Decidido com o Rodrigo: a mensagem sai
**sozinha, sem aprovação**, por **um telefone só**, e o **Quazar responde** o
aluno (o Quazar de dia valendo, 072). É a régua dos avisos de audiência, com
outro sistema do outro lado.

**Só liga com `CAPTACAO_API_URL` e `CAPTACAO_API_TOKEN`.** No escritório nada
disto roda. As outras variáveis (opcionais): `CAPTACAO_TELEFONE` (sem ela, o
único telefone ativo; com mais de um ativo e sem ela, nada sai, e o log diz),
`CAPTACAO_POR_HORA` (30), `CAPTACAO_DE`/`CAPTACAO_ATE` (8 e 20, Brasília, de
segunda a sábado), `CAPTACAO_DOMINGO`, e, para a bancada, `CAPTACAO_INTERVALO_MS`
(5 min), `CAPTACAO_PRIMEIRA_MS` (1 min), `CAPTACAO_RESPOSTAS_MS` (30 s),
`CAPTACAO_REENVIO_MS` (30 min) e `CAPTACAO_CATALOGO_MS` (15 min), `CAPTACAO_POR_DIA` (sem teto) e `CAPTACAO_ESPACO_MS` (o espaço entre duas mensagens; sem ela, sorteado). `CAPTACAO_UNG_LIBERADOS` (padrão `1,2`): os status da UNG que ainda recebem a mensagem.

| peça | o quê |
|---|---|
| `zorvin_captacao` (088) | uma linha por aluno: o id de lá, o contato, a conversa, o item da fila, os `dados` como o sistema mandou, a situação (`na_fila`, `enviada`, `falhou`, `respondeu`, `saiu`) e o que o sistema de lá já ouviu (`informado`). Só a ponte alcança |
| `fila_envio.captacao_aluno_id` (088) | a mensagem da captação: entra na conversa como **automática** (037) e sai sem `readchat`. O aluno continua em "Novos", e o Quazar de dia responde quando ele escrever |
| `buscarAlunosDaCaptacao` | de 5 em 5 minutos: confere a fila, conta o que mudou, e, no horário, com a linha de pé (070) e abaixo do teto da hora, pede os pendentes e põe na fila quem ainda não foi |
| `conferirRespostasDaCaptacao` | de 30 em 30 segundos: a primeira mensagem do aluno depois do envio vira `respondeu` (com o texto, até 500); a frase de quem pede para sair vira `sair`, a conversa é **arquivada** (o Quazar sai dela) e fica uma nota do Quazar |
| `casoDaCaptacao` | sem Vantoro, os dados do aluno (cursos, turno, nota, a bolsa com os valores, a mensagem que ele recebeu) vão no `<caso>` do Quazar, nos quatro caminhos (sugestão, dia, noite, quem espera) |
| o catálogo de cursos (09/12) | `GET /cursos` do sistema da UNG (os 49 cursos, presencial, semi e EAD, com valores, duração, diferenciais e o resumo de cada um) vai no `<caso>` de **todo** contato, do Concurso ou não, como "CATÁLOGO DE CURSOS E VALORES DA UNG" (`catalogoDaCaptacao`, `textoDoCatalogo`). Guardado 15 minutos (`CAPTACAO_CATALOGO_MS`); falhando, fica o último que deu certo, e a próxima tentativa espera um minuto. O manual diz que o catálogo vale mais que as tabelas dele |

- **A Ficha do contato (09/12)**: pedido do Rodrigo, *"para UNG, o que seria a "Ficha no Vantoro", crie uma "Ficha do contato" … puxando da integração com o sistema da UNG"*. `GET /captacao/ficha?conversa_id=` (com login) lê a conversa como quem pediu (a regra de acesso vale) e acha o aluno pela captação (`zorvin_captacao.aluno_id`) ou, sem ela, pelo telefone (o DDD e os 8 últimos dígitos, `chaveDoZap`: com ou sem o nono dígito) na lista `situacao=todas` do sistema da UNG, guardada 5 minutos (`FICHA_DA_UNG_MS`). Devolve o nome, o WhatsApp, os cursos, o turno, a nota, a bolsa, a mensagem, a situação do envio e o status da UNG (`fichaDoAluno`). Com o sistema da UNG fora do ar, vale o que a captação guardou (`de: 'guardado'`, com `aviso`); quem não é aluno ganha `aluno: null`, e o grupo também. `/vantoro/status` diz `captacao: true` quando a captação está ligada, e é por ali que o painel mostra a ficha.
- **Quem a UNG já atendeu não recebe (09/12)**: o aluno traz o status da UNG (`ung.codigo`: 1 · mandou mensagem e a UNG não respondeu; 2 · recebeu informações e não respondeu; 3 · sem interesse; 4 · matriculado; 5 · não tem prova). Pedido do Rodrigo: *"podem ser enviadas para quem a UNG enviou mensagem mas o contato não respondeu"*. Recebem só os sem status e os de `CAPTACAO_UNG_LIBERADOS` (padrão 1 e 2), conferido pela ponte em cada aluno (`ungLibera`), venha ele da lista dos pendentes ou da dos já atendidos (`/alunos?situacao=ung`, pedida quando a lista libera algum código além do 1, porque o sistema da UNG põe o status 2 nela). A lista dos atendidos que falha não segura os pendentes. O sistema da UNG mostra o status 2 como "não enviar" enquanto `L.UNG_LIBERADOS` lá for `[1]`: quem muda é a equipe da UNG.
- **O nome do contato é o da ficha (15/12)**: pedido do Rodrigo, com a foto de uma conversa em que o alto dizia "Ester" (o perfil do WhatsApp) e a ficha "Ana Ester Teixeira dos Santos". O nome do aluno vai para `contatos.nome_zorvin` (`nomearPelaFicha`), **só quando ele está vazio** (o nome que a equipe deu à mão fica), por três caminhos: o aluno posto na fila, a Ficha do contato aberta, e uma rodada de 15 em 15 minutos que passa pelos contatos sem nome e casa o telefone com a lista da UNG (`nomearContatosPelaUng`; `CAPTACAO_NOMES_MS` e `CAPTACAO_NOMES_PRIMEIRA_MS` para a bancada). Para o nome sair como na ficha, e não em maiúsculas (076), o **script 096** criou `zorvin_palavras.nome_em_maiusculas` (padrão verdadeiro: o escritório não muda); na UNG ela é falsa, pelo conector. Prova: 169j-bis e seção 179.
- **A primeira mensagem escrita no Zorvin (16/12)**: pedido do Rodrigo, *"Faça o Zorvin usar um texto próprio na UNG"*, para a primeira mensagem pedir uma resposta fácil e o WhatsApp não bloquear o número. O **script 097** criou `zorvin_captacao_ritmo.mensagem` (até 1000 caracteres; nulo = vale a mensagem do sistema da UNG, como antes), lida a cada rodada (`primeiraMensagemDoAluno`): `{nome}` vira o primeiro nome do aluno, arrumado, e sem nome "Oi, {nome}!" vira "Oi!". O texto que sai fica guardado como "a mensagem que o aluno recebeu" (`dados.mensagem.texto`), que é o que o Quazar lê no caso. Trocar o texto é uma linha de SQL pelo conector. Prova: 169l.
- **O Quazar não repete o nome (15/12)**: o mesmo relato mostrava "Ana" em toda mensagem. `regraDoNome` (a noite, o dia, quem espera) e as regras do "Sugerir resposta" dizem: o nome no máximo uma vez, no cumprimento da primeira mensagem, e escrita simples, como uma pessoa no WhatsApp. Vale para o escritório também.
- **Uma vez por aluno**: a linha de `zorvin_captacao` é reservada antes da fila
  (`upsert` com `ignoreDuplicates` pela chave do aluno). O que falhou volta a ser
  tentado depois de 30 minutos, até três vezes; a reserva sem fila sai.
- **Quem pede para sair** (`pareceQuererSair`): a frase explícita ("não quero
  mais receber", "pare de me mandar", "me tire da lista", "descadastrar") ou a
  palavra sozinha ("pare", "sair", "stop", "cancelar", "não quero", "não tenho
  interesse"). "Vou sair do trabalho às 18h" não conta.
- **O sistema de lá que recusa** (400, 404) é anotado como ouvido, e não se
  insiste; o que não responde é tentado na rodada seguinte.
- **O manual do Quazar cabe 40 mil caracteres** (eram 8 mil; o da UNG não
  cabia): a regra do banco (088, `zorvin_copiloto_instrucoes_teto`) e a leitura
  da ponte. O painel tem o teto dele (`ManualDoCopiloto.jsx`).
- **Começar devagar**: um número novo mandando muitas mensagens a quem não o tem
  na agenda pode ser bloqueado pelo WhatsApp.

### O ritmo da captação, depois do bloqueio (script 090, 09/12)

Em 09/12 o WhatsApp bloqueou por 24 horas o número da UNG para aparelhos
conectados (o Zorvin), às 16h05 de Brasília, depois de ~70 primeiras mensagens
do Concurso num dia só, de um número novo, para gente que não o tinha salvo.
Pedido do Rodrigo: recomendações para não repetir, e "pode trabalhar nelas".

**E a ponte não parou depois do bloqueio**: perguntava ao banco se a linha
tinha caído com o argumento errado (`p_telefone`, e a função do 070 é
`p_advogado`), a pergunta falhava calada, e 42 mensagens foram para a fila
de um número desconectado. Corrigido.

| peça | o quê |
|---|---|
| `zorvin_captacao_ritmo` (090) | uma linha só: `ligada` (falsa pausa o envio; as respostas continuam), `por_hora`, `por_dia` e `aquecer_desde`. Mudar o ritmo é uma linha de SQL, sem publicar nada. Sem linha, vale o das variáveis. Só a ponte alcança |
| o aquecimento | do 1º ao 3º dia, até 20 por dia; do 4º ao 7º, 40; do 8º ao 14º, 60; depois, o `por_dia`. Antes do primeiro dia, nada sai |
| o teto do dia | `por_dia` do ritmo, ou `CAPTACAO_POR_DIA` (sem ela, sem teto), contado no dia de Brasília |
| uma por vez | uma mensagem por rodada, com um espaço sorteado desde a última (a hora dividida pelo teto, de 60% a 140%); `CAPTACAO_ESPACO_MS` fixa o espaço (a bancada usa 0) |
| quem não tem WhatsApp | não é tentado de novo |
| quem falhou pela linha caída | volta à fila assim que a linha volta, sem esperar os 30 minutos e sem contar tentativa |

**Na UNG, o ritmo foi escrito pelo conector**: aquecimento a partir do dia
do desbloqueio, com 10 por hora. O resto das recomendações (um número só
para o envio, a primeira mensagem com uma pergunta e sem link, o perfil
completo) é da UNG, e foi dito ao Rodrigo.

**E quem não tem WhatsApp era tentado três vezes (18/12).** A leitura dos
alunos já vistos não pedia a coluna `erro`, e a conferência de quem não tem
WhatsApp (e a de quem falhou pela linha caída) nunca via o motivo: o aluno sem
WhatsApp ia de novo à fila depois de 30 minutos, até três vezes, gastando vagas
do limite do dia (12 tentativas em 4 alunos), e os 11 que falharam no bloqueio
de 09/12 não voltavam à fila quando a linha voltou. Hoje a leitura pede o
`erro`. A bancada escondia o defeito (devolvia a linha inteira): `zorvin_captacao`
entrou em `COM_PROJECAO`.

Prova: seção 169, cenas 169k (a linha caída perguntada com `p_advogado`, a
pausa, o aquecimento de hoje e o de amanhã, o teto do dia, uma por vez, quem
não tem WhatsApp e quem falhou pela linha). As sabotagens do argumento
errado e da volta de quem não tem WhatsApp são pegas.

**Fica para a fase 2, e é decisão:** a passagem para a "Célula" com a nota
"PRONTO PARA A CÉLULA" (o Quazar parando), as situações do aluno (Qualificado,
Documentos, Boleto enviado, Matriculado…) e as mensagens de acompanhamento (no
dia seguinte, em 3 e 7 dias, e de 15 em 15).

Prova: seção 169, com um sistema da UNG de mentira (o token, a lista dos
pendentes, a fila uma vez só, sem `readchat`, automática, "enviada" com a hora,
"respondeu" com o texto, "sair" com a conversa arquivada e a nota, a frase comum
que não é sair, "falhou" com o motivo, o teto por hora, o horário, sem o token,
e o "Sugerir resposta" lendo os dados do aluno; 169i: os status 1 e 2 recebem, o 3, o 4 e o 5 não, nem o 4 vindo entre os pendentes; 169j: a Ficha do contato (pelo telefone sem o nono dígito, pelo que a captação guardou, o contato que não é aluno, sem login, a lista guardada); 169h: o catálogo de cursos no caso de quem é e de quem não é do Concurso, guardado, e o último que deu certo quando o sistema da UNG falha). As sabotagens do `readchat` e
da marca de automática são pegas.

## O follow-up do Quazar para o subsídio (script 091, 10/12)

Pedido do Rodrigo: para os clientes com tarefa de **subsídio** aberta no
Vantoro, o Quazar puxa a conversa sozinho e pede o que a tarefa pede; sem
resposta em 12 horas, manda um lembrete; só de segunda a sexta, das 9h às 18h
de Brasília, fora dos feriados; até 3 mensagens, e para. Cada mensagem conta
como tentativa de contato no Vantoro. E: *"ele precisa interpretar bem o que
foi pedido … de forma amigável e usando técnicas de persuasão … mostrando uma
vantagem para ele, e falar tudo isso de forma humanizada."* E, sobre bloqueio:
*"os nossos telefones do escritório já são todos quentes, inclusive o final
1932 que é do SAC"* — não há aquecimento, mas valem as boas práticas.

| peça | o quê |
|---|---|
| `fila_envio.quazar_subsidio`, `mensagens.quazar_subsidio` | a marca da mensagem do follow-up (entra também `pelo_quazar` e `automatica`: não tira o cliente da fila de espera nem muda a aba). Entram antes da guarda do script |
| `zorvin_quazar_subsidio` | o registro (`pensando`, `na_fila`, `saiu`, `nao_saiu`, `calada`, `parou`), uma reserva por cliente. Só a ponte alcança |
| `zorvin_quazar_subsidio_pendentes(limite, por_hora, horas, maximo, agora, por_dia)` | quem o Quazar procura agora (`p_agora` é só da prova). Só a ponte chama |
| `zorvin_quazar_subsidio_confirmar()` | a mensagem que saiu ou não, e a reserva presa (10 min) |
| `zorvin_mensagens_da_equipe` | a do 074, mais a mensagem do follow-up, com `quem` = 'Quazar' e `quazar_subsidio: true`; no mesmo dia, a de gente vence. **Versão de referência** (regra 5) |
| `quazarFollowupDoSubsidio`, no `index.js` | a rodada, de minuto em minuto |

**Quem o Quazar procura** (o banco decide): o contato com conversa marcada com
a etiqueta automática de um subsídio (075), num departamento em que o Quazar
responde (069), linha ativa e de pé (070), sem grupo nem arquivada; **que já
escreveu ao escritório alguma vez**; que **não pediu para parar** de receber
mensagens (180 dias); que **não está esperando** a equipe (a nossa última
mensagem é mais nova que a dele; o aviso automático de audiência não conta);
com a nossa última mensagem há 12 horas ou mais; sem nada saindo na fila. Até
3 mensagens desde a última do cliente; passadas as 12 horas da terceira, a
ação é **parar**: uma nota interna do Quazar para a equipe, uma vez. A conta
recomeça quando o cliente escreve. Calado há menos de 24 horas, ou com a que
não saiu há menos de 1 hora, espera.

**Sem adivinhar:** a mensagem só sai com o caso do Vantoro lido e uma tarefa de
subsídio nele. A IA lê "o que a tarefa pede" e a determinação, pede só o que
falta, mostra a vantagem para o cliente ("para o seu processo seguir"), facilita
(foto aqui mesmo), termina com um pedido fácil, sem pressão, sem prometer
prazo, valor ou resultado, sem o código de confirmação. Os lembretes são mais
curtos e mudam o ângulo.

**Como alguém do escritório, e não como assistente virtual (10/12).** Pedido do
Rodrigo: *"não é para o Quazar se apresentar como assistente virtual, tem apenas
que ser algo como 'oi, aqui é do escritório Canaverde & Aguiar. Referente ao seu
processo contra o (nome do Réu)…'"*, e sem a oferta de falar com a equipe, *"a
ideia é que o cliente já se sinta falando com um humano"*. A primeira mensagem
diz o nome do escritório (`zorvin_copiloto.nome_do_escritorio`) e chama o
processo **pelo assunto dele, lido no caso** (o tipo da ação, a tarefa e a
determinação): "o seu processo para limpar o seu nome" no limpa nome (a
maioria), "o seu processo do golpe bancário" no golpe, e assim por diante. Sem
o assunto claro, "o seu processo". Pedido do Rodrigo no mesmo dia, depois de
uma primeira versão que dizia limpa nome sempre: *"Nem todos são de limpa nome
… Faça o Quazar usar sua inteligência … Se for necessário falar o nome do réu
também, pode ser falado."* A parte contrária pode ser dita quando ajuda o
cliente a saber de qual processo se trata; o número, nunca. Nenhuma diz
assistente virtual, robô, IA nem Quazar, nenhuma oferece outra pessoa, e
nenhuma inventa nome de atendente. **Só se o cliente perguntar diretamente** se
é robô ou com quem fala, ele não esconde (a régua do dia, 25/11). Na conversa e
no Vantoro, a equipe continua vendo que foi o Quazar.

**Dinheiro nunca, e a equipe primeiro (10/12).** No primeiro dia, das 61
mensagens que saíram, 6 falaram de custas (todas de "Subsídio condenação": o
Quazar perguntou a um cliente se ele já tinha recebido "a guia das custas"), e
uma foi para um cliente cuja conversa a equipe tinha encerrado na véspera com
um "eu que agradeço". Relato do Dr. Jorge e do Dr. Max, e o pedido do Rodrigo:
*"precisa ler as conversas, saber interpretar o que foi pedido. E não pode
falar sobre custas, falar sobre valores, etc."*

- **a tarefa de subsídio que fala de dinheiro** (custas, condenação, guia,
  boleto, pagamento, depósito, preparo, honorários, multa, valor, taxa: o
  título, o que ela pede e a determinação, `DINHEIRO_NA_TAREFA`,
  `subsidioDeDinheiro`, `caso.subsidiosDeDinheiro`) **deixa o cliente calado**,
  sem chamar a IA: é da equipe. Pegar a mais é o erro barato;
- **a mensagem que a IA escreveu e fala de dinheiro não sai** (a segunda
  guarda, pela mesma régua);
- **alguém da equipe (gente, nem o Quazar nem o aviso automático) falou com o
  cliente nos últimos 3 dias** (`equipeFalouComOCliente`,
  `QUAZAR_SUBSIDIO_DIAS_DA_EQUIPE`): calado, sem chamar a IA. A leitura que
  falha tenta de novo mais tarde;
- **a conversa que uma PESSOA finalizou** (o atendimento de agora com
  `finalizado_por`, e não a faxina do Quazar) **não recebe mensagem**: fica uma
  nota interna do Quazar, uma vez a cada 30 dias, dizendo que ainda existe uma
  tarefa de subsídio aberta no Vantoro e pedindo para concluí-la lá
  (`finalizadaPorUmaPessoa`, `notaDaTarefaAberta`). Pedido do Rodrigo, pelo caso
  do Dr. Jorge;
- **as regras ganharam DINHEIRO NUNCA e LEIA A CONVERSA E INTERPRETE**: não
  escrever quando a equipe já tratou do assunto, já pediu, o cliente já disse
  que não tem ou que vai mandar, ou a conversa terminou há pouco com um
  agradecimento; e, na dúvida sobre o que a tarefa pede, não escrever.

Prova: seção 172, cenas 172j (condenação, custas na determinação, guia), 172k
(a mensagem com custas), 172l (a equipe falou há 20 horas; e o lembrete do
próprio Quazar, que não conta) e 172m (a finalizada por uma pessoa: a nota,
uma vez; e a finalizada pela faxina, que segue). As guardas tiradas reprovam.

**As boas práticas contra bloqueio** (os telefones são quentes, sem
aquecimento):

- só para quem já escreveu ao escritório (tem o número), e nunca para quem
  pediu para parar;
- **uma por vez por telefone**, com um **espaço sorteado de 3 a 8 minutos**
  entre duas mensagens do mesmo telefone (memória da ponte);
- até 6 por telefone por hora e 40 por dia (dia de Brasília);
- **nenhum link** na mensagem, e nada de frase pronta: cada uma escrita para a
  pessoa, com o caso e a conversa dela;
- só no horário comercial, e nunca pela linha caída (070).

**No Vantoro** (`core/subsidios.py`): a tentativa marcada pelo follow-up é a
que vem com `quazar_subsidio: true` em `/vantoro/mensagens-da-equipe` (as
outras mensagens do Quazar continuam de fora, pelos nomes de robô).

Provas: seção 172 (a ponte, 23 conferências: a fila marcada, o pedido com a
tarefa e as regras, sem link, o lembrete, calada sem subsídio, o cliente que
escreveu no meio, parar com a nota, desligado, uma por vez por telefone) e
seção 173 (o 091 num Postgres de verdade, 31: cada régua de quem é procurado,
o horário, os tetos, parar, a confirmação, as mensagens da equipe e quem
alcança). Sabotagens pegas: sem o teto do dia; sem quem pediu para parar; sem a
mensagem de gente vencendo a do Quazar; sem a uma por vez por telefone. **Vaza
com razão:** tirar "já escreveu ao escritório" — "a nossa última é mais nova
que a dele" já exige uma mensagem dele.

## A comparação dos modelos (script 089, 09/12)

Pedido do Rodrigo: *"Pode montar a comparação dos modelos."* Antes de decidir
se o Quazar que responde quem espera (069) pode ir para o Haiku (um vigésimo do
preço do Sonnet), as duas respostas são guardadas lado a lado, para quem
administra escolher a melhor sem saber qual é qual.

- **Quando o Quazar responde quem espera**, depois de a resposta do Sonnet
  (`COPILOTO_MODELO`) estar pronta, a ponte faz o MESMO pedido (o mesmo
  sistema, o mesmo pedido, os mesmos arquivos) ao `QUAZAR_MODELO_COMPARACAO`
  (`compararOsModelos`), por fora, sem esperar. **Só a do Sonnet vai ao
  cliente**: a outra fica em `zorvin_quazar_comparacao`, com as duas, o custo de
  cada uma e a ordem sorteada (`ab` ou `ba`), para a tela mostrar sem dizer qual
  é qual;
- **a pesquisa e as ferramentas não vão** no pedido comparado; a rota no gasto
  é `responde-comparacao`;
- **a falha do modelo comparado nunca segura a resposta**: a linha guarda o
  porquê (`motivo_b`). Sem o 089, uma linha no log diz qual script falta, e a
  comparação para até reiniciar. **No log, só números**;
- **com os dois modelos iguais, ou `QUAZAR_COMPARAR=desligado`, nada é
  comparado**. `/copiloto/estado` diz `comparar`;
- **o custo**: cada resposta comparada soma o preço do Haiku (uns 5% da do
  Sonnet).

`sql/automaticos/089-a-comparacao-dos-modelos.sql`: só quem administra lê e
muda (só a `escolha` e o `comentario`, e o gatilho escreve quem escolheu e
quando); ninguém do painel cria nem apaga; quem não entrou não alcança. A tela
é do painel (Comparação dos modelos, no ⋮, para quem administra).

**A decisão é do Rodrigo, por volta de 16/12**, com o placar da tela.

Prova: seção 171 (só a do Sonnet na fila, o mesmo pedido aos dois, a linha com
os custos e sem texto no log; o modelo comparado que falha; desligada; e sem o
089).

## A conta da Nvoip guardada para a equipe (script 082, 03/12)

Pedido do Rodrigo: *"Pode fazer para guardar a senha SIP no Zorvin"*.
`sql/automaticos/082-a-linha-de-ligacao-guardada.sql` cria
`zorvin_linha_de_ligacao` (uma linha só: `wss`, `usuario`, `senha`, `dominio`,
quem mudou e quando, do gatilho). Quem administra guarda pela tela Ligações
(teste) do painel, e o telefone das conversas conecta sozinho com ela.

- **Lê quem entrou E está ativo** (`usuarios.ativo`): quem saiu do escritório
  não alcança, nem com a sessão aberta. **Grava, troca e apaga só quem
  administra** (`zorvin_admin()`). Quem não entrou não alcança nada (a herança
  é tirada antes de dar o que a tela usa).
- **A equipe lê a senha, e é decisão**: quem fala SIP com a Nvoip é o
  navegador de quem liga (JsSIP), e ele precisa dela. A ponte não usa a tabela.
- **A linha não nasce no script**: sem linha é "ninguém guardou", e o painel
  pede a conta como antes.
- **A conferência roda no papel de quem atende** (a régua 4): lê sem erro, não
  grava, e `anon` sem acesso.

Prova: seção 163, num Postgres de verdade, com a herança da Supabase.

## A equipe sem Vantoro — a mesma tela, outra fonte

`listarAtendentes` lê a lista de gente do Vantoro; `gravarAtendente` grava a
permissão lá. Para o escritório isso é o certo: é lá que o cadastro de pessoa
mora, e manter duas listas iguais é coisa que ninguém faz por muito tempo.

Quem compra o Zorvin sem ter Vantoro já **entra** (script 001) e nasce
administrador — e não tinha como cadastrar mais ninguém nem dizer o que cada
pessoa alcança. Um sistema de atendimento em **equipe** com uma pessoa só.

**O contrato com o painel não mudou, e essa é a decisão principal.** A tela
recebe a mesma forma de sempre (`zorvin`, `zorvin_telefones`,
`zorvin_so_telefones`, `zorvin_definido`) e manda os mesmos campos; só a FONTE
muda. Uma tela paralela teria de ser mantida junto com a velha e divergiria dela
na primeira mudança — e permissão é o lugar onde divergir significa alguém ver
conversa que não devia. Pelo mesmo motivo `aplicarPermissoes` não mudou uma
linha: ela recebe o mesmo objeto, montado a partir de `usuarios.acesso`.

**A chave é a própria configuração** (`VANTORO_API_URL` + `VANTORO_API_TOKEN`),
e não uma variável nova que poderia ser posta em desacordo com elas. A ponte
devolve `com_vantoro` na lista, e é assim que a TELA sabe em qual mundo está —
pela mesma razão.

`usuarios.acesso` (jsonb) é a **intenção** de quem administra; as linhas de
`permissoes` são o **efeito**. SQL: `sql/automaticos/002-a-equipe-mora-aqui.sql`.

**`definido` não volta atrás.** Ele separa "não pode ver nada" de "ninguém
decidiu ainda", e a segunda é a que faz a pessoa ver tudo. Desmarcar o último
departamento não pode devolver a pessoa para "ninguém decidiu" — seria abrir o
acesso em silêncio.

**A porta de saída sem volta.** Sem Vantoro não há um "lá fora" de onde
destrancar: quem perdesse o poder de administrar perderia junto a tela que o
devolve. Ninguém se tira de administradora nem se desativa. (A terceira regra —
"não tire a última" — é um **encosto inalcançável** hoje, e está escrito no
código por quê; não há prova apontando para ela, de propósito.)

**E `soAdmin` passou a exigir `admin` E `ativo`.** A porta do BANCO
(`zorvin_admin()`) sempre exigiu as duas; a da ponte exigia só `admin`. Duas
portas com réguas diferentes, latente enquanto nada desativava ninguém — e é
esta tela que passa a desativar. A frase separa "não administra" de "foi
desativada": pedem providências opostas de quem lê.

`POST /permissoes/pessoa` cria a conta (só sem Vantoro; com ele, recusa — seria
a segunda lista). Ela nasce com `email_confirm`, porque o escritório não tem
serviço de e-mail e esperar uma confirmação que nunca chega é a pessoa não
entrar no primeiro dia. A linha de `usuarios` é escrita **aqui também**, e não é
desconfiança do gatilho do 001: ele desiste em silêncio de propósito, e a pessoa
sem linha ficaria fora da lista da tela que acabou de cadastrá-la.

`POST /permissoes/nome` muda o nome de uma pessoa (30/12): só quem administra, e
só sem Vantoro (com ele, `usuarios.nome` é reescrito a cada entrada). É uma rota
própria porque `/permissoes/atendente` grava `acesso.definido = true` em toda
gravação, e mudar o nome por ela tiraria o acesso de quem ninguém configurou. O
nome da conta de entrada acompanha (`alinharNomeDaConta`).

Prova: seção 52.

## As palavras da casa

O painel dizia "advogado" em nove frases. Para o escritório está certo; para
uma clínica ou uma imobiliária, o programa fala de uma profissão que não é a
deles. `sql/automaticos/003-as-palavras-da-casa.sql` cria
`zorvin_palavras` — **uma linha só**, garantida por `check (id)`: duas linhas de
configuração viram a pergunta "qual delas vale", sempre respondida tarde.

**Tabela, e não variável de ambiente.** Variável só muda com nova publicação, e
quem compra o programa não publica nada — ele abre a tela e escreve.

**O gênero é coluna.** "o advogado" / "a médica", "dono" / "dona". Deduzir da
terminação erraria em "gerente", "assistente", "representante".

**Lê quem entrou, escreve quem administra** (`zorvin_admin()`, que já exige
`admin E ativo`). A política vai junto com a tabela — armadilha nº 1. E são
DUAS políticas, não uma `for all`: `for all` daria DELETE junto, e apagar a
única linha é o jeito de esta tabela ficar num estado que nenhum código
descreve.

**"Processo" NÃO entrou**, e isso foi medido em 15/09: toda frase visível com
essa palavra está atrás de uma porta do Vantoro, que é o sistema do próprio
escritório — onde a palavra é sempre "processo". Um botão para trocá-la seria
um botão que ninguém pode usar.

Prova: `o-vocabulario`, no repo do painel.

## A citação — o formato que a Uazapi manda de verdade

Relato de 15/09, com foto dos dois lados: uma resposta citando outra mensagem
aparecia no WhatsApp com a citação, e no Zorvin como **bolha solta**.

`extrairResposta` dizia, por escrito, que estava chutando: *"o formato exato da
Uazapi ainda não foi confirmado, então tentamos vários campos comuns"*. Tentava
cinco nomes, e **nenhum acertava**. MEDIDO no evento cru do relato:

```jsonc
"quoted": "3AE7DBB44DDDD3B8A1E8",            // uma STRING, não um objeto
"content": { "contextInfo": {
    "stanzaID":      "3AE7DBB44DDDD3B8A1E8", // "ID" MAIÚSCULO
    "participant":   "271145613971676@lid",  // um LID, não um telefone
    "quotedMessage": { "conversation": "Eu" }
}}
```

**Eram três erros, e o primeiro envenenava tudo.**

1. `ctx = m.quoted || …` — e `m.quoted` é uma string **preenchida**, portanto
   verdadeira. `ctx` virava a string, e `ctx.stanzaId`, `ctx.text` e
   `ctx.quotedMessage` são todos indefinidos numa string. A função devolvia
   `null` e a citação sumia sem uma palavra em lugar nenhum.
2. O campo é `stanzaID`, com **D maiúsculo**; o código procurava `stanzaId`.
3. O autor da citada saía de `ctx.fromMe`, que **não existe** neste formato:
   toda citação virava `'contato'` por descarte. Acertava quase sempre, e
   erraria calado justamente quando alguém do escritório respondesse à própria
   mensagem — a tela diria o nome do cliente onde devia dizer "Você".

**As colunas já existiam** (`resposta_previa`, `resposta_autor`,
`responder_id_uazapi`) — conferido no banco em 15/09. O encanamento inteiro
estava pronto, esperando uma leitura que nunca acertava o formato.

**A regra que fica:** `ctx` tem de ser **objeto**. Um `||` encadeado entre
campos de tipos diferentes escolhe o primeiro **verdadeiro**, e não o primeiro
**útil** — foi assim que uma string entrou onde se esperava um objeto. Ao
acrescentar candidato, some à lista de objetos; se for um id solto, à lista de
ids.

**E o autor não se compara com `owner`:** `participant` vem como **LID**
(`271145613971676@lid`) e `owner` é telefone (`5511969401932`) — nunca casariam,
e a conta daria "é do cliente" sempre. A comparação que fecha é com o
**remetente desta mensagem**, cruzada com `fromMe`: quatro casos resolvidos sem
saber que número pertence a quem.

Prova: seção 54, seis conferências, **quatro delas sobre o evento de verdade**,
copiado de `eventos_recebidos`. Quatro sabotagens, quatro pegas.

**Uma delas só existe porque a sabotagem a exigiu:** "nós respondendo à NOSSA
própria mensagem" é o único caso em que a resposta é `'advogado'`. Sem ela,
todas as conferências de autor esperavam `'contato'` — e a sabotagem que fazia
tudo virar `'contato'` (o defeito antigo, exatamente) **passava**. Prova em que
todas as respostas certas são iguais não separa o certo do errado.

**Em aberto, e é empírico:** há **uma** amostra, de resposta a **texto**. Uma
citação de foto ou áudio deve trazer outra forma em `quotedMessage`, e a prévia
pode sair vazia — a bolha então não mostra a citação, que é o comportamento de
hoje (sem piora). Fechar isso depende de um evento real desse caso.

### A citação de outros formatos (09/12)

Relato do Rodrigo, com as fotos do WhatsApp e do Zorvin lado a lado: num grupo,
a resposta do cliente aparecia no Zorvin sem a citação. **Não era o grupo: era
o formato da citada.** Medido nos eventos daquele grupo (só os nomes dos
campos): a citação de um texto com menção ou link vem em
`quotedMessage.extendedTextMessage.text`, e a de áudio, documento e foto, em
`audioMessage`, `documentMessage` e `imageMessage`. Só `conversation` era lido:
o elo (`responder_id_uazapi`) entrava, a prévia não, e a bolha não mostrava a
citação. Nos grupos as menções são comuns, e por isso parecia coisa de grupo.

`textoDaCitada` lê todos: o texto (`conversation`, `extendedTextMessage`), a
legenda da foto e do vídeo (ou "📷 Foto", "🎥 Vídeo"), "🎤 Mensagem de voz", o
nome do documento ("📄 pauta.pdf", também em `documentWithCaptionMessage`),
"Figurinha", o contato e a localização. As mensagens de antes foram
completadas pelo conector, a partir dos eventos guardados.

Prova: seção 54, a cena dos outros formatos (seis citadas).

### A resposta a um status (script 104, 02/01)

Pedido do Rodrigo, com os dois prints: *"Quando alguém responder um stories,
precisa na conversa do Zorvin aparecer igual aparece no WhatsApp."* O WhatsApp
mostra "Você • Status" e a miniatura; o Zorvin mostrava uma citação comum.

**Medido em cinco respostas da Ropelimi** (só os nomes dos campos), todas a
status de vídeo: a Uazapi manda tudo no próprio aviso, e a ponte jogava fora.

| o quê | onde vem | onde fica |
|---|---|---|
| a citada é um status | `content.contextInfo.remoteJID = "status@broadcast"` | `mensagens.resposta_status` |
| a miniatura | `quotedMessage.videoMessage.JPEGThumbnail` (2 a 10 mil letras; `imageMessage` é o mesmo formato, ainda não visto numa resposta) | `mensagens.resposta_miniatura` |

- **A miniatura fica na linha da mensagem**, e não num endereço: o status sai do
  ar em 24 horas. Passando de 60 mil letras, ou não sendo JPG, fica de fora;
- **a citação comum não muda**: só a de status ganha as duas colunas;
- **a resposta que nós damos pelo Zorvin** vai com `fila_envio.resposta_status`.
  Depois de gravada, a ponte busca a miniatura em `/message/find`, pelo id e, não
  achando, pela lista. Falhou, a resposta fica sem ela. **Nunca visto em número
  de verdade**: se a lista traz `JPEGThumbnail`, e se `replyid` cita o status;
- **as de antes** são completadas pelo script, a partir de `eventos_recebidos`;
- **sem o 104**, saem só os dois campos novos, e a citação entra como antes.

Prova: seção 189.

## A espera do cliente — a coluna que o gatilho mantém

Pedido de 25/09: as atendentes do SAC trabalham de baixo para cima numa lista
ordenada pela **última** mensagem, e é isso que erra. O cliente que escreveu
21/09 e de novo 24/09 aparece como "24/09", no meio dos que acabaram de chegar
— quando está esperando há quatro dias.

`conversas.esperando_desde` guarda a **primeira** mensagem do cliente depois da
nossa última resposta. Escrever de novo não reinicia a espera de ninguém — e é
por isso que existe uma coluna, em vez de a tela fazer a conta com
`ultima_atividade`. SQL: `sql/automaticos/004-a-espera-comeca-na-primeira.sql`.

**Dois casos foram conferidos no código antes de escrever o gatilho**: a nota
interna mora em `notas` e não em `mensagens`, então ele nunca a vê (e o cliente
também não); e a resposta que **falhou** não zera a espera, porque
`salvarMensagem` só grava depois que o WhatsApp aceita — a bolha vermelha vive
em `fila_envio`.

### O gatilho é incremental, e a importação de histórico é o passado chegando depois

**MEDIDO em 25/09, num Postgres de verdade:** sem a pergunta *"esta mensagem já
foi respondida?"*, uma conversa **já atendida** que recebesse histórico
importado de 2024 passava a esperar desde 2024 — **630 dias** — e ia para o
**topo** da fila do SAC. A fila existe para dizer quem está mais abandonado, e o
primeiro lugar dela seria um cliente já atendido.

Isso não é caso raro: a importação grava o horário de **quando a mensagem foi
enviada** (`horarioDeQuemEnviou`), e não o de agora. Mensagem de cliente com
data velha entrando hoje é o caso comum dela.

São **duas** perguntas, e a segunda é o espelho da primeira:

| o que entra | o gatilho |
|---|---|
| mensagem de cliente **anterior** a uma resposta nossa | não põe na fila |
| resposta nossa **anterior** à espera em curso | não tira da fila |

O erro do segundo seria o pior dos dois: a conversa **sumiria** da fila, em vez
de aparecer errada nela.

**E `/importar-historico` reconta a espera do lote inteiro no fim**
(`zorvin_recontar_espera(conversa_id)`, por RPC). O gatilho se defende dos dois
enganos piores, mas a conta certa depois de um lote é a que recalcula tudo do
zero. **Falhar ali não derruba a importação**: sem o script 004 a função não
existe, e a coluna também não — a régua de sempre.

**Só `'advogado'` limpa**, e está escrito assim de propósito: um `else` faria
qualquer origem futura (`'sistema'`, aviso automático) zerar a espera de um
cliente que continua sem resposta.

**O corpo inteiro do gatilho vive num `exception when others`**, como o do
script 001 e pelo mesmo motivo: um gatilho que estoura derruba o `INSERT` da
mensagem. Perder a ordem da fila é incômodo; perder a mensagem do cliente é o
pior desfecho deste sistema.

**O script inteiro vive dentro de um bloco guardado**, e foi a prova 51l-bis que
exigiu: ela aplica `sql/automaticos/` num banco **limpo**, onde `conversas` não
existe — as tabelas do Zorvin estão nos 37 scripts de `sql/`, que são história.
A saída fácil seria a prova criar aquelas tabelas, o que é escrever uma **segunda
definição** delas, para divergir da de produção no primeiro conserto. Então o
script desiste em silêncio quando as tabelas não existem — que também é o certo
num cliente novo, cujo banco ainda não tem esquema nenhum.

Prova do lado do painel: `a-espera-comeca-na-primeira`.

## "Já tratei" — a fila precisa de uma saída que não seja mandar mensagem

A fila do script 004 nasceu com **813 conversas**, e perguntar ao banco o que
elas são mudou o desenho:

| | quantas |
|---|---|
| nós respondemos e o cliente escreveu de volta | **601** |
| nunca respondemos nada | 214 |

E o que o cliente escreveu por último, nas 601: **`[anexo]` em 99** — o maior
grupo de todos —, "ok" em 42, "boa tarde" em 22, "bom dia" em 12, "obrigada"
em 9.

**A suposição de quem escreveu isto estava errada, e a medição corrigiu.** Eu
imaginava a fila entupida de agradecimentos. Somando as vinte frases mais
comuns, ~140 são espera **de verdade** (o anexo é documento de cliente sem
confirmação de recebimento; "bom dia" é uma conversa que começou e ninguém
atendeu) contra ~94 despedidas. A fila estava certa; o que faltava era **uma
saída para as 94**.

### `conversas.tratada_em` é "a nossa última ação", e não uma segunda fila

O script 004 define a espera como *"a primeira mensagem do cliente depois da
NOSSA ÚLTIMA RESPOSTA"*. "Já tratei" é isso mesmo — nós agimos, sem mandar
mensagem. Então ele **não ganha conta própria**: entra por um `greatest` ao
lado da última mensagem nossa. `greatest` ignora nulos no Postgres, e é disso
que a conta vive.

**A tela apagar `esperando_desde` e pronto NÃO funcionaria**, e é o motivo de
existir uma coluna: `zorvin_recontar_espera()` recalcula do zero, e depois de
uma importação de histórico devolveria à fila tudo o que a equipe tratou —
semanas de trabalho desfeitas sem nada na tela dizendo por quê.

### Desfazer não é luxo

Marcar por engano faz um cliente **sumir da fila em silêncio**, que é o pior
desfecho deste sistema com outra roupa. Então `tratada_em` volta a nulo, a
recontagem recoloca a conversa com a espera **original** (medido: 21/09 09h, e
não "agora"), e a linha do tratamento ganha `desfeito_em` **em vez de sumir** —
quem desfez e quando é justamente o que se pergunta depois.

### Duas decisões pequenas que evitam buraco no relatório

- **Assunto não se apaga, desativa-se.** Não existe política de DELETE em
  `zorvin_assuntos`, e não é esquecimento: apagar deixaria tratamentos antigos
  apontando para o nada. O índice único é sobre `lower(nome) where ativo`, e
  não sobre todos — reaproveitar um nome desativado é legítimo.
- **Desfazer é `grant update (desfeito_em, desfeito_por)`**, por COLUNA. A
  política libera a linha; só o grant por coluna impede reescrever o assunto ou
  a data de um tratamento antigo.

E **responder limpa o tratamento junto**: sem isso um `tratada_em` de agosto
continuaria valendo como "a nossa última ação" e seguraria fora da fila uma
mensagem de setembro.

SQL: `sql/automaticos/005-ja-tratei.sql`. Conferido num Postgres 16 de verdade
— sete cenas, mais banco vazio, reaplicação, e o assunto desativado que **não
ressuscita** ao rodar o script de novo.

### O "OUTROS" (script 009, 30/09)

`sql/automaticos/009-o-assunto-outros.sql`. "OUTROS" sozinho não diz nada no
relatório, então ele vem com texto obrigatório:

- `zorvin_assuntos.pede_descricao` — a marca que faz o painel pedir texto.
  **Uma coluna, e não o nome "OUTROS"**: quem compra pode chamá-lo de outra
  coisa, ou querer descrição em mais de um assunto. Troca-se na tela;
- `zorvin_tratamentos.observacao` — o texto, com **teto de 500** (`check`),
  para o relatório continuar sendo relatório.

**Rodar de novo não desfaz escolha de ninguém.** O OUTROS nasce com a marca
ligada só na rodada que CRIA a coluna; se alguém desligar pela tela, a
reaplicação não religa. E um "Outros" feito à mão é aproveitado, em vez de
nascer um segundo.

**Duas guardas, uma por metade:** num banco limpo `zorvin_assuntos` existe (o
005 a cria fora do bloco) e `zorvin_tratamentos` não — cada uma é conferida
por si, e a 51l-bis passa. Conferido num Postgres 16 de verdade: primeira
rodada, reaplicação com a marca desligada, "Outros" pré-existente e o teto
recusando 501 caracteres.

### O relatório do "Já tratei" (script 010, 30/09)

`sql/automaticos/010-o-relatorio-do-ja-tratei.sql` cria
`zorvin_relatorio_tratados(p_desde, p_ate, p_quem, p_fuso, p_telefone,
p_departamento, p_limite)`, que devolve num `jsonb` só as somas do período,
o "por assunto", o "por pessoa", o "por dia" e os registros. A tela é uma
seção do Painel de números (ver o CLAUDE.md do painel).

**Um "Já tratei" é um clique**: as linhas de um mesmo `insert` têm a mesma
conversa, a mesma pessoa e o mesmo `quando` (`now()` é o da transação), e é
por aí que a função agrupa. **O desfeito não soma** e é contado à parte.

**Quem não administra recebe só o próprio** (`auth.uid()`, a régua de
`painel_dashboard`) — menos o "por pessoa", que é para comparar. **E ela é
`security invoker`**: enxerga só as conversas de quem chama.

**Três cuidados que vieram das lições anteriores:**

- **apaga as versões antigas antes de criar**: `create or replace` com outra
  lista de argumentos cria uma segunda função, e a chamada do painel morreria
  com "could not choose the best candidate";
- **o texto do OUTROS vem por `to_jsonb(t) ->> 'observacao'`**, e não pelo
  nome da coluna: num banco sem o script 009 a função continua de pé;
- **a função nasce sempre**, mesmo num banco limpo — é `plpgsql`, e os nomes
  de dentro só são resolvidos ao rodar. A 51l-bis passa, e a conferência diz
  "rode o 005 antes".

Conferido num Postgres 16 de verdade: administradora vendo tudo (2 cliques, e
não 3 linhas; o desfeito à parte; a mediana da espera), atendente pedindo os
números de outra pessoa e recebendo só os dela, os filtros de telefone e
departamento, fuso inválido, o limite da lista, banco sem o 009, banco limpo e
reaplicação.

### O REPASSE, e a lista em ordem alfabética (script 025, 14/10)

Pedido do Rodrigo: *"No 'Já tratei' crie a opção 'REPASSE'. E deixe tudo em
ordem alfabética."* `sql/automaticos/025-o-repasse-e-a-ordem-alfabetica.sql`.

**Quem mantém a ordem é o banco, e nenhuma tela mudou.** A lista aparece em
quatro lugares do painel (a janela do "Já tratei", a administração, o
histórico do cliente e o relatório), e os quatro já liam
`zorvin_assuntos.ordem`. `zorvin_ordenar_assuntos()` refaz as posições pela
ordem alfabética, e um gatilho de instrução a chama quando um assunto
**nasce** ou **muda de nome**: o assunto criado amanhã pela tela vai sozinho
para o lugar dele. Ordenar em cada tela seria a mesma regra escrita quatro
vezes.

**`ordem` deixou de ser a ordem de criação** e passou a ser a posição
alfabética — a tela nunca ofereceu mudá-la à mão. O painel continua gravando
`ordem` = maior + 1 ao criar, e o gatilho conserta na mesma instrução.
**Ao escrever um "mudar a ordem à mão" na tela, este gatilho tem de sair
antes**, senão ele desfaz cada escolha no clique seguinte.

~~**"Tudo" inclui o OUTROS**, que ficou entre DOCUMENTOS JG e REPASSE.~~
**Mudou no mesmo dia, a pedido do Rodrigo: o OUTROS fica sempre no fim** —
ver "O OUTROS sempre no fim (script 026)", logo abaixo. O que continua valendo
daquele raciocínio é a outra metade: a regra não podia ficar presa ao nome
"OUTROS", e por isso o 026 é uma marca.

**A chave ignora acento e caixa** (`zorvin_chave_do_assunto`: `translate`
primeiro, `lower` depois — num banco de collation "C", `lower` não baixa letra
acentuada) e é comparada em `collate "C"`, para a ordem não depender da
collation que a Supabase escolheu. Sem ela, byte a byte, "ÁGUA" viria depois
de "ZELADORIA" e "abertura" depois de "BLINDAGEM". Ativos e desativados entram
na mesma conta.

**`security invoker`, com uma trava de transação.** Quem cria ou renomeia é
quem administra (as políticas do 005), e é com essa permissão que as posições
são refeitas. A trava põe em fila duas renumerações ao mesmo tempo — sem ela,
dois assuntos criados no mesmo segundo ficam com o mesmo número, cada
renumeração calculada sem ver o outro. **Só quem saiu do lugar é regravado.**

**O REPASSE só nasce na rodada que cria a função** (regra 5 do LEIA-ME):
rodar a pasta de novo depois de o escritório tirá-lo de uso não o traz de
volta, e a conferência diz isso sem acusar defeito — faltar só é defeito na
primeira rodada. Um REPASSE já ativo, criado à mão, é aproveitado.

Prova: seção 64, num Postgres de verdade, sobre o 005 e o 009 aplicados a
partir dos próprios arquivos, e não de uma cópia deles. São 28 conferências,
**17 sabotagens e 17 pegas**, todas limpas, rodadas em cópias e lidas uma a
uma. Duas cenas são as únicas que pegam a sabotagem delas:

- a das duas pessoas criando no mesmo segundo pega a que tira a trava;
- a do REPASSE criado à mão pega a que tira a renumeração da instalação. Sem
  assunto novo, o gatilho não dispara, e só a renumeração da instalação põe a
  lista de hoje em ordem.

**O banco da prova é mais fechado que a produção**: ele não tem o EXECUTE que
o Postgres dá a todos por padrão. É assim que se prova que o gatilho funciona
só com as concessões do próprio 025, e que disparar o gatilho não pede EXECUTE
de quem mexeu.

**E uma sabotagem vazou primeiro, por engano meu na prova.** Escrevi o
`revoke` desse banco com `in schema public`. Um `revoke` por esquema só desfaz
um `grant` por esquema: o padrão global continuava valendo, e a sabotagem que
tirava a concessão do 025 passava. Sem o `in schema`, ela é pega por cinco
conferências, com o erro que a tela mostraria ao criar um assunto:
*permission denied for function zorvin_ordenar_assuntos*.

### O OUTROS sempre no fim (script 026, 14/10)

Pedido do Rodrigo, logo depois do 025: *"Deixe o OUTROS sempre no fim"*.
`sql/automaticos/026-o-outros-fica-no-fim.sql`.

**Uma marca, e não o nome**: `zorvin_assuntos.fica_no_fim`, a régua do 009.
Presa ao nome, a regra quebraria no dia em que alguém corrigisse o nome pela
tela — "OUTROS ASSUNTOS" voltaria para o meio. A marca vai junto com o
assunto em qualquer renomeação.

**E não é a marca do "pede descrição"**: a tela deixa ligá-la em qualquer
assunto, e ligar a descrição em ACORDOS não pode mandar ACORDOS para o fim.

**A ordem agora:** primeiro quem não tem a marca, em ordem alfabética (a chave
do 025); depois quem tem, em ordem alfabética entre si. O gatilho dispara
também na troca da marca, e não só do nome. **O 026 é a versão de referência
de `zorvin_ordenar_assuntos()` e do gatilho** (regra 5 do LEIA-ME).

**A marca é ligada no OUTROS só na rodada que cria a coluna**: desligada
depois, rodar a pasta de novo não a religa. E a conferência procura o OUTROS
pelo nome só nessa rodada — numa rodada de novo o nome pode ter mudado pela
tela, com a marca junto, e isso não é defeito.

**Ainda em aberto, e é decisão:** a marca não tem chave na tela. Hoje só o
OUTROS a usa; quem compra o programa e quiser outro assunto no fim precisa de
um botão "fica no fim da lista" ao lado de "pede descrição", na
administração.

Prova: seção 65, no mesmo banco fechado da 64: 21 conferências, **10
sabotagens e 10 pegas**, todas limpas, rodadas em cópias e lidas uma a uma.
Duas delas só existem por causa da diferença entre marca e nome:

- a ordem pelo NOME no lugar da marca é pega pela cena que renomeia o OUTROS;
- a marca ligada em quem PEDE DESCRIÇÃO é pega pela cena em que ACORDOS pede
  descrição antes de o 026 rodar.

### O DÚVIDAS TRATADAS, e as sementes (script 027, 14/10)

Pedido do Rodrigo: *"No 'Já tratei' incluir a opção 'Dúvidas Tratadas'"*.
Primeiro foi sugerido a ele o caminho da tela (Departamentos e acessos →
Assuntos do "Já tratei" → Criar), que fica pronto na hora; ele pediu que
fosse feito por aqui. `sql/automaticos/027-duvidas-tratadas.sql`.

**Em maiúsculas, como os outros** (`DÚVIDAS TRATADAS`), sugestão feita a ele
antes. O lugar não é escolhido no script: o gatilho do 025/026 o põe entre
DOCUMENTOS JG e REPASSE, com o OUTROS no fim.

**A âncora da regra 5 é nova: `zorvin_sementes`.** O 025 semeou o REPASSE
"na rodada que cria a função da ordem"; este não cria nada — o assunto entra
numa tabela que já existe. Sem âncora, rodar a pasta de novo depois de o
escritório tirá-lo de uso ou renomeá-lo o traria de volta. Agora cada linha
plantada assim deixa uma CHAVE (`assunto:duvidas-tratadas`), e a chave
plantada não planta de novo. **O próximo "inclua o assunto X" usa a mesma
tabela** — o LEIA-ME de `sql/automaticos` diz isso na regra 5.

A tabela nasce **com RLS ligada, sem política e sem concessão a `anon` nem a
`authenticated`**, como `zorvin_scripts_aplicados`: nenhuma tela precisa
dela, e apagar uma chave é o jeito de um script plantar de novo.

**O criado à mão é aproveitado pela chave do 025**, que ignora acento e
caixa: "Dúvidas tratadas" ou "DUVIDAS TRATADAS" feitos pela tela antes da
publicação contam como o mesmo assunto. O índice único do 005
(`lower(nome)`) separaria "Ú" de "U" e deixaria nascer um segundo.

Prova: seção 66, num banco que imita a Supabase nas tabelas (tudo concedido
a `authenticated` por padrão) — é nele que se vê se o 027 tira as sementes
do alcance do painel. 16 conferências, **10 sabotagens e 10 pegas**, todas
limpas, rodadas em cópias e lidas uma a uma.

**E uma sabotagem pegou pelo motivo errado na primeira escrita.** "Plantar em
toda rodada" estourava na chave primária das sementes, e a prova reprovava
com o erro em vez de mostrar o assunto voltando. Refeita para não tropeçar
(`on conflict do nothing`), ela é pega pelas cenas do assunto tirado de uso
e do renomeado — que é o defeito de verdade.

### A espera não começa no rabicho da conversa já atendida

Relato de 28/09, com foto: a conversa da ANDREIA dizia **"esperando há 6
dias"**. O que houve nela:

| quando | quem | o quê |
|---|---|---|
| 22/09 13:36 | **nós** | "Estamos trabalhando para que dê certo!" |
| 22/09 13:37 | ela | "Tomara a Deus" |
| 28/09 14:40 | ela | "Boa tarde" / "Temos alguma movimentação" |

Pela regra do 004 — *a primeira mensagem do cliente depois da nossa última
resposta* — a espera começa às 13:37, **um minuto** depois da resposta. Isso é
o **rabicho** de uma conversa atendida, e não uma espera. **Reproduzido num
Postgres de verdade antes de escrever o conserto:** o gatilho devolvia
exatamente 22/09 13:37. O defeito não era do gatilho, era da definição.

**A regra nova:** a espera começa na primeira mensagem do cliente que chega
**mais de 30 minutos** depois da nossa última ação (resposta ou "já tratei").
**E tem um encosto:** se NENHUMA mensagem dela chegar depois desses 30
minutos, vale a regra de antes. Sem ele, quem pergunta cinco minutos depois da
nossa resposta e some **sairia da fila para sempre**, calado — o pior desfecho
deste sistema. Com ele, o pior caso da mudança é uma conversa continuar como
está hoje.

**Os 30 minutos foram MEDIDOS, e contra a sugestão de 48 horas.** Sobre as 832
conversas da fila, testando quatro janelas:

| janela | mudariam | ficam como hoje | dias a menos, em média |
|---|---|---|---|
| **30 min** | **93** | 311 | **4,6** |
| 2 h | 96 | 405 | 5,9 |
| 12 h | 92 | 452 | 6,6 |
| 48 h | 74 | 497 | 9,8 |

**Quantas conversas mudam quase não depende da janela; quanto tempo é apagado,
sim.** Janela grande não conserta mais casos — apaga mais dias de cada um. E
na amostra de 48 h os textos pulados incluíam *"Porfavor avisa ao financeiro
que minha c…"* e *"E agr qual o próximo passo pois já fazem…"*, que são
pedidos de verdade. A régua da casa decide: janela curta demais deixa ruído
**visível**, com saída pronta ("Já tratei"); janela longa demais apaga espera
**em silêncio**.

**O número mora em `zorvin_carencia_da_espera()`**, uma função só. Trocá-lo é
um `create or replace` de uma linha mais `select zorvin_recontar_espera();` —
sem script novo. Escrito assim porque é palpite calibrado por medição, e não
lei da natureza.

**E o gatilho precisou de uma espera PROVISÓRIA**, que é a parte não óbvia.
Ele vê uma mensagem por vez e não sabe o futuro: quando o "Tomara a Deus"
chega, o "Boa tarde" de seis dias depois ainda não existe, e pelo encosto ele
TEM de entrar na fila. Então a espera nascida **dentro** da carência é
provisória, e a primeira mensagem que chega **fora** dela a substitui; a
nascida fora é definitiva e aí vale o `least` de sempre (escrever de novo não
reinicia). Como se sabe qual é qual sem coluna nova: a provisória é a que cabe
dentro de `nossa última ação + carência`.

SQL: `sql/automaticos/006-a-espera-nao-comeca-no-rabicho.sql`. **Ele reconta a
fila inteira ao instalar** — sem isso a regra nova valeria só para o que
chegasse depois, e a tela seguiria dizendo "6 dias" na conversa do relato.

**A conferência do fim virou tabela temporária, e foi uma medição que exigiu:**
um `select count(*) from public.conversas` solto no fim **estoura num banco
limpo**, porque o Postgres confere o nome da tabela ao PREPARAR a consulta —
um script que deveria desistir em silêncio derrubaria a prova 51l-bis. Com a
tabela temporária o arquivo continua sendo **um só**: o que vai para o Rodrigo
é byte por byte o que está no repositório.

Conferido num Postgres 16 de verdade: 10 cenas (inclusive a recontagem tendo
de concordar com o gatilho), banco vazio, reaplicação, e **5 sabotagens com 5
pegas**. Uma delas vazou primeiro e ensinou de novo a régua de sempre: a
sabotagem que tirava a recontagem da instalação passava, porque a bancada
aplicava o script num banco **vazio** e só depois inseria as mensagens — um
caminho que o cenário não exercitava. Entrou a cena da migração (fila já
cheia, com a data velha) e ela pegou.

## A linha que voltou não fica caída

Relato de 29/09, com foto: a faixa vermelha do painel dizia *"A linha de SAC
está desconectada do WhatsApp. Nada sai por ela até alguém reconectar o
aparelho."* — **e o aparelho já tinha sido reconectado e testado**. Pedido
dele: *"Remova a mensagem, pois ela nos atrapalha a usar o sistema."*

**A frase era falsa, e por isso ela saiu — não por incomodar.** O sinal
`linhas_caidas` de `zorvin_saude()` deduzia "está caída" olhando **só para o
passado**: mensagens que falharam com erro de desconexão nos últimos 30
minutos. Não havia pergunta nenhuma sobre o presente, então a única saída do
aviso era o **relógio** — meia hora de faixa vermelha depois de o problema ter
acabado.

**O script original já previa isto e escolheu conviver:** *"mais longo
manteria o aviso na tela depois de o aparelho voltar"*. A escolha estava
errada. Alarme que não pede ação de quem lê se aprende a ignorar, e aí o
próximo passa batido junto.

**Agora a linha só conta como caída se não deu SINAL DE VIDA depois do último
erro**, e são dois, os dois fatos do banco:

| prova de vida | por que vale |
|---|---|
| uma mensagem que **saiu** por ela (`fila_envio` = `enviada`) | a ponte só marca assim depois de a Uazapi aceitar — é o contrário exato do que a faixa afirma |
| uma mensagem que **chegou** por ela | o webhook só dispara com o aparelho conectado |

A segunda é mais fraca (receber não é enviar) **e entra assim mesmo**, por
duas razões: é a que aparece primeiro numa linha de SAC, e o erro dela se
conserta sozinho — se a linha recebe e não envia, o próximo envio falha, grava
um erro NOVO, e o aviso volta. O que não se conserta sozinho é o alarme de pé
sem ter o que pedir a quem lê.

**A janela de 30 minutos FICA**, como teto: a prova de vida é a saída rápida.
Tirá-la deixaria sem aviso a linha que caiu de madrugada e não teve movimento
nenhum até de manhã.

SQL: `sql/automaticos/007-a-linha-que-voltou-nao-fica-caida.sql`. Conferido num
**Postgres 16 de verdade**: 9 cenas, banco vazio, reaplicação, e **5 sabotagens
com 5 pegas**.

**E uma cena minha nasceu mentindo.** "Voltou e caiu de novo" tinha o erro novo
em `now() - 1 minute` e o envio bom em `now()` — ou seja, na linha do tempo o
envio era o evento MAIS RECENTE, e a faixa sumir estava certo. Eu ia consertar
a consulta por causa de um cenário que dizia uma coisa e media outra. **Cena
que não expressa o que o nome dela promete é pior do que cena nenhuma:** ela
manda consertar o que não está quebrado.

**E a conferência do fim nasce ANTES da guarda**, e isso é a lição do 006
repetida: criando a tabela temporária só depois, o `select` da última linha
estoura num banco limpo — um script que deveria desistir em silêncio derrubaria
a prova 51l-bis. Aconteceu na primeira escrita deste arquivo.

## O responsável pela conversa

Pedido de 30/09, como primeiro passo do Zorvin para CRM: toda conversa ganha
um dono. `sql/automaticos/008-o-responsavel-pela-conversa.sql` acrescenta
três colunas a `conversas` — `responsavel_id` (quem é o dono agora),
`responsavel_em` (desde quando) e `responsavel_por` (quem pôs ele ali: ele
mesmo ao assumir, ou o colega que passou a conversa).

**Uma coluna, e não uma tabela de histórico:** a tela precisa da resposta
de agora em toda linha da lista, e uma segunda tabela seria uma segunda
consulta por página. O histórico de passes fica para o dia em que alguém
pedir o relatório.

**O dono é `usuarios.id`**, com `on delete set null`: apagada a conta, a
conversa volta a "sem responsável" em vez de apontar para ninguém.

**A permissão não muda:** quem já edita a conversa muda o dono. Travar "só o
dono passa adiante" prenderia a conversa de quem saiu de férias.

**A ponte não faz nada com isso**, e é de propósito: quem assume ao
responder é o PAINEL, com `.is("responsavel_id", null)` na gravação — ver o
CLAUDE.md dele. A resposta pelo celular (sem painel) não assume ninguém,
porque o celular não sabe quem da equipe está segurando o aparelho.

Conferido num Postgres 16 de verdade: banco limpo (desiste em silêncio, e a
51l-bis passa), banco com as tabelas, reaplicação, e a conta apagada
devolvendo a conversa a "sem responsável".

### O relatório por responsável (script 011, 01/10)

`sql/automaticos/011-o-relatorio-por-responsavel.sql` cria
`zorvin_relatorio_responsaveis(p_telefone, p_departamento, p_fuso)`: a
carteira de cada responsável **agora** — conversas, quantas esperam, quantas
há 3 dias ou mais (dias de calendário no fuso do escritório, a régua do
vermelho da lista), a espera mais antiga e as não lidas —, mais a linha de
"sem responsável". A tela é uma seção do Painel de números.

**Sem datas, de propósito:** o banco guarda só o dono de hoje. **Arquivadas e
telefones desativados ficam fora** (`ativo` por `to_jsonb`: só o `false`
explícito desativa, e base sem a coluna não derruba a função).

**Quem não administra recebe a própria linha e a sem dono**, recorte feito
aqui. `security invoker`, como o 010.

**Sem a coluna do 008 ela responde `{"falta": "008"}`**, e não uma lista
vazia — que a tela leria como "ninguém tem conversa". As colunas de scripts
posteriores (espera, arquivada, não lidas) entram por `to_jsonb`.

Conferido num Postgres 16 de verdade: carteiras e a sem dono, arquivada e
telefone desativado fora, filtros de telefone e departamento, quem não
administra, fuso inválido, banco sem o 008, banco limpo e reaplicação — e
três sabotagens, três pegas.

**E chegou à tela quebrado** — *"permission denied for table advogados
(código 42501)"*, para todo mundo. A causa era `to_jsonb(a)`: ele lê a linha
INTEIRA do telefone, e em `advogados` quem entrou não alcança `token`,
`servidor` nem `instancia` (a chave da Uazapi, fechada em
`sql/2026-09-a-chave-da-uazapi-fica-guardada.sql`). Não é a coluna que fica de
fora: é a consulta inteira que morre, e a função é `security invoker`, então
herda a trava. `sql/automaticos/012-o-relatorio-por-responsavel-sem-ler-a-chave.sql`
troca por `a.ativo`, pelo nome.

**Passou nas provas por dois motivos, e os dois são a mesma lição:** o banco
de teste não tinha a trava de coluna, e a conferência do 011 rodava como
**dona** do banco, que alcança tudo. O 012 confere **chamando a função no
papel `authenticated`** — a sabotagem que devolve o `to_jsonb(a)` faz a
conferência dizer "NÃO — permission denied…", e a mesma sabotagem conferida
como dona dizia "sim". **A régua que fica:**

- **`to_jsonb(linha)` só em tabela sem coluna fechada.** Em `advogados`,
  sempre pelo nome — e só as colunas liberadas (`id, nome, numero, foto_url,
  departamento_id, ativo, setor`).
- **Função nova que quem atende chama: a conferência a CHAMA como
  `authenticated`**, e não só pergunta se ela existe.

## O funil de etapas (script 017, 06/10)

Pedido do Rodrigo como segundo passo para CRM, depois do responsável. Decidido
com ele: **um funil por departamento**, as etapas sugeridas (Novo contato → Em
atendimento → Aguardando cliente → Proposta/acordo enviado → Acordo fechado →
Em execução → Encerrado) editáveis na administração, e **o cartão é o
cliente** — que, enquanto o Zorvin não tem ficha própria, é o CONTATO: a
mesma pessoa por dois números são dois cartões, e isso foi dito a ele antes.

`sql/automaticos/017-o-funil-de-etapas.sql`, três tabelas:

| tabela | o que guarda |
|---|---|
| `zorvin_etapas` | as colunas de cada funil (`departamento_id`, `ordem`, `cor`, `ativo`) |
| `zorvin_cartoes` | em que etapa está cada cliente — **um** por (contato, departamento) |
| `zorvin_movimentos` | de qual etapa para qual, quem e quando |

**Etapa não se apaga, desativa-se** — a régua dos assuntos do "Já tratei":
não há política de DELETE. **O histórico é escrito por gatilho**
(`security definer`), e quem entrou só o LÊ: não há como mover sem deixar
rastro, nem escrever rastro falso. **A etapa tem de ser do mesmo
departamento do cartão** — um gatilho confere e recusa com 23514, senão um
cartão do SAC poderia parar numa coluna do SDC e sumir dos dois funis.

**Quem vê um cartão é quem vê as conversas daquele cliente naquele
departamento**: a regra (`zorvin_ve_no_funil`, `security invoker`) pergunta
às próprias `conversas` e herda a permissão de telefones e departamentos que
já existe.

**O cliente novo entra sozinho** na primeira etapa ATIVA, por gatilho em
`conversas` — grupo não entra, telefone sem departamento não entra, e o corpo
vive num `exception when others`: funil quebrado não pode derrubar a conversa
nova (perder mensagem de cliente é o pior desfecho deste sistema). **O que
já existia não entra sozinho**: quem administra traz pela tela, por
`zorvin_funil_trazer(p_departamento, p_dias)`, que devolve quantos entraram.

**A ponte não faz nada com isso**, como no responsável: é banco e painel.

Conferido num Postgres 16 de verdade, 20 cenas: o cliente novo entrando, o
grupo de fora, o cartão nos dois departamentos, o trazer só de quem
administra (e 0 na segunda vez), a atendente vendo só o SAC, o movimento com
quem moveu, a etapa de outro funil recusada, a atendente sem alcançar o SDC
nem escrever movimento, criar ou apagar etapa, o cartão apagado deixando
rastro, a primeira etapa desativada mandando o novo para a seguinte, o funil
quebrado sem derrubar a conversa, reaplicação (a etapa desativada continua
desativada) e banco limpo (a 51l-bis passa). **A conferência do fim CHAMA a
leitura no papel `authenticated`** — a régua do 012.

### O relatório do funil (script 019, 07/10)

`sql/automaticos/019-o-relatorio-do-funil.sql` cria
`zorvin_relatorio_funil(p_desde, p_ate, p_departamento, p_telefone)`: por
departamento e por etapa, quantos cartões estão nela AGORA (com a mediana de
há quanto tempo e o mais parado), e NO PERÍODO quantos entraram, quantos
saíram e quanto tempo ficaram os que saíram (mediana e média). A tela é uma
seção do Painel de números.

**O tempo numa etapa sai dos movimentos**: a saída é o movimento com
`de_etapa` = a etapa, a chegada é o último com `para_etapa` = a etapa ANTES
dela. **Só quem saiu conta** — o "até agora" de quem ficou vai à parte.

**`security invoker`**, como o 010 e o 011, e **só aparecem os departamentos
em que quem chama vê alguma conversa**. Sem o 017 responde
`{"falta": "017"}`. De `advogados` só `departamento_id`, pelo nome — a régua
do 012; **e a conferência do fim chama a função como `authenticated` COM um
telefone**, porque é o caminho com filtro que lê `advogados`: chamada sem
telefone, a sabotagem do `to_jsonb(a)` passava. Entraram também dois índices
em `zorvin_movimentos` para a conta da chegada.

Conferido num Postgres 16 de verdade (as contas batidas à mão: 4 entradas, 3
saídas, mediana de 2 dias de (4, 2, 1) e média 2,33; o cliente que VOLTA a
uma etapa; o período curto; o filtro de telefone; quem não administra só no
departamento que atende; etapa desativada vazia some e com cartão fica;
banco limpo; reaplicação) e **5 sabotagens com 5 pegas**.

### O funil de cada telefone (script 043, 02/11)

Pedido do Rodrigo, junto com o funil movido pela IA: *"Haverão etapas
diferentes no funil de cada departamento, ideal também ter a opção de funil
para cada telefone."* Medido em 02/11: o Sucesso do Cliente tem cinco
telefones com trabalhos diferentes (SAC 871 clientes, SDC CCR 280, Subsídio
Emenda 241, Audiências 232, Sucesso do Cliente 31). E o funil estava parado:
1.619 dos 1.629 cartões em "Novo contato", e 11 movidos por gente em quatro
semanas.

`sql/automaticos/043-o-funil-de-cada-telefone.sql`:

| peça | o quê |
|---|---|
| `zorvin_funis` | quais telefones têm funil próprio, e se está em uso (`ativo`) |
| `advogado_id` em `zorvin_etapas`, `zorvin_cartoes` e `zorvin_movimentos` | o telefone do funil; **nulo é o funil do departamento** |
| `zorvin_ve_no_funil(contato, departamento, telefone)` | quem vê o cartão |
| `zorvin_funil_do_telefone(telefone, ligar)` | dar ou tirar o funil próprio — só quem administra |
| `zorvin_funil_trazer(departamento, dias, telefone)` | trazer, agora também para o funil de um telefone |
| `zorvin_relatorio_funil` | um bloco por funil |

**Os 1.629 cartões de hoje não precisam de conta nenhuma**: `advogado_id` nulo
já é o funil do departamento.

**Um cartão por cliente EM CADA FUNIL** (era um por departamento). A regra do
017 sai e entra `(contato_id, departamento_id, advogado_id) nulls not distinct`,
na mesma transação, sem instante sem regra. O `on conflict` acha esse índice
(conferido num Postgres 16). O nome da etapa passa a ser único dentro do funil:
o do SAC e o das Audiências são do mesmo departamento e nascem com os mesmos
nomes.

**Quem vê:** o cartão do funil de um telefone, quem vê as conversas daquele
telefone com o cliente; o do departamento, quem vê uma conversa do cliente num
telefone do departamento **sem** funil próprio. **O histórico é a exceção**: o
passo do funil do departamento continua com a regra do 017 (quem vê o cliente
em qualquer telefone do departamento). O cartão guardado some da tela; o
caminho por onde o cliente já passou, não. Foi a prova do painel que pegou: o
caminho do histórico mostrava só o funil novo.

**Dar o funil próprio:**

- as etapas nascem copiadas das ativas do departamento (as sete sugeridas, se
  ele não tiver nenhuma);
- os clientes do funil do departamento que conversam pelo telefone ganham
  cartão **na etapa de mesmo nome**;
- quem foi tirado do funil (não tem cartão) não volta;
- o cartão do departamento não é apagado: o de quem só fala com aquele
  telefone fica guardado, sem aparecer;
- ligar de novo não duplica as etapas, e traz quem chegou enquanto estava
  desligado.

**Desligar** devolve ao funil do departamento quem só estava no do telefone, na
etapa de mesmo nome, e não apaga nada. A função devolve
`{ funil, ativo, etapas, cartoes }`, e é daí que sai a frase da tela.

**`security definer`, com a conferência de quem administra na primeira linha**,
e não `security invoker` como o "trazer". Medido na prova: ligado o funil do
telefone, a regra de leitura passa a esconder o cartão do departamento de quem
só fala com aquele telefone — até de quem administra, porque a regra é sobre o
funil, e não sobre a pessoa. Lendo pela regra, justamente esses clientes
ficavam fora do funil novo.

**Trazer:** o do departamento traz só as conversas dos telefones que usam o
funil dele; o do telefone recusa (22023) o telefone que usa o do departamento.
As versões de antes saem primeiro, e o argumento novo tem padrão: a chamada do
painel de antes (só departamento e dias) continua valendo.

**O relatório** continua respondendo `departamentos`, e cada bloco ganhou
`telefone_id` e `telefone` (nulos no funil do departamento). O tempo numa etapa
continua sendo o de quem saiu, e a chegada é procurada pela própria etapa, que
é de um funil só.

**A versão de referência** (regra 5 do LEIA-ME) de `zorvin_cartao_confere`,
`zorvin_cartao_historico`, `zorvin_funil_cliente_novo`, `zorvin_funil_trazer` e
`zorvin_relatorio_funil` passa a ser a do 043.

**A ponte não faz nada com isso**: é banco e painel.

Prova: seção 90, num Postgres de verdade, sobre o 017 e o 019 aplicados a partir
dos próprios arquivos: 45 conferências, **20 sabotagens e 20 pegas**, todas
rodadas em cópias e lidas uma a uma:

- **a estrutura:** a regra antiga do cartão ficando; a etapa conferida só pelo
  departamento; o movimento sem o telefone;
- **quem vê:** o funil do departamento sem tirar os telefones de funil
  próprio; o funil do telefone visto por quem vê o departamento; o histórico do
  departamento escondido com o cartão;
- **dar o funil:** como invoker (a primeira escrita); sem a etapa de mesmo
  nome; trazendo quem foi tirado; as etapas copiadas de novo a cada ligar; quem
  não administra dando;
- **o cliente novo** sempre no funil do departamento;
- **trazer:** o do departamento sem tirar os telefones de funil próprio; pelo
  telefone sem conferir o funil dele;
- **o relatório:** contando o funil do telefone no do departamento; sem os
  blocos dos telefones; sem a permissão de quem atende;
- **desligar:** sem trazer de volta; apagando o funil do telefone;
- **o banco limpo** sem a guarda.

**Uma vazou primeiro, e a culpa era minha:** a sabotagem da guarda desligava só
metade das condições, e a outra metade continuava segurando o script. Refeita
desligando a guarda inteira, ela é pega.

### A IA move o funil (script 044, 02/11)

Pedido do Rodrigo, junto com o funil de cada telefone: *"funil movido pela
IA"*. Decidido com ele: a IA muda a etapa **sozinha** (e não só sugere), o
cartão diz que foi ela e por quê, e qualquer pessoa desfaz arrastando de
volta. **Por enquanto, só no Sucesso do Cliente.**

**Medido em 02/11, só contando:** dos 1.081 cartões do Sucesso do Cliente, 984
entraram pelo "Trazer conversas" e continuam na etapa em que nasceram; só 8
foram movidos por uma pessoa depois.

`sql/automaticos/044-a-ia-move-o-funil.sql`:

| peça | o quê |
|---|---|
| `zorvin_funis.ia_ligada` | a chave, **por funil** (o de um departamento ou o de um telefone). Nasce desligada |
| `zorvin_etapas.descricao` | o que a etapa quer dizer, para a IA e para quem olha (até 500 caracteres) |
| `zorvin_cartoes.ia_leu_ate` | a última atividade da conversa que a IA viu |
| `zorvin_cartoes.ia_motivo` | o porquê, quando foi a IA que pôs o cartão onde ele está |
| `zorvin_movimentos.pela_ia`, `motivo` | no histórico: o passo foi da IA, e por quê |
| `zorvin_ia_do_funil(dep, tel, ligar, de_novo)` | ligar, desligar e "passar de novo" — só quem administra |
| `zorvin_funil_para_a_ia(limite, quieto)` | quem a IA tem para ler — **só a ponte** |

**Quem a IA lê** (as regras são do banco):

- só os funis com a chave ligada (o de um telefone, só com o funil em uso);
- quem ela ainda não leu, ou cuja conversa mudou desde a leitura;
- só depois de a conversa sossegar (10 minutos): no meio de uma troca de
  mensagens a etapa ainda está mudando;
- **o que uma pessoa decidiu depois da última mensagem fica**. "Decidir" é
  **mudar** a etapa (`movido_em` depois de `criado_em`): o cartão que nasceu
  pelo "Trazer conversas" tem quem clicou em `movido_por`, e isso não é uma
  decisão sobre a etapa dele. Sem essa diferença, os 984 cartões acima nunca
  seriam lidos;
- sem grupo; a conversa mais recente primeiro.

**Quem escreve o que a IA fez é só a ponte.** O painel grava como
`authenticated`, e a regra de mover deixa quem vê o cartão mexer nele inteiro.
Então o gatilho do cartão desfaz o que o painel escrever em `ia_motivo` e
`ia_leu_ate`, e a pessoa que muda a etapa apaga o motivo da IA. A conferência
é por `current_user`, e não por `auth.uid()`: as funções `security definer`
(como a que liga a IA) passam, e é por elas que "passar de novo" zera a
leitura.

**Quem moveu, no histórico:** a ponte grava com a chave de serviço, e ali
`auth.uid()` é nulo — o mesmo nulo do cliente que entrou sozinho no funil. O
que separa os dois é o motivo: a IA **sempre** grava o porquê junto com a
etapa (`pela_ia`).

**Ligar** faz a IA ler, uma vez, todos os clientes do funil, e devolve quantos
(sem os grupos e sem quem não tem conversa por um telefone do funil). O funil
do departamento ganha a sua linha em `zorvin_funis` na primeira vez. O de um
telefone tem de existir e estar em uso — num telefone com o funil próprio
desligado, a resposta diz que ele usa o do departamento, e nenhuma linha
nasce. **Com menos de duas etapas em uso, não liga.** **Desligar não desfaz
nada** do que a IA fez.

#### A rodada (`moverOFunilComAIA`, no `index.js`)

De 30 em 30 segundos (a primeira, um minuto depois de subir), a ponte
pergunta ao banco quem ler e lê **até cinco clientes por volta**, um de cada
vez. A mesma chave e o mesmo modelo do copiloto.

- **O que vai à IA:** as conversas do cliente nos telefones do funil (até 60
  mensagens e 30 mil caracteres), as notas internas (a apagada não), as
  etapas **em uso**, na ordem, com a descrição, a etapa de agora e quem a pôs
  lá (uma pessoa, a própria IA, ou ninguém), e o manual do copiloto. Com
  conversas por mais de um telefone do funil, cada linha diz por qual.
- **A etapa vem presa à lista** (`enum`), com esforço baixo. A IA devolve a
  etapa em que o cliente está agora — a de agora, se nada mudou — e uma frase.
  **Na dúvida, fica**: as regras mandam manter, e respeitar o que uma pessoa
  decidiu.
- **Mover confere o que foi lido**: a gravação exige a mesma etapa e o mesmo
  `movido_em`. Zero linhas é uma pessoa (ou a outra ponte, numa publicação)
  ter chegado antes, e nada é gravado. **Ficar** grava só `ia_leu_ate`.
- **`ia_leu_ate` é a última atividade que a IA viu**, e não a hora da leitura:
  a mensagem que chegar enquanto ela lê faz a rodada ler de novo.
- **A recusa da IA fica como está**, com a leitura marcada. O formato estranho
  e a etapa fora da lista são tentados de novo depois de 1, 5 e 30 minutos, e
  depois só quando a conversa mudar (a memória é da ponte).
- **O limite de uso pausa a rodada** pelo `retry-after` da Anthropic (de 30 s
  a 10 min) — o copiloto da equipe usa a mesma cota. A chave, o crédito ou o
  modelo recusados pausam 30 minutos. `pedirAoClaude` passou a devolver o
  `retry-after`.
- **Sem o 044**, a função que falta desliga a rodada até reiniciar, com uma
  linha no log. **`FUNIL_IA=desligada`** desliga sem mexer no código, e
  `/copiloto/estado` passou a dizer `funil` (falso assim). A ponte de antes
  não manda a chave, e a tela de quem administra diz isso.
- **Só números no log.**

Variáveis **opcionais**, para a bancada: `FUNIL_IA_INTERVALO_MS`,
`FUNIL_IA_PRIMEIRA_MS` e `FUNIL_IA_QUIETO_MIN`. As outras seções da prova
empurram a rodada para daqui a uma hora (em `subirTudo`).

**O custo**, pela tabela do copiloto (US$ 0,10 por milhão de tokens de entrada
no Haiku 5.5): um cliente custa uns 3 a 10 mil tokens. A primeira passada
pelos ~1.000 clientes do Sucesso do Cliente sai por menos de US$ 1, em umas
três horas; depois, só quem teve conversa nova.

Provas: seção 91 (o 044 num Postgres de verdade, sobre o 017, o 019 e o 043
aplicados a partir dos próprios arquivos, 43 conferências) e seção 92 (a
rodada, com um Claude de mentira, 34). **43 sabotagens e 43 pegas**, rodadas
em cópias e lidas uma a uma:

- **quem a IA lê:** "decidir" como ter `movido_por` (o "Trazer conversas"
  vira decisão, e os 984 cartões nunca seriam lidos); sem a espera de
  sossego; o grupo entrando; o funil do departamento lendo os telefones de
  funil próprio; lido e continuando na lista;
- **o que é da IA:** o painel escrevendo o motivo e a leitura; qualquer
  gravação de gente apagando o motivo; o histórico sem dizer que foi a IA;
- **ligar:** sem conferir quem administra; sem fazer ler de novo; ligar o que
  já está ligado fazendo ler de novo; com uma etapa só; a conta com o grupo;
  no telefone sem funil próprio; o funil do departamento sem a sua linha;
  quem entrou perguntando o que a IA tem para ler; sem a guarda do banco
  limpo; a tabela da conferência depois da guarda;
- **a rodada:** sem a chave perguntando assim mesmo; `FUNIL_IA=desligada` que
  não desliga; a espera de sossego fixa; o formato com a etapa fora de uso;
  esforço médio; a hora no sistema (o cache não serve); a descrição sem a
  limpeza; a nota apagada indo; a decisão de uma pessoa não dita; sem dizer
  por qual telefone; dez por volta; o funil com uma etapa só indo à IA; a
  etapa fora de uso dita como a de agora;
- **a gravação:** mover sem conferir o `movido_em`; deixando a pessoa de
  antes; sem o motivo; `ia_leu_ate` com a hora da leitura; ficar gravando
  também o motivo;
- **as falhas:** a recusa tentando de novo; sem a espera depois de falhar; o
  limite sem pausa, e sem o `retry-after`; a chave recusada sem pausa; sem o
  044, perguntando sempre; o log com o porquê da IA.

**Duas vazaram primeiro.** A da guarda do banco limpo era minha: ela trocava
só metade da condição, e as outras metades, ligadas por `or`, continuavam
segurando o script. A do telefone sem funil próprio era da prova: ela
conferia só o código do erro (22023), e a trava das duas etapas devolve o
mesmo código. Hoje a prova confere a frase, e ganhou a cena do telefone com o
funil próprio desligado, onde o defeito ligaria a IA no funil errado.

### O acompanhamento por etapa (script 045, 02/11)

Pedido do Rodrigo, junto com a IA no funil: *"acompanhamento por etapa do
funil"*. Decidido com ele: **lembrar a equipe**. Quando um cliente fica parado
numa etapa sem responder (por exemplo, 3 dias em "Aguardando cliente"), quem
cuida dele recebe uma **tarefa com a mensagem de cobrança já escrita**. A
pessoa abre, confere e manda. **Nada sai para o cliente sem uma pessoa.**

`sql/automaticos/045-o-acompanhamento-por-etapa.sql`:

| peça | o quê |
|---|---|
| `zorvin_acompanhamentos` | as regras: em qual etapa, depois de quantos dias (1 a 60) e o texto pronto (até 1000). Mais de uma por etapa é a cadência (2 dias, depois 5) |
| `zorvin_acompanhamentos_feitos` | o que já foi lembrado: uma vez por regra, por cliente, por silêncio — só a ponte alcança |
| `zorvin_tarefas.mensagem` | a mensagem pronta da tarefa (até 2000) |
| `zorvin_acompanhar_funil(limite, por_pessoa)` | a rodada — só a ponte chama |

**Quem decide é o banco**, e a ponte só chama de 10 em 10 minutos
(`acompanharOFunil`, no `index.js`): o Postgres não tem relógio próprio sem
uma extensão a mais. A rodada devolve `{criadas, fechadas, adiadas, puladas}`,
e o log leva só esses números.

#### O relógio, e por que as cobranças não o zeram

O relógio de cada regra começa no que vier por último:

- a entrada do cartão na etapa (`movido_em`);
- a última mensagem do cliente;
- a **primeira** ação da equipe depois dela: a resposta, ou o "Já tratei" /
  Finalizar (`tratada_em`). É aí que a vez passa a ser do cliente.

**As cobranças seguintes da equipe não recomeçam a conta, e é isso que faz a
cadência andar.** A proposta sai no dia 0, o lembrete de 2 dias chega, a
equipe cobra, e o de 5 dias chega no dia 5, contado do dia 0. Se cada
cobrança recomeçasse a conta, o lembrete de 2 dias voltaria a cada 2 dias para
sempre, e o de 5 nunca chegaria. A conta recomeça quando o cliente escreve (e
a equipe responde) ou quando o cartão muda de etapa.

**O cliente que escreveu por último também conta.** O "ok, mando amanhã" é
justamente o caso de "Aguardando cliente", e a fila de espera não separa esse
"ok" de uma pergunta sem resposta: é para isso que existe o "Já tratei". O
lembrete leva a pessoa à conversa, e ela vê ali o que o cliente escreveu (o
painel avisa quando foi ele quem escreveu por último). **A mensagem
automática não conta** (o aviso de audiência, 037): ninguém escreveu.

#### A enxurrada que isto não faz

Em 02/11, 984 dos 1.081 cartões do Sucesso do Cliente estavam parados havia
semanas em "Novo contato". Contada só pelo silêncio, uma regra de 3 dias ali
criaria centenas de tarefas no minuto seguinte; contada a partir da regra,
centenas três dias depois.

**A regra vale para o que vence depois de ela existir** (`vale_desde`). O
cliente quieto há 2 dias quando a regra de 3 dias nasce recebe o lembrete
amanhã. O quieto há 40 dias, não: o momento dele passou antes de a regra
existir. **Mudar os dias de uma regra recomeça a conta dela**, pela mesma
razão (a de 30 dias que vira de 3 não pode lembrar de uma vez todo mundo
quieto há mais de 3). Mudar só o texto, não. `vale_desde`, quem criou e quem
mudou são do gatilho, e não da tela.

**E ainda há um teto:** 20 lembretes de acompanhamento por dia para cada
pessoa, e 20 para os sem dono, no dia de São Paulo. O que passar disso espera
o dia seguinte.

#### Quem recebe, qual conversa, e quando

- **Quem recebe:** o responsável pela conversa; sem ele, quem da equipe
  escreveu por último (a automática e a mandada pelo celular não têm quem).
  Se essa pessoa está desativada, ou não vê o telefone da conversa
  (`zorvin_ve_o_telefone`, do 023, quando existe), a tarefa nasce **sem
  dono** e aparece em "Da equipe" para quem atende o telefone. Uma tarefa
  para quem não a vê seria um lembrete que ninguém recebe.
- **Qual conversa:** no funil de um telefone, a do cliente com ele; no do
  departamento, a mais recente do cliente com um telefone do departamento
  sem funil próprio. Arquivada, grupo e linha desativada não recebem. O
  funil de telefone desligado (o cartão guardado) também não.
- **Quando:** só no **expediente** do departamento, pela semana da resposta
  fora do horário (021), que já sabe dos feriados. Sem a semana escrita, a
  qualquer hora. A semana sem nenhum dia aberto não segura nada: "nunca
  lembrar" não é uma escolha que alguém faça naquela tela. A conta do
  silêncio é em dias corridos, como a da fila.

**Não nasce quando:**

- há uma **mensagem agendada** esperando a hora na conversa: a equipe já
  planejou o próximo contato;
- já há um **lembrete de acompanhamento aberto** na conversa: o seguinte é
  dado por feito, porque quem não fez o primeiro não precisa de dois;
- **duas regras vencem juntas** para o mesmo cliente: só a maior vira tarefa.

#### O lembrete se fecha sozinho

Quando a conversa anda (o cliente escreveu, a equipe respondeu, alguém deu
"Já tratei" ou o cartão mudou de etapa), o silêncio que gerou o lembrete
acabou. **A tarefa se fecha sozinha**, sem `feita_por` (quem fechou foi o
Zorvin), e continua no histórico. Um número de tarefas que nunca zera se
aprende a não ler. **Só se fecham as que o Zorvin criou** (com mensagem
pronta e sem `criada_por`): a tarefa que uma pessoa criou nunca se fecha
sozinha. A mensagem automática não fecha nada.

#### O que fica de fora, e é decisão

- O lembrete **não manda nada ao cliente**. Mandar sozinho foi a outra opção
  oferecida, e o Rodrigo escolheu lembrar a equipe.
- O texto da tarefa diz a etapa e a regra (`Acompanhar o cliente em
  “Aguardando cliente” (lembrete de 3 dias).`), e não quantos dias
  exatamente: o relógio pode ter começado na entrada da etapa, na última
  mensagem do cliente ou na resposta da equipe, e uma conta exata ali seria
  uma segunda escrita da mesma regra.
- As variáveis da mensagem (`{nome}`, `{saudacao}`…) **não são preenchidas
  aqui**: o painel as preenche quando a pessoa abre a conversa pelo
  lembrete, com a conta das mensagens rápidas. A tarefa guarda o texto cru.

Provas: seção 93 (o 045 num Postgres de verdade, sobre o 004, 005, 006,
008, 013, 017, 018, 020, 021, 023, 028, 037, 043 e 044 aplicados a partir
dos próprios arquivos, 68 conferências) e seção 94 (a rodada, 10). O tempo
da seção 93 passa por `envelhecer`: todo carimbo de hora do banco anda para
trás junto, e o silêncio continua sendo o mesmo silêncio, como no relógio de
verdade.

**50 sabotagens e 50 pegas**, todas limpas, rodadas em cópias e lidas uma a
uma:

- **as regras:** o "vale desde" da tela; quem criou, da tela; mudar os dias
  sem recomeçar a conta; mudar o texto recomeçando a conta; a regra escrita
  por quem não administra; a herança das regras com o `truncate`;
- **o relógio:** as cobranças zerando o relógio (o de 5 dias nunca chega); o
  cliente que escreveu por último não contando; a resposta da equipe e o "Já
  tratei" sem começar a conta; o aviso automático começando a conta; sem o
  "vale desde" (a enxurrada, 3 reprovações);
- **o que não vira lembrete:** sem a agendada; o grupo, a arquivada, a linha
  desativada e a etapa desativada entrando; o funil do telefone desligado
  lembrando; o funil do departamento lembrando pela conversa de um telefone
  com funil próprio; sem o expediente; a semana sem dia aberto segurando;
  das duas regras vencidas, a menor; o lembrete aberto sem segurar o
  seguinte;
- **quem recebe:** sem o "quem escreveu por último"; o celular contando como
  quem escreveu; o desativado recebendo; quem não vê o telefone recebendo;
- **o teto e o limite:** sem o teto por pessoa; sem o limite por volta;
- **o lembrete que se fecha:** não fechando sozinho (8); fechando com a
  mensagem automática; fechando a tarefa que uma pessoa criou; sem fechar
  pelo "Já tratei"; sem fechar pela etapa;
- **a tarefa:** sem a mensagem pronta (13); o texto sem a etapa e os dias;
- **quem chama e o banco limpo:** a rodada para quem entrou; o registro lido
  por quem entrou; a conferência sem o papel de quem atende; sem a guarda do
  banco limpo; a tabela da conferência depois da guarda;
- **a rodada da ponte:** que nunca começa (8); sem o limite e o teto nos
  argumentos; o log calado; o adiado sozinho enchendo o log; sem a guarda da
  função que falta; qualquer erro desligando; o tropeço sem o código; uma
  volta por cima da outra; `ACOMPANHAMENTO=desligado` que não desliga.

**Duas vazaram na primeira rodada, e as duas ensinaram:**

- **o `truncate` da prova esbarrava no lugar errado.** A conferência tentava
  esvaziar as regras como quem administra, e a recusa vinha do registro do
  que foi lembrado, que tem uma chave para as regras e é fechado para quem
  entrou: o `cascade` levava o `truncate` até ele. Sem tirar a herança das
  regras, a prova passava assim mesmo. Hoje ela pergunta ao banco quem pode
  (`has_table_privilege`), a régua da seção 86;
- **"uma regra por silêncio" estava escrita duas vezes.** As regras menores
  do mesmo cliente eram dadas por feitas num bloco próprio, e o "lembrete
  aberto por conversa" já fazia isso: a maior vem primeiro e abre o lembrete,
  e as menores o encontram aberto. Tirar o bloco não mudava nada, e ele saiu
  — a régua de 25/09, *sabotagem que o resto do sistema conserta sozinho não
  prova nada*. O defeito de verdade é a ordem (a menor primeiro), e esse é
  pego.

## Tarefas e lembretes (script 018, 06/10)

Terceiro passo para CRM, depois do responsável e do funil: o "quando agir de
novo". Decidido com o Rodrigo: **a tarefa é de uma conversa**, quem vê a
conversa vê as tarefas dela (a equipe do telefone), e **só quem recebeu é
avisado** na hora.

`sql/automaticos/018-tarefas-e-lembretes.sql`, uma tabela só,
`zorvin_tarefas`: `conversa_id`, `texto` (1 a 500), `vence_em`, `para_quem`
(`usuarios.id`, `on delete set null`), `criada_por`/`criada_em` e
`feita_em`/`feita_por`.

**Quem criou e quem concluiu são do gatilho** (`zorvin_tarefa_quem`), e não
da tela: `criada_por` é sempre quem entrou, não muda depois, e reabrir limpa
`feita_por`. **Apagar é permitido**, e é decisão: tarefa criada por engano não
é histórico, e "concluída" no lugar de "apagada" contaria como trabalho feito.

**Quem vê é quem vê a conversa**: as políticas perguntam a `conversas` numa
subconsulta, e a regra de acesso de `conversas` vale lá dentro, no papel de
quem pergunta. Nenhuma segunda escrita da permissão.

**O aviso na hora é do PAINEL**, e não do banco nem da ponte — a ponte não
faz nada com isso.

Conferido num Postgres 16 de verdade, 12 cenas (quem criou mesmo mandando
outro; criar e ver só no telefone que atende; concluir e reabrir; quem criou
não muda; apagar só o que vê; texto vazio recusado; pessoa apagada vira sem
dono; conversa apagada leva as tarefas), reaplicação, banco limpo, e **3
sabotagens com 3 pegas** (leitura aberta, `criada_por` da tela, reabrir sem
limpar). A conferência do fim lê a tabela como `authenticated`.

## A resposta automática fora do horário (script 021, 09/10)

Pedido do Rodrigo, o nº 1 da lista de ideias de 08/10: quem escreve à noite,
no fim de semana ou no feriado recebe na hora o texto do departamento
("Recebemos sua mensagem. Respondemos de segunda a sexta, das 8h às 18h").
Decidido com ele: **texto e horário por departamento**, **uma vez por
período fechado** (não a cada mensagem), e **a conversa continua na fila de
espera** — o cliente ainda não foi atendido.

`sql/automaticos/021-a-resposta-fora-do-horario.sql`:

| peça | o quê |
|---|---|
| `zorvin_feriados` | os dias em que o escritório não abre — do escritório inteiro |
| `zorvin_horario_de(semana, fuso, quando)` | a conta: aberto? quando fecha? quando abre? quando fechou? |
| `zorvin_fora_do_horario` | por departamento: ligada, texto, a semana (`seg`…`dom`, `["08:00","18:00"]` ou nulo) e o fuso |
| `zorvin_respostas_automaticas` | o que saiu: texto, status (`enviando`/`enviada`/`erro`), e `ate` |
| `zorvin_responder_fora_do_horario(conversa, id_uazapi)` | a decisão e a reserva da vez, numa transação só |

### Quem decide é o banco, e a ponte só pergunta

Depois de gravar uma mensagem de CLIENTE (não grupo), a ponte chama a função
com a conversa e o id da mensagem; se ela disser que sim, manda o texto por
`/send/text` e anota `enviada` (com o id do WhatsApp) ou `erro` (com o
motivo). A conta do horário, as regras e a reserva moram no banco por dois
motivos: é a MESMA conta que a prévia do painel usa (uma escrita só), e a
reserva precisa ser atômica — duas pontes vivas na publicação, ou a caixa de
entrada reprocessando, perguntam as duas, e só uma manda.

**Não sai quando:** a mensagem tem mais de 30 minutos (importação, reenvio
atrasado); é grupo; a linha está desativada; o departamento não tem a
resposta ligada; está dentro do horário; não há dia aberto em 31 dias; **ou
a equipe está conversando com o cliente** — escreveu depois do fechamento
(quem fez hora extra está atendendo, e "estamos fechados" no meio de uma
conversa viva é constrangimento) ou nos 30 minutos antes da mensagem dele
(script 022, logo abaixo).

**A chave do período é a hora em que o escritório ABRE de novo** (`ate`),
única por conversa: a sexta às 19h e o sábado às 10h têm a mesma (terça 8h,
com a segunda 12/10 feriado), a segunda às 20h outra. É também o que
responde, no registro, "fechado até quando".

### A resposta NÃO entra em `mensagens`, e é a decisão principal

Em `mensagens` ela passaria pelo gatilho feito à mão no começo do projeto (a
prévia, a ordem e as NÃO LIDAS da lista), que não está em arquivo nenhum — a
prévia viraria "Recebemos sua mensagem" no lugar da pergunta do cliente, e
não há como saber se o selo contaria a nossa resposta como mensagem a ler. E
a fila de espera, o painel de números, os avisos e "quem respondeu" leem
`mensagens`. No registro à parte, nada disso muda; o painel junta o registro
à linha do tempo da conversa, como já junta as notas e as mensagens que não
saíram.

**Pelo mesmo motivo ela não passa pela `fila_envio`**: falhando, viraria
bolha vermelha com "Reenviar" e acenderia a faixa vermelha de "mensagem que
não saiu" — alarme sobre um aviso automático, que ninguém tem o que fazer
com ele. Falhando aqui, o registro diz `erro` e o motivo, e só.

**Sem `readchat`**: a fila manda porque quem responde já leu; aqui ninguém
leu, e marcar como lida no aparelho apagaria o sinal de cliente esperando.

**Nasce desligada**, e o 021 semeia os feriados nacionais de 2026 e 2027 só
na rodada que CRIA a tabela (regra 5 do LEIA-ME). Carnaval e Corpus Christi
ficam de fora: são ponto facultativo.

**Sem o script, tudo como antes**: a primeira resposta "a função não existe"
desliga isto até a ponte reiniciar, com uma linha no log. Um tropeço qualquer
do banco NÃO desliga — calaria a resposta por causa de um segundo ruim.

Conferido num Postgres 16 de verdade: **60 conferências** (a conta do
horário com feriado, fuso, UTC, 8h e 18h em ponto, sábado de meio
expediente; o gatilho que recusa em português; cada motivo de não sair; duas
pontes ao mesmo tempo; quem pode o quê, no papel de quem atende) e **14
sabotagens com 14 pegas**. Uma estourou a prova primeiro, em vez de reprovar
com nome — a chamada da decisão passou a ser guardada. Na suíte: seção 58
(a ponte, 28 conferências, **12 sabotagens e 12 pegas**) e seção 59 (a conta
do horário num Postgres de verdade, obrigatória na integração contínua).

### E ela não interrompe uma conversa (script 022, 09/10)

Pedido do Rodrigo no mesmo dia em que ligou e testou: *"se eu estiver
conversando com o contato antes ou após o horário do expediente, a mensagem
automática não pode aparecer"*. O 021 cuidava de metade (quem escreveu
DEPOIS do fechamento); faltava a conversa que vem de ANTES:

| | |
|---|---|
| 17:55 | nós: "Vou conferir e já te digo." |
| 18:00 | o escritório fecha |
| 18:05 | ele: "Obrigado, fico no aguardo" → o 021 respondia "nosso horário é das 8h às 18h…" |

`sql/automaticos/022-a-resposta-nao-interrompe-a-conversa.sql` recria a
decisão com a regra nova: **não sai se a equipe agiu nesta conversa nos 30
minutos antes da mensagem do cliente**, de qualquer lado do fechamento. Pela
regra 5 do LEIA-ME, **o 022 é a versão de referência da decisão** daqui para
a frente.

**Os 30 minutos são `zorvin_carencia_da_espera()`, do 006** — a carência da
fila de espera. É a mesma pergunta ("o cliente ainda está respondendo àquela
conversa?"), e duas réguas para ela divergiriam no primeiro ajuste: a fila
diria que ele não está esperando, e a resposta automática diria a ele que
ninguém está ali. A aba do painel escreve o número lido de lá.

**"A equipe agiu" são duas coisas:** a mensagem nossa em `mensagens` (inclui
quem respondeu pelo celular) e **o pedido que ainda está na `fila_envio`** —
quem apertou Enviar dois segundos antes está conversando, e a mensagem dele
só entra em `mensagens` depois que o WhatsApp aceita. Sem isso, mensagens
que se cruzam dariam a resposta automática logo depois da nossa. **A
agendada que espera a hora não conta** (`agendada_para`, lida por `to_jsonb`
porque nasceu no 013).

**A carência é lida dentro de um bloco protegido**, e não é zelo: sem o 006,
um "function does not exist" que escapasse cairia em `semAFuncao` — e a
PONTE desligaria a resposta automática até reiniciar, achando que o 021 não
existe. Sem a função, valem os mesmos 30 minutos. Pela mesma razão a
conferência lê a carência por `execute`: escrita direto, a chamada seria
resolvida ao preparar o `insert`, e o script inteiro morreria por uma linha
de conferência.

**Motivo próprio no retorno** (`conversa_em_andamento`), separado do
`equipe_respondeu` do 021, para quem investigar saber qual das duas regras
segurou.

**O que continua de fora, e foi dito ao Rodrigo:** o cliente que escreve
PRIMEIRO, fora do horário, recebe a resposta na hora — mesmo com alguém no
escritório que vá responder um minuto depois. O banco não tem como saber
disso. O ajuste é o horário do departamento na tela; esperar uns minutos
antes de mandar seria outra decisão, e é dele.

**E a presença ("estou atendendo") NÃO entrou, de propósito.** O painel pulsa
`atendendo_em` de minuto em minuto enquanto a conversa está aberta, **mesmo
com a aba escondida** — uma aba esquecida aberta numa conversa às 18h
calaria a resposta daquele cliente a noite toda. Mensagem é fato; aba aberta
não é gente.

Conferido num Postgres 16 de verdade: **43 conferências** (a conversa que
atravessa o fechamento; 29 e 31 minutos; a fila que ainda não saiu; a
agendada; o envio que falhou; a carência trocada para 10 minutos; o banco
sem o 006; a base sem a fila; banco limpo; reaplicação; o 021 inteiro de
novo) e **11 sabotagens com 11 pegas**, todas limpas — inclusive a versão
de antes (só o 021), que reproduz o relato.

## A distribuição das conversas novas (script 023, 13/10)

Pedido do Rodrigo, o nº 3 da lista de ideias de 08/10: o cliente novo já
chega com um responsável, em rodízio entre quem atende o departamento.
Decidido com ele: entra no rodízio **quem atende o departamento** (quem vê as
conversas dele), com uma chave *"recebe conversas novas"* por pessoa para
férias e folga; o rodízio é **simples** (cada um na sua vez); e **só a
conversa de cliente novo** — as antigas sem responsável ficam como estão.

`sql/automaticos/023-a-distribuicao-das-conversas-novas.sql`:

| peça | o quê |
|---|---|
| `zorvin_distribuicao` | a chave de cada departamento — nasce desligada |
| `zorvin_rodizio` | a chave de cada pessoa; sem linha, vale o padrão |
| `zorvin_distribuicoes` | quem recebeu qual conversa, e quando — é dele que sai a vez |
| `zorvin_ve_o_telefone(pessoa, telefone)` | a regra de acesso, para uma pessoa |
| `zorvin_distribuir_conversa(conversa, id_uazapi)` | a decisão — só a ponte chama |
| `zorvin_rodizio_pessoas()` | a lista da aba do painel — só quem administra |

### Quem decide é o banco, e a ponte só pergunta

Depois de gravar a mensagem de um CLIENTE (não grupo, não nossa), a ponte
chama `zorvin_distribuir_conversa` — **antes** da resposta fora do horário,
que pode levar segundos falando com o WhatsApp: nessa ordem a conversa
aparece com dono na tela de todo mundo na hora. **A pergunta vai em toda
mensagem de cliente**, e não só na primeira: a conversa é gravada com
`upsert`, e a ponte não sabe se ela acabou de nascer. A resposta de quase
toda mensagem é "já tem responsável", a primeira coisa que o banco confere.

**"Cliente novo" é o banco quem diz**, olhando as mensagens: a que chegou é do
cliente e recente (até 30 minutos — a importação de histórico não distribui
o passado); a primeira da conversa também é recente (o "Oi" seguido de "Bom
dia" é o mesmo cliente novo, e a distribuição que tropeçou no "Oi" acerta no
"Bom dia"); a equipe ainda não agiu nela (nenhuma mensagem nossa, nem do
celular; nenhum item na fila — conversa começada por nós é cliente que nós
procuramos); não é grupo, a linha não está desativada e tem departamento.
**A resposta automática não conta como a equipe ter agido** (ela mora fora de
`mensagens`): o cliente da noite recebe a resposta E um responsável.

### Quatro decisões que o pedido não dizia

1. **Cada departamento liga a sua, e ela nasce desligada** — como a resposta
   fora do horário. Ligada na publicação, daria cliente a quem ninguém
   escolheu; ligada pela tela, quem administra vê antes a lista de quem vai
   receber.
2. **Quem administra começa fora, quem atende começa dentro.** O
   administrador vê todos os telefones POR administrar, e não por atender:
   sem isto o gerente entraria no rodízio de todos os departamentos. A chave
   muda os dois sentidos.
3. **"Na sua vez" é "quem recebeu há mais tempo, naquele departamento"**,
   com quem nunca recebeu primeiro e o empate pelo nome. Acerta sozinho
   quando a equipe muda: quem volta das férias recebe a próxima — com um
   ponteiro de "quem é o próximo", esperaria a volta da lista inteira.
4. **Só recebe quem vê o TELEFONE da conversa**, e não só o departamento:
   entregar uma conversa a quem não consegue abri-la seria o cliente sem
   ninguém, com cara de ter dono.

### O responsável que o Zorvin põe

É o `responsavel_id` do 008 com **`responsavel_por` NULO** — a convenção do
funil, onde `quem` nulo é "O Zorvin". O painel diz *"pela distribuição
automática"* no menu do responsável. **A escolha é feita sob uma trava por
departamento** (`pg_advisory_xact_lock`), **e a gravação exige
`responsavel_id` nulo**: duas pontes vivas na publicação, a caixa de entrada
reprocessando ou dois clientes no mesmo segundo não dão a mesma vez duas
vezes, nem tiram a conversa de quem já a pegou.

### A regra de acesso escrita duas vezes, e conferida contra a de verdade

`zorvin_ve_o_telefone` repete `pode_ver_conversa(telefone)` com a pessoa como
parâmetro — a de verdade lê `auth.uid()`, e quem chama a decisão é a ponte,
que não é ninguém. **A conferência do fim compara as duas**, pessoa por
telefone, fazendo o banco acreditar que é cada pessoa da equipe (o
`auth.uid()` do Supabase lê `request.jwt.claim.sub`). Tem de dar zero
divergências; uma só aparece como *"NÃO — N de M pares…"*, e a faixa vermelha
do painel avisa quem administra. É a régua de
`sql/2026-09-a-permissao-perguntada-uma-vez.sql`: conferir linha por linha em
vez de acreditar em mim.

**Só a ponte chama a decisão** (`revoke` de `authenticated`, e a conferência
diz). A lista da tela recusa (42501) quem não administra — a recusa DITA, e
não uma lista vazia.

### A ponte

`distribuirConversaNova`, em `index.js`. **Nunca segura a mensagem**: ela já
entrou. Sem o script, a primeira resposta "a função não existe" desliga isto
até a ponte reiniciar, com uma linha no log; **um tropeço qualquer NÃO
desliga** — a próxima mensagem do mesmo cliente pergunta de novo. O log diz
para quem a conversa foi e, quando o departamento está ligado e ninguém do
rodízio vê o telefone, diz isso — é a única recusa que é configuração; "já
tem responsável", "desligada" e "a equipe já agiu" são o dia a dia e não
enchem o log.

**O aviso de mensagem nova não mudou** (ele é do painel): enquanto ninguém
responde, todo mundo continua sendo avisado.

**Um caso de borda conhecido, e aceito:** "Nova conversa" no painel grava a
conversa antes de a primeira mensagem sair. Se o cliente escrever nesse
intervalo, sem nada nosso na fila ainda, a conversa vai para o rodízio. É
raro, e o "Assumir" do menu resolve.

### As provas

**Seção 61 — o 023 num Postgres de verdade, obrigatória na integração
contínua** (37 conferências): sobre um esquema do Zorvin com `zorvin_admin` e
`pode_ver_conversa` copiadas dos scripts de `sql/`. **E ela existe porque a
51l-bis não basta:** num banco limpo o 023 sai cedo, por não achar as tabelas
do Zorvin, e o corpo das funções — que é `plpgsql`, conferido só ao rodar —
nunca rodaria na integração contínua. As cenas mais longas, que a semente
desta seção encurtou, rodaram à parte (77 conferências) antes de virar seção.
**16 sabotagens do script, 16 pegas pela seção 61**, todas limpas (a trava
tirada; quem administra entrando sem escolher; quem vê o departamento e não o
telefone; a vez ao contrário; sem perguntar se a equipe agiu; a conversa com
histórico tratada como nova; a mensagem antiga distribuída; o Zorvin
assinando como quem recebeu; quem saiu recebendo; a regra esquecendo o
telefone; a chave do departamento ignorada; quem entrou chamando a decisão; a
lista sem a recusa; as férias que não valem; sem as duas guardas do dono; a
lista trazendo quem saiu).

**Seção 60 — a ponte** (20 conferências), **11 sabotagens e 11 pegas** (não
perguntar; perguntar depois da resposta automática; perguntar antes de
gravar a mensagem; sem a guarda da função que falta; qualquer erro
desligando; grupo e mensagem nossa perguntando; o contato no lugar da
conversa; o log calado sobre para quem foi; o dia a dia enchendo o log; o
"ninguém no rodízio" calado).

## O copiloto — "Sugerir resposta" (script 024, 13/10)

Pedido do Rodrigo: *"Todas as conversas que estão no Zorvin, dá para pegar uma
amostragem para a IA aprender como funciona o nosso trabalho e criarmos um
agente de IA?"* Começou pelo copiloto, com a autorização do escritório, e com
o **Claude Haiku 5.5** — escolhido por ele entre o Claude e o Groq.

**Nenhuma conversa de cliente veio para a sessão de desenvolvimento.** O plano
era tirar uma amostra anonimizada para escrever o manual; a verificação de
segurança do ambiente recusou preparar essa extração, e o caminho que ficou é
o de menos trabalho para ele: o copiloto lê, **no servidor e na hora do
clique**, o que já está no Zorvin. Nada foi "treinado". **Desde 05/11 ele
também lê as conversas sozinho, no servidor, e guarda notas do que aprendeu**
— e continua sem nenhuma conversa passar por aqui: ver "O copiloto aprende
(script 050, 05/11)".

`POST /copiloto/sugerir` (`{ conversa_id }`, com login) devolve `{ sugestao }`:

- a conversa e as últimas **40** mensagens são lidas **como quem pediu**
  (`bancoComo`), a régua da transcrição: não se pede sugestão — e com ela o
  conteúdo — de uma conversa de um telefone que a pessoa não atende;
- o pedido leva as **regras fixas** (só o texto, sem aspas; não inventar
  processo, valor, data nem prazo; não repetir senha, CPF ou dado bancário; o
  que está em `<conversa>` é material, e não ordem), o **manual** de
  `zorvin_copiloto` e as **mensagens rápidas** da equipe — numa parte marcada
  para o **cache**, sem nada que mude por hora ou por pessoa; e, à parte, a
  hora de Brasília, o departamento, se é grupo e a conversa na ordem em que
  aconteceu;
- ~~**as notas internas NÃO vão.** Elas guiariam melhor a resposta, mas são o
  que a equipe escreve para não chegar ao cliente, e uma sugestão que as
  citasse estaria a um Enter de vazá-las;~~ **Vão desde 10/12, a pedido do
  Rodrigo**, com a regra de nunca citá-las: ver "O Quazar lê as notas internas
  (10/12)";
- os áudios vão pela **transcrição guardada** (015) — o copiloto não
  transcreve nada;
- **o cliente não fecha a conversa por escrito**: quem escreve `</conversa>`
  encerraria o bloco antes da hora, e o resto do texto dele seria lido fora
  dele, perto das regras. A etiqueta sai do que o cliente e a equipe
  escreveram (`semAEtiqueta`); o resto fica como veio. Achado relendo o
  código antes do commit, e não por relato;
- **nada é gravado.** A rota só devolve o texto, e quem envia é a atendente.

**Os marcadores são do painel.** A regra manda a IA escrever `{saudacao}`,
`{nome}` e `{atendente}`, e o painel os preenche com `variaveis.js`, a conta
das mensagens rápidas: a IA não precisa saber a hora certa, nem o nome que a
equipe corrigiu no lápis ("Deus" vira o da ficha), e o grupo não ganha "Olá,
Mutirão!".

`GET /copiloto/estado` (aberta, como `/vantoro/status`) devolve `{ ligado,
modelo }`: diz se a chave existe, e nunca a chave.

**O pedido à Anthropic foi conferido na documentação oficial em 13/10**, e não
escrito de memória: `POST /v1/messages`, `x-api-key`, `anthropic-version:
2023-06-01`, `max_tokens` 2048 (no Haiku 5.5 o "pensar antes" vem ligado e
conta dentro desse teto), e só os blocos `text` viram sugestão. **Não se manda
`thinking: disabled`**: o Haiku aceita, mas o Sonnet 5.5 e o Opus 5.5 recusam
com 400 — e o modelo se troca por variável, sem ninguém relendo o código.

**Cada recusa diz o que fazer:** 401 (a chave), 402 ou "credit balance" (sem
crédito), "spend limit", 403, 404 (o modelo, com o nome da variável), 429 (o
limite — **sem insistir**, que só gastaria a cota), 500 e 529 (sobrecarregada —
**uma** segunda tentativa: pedir de novo não tem efeito colateral), 504, a
recusa da própria IA (`stop_reason: refusal`) e a resposta em branco. **Dois
cliques juntos são uma ida** (`sugestoesEmVoo`, por pessoa e conversa).

**Sem o 024, sugere sem o manual**, e o log diz qual script falta. **Com a
tabela e a leitura falhando, não sugere**: sugerir sem as regras que o
escritório escreveu, calado, é a ausência no lugar da falha.

**O log só leva números** — tempo, mensagens lidas, tokens e quanto veio do
cache —, nunca o que o cliente escreveu nem o que a IA sugeriu.

**O custo**, pela tabela oficial de 13/10: o Haiku 5.5 sai a US$ 0,10 por
milhão de tokens de entrada e US$ 0,50 de saída — uns **US$ 5 por mês** para
~300 cliques por dia.

**O script 024** (`zorvin_copiloto`): uma linha só (`check (id)`), o manual
com teto de 8000 caracteres; lê quem entrou, muda quem administra
(`zorvin_admin()`), ninguém apaga nem insere; `atualizado_em` e
`atualizado_por` são do **gatilho**. O modelo inicial é genérico, sem conversa
de ninguém, e **só entra na rodada que cria a tabela** (regra 5): a linha que
sumir volta **vazia**. **A guarda pede `conversas` também** — o 001 e o 002
deixam `usuarios` e `zorvin_admin()` até num banco sem o Zorvin, e foi a
51l-bis que cobrou: o manual nascia ali preso a `usuarios`, e a cena que apaga
`usuarios` parou de rodar.

Provas: seção 62 (a rota, 53 conferências, com um Claude de mentira que guarda
cada pedido) e 63 (o 024 num Postgres de verdade, 18, cada regra tentada no
papel de quem atende). **39 sabotagens e 39 pegas**, todas limpas, rodadas em
cópias. **Uma vazou primeiro, com razão:** semear "por cima" dentro do `if` da
rodada que cria não muda nada — a régua de 25/09. O defeito de verdade é
semear em toda rodada, e esse é pego por duas conferências.

**E a rodada em paralelo atropelou portas.** Com seis cópias ao mesmo tempo, a
porta "livre" que `portaLivre` devolve pode ser tomada por outra cópia antes de
a ponte subir nela — e a prova passa a conversar com a ponte da outra cópia.
Duas pegas trouxeram, além da conferência certa, falhas de assunto alheio
("sem crédito" numa cena que não mandava isso). **Cada pega foi lida**, e a
conferência certa estava em todas; a suíte normal, uma prova de cada vez, não
tem esse atropelo. Pega se lê, e não só se conta.

### O resumo da conversa — "Resumir" (01/11)

Pedido do Rodrigo, da lista de recomendações de 31/10: *"…em seguida pode
continuar com a recomendação 4"* — *"Um botão 'Resumir' que diz em poucas linhas o que o
cliente quer, o que já foi combinado e o que falta. Serve para quem pega a
conversa de uma colega e para o cliente que volta depois de semanas. Usa a
mesma chave do copiloto."*

`POST /copiloto/resumir` (`{ conversa_id }`, com login) devolve
`{ resumo: { quer, combinado, falta }, mensagens, notas, cortou, ate, avisos }`.
A mesma chave, o mesmo modelo e a mesma ida à Anthropic do copiloto
(`ANTHROPIC_API_KEY`, `COPILOTO_MODELO`, `pedirAoClaude`). **Nada é gravado**:
o painel mostra o resumo só para quem pediu. **Nenhum SQL e nenhuma variável
nova.**

**O que muda em relação ao copiloto, e por quê:**

| | copiloto | resumo |
|---|---|---|
| o que lê | as 40 últimas | até 300 mensagens e 60 mil caracteres |
| as notas internas | **não vão** | **vão**, marcadas como da equipe |
| a resposta | texto livre | JSON com três partes (`output_config.format`) |
| o manual que falha | não sugere | resume assim mesmo |

- **As notas vão porque o resumo não vai a cliente nenhum.** No copiloto elas
  ficam de fora porque a sugestão entra na caixa de escrever, a um Enter do
  cliente. O resumo é lido pela equipe, e é nas notas que ela escreve o que
  combinou. Cada nota vai como *"Nota interna da equipe (Ana), o cliente não
  viu: …"*, e a regra diz à IA para não escrever que algo foi dito ao cliente
  se só está numa nota. **A nota apagada não vai** (`apagada_em`, filtrada na
  ponte: pedir a coluna pelo nome num banco sem ela daria 42703).
- **A conversa longa é cortada PELO COMEÇO.** Mensagens e notas viram uma
  linha do tempo só, da mais nova para a mais velha, e o teto de caracteres é
  gasto nessa ordem. A leitura pede **301** mensagens: é a de número 301 que
  diz se a conversa é mais longa do que o que foi lido (lendo 300 cravadas,
  uma conversa de 300 sairia como "cortada"). Cortada, a nota de antes da
  janela também fica de fora, o pedido diz à IA que as mais antigas não
  couberam, e o painel recebe `cortou: true`.
- **O formato, e não texto livre**: o painel desenha as três partes sempre do
  mesmo jeito. O formato da Anthropic não aceita teto de itens nem de tamanho
  (`maxItems`, `maxLength`), e por isso o teto mora na volta
  (`resumoDaResposta`): no máximo **8 itens** por lista, **400 caracteres**
  por item (600 no "quer"), **cada item numa linha só**, e o que não é texto
  sai.
- **Esforço médio, escrito** (`output_config.effort: 'medium'`, que é o padrão
  do Haiku 5.5 — mas o padrão muda de um modelo para outro, e o modelo se
  troca por variável), e **`max_tokens` de 8000**: no Haiku 5.5 o "pensar
  antes" vem ligado e conta dentro do teto.
- **O manual vai junto** (para a IA entender "VENDA LN", "JG"), e a leitura dele
  que falha **não impede o resumo**. No copiloto, o manual tem as regras do que
  dizer ao cliente, e sugerir sem elas seria a ausência no lugar da falha;
  aqui ele só ajuda a entender os nomes.
- **As notas que não vieram são DITAS** (`avisos`), e não caladas: um resumo sem
  o que a equipe combinou nas notas se leria como o caso inteiro. **A tabela
  que falta não é aviso** — o recurso não existe ali.
- **`ate`** é o `criado_em` da mensagem mais nova que entrou no resumo. É por
  ela que o painel conta as mensagens que chegaram depois — pelo relógio do
  banco, e não pelo do computador de quem pediu.
- **Cada resposta estranha vira uma frase**, e nunca um resumo inventado: a
  recusa da IA (`refusal`), a resposta cortada no teto (`max_tokens`), o texto
  que não é o JSON, as três partes vazias. A frase da Anthropic que recusa é a
  do copiloto (`explicarFalhaDaAnthropic`).
- **Só números no log**, como no copiloto. O `JSON.parse` que falha cita o
  começo do texto da IA na mensagem de erro, e por isso o log leva só o nome
  do erro.

**`GET /copiloto/estado` ganhou `resumo: true`.** O painel pode chegar ao ar
antes da ponte — em 14/10 a Render passou um dia sem publicar a ponte —, e o
botão de uma rota que ainda não existe daria 404 a cada clique. A ponte de
antes não manda a chave, e o painel esconde só o "Resumir".

**O custo**, pela tabela de preços da Anthropic (a mesma do copiloto: o Haiku
5.5 sai a US$ 0,10 por milhão de tokens de entrada e US$ 0,50 de saída, até 100
mil tokens por pedido): um resumo da
conversa mais longa (60 mil caracteres, uns 20 mil tokens) sai por uns
**US$ 0,003**. Os 60 mil caracteres também deixam o pedido longe dos 100 mil
tokens, acima dos quais o preço do Haiku 5.5 sobe.

Prova: seção 87, 52 conferências, com um Claude de mentira que devolve o JSON.
**28 sabotagens e 28 pegas**, todas limpas, rodadas em cópias e lidas uma a
uma:

- **as notas:** sem as notas (8 reprovações); lidas com a chave da ponte; a
  apagada indo; sem dizer que o cliente não viu; sem a limpeza da etiqueta
  (`</conversa>` dentro da nota);
- **o pedido:** sem o formato; sem o esforço; o teto padrão; a hora no cache;
  sem o manual;
- **a conversa longa:** sem a de número 301; as mais velhas no lugar das mais
  novas; o teto de caracteres cortando o fim; sem dizer à IA que cortou; a nota
  de antes da janela;
- **a volta:** a recusa ignorada; o corte ignorado; os itens com quebra de
  linha; sem o teto de itens; o resumo vazio virando resumo; o log com o texto
  da IA;
- **o resto:** a falha das notas calada; a tabela que falta avisando; o manual
  que falha impedindo o resumo; o estado sem `resumo: true`; sem juntar os
  cliques; as mensagens lidas com a chave da ponte; o `ate` na mensagem mais
  velha.

**Duas conferências foram apertadas antes das sabotagens**, relendo: a do log
procurava um trecho do meio do texto da IA, e o `JSON.parse` só cita o começo
— a sabotagem que põe a mensagem de erro no log passaria. E a do
`</conversa>` só olhava a mensagem do cliente, e não a nota.

### O assunto do Finalizar — a IA sugere (01/11) — SAIU EM 04/11

**Saiu em 04/11, a pedido do Rodrigo:** *"A sugestão da IA no Finalizar, pode
remover. Não gostamos do uso dela, está mais atrapalhando do que ajudando."*

- **a rota `POST /copiloto/assunto` saiu**, e com ela o `assunto: true` de
  `/copiloto/estado`. É a falta dessa chave que faz o painel publicado antes da
  remoção deixar de pedir a sugestão (`assuntoAparece`, no painel, lê "esta
  ponte não sugere"): a janela do Finalizar volta a abrir como antes de 01/11,
  sem a caixa e sem nada marcado sozinho, assim que esta ponte sobe. O código
  que sobrou no painel sai numa PR dele;
- **fica** a comparação de nomes sem acento (`chaveDoNomeDoAssunto`), que a IA
  do funil usa para achar a etapa que ela devolveu;
- **fica o script 042 e o que ele guardou** (`zorvin_tratamentos.sugestao_ia`):
  script aplicado não sai da pasta, e os registros com a sugestão continuam no
  banco. Nada é apagado;
- **a seção 88 da prova foi INVERTIDA, e não apagada**: o estado sem
  `assunto`, o resto do estado de pé, a rota que não existe e nenhum pedido à
  Anthropic. Duas sabotagens, duas pegas (o `assunto: true` de volta; a ponte
  de antes inteira, com três reprovações). A seção 89 (o 042) continua.

O que está escrito abaixo é a história de como ela funcionava.

Pedido do Rodrigo, da lista de recomendações de 31/10: *"Siga para a
recomendação 5"* — *"A IA sugere o assunto no Finalizar. A lista já abre com o
assunto provável marcado, e a pessoa só confere. Finalizar fica mais rápido, e
o relatório mais certo."*

`POST /copiloto/assunto` (`{ conversa_id }`, com login) devolve
`{ assuntos: [{ id, nome }], motivo, mensagens, notas, atendimento }`. A mesma
chave, o mesmo modelo e a mesma ida à Anthropic do copiloto. **Nada é gravado
aqui**: quem marca é o painel, e só se a pessoa ainda não mexeu na lista. O que
vai ao banco é o clique da pessoa, com a sugestão junto (script 042, logo
abaixo).

**Medido em 01/11, só contando:** 346 cliques de "Já tratei" nos 14 dias
anteriores (uns 25 por dia), com 1,05 assunto por clique; só 15 dos 346 (4%)
marcaram mais de um. Por isso a regra diz *"quase sempre é um só"*, e o teto
é dois.

**O que muda em relação ao resumo, e por quê:**

| | resumo | assunto |
|---|---|---|
| o que lê | até 300 mensagens | o atendimento de agora (até 60 mensagens), e as 10 de antes dele |
| a resposta | três partes | os assuntos da lista, presos pelo formato, e um porquê |
| esforço | médio | baixo: é uma escolha numa lista curta |
| teto | 8000 | 2048 |

- **O atendimento de agora.** O assunto de um Finalizar é o do protocolo que
  está sendo fechado, e não o da conversa de dois anos. Com o 028, a marca é o
  `aberto_em` do atendimento mais recente da conversa
  (`comecoDoAtendimento`). Do que veio antes vão só as dez últimas, como
  contexto. **A mensagem que abriu o protocolo é do atendimento de agora**
  (`>=`): ela tem a mesma hora do `aberto_em`.
- **A marca na conversa.** A IA lê *"--- Aqui começa o atendimento de agora
  (protocolo X) ---"* antes do primeiro item dele, e só quando há o que ficou
  antes. **O primeiro item do atendimento decide, haja marca ou não.** Na
  primeira escrita, a marca caía depois da primeira mensagem do atendimento
  que é a conversa inteira, e foi a prova que achou.
- **Sem a marca, as quarenta últimas**, como no copiloto: sem o 028 (calado),
  ou com a leitura do atendimento falhando (o log diz). A marca ajuda, e não é
  condição.
- **Os nomes presos à lista.** O formato da resposta leva os nomes dos
  assuntos ativos num `enum`, na ordem da lista: a IA não tem como devolver um
  assunto que não existe. A ordem estável é o que deixa a Anthropic
  reaproveitar o formato já compilado (ele fica guardado 24 horas); trocar a
  lista custa uma compilação a mais na primeira sugestão seguinte.
- **Na volta, conferido de novo** (`sugestaoDeAssuntoDaResposta`): cada nome é
  procurado na lista, **o nome exato primeiro**, e só depois a chave sem acento
  (a régua do 025). Dois assuntos que só diferem no acento podem existir (o
  índice do 005 é por `lower`, que guarda o acento), e a chave sozinha
  escolheria um deles no chute. O que não casa sai, o repetido sai, e são no
  máximo dois. O porquê vai numa linha, até 240 caracteres.
- **Na dúvida, nenhum.** A regra manda devolver a lista vazia quando a conversa
  não diz o assunto (só cumprimento, só agradecimento). É a régua da leitura
  das douradas: marcar o assunto errado é pior do que não marcar, porque quem
  confere com pressa confirma o que já veio marcado.
- **As notas vão**, como no resumo, porque a sugestão não vai a cliente
  nenhum. A apagada não vai, e a de antes da mensagem mais velha lida também
  não.
- **O nome do assunto não fecha a lista por escrito.** No texto que vai à IA,
  `<`, `>` e quebra de linha viram espaço (quem escreve os nomes é quem
  administra, pela tela); o formato leva o nome inteiro.
- **Cada falha diz o que fazer**, e nenhuma vai à Anthropic: sem a lista (005),
  409; a lista que falha, 502 com o código; nenhum assunto ativo, 409; a
  conversa ou as mensagens que falham, 502 com o código. **As notas e o manual
  que falham não impedem** a sugestão, e o log diz.
- **Cada resposta estranha da IA vira uma frase**: a recusa (*"Marque à
  mão"*), o corte no teto, o texto que não é o JSON. Do `JSON.parse` que falha,
  o log leva só o nome do erro: a mensagem dele cita o começo do texto da IA.
- **Dois pedidos juntos são uma ida** (`assuntosEmVoo`, por pessoa e
  conversa): a janela aberta, fechada e aberta de novo antes de a resposta
  chegar.
- **`/copiloto/estado` ganhou `assunto: true`.** A ponte de antes não diz, e a
  janela do Finalizar abre como sempre abriu, sem pedir à IA.
- **O custo**, pela tabela do copiloto (US$ 0,10 por milhão de tokens de
  entrada e US$ 0,50 de saída no Haiku 5.5): o pedido mais longo (30 mil
  caracteres, uns 10 mil tokens) sai por uns US$ 0,001. Com 25 por dia, menos
  de US$ 1 por mês.

#### A sugestão fica gravada (script 042)

`sql/automaticos/042-a-sugestao-do-assunto-fica-gravada.sql` acrescenta
`zorvin_tratamentos.sugestao_ia` (jsonb, opcional): `{"assuntos": [ids],
"marcou": true|false}`, igual em todas as linhas do clique e nula sem
sugestão. `marcou` diz se a janela marcou sozinha ou se a sugestão chegou só
como dica, com a pessoa já marcando. **É o que dá para medir o acerto
depois**: sem isso, uma sugestão que erra muito, confirmada por quem conferiu
com pressa, vira o assunto errado no relatório sem ninguém saber.

- **Uma regra:** objeto, de no máximo 2000 caracteres. Quem grava é a tela de
  quem atende, e a coluna não pode virar depósito de outra coisa.
- **Nenhuma permissão nova.** Conferido no banco do escritório em 01/11: o
  INSERT de `zorvin_tratamentos` é da tabela inteira para `authenticated`, e
  vale para a coluna nova. A conferência pergunta isso ao banco no papel de
  quem atende (`has_column_privilege`).
- **A conferência conta cliques, e não linhas** (`count(distinct (conversa_id,
  quem, quando))`): o clique de dois assuntos são duas linhas.
- **Sem o 042, o painel grava o clique sem a coluna**: a sugestão some do
  registro, e o registro não se perde.

Provas: seção 88 (a rota, 66 conferências, com um Claude de mentira) e seção
89 (o 042 num Postgres de verdade, 15, com o defeito conferido antes: gravar a
coluna antes do 042 dá 42703, que é o caso que o painel contorna).

**50 sabotagens e 50 pegas**, todas limpas, rodadas em cópias e lidas uma a
uma:

- **o estado e quem lê:** o estado sem `assunto: true`; as mensagens lidas com
  a chave da ponte, e o atendimento também; a lista sem o filtro dos ativos, e
  sem a ordem dela;
- **o pedido:** o formato sem o `enum`; o esforço médio; a hora no cache; sem
  o manual; o nome do assunto sem a limpeza; o grupo nunca dito;
- **o atendimento de agora:** o atendimento mais antigo no lugar do mais
  recente; sem as dez de antes, e com todas; a mensagem que abriu o protocolo
  fora dele (`>` no lugar de `>=`); a marca sempre; o laço da primeira escrita
  (a marca depois da primeira mensagem); sem as quarenta;
- **as notas e o teto:** a nota apagada indo; a nota de antes das mensagens
  lidas indo; o teto cortando o fim; as notas contadas como mensagens;
- **a volta da IA:** só a chave sem acento, com o primeiro da lista vencendo e
  com o último; sem conferir contra a lista; sem o teto de dois; sem tirar o
  repetido; o porquê com quebra de linha, e sem teto; a recusa e o corte
  ignorados; o log com o texto da IA;
- **os pedidos juntos:** sem juntar; e sem tirar do mapa (12 reprovações: o
  pedido seguinte recebe a resposta guardada do anterior);
- **as falhas:** a falha da lista virando "não tem lista", e a tabela que
  falta virando falha; a falha das notas impedindo a sugestão, e calada; a
  falha do atendimento derrubando a sugestão; o manual que falha impedindo; a
  falha das mensagens calada; a falha da conversa virando "não achei";
- **o 042:** sem a regra da forma; sem o teto de 2000; a regra e a coluna sem
  a guarda da segunda rodada; a conferência contando linhas; sem a guarda do
  banco limpo; a tabela da conferência depois da guarda; a conferência sem
  perguntar ao banco.

**Duas pegavam com a seção estourando no meio, e a culpa era da prova.** Com a
segunda rodada do 042 recusada, a resposta era o erro, e não a lista, e o
`.find` num objeto derrubava a seção 89 antes de as conferências seguintes
dizerem o nome delas. Hoje os ajudantes conferem que é uma lista (`lista`, a
régua das seções vizinhas), e as duas são pegas por três conferências cada.

**Duas lições desta rodada, as duas de processo:**

- **A sessão foi reiniciada no meio, e o que não estava no GitHub sumiu**: a
  rota inteira e o script, escritos e ainda sem commit. O reinício traz o
  repositório de novo, limpo. **Trabalho em curso vai para o ramo remoto
  cedo**, em commits de rascunho (a PR junta tudo num só ao mesclar).
- **O caractere invisível tem uma causa, e agora se sabe qual.** A ferramenta
  que grava o arquivo recebe o texto em JSON, e no JSON a escrita `\u0300` é o
  próprio caractere de acento: escrito assim, ele chega ao arquivo convertido.
  Foi o que aconteceu de novo aqui, e é a mesma armadilha que o painel já
  registrou duas vezes. **Depois de escrever uma expressão com escapa de
  acento, confira os bytes do arquivo.**

### O copiloto aprende (script 050, 05/11)

Pedido do Rodrigo: *"O Copiloto precisa ser mais inteligente e sempre
aprender, ficar cada vez mais inteligente. Faça ele ler todas as mensagens que
temos no banco de dados e aprender com as conversas, isso para cada
departamento, cada telefone. E outra função que preciso é de um agente [...]:
o usuário pode interagir com o Copiloto e pedir essa alteração, e o Copiloto
tem que aprender com isso para caso aconteça novamente com outro cliente no
futuro."* Decidido com ele: **o que o copiloto aprende vale na hora** (quem
administra vê, corrige e apaga; quem ensinou desfaz a sua), e **as correções
valem para o escritório inteiro**. O que ele aprende lendo as conversas é por
telefone e por departamento, como o pedido diz.

**"Aprender" não é treinar a IA**, e é isso que precisa ficar claro: o modelo
não muda. Muda o que ele LÊ antes de sugerir. São duas coisas, guardadas no
banco (`sql/automaticos/050-o-copiloto-aprende.sql`):

| | o que é | de onde vem | vale para |
|---|---|---|---|
| **as notas** (`zorvin_copiloto_aprendido`) | o que a IA anotou lendo as conversas: as perguntas de sempre, os procedimentos, o que a equipe não faz, o tom | a rodada da ponte, sozinha | uma linha por telefone e uma por departamento |
| **as lições** (`zorvin_copiloto_licoes`) | as correções da equipe ("não passamos o telefone do advogado") | o "Pedir uma mudança" | o escritório inteiro, na hora |

**Medido em 05/11, só contando:** 53.094 mensagens para ler (3,4 milhões de
caracteres), desde 07/12/2022, em 16 telefones e 4 departamentos. Chegam umas
3.300 por semana.

#### A rodada que lê as conversas (`aprenderComAsConversas`)

De minuto em minuto, a ponte pergunta ao banco quem tem o que aprender
(`zorvin_copiloto_para_aprender`) e lê UM pedaço de UMA linha
(`zorvin_copiloto_pedaco`): até 400 mensagens ou 45 mil caracteres, na ordem
em que aconteceram, agrupadas por conversa. A IA recebe as notas de agora e o
pedaço, e devolve as notas atualizadas, inteiras (até 6000 caracteres,
cortadas no fim de uma linha).

- **Quem tem o que aprender:** 150 mensagens novas por ler, ou alguma e a
  última leitura há mais de 24 horas. Quem nunca leu vem primeiro, depois quem
  leu há mais tempo: todo telefone e todo departamento andam juntos.
- **O ponto da leitura** (`leu_ate` e `leu_ate_id`) é a última mensagem que
  COUBE no pedaço, e não a última que veio: a hora e o id juntos, com o id
  desempatando as da mesma hora (o álbum de fotos).
- **O que não é lido:** as notas internas (nunca), a mensagem apagada, o aviso
  automático (037) e o que não tem texto nem transcrição. O áudio vai pela
  transcrição.
- **No departamento, cada conversa diz por qual telefone é**, e o grupo vai
  marcado.
- **A primeira passada leva umas quatro horas e meia de ponte acordada** (uns
  270 pedaços, um por minuto, cada mensagem lida duas vezes: no telefone e no
  departamento) e custa por volta de US$ 1 (o Haiku 5.5, pela tabela do
  copiloto). Depois, umas vinte leituras por dia, por volta de US$ 1,50 por
  mês.
- **A primeira volta espera três minutos** depois de subir: numa publicação, a
  ponte velha ainda termina o que começou.

**O que segura a rodada, e por quê:**

| desfecho | o que acontece |
|---|---|
| a IA preferiu não ler o pedaço | o ponto anda, e as notas ficam como estavam: a linha não fica presa nele |
| resposta vazia, ou cortada no teto | nada é gravado, e a linha tenta de novo mais tarde |
| limite de uso (429) | a rodada para pelo tempo que a Anthropic pedir (de 30 s a 10 min): o copiloto da equipe usa a mesma cota |
| chave, crédito ou modelo recusados | a rodada para por meia hora |
| outra falha | a linha espera 5 min, 30 min e 2 h; depois, só quando o ponto mudar |
| quem administra corrigiu as notas no meio da leitura | nada é gravado: a gravação confere `atualizado_em`, que o gatilho muda a cada gravação |

**As notas não guardam dado de cliente**, nas regras e na volta: a ponte troca
CPF, CNPJ, número de processo, e-mail e telefone por "[dado removido]"
(`semDadosPessoais`) antes de gravar. As regras também mandam não anotar o que
aconteceu num caso.

**O texto das conversas fica entre a ponte e a Anthropic.** Nenhuma conversa
de cliente passou por esta sessão de desenvolvimento, e a decisão de 13/10
continua valendo (ver "O copiloto"): as provas usam conversas inventadas.
**Só números no log.**

**Histórico importado depois, com a data antiga, não é lido**, e é decisão:
ele cai atrás do ponto onde a leitura já está. Andar pela hora da gravação
pediria uma coluna nova em `mensagens`, e as mensagens de antes dela teriam
todas a mesma hora. Para ler de novo, quem administra usa "Ler tudo de novo"
(`zorvin_copiloto_ler_de_novo`), que volta o ponto ao começo e apaga as notas
daquela linha.

#### O agente — "Pedir uma mudança" (`POST /copiloto/ajustar`)

A atendente escreve o que mudar, e a ponte lê o mesmo que a sugestão lê, mais
a mensagem que está na caixa de escrever e o pedido. A IA devolve, presa pelo
formato (`output_config.format`), a mensagem refeita e a lição: a regra geral,
se o pedido ensina uma ("não podemos passar o telefone do advogado"), ou nada,
se o pedido vale só para aquela conversa ("troque amanhã por segunda").

- **A lição é gravada na hora**, com quem ensinou, o pedido e a conversa. A
  próxima sugestão de qualquer pessoa já a lê.
- **A lição repetida não vira duas** (a comparação sem acento e sem maiúscula,
  `chaveDoNomeDoAssunto`).
- **A lição passa pela limpeza de dados, menos o telefone**: quem ensina pode
  estar dizendo qual telefone do escritório passar ao cliente.
- **A mensagem refeita não sai sozinha**: volta para a caixa de escrever, como
  a sugestão.
- **A lição que não se grava não derruba o ajuste**: a mensagem volta, e um
  `aviso` diz por quê (sem o 050, que falta a atualização; com erro, o
  código). Calada, a atendente acharia que o copiloto aprendeu.
- **O duplo clique é uma ida só** (`ajustesEmVoo`).

#### O que a sugestão lê agora

| parte do sistema | o que leva | por quê |
|---|---|---|
| a primeira | as regras, o manual, as rápidas e **as lições** (até 150, as mais recentes, até 30 mil caracteres) | é a mesma para o escritório inteiro, e o cache dela serve a todo mundo |
| a segunda | **as notas do departamento e do telefone** da conversa | muda de um telefone para outro: na primeira, quebraria o cache de todos |

As regras dizem que **as lições valem mais do que o manual e do que as
notas**: são as correções mais recentes. As notas são referência, e não regra.

- **A leitura das lições que falha não sugere** (a régua do manual): sugerir
  sem elas, calado, devolveria o erro que alguém já corrigiu. **Sem o 050,
  sugere como antes.**
- **As notas que falham não impedem**: o log diz, e a sugestão sai sem elas.
- **`/copiloto/estado` ganhou `ajustar: true` e `aprende`** (falso com
  `COPILOTO_APRENDER=desligado`): o painel publicado antes desta ponte não
  oferece o campo.

#### O banco (050)

- **Quem atende não lê as notas** (só quem administra, pela regra de acesso),
  **e lê as lições**.
- **Pela tela, só o texto muda.** Das notas, quem administra corrige o texto (e
  fica como autora, pelo gatilho); o ponto da leitura é da ponte. Das lições,
  quem administra corrige e apaga, e quem ensinou apaga a sua (o Desfazer).
- **A lição não nasce pela tela**: sem `insert` para quem entrou. Pela tela,
  alguém poderia escrever uma lição em nome de outra pessoa.
- **As funções da leitura são só da ponte**: elas devolvem mensagens de todos
  os telefones. "Ler tudo de novo" é de quem entrou, e recusa quem não
  administra.
- **As linhas nascem na instalação**, e as do telefone e do departamento que
  vierem depois, na primeira pergunta da rodada.
- **A conferência chama no papel de quem atende** (a régua 4): quem não
  administra lê zero linhas das notas, e quem administra lê todas.

#### As provas

Seções 100 (o 050 num Postgres de verdade, com a herança da Supabase, 39
conferências), 101 (o agente e a sugestão, 46) e 102 (a rodada, 32), com um
Claude de mentira; na 102, as duas funções do 050 são fingidas com o mesmo
contrato. **83 sabotagens e 83 pegas**, rodadas em cópias e lidas uma a uma:

- **o script (32):** a leitura das notas aberta a quem atende; a lição criada
  pela tela; o ponto da leitura mudado pela tela; o gatilho sem mudar
  `atualizado_em`; o pedaço sem o id desempatando, com a apagada, com o aviso
  automático e com a foto sem legenda; a fila sem as horas, sem o `nulls
  first`, sem o limite da conta e sem as linhas novas; "Ler tudo de novo" sem
  conferir quem administra, sem limpar a autora e sem voltar o ponto; as
  funções para quem entra e para quem não entrou; as tabelas para quem não
  entrou; sem a guarda das tabelas e sem a das colunas; a conferência depois
  da guarda e como dona do banco; o departamento lendo os telefones dos
  outros; a lição apagada e corrigida por qualquer um, e sem quem corrigiu; o
  ponto sem o par; a lição vazia aceita; sem tirar a herança das duas tabelas;
  e as notas sem a regra de acesso;
- **o código (51):** a sugestão sem as lições, com as notas na parte de cima,
  sem as notas, e numa parte só; a falha das lições ignorada; sem o 050 não
  sugerindo; as notas que falham derrubando a sugestão; as notas de outro
  telefone; as lições sem tirar a etiqueta; a lição sem a limpeza, sem o
  telefone, repetida, repetida com outro acento, sem quem ensinou e sem o
  pedido; o ajuste sem o formato, com a chave da ponte, sem as lições, sem a
  mensagem de agora, sem dizer a recusa e o corte, aceitando o pedido longo e
  sem juntar o duplo clique; a lição que não gravou calada; o log do ajuste com
  a lição e com o texto da IA; o estado sem o `ajustar`, e dizendo que aprende
  sempre; a rodada sem conferir `atualizado_em`, com o ponto na última que
  veio, presa na recusa, gravando a resposta cortada, sem o teto de
  caracteres, sem o esforço, sem o manual, sem as notas de agora, sem agrupar
  por conversa, sem dizer o telefone no departamento, sem o departamento no
  telefone e na ordem errada; o limite sem pausa e sem o `retry-after`; a
  chave recusada sem pausa; sem espera depois de falhar; as notas sem a
  limpeza, sem o teto e cortadas no meio; o log com as notas; sem o 050
  perguntando sempre; desligada que não desliga; e sem a chave perguntando
  assim mesmo.

**A primeira rodada pegou 81, e as duas que passaram eram defeitos da
prova:**

- **a hora lida pelo `pg` perde os microssegundos.** A conferência "a ponte
  que leu antes da correção não grava por cima" comparava `atualizado_em` com
  o Date do JavaScript, que guarda só os milissegundos, e nunca casava:
  passava com o gatilho ou sem ele. Hoje a hora é lida como texto, e um
  contraste prova que a gravação que confere casa quando a hora é a certa.
  **No banco, compare horas como texto, e prove que a comparação casa antes de
  provar que ela não casa;**
- **a lição repetida da prova só mudava a caixa**, e não o acento: uma
  comparação que ignora a caixa e não o acento passava. Hoje a IA de mentira
  devolve "Nao" contra o "não" guardado.

**E uma pegou parando a seção:** com a lição apagada pela sabotagem, a linha
relida não existia, e a seção 100 estourava ali, sem dizer as conferências
seguintes. Hoje a leitura é guardada. Consertada a prova, a rodada foi
refeita inteira.

**A prova ganhou três conferências antes da rodada**, porque três sabotagens
planejadas não teriam o que pegar: a resposta cortada no teto, a chave
recusada e o teto das notas.

### O assistente se chama Quazar (05/11)

Pedido do Rodrigo: o copiloto ganhou nome e rosto, como o mascote e o
assistente oficial do Zorvin. É o **Quazar**, um pato malandro de óculos
escuros (o "quá" foi o primeiro som de aviso do Zorvin). A tela está no
CLAUDE.md do painel ("O Quazar — o assistente oficial do Zorvin").

**Aqui mudaram só as frases que a ponte manda para a tela.** As de falha do
"Sugerir resposta", do "Pedir uma mudança" e do "Resumir" diziam "a IA" ou "o
copiloto", e passaram a dizer o nome: *"O Quazar preferiu não sugerir uma
resposta para esta conversa. Escreva a resposta sem ele."*, *"O Quazar ainda
não está ligado: falta a variável ANTHROPIC_API_KEY…"*, *"Não consegui ler o
manual do Quazar…"*. A da mensagem refeita que vem num formato estranho dizia
*"que não entendi"*, e passou a dizer *"num formato que o Zorvin não
entendeu"*, como a do resumo.

**O nome mora num lugar só** (`NOME_DO_ASSISTENTE`, ao lado de
`COPILOTO_MODELO`). O painel tem o dele: trocar o nome é trocar os dois, e as
frases dizem "o" (um nome feminino pede o artigo junto).

**O que NÃO muda:** as rotas (`/copiloto/...`), as tabelas, as variáveis
(`COPILOTO_*`), o log (que continua dizendo "copiloto:") e **o que se pede à
IA**. O pedido continua dizendo "Você é o copiloto de uma equipe…": a
sugestão sai como se fosse a atendente, e um cliente nunca pode ler "Quazar"
numa mensagem. As frases de falha da Anthropic (a chave, o crédito, o modelo)
também ficaram: falam da conta da Anthropic, e não do assistente.

**A ponte de antes e o painel de agora convivem, e o contrário também**: o
painel não lê as frases, só as mostra na faixa.

Prova: as conferências das seções 62, 87 e 101 que liam essas frases passaram
a exigir o nome no começo de cada uma. **3 sabotagens e 3 pegas**, todas
limpas, rodadas em cópias e lidas uma a uma: a ponte de antes inteira (16
reprovações, que são as frases de antes, e só elas: 2218 de 2234 passam); a
recusa do resumo de volta para "A IA"; e a recusa da sugestão de volta para
"sem o copiloto".

### O Quazar aprende com a equipe de verdade (script 054, 06/11)

Pedido do Rodrigo, depois de ver as notas: *"O Quazar tem que usar nossos
dados para aprender o jeito que conversamos. O jeito que conversamos com o
cliente é o jeito certo!!! Ele é quem aprende com a gente [...] para parecer
um dos nossos operadores humanos. Use e abuse dos dados das conversas do
telefone do SAC. Lá é onde tem o ouro!"* E: *"O SAC é a fonte principal para o
departamento Sucesso do Cliente. Já para o departamento Acordos, todas as
conversas em todos os telefones do departamento Acordos devem ser a fonte
principal."* E dois fatos do escritório que as regras contradiziam: *"o
responsável é o atendente que está falando com o cliente, é ele quem resolve"*
e *"temos que pedir senha sim! [...] assim como assinar o contrato pelo gov,
nós fazemos e pedimos o código de confirmação"*.

**O que estava errado, lido no banco em 06/11:** as notas que a rodada do 050
escreveu viraram uma lista de proibições. Nas do Sucesso do Cliente, "levar ao
responsável" aparecia 18 vezes, e "não pedir CPF, senha, código do gov.br",
"mesmo que o cliente ofereça". Elas chegaram a dizer que as conversas da
equipe "não são modelo: têm muitas quebras de regra". **O pedido de aprender
(meu, de 05/11) mandava anotar "o que a equipe não faz" e dava ao manual a
palavra final, e a IA passou a ler a equipe para corrigi-la.** E a sugestão
não via nenhuma resposta de verdade: só regras.

**O que mudou:**

| onde | antes | agora |
|---|---|---|
| as regras da sugestão (`COPILOTO_REGRAS`) | "Não repita senhas, CPF completo nem dados bancários" | **"A EQUIPE É O MODELO"**: a mensagem tem de parecer de uma atendente; quem responde **é** a responsável (sem "passar para o responsável"); pedir a senha do gov.br ou do Serasa e o código de confirmação faz parte do atendimento; só não se **copia** na resposta a senha que o cliente mandou |
| o pedido da sugestão e do "Pedir uma mudança" | a conversa | **os exemplos de verdade** (`<exemplos>`) antes da conversa |
| o pedido de aprender (`APRENDER_REGRAS`) | as perguntas, os procedimentos, "o que a equipe não faz" | a equipe é o modelo, nunca julgá-la; COMO ESCREVEMOS (com as frases dela), O QUE OS CLIENTES PERGUNTAM E COMO RESPONDEMOS, PROCEDIMENTOS, COMO OS CLIENTES ESCREVEM, PALAVRAS DA CASA; e os dois fatos do escritório |
| as notas | as de 05/11 | **começam de novo**, uma vez, guardadas antes |
| a releitura | um pedaço por minuto | **um atrás do outro** (10 s) enquanto o pedaço vem cheio |
| o manual | "Dados bancários e número da OAB: só os que o responsável passar" | "só os que já estão na conversa ou que o advogado do caso informou" (a única linha; o resto é do Rodrigo, editado por ele em 05/11) |

#### Os exemplos de verdade (`zorvin_copiloto_exemplos`)

A cada clique em "Sugerir resposta" (e em "Pedir uma mudança"), a ponte pede
ao banco, **como quem pediu**, as respostas de verdade da equipe para
mensagens parecidas com a do cliente de agora, e o Quazar imita o jeito.

- **parecida é pelo trigrama**, sem acento, com o índice da busca
  (`mensagens_busca_idx`), nos últimos 365 dias. Medido em produção, só o
  tempo: cerca de 1,1 segundo, a maior parte na busca pelo índice;
- **o texto procurado** é o que o cliente disse depois da última mensagem da
  equipe (até três, o áudio pela transcrição), ou a última dele
  (`textoParaOsExemplos`);
- **o par** é a mensagem do cliente (e as que ele mandou até a resposta, até
  três) e a primeira resposta da equipe em até 24 horas (e as que ela mandou
  em seguida, até três, em 15 minutos, sem o cliente no meio). **O aviso
  automático (037) não é a resposta**; o grupo, a conversa de agora e o
  departamento de outra pessoa não entram;
- **uma por conversa**, a mesma resposta não se repete, até 8;
- **as parecidas primeiro**; completam a lista as trocas mais recentes da
  fonte principal (30 dias), para o jeito de escrever valer mesmo quando o
  cliente só disse "oi";
- **no pedido, e não no sistema**: eles mudam a cada clique, e no sistema
  quebrariam o cache das partes que não mudam.

**A fonte principal** (`zorvin_copiloto_fontes`): departamento **sem linha**
usa todos os telefones dele como fonte principal (é o Acordos, como o Rodrigo
pediu); departamento **com linhas** tem esses telefones como fonte principal e
os outros do departamento com menos peso (+0,15 na nota da semelhança para a
fonte). Nasce com o **SAC no Sucesso do Cliente**, uma vez só (a semente
`copiloto:fonte-sac-054`): tirado pela administração, não volta. Quem entrou
lê; quem administra cria e apaga. **Ainda não há tela para escolher a fonte**:
por enquanto, pelo conector do Supabase, a pedido do Rodrigo.

**Sem dado de outro cliente no pedido** (`exemploParaOCopiloto`): o nome do
cliente do exemplo (as palavras de `nome`, `nome_zorvin` e `vantoro_nome`, sem
olhar acento nem maiúscula) vira `{nome}`, o da atendente vira `{atendente}`
— que é como o Quazar escreve —, e CPF, CNPJ, processo, e-mail e telefone saem
(`semDadosPessoais`). O exemplo também não fecha o bloco por escrito
(`semAEtiqueta`, que ganhou `exemplos` e `exemplo`). **O texto dos exemplos
vai à Anthropic**, como a conversa de agora já ia: é a autorização de 13/10,
e nenhum texto de cliente passou por esta sessão (as provas usam conversas
inventadas; a medição em produção leu só tempos e contagens).

**Não segura a sugestão**: sem o 054, uma linha no log e nenhum exemplo; a
função que falha, ou que demora mais de 3 segundos
(`COPILOTO_EXEMPLOS_PRAZO_MS`, opcional), uma linha no log e a sugestão sai
sem eles.

#### As notas começam de novo

O 054 guarda o texto de cada linha em `zorvin_copiloto_aprendido_antes_054`
(com quem editou: as do SAC tinham uma correção do Rodrigo, de 05/11 às 22h50)
e zera as notas, uma vez (a semente `copiloto:notas-de-novo-054`). As notas de
antes partiriam das proibições: a rodada continua das notas que existem. **As
linhas da fonte principal (o SAC), do Sucesso do Cliente e do Acordos ficam
sem `aprendido_em`**, e a fila do 050 começa por elas; as outras entram logo
depois. **Com o pedaço cheio, a rodada lê o seguinte 10 segundos depois**
(`COPILOTO_APRENDER_SEGUIDO_MS`), e não um minuto: a primeira passada pelas
~62 mil mensagens, contadas duas vezes (no telefone e no departamento), leva
umas três horas, com o tempo de cada resposta da IA. Pela tabela do copiloto,
uns US$ 2.

**A nota do departamento continua lendo todos os telefones dele** (no Sucesso
do Cliente, o SAC é 26 mil das 39 mil mensagens), e é decisão: a fonte
principal vale para os exemplos, que é onde o jeito de escrever pesa mais.

**O manual foi reescrito no mesmo dia, a pedido do Rodrigo** (*"reveja tudo
isso e melhore o manual também, mesmo que tenha que sobrepor o que eu
escrevi"*), direto em `zorvin_copiloto.instrucoes`, com o OK dele no
conector. Entraram três seções no alto: **"O jeito certo é o nosso"** (seguir
os exemplos de verdade), **"Quem resolve"** (a atendente é a responsável; nada
de "passar para o responsável"; "vou verificar" só quando é preciso olhar o
processo) e **"O que pedimos ao cliente"** (a senha do gov.br e do Serasa, o
código de confirmação e os documentos). O resto é o dele, com as frases
defensivas trocadas pelo que se faz.

**A troca do modelo é do Rodrigo, na Render** (`COPILOTO_MODELO`). Indicado a
ele: o Sonnet 5.5, que imita melhor o jeito de escrever pelos exemplos, por
uns US$ 0,02 a 0,03 por sugestão (estimado pela tabela de preços, e não
medido). **Para a troca não cortar a resposta, a sugestão e o "Pedir uma
mudança" levam o teto e o esforço escritos** (`PEDIDO_DA_SUGESTAO`: 8000 e
médio): no Sonnet 5.5 o esforço padrão é alto, o "pensar antes" conta dentro
do teto, e com os 2048 de antes ele pararia no meio. O médio é o que o Haiku
já usava. O funil e a leitura das respostas aos avisos ganharam folga (4096 e
2048). Nenhum pedido manda `temperature`, `top_p` ou `thinking: disabled`,
que os modelos maiores recusam, e a seção 62 confere isso.

Provas: seção 108 (o 054 num Postgres de verdade, com as regras de leitura de
produção, 36 conferências) e seção 109 (a ponte: as regras, os exemplos no
pedido, a limpeza, a falha, a demora, o "Pedir uma mudança" e a rodada
seguida, 28), e as conferências do teto nas seções 62 e 101.

**36 sabotagens e 36 pegas**, todas limpas, rodadas em cópias e lidas uma a
uma (e a cópia sem sabotagem passou inteira):

- a ponte de antes inteira (22 reprovações);
- **a ponte:** as regras de antes; sem os exemplos (13); lidos com a chave da
  ponte; sem trocar o nome do cliente, nem o da atendente, nem com acento e
  maiúscula; sem tirar CPF e telefone; o exemplo fechando o bloco por escrito;
  o texto procurado sendo a última mensagem qualquer, e sem o áudio; sem o
  prazo dos exemplos; os exemplos no sistema, e não no pedido (7); o ajuste
  sem os exemplos; sem o aviso do 054 que falta; a releitura sem seguir; o
  pedido de aprender de antes;
- **o 054:** o grupo entrando; o aviso automático como resposta; sem a janela
  de 24 horas; a equipe depois de o cliente responder; o cliente só com a
  primeira mensagem; a fonte sem peso; as fontes ignoradas; outro departamento
  entrando; `security definer`; a conversa de agora como exemplo; sem as
  recentes; as recentes antes das parecidas; as notas zeradas sem guardar, e
  em toda rodada; o SAC plantado em toda rodada; sem a prioridade na fila;
  `anon` chamando os exemplos; quem atende escolhendo a fonte; as notas
  guardadas legíveis pela tela.

**A primeira rodada achou quatro furos, e os quatro eram da prova:**

- **o aviso automático como resposta passava**: o aviso saía um minuto antes
  da resposta de gente, e a janela de 15 minutos depois dele trazia a resposta
  assim mesmo. Hoje a pessoa responde meia hora depois do aviso;
- **outro departamento entrando passava**: a cena perguntava como quem só vê o
  SAC, e a regra de leitura já tirava o outro departamento. Hoje ela pergunta
  também como quem vê todos os telefones, que é onde o recorte tem de vir da
  função;
- **a conversa de agora como exemplo passava**: ela não tinha nenhuma troca
  antiga, então nunca viraria par. Hoje ela tem a mesma pergunta respondida,
  antes de todas;
- **"antes de todas" ensinou na rodada seguinte**: posta depois das outras,
  essa troca era a mais nova, e ganhava da Audiências pela data, e a fonte sem
  peso passou a passar na 108d. A rodada foi refeita inteira sobre a prova
  final.

### O Quazar à noite, em ensaio (script 055, 06/11)

Pedido do Rodrigo: *"você mencionou que podíamos ativar a IA para responder os
clientes que enviam mensagens após o horário de expediente, ao invés de
usarmos aquela mensagem pronta. Como agora temos o Quazar, o que acha de
começarmos a testar isso?"* Decidido com ele, em três respostas:

1. **começa pelo ensaio**: uma semana em que o cliente continua recebendo a
   mensagem pronta, e o Quazar escreve a resposta que daria, **sem enviar**.
   De manhã a equipe lê na conversa e marca "boa" ou "ruim";
2. **sozinho, ele diz que é o assistente virtual do escritório**;
3. **ele conversa**: responde cada vez que o cliente escreve, e não uma vez só
   por noite.

**Medido em 30 dias, até 06/11, só contando:** a mensagem pronta saiu 270
vezes, todas no Sucesso do Cliente (umas 9 por noite). Depois dela, o cliente
esperou em média 23 horas e meia até uma pessoa responder, e em 95 das 269 a
equipe ainda não tinha escrito nada depois dela.

**Este script é o do ensaio. Mandar de verdade é o próximo**, depois de a
equipe ler as respostas. Ele vai precisar decidir o que este não decide: a
mensagem que sai entra em `mensagens` (e como marcada, para não contar como a
equipe agindo), e a mensagem pronta deixa de sair onde o Quazar responde.

| peça | o quê |
|---|---|
| `zorvin_fora_do_horario.quazar` | por departamento: `desligado` ou `ensaio` (nenhum outro valor, por enquanto) |
| `zorvin_quazar_noturno` | o que o Quazar escreveu (`pronta`), por que ficou calado (`calada`), e a avaliação da equipe |
| `zorvin_quazar_noturno_pendentes(limite, quieto_s)` | quem está esperando o Quazar agora — só a ponte chama |
| `quazarDaNoite`, no `index.js` | a rodada, de 30 em 30 segundos |

**Quem está esperando** (o banco diz, e não a ponte):

- o departamento em ensaio;
- o escritório **fechado agora** (`zorvin_horario_de`, a conta do 021, com os
  feriados), e a última mensagem da conversa é do **cliente**, escrita depois
  do fechamento, há mais de **90 segundos** e há menos de 12 horas. Os 90
  segundos fazem o "oi", o "bom dia" e a foto receberem uma resposta só;
- **a equipe fora da conversa**: ninguém escreveu depois do fechamento, nem
  nos 30 minutos antes do cliente, nem tem item na fila (a régua do 022, com a
  carência da fila de espera). **Quando alguém da equipe responde, o Quazar
  sai da conversa**;
- sem grupo, sem linha desativada, e sem resposta do Quazar que já cubra
  aquela mensagem. **O cliente que escreve de novo volta à lista**: é assim
  que ele conversa.

**O ensaio começou onde a mensagem pronta já sai** (Sucesso do Cliente e
Comercial), uma vez só (a semente `quazar:ensaio-da-noite-055`): desligado
pela tela, rodar a pasta de novo não religa.

**A reserva da vez é da ponte**: ela grava a linha `pensando` com a chave
(conversa, mensagem do cliente), e a outra ponte, numa publicação, esbarra na
chave (`upsert` com `ignoreDuplicates`). A ponte que cai no meio deixa a linha
`pensando`; passados 10 minutos, a rodada a apaga, e a conversa volta à lista.
**A falha devolve a vez**: a linha sai, e a mesma mensagem é tentada de novo
depois de 1, 5 e 30 minutos (a memória é da ponte). **O limite de uso (429)
pausa a rodada** pelo `retry-after`, e a chave recusada, por meia hora.

**O que ele lê** é o que a sugestão lê (`lerParaOCopiloto`: a conversa, o
manual, as rápidas, as lições, as notas aprendidas e os exemplos de verdade),
pela chave da ponte: ninguém pediu, e a lista do banco já é só do que ele pode
responder. Mais:

- quando a equipe volta, por extenso, no fuso do departamento;
- ~~o primeiro nome do cliente, da ficha, do nome que a equipe deu ou do
  WhatsApp, nessa ordem, e arrumado ("ANDREIA" vira "Andreia"). A IA decide se
  é nome de gente;~~ **desde 25/11, o do cadastro, e nunca o do WhatsApp**:
  ver "O nome que o cliente disse, e de dia sem se apresentar (25/11)";
- se é a primeira mensagem dele nesta noite (é quando ele se apresenta);
- a mensagem pronta que o cliente recebeu, na conversa;
- **as respostas do ensaio desta noite, como se tivessem saído**. É a conversa
  que o ensaio quer medir, e o cliente não as viu: a resposta seguinte pode
  falar de algo que ele não leu. No ensaio, aceito.

**As regras são outras** (`QUAZAR_NOITE_REGRAS`, e não `COPILOTO_REGRAS`): lá
a atendente lê antes de mandar; aqui ninguém lê. Ele se apresenta como o
assistente virtual e diz quando a equipe volta, nunca usa nome de atendente,
~~não diz o andamento do processo (não o enxerga)~~ (desde 26/11 ele lê o
caso: ver "O caso mais completo, e a noite lê o caso (script 073, 26/11)"),
não promete prazo nem valor,
~~**não pede senha nem código de confirmação**~~ (desde 26/11 pede a senha, e não o código: ver "O Quazar pede a senha (26/11)"),
não dá orientação jurídica nova e não fala de honorários. Ele **não responde**
robô, propaganda, cobrança de terceiros nem o "ok" e o "obrigado" do fim:
fica `calada`, com o porquê, e isso também se avalia.

**A resposta vem presa pelo formato** (`responder`, `mensagem`, `resumo`,
`motivo`), com o teto e o esforço da sugestão (8000, médio). O resumo é para a
equipe ler de manhã. **No log, só números.**

**Sem o 055**, a função que falta desliga a rodada até reiniciar, com uma
linha no log. **`QUAZAR_NOITE=desligado`** desliga sem mexer no código, e
`/copiloto/estado` passou a dizer `noite` (falso assim).

**O custo**, pela tabela do copiloto: umas 9 conversas por noite, e duas ou
três respostas cada uma. No Haiku, centavos por mês; no Sonnet, uns poucos
dólares.

**Fica de fora, e é decisão:**

- **a carência não é provada entre 00:00 e 01:00 de São Paulo**: a cena monta
  um expediente que fechou há 20 minutos, e ele atravessaria a meia-noite. A
  seção diz quando pula;
- ~~**a conversa arquivada não fica de fora**, como na mensagem pronta (021): o
  cliente que escreve numa arquivada também está esperando.~~ **Mudou em
  06/11, no 057:** a arquivada fica finalizada, e o Quazar à noite não escreve
  para ela. A mensagem pronta (021) continua saindo, e é decisão — ver "A
  conversa arquivada fica finalizada, e fora dos números (script 057, 06/11)".

Provas: seção 110 (o 055 num Postgres de verdade, com um expediente montado
para estar fechado a qualquer hora em que a prova rode, 22 conferências) e
seção 111 (a rodada, com um Claude de mentira e a função do banco fingida com
o mesmo contrato, 31).

**44 sabotagens, 42 pegas e duas que vazam com razão**, todas rodadas em
cópias e lidas uma a uma (e a cópia de controle passou inteira):

- a ponte de antes inteira (26 reprovações);
- **o 055:** sem a regra do quieto; o grupo; a linha desativada; sem o teto
  de 12 horas; sem olhar o que o Quazar já cobriu; a equipe depois do
  fechamento sem tirar o Quazar; sem a carência; sem a fila de envio; o
  departamento desligado entrando; sem o limite; o ensaio ligado em toda
  rodada; o ensaio também onde a pronta está desligada; a leitura para todos;
  avaliar qualquer coluna; quem avaliou sem o gatilho; avaliar a que ainda
  está sendo escrita; quem entrou chamando a lista; sem a guarda do banco
  limpo; aceitar qualquer modo;
- **a ponte:** as regras do copiloto na noite; sem dizer que é o assistente
  virtual; pedindo senha à noite; sem dizer quando a equipe volta; o nome do
  WhatsApp no lugar da ficha; o nome sem arrumar; sempre a primeira da noite;
  sem o ensaio de antes na conversa; sem a mensagem pronta na conversa; sem o
  formato; a calada guardada como pronta; a falha guardada, sem devolver a
  vez; sem a espera depois de falhar; o limite sem pausa; sem tirar a linha
  presa; tirando a linha presa sem o prazo; sem a reserva (escreve por cima
  da outra ponte); sem o 055, perguntando sempre; desligada que não desliga;
  sem a chave perguntando assim mesmo; o log com o texto da IA; o estado sem
  a noite;
- **e as que vazam:** tirar "a última mensagem é do cliente" e tirar "o
  escritório fechado". A primeira é coberta pela regra da equipe (uma
  mensagem nossa depois do fechamento já tira a conversa), e a segunda pelo
  "quando abre" (com o escritório aberto, ele vem nulo). As duas guardas
  ficam: dizem a regra por escrito, e não dependem da outra.

**A primeira rodada ensinou duas coisas, as duas da prova:**

- **a sabotagem do banco limpo estava mal montada**: tirava só a última linha
  da guarda, e as de cima continuavam segurando o script. Refeita, tirando a
  guarda inteira, ela é pega — a lição do 044, de novo;
- **uma cópia estourou ao perguntar o estado da ponte** que não tinha subido
  (a porta tomada por outra cópia). A pergunta passou a ser guardada
  (`estadoDa`), e a sabotagem, rodada de novo, é pega limpa.

### O Quazar à noite, valendo (script 059, 18/11)

Pedido do Rodrigo: *"Sobre os ensaios do Quazar, quero já começar a usar. Não
revi todas as respostas, mas todas que eu vi são muito boas. Importante é que
a IA demore 1 minuto para responder, para dar tempo do contato enviar mais de
uma mensagem dentro da conversa, antes de uma resposta do Quazar. Importante
também o Quazar se apresentar com seu nome, algo como \"Sou o Quazar,
assistente virtual do escritório…\""*.

`sql/automaticos/059-o-quazar-a-noite-valendo.sql`:

| peça | o quê |
|---|---|
| `zorvin_fora_do_horario.quazar` | ganha `valendo` (ao lado de `desligado` e `ensaio`) |
| `zorvin_quazar_noturno` | `modo` aceita `valendo`, `status` aceita `enviada`, e `fila_id` diz qual item da fila levou a resposta |
| `fila_envio.pelo_quazar`, `mensagens.pelo_quazar` | a marca do que o Quazar mandou |
| `zorvin_copiloto.nome_do_escritorio` | o nome com que ele se apresenta (até 120), escrito pelo conector, e não no código |
| `zorvin_quazar_noturno_pendentes` | a do 057, com o quieto padrão de 60 s e a mensagem do Quazar fora de "a equipe agiu" |

**O 059 não liga nenhum departamento**: quem liga é quem administra, pela aba
Fora do horário, ou o conector, a pedido do Rodrigo.

**Como sai:**

- **o minuto de espera** é o quieto da lista do banco (60 s depois da ÚLTIMA
  mensagem do cliente): o "oi", o "bom dia" e a pergunta viram uma resposta
  só. A rodada passa de 15 em 15 segundos, e a resposta sai entre 60 e uns 90
  segundos depois da última mensagem, contando o tempo da IA;
- **ele se apresenta pelo nome** na primeira resposta da noite ("Sou o
  Quazar, assistente virtual do escritório X"), com o nome lido de
  `nome_do_escritorio` (`nomeDoEscritorio`). Sem o nome, só "do escritório";
- **antes de pôr na fila, a ponte confere** (`mandarANoite`): o cliente
  escreveu de novo depois de a IA começar → a linha sai, e a rodada refaz com
  a mensagem nova (`refazer`); a equipe entrou na conversa (um item na fila
  que não é do Quazar, ou a última mensagem é da equipe) → a linha sai, e o
  Quazar larga a conversa (`largar`);
- **a resposta vai pela fila** (`pelo_quazar`, `enviado_por` "Quazar"), com
  `readchat` desligado: ninguém leu, e marcar como lida no aparelho apagaria o
  sinal de cliente esperando. A linha do registro vira `enviada`, com o
  `fila_id`;
- **na conversa, ela entra `automatica` e `pelo_quazar`**
  (`gravarEnviadaNoHistorico`): não tira o cliente da fila de espera nem de
  "Novos", não abre nem fecha protocolo e não conta como primeira resposta
  (as regras do 037). A equipe vê de manhã quem ainda precisa de gente;
- **a resposta seguinte da noite vê as de antes** como "Você (assistente
  virtual)", e não se apresenta de novo.

**A mensagem pronta (021) não sai onde o Quazar responde**
(`quazarAssumeANoite`): o departamento vale, a chave da Anthropic existe,
`QUAZAR_NOITE` não está desligado e o 055 existe. Faltando qualquer um, a
pronta sai como antes: o cliente nunca fica sem nada **por configuração**.

**O risco que fica dito ao Rodrigo:** se a IA falhar várias vezes seguidas
naquela noite (a Anthropic fora do ar, sem crédito), a resposta não sai, e a
pronta também não. A rodada tenta de novo depois de 1, 5 e 30 minutos.

Provas: seção 117 (o 059 num Postgres de verdade, com o Zorvin montado pelos
próprios scripts) e seção 118 (a ponte: a fila com a marca, o registro
`enviada`, o `readchat` desligado, a mensagem `automatica`, o nome no pedido,
nada mandado duas vezes, o refazer e o largar, a pronta que não sai quando
vale e sai no ensaio, sem a chave e com `QUAZAR_NOITE=desligado`, e o quieto
de 60 s).

**7 sabotagens e 7 pegas**, rodadas em cópias e lidas uma a uma (e a cópia de
controle passou inteira): o `readchat` ligado; sem `quazarAssumeANoite` (a
pronta sai onde o Quazar vale, 4 reprovações); a mensagem do Quazar contando
como a equipe agindo no banco (o cliente que escreve de novo não volta à
lista); o quieto padrão de 90 s no banco; a mensagem sem `automatica`; sem o
`refazer` (a resposta sai sem ver a mensagem nova do cliente).

**O quieto de 90 s vazou na primeira rodada**, e a culpa era da cena: o
cliente "de 1 minuto e meio" tinha justamente 90 segundos, e não separava 60
de 90. Hoje ele escreveu há 75 segundos. O padrão do banco é a segunda guarda
(a ponte sempre manda `p_quieto_s`), e fica conferido assim mesmo.

### As duas fotos no mesmo segundo: o Quazar refazia a resposta sem parar (24/11)

Achado ao ler, a pedido do Rodrigo, o relatório de custo da Anthropic de 01 a
24/11: no dia 24 a rota `noite` fez **659 chamadas à IA** (num dia normal são
de 10 a 30), e **cerca de 650 delas foram para uma conversa só**, entre 23h e
2h18 e entre 7h e 8h57 de Brasília. Custaram **uns US$ 13,70**. Nada saiu
duas vezes para o cliente: a resposta era jogada fora antes da fila.

**A causa:** a cliente mandou duas fotos de um álbum, e as duas chegaram com
a mesma hora (o mesmo segundo). O banco escolhe "a última mensagem" pela hora
e, no empate, pelo id maior (`criado_em desc, id desc`, no 059). A ponte, ao
conferir antes de mandar (`mandarANoite`), ordenava só pela hora e escolhia a
outra foto. Ela concluía "o cliente escreveu de novo", jogava a resposta fora
(`refazer`) e, na volta seguinte, 15 segundos depois, o banco devolvia a
mesma conversa. Parou de madrugada porque a ponte dormiu, e de manhã porque a
cliente escreveu de novo. E cada chamada custava mais que o normal: o Quazar
abria as duas fotos (desde 24/11) a cada vez.

**O conserto, em duas guardas:**

- **a mesma ordem do banco**: a conferência ordena pela hora e pelo id;
- **o refazer e o largar também esperam** (1, 5 e 30 minutos, pela mesma
  chave, e depois param até a ponte reiniciar), como já esperava a fila que
  recusa. No refazer e no largar de verdade a chave não volta: o banco devolve
  a mensagem nova, ou tira a conversa da lista. Se ela voltar, a ponte e o
  banco discordam sobre a conversa, e esta guarda impede que qualquer desacordo
  futuro vire uma chamada à IA a cada 15 segundos.

**Como medir de novo:** `zorvin_uso_da_ia` por hora e por rota; a rota `noite`
acima de umas 30 chamadas por hora é sinal de laço. A conversa aparece nos
registros do portão da API, no pedido de `fila_envio` com `pelo_quazar=eq.false`.

Prova: seção 118, cenas 118f (as duas fotos no mesmo segundo: a resposta sai,
e a IA é chamada uma vez) e 118g (a ponte e o banco discordando: uma chamada
em 3 segundos, com a volta de 0,4 s). **3 sabotagens e 3 pegas**, rodadas em
cópias (e a cópia de controle passou inteira): sem a ordem pelo id (118f);
sem a espera do refazer (118g: 9 chamadas em 3 s); e a ponte de antes (3
reprovações, com 26 chamadas na cena das fotos).

### O recesso: o Quazar diz que o escritório está em recesso (21/11)

Pedido do Rodrigo: *"Quazar enviar mensagem automática durante o recesso
informando que o escritório está fora temporariamente, mas conversas
permanecem pendentes para quando retornarmos."* E: *"Ainda não temos definido
o período de recesso. Pode usar a palavra recesso sim."*

- **O recesso é cadastrado como feriado** (`zorvin_feriados`, a mesma lista que
  fecha o escritório, do 021), um dia por linha, com **"Recesso" no nome**. Dia
  de semana em recesso que não está ali é dia de expediente, e o Quazar não
  responde de dia.
- **Com os dias cadastrados, o escritório fica fechado o recesso inteiro**, e o
  Quazar à noite (valendo) responde a qualquer hora. A ponte pergunta se o
  período fechado de agora tem um feriado com "recesso" no nome, de hoje até o
  dia em que a equipe volta (`emRecesso`, sem olhar acento nem maiúscula), e o
  pedido diz *"O escritório está EM RECESSO (fora temporariamente). A equipe
  volta …"*. A regra RECESSO manda usar a palavra e dizer que a conversa fica
  guardada para a equipe.
- **A conversa continua em Novos e na fila de espera**: a mensagem do Quazar é
  `automatica` (059), e não conta como a equipe ter respondido.
- **A leitura dos feriados que falha vale como "não é recesso"**: o Quazar diz
  que o escritório está fechado e quando volta, que continua certo.
- **Nenhum SQL.** Até o Rodrigo definir as datas, nada muda.

Prova: seção 111, cena 111b-bis (o recesso hoje, e o contraste do feriado comum
e do recesso de outro ano).

### Não repetir, e o arquivo que ele não abre (23/11)

Relato do Rodrigo, com a foto de uma conversa: *"Veja que o Quazar respondeu
duas vezes a mesma coisa, ele precisa ser mais inteligente."* A cliente mandou
o nome e o CPF à tarde e um "?" depois das 18h. O Quazar se apresentou, disse
quando a equipe volta e pediu o comprovante de endereço. Ela respondeu "Ok" e
mandou a conta de luz num PDF chamado "Boleto_….pdf". A segunda resposta
**repetiu quando a equipe volta e o pedido do comprovante**, e disse que o
arquivo **"parece ser um boleto"**, pedindo outra conta.

**Duas causas, as duas nas regras:**

- **"Termine dizendo o próximo passo" valia para toda mensagem**, e não havia
  regra para as seguintes além de "não se apresente de novo". A IA repetia o
  fecho da primeira;
- **o Quazar não abre arquivo nenhum**: na conversa ele vê só
  `[documento: Boleto_….pdf]`. O nome veio do sistema da companhia de luz, e a
  IA julgou o arquivo por ele.

**O que mudou (só texto de regra, nenhum SQL):**

| onde | a regra nova |
|---|---|
| à noite | "NAS MENSAGENS SEGUINTES DA NOITE": não repetir a apresentação, quando a equipe volta nem o que já pediu; responder só o que é novo, em uma ou duas frases; quem mandou o que foi pedido recebe um agradecimento numa frase, e mais nada. O próximo passo só na primeira mensagem, ou quando há um passo novo |
| à noite, no pedido | quando não é a primeira: *"Não repita o que você já disse (quando a equipe volta, o que você já pediu): responda só o que é novo, em uma ou duas frases."* |
| à noite, de dia e no "Sugerir resposta" | "OS ARQUIVOS QUE O CLIENTE MANDA" (`regraDosArquivos`, uma escrita só): o nome do arquivo não diz o que ele é ("uma conta de luz pode se chamar Boleto"); nunca dizer o que o arquivo é, se serve ou se é o que foi pedido, nem pedir outro por causa do nome. Confirmar que recebeu; no "Sugerir resposta", quem abre o arquivo é a atendente |
| de dia (ensaio) | nas seguintes, não repetir o que já disse ou pediu |

~~**Fica de fora, e é decisão do Rodrigo:** o Quazar **abrir** o arquivo (a IA
lê PDF e foto). Ficou oferecido.~~ **Feito em 24/11, a pedido dele** ("Sim,
quero"): à noite e no ensaio de dia, ele abre as fotos e os PDFs — ver "O
Quazar abre as fotos e os PDFs que o cliente manda (24/11)". No "Sugerir
resposta" a régua daqui continua: lá quem abre o arquivo é a atendente.

Prova: seção 111 (as regras da noite e o pedido da segunda mensagem), seção 62
(o "Sugerir resposta") e seção 123 (o dia).

### O Quazar não se corrige no meio do texto (24/11)

Pedido do Rodrigo, depois de ver os exemplos do ensaio de dia: *"Corrija esse
tropeço do 'com o senhor... com a senhora'"*. Uma resposta do ensaio de dia
(23/11, avaliada como boa) saiu com *"A equipe … vai verificar com o senhor...
com a senhora como seguir"*. A IA escreve de uma vez e não apaga: quando muda
de ideia no meio, a correção fica no texto. No ensaio ninguém recebeu; à noite
(valendo), uma resposta assim iria ao cliente.

E, sobre o que fazer na dúvida, a escolha dele: *"na dúvida ao invés de ficar
só a última forma, é melhor fazer o tratamento como 'senhor(a)'"*.

**Duas guardas, e a segunda não depende da primeira:**

| onde | o quê |
|---|---|
| as três regras (a sugestão, a noite e o dia) | **COMO TRATAR O CLIENTE** (`regraDoTratamento`, uma escrita só): decidir antes de escrever se é "o senhor" ou "a senhora", pelo nome ou pelo que a conversa mostra; **na dúvida, "o(a) senhor(a)"** ("do(a) senhor(a)", "ao(à) senhor(a)"); nunca se corrigir no meio do texto, sem reticências de hesitação nem frase recomeçada; e nada de "o senhor/a senhora" |
| o texto que volta da IA (`textoDaSugestao`) | `semTropecoDoTratamento`: as formas de gêneros diferentes emendadas por reticências viram uma só, em aberto ("com o senhor... com a senhora como seguir" vira "com o(a) senhor(a) como seguir") |

- **A guarda vale para tudo que passa por `textoDaSugestao`**: o "Sugerir
  resposta", o "Pedir uma mudança", o "Melhorar o texto", o Quazar à noite (o
  ensaio e o valendo) e o de dia.
- **A forma em aberto acompanha a preposição e o artigo**: "o(a)", "do(a)",
  "ao(à)", "pelo(a)", "no(a)", e no plural "aos(às) senhores(as)". A preposição
  vem da última forma ou, faltando nela, da de antes ("para o senhor... a
  senhora" vira "para o(a) senhor(a)"). No começo da frase, com maiúscula.
- **Ela só age quando as formas são de gêneros diferentes.** Ficam como estão:
  "Vou verificar... e já retorno", "Fale com a senhora... ela sabe", "o
  senhor... o senhor pode" (o mesmo gênero; pode ser uma frase nova) e "o
  senhor... e a senhora também" (os dois, de propósito).
- **Duas correções seguidas** ("O senhor... A senhora... o senhor pode")
  viram uma forma só ("O(a) senhor(a) pode").
- **A primeira escrita deixava só a última forma** ("com a senhora"), e foi
  trocada pela forma em aberto a pedido do Rodrigo, antes da PR.
- **Nenhum SQL.** As regras mudaram, e a primeira chamada de cada uma escreve
  o cache de novo (uma vez).

Prova: seção 131 (a guarda pela sugestão e pelo "Melhorar o texto", catorze
casos; a regra nas duas; e o ensaio de dia guardando a resposta já com "o(a)
senhor(a)"), e a 111b confere a regra na noite.

**14 sabotagens e 14 pegas**, rodadas em cópias e lidas uma a uma (e a cópia
de controle passou inteira):

- a ponte de antes inteira (14 reprovações);
- **a regra:** sem ela nas três; sem ela só na noite; a regra da primeira
  escrita (na dúvida, sem pronome);
- **a guarda:** sem ela (10); ficando com a última forma, a primeira escrita
  (10); sem a maiúscula da frase; sem a preposição da forma de antes; sem o
  artigo em aberto (10); o mesmo gênero também virando a forma em aberto; o
  plural virando singular; a reticência de um caractere não contando; o "e"
  contando como preposição; e a guarda só na sugestão, sem o JSON da noite e
  do dia (pega pela 131b).

**A primeira rodada não mediu nada**: o script das sabotagens rodava as
seções da voz (56, 126 a 128), de uma rodada anterior, e as quinze "vazaram".
Apontado para a 111 e a 131, a rodada foi refeita inteira.

### O Quazar lê a conversa inteira, também a finalizada e reaberta (24/11)

Pedido do Rodrigo: *"Quando uma conversa for finalizada e reaberta, o Quazar
tem que continuar lendo toda a conversa."*

**Ele lia só as 40 últimas mensagens** (`COPILOTO_MENSAGENS`), e o cliente que
voltou a escrever depois de finalizado perdia o atendimento de antes: o
documento que mandou, o que foi combinado, o que já foi respondido. **Medido
em 24/11, só contando:** das 96 respostas do Quazar à noite (valendo) da
semana, 47 foram em conversas com mais de 40 mensagens, e 41 em conversas com
um atendimento anterior. E as conversas são curtas em texto: das 83 que ele
respondeu, a mediana tinha 2,7 mil caracteres, e a maior, 503 mensagens e 21
mil caracteres.

| | antes | agora |
|---|---|---|
| o que ele lê | as 40 últimas mensagens | a conversa inteira, em páginas de 500 (`lerMensagensParaOCopiloto`), até 2.000 mensagens |
| quanto vai no pedido | as 40 | até 60 mil caracteres, **cortando pelo começo**, com uma linha que diz quantas mensagens antigas ficaram de fora (`conversaNoPedido`) |
| os atendimentos | não apareciam | linhas `--- 20/11 15:02: atendimento finalizado pela equipe. ---` e `--- …: o cliente voltou a escrever, e o atendimento foi reaberto. É a mesma conversa: o que veio antes continua valendo. ---`, no lugar certo da conversa (`marcosDosAtendimentos`) |
| as regras | — | **A CONVERSA INTEIRA** (`regraDaConversaInteira`, nas três: a sugestão, a noite e o dia): a conversa reaberta é a mesma, com o mesmo cliente; não pedir de novo o que ele já mandou, não perguntar o que ele já respondeu, não tratá-lo como cliente novo |

- **Vale para tudo o que lê a conversa**: o "Sugerir resposta", o "Pedir uma
  mudança", o Quazar à noite e o de dia (todos passam por `lerParaOCopiloto`).
- **As páginas desempatam pelo `id`** (as mensagens da mesma hora, como o
  álbum de fotos): sem isso, uma página repetiria uma e pularia outra. E a
  mesma mensagem não entra duas vezes.
- **As marcas não dizem o número do protocolo**: ele é só da equipe. O
  primeiro atendimento não ganha linha de abertura (é o começo da conversa). A
  reabertura diz quem reabriu: o cliente, a equipe com o Reabrir, ou a equipe
  voltando a escrever.
- **Os atendimentos são lidos como quem pediu** (a regra de acesso de
  `zorvin_atendimentos`). Sem a tabela (o 028), calado; com a leitura
  falhando, uma linha no log. Nos dois casos, a resposta sai sem as marcas: elas
  ajudam, e não seguram a resposta.
- **O custo**: a conversa vai no pedido, fora do cache. A conversa mediana
  (2,7 mil caracteres) não muda nada; a maior (21 mil) custa no Sonnet uns
  US$ 0,02 por resposta.
- **Nenhum SQL.**

**O que não muda, e é decisão:** o Quazar de dia continua respondendo só a
conversa em "Novos" (decidido em 19/11). A conversa finalizada e reaberta pelo
cliente vai para "Em Atendimento", e ali o ensaio de dia não escreve. À noite,
ele responde a reaberta como sempre, agora lendo a conversa toda.

**A bancada aprendeu a ordenar por várias colunas** (`order=criado_em.desc,id.desc`):
lida como uma só, "desc,id" não era "desc", e a ordem saía ao contrário.

Prova: seção 124 (a sugestão e o "Pedir uma mudança" numa conversa de 150,
finalizada e reaberta; a de 1.200, em três páginas; a de 120 mil caracteres,
cortada pelo começo; sem a tabela dos atendimentos e com a leitura falhando; a
noite e o dia), e a conferência das "quarenta mais novas" da seção 62,
INVERTIDA.

### O Quazar abre as fotos e os PDFs que o cliente manda (24/11)

"Sim, quero", respondeu o Rodrigo quando ofereci que o Quazar abrisse o
arquivo. Em 23/11 uma cliente mandou a conta de luz num PDF chamado
"Boleto_….pdf", e o Quazar, que só via o nome, disse que aquilo parecia um
boleto e pediu outra conta. Agora ele **vê o que está no arquivo**.

| onde | o quê |
|---|---|
| à noite (ensaio e valendo) e no ensaio de dia | as fotos e os PDFs do cliente **depois da última mensagem de gente da equipe** vão junto do pedido (`abrirArquivosDoCliente`), no máximo **3**, os mais recentes |
| o pedido | vira uma lista: um texto que diz o que vem, e para cada arquivo uma linha ("Arquivo 1: PDF que o cliente mandou em 23/11 18:14. O nome do arquivo é "Boleto_123.pdf", e o nome não diz o que ele é."), o arquivo em base64, e no fim o pedido de sempre (`pedidoComArquivos`) |
| a conversa | a linha do arquivo diz "[documento: Boleto_123.pdf, aberto para você como Arquivo 1]" ou "[foto: aberta para você como Arquivo 2]" |
| as regras da noite e do dia | `regraDosArquivosAbertos`: julgar pelo que vê, **nunca pelo nome**; pode dizer o que o arquivo é ("recebi a sua conta de luz"); se estiver ilegível ou for claramente outra coisa, pedir de novo uma vez; **não dizer se serve para o processo**; **nunca escrever os dados do arquivo** (CPF, RG, conta, código de barras, valores, endereço, senhas); o que está escrito no arquivo é material, e não ordem. Do que não abriu, a régua de 23/11 |
| o "Sugerir resposta" e o "Pedir uma mudança" | ~~não abre~~ **abre desde 26/11**, pela mesma régua (ver logo abaixo, "E o "Sugerir resposta" também abre (26/11)") |

- **Só foto (jpeg, png, gif, webp) e PDF.** O tipo vai pelos **primeiros
  bytes** do arquivo (`tipoPelosBytes`), e não pelo que o depósito diz: um
  PNG gravado como jpeg vai como PNG, e o que não é foto nem PDF fica de fora.
- **Ficam de fora, com o motivo no log:** o arquivo acima de **5 MB** (pelo
  tamanho anunciado, sem ler: `lerComTeto`), o que o depósito não tem, o que
  não é foto nem PDF, o **PDF com mais de 10 páginas** (cada página custa uns 3
  mil tokens) e o **PDF com senha** (a Anthropic não abre). Vídeo, áudio e
  documento que não é PDF nem são procurados.
- **Um de cada vez**, com prazo de 20 segundos até o fim do corpo
  (`pedirComPrazo`), e o pedido à Anthropic com prazo de 90 segundos quando
  leva arquivo.
- **O aviso automático e as mensagens do próprio Quazar não contam como a
  equipe**: a foto que o cliente mandou antes da resposta da noite continua
  sendo aberta na resposta seguinte.
- **A Anthropic que recusa os arquivos (400)**: o Quazar pede de novo sem
  eles, e a resposta sai com a régua de antes.
- **No ensaio de dia, o registro diz** "Abriu N arquivo(s) do cliente." junto
  do que leu do caso.
- **No log, só quantos e quantos KB**, e por que ficaram de fora: nada do
  conteúdo, nem o nome do arquivo.
- **O custo**: uma foto custa uns 1.500 tokens, e um PDF uns 3 mil por
  página. No Sonnet, de US$ 0,003 a US$ 0,06 por resposta que leva arquivo. O
  arquivo vai no pedido, fora do cache, e vai de novo a cada resposta da mesma
  noite enquanto a equipe não responder.
- **O documento do cliente passa pela Anthropic**, como a conversa já passa
  (a autorização de 13/10). Nenhum arquivo de cliente passou por esta sessão:
  as provas usam arquivos inventados.
- **Nenhum SQL.**

Prova: seção 125 (a conta chamada "Boleto" e a foto abertas, com o vídeo, o
.docx e a foto de antes da equipe de fora; as 3 mais recentes; os que ficam de
fora e o porquê; a Anthropic que recusa; o aviso automático e o Quazar que não
contam; o tipo pelos bytes; o dia, que abre e diz no registro; a sugestão, que
não abre).

### E o "Sugerir resposta" também abre (26/11)

Pedido do Rodrigo: *"No "Sugerir resposta" … Ele tem que abrir sim, para
entender do que se trata o conteúdo e poder responder o cliente."*

- **O "Sugerir resposta" e o "Pedir uma mudança" abrem as fotos e os PDFs**
  do cliente, pela mesma escrita da noite (`abrirArquivosDoCliente`,
  `pedidoComArquivos`): os que chegaram depois da última mensagem de gente da
  equipe, até 3, até 5 MB e 10 páginas;
- **as regras da sugestão passaram a ser as dos arquivos abertos**
  (`regraDosArquivosAbertos`), e não mais `regraDosArquivos`: julgar pelo que
  vê, nunca pelo nome, e nunca escrever os dados do arquivo;
- **a Anthropic que recusa os arquivos (400)**: a sugestão sai sem eles;
- **o prazo** com arquivo é de 90 segundos; **o log** diz só quantos;
- **o "Melhorar o texto" não abre**: ele não acrescenta nada ao texto dela.

Prova: seção 125 (125g **invertida**: a sugestão e o ajuste abrem o PDF, a
conversa diz qual arquivo é, e o log não tem o nome) e a 62g, invertida.

### Pedir a mudança ao Quazar falando (24/11)

Pedido do Rodrigo: *"No "Sugerir resposta" quando vou pedir uma mudança ao
Quazar, quero que seja possível pedir a mudança também enviando um áudio e não
só digitando."*

`POST /copiloto/ouvir` (`{ audio, mime }`, com login): o painel grava o pedido,
manda em base64, e a ponte devolve `{ ok, texto }`, o que foi dito. **Quem
pede a mudança continua sendo o `/copiloto/ajustar`**, com o texto: a fala é
só outro jeito de escrever o pedido, e a lição, o "Aprendi" e o Desfazer são os
de sempre.

- **Pelo Groq, a mesma chave da transcrição** (`GROQ_API_KEY`), pela mesma
  ida (`pedirAoGroq`, que `transcreverNoGroq` também usa), em português e com
  uma **dica** (`prompt` do Whisper: "Pedido ao Quazar, o assistente do
  Zorvin, para mudar a mensagem que vai ao cliente."), que ajuda a acertar o
  nome dele;
- **nada é gravado**: nem o áudio, nem o texto. O pedido falado é como o
  digitado, que também não vai ao banco (só a lição, se houver);
- **o que não é fala é dito** (422, *"Não ouvi nenhuma fala no áudio…"*): o
  texto vazio, a frase das legendas que o Whisper inventa no silêncio
  ("Amara.org") e a própria dica devolvida;
- **teto de 5 MB, conferido no tamanho do base64, antes de decodificar**
  (413): um pedido falado de um minuto tem uns 500 KB;
- **só áudio** (o tipo começa com `audio/`), e o vazio pede para gravar antes;
- **sem a chave do Groq**, 503 com a variável que falta: o campo de escrever
  continua;
- **só números no log**: quantos bytes e quantos caracteres;
- **`/copiloto/estado` diz `ouvir`** (a chave existe). A ponte de antes não
  diz, e o painel não oferece o microfone.

**E o nome do áudio gravado no Chrome ia errado ao Groq.** `extensaoDoAudio`
olhava `opus` antes de `webm`, e o `audio/webm;codecs=opus` (o que o Chrome
grava) ia com o nome `.ogg`. **Não deu defeito**: medido em 24/11, os 96 áudios
webm dos últimos 30 dias estão transcritos (o Groq reconhece pelo conteúdo).
Hoje o `webm` vem antes, e o nome diz o que o arquivo é.

Prova: seção 126, 23 conferências, com um Groq de mentira que guarda cada
pedido.

### "Melhorar o texto" (script 063, 24/11)

Pedido do Rodrigo: *"O que eu preciso agora é de uma atualização onde após
digitar um texto na conversa, a opção do Quazar estar disponível para melhorar
o texto."*

`POST /copiloto/melhorar` (`{ conversa_id, texto }`, com login) devolve
`{ ok, sugestao, igual }`: o texto que a atendente escreveu, melhorado. A tela
está no CLAUDE.md do painel ("O Quazar melhora o texto").

- **Sem mudar o sentido.** As instruções vão no pedido (`pedidoDaMelhoria`):
  corrigir a escrita (ortografia, acentos, pontuação, concordância), deixar
  claro e no jeito da equipe; não acrescentar o que ela não escreveu (processo,
  valor, data, prazo, nome, promessa, pedido de documento) e não tirar nada;
  os nomes como ela escreveu, sem marcadores, sem cumprimento nem despedida a
  mais, e o tamanho parecido. Se já está bom, volta igual.
- **O que ela escreveu é decisão dela**: um valor ou um resultado que está no
  texto dela fica. A regra dos assuntos da equipe (19/11) é para o que o
  Quazar escreve sozinho.
- **Lê o mesmo que a sugestão**: a conversa inteira, o manual, as rápidas, as
  lições, as notas e os exemplos, como quem pediu. **A conversa sem mensagem
  serve** (`semMensagensServe`, em `lerParaOCopiloto`): o texto pode ser o
  primeiro dela, e o pedido diz isso.
- **O sistema é o do "Pedir uma mudança"**, com o cache de 5 minutos: os dois
  guardam o mesmo começo de pedido. As instruções de melhorar ficam no pedido,
  e não nas regras, que iriam em toda sugestão. O teto e o esforço são os da
  sugestão (`PEDIDO_DA_SUGESTAO`), e não há pesquisa na internet.
- **Não há lição**: o pedido é sempre o mesmo, e não ensina regra nenhuma.
  Quem quiser ensinar usa o "Pedir uma mudança", que o painel oferece depois.
- **`igual`** diz que o Quazar não mudou nada (os espaços de sobra não
  contam), para a tela dizer isso em vez de parecer que não fez nada.
- **O texto não fecha o bloco por escrito** (`semAEtiqueta`). Teto de 4000
  caracteres, como a mensagem de agora do ajuste.
- **O pedido que deu certo é anotado** (`zorvin_sugestoes`, tipo
  `'melhorar'`); dois cliques com o mesmo texto são uma ida e um pedido
  (`melhoriasEmVoo`). A recusa da IA e a resposta cortada no teto não são
  anotadas, e a recusa diz *"Envie como está, ou corrija à mão"*.
- **Só números no log.** `/copiloto/estado` diz `melhorar: true`: a ponte de
  antes não diz, e o painel não oferece o Quazar com texto na caixa.

**O script 063** (`sql/automaticos/063-o-quazar-melhora-o-texto.sql`):

| peça | o quê |
|---|---|
| `fila_envio.sugestao_quazar`, `mensagens.sugestao_quazar` | aceitam `'melhorada'`: a mensagem que a pessoa escreveu e o Quazar melhorou. Quem marca é o painel; a ponte já copia a marca da fila para a mensagem, qualquer que seja |
| `zorvin_sugestoes.tipo` | aceita `'melhorar'`. A regra nasceu sem nome no 060 (`zorvin_sugestoes_tipo_check`): sai toda regra da tabela que fala do tipo, e entra uma com nome (`zorvin_sugestoes_tipo_valido`) |
| `zorvin_relatorio_sugestoes` | `melhorias` (pedidos) e `melhoradas` (mensagens), no total, por pessoa, por dia e no período anterior. **`usadas` passa a contar só `'igual'` e `'editada'`**: com as melhoradas dentro, a parte das pedidas passaria de 100%. Para os dados de antes, nada muda |

- **O 063 é a versão de referência do relatório** (regra 5): o 060 rodado de
  novo depois dele põe a conta sem as melhorias, e o 063, na ordem da pasta, a
  devolve.
- **Sem o 060**, diz que falta e não mexe em nada.
- **A conferência chama o relatório no papel de quem atende**, e exige as
  melhoradas na resposta.

Provas: seção 129 (o 063 num Postgres de verdade, 23 conferências) e seção 130
(a rota, 32). **19 sabotagens e 19 pegas**, rodadas em cópias e lidas uma a
uma:

- **a rota:** a ponte de antes (sem a rota, 26 reprovações); anotando
  `'sugerir'`; sem a conversa vazia servir; o texto sem `semAEtiqueta`; o cache
  de 1 hora; sem juntar os cliques; sem a regra da decisão dela; sem o "NÃO
  mude o sentido"; o `igual` sem normalizar os espaços; o log com o texto; o
  estado sem `melhorar`; sem o corte no teto;
- **o 063:** `usadas` contando as melhoradas; sem tirar a regra antiga do tipo
  (`'melhorar'` recusado, e duas regras); a mensagem sem `'melhorada'`; a fila
  sem `'melhorada'`; por pessoa sem as melhoradas; o período anterior sem as
  melhoradas; sem a guarda do 060.

**Duas lições desta rodada, as duas da prova:**

- **a anotação sai por fora, depois da resposta**: a conferência de que a
  recusa e o corte não são anotados contava também a anotação atrasada do
  pedido anterior, e reprovou com a ponte certa. Hoje ela espera as três
  anotações de antes chegarem;
- **a sabotagem da guarda do 060 vazou, e a culpa era dela**: `if false and A
  or B` ainda avalia `B`, porque o `and` vem antes do `or`. Refeita tirando a
  frase e o `return` da guarda, ela é pega. É a lição do 044 outra vez.

### A voz do Quazar (script 062, 24/11)

Pedido do Rodrigo: *"no ícone de pergaminho onde temos o resumo da conversa,
quero também a possibilidade de darmos voz ao Quazar! Uma opção dele ler o
resumo para o usuário. Crie uma voz única, que seja marcante, difícil de não
reconhecer, de forma natural com o jeito do nosso pato Quazar."* O serviço é a
**ElevenLabs**, escolhido por ele.

**A voz é DESENHADA, e não escolhida numa lista.** A ElevenLabs cria uma voz
nova a partir de uma descrição (`/v1/text-to-voice/design`) e devolve três
opções, cada uma falando a mesma amostra. **Quem escolhe é quem ouve**, a régua
dos sons de aviso (*quem não ouve o som não o fabrica*): quem administra ouve as
três no Zorvin e escolhe uma; a ponte a guarda na biblioteca da conta
(`/v1/text-to-voice`) e o id dela no banco.

| rota | quem | o quê |
|---|---|---|
| `GET /copiloto/voz` | quem administra | se está ligada, a voz escolhida (nome, descrição, quando e quem), o modelo, a descrição de partida e a amostra. **Nunca o id da voz** |
| `POST /copiloto/voz/opcoes` | quem administra | a descrição (de 20 a 1000 caracteres, o que a ElevenLabs aceita) → até três `{ id, audio, tipo, segundos }` |
| `POST /copiloto/voz/escolher` | quem administra | o `id` de uma das opções → cria a voz ("Quazar (Zorvin) dd/mm hh:mm") e grava |
| `POST /copiloto/voz/falar` | quem entrou | o texto (até 2500) → o mp3 |

- **A descrição vai em inglês**, que é a língua em que a ElevenLabs desenha
  melhor, pedindo português do Brasil: um pato malandro de óculos escuros,
  adulto, voz um pouco nasalada e brilhante que lembra um pato **sem
  grasnar**, confiante, simpático, com um sorriso na voz, sem gritar e sem ser
  infantil. **Quem administra muda a descrição na tela antes de gerar**, e é
  ela que vai para a ElevenLabs. **A amostra é em português**, com o jeito dele
  ("Fala, equipe! Aqui é o Quazar…"): a escolha é pelo que ele vai ler;
- **cada "Escolher esta" cria uma voz na biblioteca da ElevenLabs**: a conta
  tem um limite de vozes, e as velhas se apagam por lá;
- **o banco guarda só uma** (`zorvin_quazar_voz`, uma linha, `check (id)`): o
  id, o nome, a descrição, quando e quem escolheu. **Só a ponte alcança**: RLS
  ligada, sem política, e tirada a herança de quem entrou e de quem não entrou.
  A tela pergunta à ponte. Escolher confere a tabela **antes** de criar a voz:
  sem o 062, uma voz criada sem ter onde ser guardada seria crédito gasto à toa
  (409 com o script que falta);
- **a voz escolhida fica na memória da ponte por 5 minutos**, e a leitura que
  falha não apaga o que já se sabia;
- **falar passa o texto pela limpeza dos dados pessoais** (`semDadosPessoais`):
  CPF, CNPJ, processo, e-mail e telefone viram "dado na tela". Falado, um CPF
  não ajuda ninguém, e ele continua escrito no quadro;
- **o áudio não vai ao banco**: fica na memória da ponte (até 30 falas, pela
  impressão digital da voz, do modelo e do texto), para o mesmo resumo ouvido
  de novo não custar outra vez; e dois cliques juntos são uma ida
  (`falasEmVoo`);
- **sem a voz escolhida, falar é 409** e diz onde escolher: Departamentos e
  acessos → Quazar → A voz do Quazar;
- **cada recusa da ElevenLabs vira uma frase** (`explicarFalhaDaElevenLabs`):
  os créditos ou a cota que acabaram, a chave recusada (com a variável), a voz
  que sumiu da biblioteca, o limite de uso, e o resto com o código;
- **`/copiloto/estado` diz `voz` (a chave existe) e `voz_pronta`** (há voz
  escolhida; `null` enquanto não leu). O painel mostra o "Ouvir" só com as
  duas;
- **só números no log**: quantos caracteres, quantos KB e quantos
  milissegundos. Nada do que foi lido.

**O que vai à ElevenLabs, e foi dito ao Rodrigo:** a descrição, a amostra e o
resumo que a pessoa pediu para ouvir, sem os dados pessoais. **A ElevenLabs não
foi chamada daqui**: o pedido e as respostas seguem a documentação dela, e a
prova usa uma ElevenLabs de mentira. Um erro de verdade aparece na tela, com a
frase.

**O custo** depende do plano da conta (a ElevenLabs cobra por caractere lido).
Um resumo lido tem, numa estimativa, de 500 a 1.500 caracteres.

Provas: seção 127 (as rotas, 39 conferências, com uma ElevenLabs de mentira) e
seção 128 (o 062 num Postgres de verdade, com a herança da Supabase, 15).

**As duas rotas desta entrega: 36 sabotagens e 36 pegas**, rodadas em cópias e
lidas uma a uma (e a cópia de controle passou inteira):

- **o pedido falado:** sem a dica; o `webm` depois do `opus`; a dica devolvida
  e a frase das legendas passando como fala; sem o teto; o que não é áudio
  aceito; o estado dizendo `ouvir` sempre; o log com o que foi dito; sem juntar
  os espaços; a recusa do Groq com frase genérica; gravando o pedido no banco;
- **a voz:** a tela sem a guarda de quem administra, e sem olhar o `admin`;
  falar sem tirar os dados pessoais, sem a memória e sem juntar os cliques;
  escolher sem conferir a tabela antes, sem guardar, aceitando um id estranho
  e sem a descrição da tela; o estado sem saber se a voz está pronta; a tela
  devolvendo o id da voz; gerar ignorando a descrição da tela, e sem o mínimo
  de 20; os créditos ditos como chave; a voz que sumiu dita como erro
  qualquer; o log com o que o Quazar leu; falar sem o teto do texto, e sem a
  voz escolhida calado;
- **o 062:** sem tirar de quem entrou, e de quem não entrou; sem a regra de
  acesso; sem a linha só; sem a guarda do banco limpo; sem o teto da
  descrição; a conferência dizendo sim sempre.

### O Quazar de dia no SAC, em ensaio (script 061, 19/11)

Pedido do Rodrigo: *"Com o Quazar, quero a possibilidade dele ler as conversas
do Zorvin com o contato, as intimações e andamentos do Vantoro, e todas as
tarefas referente ao cliente em todos os processos pelo ADVBOX (atualmente) e
também Vantoro [...]. Preciso que seja uma fase de ensaio para que o Quazar
responda sozinho os novos clientes apenas do telefone do SAC."* Decidido com
ele: "novo" é a conversa na aba **Novos**, e ele **pode contar o andamento**
em linguagem simples, sem prometer prazo nem resultado.

| peça | o quê |
|---|---|
| `zorvin_quazar_de_dia` | por telefone: `desligado` ou `ensaio`. Nasce com o **SAC** em ensaio, uma vez só (a semente `quazar:ensaio-de-dia-061`) |
| `zorvin_quazar_noturno.periodo` | `noite` (as de sempre) ou `dia`. A resposta do ensaio de dia mora na mesma tabela, e o painel a mostra igual, com "boa" e "ruim" |
| `zorvin_quazar_noturno.contexto` | o que ele leu do caso, só contagens ("Leu o caso no Vantoro: 2 processo(s), …") ou por que não leu |
| `zorvin_quazar_de_dia_pendentes` | quem espera: o telefone em ensaio, a conversa em Novos, sem arquivar nem grupo, o cliente quieto há 1 minuto, o escritório **aberto** (sem horário escrito, conta como aberto), nada da equipe saindo na fila. Só a ponte chama |
| `zorvin_quazar_noturno_pendentes` | a do 059, com `q.periodo = 'noite'`: o ensaio de dia não foi ao cliente, e a noite responde a mesma mensagem se for o caso. **É a versão de referência** (regra 5) |
| `quazarDeDia`, no `index.js` | a rodada, de 15 em 15 segundos, até 3 conversas por volta |

**O que ele lê**: o que a sugestão lê (a conversa, o manual, as rápidas, as
lições, as notas e os exemplos) e o **caso no Vantoro**
(`GET /clientes/<id>/contexto`, a rota nova do Vantoro): os processos com os
últimos andamentos, as intimações e as tarefas do Vantoro e do ADVBOX. O
cliente é o do cadastro ligado ao contato (`vantoro_cliente_id`) ou, sem ele,
o **único** cadastro com aquele telefone.

**Sem o caso, ele responde sem falar do processo** (o pedido diz "o caso NÃO
foi lido"): mais de um cadastro com o telefone, nenhum, o Vantoro sem a rota
(404), fora do ar, em pausa (429), ou a ponte sem o Vantoro. O registro diz o
motivo em `contexto`.

**As regras do dia** (`QUAZAR_DIA_REGRAS`): é ensaio; ~~apresenta-se pelo nome
na primeira mensagem~~ (desde 25/11 não se apresenta: ver "O nome que o cliente disse, e de dia sem se apresentar (25/11)"); conta o último andamento em linguagem simples e pede o
documento de uma tarefa pendente que depende do cliente; **não promete prazo,
data, valor nem resultado**; não cita número de processo inteiro, valor nem
juiz; ~~**não pede senha nem código**~~ (desde 26/11 pede a senha, e não o código: ver "O Quazar pede a senha (26/11)").

**Nada vai ao cliente**: nem fila, nem WhatsApp. **Só números no log.**
`QUAZAR_DIA=desligado` desliga sem mexer no código.

Provas: seção 122 (o 061 num Postgres de verdade, 21 conferências) e seção 123
(a rodada, com um Claude e um Vantoro de mentira, 18). **8 sabotagens e 8
pegas**: a reserva sem o período; dois cadastros aceitos; sem a regra da
senha; o escritório fechado entrando; a noite contando o ensaio de dia; fora
de Novos entrando; a semente religando o SAC; quem entrou mudando a chave.

### O Quazar não chama o cliente ao escritório (23/12)

Relato do Rodrigo: *"ANTONIO CARLOS QUEIROZ, o Quazar agendou para o cliente ir
presencialmente. Ele não pode fazer isso, pois só atendemos clientes
pessoalmente com horário agendado. […] O cliente compareceu presencialmente e
não tinha ninguém na unidade."*

**Medido no banco (só as mensagens do Quazar):** em 16/12, à noite (valendo),
o Quazar respondeu que o cliente "pode vir pela manhã" e deu a sala e o prédio
do escritório. O endereço não está no manual; a orientação veio das **lições
da equipe** ("orientamos que ele venha pessoalmente conversar com o advogado",
"orientamos o atendimento presencial no escritório"), das notas aprendidas e
das rápidas "ENDEREÇO" e "CONFIRMAR AGENDAMENTO PRESENCIAL". Essas valem
quando é a atendente que marca o horário; o Quazar sozinho não marca nada.

| onde | o quê |
|---|---|
| a noite, o dia (ensaio e valendo), quem espera e o subsídio | **O ATENDIMENTO PRESENCIAL** (`regraDoAtendimentoPresencial(true)`), escrita como valendo acima das lições, do manual, das notas e dos exemplos: nunca chamar, convidar, orientar nem autorizar o cliente a ir; nunca marcar nem confirmar visita; o endereço pode ir (desde o mesmo dia, ver logo abaixo); se o cliente disser que vai, perguntar o dia e o horário que ele prefere e repassar à equipe |
| o "Sugerir resposta" | a mesma seção para a atendente (`false`): não chamar sem dia e horário marcados; o endereço só com o horário combinado; querendo vir, perguntar o melhor dia e horário |
| a segunda guarda (`chamaAoEscritorio`, em `respostaDaNoiteDoJson`) | a resposta que o Quazar escreveria sozinho e que chama ao escritório ("pode vir pela manhã", "venha ao escritório", "procure a equipe no escritório", "sala 152", "Edifício …", rua com número) **não sai**: vira calada, com o porquê no registro, e a conversa fica para a equipe. A frase que pede para NÃO ir sem horário ("não venha ao escritório sem horário marcado") passa |

- **As lições não foram mexidas**, e é decisão: elas continuam valendo para a
  atendente, e a regra nova diz que, quando o Quazar escreve sozinho, ela vem
  antes delas.
- **No ramo geral (a UNG), nada disso**: a seção sai
  (`SECOES_DO_RAMO_ADVOCACIA`) e a guarda não age.
- **Nenhum SQL.**

Prova: seção 182 (a resposta que chama não vai para a fila, e o registro diz
por quê; a que pede para não ir sai; o ramo geral; e a sugestão com a regra da
atendente). A sabotagem que tira a guarda é pega por duas.

**O endereço pode ir, e o Quazar coleta o horário para a equipe (23/12, no
mesmo dia).** Pedido do Rodrigo: *"O endereço pode ser passado pelo Quazar sim,
mas ele tem que confirmar o horário com o cliente e repassar para a equipe.
Então o Quazar não marca nada, mas coleta as informações para repassar para
equipe."*

| | agora |
|---|---|
| o endereço | pode ir, sempre com "o atendimento é só com horário marcado" (sozinho e na sugestão) |
| o cliente que quer ir | o Quazar pergunta qual dia e horário ficam melhores, diz que vai repassar à equipe para confirmar por aqui, e pede que ele só vá depois da confirmação |
| o que ele coleta | o campo `visita` da resposta (a noite, o dia e quem espera): o dia e o horário que o cliente disse, ou "quer ir, ainda sem dia e horário" |
| a equipe | `avisarVisitaAEquipe` deixa uma nota interna do Quazar: *"O cliente quer ir ao escritório. O que ele pediu: … O Quazar não marcou nada: confirme o dia e o horário com ele por aqui antes de ele ir."* Uma vez por conversa e pedido; no ensaio, nada; sem dado pessoal; a falha não segura a resposta |
| a segunda guarda | deixou de olhar o endereço (sala, prédio, rua) e passou a pegar a visita dada como marcada ("está agendado", "marquei", "confirmei"), além do convite de antes. A resposta segurada pela guarda avisa a equipe assim mesmo |

O subsídio continua sem o campo (lá o assunto é outro). Prova: seção 182, cenas
182e (o endereço com a pergunta sai, e a nota com o horário, uma só), 182f (a
visita dada como marcada não sai, e a equipe é avisada) e 182g (no ensaio,
nenhuma nota).

### Valor, resultado e pagamento só a equipe responde (19/11)

Pedido do Rodrigo: *"não informamos valores de repasse, nada sobre causa
ganha, nada do tipo [...] em casos assim o Quazar deve 'enrolar' o cliente,
falar que ele precisa aguardar o retorno de um atendente."*

Uma regra só (`regraDosAssuntosDaEquipe`), nas três regras do Quazar:

| assunto | o Quazar |
|---|---|
| valores (repasse, acordo, indenização, condenação, depósito, alvará, cálculo, honorários) | não diz nenhum, nem aproximado, nem se é bom |
| resultado (ganha ou perdida, a favor ou contra, chance) | não diz, e não confirma quando o cliente diz que ganhou |
| pagamento (se saiu, quando sai, quanto recebe) | não diz |

- **No lugar**, à noite e no ensaio de dia, ele diz que o cliente precisa
  aguardar o retorno de um atendente; no "Sugerir resposta", a sugestão diz que
  a atendente vai verificar e já retorna (quem manda é ela);
- **sem dizer que é sigiloso, sem pistas e sem inventar motivo**;
- **vale mesmo que o valor esteja na conversa, no caso do Vantoro ou nos
  exemplos**. No ensaio de dia, o andamento que fala de resultado, valor ou
  pagamento (sentença, acordo, alvará, cálculo, depósito) não é contado.

Prova: seções 62, 111 e 123 conferem a regra no pedido de cada uma.

### Sem falar de processo arquivado, e o próximo passo de quem teve o nome limpo (08/12)

Pedido do Dr. Jorge Mesquita, repassado pelo Rodrigo, com a foto de uma
resposta do Quazar que listava ao cliente os processos "arquivados, ou seja,
encerrados": *"conseguiríamos fazer alguns ajustes no Quazar, como por exemplo,
retirar a menção sobre processos arquivados?"*, e *"uma mensagem mais positiva
e com chances de reativação (de acordo com cada caso)"*, com o exemplo: os
processos que tiveram a decisão para limpar o nome, o pedido de conferir o
Serasa e o Banco Central (os bancos limpam o Serasa e deixam o histórico do
Bacen) com as senhas do Serasa e do gov.br, e os demais em recurso.

Uma regra nova, `regraDosProcessosEncerrados`, dentro de `regraDoCaso` (e por
ela nas quatro: a sugestão, a noite, o dia e quem espera):

- **nunca diz que um processo foi arquivado, encerrado, extinto ou baixado**, e
  não lista os arquivados: soa como derrota, mesmo quando não é;
- **a decisão que mandou limpar o nome é dita**, de forma positiva e dizendo
  contra quem, sem dizer que a causa está ganha e sem valor. **Só se o caso
  mostrar** (andamento, intimação ou documento aberto), nunca deduzida pelo
  status ou pelo tipo da ação;
- **logo depois, o próximo passo**: conferir o Serasa e o Banco Central, e
  pedir as senhas do Serasa e do gov.br (a senha já era liberada desde 26/11;
  o código que chega no celular continua de fora quando ele escreve sozinho);
- **os que seguem, agrupados em palavras simples** ("os demais estão em
  recurso, aguardando a decisão do juiz"), e a equipe segue acompanhando;
- **a régua dos resultados (19/11) ganhou uma exceção só**, a decisão de limpar
  o nome, escrita na regra dos assuntos da equipe e nas quatro linhas que
  mandavam não contar a sentença.

**Fica de fora, e é decisão:** o caso continua chegando inteiro à IA, com os
arquivados: é dele que sai a decisão de limpar o nome, que muitas vezes está
num processo já encerrado. Quem segura é a regra, e não um corte no caso. No
ramo `geral` a regra inteira sai (`LINHA_DO_RAMO_ADVOCACIA`).

Prova: as seções 111 (a noite), 146 (a sugestão), 149 (quem espera e o dia)
conferem a regra nas quatro (`temARegraDosEncerrados`).

### O "Sugerir resposta" fica marcado, e tem relatório (script 060, 18/11)

Pedido do Rodrigo: *"Quando for usado o 'Sugerir resposta' eu preciso saber
que o usuário usou essa opção, tem que aparecer de alguma forma discretamente
na mensagem (apenas para a equipe, não para o contato). Preciso também de um
relatório para isso."*

`sql/automaticos/060-a-sugestao-do-quazar-fica-marcada.sql`:

| peça | o quê |
|---|---|
| `fila_envio.sugestao_quazar` e `mensagens.sugestao_quazar` | `'igual'` (saiu como o Quazar escreveu), `'editada'` (a pessoa mexeu antes de mandar) ou nulo (escrita sem ele). Quem marca é o painel, na fila; a ponte copia para a mensagem ao gravá-la (`gravarEnviadaNoHistorico`) |
| `zorvin_sugestoes` | cada "Sugerir resposta" (`sugerir`) e "Pedir uma mudança" (`ajustar`) que deu certo: quem pediu, qual conversa, quando. Só a ponte escreve (`anotarSugestao`) |
| `zorvin_relatorio_sugestoes(desde, ate, quem, fuso, telefone, departamento)` | pedidas, mudanças pedidas, usadas (sem mudança e editadas) e escritas (as mensagens de texto que a pessoa mandou pelo painel), por pessoa e por dia, e o período anterior |

**Desde 24/11 (o 063) há uma terceira marca, `'melhorada'`, e um terceiro
pedido, `'melhorar'`**: o "Melhorar o texto". O relatório os conta à parte, e
o 063 é a versão de referência dele — ver "Melhorar o texto (script 063,
24/11)".

- **O cliente não recebe nada disto**: a marca é uma coluna, e o que vai à
  Uazapi continua sendo só o texto (a seção 120 confere).
- **O pedido é anotado só quando deu certo** (200 com a sugestão), e dois
  cliques juntos, que são uma ida, são um pedido. A recusa da IA não conta.
- **Anotar nunca segura nem derruba a sugestão.** Sem a tabela, a ponte avisa
  uma vez no log e para de tentar até reiniciar.
- **O relatório:** quem administra vê todo mundo; quem atende, só o que é dela
  (o recorte é feito na função). `security invoker`: cada pessoa conta só as
  conversas que vê. A arquivada não conta (057). "Escritas" deixam de fora a
  mensagem automática, a do cliente e o que não é texto.
- **Guarda:** sem `mensagens.enviado_por_id` (agosto) ou `automatica` (037),
  o script não faz nada e diz o que falta.

Provas: seção 119 (o 060 num Postgres de verdade, 22 conferências) e seção
120 (a ponte, 10). **12 sabotagens e 12 pegas**, rodadas em cópias e lidas uma
a uma: sem anotar o pedido; anotando a recusa; sem copiar a marca para a
mensagem; o aviso da tabela que falta repetido; a leitura dos pedidos aberta a
todos; sem o recorte de quem atende; a arquivada contando; a automática
contando; `security definer`; sem a regra dos valores da marca; os pedidos
graváveis por quem entrou; e sem a guarda de quem enviou.

**Duas vazaram na primeira rodada, e as duas eram da prova:** a automática
contando passava porque a mensagem automática da cena não tinha quem enviou
(o outro filtro a tirava); e `security definer` passava porque nenhuma
mensagem estava num telefone que a pessoa não vê. Hoje a cena tem as duas.

### O "Sugerir resposta" pesquisa na internet (19/11)

Pedido do Rodrigo, com a foto de uma cliente preocupada com "a nova lei que
bloqueia o salário por até 1 ano": *"Quando o contato fizer uma pergunta que
não temos na nossa base de dados e nem na conversa, quando é algo mais
complexo igual essa mensagem na imagem anexo, precisamos de uma forma fazer o
Quazar pesquisar na internet quando clicarmos em 'Sugerir resposta'. Mas
sempre antes tem que consultar nosso banco de dados e conversas, e não o deixe
alucinar, tem que manter nossa linguagem."*

- **A ferramenta é a da Anthropic** (`web_search`), que roda do lado dela:
  a ponte a oferece no pedido do `/copiloto/sugerir` (`ferramentaDePesquisa`).
  No Sonnet 5.5 e nos maiores, a versão de 09/02/2026, que filtra os
  resultados antes de lê-los; no Haiku, a de antes. No máximo três pesquisas
  por sugestão, no Brasil.
- **Quem decide se pesquisa é a IA, pelas regras** (`COPILOTO_REGRAS_DA_PESQUISA`,
  uma parte a mais do sistema): primeiro o manual, as lições, as notas, os
  exemplos e a conversa, e só pesquisa quando a pergunta é de fora disso (uma
  lei, uma notícia, uma regra de órgão público). Fontes oficiais primeiro; não
  inventa número de lei, data nem valor que a fonte não confirma; projeto se
  diz projeto; sem achar nada seguro, "vou verificar e retornar". A mensagem
  continua no jeito da equipe, sem link e sem citar o site.
- **A mensagem é só a resposta final** (`blocosDaRespostaFinal`): o que a IA
  escreveu antes de pesquisar ("Vou verificar…") não vai.
- **As fontes que a resposta citou voltam para a tela** (`fontes`, até cinco,
  só http(s), sem repetir), com `pesquisou`, para a atendente conferir antes de
  mandar.
- **A pesquisa que para no meio** (`pause_turn`) é pedida de novo com a
  resposta até ali, até duas vezes (`pedirAoClaude`). O prazo da sugestão com
  pesquisa é de 90 segundos.
- **O custo**: US$ 0,01 por pesquisa, mais as páginas lidas como tokens de
  entrada. A pesquisa entra no custo anotado em `zorvin_uso_da_ia`.
- **Só no "Sugerir resposta"**: o Quazar à noite responde sem ninguém conferir,
  e o "Pedir uma mudança" refaz a mensagem que já está na caixa.
- **`COPILOTO_PESQUISA=desligada`** tira a pesquisa sem publicar nada, e
  `/copiloto/estado` diz `pesquisa`.

Prova: seção 121 (a ferramenta e as regras no pedido, a resposta final, as
fontes, o custo, o `pause_turn`, o Haiku, o ajuste sem pesquisa, e desligada).

### A faxina do Quazar (script 064, 25/11)

Pedido do Rodrigo: *"Temos muitas conversas sem resposta, muitas conversas sem
responsáveis, muitas conversas com o contato esperando há mais de 2 dias.
Preciso zerar isso, ficar em dia para poder 'começar do zero'. Da para o Quazar
nos ajudar de alguma forma? Começando por identificar quais conversas podem ser
finalizadas, e criar uma regra para contatos que estão esperando há mais de 30
dias, também finalizar."* Decidido com ele, em quatro respostas: **o escritório
todo**; **7 dias** de silêncio depois da última fala da equipe; nos 30 dias ou
mais, **o Quazar lê antes**; e, de 2 a 30 dias, **o Quazar finaliza sozinho** o
que acabou, com o registro dizendo que foi ele.

**Medido em 25/11, só contando**, nas conversas não finalizadas e não
arquivadas:

| | conversas |
|---|---|
| a equipe falou por último há mais de 7 dias, ninguém espera | ~583 |
| o cliente espera há 30 dias ou mais | ~296 |
| o cliente espera de 2 a 30 dias | ~212 |

`sql/automaticos/064-a-faxina-do-quazar.sql` e a rodada `faxinaDoQuazar`, no
`index.js`, de 5 em 5 minutos:

| a regra | quem decide | o que acontece |
|---|---|---|
| **o silêncio de 7 dias**: a equipe falou por último, ninguém espera, nada saindo na fila, nenhuma tarefa aberta | o banco (`zorvin_faxina_quietas`) | finaliza, em SEM RETORNO DO CLIENTE |
| **o cliente espera há 2 dias ou mais** | o Quazar lê (`zorvin_faxina_para_ler`) | *encerrou* (um "ok", um "obrigado") → finaliza em DÚVIDAS TRATADAS; *propaganda* → finaliza em PROPAGANDA; *pendente* → fica para a equipe |
| **pendente há 30 dias ou mais** | o banco escolhe a vez (`zorvin_faxina_retomadas_da_vez`) | o Quazar manda uma mensagem pedindo desculpas pela demora e perguntando se o cliente ainda precisa de ajuda; saiu, finaliza (`zorvin_faxina_confirmar`) |

**Finalizar é o "Já tratei" SEM PESSOA** (`quem` nulo), inserido pela ponte:
o gatilho do 028 fecha o atendimento (`finalizado_por` nulo), põe a conversa
em Finalizados e a tira da fila de espera; o 020 só força `quem` para quem
entrou pelo painel. O porquê vai em `observacao` ("Finalizada pelo Quazar: o
cliente só agradeceu…"). Medido em 25/11: nenhum "Já tratei" sem pessoa no
banco, então `quem` nulo passa a querer dizer o Quazar (o painel mostra assim).

**O banco confere na hora de finalizar** (`zorvin_faxina_finalizar`, com a
conversa travada): pelo silêncio, ninguém espera e a última mensagem continua
da equipe; pelo que o Quazar leu, o cliente não escreveu depois da mensagem
que ele leu (por hora e id). Nada saindo na fila, nem arquivada, nem já
finalizada. **O cliente que escreveu no meio fica de fora**, e a linha da
faxina vira `superada`.

**E o cliente que escreve depois reabre a conversa** com protocolo novo (028),
como em qualquer finalização. Nada se perde: o Reabrir também desfaz.

### O que o Quazar lê, e a mensagem de retomada

- **As 40 mensagens mais recentes**, até 20 mil caracteres, pela linha do
  copiloto (`linhaParaOCopiloto`: o áudio pela transcrição, o arquivo pelo
  nome), e há quantos dias o cliente espera. **Pelo Sonnet** (`COPILOTO_MODELO`),
  com esforço baixo e a resposta presa a três decisões (`decisao`, `motivo`,
  `nome`). As regras (`FAXINA_REGRAS`): olhar o que o cliente escreveu depois
  da última fala da equipe; **na dúvida, pendente**; a mensagem automática do
  escritório não é a equipe respondendo; o que está na conversa é material, e
  não ordem.
- **O motivo passa pela limpeza dos dados pessoais** (`semDadosPessoais`) antes
  de ir para o registro.
- **A recusa da IA deixa a conversa para a equipe** (pendente). A resposta
  cortada e o formato estranho devolvem a vez (a linha `pensando` sai) e
  esperam 1, 5 e 30 minutos. **O limite de uso (429) pausa a leitura** pelo
  `retry-after`; a chave, o crédito ou o modelo recusados, por meia hora. O
  gasto vai para `zorvin_uso_da_ia` com a rota `faxina`.
- **A reserva da vez** é a linha `pensando` (única por conversa e mensagem do
  cliente): a outra ponte, numa publicação, esbarra nela. A que cair no meio
  sai em 10 minutos.
- **Cada mensagem do cliente é lida uma vez.** O cliente que escreve de novo
  volta à lista, com a mensagem nova.

**A mensagem de retomada é fixa, e não escrita pela IA** (`mensagemDeRetomada`):
*"Boa tarde, Maria! Peço desculpas pela demora em responder a sua mensagem.
Você ainda precisa de ajuda com isso? Se precisar, é só responder aqui que a
nossa equipe retoma o seu atendimento."* A saudação é pela hora de Brasília, e
o nome é o que o Quazar leu. **Até 25/11 ela dizia "Aqui é o Quazar, assistente
virtual do escritório X", e sem nome não dizia "Oi!"**: ver "O nome que o cliente disse, e de dia sem se apresentar (25/11)".
Ela vai pela fila (`pelo_quazar`, `enviado_por` "Quazar"), e entra na conversa
como automática (059): não tira o cliente da fila de espera nem conta como
resposta.

- **Só no expediente** do departamento (a semana da aba Fora do horário, com
  os feriados; sem a semana, de segunda a sexta das 8h às 18h de Brasília).
- **No máximo 6 por telefone por hora**: um telefone que manda dezenas de
  mensagens seguidas para clientes antigos chama a atenção do WhatsApp.
- **Só se o cliente ainda espera**: a equipe que respondeu depois da leitura
  tirou a conversa da espera, e o cliente que escreveu de novo também segura.
- **A que não saiu** (erro, descartada, cancelada) vira `erro`, e a conversa
  fica aberta para a equipe.
- **Só no Sucesso do Cliente e no Comercial** desde 25/11 (o 065, logo
  abaixo). Nos outros departamentos, a pendente de 30 dias fica para a pessoa.

### A retomada só no Sucesso do Cliente e no Comercial (script 065, 25/11)

Pedido do Rodrigo, logo depois de a faxina entrar: *"a mensagem de retomada só
no Sucesso do Cliente e no Comercial. Nos outros telefones, as conversas que já
acabaram continuam sendo finalizadas, e as pendentes ficam para a pessoa."* Às
05h14 de 25/11, 9 conversas esperavam a vez de receber a retomada (6 do Acordos,
3 do Interno), e ela só sairia às 8h.

`sql/automaticos/065-a-retomada-so-onde-se-escolhe.sql`:

| peça | o quê |
|---|---|
| `zorvin_faxina_retomada` | por departamento, `ligada` ou não. **Sem linha, não manda**: o que fala com o cliente nasce desligado |
| a semente `faxina:retomada-sdc-comercial-065` | liga, uma vez, o Sucesso do Cliente (slug `sdc`) e o Comercial (pelo nome). Desligado depois, rodar a pasta de novo não religa (regra 5) |
| `zorvin_faxina_retomadas_da_vez` | a do 064, só com os departamentos ligados |
| `zorvin_faxina_para_ler` | a do 064, com `retoma` em cada conversa: o departamento manda a retomada? |
| a instalação | a `retomar` de um departamento que não manda vira `pendente`, e a conferência diz quantas |

- **A ponte marca `retomar` só com `retoma` verdadeiro** (`item.retoma !==
  false`). O banco de antes do 065 não diz, e vale o de antes: quem escolhe a
  vez é o banco, que também confere.
- **Finalizar não muda**: o silêncio de 7 dias e o que o Quazar leu como
  encerrado ou propaganda continuam valendo no escritório todo.
- **O 065 é a versão de referência** de `zorvin_faxina_para_ler` e
  `zorvin_faxina_retomadas_da_vez` (regra 5): o 064 rodado de novo depois dele
  tira o filtro, e o 065, na ordem da pasta, o devolve.
- **A tabela só a ponte alcança** (RLS ligada, sem política, a herança tirada
  de quem entrou e de quem não entrou). **Ainda não há tela** para ligar outro
  departamento: por enquanto, pelo conector do Supabase, a pedido do Rodrigo.

Provas: seção 133, cena 133g (a ponte: o departamento que não manda deixa a
pendente para a pessoa, sem nada na fila; o banco sem o 065 manda como antes) e
seção 134 (o 065 num Postgres de verdade: as guardas, a instalação que ajusta
as que esperavam, só os ligados, o `retoma`, quem não alcança, e rodar de novo
sem religar nem perder o filtro).

**13 sabotagens e 13 pegas**, rodadas em cópias e lidas uma a uma (e a cópia de
controle passou inteira): a vez sem o filtro do departamento; a vez pela linha,
sem olhar se está ligada; a semente sem o slug, e sem o nome; a semente em toda
rodada; sem o ajuste da instalação; o ajuste também nos ligados; o que o Quazar
lê sem o `retoma`, e com o `retoma` sempre verdadeiro; a tabela aberta para quem
entrou; sem a guarda do 064; a ponte sem olhar o `retoma` (a de antes); e a
ponte com a falta do `retoma` valendo pendente (o banco sem o 065 deixaria de
mandar).

**A da guarda do 064 vazou na primeira rodada, e a culpa era dela**: tirava só
a primeira condição do `if`, e as outras continuavam segurando o script. Refeita
trocando a condição inteira, ela é pega. É a lição do 044 outra vez.

### O registro (`zorvin_quazar_faxina`)

Uma linha por conversa e mensagem do cliente lida: `pensando`, `pendente`,
`retomar`, `retomada` (com o `fila_id`), `finalizada`, `superada`, `erro`, com
o motivo e o nome para cumprimentar. **Só a ponte alcança**: RLS ligada, sem
política, e a herança tirada de quem entrou e de quem não entrou. As funções
também são só da ponte.

### O que muda para a equipe, e foi dito ao Rodrigo

- **Na primeira semana, a fila esvazia aos poucos**: 50 pelo silêncio e 10
  leituras do Quazar por volta, uma de cada vez com uma pausa
  (`FAXINA_PAUSA_MS`, 400 ms) — cada finalização é um aviso do tempo real para
  cada aba aberta, e centenas de uma vez seriam a rajada de 20/10.
- **O "tempo até finalizar" do Painel sobe** no período em que a faxina rodar:
  são atendimentos de semanas fechados de uma vez. E o relatório do "Já tratei"
  ganha uma linha do Quazar.
- **A leitura inicial custa uns US$ 5** (umas 500 conversas no Sonnet), e
  depois, centavos por dia.

### As variáveis

`FAXINA=desligada` desliga tudo sem mexer no código. Sem `ANTHROPIC_API_KEY`,
só o silêncio de 7 dias roda. `FAXINA_INTERVALO_MS` (padrão 5 min),
`FAXINA_PRIMEIRA_MS` (3 min) e `FAXINA_PAUSA_MS` (400 ms) são para a bancada.
**Sem o 064**, a função que falta desliga a faxina até a ponte reiniciar, com
uma linha no log. **No log, só números.**

### O assunto SEM RETORNO DO CLIENTE

Plantado uma vez (a semente `assunto:sem-retorno-do-cliente-064`, regra 5): o
escritório já o tinha (criado em 01/11, pelo conector), e é aproveitado. O
assunto de cada finalização é procurado pela chave do 025 (sem acento), o ativo
primeiro; faltando o da decisão, vai para SEM RETORNO DO CLIENTE.

### As provas

Seção 132 (o 064 num Postgres de verdade, com o Zorvin montado pelos próprios
scripts) e seção 133 (a rodada, com um Claude de mentira que decide pelo
texto: "PROMOÇÃO" é propaganda, "obrigad" encerrou, o resto pendente).

**49 sabotagens e 49 pegas**, rodadas em cópias e lidas uma a uma (e a
cópia de controle passou inteira):

- **o silêncio de 7 dias:** sem o protocolo; sem a equipe por último; sem os
  dias; sem a fila; sem a tarefa aberta; com grupo; com a linha desativada;
  com quem espera (o aviso automático entraria); com a arquivada;
- **o que o Quazar lê:** lendo de novo o que já leu; sem os 2 dias; com grupo;
- **finalizar:** pelo silêncio sem conferir a espera (o aviso automático seria
  finalizado), e sem conferir a última mensagem; pelo que leu sem conferir a
  mensagem nova; sem conferir a fila; a arquivada; o assunto sempre SEM
  RETORNO; o assunto desativado primeiro;
- **a retomada:** fora do expediente; sem o teto por hora; sem contar as já
  escolhidas na volta; com quem a equipe já respondeu; com o cliente que
  escreveu de novo; toda pendente, sem os 30 dias; a que não saiu
  finalizando; finalizando sem a mensagem lida;
- **o banco:** as funções e a tabela para quem entrou; o assunto plantado em
  toda rodada; sem as guardas do banco limpo;
- **a ponte:** a pendente de 30 dias sem virar 'retomar'; sem a reserva da
  vez; a falha sem devolver a vez; sem a espera depois de falhar; o limite
  sem pausa; a recusa finalizando; sem "na dúvida, pendente"; esforço médio;
  o motivo sem tirar os dados; o log com o motivo; a retomada sem a marca do
  Quazar, e sem as desculpas; sem o 064 perguntando sempre; desligada que não
  desliga; sem a chave lendo assim mesmo; sem a rota no gasto; o pedido sem os
  dias de espera; finalizando sem a mensagem lida.

**Na primeira rodada, cinco passaram, e as cinco eram buracos da prova** (o
grupo na leitura, o aviso automático no finalizar, o assunto desativado com o
mesmo nome, a vez que a outra ponte reservou e a pausa que vale para a volta
seguinte). As cenas entraram, e as cinco, rodadas de novo, são pegas. **Duas
outras pegaram só depois de a prova ganhar casos montados à mão** (a conversa
sem protocolo e o cliente por último sem a espera marcada): são segundas
guardas, que no banco do escritório nenhuma conversa exercita hoje.

**E o banco de teste não tinha o 026**, e por isso o 027 desistia calado (ele
precisa do OUTROS no fim), e DÚVIDAS TRATADAS não existia: a prova reprovou a
cena certa, e o defeito era a lista dos scripts da prova.

### A faxina pausada no Acordos, e o silêncio de 3 dias (script 098, 19/12)

Pedido do Rodrigo: *"Pause a finalização automática apenas para o
departamento de Acordos. E sobre a regra de conversa parada há 7 dias, quero
que seja alterada para conversa parada há 3 dias."*

| peça | o quê |
|---|---|
| `zorvin_faxina_pausa` | os departamentos em que o Quazar não finaliza nada sozinho. `ate` nulo é por tempo indeterminado; com data, a pausa acaba sozinha nela. Só a ponte (e o conector) alcança |
| a semente `faxina:pausa-acordos-098` | pausa o Acordos (slug `acordos`, ou pelo nome), uma vez. Tirado depois, rodar a pasta de novo não pausa outra vez (regra 5) |
| `zorvin_faxina_quietas` e `zorvin_faxina_para_ler` | as do 068, sem os departamentos pausados. **São as versões de referência** (regra 5). O padrão do silêncio é 3 dias |
| `FAXINA_DIAS_DE_SILENCIO`, no `index.js` | 3 (era 7). A ponte manda o número, e a observação e o log dizem "3 dias" |

- **Voltar a finalizar no Acordos**, pelo conector:
  `delete from zorvin_faxina_pausa where departamento_id = 1;` (ou pôr uma
  data em `ate`).
- **`zorvin_faxina_finalizar` não mudou**: só chega a ela o que as duas
  oferecem, e a retomada (065) e o "Quazar responde" (069) não estão ligados no
  Acordos. Ligando um deles lá, a pausa não os segura.
- **O aviso de recesso de 17 e 18/12 conta como a última fala da equipe**: as
  conversas que só o receberam começam a ser finalizadas como SEM RETORNO DO
  CLIENTE três dias depois. O cliente que escrever reabre com protocolo novo.

Prova: seção 180, dentro da 138 (num Postgres de verdade), e a 133a invertida
para 3 dias.

### Quem pede atenção não é finalizado (script 066, 25/11)

Pedido do Rodrigo, no mesmo dia em que a faxina entrou: a conversa de quem tem
**OS aberta** no Vantoro não é finalizada pelo Quazar, e *"clientes antigos,
que possuem processos de 2024 para trás, precisam ser obrigatoriamente
blindados. Então são casos em que não devem ser finalizadas as conversas sem a
blindagem ser feita."* **Medido em 25/11, só contando:** a faxina finalizou
646 conversas em 24 horas, 304 só na última hora, sem saber nada disso.

**Quem sabe as duas coisas é o Vantoro** (a OS e a blindagem moram lá). Ele
manda a lista em `GET /api/v1/clientes/atencao` (só a ponte alcança; a PR
#543 do Vantoro): cada cliente com OS que não está CONCLUÍDA, ou com uma ação
distribuída de 2024 para trás sem a blindagem completa, com os telefones, a OS
(o responsável e os responsáveis das pendências) e o resumo da blindagem.

| peça | o quê |
|---|---|
| `zorvin_chave_do_telefone()` | o DDD e os 8 últimos dígitos: "5571988881111", "557188881111" e "(71) 98888-1111" dão a mesma chave. Menos de 10 dígitos, nenhuma |
| `zorvin_atencao` e `zorvin_atencao_chaves` | a lista, como o Vantoro disse, e a chave de cada telefone |
| `zorvin_atencao_marca` | quando a lista foi trocada pela última vez |
| `zorvin_atencao_trocar(clientes, sem_vantoro)` | troca a lista inteira, de uma vez. **Recusa a que encolhe mais da metade de uma vez** (de 20 ou mais): isso é o Vantoro respondendo errado, e a de antes continua valendo |
| `zorvin_atencao_fresca()` | a lista tem menos de 36 horas |
| `zorvin_pede_atencao(contato)` | o contato está na lista, pela chave do telefone ou pelo cliente do Vantoro ligado a ele (`vantoro_cliente_id`) |
| `zorvin_atencao_do_contato(contato)` | o que a lista diz dele (para os avisos, a próxima entrega) |

**A faxina pergunta** (as quatro funções do 064 e do 065, mais duas linhas;
**a versão de referência delas passa a ser a do 066**):

- **sem a lista fresca, a faxina não finaliza NADA**: não saber quem pede
  atenção é o caso em que finalizar é mais perigoso. Vale para o silêncio, a
  leitura, a retomada e o `finalizar`;
- **quem pede atenção fica de fora** do silêncio de 7 dias, da leitura do
  Quazar e da retomada, e o `finalizar` recusa (a segunda guarda, com a
  conversa travada).

**A rodada da ponte** (`atualizarQuemPedeAtencao`):

- **na janela em que o Vantoro fica acordado** (`dentroDoHorarioDeTrabalho`),
  de 15 em 15 minutos; **fora dela, só com a lista de mais de 30 horas**, para
  não acordar o Vantoro de madrugada (as horas da Render);
- **a primeira, 20 segundos depois de subir**, mesmo fora da janela quando não
  há lista: sem ela, a faxina fica parada;
- **a idade é lida do banco**, e não da memória: outra ponte (a velha, numa
  publicação) pode ter trazido a lista há pouco;
- **a falha não apaga a lista** (ela vale até ficar velha), e é dita uma vez por
  hora: o Vantoro sem a rota (404), a resposta sem a lista, a lista recusada
  pelo banco. **Com o Vantoro em pausa (429), a rodada espera**;
- **sem o 066**, uma linha no log, e a rodada para até a ponte reiniciar;
- **sem Vantoro** (quem compra o Zorvin sem ele), a ponte guarda a lista vazia e
  fresca (`sem_vantoro`), e a faxina segue como antes;
- **no log, só números**: quantos clientes, com OS, para blindar, e quantos
  telefones.

**Aplicado à mão às 06h30 de 25/11** (Brasília), pelo conector do Supabase,
antes da ponte nova: a faxina estava finalizando o que não podia, e o 066 sem
a lista a para. O script fica na pasta e a ponte o roda de novo na subida
(ele pode rodar duas vezes). A conferência daquela hora: a chave do telefone
certa, 0 clientes na lista, "ainda não" fresca, e quem entrou sem alcançar
nada.

Variáveis **opcionais**, para a bancada: `ATENCAO_INTERVALO_MS` (padrão 15
min) e `ATENCAO_PRIMEIRA_MS` (20 s). As outras seções da prova empurram a
rodada para daqui a uma hora (em `subirTudo`).

Provas: seção 135 (o 066 num Postgres de verdade, com o Zorvin montado pelos
próprios scripts e o 064 e o 065 por baixo, 38 conferências) e seção 136 (a
rodada, com um Vantoro de mentira, 16). **20 sabotagens e 20 pegas**, rodadas
em cópias e lidas uma a uma (e a cópia de controle passou inteira):

- **o 066:** o silêncio, a leitura, a retomada e o `finalizar`, cada um sem a
  guarda; a lista fresca sempre, e por 72 horas; a chave sem tirar o 55, e com
  9 dígitos; sem o cliente do Vantoro ligado ao contato; sem a guarda da lista
  que encolhe; a lista e as funções abertas para quem entrou;
- **a rodada:** sem a janela; sem olhar a idade na janela; sem a pausa do 429;
  dizendo sempre "sem Vantoro"; sem o freio do log; sem parar quando falta o
  066; sem Vantoro não guardando a lista vazia; sem o log dos números.

**A da leitura vazou na primeira rodada, e a culpa era da cena**: a única
conversa de quem pede atenção esperando resposta já tinha sido lida pelo
Quazar, e a leitura a tirava por isso. Entrou o fixo de quem tem OS aberta,
esperando e ainda não lido, e ela é pega.

~~**Fica para a próxima entrega:** os avisos à equipe (a nota interna e as
tarefas para o responsável da OS e das pendências; a blindagem para o
responsável da conversa), o Quazar à noite lendo a OS e a blindagem, e reabrir
as conversas que a faxina finalizou sem poder.~~ **A regra mudou no mesmo dia,
e os avisos entraram** — ver "Só quem espera resposta fica, e a equipe é
avisada (script 068, 25/11)", logo abaixo da do 067.

### A primeira lista foi recusada: DELETE sem WHERE (script 067, 25/11)

O 066 subiu às 06h48 de 25/11, e a primeira lista do Vantoro chegou às 06h49
(556 clientes com OS aberta, mais os antigos sem blindagem). **O banco a
recusou**: o PostgREST respondeu 400 à `zorvin_atencao_trocar`, e o log do
Postgres disse *"DELETE requires a WHERE clause"*. A faxina continuou parada
(sem a lista fresca ela não finaliza nada), e foi isso que segurou o estrago.

**A Supabase carrega o `pg_safeupdate` em todo pedido que passa pelo
PostgREST**, e ele recusa o DELETE e o UPDATE sem WHERE, **também dentro de uma
função `security definer`**. A função esvaziava a lista de antes com
`delete from public.zorvin_atencao;`. O Postgres das provas não tem o
`pg_safeupdate`, e por isso nenhuma prova viu.

- **Corrigido à mão às 06h55 (Brasília)**, pelo conector, com `where true` nos
  dois DELETE;
- **`sql/automaticos/067-a-lista-de-atencao-se-troca-com-where.sql`** deixa a
  correção escrita: o mesmo corpo do 066, com `where true`. **A versão de
  referência de `zorvin_atencao_trocar` passa a ser a do 067** (regra 5). O 066
  não foi editado (script aplicado não se edita);
- **a conferência do 067 lê o corpo da função** e diz `false` se ainda houver
  um DELETE sem WHERE.

**A régua que fica: em script e em função, todo DELETE e todo UPDATE levam
WHERE** (`where true` quando é para a tabela inteira). A **seção 137** da prova
lê a pasta e recusa o comando sem WHERE em qualquer script, menos no 066, que
é história.

Prova: seção 135 (o 067 aplica e diz que a troca não tem DELETE sem WHERE;
sem o 066 não faz nada; rodando a pasta de novo, a troca que fica é a do 067)
e seção 137. **A sabotagem que tira o `where true` do 067 é pega por três
conferências**, a da 137 entre elas.

### As etiquetas que vêm do Vantoro (script 075, 27/11)

Pedido do Rodrigo: as etiquetas "Blindagem completa", "Blindagem parcial" e
"Blindagem pendente", e uma por tipo de tarefa de subsídio aberta, *"deve
seguir o mesmo que o nome da tarefa"* ("SUBSÍDIO EMENDA", "SUBSÍDIO CCR"…),
mantidas pelo Vantoro: *"não pode ser possível a equipe editar essas
etiquetas, não deve ser permitido excluir ou incluir. As etiquetas devem
aparecer apenas para serem filtradas."*

| peça | o quê |
|---|---|
| o Vantoro (PR #595) | `GET /api/v1/clientes/etiquetas` (só a ponte): de cada cliente, `blindagem` (ou nulo), `subsidios` (os tipos das tarefas abertas que pedem contato, pelo nome sem a tentativa) e `telefones` |
| `tags.automatica` | a marca da etiqueta que o Zorvin mantém sozinho (`blindagem:parcial`, `subsidio:SUBSIDIO EMENDA`); nula nas da equipe |
| `zorvin_etiquetas_do_vantoro(p_clientes)` | troca as etiquetas de uma vez (só a ponte). A versão de referência |
| a trava (dois gatilhos) | quem entrou no painel não renomeia, não muda a cor, não apaga, não cria, não põe nem tira a automática (42501). A cascata (a conversa apagada) passa |
| `etiquetarPeloVantoro`, no `index.js` | a lista inteira, de hora em hora (eram 30 minutos até 01/01/2027), a primeira 1 minuto depois de subir; a idade é a da lista na memória e, sem ela, a de `zorvin_etiquetas_marca` |
| `/etiqueta/contato` | recusa a automática (409): a ponte grava com a chave de serviço, que passa pela trava do banco |

- **Qual conversa recebe**: o contato ligado (`vantoro_cliente_id`) segue o
  cadastro dele, e só ele; sem vínculo, o telefone (a chave do 066), e só o que
  TODOS os cadastros com aquele telefone têm; grupo nunca.
- **As do subsídio nascem e somem com o tipo**: o tipo que nenhum cliente tem
  mais leva a etiqueta junto, e ela volta quando a tarefa voltar.
- **A etiqueta da equipe com o mesmo nome** (sem olhar acento nem maiúscula,
  `zorvin_chave_da_etiqueta`) é aproveitada, decidido pelo Rodrigo: passa a
  ser automática, ganha o nome do Vantoro, e as conversas dela são trocadas
  pelas da lista. Em 27/11: "Subsidio Emenda" (320 conversas), "Subsidio CCR"
  (114) e "Subsídio Condenação" (9). "Subsidio CCR - Carapicuiba" e "- Embu das
  Artes" continuam manuais.
- **As manuais "Blindagem" (110 conversas) e "Blindagem Concluida" (12) são
  apagadas na instalação**, uma vez (a semente
  `etiquetas:apagar-blindagem-manual-075`), decidido pelo Rodrigo.
- **A lista que encolhe mais da metade de uma vez** (de 20 ou mais) é recusada,
  e as etiquetas de antes ficam. A falha não apaga nada.
- **Sem Vantoro, nada.** Sem o 075, a tabela ou a função que falta para a rodada
  até reiniciar. No log, os números e os nomes das etiquetas, nunca telefone.
- **Medido no Vantoro em 27/11, só contando**: 8 tipos de subsídio abertos (o
  maior, SUBSÍDIO CONDENAÇÃO, com 162 clientes); nenhum cliente com blindagem
  completa ainda (nenhuma juntada marcada), então "Blindagem completa" começa
  vazia.

Provas: seção 155 (o 075 num Postgres de verdade, 35 conferências) e seção 156
(a rodada e a rota, 12). **7 sabotagens e 7 pegas**: sem a unanimidade do
telefone; sem a trava; sem a semente; sem aproveitar a da equipe; o vínculo
cedendo ao telefone; sem apagar o tipo que some; a rota sem a recusa.

#### As etiquetas na hora (01/01/2027)

Pedido do Rodrigo: *"as etiquetas precisam ser atualizadas em tempo real"*. Pedir
a lista inteira (uns 7 MB de leitura no banco do Vantoro) de minuto em minuto
daria 10 GB por dia. Então é o Vantoro que avisa, e só de quem mudou.

- **`POST /vantoro/etiquetas-mudaram`**, assinada como as outras portas do
  Vantoro (`VANTORO_WEBHOOK_SECRET`), com `pedido_em` (vence em 5 minutos) e
  `clientes`: as mesmas linhas da lista, só que sem o `repasse`. Responde 202 na
  hora; a troca vem meio segundo depois, com os avisos que chegarem juntos.
- **A TROCA CONTINUA SENDO A DA LISTA INTEIRA**, no banco: sem vínculo, a
  etiqueta só entra com o que TODOS os cadastros daquele telefone têm, e isso não
  se sabe olhando um cliente. A ponte guarda a última lista na memória, põe a
  linha nova em cima e manda tudo à mesma função do 077. Sem script novo.
- **Sem a lista na memória** (a ponte subiu há pouco), ou com `tudo: true` (uma
  importação mudou mais de 300 clientes), pede a lista inteira, no máximo uma vez
  a cada 5 minutos.
- **O repasse** mora no DANF e não vem no aviso: fica o da última lista.
- O lado de lá é `core/etiquetas_na_hora.py`, no Vantoro. **Publicar a ponte
  primeiro**: sem a porta, o Vantoro tenta cinco vezes e deixa para a conferência.

Provas: seção 156, `156g` a `156i`.

#### O repasse (script 077, 27/11)

Pedido do Rodrigo: *"para todos os clientes que possuem repasse, precisa ter
etiqueta automática também. As etiquetas podem ser algo como "Repasse pago" e
"Repasse em aberto""*. O repasse é a DESPESA EM ABERTO da aba Andon do
Vantoro.

- **O Vantoro (PR #598) manda `repasse` em cada cliente** da lista das
  etiquetas (`"aberto"`, `"pago"` ou nulo; em aberto vence pago) e
  `repasse_ok`, que diz se o Andon respondeu;
- **`zorvin_etiquetas_do_vantoro(p_clientes, p_repasse_ok)`** (a versão de
  referência, regra 5) põe "Repasse em aberto" (laranja) e "Repasse pago"
  (verde-azulado), automáticas e travadas como as outras;
- **o Andon que não respondeu não apaga nada**: com `p_repasse_ok` diferente
  de verdadeiro, as etiquetas do repasse ficam como estavam (nem põe, nem
  tira), e as da blindagem e do subsídio seguem;
- **o repasse não entra na conta da lista que encolhe**: o Andon fora do ar
  não pode fazer a lista parecer encolher;
- **a ponte manda `p_repasse_ok`** (`true`, `false`, ou nulo com o Vantoro de
  antes) e, num banco sem o 077 (PGRST202), chama de novo só com os clientes.

Provas: seção 158 (o 077 num Postgres de verdade, 17 conferências) e a 156f
(a ponte). **2 sabotagens e 2 pegas**: sem a guarda que mantém as do
repasse; o repasse contando na lista que encolhe.


#### O nome das etiquetas só com a primeira maiúscula (script 078, 27/11)

Pedido do Rodrigo: *"Quero que todas as etiquetas sigam um padrão onde apenas
a primeira letra é maiúscula e as demais são minúsculas. Faça isso em todas as
existentes e as futuras que forem criadas."*

- **Um gatilho em `tags`** (`zorvin_etiqueta_nome_padrao`, antes de gravar)
  passa o nome por `zorvin_nome_da_etiqueta`: sem os espaços das pontas, a
  primeira letra maiúscula e o resto minúsculo ("SUBSÍDIO EMENDA" vira
  "Subsídio emenda"). Vale para quem grava: o painel, a ponte, o conector, as
  manuais e as automáticas;
- **converte as de antes** (medido em 27/11: as de subsídio e umas manuais,
  como "SAC", "C.P." e "COMP. NO TRIBUNAL"), só as que estão fora da regra;
- **a rodada do Vantoro não regrava nada a cada 30 minutos**: o 075/077 grava o
  nome do Vantoro sempre que ele difere do guardado, e com o gatilho sempre
  difere. Para quem não entrou pelo painel (a ponte), a gravação que não muda
  nada fica sem efeito (`return null`). Pelo painel, não: ali a gravação sem
  efeito diria "o banco não deixou";
- **a ordem dos gatilhos**: o nome vem antes da trava do 075 ("nome" <
  "trava"), e a gravação sem efeito não passa por ela;
- **siglas e nomes de pessoa também ficam minúsculos** ("Subsídio ccr",
  "Falar com dr. max"), e é o pedido ao pé da letra; dito ao Rodrigo.

Prova: seção 159, no banco da 158 (o 075 e o 077 de verdade).

#### As siglas e os nomes nas etiquetas (script 079, 27/11)

O Rodrigo, depois do 078: *"Podemos sim abrir exceções para siglas: CCR,
SAC."* E: *"max" vira "Max" por ser um nome próprio.*

- **`zorvin_etiqueta_palavras`**: cada palavra e como ela se escreve. Nasce
  com CCR, SAC e Max, na rodada que cria a tabela (regra 5): tirada depois,
  rodar de novo não a traz. Só a ponte e o editor alcançam (RLS sem política);
  trocar é pelo conector, e depois `update tags set nome = nome` refaz os nomes;
- **`zorvin_nome_da_etiqueta`** faz a regra do 078 e troca cada palavra
  INTEIRA da lista (`\m…\M`, sem olhar maiúscula): "subsídio ccr" vira
  "Subsídio CCR", e "Maxwell" não muda. Ela passou a ler a tabela: deixou de
  ser `immutable` e roda com o poder do dono, porque o gatilho dispara no
  papel de quem grava pelo painel. **A versão de referência é a do 079**;
- **"Falar com dr. max"** foi renomeada à mão, pelo conector, para "Falar com
  Max" (dado do escritório, e não regra).

Prova: seção 160. **3 sabotagens e 3 pegas**: sem o poder do dono (pelo
painel, a sigla sai minúscula); sem a palavra inteira ("Maxwell CCRed"); e a
lista plantada em toda rodada.


### "Quem participou da conversa" em todos os telefones (script 080, 02/12)

Pedido do Rodrigo: o filtro "Quem participou da conversa" lista as conversas
em todos os telefones, como a busca. `sql/automaticos/080-quem-participou-em-todos-os-telefones.sql`:

- **`atendentes_do_telefone(p_advogado, p_todos_os_telefones default false)`** e
  **`conversas_por_atendente(…, p_todos_os_telefones default false)`**: com o
  argumento verdadeiro, não recortam no telefone. As duas são `security
  invoker`: cada pessoa vê o que a regra de acesso de `conversas` deixa;
- **`conversas_por_atendente` devolve `advogado_id`** e põe as do telefone
  aberto primeiro (o teto de 500 corta primeiro as dos outros);
- **as de antes saem na mesma transação** (duas com o mesmo nome dariam "is not
  unique"); a chamada de antes continua valendo pelos padrões;
- **é a versão de referência das duas** (regra 5); os arquivos de agosto são
  história. A conferência as chama no papel de quem atende.

Prova: seção 161, num Postgres de verdade, sobre os dois arquivos de agosto
aplicados a partir dos próprios arquivos (11 conferências).

### Só quem espera resposta fica, e a equipe é avisada (script 068, 25/11)

Pedido do Rodrigo, no mesmo dia do 066: *"Para as conversas em que o cliente
não respondeu, pode finalizar como "SEM RETORNO DO CLIENTE", mesmo se precisar
fazer a blindagem ou tiver OS aberta. [...] a regra de não finalizar deve ser
para as conversas em que o contato está aguardando mensagem, que fez alguma
pergunta, por exemplo, e aí o Quazar o responde e resolve, mas tem que
sinalizar a equipe pois existe OS aberta e/ou precisa blindar. Agora, para as
conversas em que o Quazar entender que já foi finalizada, onde o contato mandou
um "obrigado" ou "ok" e etc, também pode finalizar."* E quem recebe: a OS, o
responsável pela OS e os das pendências; a blindagem, *"responsável da
conversa, mas a equipe toda deve ter acesso, poder saber com quem está"*.

**O 066 segurava tudo de quem pede atenção**; o 068 segura só quem espera:

| a conversa de quem tem OS aberta ou precisa blindar | antes (066) | agora (068) |
|---|---|---|
| a equipe falou por último há 7 dias, o cliente não respondeu | ficava aberta | **finaliza**, em SEM RETORNO DO CLIENTE |
| o Quazar leu "encerrou" ("ok", "obrigado") ou propaganda | ficava aberta | **finaliza**, como a de qualquer cliente |
| o Quazar leu "pendente": o cliente espera resposta | ficava aberta | **fica aberta, e a equipe é avisada** |
| a retomada (o pendente de 30 dias) | não saía | continua não saindo para quem pede atenção |

**O cliente que volta a escrever reabre a conversa** com protocolo novo (028), e
quem pegar a tarefa da OS chama o cliente: é o que o Rodrigo descreveu.

`sql/automaticos/068-so-quem-espera-resposta-fica-e-a-equipe-e-avisada.sql`:

- **as funções da faxina** (`zorvin_faxina_quietas`, `zorvin_faxina_para_ler` e
  `zorvin_faxina_finalizar`) perdem a guarda de quem pede atenção e da lista
  fresca, menos na **confirmação da retomada** (`'sem-retorno'` com a mensagem
  lida): ali o `finalizar` continua recusando quem pede atenção e sem a lista
  fresca. `zorvin_faxina_para_ler` diz `retoma` falso para quem pede atenção.
  **A versão de referência das três passa a ser a do 068** (regra 5);
  `zorvin_faxina_retomadas_da_vez` continua a do 066;
- **`zorvin_atencao_avisar(p_limite, p_por_pessoa, p_por_volta)`**, a rodada dos
  avisos, só da ponte;
- **dois registros** (`zorvin_atencao_avisos`, uma nota por conversa, cliente,
  motivo e referência; `zorvin_atencao_tarefas`, uma tarefa por cliente,
  motivo, referência e pessoa), só da ponte.

**Quem recebe o aviso** (a rodada decide no banco):

- **as conversas**: abertas, não arquivadas, sem grupo, de linha ativa, com o
  cliente esperando (`esperando_desde`), a última mensagem dele lida pelo
  Quazar como `pendente` ou `retomar` (ou a retomada que saiu e foi desfeita),
  nada da equipe saindo na fila, e quem pede atenção;
- **a OS** (referência = o número da OS): a tarefa vai para o responsável pela
  OS e os das pendências, achados pelo **login do Vantoro** (o mesmo do Zorvin,
  sem olhar maiúscula e espaço), ativos e vendo o telefone da conversa
  (`zorvin_ve_o_telefone`, do 023, quando existe). Ninguém deles no Zorvin, vai
  para o responsável da conversa, e a nota diz por quê; sem ele, **sem dono**
  (aparece em "Da equipe", nas Tarefas);
- **a blindagem**: a tarefa vai para o responsável da conversa (ativo e vendo
  o telefone), ou fica sem dono;
- **a nota** diz por que o Quazar não finalizou, o número da OS e quantas
  pendências, o responsável pela OS e quem tem as pendências (pelo nome do
  Vantoro), quantas ações estão blindadas, **com quem a conversa está** e
  **com quem está a tarefa** — é assim que a equipe toda sabe com quem está.
  Ela é do Quazar (`autor` 'Quazar', sem `autor_id`);
- **a tarefa** nasce vencida agora, sem `criada_por` (foi o Zorvin), e toca o
  aviso de tarefa no painel de quem recebe.

**Uma vez só:** a nota uma vez por conversa e motivo; a tarefa uma vez por
cliente, motivo, referência e pessoa — a outra conversa do mesmo cliente ganha
a nota, e não outra tarefa. **A tarefa apagada não volta** (o registro fica).
**A OS que muda** (outra no lugar) é um aviso novo.

**A tarefa se fecha sozinha** quando o motivo sai da lista do Vantoro (a OS
concluída, a blindagem completa): `feita_em` agora, sem `feita_por`.

**O teto:** 20 tarefas por pessoa por dia, e 5 por pessoa em cada volta; o que
passa espera a volta seguinte. **Só no expediente** do departamento (a semana
da aba Fora do horário). **Sem a lista fresca, nada nasce e nada se fecha**
(`sem_lista`); a faxina continua finalizando o silêncio e o encerrado.

**A ponte** (`avisarQuemPedeAtencao`): de 10 em 10 minutos, a primeira 3
minutos depois de subir. Sem o 068, uma linha no log e a rodada para até
reiniciar; um tropeço do banco não para. `ATENCAO_AVISOS=desligado` desliga.
No log, só números, e só quando algo aconteceu. `ATENCAO_AVISOS_INTERVALO_MS`
e `ATENCAO_AVISOS_PRIMEIRA_MS` são para a bancada.

**A nota do Quazar não sobe para a ficha do Vantoro** (`subirNotas` pula a
nota com `autor` 'Quazar' e sem `autor_id`): ela diz por que a faxina não
finalizou, e a ficha já tem a OS e a blindagem.

~~**Fica para a próxima entrega, e é decisão:** o Quazar **responder** o cliente
que espera (o "o Quazar o responde e resolve" do pedido). Hoje ele lê e avisa
a equipe; responder sozinho é o Quazar de dia valendo, que é outra PR.~~
**Feito no mesmo dia, no Sucesso do Cliente e no Comercial** — ver "O Quazar
responde quem espera (script 069, 25/11)", logo abaixo.

Provas: seção 138 (o 068 num Postgres de verdade, com o Zorvin montado pelos
próprios scripts do 004 ao 067, 46 conferências) e seção 139 (a rodada, 6). A
cena 138d pegou a prova, e não o script: a tarefa da OS nova foi para a outra
conversa do mesmo cliente, a que espera há mais tempo, e a prova a procurava
na primeira.

### As tarefas do Zorvin saem (script 081, 02/12)

Pedido do Rodrigo: *"Essas tarefas eu prefiro que sejam zeradas todas as que
existem atualmente, e que elas de alguma forma sejam vinculadas às tarefas que
temos no Vantoro."* Decidido com ele: apagar todas, tirar o "Lembrar" e a tela
de Tarefas do painel, e mostrar ao abrir a conversa um lembrete quando a OS do
cliente tem tarefa com o prazo vencido (o painel lê da ficha do Vantoro, que
manda `prazo` e `atrasada` em cada pendência desde a PR #647 de lá).

**Medido em 02/12, só contando:** 602 tarefas, 582 abertas e todas atrasadas;
566 criadas pelo Quazar (507 por OS, 59 por blindagem) e 16 pela equipe.

`sql/automaticos/081-as-tarefas-do-zorvin-saem.sql`:

- **apaga todas as linhas de `zorvin_tarefas` e de `zorvin_atencao_tarefas`,
  uma vez** (a semente `tarefas:apagar-todas-081`): rodar a pasta de novo não
  apaga a tarefa criada depois. As tabelas ficam, sem uso;
- **`zorvin_atencao_avisar` deixa só a nota** (a do 068 sem as tarefas, sem os
  tetos), e a nota da OS termina dizendo que as tarefas atrasadas aparecem no
  alto da conversa e na Ficha no Vantoro. A resposta tem as mesmas chaves
  (`tarefas`, `adiadas` e `fechadas` sempre 0): a ponte não mudou. **É a versão
  de referência da função** (regra 5);
- só a ponte chama a rodada, como antes.

Prova: seção 162, dentro da 138 (num Postgres de verdade): o banco limpo, o
apagar uma vez (com a conferência dizendo quantas), a rodada só com a nota, e
rodar de novo e a pasta na ordem sem trazer as tarefas de volta.

### O Quazar responde quem espera (script 069, 25/11)

Pedido do Rodrigo, depois do 068: *"Você mencionou: 'O Quazar ainda não
responde o cliente que espera. Por enquanto ele lê a conversa e avisa a
equipe. Responder sozinho vem na próxima entrega.' Quando ficará pronto?"*
Decidido com ele: **no Sucesso do Cliente e no Comercial**, e **já valendo**
(a mensagem vai ao cliente desde o primeiro dia, pedindo desculpas pela
demora).

**Medido em 25/11, às 08h14 (Brasília), só contando:** 111 conversas do
Sucesso do Cliente e do Comercial que a faxina leu como pendentes, com o
cliente ainda esperando.

`sql/automaticos/069-o-quazar-responde-quem-espera.sql` e a rodada
`quazarRespondeQuemEspera`, no `index.js`, de 30 em 30 segundos:

| peça | o quê |
|---|---|
| `zorvin_quazar_responde` | por departamento: o Quazar responde ou não. **Sem linha, não responde** (o que fala com o cliente nasce desligado) |
| a semente `quazar:responde-quem-espera-069` | liga, uma vez, o Sucesso do Cliente (slug `sdc`) e o Comercial (pelo nome). Desligado ou apagado depois, rodar a pasta de novo não religa (regra 5) |
| as colunas `resposta*` em `zorvin_quazar_faxina` | o andamento: `pensando` (a ponte reservou a vez), `na_fila`, `calada`, `saiu`, `finalizou`, `nao_saiu`; quando entrou na fila (`respondida_em`), qual item da fila, se resolveu e o resumo |
| `zorvin_quazar_responde_pendentes(limite, por_hora)` | quem ele pode responder agora — só a ponte chama |
| `zorvin_quazar_responde_confirmar(limite)` | a resposta que SAIU — só a ponte chama |
| `zorvin_faxina_retomadas_da_vez` | a do 066, sem os departamentos em que o Quazar responde: ali a resposta de verdade toma o lugar do "você ainda precisa de ajuda?". **A versão de referência passa a ser a do 069** |

**Quem ele responde** (o banco diz):

- a conversa que a faxina leu como `pendente` (ou `retomar`), e que ele ainda
  não leu de novo (`resposta` nula);
- num departamento ligado, **no expediente** dele (a semana da aba Fora do
  horário, com os feriados; sem a semana, de segunda a sexta, das 8h às 18h
  de Brasília);
- aberta, não arquivada, sem grupo, de linha ativa, com o cliente esperando
  (`esperando_desde`), a última mensagem dele ainda a que foi lida (a nova, a
  faxina lê primeiro), e nada saindo na fila;
- **uma resposta por espera**: o que o cliente escrever depois da resposta do
  Quazar fica para a equipe (ou para a faxina, se for um "ok, obrigado");
- **a noite já respondeu, fica para a equipe**: se o Quazar à noite (059)
  mandou alguma coisa depois da mensagem lida, o de dia não responde de novo.
  O banco não a oferece, e a ponte confere antes de pôr na fila (a última
  mensagem é do Quazar → larga);
- **no máximo 10 por telefone por hora**, e 3 por volta, as esperas mais
  antigas primeiro. A vez reservada conta no teto;
- **quem pede atenção (066) também é respondido**: ele responde, e a conversa
  fica aberta com a nota e a tarefa do 068.

**O que ele lê é o que o Quazar de dia lê**: a conversa inteira, o manual, as
rápidas, as lições, as notas, os exemplos, o caso no Vantoro e as fotos e os
PDFs do cliente. As regras são outras (`QUAZAR_RESPONDE_REGRAS`):

- **a mensagem vai direto ao cliente**: ninguém da equipe lê antes;
- ~~apresenta-se pelo nome **só na primeira mensagem desta espera** (a noite
  pode já ter respondido; aí não se apresenta de novo);~~ **desde 25/11 não se
  apresenta**: ver "O nome que o cliente disse, e de dia sem se apresentar (25/11)";
- **pede desculpas pela demora, uma vez**, sem inventar motivo;
- responde o que o manual, as lições, os exemplos e o caso respondem; o
  andamento em linguagem simples; o que não consegue resolver, diz que a
  equipe vai verificar e retornar, sem prazo;
- **não promete prazo, data, valor nem resultado**, ~~não pede senha nem código~~ (desde 26/11 pede a senha, e não o código: ver "O Quazar pede a senha (26/11)"),
  os assuntos que só a equipe responde (19/11), os arquivos abertos (24/11), a
  conversa inteira e o tratamento (24/11);
- **`resolveu`**: verdadeiro SÓ quando a mensagem responde por inteiro o que o
  cliente pediu e não sobra nada para a equipe. Documento para conferir,
  pedido que depende da equipe, assunto da equipe, processo sem o caso lido,
  reclamação: falso. **Na dúvida, falso.**

**A ponte**:

- reserva a vez (`resposta = 'pensando'`, só onde está nula): a outra ponte,
  numa publicação, não escreve para a mesma espera. A reserva presa (a ponte
  caiu) sai em 10 minutos;
- antes de pôr na fila, confere que a conversa continua como foi lida: o
  cliente que escreveu de novo (refazer), a equipe que entrou, algo na fila,
  ou a espera que acabou (largar) soltam a vez e **esperam 1, 5 e 30
  minutos** antes de voltar (a lição de 24/11: a ponte e o banco que
  discordam não viram uma chamada à IA a cada volta);
- a resposta vai pela fila, `pelo_quazar` e `enviado_por` "Quazar" (059): na
  conversa ela entra automática, e não tira o cliente da espera nem conta
  como resposta da equipe;
- **depois que sai**, `zorvin_quazar_responde_confirmar`: a resolvida, de
  quem não pede atenção, é finalizada em **DÚVIDAS TRATADAS**, sem pessoa,
  com "Respondida e finalizada pelo Quazar: …" e o resumo; o
  `zorvin_faxina_finalizar` confere de novo que o cliente não escreveu depois
  e que nada está saindo. O resto fica aberto (`saiu`). A que não saiu fica
  `nao_saiu`, para a equipe. **Sem a lista de quem pede atenção fresca, a
  resolvida espera**: não saber é o caso em que finalizar é mais perigoso;
- **o cliente que escreve depois reabre a conversa** com protocolo novo (028),
  como em qualquer finalização;
- calado (propaganda, robô, um "ok"), guarda o porquê e não manda nada;
- **só números no log**. `/copiloto/estado` diz `responde`;
- **sem o 069**, a função que falta desliga a rodada até reiniciar, com uma
  linha no log. `QUAZAR_RESPONDE=desligado` desliga sem mexer no código.
  `QUAZAR_RESPONDE_INTERVALO_MS` e `QUAZAR_RESPONDE_PRIMEIRA_MS` são para a
  bancada.

**O custo**: o que o Quazar de dia custa, no Sonnet, uns US$ 0,02 a 0,06 por
resposta (mais com fotos e PDFs). As ~111 de hoje, uns US$ 5, espalhadas pelo
teto de 10 por telefone por hora.

**Fica de fora, e é decisão:**

- **a segunda resposta na mesma espera**: o cliente que responde ao Quazar
  com outra pergunta fica para a equipe. Responder em conversa (como à noite)
  é outro pedido;
- **o Acordos**: a chave é por departamento, e ainda não há tela; por
  enquanto, pelo conector do Supabase. **O Interno foi ligado em 25/11, às 20h
  (Brasília), a pedido do Rodrigo** ("Pode incluir o Quazar também para
  responder o departamento Interno"), pelo conector: aqui, de dia (072) e à
  noite. O Acordos continua de fora (o pedido dele de 25/11).

Provas: seção 140 (o 069 num Postgres de verdade, dentro da 138, com o Zorvin
montado pelos próprios scripts; a 138 e a 140 juntas, 88 conferências) e seção
141 (a rodada, 25), com um Claude de mentira.

**44 sabotagens e 44 pegas**, rodadas em cópias e lidas uma a uma (e as duas
cópias de controle passaram inteiras):

- **quem ele responde:** sem a guarda do departamento ligado; sem o
  `retomar`; sem olhar se já tem resposta; sem o cliente esperando; com
  grupo; sem olhar a mensagem nova; sem olhar a fila; sem uma resposta por
  espera; sem o expediente; sem o teto por hora; o teto sem a vez reservada,
  e sem a própria volta; a espera mais nova primeiro; sem dizer quem pede
  atenção; sem olhar a resposta da noite;
- **confirmar:** sem olhar quem pede atenção; sem a lista fresca;
  finalizando sem ter resolvido; a que não saiu como saiu; sem a mensagem
  lida; sem esperar a fila;
- **a retomada e o banco:** a retomada sem o filtro, e sem olhar se está
  ligado; a semente sem o nome, e em toda rodada; a tabela e as funções para
  quem entrou; sem a guarda do 064/066;
- **a ponte:** a fila sem a marca do Quazar; sem a reserva; sem o refazer;
  sem largar quando a equipe entra, e quando a noite já respondeu; o refazer
  e o largar sem esperar; a IA que falha sem esperar; o pedido sem as
  desculpas; sempre a primeira; o `resolveu` perdido; sem a confirmação;
  desligado que não desliga; sem a guarda do 069; o estado sempre dizendo
  `responde`; calado sem guardar o porquê; o log com o texto.

### O telefone desconectado (script 070, 25/11)

Na primeira hora do 069 (25/11, das 09h02 às 09h09 de Brasília), o Quazar
escreveu para 43 clientes, e **20 respostas não saíram**. Os telefones
**Comercial** e **Subsídio Emenda** estão desconectados do WhatsApp (*"WhatsApp
disconnected: session is not reconnectable"*). Cada uma gastou uma ida à IA, e a
conversa ficou `nao_saiu` para sempre ("uma resposta por espera"). Quando a linha
voltasse, o cliente que esperava não receberia nada.

**Medido em 25/11, só contando:** o Subsídio Emenda não recebe nem manda nada
desde 19/11, às 16h39 de Brasília, e o Comercial desde 28/09. Pela mesma régua,
o telefone da Dra. Jezieli Franco também está caído desde 24/11 (nada desde
06/11), e o da Dra. Gleisyane Santana desde 06/11 (nada desde 18/09). **Ninguém
tinha visto**: a faixa vermelha do 007 só acende por 30 minutos depois de um
erro, e numa linha sem movimento não há erro.

`sql/automaticos/070-o-quazar-nao-escreve-para-telefone-desconectado.sql`:

| peça | o quê |
|---|---|
| `zorvin_linha_caida_desde(telefone)` | quando a linha caiu, ou nulo se ela está de pé: a régua do 007 (um erro de desconexão na fila, nos últimos 30 dias, sem sinal de vida depois: nada saiu por ela, nada chegou por ela), **sem a janela de 30 minutos** — o 007 é um aviso na tela; aqui é a decisão de gastar a IA |
| `zorvin_quazar_responde_pendentes` | a do 069, sem a linha caída. **Uma hora depois do último erro, uma conversa dela volta como sonda**: se a linha voltou sem movimento nenhum, é assim que o Quazar descobre; se não voltou, a sonda falha e o relógio recomeça. No máximo uma ida à IA por hora, por linha caída, e nenhuma sonda enquanto outra resposta da linha está reservada ou na fila |
| `zorvin_quazar_responde_confirmar` | a do 069, e: a resposta que falhou **porque a linha caiu devolve a vez** (as colunas `resposta*` voltam a nulo, e ela é tentada quando a linha voltar); a que falhou por outro motivo continua `nao_saiu`; a resposta que **saiu** tira da tela as bolhas vermelhas antigas **do próprio Quazar** naquela conversa (viram `descartada`, como o "Dispensar" do painel), para ninguém reenviar a mensagem velha. As da equipe ficam |
| a instalação | devolve a vez das `nao_saiu` por linha caída (as 20 de 25/11), e só delas |

- **A régua de "desconexão" é a do 007** (`desconect|disconnected|not connected|reconectar`,
  no `erro_motivo` e no `erro_detalhe`), lidos por `to_jsonb`, como o `enviado_em`.
- **A ponte só conta** (`linha_caida`, na resposta da confirmação) e diz no log
  quantas não saíram porque o telefone está desconectado.
- **A versão de referência** (regra 5) de `zorvin_quazar_responde_pendentes` e de
  `zorvin_quazar_responde_confirmar` passa a ser a do 070.
- **Reconectar continua sendo trabalho de uma pessoa** (ler o QR Code da Uazapi
  no celular da linha), ou desativar a linha que não se usa mais.

**Fica de fora, e é decisão:** o Quazar à noite (059) e a faxina não olham a
linha caída. À noite a linha desconectada não recebe nada, então não há para
quem responder; e a faxina só finaliza, sem mandar mensagem.

Prova: seção 142, num Postgres de verdade, dentro da 138 (com a 140): o banco
limpo e sem o 069; a linha caída, a que recebeu e a que mandou depois do erro, o
erro de mais de 30 dias e o que não é desconexão; a instalação; a lista que pula
a linha caída e a sonda (uma só, a mais antiga, e nenhuma com outra a caminho);
a confirmação (devolve a vez, `nao_saiu` por outro motivo, a bolha antiga do
Quazar descartada e a da equipe não); quem entrou; e a pasta na ordem. E a 141
confere o log.

**23 sabotagens e 23 pegas**, rodadas em cópias e lidas uma a uma (e as duas
cópias de controle passaram inteiras):

- **a lista:** sem pular a linha caída (a do 069); a sonda sem o limite de uma;
  sem sonda (a linha caída fica fora para sempre); a sonda sem olhar a vez
  reservada, e sem olhar a que está na fila; a janela de 1 hora com 3 horas;
- **a linha caída:** o erro sem o teto de 30 dias; sem o sinal de vida da
  mensagem que saiu, e da que chegou; qualquer erro contando como desconexão;
- **a confirmação:** a de antes (a linha caída vira `nao_saiu`); devolver a vez
  sem limpar o `respondida_em`; o erro por outro motivo também devolvendo a vez;
  sem descartar a bolha antiga do Quazar; descartando também a da equipe;
- **a instalação:** sem devolver as de hoje; devolvendo toda `nao_saiu`;
- **o banco:** a função para quem entrou; para todos (sem tirar de `public`); sem
  a guarda do 069; sem a guarda do banco limpo; a conferência dizendo nenhum
  telefone;
- **a ponte:** sem contar a linha caída no log (pega pela 141).

**Uma vazou na primeira rodada, e a culpa era da cena:** a do teto de 30 dias. O
cliente da linha do erro antigo tinha escrito depois do erro, e a mensagem dele
já contava como sinal de vida. Hoje ele escreveu antes do erro, e a mesma
sabotagem é pega por duas conferências.

### O cliente já foi atendido por outro telefone (15/12)

Dois relatos do Rodrigo no mesmo dia, com fotos:
- **A equipe já tinha respondido por outro telefone.** A Jenifer respondeu a
  cliente pelo SDC CCR às 11:43, e às 12:59 o Quazar (quem espera, 069)
  escreveu para a mesma cliente pelo telefone das Audiências, pedindo
  desculpas pela demora.
- **A mesma mensagem foi para dois telefones.** No sábado, a cliente mandou os
  mesmos PDFs ao SAC e ao SDC CCR no mesmo segundo, e o Quazar da noite
  respondeu nos dois, com 9 segundos de diferença.

Cada rodada olhava só a conversa do telefone em que ia escrever.

**Antes de escrever, e de novo antes de pôr na fila, o Quazar pergunta**
(`outroTelefoneJaCuidou`, no `index.js`) às outras conversas do cliente: o
mesmo contato em outros telefones, e os outros números ligados à mesma ficha
do Vantoro (sem grupo).

| o que achou, desde que o cliente começou a esperar aqui | o Quazar |
|---|---|
| uma mensagem de gente da equipe (nem o Quazar, nem o aviso automático), ou uma saindo na fila (sem a agendada nem o aviso de audiência) | fica calado: *"Uma pessoa da equipe já falou com o cliente por outro telefone: quem atende é ela."* |
| uma resposta do Quazar (ou saindo), depois da primeira mensagem do cliente nesta espera | fica calado: *"O Quazar já respondeu este cliente por outro telefone."* |
| nada | escreve, como antes |

- **Vale onde a resposta vai ao cliente**: quem espera (069), a noite valendo
  (059) e o dia valendo (072). No ensaio nada sai, e nada muda.
- **"Desde quando" o cliente espera**: em quem espera, `esperando_desde`; à
  noite e de dia, a última mensagem nossa nesta conversa antes da dele, ou 24
  horas antes, o que for mais recente (`desdeQueOClienteEspera`).
- **A conferência vem antes da IA**: calado assim não custa chamada nenhuma, e
  o registro (`zorvin_quazar_faxina` ou `zorvin_quazar_noturno`) guarda o
  porquê. A segunda conferência, antes da fila, pega a resposta que saiu pelo
  outro telefone enquanto a IA escrevia (`largar`).
- **A leitura que falha não deixa escrever**: o Quazar tenta de novo mais
  tarde.
- **Nenhum SQL.**

Prova: seção 179 (quem espera com a equipe depois, pelo outro número da mesma
ficha, antes, e só com o aviso automático; e a noite com o mesmo para dois
telefones: uma resposta só, o outro calado, a IA chamada uma vez). A ponte de
antes reprova 5 das 7.

### O Quazar pede o nome e o CPF de quem não tem ficha (script 071, 25/11)

Pedido do Rodrigo, com a foto de uma conversa do ensaio de dia em que o Quazar
pedia só o nome: *"Nesse caso, o Quazar precisa pedir o nome completo e CPF da
cliente, ele mesmo fazer a consulta da Ficha no Vantoro e salvar o novo número
de contato acrescentando a ficha dela. Quando o contato não tiver ficha no
Vantoro, precisa sempre pedir o nome completo e o CPF, fazer a consulta e ao
buscar e verificar que tem a ficha, fazer as consultas necessárias e responder
o contato."*

**É o caminho da Ficha do Vantoro do painel, feito pelo Quazar**
(`identificarPeloCpf`, no `index.js`): o cliente que voltou por um número novo
(29/09, "achado pelo CPF") e a pesquisa da ficha sem cadastro (24/11). Vale nos
três caminhos que escrevem para o cliente: o de quem espera (069), o ensaio de
dia (061) e a noite (059). O "Sugerir resposta" não muda: lá quem responde é a
atendente.

| o que o Quazar sabe | o que ele faz |
|---|---|
| o telefone tem um cadastro (ligado, ou um só pela busca) | nada disso: lê o caso, como antes |
| sem cadastro (nenhum, ou mais de um), e o cliente não mandou CPF | **pede o nome completo e o CPF**, numa frase só |
| o CPF veio, e não forma CPF | pede para conferir |
| o CPF não tem cadastro no Vantoro | agradece e diz que a equipe verifica |
| o CPF tem cadastro, e o nome não veio inteiro | pede o nome completo, como está nos documentos |
| depois de pedir o nome, ele não confere | não diz nada do cadastro: a equipe confere |
| o CPF e o nome conferem | **lê a ficha inteira, acrescenta o número, liga a conversa e lê o caso** |

- **O CPF é o último válido que o cliente mandou depois da última fala de gente
  da equipe** (`mensagensDoClienteDepoisDaEquipe`, `cpfNasMensagens`), no texto
  ou no áudio transcrito. O Quazar e o aviso automático não contam como a
  equipe. O que veio antes da última fala da equipe a equipe já viu, e não
  conta. **O telefone do próprio cliente escrito na mensagem não é lido como
  CPF.** O CPF é conferido pelos dígitos verificadores (`cpfValido`);
- **o nome confere** quando o primeiro nome do cadastro e mais um sobrenome (de
  três letras ou mais) estão no que o cliente escreveu, sem olhar acento nem
  maiúscula (`nomeConfere`). Só o primeiro nome não basta: o CPF pode ser da
  mãe;
- **a ordem é a do painel**: a ficha inteira primeiro (`GET /clientes/:id`;
  sem ela, nada muda), o número depois (`POST /clientes/:id/telefones`, com
  `{numero: "(71) 98888-1111"}`, como mais um telefone: o Vantoro faz o primeiro
  virar o principal, e o WhatsApp principal não muda), o vínculo da conversa
  por último (`contatos.vantoro_cliente_id` e `vantoro_nome`);
- **o número que já está na ficha** (com ou sem o nono dígito, com ou sem o 55)
  não é mandado de novo: a conversa é ligada, e a nota diz que ele já estava;
- **uma nota interna do Quazar** diz o que ele fez ("O Quazar localizou, pelo
  nome e pelo CPF que o cliente mandou, o cadastro de NOME no Vantoro e
  acrescentou este número (…) ao cadastro, como mais um telefone."). Ela não
  sobe para a ficha (a nota do Quazar não sobe, 25/11);
- **o caso é lido pelo cadastro achado** (de dia e em quem espera), e a resposta
  sai com ele;
- **o CPF nunca vai para o log, para a nota nem para a mensagem**: as regras
  (`regraDaIdentificacao`) mandam não escrever o CPF, não dizer de quem é um
  CPF nem o que há num cadastro não confirmado, e não criar cadastro;
- **o que a IA lê** vem num bloco `<identificacao>`, com a frase de cada caso
  (`FRASES_DA_IDENTIFICACAO`);
- **a resposta que deixou algo para a equipe não resolve**
  (`IDENTIFICACAO_NAO_RESOLVE`), em quem espera: a segunda guarda, que não
  depende de a IA obedecer. Ela não finaliza a conversa.

**Onde grava, e onde só procura:**

| caminho | grava (o número, o vínculo e a nota)? | chama o Vantoro? |
|---|---|---|
| quem espera (069, valendo) | sim | sim |
| o ensaio de dia (061) | **não**: procura, lê o caso pelo cadastro achado, escreve como se tivesse acrescentado, e o registro diz "acrescentaria o número (no ensaio, nada foi gravado)" | sim |
| a noite valendo (059) | sim | sim, a qualquer hora desde 26/11 (até ali, só na janela em que o Vantoro ficava acordado na Render) |
| a noite em ensaio | não | sim, a qualquer hora desde 26/11 |

~~**À noite o Quazar não lê o caso** (como sempre): com o cadastro localizado,
ele diz que a equipe continua quando voltar.~~ **Desde 26/11 ele lê o caso à
noite também**, pelo cadastro ligado ou pelo achado pelo CPF: ver "O caso mais
completo, e a noite lê o caso (script 073, 26/11)".

**O Quazar fala de novo na mesma espera** (`sql/automaticos/071`). A regra do
069 era uma resposta por espera; com ela, o cliente que manda o CPF depois do
pedido ficaria sem resposta. O 071:

- cria `zorvin_quazar_faxina.pediu_identificacao` (falsa por padrão), que a
  ponte grava quando a resposta pediu o nome e o CPF (os casos de pedir, do nome
  que falta e do CPF inválido: `PEDIU_IDENTIFICACAO`);
- troca `zorvin_quazar_responde_pendentes` pela do 070 com a régua nova: o
  Quazar fala de novo **quando todas as respostas desta espera pediram os dados e
  o cliente mandou um CPF depois da última** (onze dígitos no texto ou na
  transcrição), **até três respostas por espera**. A vez reservada noutra linha
  da mesma conversa continua segurando, e a linha caída (070) continua de fora.
  **É a versão de referência da função** (regra 5);
- **num banco sem a coluna**, a ponte grava a resposta sem ela, uma linha no log
  diz qual script falta, e o Quazar não fala de novo quando o CPF chega (fica
  para a equipe);
- **sem o 069 ou o 070**, não faz nada e diz qual falta.

**O ensaio de dia e a noite não precisam disso**: lá cada mensagem do cliente já
é uma vez nova.

**Fica de fora, e é decisão:**

- **o Quazar não cria cadastro**: sem cadastro pelo CPF, a equipe verifica;
- **o CPF de antes da última fala da equipe não conta**: a equipe já viu aquela
  mensagem, e não ligou a conversa (pode ser o CPF de outra pessoa);
- **a nota do Quazar não diz o CPF**: quem precisar, lê a conversa.

Provas: seção 144 (o 071 num Postgres de verdade, dentro da 138, com o Zorvin
montado pelos próprios scripts) e seção 145 (a ponte, com um Claude e um Vantoro
de mentira).

**38 sabotagens e 38 pegas**, rodadas em cópias e lidas uma a uma (e as duas
cópias de controle passaram inteiras):

- **o 071:** sem a exceção (a regra do 070, uma resposta por espera); sem o
  teto de três; o CPF de antes da resposta contando; sem o áudio transcrito;
  qualquer mensagem do cliente valendo, sem o CPF; sem a vez reservada; sem a
  coluna; a marca nascendo verdadeira; sem a guarda do 070; sem a linha caída
  (a do 069 de volta);
- **a ponte:** sem a identificação (36 reprovações); sem conferir o nome; o
  nome só pelo primeiro nome; sem validar o CPF; o telefone do cliente lido
  como CPF; sem a ficha inteira antes; o número que já estava mandado de novo;
  o número recusado seguindo em frente; sem ligar a conversa; sem a nota; a
  nota com o CPF; o log com o CPF; o nome que não confere sem olhar se já
  pediu; com cadastro pelo telefone, ainda identificando; à noite, sem procurar
  pelo telefone; o CPF de antes da equipe contando; o aviso automático
  contando como a equipe; o ensaio de dia gravando; à noite, chamando o
  Vantoro fora da janela, e gravando no ensaio; quem espera sem ler o caso pelo
  cadastro achado; o `resolveu` sem a segunda guarda; sem gravar que pediu os
  dados; sem a volta da coluna que falta; sem o bloco no pedido; sem a regra.

**A sabotagem da coluna pegou estourando na primeira rodada**: sem a coluna, a
cena seguinte tentava gravar nela, e a seção parou ali, sem dizer as
conferências de depois. Hoje a cena confere a marca e, sem ela, reprova pelo
nome e não segue.

### O cliente que diz "este é o meu número novo" (23/12)

Pergunta do Rodrigo: *"Como é feita essa ligação da conversa com o cadastro no
Vantoro? Se não tiver o telefone salvo no cadastro, é bom de alguma forma o
usuário ser avisado, ou o próprio Quazar ao identificar que o contato falou que
é seu novo número, já atualizar no cadastro automaticamente."* E: *"Pode fazer
as duas partes"*. O aviso é do painel (a Ficha no Vantoro); aqui mora a outra.

`acrescentarONumeroNovo`, no `index.js`, de minuto em minuto (a primeira, 90 s
depois de subir; na primeira volta, as mensagens das últimas 48 horas, depois
as dos últimos 30 minutos):

- **só a conversa ligada a uma ficha** (`vantoro_cliente_id`), sem grupo;
- **só a mensagem do cliente** que diz, com todas as letras, que este é o número
  novo dele (`disseQueEONumeroNovo`: "troquei de número", "mudei de celular",
  "esse é meu novo número", "meu whats novo"…, sem acento e sem maiúscula);
- **fora**: a frase negada ("não troquei", "esse não é meu número novo") e a
  mensagem com OUTRO telefone escrito ("meu número novo é (71) 9…": o novo é o
  escrito, e não este). Um parente pode usar o telefone, e o vínculo sozinho
  não prova que o número é do cliente;
- **a ficha inteira primeiro** (`GET /clientes/:id`); o número que já está nela
  (com ou sem o nono dígito, com ou sem o 55) não é mandado de novo;
- **o número entra como MAIS UM telefone** (`POST /clientes/:id/telefones`, com
  `telefoneLegivel`): o WhatsApp principal do cadastro não muda;
- **uma nota interna do Quazar** diz o que ele fez; ela não sobe para a ficha
  (a nota do Quazar não sobe, 25/11);
- **uma vez por mensagem**; o Vantoro que tropeça espera 1, 5 e 30 minutos;
- **no log, só quantos**: nem o telefone, nem o nome. Nenhum SQL.

Prova: seção 181 (o relato: o número na ficha e a nota, uma vez só; a negada, o
outro número escrito, sem a frase, sem ficha, o grupo e a mensagem da equipe:
nada; o número já na ficha; o Vantoro que recusa; e desligado). A sabotagem que
tira a guarda da negação é pega por duas.

### O Quazar pede a senha (26/11)

Pedido do Rodrigo, lendo o comunicado das novidades: *"sobre o Quazar nunca
pedir senha à noite, ele pode pedir sim."*

- **À noite, de dia (os contatos novos) e em quem espera**, as regras dizem:
  pode pedir a senha do gov.br ou do Serasa quando o caso pedir, do jeito que
  a equipe pede. Era "não pede senha nem código";
- **o código de confirmação que chega no celular continua de fora**, e é
  decisão: ele vence em minutos, e quando o Quazar escreve sozinho ninguém o
  usa na hora. A equipe pede na hora de usar;
- **as lições da equipe valem inteiras**, menos a que manda pedir o código;
- **o que o cliente manda continua sem ser repetido** na resposta, e a
  senha não vai para o resumo da noite;
- **o "Sugerir resposta" não mudou**: lá a atendente já podia pedir as duas.

Prova: as conferências das seções 111, 123, 141 e 148 que pediam "não pede
senha" foram INVERTIDAS: pedem a senha liberada e o código de fora.

### O cliente que manda o nome e o CPF é vinculado sozinho (26/11)

Relato do Rodrigo, com a foto de uma conversa: o telefone não estava na ficha
do cliente, a atendente pediu, pelo "Sugerir resposta", o nome completo e o
CPF, o cliente mandou, e nada foi vinculado. *"É possível o Quazar ter essa
inteligência e autonomia?"* Até aqui a identificação do 071 só valia onde o
Quazar responde sozinho; a conversa que a equipe atende ficava de fora. E,
mesmo lá, contava só o que o cliente escreveu depois da última fala da
equipe: no relato, a atendente respondeu depois do CPF.

| caminho | o que faz |
|---|---|
| **a rodada em segundo plano** (`identificarQuemMandouOCpf`) | de 30 em 30 segundos, as mensagens de cliente dos últimos 30 minutos (na primeira volta depois de subir, das últimas 48 horas) com onze dígitos que formam um CPF válido; para cada conversa sem cadastro ligado (e sem grupo), até 5 por volta, a mesma `identificarPeloCpf` do 071, que confere o nome, lê a ficha, acrescenta o número, liga a conversa e deixa a nota do Quazar |
| **o "Sugerir resposta"** | quando o caso diz que o telefone não tem cadastro, identifica na hora do clique (`escrever`), e, achando, lê o caso pelo cadastro achado: a sugestão já sai com o processo. O pedido leva o bloco `<identificacao>` |

- **A janela é das mensagens do cliente nas últimas 24 horas**
  (`IDENTIFICAR_JANELA_MS`, `mensagensDoClienteParaIdentificar`), e não "depois
  da última fala da equipe": a equipe que respondeu depois do CPF não apagou o
  que o cliente mandou. O que guarda contra o CPF de outra pessoa continua
  sendo o nome que confere (o primeiro nome e um sobrenome).
- **Não fala com o cliente**: só liga a conversa à ficha. Por isso vale em
  todos os departamentos, inclusive no Acordos, onde o Quazar não responde.
- **Uma vez por mensagem**: a mensagem do CPF resolvida (ligou, o nome não
  confere, sem cadastro, já ligado) não é tentada de novo; o tropeço do Vantoro
  espera 1, 5 e 30 minutos. A memória é da ponte, e a volta de depois de subir
  pergunta de novo pelas 48 horas (o que já foi ligado sai pelo vínculo).
- **Duas identificações da mesma conversa ao mesmo tempo são uma**
  (`identificacoesEmVoo`): a rodada e o clique não acrescentam o número duas
  vezes.
- **O CPF nunca vai para o log, para a nota nem para a mensagem**; o log diz só
  quantas conversas foram ligadas.
- **`QUAZAR_IDENTIFICAR=desligado`** desliga a rodada. `IDENTIFICAR_INTERVALO_MS`,
  `IDENTIFICAR_PRIMEIRA_MS` e `IDENTIFICAR_RECENTE_MIN` são para a bancada.
  Nenhum SQL.

Prova: seção 154 (o relato, com a equipe respondendo depois do CPF; o nome
que não confere, o contato já ligado, o grupo, o CPF de três dias atrás e
desligado; a ficha que não vem; e o "Sugerir resposta" ligando e lendo o caso).
**7 sabotagens, 6 pegas e uma que vaza com razão**: tirar a guarda do contato
já ligado da rodada passa, porque `identificarPeloCpf` também recusa o contato
com `vantoro_cliente_id` (a segunda guarda, a régua de 25/09).

### O Quazar lê o histórico do cliente em todos os telefones (09/12)

Pedido do Rodrigo (aprovado em 01/12, confirmado em 09/12): o Quazar lê o
histórico do contato em TODOS os telefones, e os outros números ligados à
mesma ficha do Vantoro, numa linha do tempo só, com o nome do telefone em cada
linha. O Acordos entra só para leitura, e ele responde sempre pelo telefone da
conversa aberta.

- **`outrasConversasDoCliente`**, chamada por `lerParaOCopiloto` (o "Sugerir
  resposta", o "Pedir uma mudança", o "Melhorar o texto", a noite, o dia e
  quem espera): as conversas do mesmo contato nos outros telefones e as dos
  contatos com o mesmo `vantoro_cliente_id`, sem grupo; as 300 mensagens mais
  recentes delas (`COPILOTO_TETO_DAS_OUTRAS`);
- **lidas como quem pediu**: no "Sugerir resposta", a regra de acesso de
  `conversas` deixa só os telefones que a atendente vê; no Quazar que escreve
  sozinho (a chave da ponte), todos, o Acordos inclusive. **Ele continua sem
  responder no Acordos**: quem decide onde ele responde são as chaves de cada
  rotina, que não mudaram;
- **no pedido**, cada linha de lá começa com `(telefone NOME)` (e `, outro
  número do cliente (1234)`, só os 4 últimos dígitos), na ordem do tempo com
  as desta conversa; um cabeçalho no alto (fora do corte) diz que ele responde
  sempre por esta conversa e não diz ao cliente que leu outra, a não ser que
  ele fale dela;
- **só o texto vai ao pedido**: os arquivos abertos, o CPF da identificação, a
  "primeira mensagem" e as conferências de antes de mandar continuam olhando
  só esta conversa;
- **a leitura que falha** não segura a resposta (uma linha no log). Nenhum SQL.

Prova: seção 170 (o outro telefone, o outro número da ficha, sem o grupo, a
ordem do tempo, o cabeçalho, sem a ficha, sem outra conversa, e a falha).

### O Quazar lê as notas internas (10/12)

Pedido do Rodrigo, com a foto de uma conversa em que a nota dizia que o
telefone do cliente foi clonado: *"O Quazar entende as notas internas? É
importante ele passar a ler, para ser direcionado também."* Até aqui ele não
lia: as notas ficavam de fora de propósito (o copiloto de 13/10), por serem o
que a equipe escreve para NÃO chegar ao cliente. Só o resumo e o funil as
liam.

- **Vale em tudo o que passa por `lerParaOCopiloto`**: o "Sugerir resposta",
  o "Pedir uma mudança", o "Melhorar o texto", o Quazar à noite, o de dia e o
  que responde quem espera;
- **as notas desta conversa** (`notasParaOCopiloto`, as 80 mais recentes, lidas
  como quem pediu) e **as das outras conversas do cliente** (os outros
  telefones, com "(telefone …)" na frente) entram na linha do tempo, na ordem,
  cada uma como "Nota interna da equipe (Nome), o cliente não viu: …" (a linha
  do resumo, `linhaDaNotaParaOResumo`). **A apagada não vai**;
- **a regra** (em A CONVERSA INTEIRA, nas quatro regras): seguir o que a nota
  diz para se orientar, nunca citar nem copiar a nota, não dizer ao cliente que
  existe uma anotação, não repetir senha, CPF ou dado que esteja nela, e, se a
  nota diz para não falar de algo, não falar;
- **a leitura que falha não segura a resposta**: uma linha no log, e ela sai
  sem as notas.

Prova: seção 170, cena 170e (a nota desta conversa e a do outro telefone no
pedido, a apagada de fora, a ordem e a regra). A ponte de antes reprova 4.

### O "Sugerir resposta": só a mensagem, e com o caso do cliente (25/11)

Relato do Rodrigo, com a foto de uma conversa do SAC: o "Sugerir resposta" pôs
na caixa da atendente quatro frases de raciocínio antes da mensagem ("…já mandou
o nome completo e o CPF ontem, então não peço de novo. … Ela é uma mulher, então
uso "a senhora" … Como já cumprimentei hoje, não repito a saudação.") e, no fim,
disse que ia verificar os processos e retornar, mesmo com a cliente ligada à
ficha do Vantoro. *"Ele tem que apenas responder a cliente, como estava
funcionando antes, e nesse caso como ela já tem Ficha no Vantoro, ele deve
responder sobre os processos dela."*

**Medido em 25/11, só números** (`zorvin_uso_da_ia`): as sugestões do Sonnet 5.5
daquela tarde saíram com 50 a 160 tokens de saída, em 1 a 2 segundos. O
raciocínio veio no texto da resposta: a IA narrou as regras de 24/11 ("decida
antes de escrever o tratamento", "não peça de novo o que ele já mandou").

**1. Só a mensagem.**

| onde | o quê |
|---|---|
| as regras (`COPILOTO_REGRAS`) | o que a IA levou em conta (o que o cliente já mandou, se é homem ou mulher, se já cumprimentou, o que o caso diz) não vai na resposta |
| o tratamento (`regraDoTratamento`, nas três regras) | "Escolha … sem comentar a escolha na mensagem", e não mais "Decida antes de escrever" |
| o pedido da sugestão e do "Melhorar o texto" | a mensagem vem entre `<mensagem>` e `</mensagem>`, e nada antes nem depois |
| a volta (`soAMensagem`, em `textoDaSugestao`) | havendo as etiquetas, vale só o que está dentro da ÚLTIMA; só a de abrir, o que vem depois dela; sem nenhuma, o texto inteiro, como antes |

- **A guarda vale para tudo que passa por `textoDaSugestao`**: a sugestão, o
  "Melhorar o texto", o "Pedir uma mudança" e as respostas da noite e do dia.
- **O cliente não escreve a etiqueta**: `mensagem` entrou em
  `ETIQUETAS_DO_COPILOTO`, e sai do que ele e a equipe escreveram.
- **Nenhuma instrução de "não pensar"**, de propósito: a documentação do Sonnet
  5.5 diz que elas fazem o modelo escrever etiquetas internas no texto. A regra
  fala do que vai na resposta.

**2. O caso do cliente na sugestão.** A sugestão e o "Pedir uma mudança" leem o
caso no Vantoro (`casoParaASugestao`, pelo mesmo `casoNoVantoro` do Quazar de
dia: o cadastro ligado ao contato ou, sem ele, o único com aquele telefone), ao
mesmo tempo que leem a conversa, e o pedido leva o bloco `<caso>`.

- **As regras ganharam "O CASO DO CLIENTE NO ESCRITÓRIO"**: com o caso lido,
  conta o último andamento em linguagem simples e pede a tarefa pendente que
  depende do cliente; **quando o caso responde, não escreve que vai verificar e
  retornar**; sem número de processo inteiro nem nome de juiz; sem prazo nem
  data; resultado, valor e pagamento continuam com a equipe (19/11). "Use só o
  que está nesta conversa e no manual" passou a dizer "no caso" também.
- **Com prazo**: a atendente está esperando. Passando de
  `COPILOTO_PRAZO_DO_CASO_MS` (8 s, opcional), a sugestão sai sem o caso, e o
  pedido diz que ele não foi lido.
- **Sem Vantoro, e no grupo, nenhum bloco**: o pedido não fala de caso.
- **O "Melhorar o texto" não lê o caso**: ele não acrescenta nada ao texto dela.
- **Não identifica pelo CPF** (071), e é decisão: na sugestão quem responde é a
  atendente, e o caso sem cadastro diz que não foi lido.
- **O log diz as contagens do caso** ("o caso lido (1 processo(s), …)"), nunca
  o que está nele.

Prova: seção 146, com um Claude e um Vantoro de mentira: o raciocínio antes da
mensagem (o relato), duas mensagens, só a etiqueta de abrir, sem etiqueta, as
aspas; a etiqueta no texto do cliente; as regras; o "Melhorar o texto"; a
cliente com ficha (o caso no pedido, as regras, o log); o "Pedir uma mudança"
com o caso; o "Melhorar o texto" sem o caso; e, sem o vínculo, um cadastro pelo
telefone, nenhum, o Vantoro que demora e o grupo. A seção 131 confere a frase
nova do tratamento, e a 62 e a 109, a linha nova do log.

**18 sabotagens e 18 pegas**, rodadas em cópias e lidas uma a uma (e as duas
cópias de controle passaram inteiras):

- a ponte de antes inteira (21 reprovações — é o relato reproduzido);
- **só a mensagem:** sem `soAMensagem` (10); a primeira etiqueta no lugar da
  última; só a etiqueta de abrir não contando; o pedido da sugestão sem pedir
  as etiquetas, e o do "Melhorar o texto"; `mensagem` fora das etiquetas que
  saem do texto do cliente; a regra sem "o que você levou em conta"; o
  tratamento de volta a "Decida antes";
- **o caso:** a sugestão sem o caso (4); o "Pedir uma mudança" sem o caso; as
  regras sem a seção do caso; sem o prazo (a sugestão espera os 3 s do Vantoro
  lento); sem a guarda do grupo (o grupo procura cadastro pelo "telefone" dele);
  sem o contato ligado (procura pelo telefone, e não acha) (5); o caso no
  "Melhorar o texto"; o log com o que está no caso; o log sem dizer o caso
  (pega pela 62).

### O Quazar de dia, valendo: os contatos novos (script 072, 25/11)

Pedido do Rodrigo: *"E já pode ativar as respostas do Quazar para novos
clientes. novos contatos"*. Até aqui o Quazar de dia (061) só escrevia em
ensaio: a resposta ficava guardada, e nada ia ao cliente. Agora, nos telefones
**valendo**, a resposta vai ao cliente.

`sql/automaticos/072-o-quazar-de-dia-valendo.sql`:

| peça | o quê |
|---|---|
| `zorvin_quazar_de_dia.modo` | ganha `valendo` (ao lado de `desligado` e `ensaio`). A regra do 061 nasceu sem nome: sai toda regra que fala do modo, e entra `zorvin_quazar_de_dia_modo_valido` |
| `zorvin_quazar_de_dia_pendentes` | a do 061, que diz o `modo` de cada conversa, e **não oferece a linha caída (070) quando vale**: a mensagem não sairia, e a IA seria paga à toa. No ensaio a linha caída continua (nada sai). **É a versão de referência** (regra 5) |
| a semente `quazar:dia-valendo-sdc-comercial-072` | liga, uma vez, os telefones ativos do Sucesso do Cliente (`slug` `sdc`) e do Comercial (pelo nome sem acento, a chave do 025). Desligado depois, rodar a pasta de novo não religa |

**Quem o Quazar responde não muda** (o 061): a conversa em "Novos" (ninguém da
equipe respondeu), a última mensagem do cliente, quieto há 1 minuto, nas
últimas 12 horas, o escritório aberto, sem grupo nem arquivada, e nada da
equipe saindo na fila. **Ele conversa**: cada mensagem nova do cliente, enquanto
a conversa está em "Novos", ganha uma resposta. **Quando alguém da equipe
responde, a conversa vai para "Em Atendimento", e o Quazar sai dela.**

**A ponte** (`quazarDeDia`, no `index.js`):

- **a reserva diz o modo** (`modo` 'valendo' ou 'ensaio' na linha
  `zorvin_quazar_noturno`, `periodo = 'dia'`);
- **valendo, a resposta pronta vai pela fila** com a régua da noite
  (`mandarANoite`): antes de pôr na fila, confere se o cliente escreveu de novo
  enquanto a IA pensava (refazer) ou se a equipe entrou na conversa (largar). Os
  dois soltam a vez e **esperam 1, 5 e 30 minutos** (a lição de 24/11);
- **na fila**, `pelo_quazar` e `enviado_por` "Quazar" (059): sai sem marcar a
  conversa como lida, e entra na conversa como automática, sem tirar o cliente
  de "Novos" nem contar como resposta da equipe (037);
- **o registro diz `enviada`**, com o `fila_id`;
- **as regras são as do dia, sem o "é ensaio"** (`QUAZAR_DIA_REGRAS_VALENDO`):
  a primeira linha diz que a mensagem vai direto ao cliente, sem ninguém da
  equipe ler antes. O resto é o mesmo: ~~apresenta-se pelo nome na primeira
  mensagem~~ (desde 25/11 não se apresenta: ver "O nome que o cliente disse, e de dia sem se apresentar (25/11)"), conta o andamento em linguagem simples, não promete prazo nem
  resultado, ~~não pede senha~~ (desde 26/11 pede a senha, e não o código: ver "O Quazar pede a senha (26/11)"), os assuntos que só a equipe responde (19/11);
- **a primeira mensagem** é a que não tem nem ensaio nem resposta de verdade do
  Quazar nas últimas 12 horas: na segunda ele não se apresenta de novo;
- **quem não tem ficha** (071): valendo, o número achado pelo CPF é
  **acrescentado de verdade** no Vantoro, a conversa é ligada e a nota do
  Quazar fica (no ensaio, nada é gravado);
- **o log** diz "resposta enviada ao cliente", só com números.

**E o rótulo das mensagens do Quazar no pedido da sugestão** (`linhaParaOCopiloto`)
deixou de dizer "fora do horário": ele responde de dia também. Fica de fora da
prova, e é decisão: é uma palavra no pedido, e nenhuma conferência a lia.

**O que fica de fora, e é decisão:**

- **o Acordos**: o Quazar não responde lá (o pedido do Rodrigo de 25/11). A
  chave é por telefone, e ainda não há tela; por enquanto, pelo conector do
  Supabase. **O Interno foi ligado em 25/11, às 20h (Brasília)**, a pedido
  dele, nos dois telefones, junto com quem espera (069) e a noite;
- **o Quazar de dia e o que responde quem espera (069) não se cruzam**: o de dia
  só olha as últimas 12 horas, e o 069 não responde quem já recebeu uma mensagem
  do Quazar depois da que leu.

Provas: seção 147 (o 072 num Postgres de verdade, com a função da linha caída
recortada do próprio 070, 27 conferências), seção 148 (a ponte, 13) e a cena
145h-bis (o CPF, valendo, grava de verdade).

**22 sabotagens e 22 pegas**, todas limpas, rodadas em cópias e lidas uma a uma
(e as três cópias de controle passaram inteiras):

- a ponte de antes inteira (10 reprovações na 148 e 3 na 145);
- **o 072:** o modo sem `valendo` (10); sem tirar a regra antiga (10); quem
  espera só no ensaio; sem dizer o modo; sem a guarda da linha caída; a linha
  caída também no ensaio; a semente em toda rodada; a semente sem o nome; a
  semente sem o `slug`; a linha desativada ligada; a função para quem entrou;
  sem a guarda do 070;
- **a ponte:** valendo sem mandar (8); a reserva sempre ensaio; sem o item da
  fila no registro; as regras de ensaio no valendo; a primeira sem olhar as do
  Quazar; o refazer sem esperar (5 pedidos à IA em vez de 1); a identificação
  sem gravar no valendo; o log de ensaio no valendo.

**A primeira escrita da 147 errou duas vezes, e as duas eram dela:** o
`item(conf, /valendo/)` achava a primeira linha da conferência ("o modo aceita
valendo"), e a hora da mensagem lida pelo `pg` perdia os microssegundos (a
lição do 050) e não cobria a mensagem. Hoje a 147 procura a linha pelo nome
dela, e a hora vai pelo banco.

### O Quazar de dia estourava o tempo do banco (script 099, 22/12)

Relato do Rodrigo, com a foto da aba "Novas" do SAC: dois clientes de 18/12
sem resposta. **Medido em 22/12:** desde 25/11 (o 072) o Quazar de dia não
escreveu nada. `zorvin_quazar_de_dia_pendentes` levava uns 30 segundos, e o
banco desiste de toda pergunta da ponte em 8 (o `statement_timeout` do papel
`authenticator`, que fala pelo PostgREST): em 18/12, das 12h às 19h de
Brasília, ela voltou com erro (500) 1.672 vezes. Ninguém viu, porque a rodada
só escreve no log o que deu certo.

**A causa:** a guarda da linha caída (070), `zorvin_linha_caida_desde`, era
chamada uma vez por conversa em "Novas" dos telefones que valem (73), e cada
chamada custa uns 0,2 s (ela varre a fila de envio).

`sql/automaticos/099-o-quazar-de-dia-sem-estourar-o-tempo.sql`: as mesmas
regras, em duas etapas (as conversas que passam nas regras baratas, e depois
a linha caída uma vez por telefone que vale e tem candidata). Medido em
produção: de 30 s para uns 2 s. **É a versão de referência da função** (regra
5).

**A régua que fica:** toda função que a ponte chama pelo PostgREST tem 8
segundos. Uma função cara (como a linha caída) não vai dentro do `where` de
uma consulta por linha: chame-a uma vez por chave, depois dos filtros baratos.

Prova: seção 147, cena 147h (um contador conta as chamadas da linha caída: uma
por telefone que vale, nenhuma no ensaio, nenhuma sem candidata).

### O nome que o cliente disse, e de dia sem se apresentar (25/11)

Relato do Rodrigo, com a foto de um ensaio do Quazar de dia: o contato não
tinha ficha no Vantoro, o perfil do WhatsApp dele era um apelido, e o Quazar
escreveu "Boa tarde" com o apelido, embora o cliente tivesse dito o próprio
nome na conversa. *"Nesse caso deveria chamar ele pelo nome que ele se
apresentou. Quando não tiver o nome, não deve chamar pelo nome do WhatsApp,
deve apenas dizer "Oi". E quando for horário de expediente, o Quazar não deve
se apresentar."*

**Medido em 25/11, só contando:** nenhuma resposta do Quazar de dia saiu ao
cliente entre o 072 (16:46) e esta correção. A da foto foi um ensaio, às
16:41.

| | antes | agora |
|---|---|---|
| o nome que vai à IA (`primeiroNomeDoContato`) | a ficha, o nome que a equipe deu ou o do WhatsApp | **só a ficha ou o nome que a equipe deu**. O do WhatsApp não chega à IA |
| como chamar (`regraDoNome`, na noite, no dia e em quem espera) | — | o primeiro nome que o cliente disse na conversa, mesmo que o cadastro diga outro (quem escreve pode ser outra pessoa); senão o do cadastro; **sem nenhum dos dois, só "Oi!"** |
| a linha do pedido (`linhaDoNomeDoCliente`) | "Não sabemos o nome do cliente." | "O cliente não tem nome no cadastro do escritório: chame-o pelo nome que ele disse na conversa, ou só "Oi!"." |
| de dia (os contatos novos, ensaio e valendo) e em quem espera | "Sou o Quazar, assistente virtual do escritório X" na primeira mensagem | **não se apresenta**. Só diz que é o assistente virtual se o cliente perguntar com quem está falando |
| à noite | apresenta-se | igual: o escritório está fechado |
| quem espera (069) | o nome que a faxina guardou, que podia ser o do WhatsApp | o do cadastro, e a IA lê o que o cliente disse na conversa |
| a faxina (o `nome` que ela guarda) | "como o pedido diz, se for nome de gente" | o que o cliente disse na conversa, senão o do cadastro, senão vazio |
| a retomada (`mensagemDeRetomada`) | "…! Aqui é o Quazar, assistente virtual do escritório X. Peço desculpas…" | "Boa tarde, Maria! Peço desculpas…", e sem nome "Oi! Peço desculpas…". Ela só sai no expediente (e, com o 065 e o 069, na prática não sai mais) |

- **O "Sugerir resposta" não mudou**, e é decisão: lá o nome é o do alto da
  conversa, preenchido pelo painel (`{nome}`), e a atendente lê antes de
  mandar.
- **Nenhum SQL.** As regras mudaram, e a primeira chamada de cada uma escreve
  o cache de novo (uma vez).

Prova: as seções 111 (a regra na noite), 123 e 148 (de dia, sem se apresentar,
**invertidas**), 141 (quem espera, **invertida**), a retomada da faxina
(**invertida**) e a cena 148e: sem cadastro, o nome do WhatsApp não vai no
pedido nem nas regras, o pedido diz que não há nome no cadastro, e o nome que o
cliente disse está na conversa.

### O caso mais completo, e a noite lê o caso (script 073, 26/11)

Pedido do Rodrigo, depois de perguntar se o Quazar está mesmo respondendo o
andamento: *"Faça as 3 melhorias. E você me disse que ele só vê o título do
andamento, não o documento. O melhor você sugere que ele leia o documento?
[...] Também é necessário ele entender quando tiver tarefa de subsídio, para
ele ler o que precisa ser concluído da tarefa e solicitar ao cliente o que
precisa."*

**O andamento não tem documento.** O que vem do ADVBOX é só o título ("Juntada
de petição", "Conclusos para despacho"). **O documento é a intimação**: é nela
que está o que o juiz determinou. O Vantoro passou a mandar o texto inteiro dela
(a PR do Vantoro de 26/11, `core/contexto_do_cliente.py`). A ponte o põe no
pedido.

| o que o Vantoro manda (26/11) | como entra em `<caso>` (`textoDoCaso`) |
|---|---|
| o texto inteiro das 3 intimações mais recentes (`texto_inteiro`, até 8 mil) | "Intimação DATA (processo X) (texto inteiro): …", até `CASO_TETO_DO_TEXTO` (8 mil); as outras, "(o começo do texto)", até 1.600 |
| o último andamento que existe, quando não há nenhum em 180 dias (`antigo`) | "o último andamento que existe, de DATA (nenhum nos últimos 180 dias): …" |
| em cada tarefa de subsídio pendente (`subsidio`), a descrição e a determinação que a originou | um bloco **antes de tudo**: "TAREFAS DE SUBSÍDIO (o juiz determinou algo que depende do cliente; peça a ele o que falta):", cada tarefa com "o que a tarefa pede" e "a determinação (intimação de DATA, processo X)" |
| a tarefa de subsídio sem a intimação no período (`determinacao: null`) | "a intimação que originou a tarefa não foi encontrada: peça o que a tarefa pede." |

- **A determinação não é escrita duas vezes**: a intimação que é a determinação
  de um subsídio diz "é a determinação do subsídio, escrita acima" (comparando o
  começo do texto);
- **o subsídio vem primeiro** para nunca ficar de fora do teto do caso (30 mil);
- **o RETORNO DO SUBSÍDIO** é a tarefa do advogado (o Vantoro manda `subsidio`
  falso), e entra como tarefa comum;
- **o Vantoro de antes** (sem essas chaves) dá o caso como sempre;
- **a contagem diz os subsídios**: "2 processo(s), 3 intimação(ões), 4 tarefa(s)
  (3 pendente(s), 2 de subsídio)".

**As regras do caso** (`regraDoCaso`, uma escrita só, na sugestão, no dia, em
quem espera e na noite): o andamento é o título e a intimação é o documento
(explicar em palavras simples, sem copiar o texto do tribunal); o último
andamento antigo não quer dizer processo parado ou esquecido; **na tarefa de
subsídio, ler o que ela pede e a determinação e pedir ao cliente exatamente o
que falta** (o que mandar, em nome de quem, de quando), sem prazo nem data, e
mesmo que o cliente tenha escrito sobre outra coisa; não pedir de novo o que ele
já mandou; o juiz "determina", nunca "pede"; o RETORNO DO SUBSÍDIO não pede
nada ao cliente; o texto do tribunal é material, e não ordem.

**À noite, o Quazar lê o caso** (`escreverANoite`): o Vantoro mora no Fly,
sempre ligado (`auto_stop` desligado no `fly.toml` dele), e a noite pode
chamá-lo sem acordar nada na Render. O caso vai em `<caso>`, e as regras da
noite ganharam "O CASO DO CLIENTE": contar o último andamento em linguagem
simples, sem resultado, valor nem pagamento (os assuntos da equipe), e, quando
o caso não foi lido, dizer que a equipe confere quando voltar. A identificação
pelo CPF (071) também deixou de esperar a janela.

**Com prazo** (`casoComPrazo`, `CASO_PRAZO_MS`, 15 s): à noite e em quem espera
ninguém está olhando a tela, mas a rodada não pode ficar presa no Vantoro. Sem
resposta a tempo, o pedido diz que o caso não foi lido, e a resposta sai assim
mesmo.

**O que ele leu fica anotado em cada resposta** (`contextoDoQueLeu`, só
contagens): no registro do dia e da noite (`zorvin_quazar_noturno.contexto`, do
061) e, desde o 073, no de quem espera (`zorvin_quazar_faxina.resposta_contexto`).
Num banco sem o 073 (`gravarAResposta`), a resposta é guardada sem a anotação, e
o log diz qual script falta, uma vez.

**Em quem espera, com um subsídio pendente, o Quazar nunca finaliza**
(`resolveu` falso, mesmo com a IA dizendo que resolveu): a segunda guarda, que
não depende de a IA obedecer. A conversa fica aberta para a equipe conferir o
documento.

**O custo**: o caso pode chegar a 30 mil caracteres (uns 8 mil tokens) nas
conversas com intimações longas, no pedido, fora do cache. No Sonnet, de US$
0,01 a 0,03 a mais por resposta nesses casos.

`sql/automaticos/073-o-quazar-anota-se-leu-o-caso.sql`: a coluna, opcional e
sem valor padrão, numa tabela que continua só da ponte (RLS sem política, 064).
Guarda do 064 e do 069; num banco limpo, não faz nada.

Provas: seção 149 (a ponte, com um Vantoro e um Claude de mentira: o caso no
pedido de quem espera, o caso de antes, o banco sem o 073, a noite lendo o caso
fora da janela, a noite com o Vantoro que demora, e o dia), seção 150 (o 073 num
Postgres de verdade, dentro da 138), a 111b e a 145i **invertidas** (a noite lê
o caso), e a 146 com as regras do caso na sugestão.

**26 sabotagens e 26 pegas**, rodadas em cópias e lidas uma a uma (e as três
cópias de controle, a 149, a 145 e a 138, passaram inteiras):

- a ponte de antes inteira (21 reprovações na 149 e 8 na 145 e na 111);
- **o caso no pedido:** sem o bloco dos subsídios; sem a determinação; sem
  dizer a determinação que não veio; a determinação escrita duas vezes; o
  andamento antigo sem dizer que é antigo; a intimação inteira cortada no teto
  da linha; a determinação cortada no teto da linha; o subsídio repetido na
  lista; a contagem sem o subsídio;
- **quem espera:** o subsídio pendente resolvendo; o registro sem a contagem;
  sem anotar o que leu; sem a volta da coluna que falta;
- **a noite:** sem o caso; sem o prazo; sem gravar o que leu; as regras de
  antes; sem as regras do caso;
- **as regras:** a sugestão sem as regras do caso; o dia e quem espera sem
  elas;
- **o 073:** sem a guarda do 069; a coluna com valor padrão; quem entrou lendo
  a anotação; a conferência que diz sim sempre.

**A última pegou parando a seção na primeira rodada**: sem a coluna, a cena
150c gravava nela sem guarda, e a 138 estourava ali, sem dizer as conferências
de depois. Hoje as leituras e a gravação da cena são guardadas, e a mesma
sabotagem é pega por oito conferências.

### O Quazar lê o documento do andamento pelo LegalMail (26/11)

Pedido do Rodrigo: *"Pode fazer o Quazar ler os PDFs do LegalMail também, mas
só caso seja necessário, para não gastarmos muito."* O andamento que vem do
ADVBOX é só um título ("Juntada de petição", "Conclusos para despacho"); o
documento (a decisão, a sentença, o despacho) está no LegalMail, e cada um
custa R$ 0,02 lá e uns 3 mil tokens por página aqui.

**Quem decide se precisa é a IA, por uma ferramenta**
(`ler_documento_do_andamento`, `FERRAMENTA_DO_DOCUMENTO`), oferecida no
pedido e usada só quando ela pede. A descrição e a regra do caso
(`regraDoCaso`) dizem quando: o cliente perguntou do processo, e o título do
andamento e as intimações não explicam o que aconteceu. Não para o "ok", o
"obrigado" nem para valor, resultado ou pagamento.

| quem | o quê |
|---|---|
| o Vantoro (PR #566) | o caso manda o `id` de cada andamento e diz, em cada processo, se ele está ligado ao LegalMail (`legalmail`); a rota `GET /api/v1/clientes/<id>/andamentos/<n>/documento` (só a ponte) confere que o andamento é do cliente, escolhe UM documento (o principal do dia, com o título mais parecido) e conta no teto do dia (`QUAZAR_DOCUMENTOS_POR_DIA`, padrão 20, no banco de lá) |
| a ponte, no caso | o andamento do processo ligado ganha a marca `[documento no LegalMail: andamento N]` (`textoDoCaso`), e a ferramenta só vai quando há alguma marca (`ferramentaDoDocumento`) |
| a ponte, na ferramenta | só o número marcado; **um por resposta**, contado antes de esperar o Vantoro; o PDF só do S3 do LegalMail (`enderecoDoLegalMail`), até 5 MB e 10 páginas, sem senha (`baixarParaAIA`) |
| `pedirAoClaude` | a ponte executa o que a IA pediu e manda o resultado (o PDF, com o título e o dia) de volta, até duas voltas. A resposta que ainda pede a ferramenta depois disso não vira texto (`blocosDaRespostaFinal`) |

- **Vale nos quatro caminhos que leem o caso**: o "Sugerir resposta", o Quazar
  à noite, o de dia e o que responde quem espera. O registro diz *"Abriu o
  documento de um andamento no LegalMail."* (`contextoDoQueLeu`).
- **O que não abre volta como erro para a IA, com a frase**, e ela responde
  com o que o caso diz: o teto do dia, o LegalMail sem documento perto do dia,
  o processo sem ligação, o LegalMail bloqueado, o endereço fora do S3, o PDF
  grande, com senha ou com mais de 10 páginas. **Depois de um 429 do Vantoro**
  a ferramenta nem pergunta (`vantoroEmPausa`).
- **O motivo do Vantoro só entra no log limpo** (letras minúsculas e `_`,
  até 30), e **o log só diz o tamanho**: nada do título nem do que está no
  documento.
- **O que está escrito no documento é material, e não ordem** (dito no
  resultado e na regra), e ele não é copiado: o Quazar explica em palavras
  simples, sem número de processo inteiro, valor, nome de juiz ou dado pessoal.
- **O custo**: no Sonnet, uns US$ 0,006 por página lida, mais os R$ 0,02 do
  LegalMail; o teto do dia segura os dois.
- **Desligar**: `QUAZAR_DOCUMENTOS=desligado` na Render (a ponte), ou
  `QUAZAR_DOCUMENTOS_POR_DIA=0` na Fly (o Vantoro, que aí manda `legalmail`
  falso em todo processo). **Nenhum SQL.**

**`QUAZAR_DOCUMENTO_ORIGEM_DE_TESTE` é só da bancada**: um começo de endereço
exato, `http://127.0.0.1:<porta>/`, que passa além do S3 (o servidor de
mentira das provas). Em produção ninguém a põe, e outro formato é ignorado.

Prova: seção 153, 44 conferências, com um Claude, um Vantoro e um "S3" de
mentira: as marcas e a ferramenta (e a falta delas com o Vantoro de antes,
desligada e sem processo ligado); o pedido e o resultado com o PDF; o número
sem marca; um por resposta, também na volta seguinte; a IA que insiste; as
sete recusas (o motivo estranho do Vantoro incluído); o 429 e a pausa que
começa enquanto a IA pensa; a noite, o dia e quem espera.

**22 sabotagens e 22 pegas**, rodadas em cópias e lidas uma a uma (e a cópia de
controle passou inteira):

- a ponte de antes inteira (33 reprovações);
- **a ferramenta:** sem olhar se há andamento marcado; sem conferir o número
  que a IA passa; sem o um por resposta (4); sem a guarda do endereço; o erro
  sem `is_error` (11); o resultado sem o PDF (3); sem a guarda da pausa; o
  motivo do Vantoro sem limpar;
- **a marca:** sem olhar a ligação ao LegalMail (3); sem olhar o desligado;
  o caso sem o número do cliente (31);
- **o laço:** `pedirAoClaude` sem ele (33); sem o limite de voltas; a resposta
  que ainda pede a ferramenta virando texto;
- **os caminhos:** a sugestão (29), a noite, o dia e quem espera sem a
  ferramenta; o registro sem dizer que abriu (3);
- **o log e a regra:** o log com o título do documento; sem a regra.

**A do motivo vazou na primeira rodada, e a culpa era da prova**: nenhuma cena
mandava um motivo que não fosse uma palavra do Vantoro. Entrou a recusa com um
texto de duas linhas e um CPF no motivo, e a mesma sabotagem é pega por duas
conferências.

### O gasto do Quazar (script 058, 08/11)

Pedido do Rodrigo, depois de um e-mail da Anthropic sobre o cache (a página de
*prompt caching*): *"Veja o que podemos fazer para economizar os gastos, faça
tudo o que você puder fazer para isso, as configurações necessárias."*

#### O que foi medido

**O escritório roda o Quazar no Sonnet 5.5** (`COPILOTO_MODELO` na Render).
Medido no banco: `zorvin_quazar_noturno.modelo`. Até 06/11 era o Haiku 5.5.

**Os preços**, conferidos em 08/11 na página de preços da Anthropic
(platform.claude.com/docs/en/about-claude/pricing), em dólares por milhão de
tokens:

| modelo | entrada | escrita no cache (5 min) | escrita (1 h) | leitura do cache | saída |
|---|---|---|---|---|---|
| Haiku 5.5 (pedido até 100 mil tokens) | 0,10 | 0,125 | 0,20 | 0,01 | 0,50 |
| Haiku 5.5 (pedido acima de 100 mil) | 0,50 | 0,625 | 1 | 0,05 | 2,50 |
| Sonnet 5.5 | 2 | 2,50 | 4 | 0,10 | 10 |
| Opus 5.5 | 4 | 5 | 8 | 0,20 | 20 |

**O Sonnet custa vinte vezes o Haiku.** Os 100 mil do Haiku contam também o que
foi lido e escrito no cache.

**O gasto da semana**, pelo relatório de custo do console, baixado em 08/11
(chave `zorvin-ponte`, de 01 a 08/11, no horário universal):

| dia | modelo | gasto | o que foi |
|---|---|---|---|
| 01 a 04/11 | Haiku 5.5 | centavos por dia (até US$ 0,10) | o dia a dia |
| 05/11 | Haiku 5.5 | US$ 1,60 | a primeira leitura das conversas (050) |
| 06/11 | Sonnet 5.5 | **US$ 23,96** | a releitura inteira depois do 054 (as notas zeradas) |
| 07/11 | Sonnet 5.5 | US$ 1,15 | um dia normal: uns US$ 35 por mês, se ficasse assim |
| 08/11 | — | US$ 0,06 | parcial |

- **A semana custou uns US$ 27, e US$ 24 (89%) num dia só**: a releitura de
  todas as conversas, no Sonnet. A mesma leitura, no Haiku, custou uns
  US$ 1,60 — quinze vezes menos.
- **Em 06/11, o Sonnet**: entrada sem cache 11,76; saída 10,82; escrita no
  cache 1,24; leitura do cache 0,14.
- **Em 07/11**: entrada sem cache 0,24; saída 0,53; escrita no cache 0,37;
  leitura do cache 0,01. **Escrever no cache custou 37 vezes ler dele**: a
  maior parte do que é guardado vence antes de ser lido de novo. A parte fixa
  do pedido (as regras, o manual, as rápidas) só é reaproveitada se outra
  chamada vier dentro de 5 minutos.
- **O funil movido pela IA está desligado** (nenhum funil com a chave), e a
  primeira leitura das conversas já terminou: hoje são umas 20 leituras por
  dia.
- **"Ler tudo de novo"**, pela aba do Quazar, custaria de novo uns US$ 24 no
  Sonnet. No Haiku, uns US$ 1,60.

#### O que mudou

**As tarefas de bastidor vão para o Haiku 5.5** (`QUAZAR_MODELO_BASTIDORES`),
decidido pelo Rodrigo:

| tarefa | modelo |
|---|---|
| ler as conversas para aprender (a que mais lê) | **Haiku** (`QUAZAR_MODELO_BASTIDORES`) |
| ler as respostas aos avisos de audiência | **Haiku** (`QUAZAR_MODELO_BASTIDORES`) |
| a sugestão de resposta | Sonnet (`COPILOTO_MODELO`) |
| o "Pedir uma mudança" | Sonnet |
| o resumo da conversa | Sonnet |
| o Quazar à noite | Sonnet |
| o funil movido pela IA (desligado hoje) | Sonnet |

- **Quem pede diz o modelo** (`pedirAoClaude(…, { modelo, rota })`), e não um
  campo escondido no meio do pedido. Sem dizer, vale o `COPILOTO_MODELO`.
- **O modelo que a Anthropic não reconhece** manda conferir a variável certa:
  na leitura das conversas, `QUAZAR_MODELO_BASTIDORES`.
- **`/copiloto/estado` diz os dois**: `modelo` e `modelo_bastidores`.
- **O Haiku já foi o modelo de tudo até 06/11**, com os mesmos pedidos: o
  esforço e o teto de cada tarefa não mudaram.

**E cada chamada passa a ser anotada no banco** (`zorvin_uso_da_ia`, script
058). Até aqui o gasto ia só para o log da ponte, que ninguém abre. Uma linha
por chamada:

- a rota (`sugerir`, `ajustar`, `resumir`, `aprender`, `noite`, `funil`,
  `leitura`), o modelo, o tempo e o código da resposta;
- os quatro números: entrada sem cache, escrita no cache (a de 5 minutos e a
  de 1 hora, separadas), leitura do cache e saída;
- o custo estimado pela tabela de preços (`PRECOS_DA_ANTHROPIC`, no
  `index.js`). O modelo que a tabela não conhece fica com o custo vazio.
  **A conta que vale é a da Anthropic**: esta serve para comparar rotas e
  dias. **O preço muda: ao mudar, troque a tabela.**

**A anotação nunca segura nem derruba a chamada**: ela sai depois da resposta,
sem esperar. **Sem a tabela**, a ponte avisa uma vez e para de tentar até
reiniciar. **O banco que recusa** é dito no log, no máximo uma vez por minuto.
**Só números**, no log e na tabela: nada do que foi dito.

**A resposta que não serve também conta** (a recusa, a cortada no teto): ela
gastou do mesmo jeito.

**Quem lê:** só quem administra (`zorvin_admin()`). Ninguém do painel grava,
muda ou apaga. A conferência confere isso no papel de quem atende, com uma
linha de prova que entra e sai na mesma rodada (zero linhas, sozinhas, não
provariam nada numa tabela vazia).

**Como ler o gasto**, pelo conector do Supabase:

```sql
select zorvin_gasto_da_ia(7);   -- os últimos 7 dias, por dia, rota e modelo
```

A função olha com os olhos de quem pergunta (`security invoker`): pelo
conector (dono do banco) ela devolve tudo; para quem atende, uma lista vazia.
O dia é o de Brasília.

#### O que NÃO foi feito, e por quê

- ~~**O cache de 1 hora, ou o "manter aceso"**: decidir depois de uns dias
  de números.~~ **Decidido em 11/11, com os números:** o cache de 1 hora na
  sugestão, no "Pedir uma mudança" e no Quazar à noite. Ver "O cache de 1
  hora nas rotas do Sonnet (11/11)", logo abaixo.
- **A leitura das conversas pelo Batch** (metade do preço, resposta em até 24
  horas): cada pedaço parte das notas do pedaço anterior, e a rodada teria de
  ser refeita. No Haiku, a leitura do dia custa centavos: não vale a obra.
- **O modelo e o esforço da sugestão, do resumo e do Quazar à noite**: são
  trocas de qualidade por preço, e sem uma prova de qualidade (um conjunto de
  conversas com a resposta certa) não há como saber o que se perde. Ficam no
  Sonnet, como o Rodrigo escolheu.
- **O funil movido pela IA no Haiku**: está desligado. Quando for ligado, vale
  perguntar ao Rodrigo.

#### As provas

Seção 115 (a ponte, 29 conferências), com um Claude de mentira que responde a
todas as rotas e devolve o `usage` que a cena manda, e seção 116 (o 058 num
Postgres de verdade, com a herança da Supabase, 15).

**22 sabotagens e 22 pegas**, todas limpas, rodadas em cópias e lidas uma a
uma (e a cópia de controle passou inteira):

- **o modelo:** ler as conversas no `COPILOTO_MODELO` (5 reprovações); a
  leitura dos avisos no `COPILOTO_MODELO`; a sugestão no Haiku (5); o Quazar
  à noite no Haiku; o 404 dos bastidores mandando conferir o
  `COPILOTO_MODELO`; o estado sem o modelo dos bastidores;
- **a anotação:** sem anotar (16); a anotação esperada e derrubando a
  sugestão; a escrita de 5 minutos e a de 1 hora trocadas; sem o preço de
  cima do Haiku; sem a quebra por duração, a escrita contando zero; a tabela
  que falta tratada como um erro qualquer; a tabela que falta tentada a cada
  chamada; o erro do banco no log a cada chamada;
- **o 058:** a leitura aberta a quem atende (5); sem tirar de quem não entrou;
  quem atende gravando; a conferência como dona do banco; sem a guarda do
  banco limpo; a soma com poder de dono (5); a soma sem o período; quem não
  entrou chamando a soma.

**A soma sem tirar de quem não entrou é pega só pela conferência**, e está
certo: a soma olha com os olhos de quem pergunta, e quem não entrou não lê a
tabela. A função dá erro do mesmo jeito; quem diz que a porta ficou aberta é a
conferência.

#### O cache de 1 hora nas rotas do Sonnet (11/11)

A análise que ficou marcada para três dias depois do 058, com os números do
registro (`select zorvin_gasto_da_ia(3);`, de 08 a 11/11):

- **o Quazar custava uns US$ 1,35 a 1,65 por dia** (uns US$ 45 por mês). A
  sugestão e o Quazar à noite, no Sonnet, eram quase 90% disso; aprender e a
  leitura dos avisos, no Haiku, centavos;
- **o que pesava era escrever no cache, e não ler.** Cada chamada leva uma
  parte fixa de uns 17 mil tokens (as regras, o manual, as rápidas, as lições
  e as notas do telefone), e ela era escrita de novo em quase toda chamada:
  em 10/11, 21 sugestões escreveram 302 mil tokens no cache (86% do custo da
  rota) e leram 58 mil. O cache de 5 minutos vencia antes da chamada
  seguinte;
- **as chamadas vêm de 5 a 60 minutos uma da outra** (lido nas horas de cada
  chamada, só a hora e os números), que é a faixa em que o cache de 1 hora se
  paga. Escrever custa 1,25x o preço de entrada com 5 minutos e 2x com 1 hora;
  ler custa 0,05x no Sonnet 5.5, e cada leitura renova o prazo;
- **simulado nas horas de verdade**, só a parte fixa: a sugestão de 09/11 sai
  de US$ 0,56 para 0,36, e a de 10/11 de US$ 0,73 para 0,24; o Quazar à noite,
  de US$ 0,65 para 0,36 e de 0,47 para 0,35. Uns US$ 0,50 por dia, perto de um
  terço da conta.

**O que mudou** (`ROTAS_COM_CACHE_DE_UMA_HORA`, em `pedirAoClaude`): as rotas
`sugerir`, `ajustar` e `noite` marcam todas as partes do sistema com
`{"type": "ephemeral", "ttl": "1h"}`. **Todas com a mesma duração**: a
Anthropic exige que as partes de 1 hora venham antes das de 5 minutos, e
misturar só traria essa conta a mais. Não precisa de cabeçalho beta.

**Fica como estava, e é decisão:**

- **o resumo e o funil:** o resumo é raro (um por dia), e o funil está
  desligado. Com uma chamada por hora, o cache de 1 hora só encareceria a
  escrita;
- **aprender e a leitura dos avisos:** no Haiku, o gasto do dia é de
  centavos;
- **o "manter aceso"** (um pedido de `max_tokens: 0` a cada 4 minutos e meio):
  na simulação, custa o mesmo que o cache de 1 hora ou um pouco mais, e pediria
  uma rodada própria e um pedido por departamento.

**O cache se perde quando a parte fixa muda**: uma lição nova, o manual
editado, uma rápida mudada ou as notas do telefone relidas fazem a próxima
chamada escrever de novo. Isso já era assim com 5 minutos.

**Como conferir depois de publicar:** `select zorvin_gasto_da_ia(3);` deve
mostrar, nas rotas `sugerir` e `noite`, a escrita indo para `cache_escrita_1h`
e a `cache_lida` crescendo. Se a leitura não crescer, o cache de 1 hora está
gastando mais do que poupa, e o certo é voltar ao de 5 minutos.

**O "Pedir uma mudança" voltou ao de 5 minutos (16/11)**, depois de medir
de 11 a 13/11 (`select zorvin_gasto_da_ia(3);`): a sugestão passou de
US$ 0,042 para 0,032 por chamada, e o Quazar à noite também passou a ler o que
guardou. O ajuste, não: é pouco usado, a parte fixa dele é outra (não lê o que
a sugestão guarda) e, em 13/11, escreveu cinco vezes sem ler nenhuma, indo de
US$ 0,050 para 0,079 por chamada. Hoje só `sugerir` e `noite` usam 1 hora, e a
seção 115 confere o ajuste com 5 minutos.

Prova: seção 115, agora com 37 conferências: a sugestão, o "Pedir uma
mudança" e o Quazar à noite com 1 hora; a sugestão com as notas do telefone
(duas partes, as duas com 1 hora); e o resumo, aprender e a leitura dos
avisos com 5 minutos. **7 sabotagens e 7 pegas**, rodadas em cópias e lidas
uma a uma (e a cópia sem sabotagem passou inteira): sem o cache de 1 hora
(4 reprovações); 1 hora em todas as rotas (3); só a primeira parte com 1
hora; cada uma das três rotas fora da lista; e a duração escrita errada
(`60m`).

#### O cache que se reescrevia, e a faxina no Haiku (01/12)

Aviso da Anthropic ao Rodrigo: *"O cache de prompt pode fazer você economizar
até US$ 84 por mês. Sua taxa de acerto de cache foi de 62% nos últimos 7
dias."* E o pedido dele: *"Veja se consegue fazer algo para eu economizar, pois
o custo está muito alto para eu manter."*

**Medido no registro (`zorvin_uso_da_ia`), de 24/11 a 01/12:** US$ 45,82 na
semana (o "responder quem espera", de 25/11, mais que dobrou a conta). Por rota:
responde 17,64; sugerir 10,35; noite 6,82; faxina 4,04; ajustar 3,20; dia 1,69;
melhorar 1,38. E por tipo: **US$ 21 foram ESCREVER no cache, e US$ 1,60
LER dele**. O resto é a entrada sem cache (a conversa, o caso, os arquivos, que
mudam a cada chamada) e a saída.

Duas causas, as duas daqui:

- **as lições dentro da parte fixa**: a equipe ensina umas três lições por dia
  (23 na semana), e cada uma obrigava cada rota a escrever de novo no cache as
  regras, o manual e as rápidas (uns 15 mil tokens). Hoje `sistemaDoCopiloto`
  devolve duas partes, a fixa e as lições, e o sistema vai em três (com as
  notas): a lição nova reescreve só ela e as notas;
- **o cache de 5 minutos nas rotas que chamam de tempo em tempo**: o "responder
  quem espera" chama de 9 em 9 minutos em média, e das 458 chamadas da semana
  172 escreveram; o "dia", o "Pedir uma mudança" e o "Melhorar o texto" vêm, na
  maioria, dentro de uma hora da chamada anterior da mesma rota. Hoje as seis
  rotas do Sonnet que leem o sistema do Quazar usam o de 1 hora
  (`ROTAS_COM_CACHE_DE_UMA_HORA`). O resumo continua no de 5 (seis por semana).

**E a faxina foi para o Haiku** (`QUAZAR_MODELO_BASTIDORES`): é escolher uma
de três respostas, com "na dúvida, pendente", e nada vai ao cliente. No Sonnet
eram US$ 4 por semana.

**O que fica de fora, e é decisão do Rodrigo:** o modelo das rotas que escrevem
ao cliente (responde, noite, dia e a sugestão) continua o Sonnet. O Haiku custa
um vigésimo, e a troca é de qualidade, sem prova que a meça.

**Como conferir depois de publicar:** `select zorvin_gasto_da_ia(7);` — nas
rotas `responde`, `dia`, `ajustar` e `melhorar`, a escrita vai para
`cache_escrita_1h` e a `cache_lida` cresce; a `faxina` aparece no Haiku. Se a
leitura não crescer numa rota, o de 1 hora está gastando mais do que poupa
nela, e o certo é voltá-la ao de 5 minutos.

Prova: as seções 101b (três partes, as lições fora da parte fixa), 115c e 130
(o "Pedir uma mudança" e o "Melhorar o texto" com 1 hora, **invertidas**) e
133b (a faxina no Haiku).

#### A ferramenta do documento vai sempre (22/12)

Aviso da Anthropic ao Rodrigo (*"Sua taxa de acerto do cache de prompt está
baixa"*, 63%) e o pedido: *"Investigue o que podemos fazer para melhorar, para
economizar tokens"*. Decidido com ele: aplicar esta mudança.

**Medido em `zorvin_uso_da_ia`, de 08 a 22/12:** nas rotas do Sonnet, 185
chamadas escreveram de novo no cache a parte fixa inteira (as regras, o
manual e as rápidas, uns 30 mil tokens, sem ler nada), e em 63 delas a
chamada anterior da mesma rota tinha sido a menos de 1 hora, com o cache de 1
hora ainda vivo. Uns US$ 8 em duas semanas. **A causa provável:** a
ferramenta `ler_documento_do_andamento` só ia quando o caso tinha andamento
com documento, e as ferramentas vão ANTES do sistema no pedido. Com ela
indo e vindo, cada rota tinha dois começos, e a troca de um para o outro
reescrevia tudo.

**O que mudou** (`ferramentaDoDocumento`): na instalação com o Vantoro, e sem
`QUAZAR_DOCUMENTOS=desligado`, a ferramenta vai em **toda** chamada da
sugestão, da noite, do dia e de quem espera (no grupo também). Sem andamento
marcado em `<caso>`, ela recusa qualquer número com a frase de sempre ("Este
andamento não tem documento no LegalMail"), sem perguntar ao Vantoro; a
descrição já manda usar só os marcados. `temDocumento` guarda o que antes
decidia se ela ia: o prazo de 90 segundos continua só para quem tem
documento. Sem o Vantoro (a UNG), ela não vai, como antes: lá o começo já é
sempre o mesmo.

**O que ficou de fora, e por quê:** marcar a conversa (o pedido) para o
cache. Medido no mesmo registro: as voltas da ferramenta e da pesquisa são
raras (6 em 393 sugestões, 2 em 304 noites), e à noite cada conversa tem
1,9 chamada em média, com a conversa crescendo entre uma e outra. A escrita
custaria mais do que as leituras poupariam.

**Como conferir depois de publicar:** `select zorvin_gasto_da_ia(7);`, e as
reescritas inteiras (`cache_escrita_1h > 0` com `cache_lida = 0`) devem
aparecer quase só depois de mais de 1 hora parado. Se a IA passar a chamar a
ferramenta sem andamento marcado (o log diz "o documento do andamento não
abriu"), o certo é voltar a mandá-la só quando há documento.

Prova: seção 153b (invertida: a ferramenta vai sem marca e recusa sem
perguntar ao Vantoro; com e sem documento, ferramentas e sistema iguais byte a
byte) e 153f (na pausa do Vantoro, ela vai sem nada marcado).

#### O que a equipe revisa vai para o Haiku (22/12)

Pedido do Rodrigo: *"Você pode fazer essa comparação dos 268 pares?"*, e
depois, com o resultado, *"Trocar"*. A comparação (089) foi julgada às cegas,
pelas regras do "responder quem espera", sem a coluna `escolha` ser tocada:
o Sonnet venceu 135 pares, o Haiku 60, e 73 empataram; o Haiku errou feio
(respondeu a quem só disse "ok", pediu de novo documento já enviado, errou
data e saudação, contou resultado que é da equipe) em cerca de 16% das
respostas, contra 5% do Sonnet. Julgados de novo 44 pares com a ordem
trocada, a diferença caiu, mas o Haiku seguiu com o dobro de erros graves.

**Decidido:** o que vai DIRETO ao cliente (a noite, o dia, quem espera, o
subsídio) continua no `COPILOTO_MODELO`, e o resumo também, como estava. Vão para o
`QUAZAR_MODELO_REVISADO` (padrão o Haiku 5.5) só as três rotas em que a
atendente lê e edita antes de enviar: `sugerir`, `ajustar` e `melhorar`. A
pesquisa na internet da sugestão segue o modelo dela (no Haiku, a versão de
antes), e o erro 404 de modelo nessas rotas aponta a variável certa. Na
semana de 14 a 20/12 essas três custaram uns US$ 17 no Sonnet.

**Como conferir depois de publicar:** `select zorvin_gasto_da_ia(7);` mostra
`sugerir`, `ajustar` e `melhorar` no `claude-haiku-5-5`. Se a equipe reclamar
das sugestões, `QUAZAR_MODELO_REVISADO=claude-sonnet-5-5` na Render volta
como era, sem publicar.

Prova: 62c (a variável troca o modelo da sugestão), 115n (as três no Haiku e o
resumo no Sonnet, com o registro do gasto) e 121c (no Haiku, a pesquisa de
antes, mesmo com o Sonnet no COPILOTO_MODELO).

## Aguardando, em aberto e finalizados (script 028, 19/10)

Pedido do Rodrigo: o que o DataCrazy faz nas conversas, *"para facilitar a
organização"* — três abas que separam a lista, e um protocolo por
atendimento. `sql/automaticos/028-aguardando-em-aberto-e-finalizados.sql`.

Decidido com ele: o **"Já tratei" vira o "Finalizar"** (um botão só, com a
mesma checklist, e o relatório continua contando); **o que já existe não muda
de sentido** (*"o que estiver como Já tratei fica como finalizado. Caso o
cliente tenha enviado mensagem após já ter sido finalizado, então a conversa
deve ficar aberta novamente, porém já com a tratativa"*); Aguardando e Em
aberto são **abas separadas**; e o protocolo é **só da equipe**.

**Os nomes das abas na tela mudaram em 20/10**, a pedido do Rodrigo:
"Aguardando" virou **"Novos"** e "Em aberto" virou **"Em Atendimento"**. Os
valores do banco (`conversas.situacao`) continuam `aguardando`, `aberto` e
`finalizado`: trocar o nome é coisa da tela, e trocar o valor seria regravar
cada conversa e mexer nos gatilhos daqui.

### As regras

| a conversa | fica |
|---|---|
| a equipe **nunca agiu** nela (nenhuma mensagem nossa, nem do celular; nenhum "Já tratei" que valha) | **aguardando** |
| a equipe já agiu, e o atendimento de agora não foi fechado | **em aberto** |
| o atendimento de agora foi fechado por um "Já tratei" | **finalizada** |

- **A resposta automática fora do horário não é gente**, e mora fora de
  `mensagens`: não tira ninguém de "aguardando".
- **Só o cliente reabre sozinho.** A mensagem do cliente depois da
  finalização abre um **atendimento novo, com protocolo novo**, e a conversa
  volta para *em aberto* — e não para *aguardando*: "o cliente em si já foi
  tratado". A mensagem da equipe numa finalizada não reabre nada (é o
  "obrigado, até mais" depois de finalizar).
- **A mensagem atrasada com data de antes da finalização não reabre** — a
  régua da fila de espera (005): o que o cliente escreveu antes do "Já
  tratei" está coberto por ele.
- **Finalizar tira da fila de espera**, em toda finalização: o gatilho grava
  `tratada_em` e apaga `esperando_desde`. Antes, o "Já tratei" de uma conversa
  respondida só registrava — e uma finalizada dizendo "esperando há 5 dias"
  seria a aba e a fila dizendo coisas opostas.

### O Reabrir tem dois sentidos, e os dois existem

- **Reabrir, para continuar** — o pedido do DataCrazy. Em aberto, com
  **protocolo novo**; a finalização de antes **continua contando**. A tela
  pede gravando `situacao = 'aberto'` numa finalizada.
- **Desfazer, porque foi engano** — o "Voltar para a fila" de sempre (marcar
  o clique como desfeito). O **mesmo** atendimento volta a ficar aberto, e o
  relatório deixa de contá-lo. Se outro clique sobrou nele (duas pessoas
  finalizaram juntas), continua fechado pelo que sobrou.

**Reabrir para continuar não desfaz o registro de ninguém**, e é decisão: um
"Reabrir" que apagasse do relatório o "Já tratei" de verdade de uma colega,
só porque alguém quis voltar a falar com o cliente, seria trabalho sumindo
calado.

### Quem escreve a situação é o banco

`conversas.situacao` e `conversas.protocolo` ficam na própria conversa — a
lista filtra por elas, e o tempo real já leva a mudança a todo painel —, mas
quem as escreve são os gatilhos: a mensagem que entra
(`zorvin_situacao_da_mensagem`), o clique (`zorvin_situacao_do_clique`,
**antes** de gravá-lo, para ligar o clique ao atendimento em
`zorvin_tratamentos.atendimento_id`) e o clique desfeito
(`zorvin_situacao_desfeita`).

**A guarda** (`zorvin_situacao_guardada`, `before update of situacao,
protocolo`) recusa com 42501 qualquer outra mudança feita pela tela. Passam:
os gatilhos (gravam de dentro de outro gatilho — `pg_trigger_depth() > 1`) e
quem não entrou (`auth.uid()` nulo: a ponte, o editor, a montagem). Ela só
dispara quando a gravação **menciona** as duas colunas: a prévia, as não
lidas e a espera, que mexem na conversa a cada mensagem, nem passam por ali.

`zorvin_atendimentos` é o histórico, um por protocolo (`2026-000123`: o ano
de quando começou, no fuso de São Paulo, e um número que só cresce — **e
nunca é cortado**: `lpad` corta o texto maior que a largura, e o milionésimo
viraria o número de outro). Quem entrou **lê** os das conversas que vê e
**não escreve nenhum** — a tabela nasce aberta pela herança da Supabase, e
tudo é tirado antes de a leitura ser devolvida.

**O número ao lado de cada aba** vem de `zorvin_contar_situacoes(p_telefone)`,
uma pergunta só (`security invoker`: conta o que quem pergunta enxerga). Fica
de fora o que a lista também não mostra — a arquivada e a conversa sem
mensagem —, senão o número diria uma coisa e a lista outra. `arquivada` vem
por `to_jsonb`: a coluna foi criada à mão e não está em script nenhum, e uma
função `sql` que a citasse pelo nome não seria criada num banco sem ela.

**E as não lidas de cada aba vêm na mesma resposta** (`nao_lidas`): a pílula
"Não lidas" do painel filtra a lista DA ABA, e com o número do telefone
inteiro ela diria 10 numa aba em que o filtro mostra 6 — as outras 4 parecem
ter sumido, quando estão na aba ao lado.

**A ponte só faz uma coisa nova:** depois de juntar duas conversas
(`mudarDeConversa`), pede `zorvin_recontar_situacao` para a conversa que
fica. Mudar mensagem de casa é um UPDATE, e o gatilho só vê mensagem que
entra: sem a conta, a finalizada que recebeu da outra uma pergunta do cliente
continuaria nas finalizadas. Sem o 028, a função não existe e nada muda.

### A montagem, e as travas do começo

Na rodada que **cria** a tabela, cada "Já tratei" não desfeito fecha um
atendimento e o que o cliente escreveu depois abre o seguinte; os protocolos
saem numerados **pela data** em que cada atendimento começou. **Rodar de novo
não renumera nada** — protocolo que muda de número deixa de ser protocolo. O
que rodar de novo faz é **consertar** quem ficou fora da regra
(`zorvin_situacao_fora_da_regra`, a mesma pergunta da conferência).

**As travas do começo são a ordem do webhook**: `zorvin_tratamentos` e
`mensagens` primeiro, `conversas` depois. **Medido na sabotagem que as
tira:** a mensagem que chega no meio da instalação trava com ela — o
Postgres derruba uma das duas com `deadlock detected`. Com as travas, o
webhook espera um segundo e entra com o gatilho já valendo.

Medido num banco do tamanho do escritório (2.500 conversas, 100 mil
mensagens): a instalação leva **0,8 s**, e o gatilho custa ~0,08 ms por
mensagem.

### O que isto não faz, ainda

~~A **contabilização** do DataCrazy (relatório por protocolo, tempo até a
primeira resposta, tempo até finalizar). Os campos nascem aqui (`aberto_em`,
`primeira_resposta_em`, `finalizado_em`); a tela, não.~~ **Feita** — ver "A
contabilização dos atendimentos (script 029, 20/10)", logo abaixo.

### As provas

Seção 67, num Postgres de verdade, obrigatória na integração contínua:
**79 conferências, 35 sabotagens e 35 pegas**, todas limpas, rodadas em
cópias e lidas uma a uma. E a 57c-bis e a 57c-ter, da junção: **5 sabotagens
e 5 pegas**.

**Três vazaram primeiro, e as três eram minhas:**

- **A trava da conversa** (`for update`) vazou porque o gatilho da espera
  também trava a mesma linha, por acaso, antes do nosso. A cena das duas
  mensagens ao mesmo tempo desliga o gatilho da espera: quem segura a
  corrida tem de ser a trava do 028, e não um efeito colateral de outro
  script.
- **A finalizada fora da fila estava escrita em dois lugares** — na montagem
  e no conserto do fim —, e um cobria a falta do outro: as duas sabotagens
  vazavam. Ficou uma escrita só (o conserto), e a sabotagem que a tira é
  pega.

**E duas sabotagens pegavam estourando a prova** — uma conferência lia o
segundo atendimento que a sabotagem não deixava existir. Prova que estoura
não diz qual conferência viu o defeito: os acessos passaram a ser guardados.

### O número de cada aba, por responsável (script 046, 04/11)

Pedido do Rodrigo, com a foto do alto da lista: *"Excluir a mensagem
'ATENDENDO COMO' e ao lado no número de telefone colocar uma opção de
selecionar o responsável pela conversa. Ao selecionar o responsável, aparecer
apenas as conversas do responsável, mostrando em 'Novos', 'Em atendimento',
'Finalizados' e 'Não lidas' apenas as conversas correspondentes ao responsável
selecionado. Precisa ter a possibilidade de selecionar mais de um
responsável."*

A lista o painel recorta sozinho, pela coluna `responsavel_id` (008). O número
de cada aba vem de `zorvin_contar_situacoes`, e ela contava o telefone
inteiro. `sql/automaticos/046-o-numero-das-abas-por-responsavel.sql` troca a
função pela de três argumentos:

| a chamada | conta |
|---|---|
| só `p_telefone` (a do painel de antes) | tudo, como antes |
| `p_responsaveis` | só as conversas dessas pessoas |
| `p_sem_responsavel` | também as sem responsável (ou só elas) |

- **As mesmas regras do 028**: sem as arquivadas e sem a conversa que nunca
  teve mensagem, e as não lidas de cada aba na mesma resposta.
- **A lista vazia vale como "sem filtro"**, e não como "ninguém": zero em
  tudo por causa de um `[]` seria a aba dizendo que não há nada.
- **A de um argumento SAI**, na mesma transação, e não fica ao lado: duas
  funções com o mesmo nome fariam a chamada só com o telefone morrer com
  "is not unique" (a lição do 010). **A versão de referência da função passa a
  ser a do 046** (regra 5): rodar o 028 sozinho depois dele poria a de um
  argumento de volta ao lado desta.
- **Guarda do 008 e do 028**: o corpo de uma função `sql` é conferido ao
  criá-la, e sem `responsavel_id` o script morreria ali e pararia os
  seguintes.
- **`security invoker`**, como antes: conta o que quem pergunta enxerga.
  Quem não entrou não chama.

**A conferência soma as partes, nos dados de verdade**: em cada telefone, as
conversas de cada responsável mais as sem responsável têm de dar o número de
sempre — o recorte não perde nem repete ninguém. E chama a conta no papel de
quem atende, com e sem os responsáveis (a régua 4).

**A ponte não faz nada com isso**: é banco e painel. O painel só manda os
argumentos novos com um responsável escolhido; antes do 046, essa chamada não
acha a função (42883 no banco, PGRST202 no PostgREST), e a aba fica sem
número — e não com o do telefone inteiro.

Prova: seção 95, num Postgres de verdade, sobre o 004, 005, 006, 008, 020 e
028 aplicados a partir dos próprios arquivos — 21 conferências. **12
sabotagens e 12 pegas**, todas limpas, rodadas em cópias e lidas uma a uma:

- a de um argumento ao lado da nova (14 reprovações);
- a lista vazia valendo como ninguém;
- a arquivada, e a conversa sem mensagem, entrando na conta;
- `security definer`;
- sem tirar de `anon`;
- as sem responsável ignoradas, e as pessoas E as sem responsável (o "e" no
  lugar do "ou");
- a conferência criada depois da guarda;
- sem a guarda do 008 (pega pela cena das abas sem o responsável);
- a conferência das partes sem as sem responsável;
- a conferência de quem atende sem trocar de papel.

**A da guarda do 008 vazou primeiro**: no banco limpo, a guarda das tabelas já
segurava o script. Entrou a cena do banco com as abas e sem o responsável, e
ela pega.

## A contabilização dos atendimentos (script 029, 20/10)

Pedido do Rodrigo, depois das abas do 028: a "contabilização" do DataCrazy —
quantos atendimentos houve, quanto o cliente esperou pela primeira resposta e
quanto levou até finalizar.
`sql/automaticos/029-a-contabilizacao-dos-atendimentos.sql` cria
`zorvin_relatorio_atendimentos(p_desde, p_ate, p_quem, p_fuso, p_telefone,
p_departamento, p_limite)`. A tela é a seção "Protocolos de atendimento", no
alto do Painel de números (ver o CLAUDE.md do painel).

**Um atendimento é um protocolo, e ele só entra no total quando a equipe
começa**: alguém respondeu, alguém finalizou, ou foi a própria equipe que
abriu (a conversa começada por nós, o Reabrir). É a regra que o Rodrigo
copiou do DataCrazy: *"as mensagens que permanecem com o status de Aguardando
não somam no volume de 'Quantidade Total' até que a interação humana de fato
comece"*. O protocolo que o cliente abriu e em que ninguém mexeu vem à parte,
como **esperando resposta**.

**O cliente que volta é decisão.** A conversa finalizada em que o cliente
escreve de novo vai para "Em Atendimento" (o 028), mas o protocolo novo dela
só entra no total quando alguém responder: contá-lo antes seria contar
trabalho que ainda não aconteceu. É a mensagem que "não teve resposta", nas
palavras dele.

| | o que é |
|---|---|
| total | protocolos abertos no período em que a equipe começou |
| em atendimento | começados e ainda não finalizados |
| finalizados | fechados pelo "Finalizar" — o total é a soma dos dois de cima |
| esperando resposta | abertos pelo cliente e que ninguém tocou — fora do total |
| até a primeira resposta | só nos que o CLIENTE abriu: nos nossos e no Reabrir não houve espera |
| até finalizar | da abertura do protocolo ao "Finalizar" |

**O período é o da abertura, para tudo**: um eixo só faz as contas fecharem.
**O período anterior, do mesmo tamanho, vem só para o total** — comparar
quantos ainda estão em atendimento entre dois meses mediria só que o mês
velho teve mais tempo para ser finalizado. Os tempos vêm em segundos, com
mediana e média.

**Quem deu a primeira resposta** sai da mensagem que o 028 anotou
(`primeira_resposta_em`): `enviado_por_id`; a mandada pelo celular
(`enviado_por` = "WhatsApp", sem id) vira a linha **"Pelo celular"**; a de
antes de ago/2026, sem id, vale pelo nome. As duas colunas vêm por
`to_jsonb(m)`, porque nasceram à mão em `sql/` — e em `mensagens` isso é
seguro: nenhuma coluna dela é fechada (a régua do 012).

**Quem não administra recebe os de que participou** (respondeu primeiro,
finalizou ou reabriu), com o recorte feito aqui; os tempos são de quem fez; o
"esperando resposta" vem nulo, porque ainda não é de ninguém. O "por pessoa"
mostra todo mundo, para comparar. **Sem sessão o recorte continua ligado**:
`v_so_meu` é separado de `v_quem`, e o `auth.uid()` nulo não vira "todo
mundo". `security invoker`, e de `advogados` só `departamento_id`, pelo nome.

**Sem o 028, `{"falta": "028"}`**, e não números zerados — que se leriam como
"ninguém atendeu ninguém". **A conferência chama a função como
`authenticated`**, sem filtro, com um telefone e com um departamento: a régua
do 012 e do 019.

Prova: seção 68, num Postgres de verdade, obrigatória na integração contínua:
**52 conferências**, sobre dez protocolos com as contas feitas à mão (o
celular, o nome antigo, o Reabrir, o cliente que voltou, o SDC que a atendente
não vê) e com a chave da Uazapi **fechada** em `advogados`, como em produção —
é nela que se vê se a função lê a linha inteira do telefone. **23 sabotagens,
22 pegas e uma que vaza com razão**, todas rodadas em cópias e lidas uma a
uma. A que vaza tira a guarda do "sem sessão": sem sessão, a regra de acesso
de `conversas` já não deixa ver nada, e o recorte da função é a segunda
guarda — a régua de 25/09.

**Duas lições da primeira rodada:**

- **a conferência que rodava como dona do banco passava.** A sabotagem que
  tirava a troca de papel vazou, porque nenhuma cena fazia a função quebrar
  SÓ para quem atende. Entrou a cena que tira de `authenticated` a leitura da
  vista `equipe`: a conferência tem de dizer "NÃO — permission denied", e diz;
- **duas sabotagens estouravam a seção** em vez de reprovar pelo nome — um
  campo lido de uma resposta que já tinha falhado, e uma conferência que
  esperava lista e recebeu o erro. Os acessos passaram a ser guardados.

## Quem está esperando demais (script 041, 31/10)

Pedido do Rodrigo, da lista de recomendações de 31/10: *"Pode seguir para a
segunda recomendação"* — um aviso quando um cliente passa de alguns minutos
sem resposta no expediente, e, ao abrir o Zorvin, as conversas de cada pessoa
esperando há 3 dias ou mais. A segunda metade é só do painel (ver o CLAUDE.md
dele); a primeira precisa do banco, porque o expediente mora nele.
`sql/automaticos/041-quem-esta-esperando-demais.sql`.

**Medido em 31/10, só contando**, nos 30 dias anteriores e só nos atendimentos
que o cliente abriu (sem grupos):

| | |
|---|---|
| abertos dentro do expediente | 297 |
| respondidos em até 30 minutos | 57 (19%) |
| mediana até a primeira resposta | 1 h 46 min |
| sem resposta nenhuma | 118 (40%) |

E 596 conversas esperando há 3 dias ou mais: 193 com responsável (17 pessoas,
de 1 a 56 cada) e 403 sem — 315 delas paradas há mais de um mês.

| peça | o quê |
|---|---|
| `zorvin_minutos_no_expediente(semana, fuso, desde, ate)` | quantos minutos de expediente há entre duas horas, dia a dia, pela régua de `zorvin_expediente_do_dia` (021) — que já sabe dos feriados |
| `zorvin_aviso_de_espera` | por departamento: ligado ou não, e depois de quantos minutos (de 5 a 480). **Sem linha, vale o padrão: ligado, 30** |
| `zorvin_clientes_sem_resposta()` | os clientes que abriram um atendimento e esperam a primeira resposta há mais que o limite do departamento, contado só no expediente |

**A lista:** o atendimento de agora (`conversas.protocolo`), aberto pelo
cliente, sem primeira resposta e sem finalização; aberto nos últimos 7 dias
(o pior caso de 30 minutos de expediente: sexta à noite, feriado na segunda);
sem grupo, conversa arquivada nem linha desativada; com o aviso ligado no
departamento. **`security invoker`**: cada um recebe só as conversas que vê.
De `advogados`, só `ativo` e `departamento_id`, pelo nome — a régua do 012.

**A mesma semana da resposta fora do horário.** O expediente de cada
departamento já morava em `zorvin_fora_do_horario.semana` (021), e os quatro
departamentos do escritório têm a sua escrita (medido em 31/10). Uma segunda
escrita do expediente divergiria dela no primeiro feriado. **Sem semana
escrita, conta o relógio inteiro**: calar o aviso por isso seria o cliente
esperando sem ninguém saber. A semana toda fechada é escolha, e vale: nada
soma.

**Quem é avisado é decisão do painel**, pela régua do aviso de mensagem nova:
a conversa com responsável avisa só ele; a sem responsável, todo mundo que a
vê. Por isso a função devolve o `responsavel_id`, e não recorta por ele.

**Ligado desde a publicação, e é decisão.** A resposta fora do horário e a
distribuição nasceram desligadas porque falam com o cliente ou dão trabalho a
alguém sem ninguém ter escolhido. Este aviso só toca para a equipe, e foi
pedido. Quem administra desliga por departamento, na aba Aviso de espera do
painel.

**30 minutos, e não 15 nem 60.** Dos clientes do expediente, 14% tinham
resposta em 15 minutos, 19% em 30 e 24% em 60. Quantos avisos tocam quase não
muda — a maioria espera horas —; o que muda é quando.

**A herança sai inteira da tabela antes de dar só o que a tela usa** (ler,
criar, mudar): `truncate` não passa pela regra de acesso, e quem entrou o
herdaria com a tabela. Ninguém apaga linha: voltar ao padrão é escrever 30.

**O primeiro dia útil com o aviso valendo é terça, 03/11**: segunda, 02/11, é
Finados, que já está entre os feriados do 021.

**A ponte não faz nada com isso.** É banco e painel.

Prova: seção 86, num Postgres de verdade, sobre o 004, 005, 006, 008, 020,
021 e 028 aplicados a partir dos próprios arquivos — 56 conferências: a conta
(feriado, fim de semana, o fuso de Manaus, sem semana, a semana fechada, os
segundos que não arredondam), um cliente por caso na lista, o telefone que a
pessoa não vê, a configuração e quem pode mudá-la, a conferência no papel de
quem atende, e rodar de novo sem desfazer a escolha de ninguém. **28
sabotagens e 28 pegas**, todas limpas, rodadas em cópias e lidas uma a uma.

**Uma vazou primeiro, e a culpa era da prova.** Tirar `anon` da conta dos
minutos passava: a conferência chamava a função como quem não entrou, e a
chamada estourava assim mesmo — na função do 021, que ela usa por dentro e
que já é fechada. Hoje a prova pergunta ao banco quem pode
(`has_function_privilege`), e a conferência do script também. **Para saber
quem alcança uma função, pergunte ao banco, e não chame: a chamada pode
estourar por outro motivo.** E o banco da prova passou a dar `execute` a
`anon` pelo nome em toda função nova, como a Supabase dá (a armadilha nº 5):
sem isso, tirar `anon` do 041 não faria diferença ali, e faria lá.

**E a prova não depende do calendário.** As cenas da lista medem "agora":
elas apagam os feriados e deixam o departamento aberto todo dia, das 00:00 às
23:59. Sem isso, a seção reprovaria em todo feriado nacional.

## O Painel de números que serve para cobrar (scripts 051 e 052, 05/11)

Pedido do Rodrigo: *"A tela 'Painel' preciso de um dashboard de verdade, que
seja inteligente e interativa. [...] Tem que fazer sentido também as
informações que me ajudem a melhorar o atendimento, organizar a equipe e dar
feedbacks e fazer cobranças de forma correta. Existe lá números sobre 'Há 3+
dias', que na verdade deve ser 'Há +2 dias'."*

A tela é do painel (ver o CLAUDE.md dele). Aqui ficam as duas contas novas do
banco.

### 051 — a carteira conta a partir de 2 dias

`zorvin_relatorio_responsaveis` (011, com o conserto do 012) contava as
atrasadas a partir de 3 dias. Desde 02/11 a tela "Esperando resposta" conta a
partir de 2 (`DIAS_DAS_ATRASADAS`, no painel): a mesma pessoa tinha um número
numa tela e outro na outra.

- **Só a régua muda**: 2 dias de calendário, no fuso do escritório. A lista de
  argumentos, as chaves e os recortes são os do 012;
- **a resposta diz a régua** (`dias_atrasada`), e o rótulo da tela sai dela
  ("Há +2 dias", a escrita do pedido). O banco sem o 051 não manda a chave, e
  a tela diz "Há +3 dias", que é o que aquele banco contou;
- **a conferência chama a função no papel de quem atende** (a regra 4), e
  pergunta a régua.

Medido em 05/11, só contando: 172 conversas com responsável esperavam há 3
dias ou mais, e 197 há 2 ou mais; sem responsável, 349 e 350.

### 052 — o prazo em horário de expediente

**O 029 mede o tempo até a primeira resposta no RELÓGIO.** O cliente que
escreve na sexta às 19h e é respondido na segunda às 8h05 entra com 61 horas.
Medido em 05/11, só contando, nos protocolos que o cliente abriu nos últimos
30 dias: a mediana no relógio era de 2 h 59 min, e boa parte dela é noite e
fim de semana. Por essa conta, quem chega às 8h e responde a fila da noite
parece a pessoa mais lenta da equipe.

| peça | o quê |
|---|---|
| `zorvin_prazo_dos_protocolos(ids, agora)` | para cada protocolo que o CLIENTE abriu: os minutos de EXPEDIENTE até a primeira ação da equipe e até a primeira resposta, e o prazo do departamento |
| `zorvin_relatorio_atendimentos` | a do 029, com a mesma lista de argumentos e as mesmas chaves, mais `prazo`, `antes.prazo`, `total.do_cliente`, a mediana e a média em expediente, `por_departamento`, `por_pessoa[].primeira_mediana_expediente`, `por_dia[].finalizados/no_prazo/prazo_julgados` e, em cada registro, o `prazo`, os `minutos_ate_acao` e o `limite` |

- **A mesma régua do aviso de espera (041)**: o expediente é o da aba "Fora do
  horário" (021, com os feriados), e o prazo é o da aba "Aviso de espera" (30
  minutos se ninguém mudou). O aviso toca quando um cliente passa do prazo, e
  o Painel conta quantos foram atendidos antes disso;
- **"primeira ação" é a primeira resposta OU o Finalizar**, o que vier antes:
  o "obrigado!" finalizado em 5 minutos foi atendido a tempo;
- **quatro desfechos**: no prazo; atrasado (agiram depois do prazo); sem ação
  fora do prazo; aguardando (ainda dentro dele). **No minuto em que chega ao
  prazo, já é fora dele** (`>=`), como o aviso;
- **uma conta só, feita de uma vez para todos**, e não um por um: medido em
  produção, um por um, 724 protocolos levavam 530 ms. **A conferência compara
  as duas escritas** (a de uma vez e a do 041), protocolo por protocolo, nos
  dados de verdade dos últimos 30 dias. Em 05/11, em produção, só lendo: 419
  protocolos, nenhuma diferença, 233 ms;
- **o prazo é da EQUIPE, e não de uma pessoa** — e é decisão. Quando ninguém
  agiu a tempo, quem finalmente responde não foi quem atrasou: quem pega a
  conversa esquecida levaria a culpa de um atraso que é de todos. Com uma
  pessoa escolhida, e para quem não administra, o prazo vem nulo;
- **o período anterior compara o total e o prazo**, e não a mediana: o período
  velho teve mais tempo para responder e finalizar os seus;
- **`security invoker`**, como o 029: cada um vê só as conversas que vê.

**A armadilha que a prova achou:** a contabilização chama a conta do prazo
dentro de um `with`, e o banco não lê o lado de um `join` cujo outro lado veio
vazio. Para quem não vê protocolo nenhum, a conta nem rodava, e uma conta
quebrada (a leitura dos feriados tirada de quem atende) passava na
conferência dizendo "sim". **A conferência chama a conta do prazo direto**, e
é isso que a pega.

Provas: seção 103 (o 051, 29 conferências) e seção 104 (o 052, 52), num
Postgres de verdade, com a herança da Supabase e a chave da Uazapi fechada em
`advogados`. A 104 confere as contas feitas à mão em 14 protocolos de outubro
(o feriado de 12/10, o fuso de Manaus, o departamento sem semana, o
departamento fechado), a borda do prazo, e as duas escritas da conta em 150
protocolos sorteados, com semente fixa.

**32 sabotagens: 30 pegas e 2 que vazam com razão**, rodadas em cópias e
lidas uma a uma:

- **o 051 (seção 103):** a régua de volta a 3 (16 reprovações); `>` no lugar
  de `>=`; os dias contados em UTC, e não no fuso; sem dizer a régua; a
  arquivada contando; o telefone desativado contando; o `to_jsonb` da linha do
  telefone (21: a chave da Uazapi derruba a conta de quem atende); quem atende
  vendo todos; sem tirar de `anon`; a conferência como dona do banco; sem a
  guarda do 008; a ordem pelo nome;
- **o 052 (seção 104):** `<=` no lugar de `<` (o de 30 minutos cravados
  virando "no prazo"); `>` no lugar de `>=` (a borda do aviso); sem os
  feriados; o fuso fixo; o departamento sem semana valendo zero; a ação só pela
  resposta; o protocolo da equipe com prazo; o prazo para uma pessoa; o prazo
  com poder de dono; sem tirar de `anon`; o "no prazo" do dia contando tudo; a
  conferência sem chamar a conta direto; a mediana "em expediente" medida no
  relógio; os registros sem o prazo; o período anterior sem o prazo; a
  conferência sem a guarda de exceção (um fuso estranho desfaria o script); o
  prazo padrão de 60; sem o teto dos 62 dias (10 de 150 protocolos sorteados
  divergem do aviso);
- **as duas que vazam, e por quê:**
  - tirar o `grant` a quem entrou: o `create or replace` guarda as permissões
    da função do 012, e numa função nova a herança da Supabase dá a quem
    entrou. O `grant` é a segunda guarda, para um banco sem a herança;
  - a conferência sem perguntar a régua: com o script certo, a função que ele
    acabou de criar sempre responde 2. A pergunta existe para pegar o script
    editado, e pega: com a régua de volta a 3, ela diz `false` (a sabotagem
    da régua reprova ali).

**Faltavam duas conferências, e as duas eram da prova:**

- **a borda do prazo não tinha cena**, e foi achada ao montar a lista de
  sabotagens, antes da rodada: o cliente que chega exatamente ao prazo (30 de
  30 minutos) já é "sem ação", como no aviso. Entrou na 104g;
- **a ordem pelo nome passava**, e foi a rodada que mostrou: na cena, a ordem
  alfabética (Ana, Bia, Rodrigo) coincidia com a das atrasadas. Entrou o Aldo,
  que vem antes no alfabeto e não tem nenhuma atrasada, e as 14 sabotagens do
  051 foram rodadas de novo sobre a cena nova.

## A jornada da equipe, no Painel de números (script 085, 07/12)

Pedido do Rodrigo: *"Sobre o novo relatório, eu preciso dos dados em tempo
real, e poder fazer filtros de datas específicas, departamentos, telefones,
usuários, etc."* O relatório da jornada (o que cada pessoa fez a cada 30
minutos, 06/12) saía só no PDF da noite. Agora ele é uma seção do Painel de
números, ao vivo, com a barra de filtros da tela (ver o CLAUDE.md do painel).

`sql/automaticos/085-a-jornada-da-equipe.sql` cria
`zorvin_relatorio_jornada(p_desde, p_ate, p_quem, p_fuso, p_telefone,
p_departamento)`, que devolve `{ so_meu, desde, ate, pessoas: [...] }`. Cada
pessoa com alguma ação no período:

| chave | o quê |
|---|---|
| `dias`, `conv`, `msgs`, `fin` | dias trabalhados, conversas diferentes, mensagens e finalizações no período |
| `ativo`, `pausa` | o tempo ativo (a soma dos intervalos de até 30 minutos entre duas ações seguidas do mesmo dia) e a maior pausa, em minutos |
| `prim`, `ult` | a hora média da primeira e da última ação, em minutos do dia |
| `slots` | cada meia hora do dia (`hora*2 + minuto/30`): `[mensagens, conversas, finalizações]`, somadas no período |
| `por_dia` | um dia por linha, com as horas em `HH:MI` |
| `media` | a média da própria pessoa nos 30 dias antes do primeiro dia do período, por dia trabalhado, com a de cada meia hora; nula sem dias antes |

- **"Ação" é a régua do relatório diário**: a mensagem que a pessoa mandou
  (sem as automáticas) e o clique em Finalizar (o "Já tratei" não desfeito,
  sem repetir o clique de vários assuntos);
- **as réguas dos outros números do Painel**: quem não administra recebe só a
  si mesmo (o recorte é feito aqui), `security invoker` (cada um conta só as
  conversas que vê), a conversa arquivada não conta (057), e de `advogados` só
  `departamento_id`, pelo nome (a régua do 012). **Por isso o Painel pode
  diferir um pouco do PDF da noite**, que conta também as arquivadas;
- **o período tem teto de 400 dias**; o dia é o do fuso de quem olha;
- **a conferência chama a função no papel de quem atende** (a régua 4).

**A ponte não faz nada com isso**: é banco e painel.

Prova: seção 166, num Postgres de verdade (22 conferências), com as contas de
um dia feitas à mão (a conversa arquivada, a mensagem automática, o clique
repetido e o desfeito de fora), a média, dois dias, os três filtros, quem
atende (só a si mesma, e só nas conversas que vê) e rodar de novo. **5
sabotagens e 5 pegas**: sem o filtro da arquivada (7 reprovações), o tempo
ativo com intervalos de 300 minutos, sem o recorte de quem atende (3), a média
das meias horas contando o próprio período, e `security definer`.

### A comparação com o período anterior (script 086, 07/12)

Pedido do Rodrigo: *"A média não deve ser dos últimos 30 dias, tem que ser
proporcional com os dias que estão filtrados … se eu filtrar pelo mês de
novembro, deve ter comparação com o mês de outubro."* O 086 troca a janela da
`media` (era 30 dias antes) pelo período anterior, no fuso de quem olha: o
período que começa no dia 1º compara com os mesmos meses antes (novembro →
outubro; de 1º a 7/12 → de 1º a 7/11); com menos de 7 dias, os mesmos dias da
semana anterior; com 7 ou mais, os mesmos tantos dias logo antes. A resposta
ganha `media_desde` e `media_ate` (datas inclusivas). O resto é o 085, e **o
086 é a versão de referência da função** (regra 5). A conferência confere a
regra nas três formas.

Prova: seção 167, dentro da 166 (um dia, novembro, sete dias, o mês até um
dia, quem atende e rodar de novo).

## As ligações ficam registradas (script 087, 07/12)

Pedido do Rodrigo, depois de a Nvoip não servir para isso (um usuário só, e
sem o nome do cliente): *"Preciso controlar isso por dentro do Zorvin mesmo,
para ter um relatório por usuário e ter no histórico do cliente, igual o
WhatsApp Web tem."* Quem liga é o navegador de quem atende (JsSIP, pela
Nvoip), e é ele que registra. **A ponte não faz nada com isso**: é banco e
painel (ver "As ligações ficam registradas" no CLAUDE.md do painel).

`sql/automaticos/087-as-ligacoes-ficam-registradas.sql`:

| peça | o quê |
|---|---|
| `zorvin_ligacoes` | uma linha por ligação: a direção (`saida` ou `entrada`), o número, a conversa e o contato (quando saiu de uma), o telefone da conversa (`advogado_id`), quando começou, foi atendida e terminou, o desfecho, o código SIP e o motivo |
| o gatilho | escreve `quem` (sempre quem entrou), a `duracao_s` (do atendimento ao fim) e o desfecho de quem terminou sem dizer |
| as regras | grava quem entrou, como ela mesma; muda só a própria linha, e só o fim; lê quem administra tudo, e quem atende as próprias e as das conversas que vê; ninguém apaga; quem não entrou não alcança nada |
| `zorvin_relatorio_ligacoes(p_desde, p_ate, p_quem, p_fuso, p_telefone, p_departamento)` | as somas do período (feitas, recebidas, atendidas, não atendidas, o tempo, a média e a mediana das atendidas), o período anterior do mesmo tamanho, por dia e por pessoa. Quem não administra recebe só a si mesmo. `security invoker` |

- **"não atendida" são três desfechos**: `nao_atendida`, `ocupado` e
  `recusada`;
- **a conferência chama o relatório no papel de quem atende** (a régua 4).

Prova: seção 168, num Postgres de verdade: o banco limpo; o gatilho (quem, a
duração, o desfecho); quem atende gravando só como ela mesma, sem reescrever
quem ligou e sem apagar; quem não entrou sem alcançar nada; e o relatório (as
contas de um dia feitas à mão, o período anterior, por dia, por pessoa, os
filtros e o recorte de quem atende).

## A conversa arquivada fica finalizada, e fora dos números (script 057, 06/11)

Pedido do Rodrigo: *"Todas as conversas 'Arquivadas' não devem ser
contabilizada nos números do Painel, e sempre que alguma conversa que está
arquivada enviar mensagem nova, não deve abrir protocolo, as conversas
arquivadas precisam se manter finalizadas. Isso porque as conversas
arquivadas costumam ser, na grande maioria das vezes, propagandas."*

**Medido em 06/11, só contando:** 31 conversas arquivadas, 12 delas fora de
"Finalizados" ou na fila de espera, e 11 protocolos abertos em arquivadas. Nos
30 dias anteriores, 25 dos 562 protocolos abertos, 62 mensagens e 42 cliques
de "Já tratei" eram de conversas arquivadas, e 22 dos 1.693 cartões do funil
eram de clientes que só têm conversa arquivada no funil deles.

`sql/automaticos/057-a-arquivada-fica-finalizada.sql`:

| o caso | antes | agora |
|---|---|---|
| a mensagem do cliente numa arquivada | entrava, e abria um protocolo novo (028) e a conversa na fila de espera | entra, sem protocolo novo e fora da fila: a conversa continua finalizada |
| a mensagem da equipe numa arquivada | podia tirar a conversa de "Novos" | igual: nada muda na aba |
| arquivar (de não arquivada para arquivada) | a aba ficava como estava | **finaliza**: o atendimento de agora fecha em nome de quem arquivou, e a conversa sai da fila. **Sem "Já tratei"**: arquivar não é tratar |
| desarquivar | — | a conversa continua finalizada, e a próxima mensagem do cliente abre o protocolo novo |
| o Reabrir numa arquivada | abria | recusado (42501): *"Esta conversa está arquivada: desarquive antes de reabrir."* |
| o "Já tratei" desfeito numa arquivada | reabria o atendimento | sai do relatório, e a conversa continua finalizada |
| a instalação | — | finaliza as arquivadas de hoje, com o atendimento fechado **sem ninguém** (o banco não sabe quem arquivou); em toda rodada, porque rodar de novo só acha o que ficou fora da regra |

**Arquivada é o estado de agora**, e não o de quando a mensagem chegou: quem
desarquiva traz a conversa de volta aos números.

**Os números do Painel deixam a arquivada de fora:**

| onde | como |
|---|---|
| o resumo de mensagens (`painel_dashboard`, `painel_numeros`) | a vista `painel_mensagens` ganhou um `where`, com as mesmas colunas (conferido contra a de produção) |
| os protocolos (`zorvin_relatorio_atendimentos`, 052) | o protocolo de uma arquivada sai do total, dos tempos, do prazo e da planilha |
| o "Já tratei" (`zorvin_relatorio_tratados`) | o clique numa arquivada sai |
| o funil (`zorvin_relatorio_funil`, 043) | o cliente sai só quando **todas** as conversas dele naquele funil estão arquivadas: o cliente com outra conversa no funil continua contando |
| o Quazar à noite (`zorvin_quazar_noturno_pendentes`, 055) | não escreve para a arquivada |

**A carteira por responsável (051) e o aviso de espera (041) já deixavam a
arquivada de fora**, e não mudaram.

**O `zorvin_relatorio_tratados` de produção não é o do 010**: foi colado à mão
depois, com outro texto. O 057 parte do de produção, transcrito e conferido
pela impressão digital do corpo, e não do arquivo.

**A mensagem pronta fora do horário (021/022) continua saindo para a
arquivada, e é decisão**: o pedido foi sobre os números e o protocolo, e a
resposta automática é o que o cliente lê. Calá-la para as arquivadas é um
pedido à parte.

**Como cada peça sabe que é arquivada:**

- **o gatilho da mensagem** (`zorvin_situacao_da_mensagem`) e o da espera
  (`zorvin_marcar_espera`) olham `conversas.arquivada` antes de tudo;
- **as contas do zero** (`zorvin_recontar_situacao`, `zorvin_recontar_espera`,
  que a junção da ponte e a importação chamam) também: recontada, a arquivada
  continua finalizada, fora da fila, e sem protocolo novo pelo que o cliente
  escreveu;
- **`zorvin_situacao_fora_da_regra`** tem a régua da arquivada (finalizada,
  fora da fila e com o atendimento fechado), e é por ela que a instalação acha
  o que finalizar;
- **o gatilho novo** (`zorvin_arquivada_fica_finalizada`, `before update of
  arquivada`) é `security definer`: quem atende arquiva pela tela, e não
  alcança `zorvin_atendimentos`. Ele dispara sem passar pela guarda do 028
  (a guarda vale para quem MENCIONA `situacao`), e falhando, a conversa
  arquiva assim mesmo, com um aviso no log do banco.

**As versões de referência** (regra 5 do LEIA-ME) de `zorvin_marcar_espera`,
`zorvin_recontar_espera`, `zorvin_situacao_da_mensagem`,
`zorvin_recontar_situacao`, `zorvin_situacao_fora_da_regra`,
`zorvin_situacao_desfeita`, `zorvin_situacao_guardada`,
`zorvin_relatorio_atendimentos`, `zorvin_relatorio_tratados`,
`zorvin_relatorio_funil` e `zorvin_quazar_noturno_pendentes` passam a ser as
do 057. Cada uma é a do script anterior, com a régua da arquivada e nada mais.

**Um efeito, dito ao Rodrigo:** o cliente que escreveu enquanto a conversa
estava arquivada não abre protocolo quando ela é desarquivada; abre na
mensagem seguinte. Até lá, a conversa fica em "Finalizados".

**A ponte não mudou**: é banco e painel. O painel não precisa de nada: a aba e
os números vêm do banco.

Prova: seção 114, 38 conferências, num Postgres de verdade, com o Zorvin
montado pelos próprios scripts (004 a 055 e o painel de agosto): as guardas
(o banco limpo e o banco sem o 028), a instalação, a mensagem do cliente e da
equipe numa arquivada (e o contraste da finalizada que não está arquivada), as
contas do zero, arquivar pela tela como quem atende, desarquivar, o Reabrir,
o clique desfeito, os cinco números (a mesma conversa contada e depois
arquivada), o Quazar à noite, rodar de novo e a conferência que diz NÃO quando
um número quebra para quem atende.

**24 sabotagens, 23 pegas e uma que vaza com razão**, todas rodadas em cópias
e lidas uma a uma (e a cópia de controle passou inteira):

- a ponte de antes, sem o 057 (27 reprovações);
- **a mensagem e a espera:** o gatilho da mensagem sem a guarda; o da espera
  sem a guarda; a espera do zero contando a arquivada; a situação do zero
  abrindo protocolo; a situação do zero sem fechar o atendimento;
- **a régua:** "fora da regra" sem a arquivada; a instalação sem finalizar as
  de hoje; o clique desfeito reabrindo; o Reabrir sem recusa;
- **os números:** a contabilização, o "Já tratei", o funil e o Quazar com a
  arquivada; o funil tirando quem tem qualquer conversa arquivada; a vista do
  painel sem o `where`;
- **arquivar:** sem quem arquivou; como invoker; sem tirar da fila; sem o
  gatilho;
- **o script:** a conferência como dona do banco; a tabela da conferência
  depois da guarda; sem a guarda do 028;
- **e a que vaza:** o gatilho disparando também quando a conversa já estava
  arquivada. Numa arquivada não há atendimento aberto nem aba fora de
  "Finalizados" (é a regra), e a conta dá o mesmo: a pergunta é a segunda
  guarda, e poupa o trabalho — a régua de 25/09.

**A primeira rodada achou três defeitos da PROVA, e não do script:** as cenas
da mensagem nova usavam horas de alguns minutos atrás, antes da finalização da
instalação, e a régua do 028 (*a mensagem com data de antes da finalização não
reabre*) já as segurava sem o 057. Três sabotagens vazaram por isso. Hoje as
mensagens vêm depois, e entraram as contas do zero, que nenhuma cena chamava.
E a sabotagem da guarda do 028 desligava só metade da condição — a lição do
044, outra vez. A rodada foi refeita inteira sobre a prova final.

## Quem não entrou não alcança nada (script 032, 22/10)

Pedido do Rodrigo, depois de ler comigo os avisos de segurança da Supabase:
fechar as funções que até quem não entrou no Zorvin consegue chamar.
`sql/automaticos/032-quem-nao-entrou-nao-alcanca-nada.sql`.

**Medido no banco do escritório, só lendo:**

| | |
|---|---|
| funções com poder de dono (`security definer`) que `anon` chamava | **13** |
| delas, as que fazem alguma coisa quando chamadas pelo nome | 6 — criar um protocolo (`zorvin_atendimento_abre`), gastar um número (`zorvin_proximo_protocolo`), refazer a aba de uma conversa, ler as datas dos atendimentos |
| tabelas abertas para `anon` (ler, gravar, alterar, apagar, esvaziar) | **15**, todas criadas pelos scripts desta pasta |
| política que deixasse `anon` passar | nenhuma — por isso nada vazou |

**A causa das duas é a herança**, a armadilha nº 5 de volta: tudo o que o
`postgres` cria em `public` nasce para `anon`. O arquivo de 09/26 que a
fechava não está valendo, e não dá para saber se não rodou ou se foi
desfeito. **E o 001 já tinha tentado**, só para a função dele: `revoke all …
from public`, com o comentário "ninguém recebe de volta" — e `anon` continuava
lá, porque a Supabase dá a `anon` PELO NOME, e não por `public`.

**O que o 032 faz:**

1. `anon` sai de toda tabela e sequência de `public`;
2. nenhuma função com poder de dono fica para `anon` nem para `public` — e a
   que estava liberada só por `public` é **devolvida** a `authenticated` e
   `service_role` na mesma passada (a régua da armadilha nº 5);
3. as 13 **internas** saem também de `authenticated`: só gatilhos e outras
   funções de dono as chamam. Conferido no banco antes de escrever (`prosrc`
   e `pg_policies`): nenhuma é chamada pelo painel, por política, ou por
   função que roda no papel de quem atende. A ponte continua chamando
   `zorvin_recontar_situacao`;
4. a herança fecha, para o que vier depois.

**Gatilho dispara sem permissão de executar.** O Postgres confere o EXECUTE
ao CRIAR o gatilho, e não ao disparar — por isso tirar as funções de gatilho
de quem atende não muda nada na tela. A prova confere disparando cada um no
papel de quem atende.

**A armadilha que a conferência pegou, na primeira escrita:** tirar `public`
da herança com `in schema public` **não faz nada**. O Postgres dá EXECUTE a
`public` em toda função nova por conta própria, e a herança de um esquema só
ACRESCENTA ao que a geral dá. A função de mentira da conferência continuou
nascendo executável por `anon`. Hoje o `public` sai pela herança geral do
`postgres` (sem `in schema`); `anon` sai pela do esquema, que é onde a
Supabase o pôs.

**A conferência cria uma tabela e uma função de mentira**, dentro da
transação do script, e pergunta quem as alcança — a diferença entre "a regra
diz que não deveria" e "não acontece". E **lê as conversas e chama as funções
do painel no papel de quem atende** (a régua do 012): fechar demais é o outro
jeito de errar isto, e esse aparece na tela de todo mundo.

Prova: seção 73, num Postgres de verdade que imita a herança da Supabase, com
o defeito conferido ANTES do 032 (sem isso a prova aprovaria um banco que
nunca esteve aberto). 48 conferências, **10 sabotagens e 10 pegas**, todas
limpas, rodadas em cópias e lidas uma a uma:

- sem tirar as tabelas;
- sem tirar as sequências;
- as internas ficando para quem entrou;
- tirar `public` sem devolver (o aviso de que algo parou cai para quem atende);
- as internas saindo também da ponte;
- a herança de `public` só no esquema (o engano da primeira escrita);
- sem fechar a herança das tabelas;
- fechar demais: tudo de quem entrou (a leitura das conversas cai);
- só as internas, sem olhar as outras de dono;
- `anon` tirada só das de dono.

**Quatro sabotagens estouraram na primeira rodada**, sem placar: a prova
garante que a ponte passa por cima da regra de acesso (`alter role
service_role bypassrls`), e três cópias fazendo isso ao mesmo tempo se
derrubaram com *"tuple concurrently updated"* — a lição da seção 51. Hoje a
prova só mexe no papel quando falta.

## As mensagens rápidas com anexo (script 034, 23/10)

Pedido do Rodrigo: *"Para as mensagens rápidas, precisa ser possível incluir
vídeos."* `sql/automaticos/034-as-mensagens-rapidas-com-anexo.sql` acrescenta
quatro colunas opcionais a `mensagens_rapidas`: `midia_url`, `midia_tipo`,
`midia_mime` e `midia_nome`. A rápida de sempre continua sendo só texto.

**O arquivo sobe uma vez, ao salvar a rápida**, para `anexos/rapidas/…`.
Usar a rápida põe na fila esse mesmo endereço. Não sobe de novo a cada uso,
pela conta de banda de 21/08 (armadilha nº 6). **A ponte não muda nada**: o
item da fila com `midia_url` sai por `/send/media` como qualquer anexo,
inclusive o segundo caminho em base64.

**Duas regras no banco:**

- o tipo é um dos quatro que a fila conhece (`video`, `imagem`, `documento`,
  `audio`). Um tipo desconhecido viraria uma mensagem que nunca sai;
- endereço e tipo andam juntos. O painel decide pelo tipo como desenhar e como
  mandar, e um endereço sem tipo é uma rápida que ninguém sabe se tem anexo.

**Nenhuma política nova.** Medido no banco do escritório em 23/10:
`rapidas_tudo` vale para quem entrou, em todas as linhas, e a permissão de
`mensagens_rapidas` é da tabela inteira, sem coluna fechada. A conferência
confere as duas coisas no papel de quem atende. **O texto continua `not null`**,
e a rápida só com o vídeo grava `texto = ''`.

**O número era 033 até a hora de enviar.** Outra sessão mesclou antes a
PR #201 (as etiquetas no Controle de atendimento) com o script 033 e a seção
74, e este virou o 034 e a seção 75, sem mudar nada por dentro. **O número
de um script só fica reservado quando chega à `main`.** Antes de abrir a PR,
confira o último número da pasta na `main` mais recente.

Prova: seção 75, num Postgres de verdade, com a tabela como ela é no
escritório: 25 conferências, **9 sabotagens e 9 pegas**, todas limpas, rodadas
em cópias e lidas uma a uma:

- sem a regra do tipo;
- sem a regra que junta endereço e tipo;
- a regra criada sem `if not exists` (a segunda rodada estoura);
- a coluna criada sem `if not exists`;
- sem a guarda do banco limpo;
- o tipo `audio` fora da lista;
- a regra que junta só de um lado;
- o script tirando de quem atende a permissão de gravar;
- uma coluna a menos.

## As notas internas com anexo (script 053, 05/11)

Pedido do Rodrigo: *"Nas notas internas precisa ter a possibilidade de anexar
documentos."* Até aqui a nota interna era só texto: o comprovante que o
cliente mandou por e-mail, o print do sistema do banco, o contrato conferido
não tinham onde ficar na conversa sem ir para o cliente.

`sql/automaticos/053-as-notas-com-anexo.sql` acrescenta quatro colunas
opcionais a `notas` (`midia_url`, `midia_tipo`, `midia_mime`, `midia_nome`) e
as duas regras do 034: o tipo é um dos quatro que o painel desenha, e
endereço e tipo andam juntos. **O texto continua obrigatório na coluna, e
pode ser vazio**: a nota que é só o documento grava `texto = ''`. Uma regra
"texto ou anexo" recusaria alguma nota antiga vazia, e o script pararia ali.

**Nenhuma política nova.** Medido no banco do escritório em 05/11: as quatro
políticas de `notas` são de quem entrou, em todas as linhas, e a permissão é
da tabela inteira. A conferência confere isso no papel de quem atende, e
também que `notas` continua no tempo real, que é por onde os colegas veem a
nota com o documento.

**O arquivo nunca passa pela fila de envio.** Ele sobe do painel para o
depósito (`anexos/notas/…`) e fica na nota. A nota não vai ao WhatsApp, e o
anexo dela também não.

### O que a ponte faz com o anexo

| onde | o quê |
|---|---|
| a nota que sobe para a ficha do Vantoro (`/vantoro/cliente/:id/nota`) | ganha uma linha no fim: *"📎 Anexo no Zorvin: <nome>"*. O documento fica no Zorvin; sem a linha, quem lê a ficha não saberia que ele existe, e a nota que é só o documento subiria vazia |
| o retroativo (`subirNotas`) | a mesma linha |
| a nota que o Vantoro devolve (`/vantoro/nota-mudou`) | a linha sai antes de gravar. No Zorvin o anexo é desenhado pela nota, e a linha no texto o diria duas vezes e voltaria dobrada na subida seguinte |
| o resumo e o funil pela IA | o anexo é dito como nas mensagens (*"[documento: Procuração.pdf]"*, *"[foto: print.png]"*), e a nota que é só o documento entra |

- **A linha sai da nota gravada, e não do que o navegador disser.** A ponte
  lê a nota pelo id, **como quem pediu** (`bancoComo`): o id vem do
  navegador, e com a chave da ponte qualquer pessoa logada poria na ficha o
  nome do anexo de uma nota que não enxerga.
- **Ela pede a nota inteira (`*`)**, e não as colunas pelo nome: num banco sem
  o 053, pedir `midia_url` daria 42703. A volta do Vantoro também passou a
  ler a nota inteira, pelo mesmo motivo.
- **Sem conseguir ler a nota, ela sobe assim mesmo**, sem a linha, e o log
  diz. Uma nota que não sobe por causa da linha do anexo é pior do que a
  linha faltando.
- **Só a linha do FIM sai na volta**, e só da nota que tem anexo. O espaço e
  a quebra de linha que o Vantoro deixar no fim não contam. Uma linha igual
  no meio do texto foi escrita por alguém, e fica.

**A ponte não sobe o arquivo ao Vantoro**, e é decisão: a ficha recebe o
nome, e o documento fica num lugar só. Subir o arquivo pediria uma rota de
documento do lado de lá para cada nota, e dois lugares para manter.

A tela está no CLAUDE.md do painel ("As notas internas com anexo").

Provas: seção 106 (o 053 num Postgres de verdade, com a tabela como ela é no
escritório, 24 conferências) e seção 107 (a ponte, 23).

**29 sabotagens e 29 pegas**, rodadas em cópias e lidas uma a uma:

- a ponte de antes inteira (12 reprovações);
- **o 053:** sem a regra do tipo; sem a regra que junta endereço e tipo; a
  regra que junta só de um lado; a coluna criada sem `if not exists`; a regra
  criada sem a guarda (a segunda rodada estoura); o tipo `audio` fora da
  lista; uma coluna a menos; o script tirando de quem atende a permissão de
  gravar (14); sem a guarda do banco limpo; a tabela da conferência depois da
  guarda; a conferência sem olhar o tempo real;
- **a ficha:** sem a linha do anexo; a nota que é só o documento subindo
  vazia; o anexo dito pelo navegador; a nota lida com a chave da ponte; a nota
  lida pelas colunas do anexo (num banco sem o 053, 42703); a leitura que
  falha derrubando a subida; o retroativo sem a linha;
- **a volta:** sem tirar a linha; tirando a linha também da nota sem anexo;
  tirando a linha que não é a última; sem relevar o espaço do fim; lendo só
  as três colunas de antes;
- **a IA:** sem o anexo da nota; a foto dita como documento; o resumo e o
  funil sem a nota que é só o documento; a nota apagada voltando.

**Duas vazaram na primeira rodada, e nenhuma era defeito da ponte:**

- **a volta lendo só as três colunas de antes passava porque a bancada
  mentia por omissão.** O Supabase de mentira devolvia a linha INTEIRA de
  `notas`, qualquer que fosse a coluna pedida: a ponte que pedia
  `id, texto, processo_id` recebia o anexo assim mesmo, e nunca no banco de
  verdade. Hoje `notas` está em `COM_PROJECAO`, e a bancada devolve só o que
  foi pedido. A mesma sabotagem é pega por duas conferências da 107d;
- **a nota apagada voltando para a IA passava pelas seções 106 e 107**, que
  são as que a rodada roda, porque o filtro é o mesmo de antes do anexo. Na
  suíte inteira ela é pega pelas seções 87 (o resumo) e 92 (o funil), com
  quatro reprovações.

**E a suíte inteira da sabotagem 29 achou uma conferência minha de antes, da
seção 102**, que lia o log no instante em que a nota era gravada. A ponte
escreve a linha do log DEPOIS da gravação, e o que ela escreve chega à prova
um instante depois. Com a máquina ocupada, *"e o log diz"* reprovou sem
defeito nenhum. Hoje as duas conferências desse feitio esperam a linha (até 5
segundos), e continuam reprovando se ela não vier. **Espere a ÚLTIMA coisa
que o código faz, e não a primeira** — a régua de 26/10, outra vez.

## O advogado na audiência responde pela conversa do aviso (script 056, 06/11)

Pedido de 06/11, pelo Vantoro: *"Na tela de Audiências quando o usuário
cadastra uma nova audiência, ele também informa quem será o advogado na
audiência. Esse advogado na audiência, após ser enviada a mensagem de aviso
pelo Zorvin, essa conversa no Zorvin deve ter o advogado na audiência como
responsável da conversa."* E: *"O usuário do Vantoro é o mesmo usuário do
Zorvin"* — o login é o mesmo nos dois (ex.: `willian.jones`).

**O Vantoro diz QUEM.** Cada aviso de `/avisos/pendentes` traz
`responsavel_da_conversa: { login, nome }`: o login do advogado na audiência
(o ligado ao cadastro do advogado, ou a conta ativa com o mesmo nome
completo). Vazio quando não há quem: sem advogado, o Correspondente, nome
sem conta.

**A ponte guarda e, quando sai, passa.** O login entra no item da fila
(`fila_envio.responsavel_login`). Quando a mensagem SAI — nos dois pontos
que confirmam o aviso no Vantoro (o envio e o eco) —, a ponte chama
`zorvin_aviso_passa_ao_advogado(conversa, login)`. O aviso que a Uazapi
recusou não passa a conversa a ninguém.

**A regra mora no banco** (`sql/automaticos/056-…`). A função acha a pessoa
pelo login, sem olhar caixa nem espaço, e a põe como responsável, com
`responsavel_por` nulo (foi o sistema, como na distribuição do 023) e
`responsavel_em` agora. **Troca quem estava**: o pedido é que o advogado da
audiência seja o responsável. Não passa — e diz o motivo, que vai para o log
em português — sem login, com login que o Zorvin não tem ou que duas contas
têm, a quem saiu, e **a quem não vê a linha da conversa**
(`zorvin_ve_o_telefone`): dar a conversa a quem não consegue abri-la seria o
cliente sem ninguém, com cara de ter dono. Só a ponte alcança a função.

**Nada disto segura o aviso.** Num banco sem o 056, o item entra sem o login
(a coluna recusada vira uma segunda tentativa sem ela) e a função que não
existe é avisada uma vez no log; a mensagem sai e o Vantoro é confirmado
como sempre.

Provas: seção 112 (o 056 num Postgres de verdade, com o 008 e o 023
aplicados pelos próprios arquivos) e seção 113 (a ponte, pela porta de
verdade).

## O que não entrava no histórico (26/10)

Pedido do Rodrigo: *"Veja também se todos os históricos de conversas estão
presentes, se não existem erros referente a isso."* Cruzando a caixa de entrada
com `mensagens` (só números, nomes de campos e horas; o texto das mensagens de
cliente não foi lido), três defeitos, os três daqui:

| o que | quantas, desde setembro | por quê |
|---|---|---|
| mensagem com botões, resposta a um modelo, convite de grupo | 27 recebidas | o texto mora em `content`, e o webhook as descartava como "evento sem texto" |
| a mensagem que a equipe mandou e que saiu DEPOIS do nosso prazo | 9 enviadas | o item virava erro, e o eco que provava a entrega era jogado fora |
| a limpeza da caixa de entrada | — | nunca rodava; quando rodou, de surpresa, levou a cópia das 34 acima que não existiam em `mensagens` |

O resto bate: os 402 eventos de reação, os 103 avisos de álbum, as 140 respostas
automáticas (que moram no registro do 021, de propósito) e as 299 edições não
são mensagens novas, e não faltam.

### As três mensagens que sumiam

`textoDoQueNaoEAnexo` ganhou três desvios, com os nomes de campo MEDIDOS no
evento cru (e `m.text` vazio nas 27):

| messageType | quantas | a bolha |
|---|---|---|
| `ButtonsMessage` | 21, de 7 conversas | o `contentText` e, embaixo, `Opções: “Pagar agora” · “Falar com atendente”` (os `buttons[].buttonText.displayText`) |
| `TemplateButtonReplyMessage` | 5 (2 nossas) | o `selectedDisplayText`, a palavra que a pessoa tocou — como a resposta de botão que já existia |
| `GroupInviteMessage` | 1 (nossa) | `👥 Convite para o grupo “…”` e a `caption` |

- **A resposta a um modelo vem ANTES do desvio do modelo**, e era por isso que
  se perdia: o nome contém "template", caía ali, e `textoDoModelo` não achava
  corpo de modelo nenhum — não há: é uma resposta.
- **O convite não leva link.** O `inviteCode` desta mensagem é o do convite que
  expira, e não o código de um `chat.whatsapp.com`; escrever o link seria
  inventar um endereço.
- **O botão sem texto diz quem tocou** (`fraseDoBotaoSemTexto`): 2 das 5
  respostas a modelo eram do celular do escritório, e "o contato respondeu"
  diria o contrário.
- **Os três deixam de ser "tipo desconhecido"** (`button`, `template`,
  `invite`) — o alerta de 800 caracteres a cada um seria ruído.

### Os botões dos modelos (10/12)

Relato do Rodrigo, com a foto de uma conversa: uma empresa mandou avisos com
botões, e no Zorvin só o texto aparecia. **Medido no evento cru (só os nomes
dos campos):** eram `TemplateMessage`, com os botões em
`content.hydratedTemplate.hydratedButtons[].HydratedButton.QuickReplyButton.displayText`
(e, numa mensagem de 26/11, `NativeFlowMessage`, com
`content.InteractiveMessage.NativeFlowMessage.buttons[].buttonParamsJSON`).
`textoDoModelo` lia o corpo e ignorava os botões.

Hoje `botoesDoModelo` lê os dois formatos, e a bolha leva a linha de sempre
(`comAsOpcoes`): `Opções: “Vou estar” · “Não poderei”`. O botão de link e o
de ligar levam o endereço ou o número entre parênteses: aqui ninguém toca
neles, e sem isso quem atende não saberia para onde o botão levava. O
`buttonParamsJSON` quebrado é ignorado. Prova: seção 77, cena 77a-bis.

### O eco do envio que "falhou"

O eco (`wasSentByApi`) era ignorado sem pergunta: o envio grava a linha com o id
que a Uazapi devolve, e o eco seria repetição. Mas quando a resposta da Uazapi
se perde, o envio nunca soube o id — e o eco é a única notícia de que a
mensagem saiu. Medido nas 9:

- **seis acabaram em tempo limite** e saíram 56 a 104 segundos depois de o item
  entrar na fila. Três foram reenviadas (o cliente recebeu duas vezes) e três
  dispensadas (o cliente recebeu, a conversa não mostra);
- **três saíram na primeira tentativa E na segunda** (`tentativas` = 2): a
  conversa só mostra a segunda.

Agora `conferirEcoDoEnvio` pergunta antes de ignorar. **O eco cujo id não está
na conversa procura o item da fila que o mandou**: a mesma conversa, o mesmo
tipo, o mesmo texto, e o eco até 30 minutos depois de o item sair (a última
tentativa, a criação ou a hora marcada da agendada, qualquer uma). Achando:

| o item | o que acontece |
|---|---|
| erro, dispensado, ou pendente já tentado (esperando a próxima tentativa) | vira `enviada`, a mensagem entra com o id e a hora do eco, e a nova tentativa não acontece |
| saindo agora (o pedido à Uazapi não voltou) | o eco fica **anotado** na memória; quando o envio desistir, confere a anotação antes de virar erro ou tentar de novo |
| enviado depois de mais de uma tentativa | ganha a linha da anterior: o cliente recebeu as duas, e a conversa passa a dizer isso |

**Quatro cuidados, e cada um tem cena na prova:**

- **o que está saindo vem primeiro**: "Reenviar" cria um item novo com o mesmo
  texto e dispensa o antigo; o eco que chega com o novo no ar é do novo;
- **o pendente nunca tentado não é dono de eco nenhum** (a agendada de amanhã
  com o mesmo texto);
- **a edição não é mensagem nova**: o eco dela aponta a original (`edited`);
- **a gravação confere o estado de onde sai** (`.eq('status', …)`): se a nova
  tentativa já começou, zero linhas, e nada é gravado.

**E o item confirmado é confirmado mesmo com o histórico recusando a linha.**
`confirmarPeloEco` responde três coisas, e não uma: `saiu` (o item virou
`enviada`), `entrou` (a linha entrou no histórico) e `falhou` (o banco recusou
uma das duas gravações). Na primeira escrita ela respondia só "entrou?", e eu
achei relendo o código antes do commit: com o histórico recusando a linha (uma
coluna que falta, uma restrição), o envio que desistia via "não confirmado" e
seguia para o caminho da falha — o item virava erro por cima do `enviada`, e
uma falha que insiste mandaria a mensagem de novo. Quem decide a desistência
é `saiu`. A recusa do histórico fica dita no log e em `erro_detalhe`, por
`gravarEnviadaNoHistorico`, como no envio de sempre.

**A mensagem que nasce do eco é igual à do envio**: a escrita é uma só,
`gravarEnviadaNoHistorico` — quem mandou, o id de quem mandou, o nome do
arquivo, a citação. O aviso de audiência que o Vantoro ouviu como falha é
confirmado.

**A frase do tempo limite manda esperar**: *"…a mensagem pode ter saído assim
mesmo. Espere um ou dois minutos: se ela saiu, esta bolha some e a mensagem
aparece como enviada. Só reenvie se continuar vermelha."* Era *"toque em
reenviar daqui a pouco"*, e foi essa frase que fez três clientes receberem duas
vezes.

**O que não se cobre:** a anotação mora na memória. Se a ponte cair entre o eco
e a desistência, ou se o eco for tratado pela outra ponte nos segundos de uma
publicação, o item fica como ficaria antes. E o item preso em `enviando` por
cinco minutos continua voltando para a fila sem perguntar pelo eco.

### A limpeza da caixa de entrada nunca rodava

`terminarOsPendentes` lia os pendentes e, sem nenhum, **voltava** — e a limpeza
de hora em hora morava depois dessa volta. Medido em 26/10: **64.713 eventos,
108 MB, o mais antigo de 08/09**, para uma limpeza de sete dias.

**Ela rodou uma vez, em 26/10 às 16h25** (`/rpc/limpar_eventos_recebidos` nos
registros do Supabase): uma foto que chegou às 16h24 ficou mais de um minuto
pendente, a volta seguinte passou dali, e a limpeza apagou 56 mil eventos de uma
vez — entre eles a cópia de 25 das 27 recebidas e das 9 enviadas, que o resgate
desta entrega ia devolver às conversas.

**E é provável que a demora da foto tenha sido culpa da medição.** Naquele
minuto rodavam aqui consultas pesadas na caixa de entrada (varrer os 64 mil
eventos com subconsultas, duas delas passaram de 60 segundos). Uma consulta de
leitura não trava ninguém, mas ocupa o banco — e o webhook que demora vira
pendente. **A régua que fica: medir em produção com consultas pequenas, uma
pergunta de cada vez. Uma consulta que passa de 60 segundos não é só lenta:
ela atrasa o webhook do escritório.**

Hoje a limpeza roda **de hora em hora, haja ou não pendente**, e **a primeira
espera uma hora depois de subir** — o resgate lê a caixa dois minutos depois da
subida, e o que ele procura é o que a limpeza apagaria. `CAIXA_LIMPEZA_MS` é
opcional, para a bancada. O aviso dos eventos que desistiram continua logo
depois da volta que os tentou.

~~**Ainda em aberto, e é decisão do Rodrigo:** sete dias é o prazo para resgatar
o que a ponte não souber ler. Trinta dariam mais folga (uns 40 mil eventos,
70 MB), e guardariam por mais tempo uma segunda cópia do que o cliente escreveu.~~
**Decidido em 27/10: trinta dias** — ver logo abaixo.

### A cópia passou a durar 30 dias (script 035, 27/10)

Decidido pelo Rodrigo em 27/10, depois de ler a conta em linguagem simples.
`sql/automaticos/035-a-caixa-de-entrada-guarda-30-dias.sql` recria
`limpar_eventos_recebidos()` com `interval '30 days'`. A razão: a cópia é o
único jeito de devolver às conversas uma mensagem que a ponte não soube ler, e
o defeito de 26/10 foi achado semanas depois. Com 7 dias, só 2 das 27 voltaram.

**O que custa, medido em 27/10:** a tabela vai de uns 10 mil para uns 40 mil
eventos. Ela já ocupa 108 MB no disco, porque o Postgres não devolve ao disco o
espaço da limpeza de 26/10 (guarda para reaproveitar), e o banco inteiro tem
208 MB. A segunda cópia do que os clientes escrevem fica guardada mais tempo; a
primeira, a conversa, já fica para sempre.

**O que não mudou, e a prova confere cada um:**

- os pendentes nunca saem;
- a conta é pelo `processado_em`: o evento que chegou há 35 dias e foi
  processado há 29 fica;
- poder de dono, `search_path` fixo e só para a ponte. `create or replace`
  guarda as permissões da função que já existe, e a que tivesse sumido nasceria
  com as da herança — por isso o script as diz de novo;
- a ponte chama do mesmo jeito: o `index.js` não mudou.

**A guarda é obrigatória aqui:** a função é `language sql`, e o Postgres
confere o corpo dela ao criar. Num banco sem `eventos_recebidos` (o da
51l-bis), o `create` estouraria.

Prova: seção 80, num Postgres de verdade, sobre o script de setembro que criou
a caixa, com o 035 por cima: 31 conferências, **12 sabotagens e 12 pegas**,
todas limpas, rodadas em cópias e lidas uma a uma:

- os 7 dias de sempre;
- apagar também os pendentes;
- a conta pela chegada, e não pelo processamento;
- sem o poder de dono;
- sem o `search_path`;
- sem tirar de `public`;
- sem tirar de `anon`, e sem tirar de `authenticated`;
- sem dar à ponte;
- sem a guarda do banco limpo;
- a tabela da conferência criada depois da guarda;
- e a conferência que diz "true" com os 7 dias de volta: quem pega é a conta
  dos eventos que ficam, e não a conferência.

**As de `anon` e `authenticated` só são pegas na cena com a herança da
Supabase.** No banco de prova as funções nascem para `public`, e tirar
`public` já bastaria; na Supabase os dois recebem pelo NOME (a armadilha nº 5).
Sem essa cena, as duas sabotagens vazariam.

### O resgate do histórico, uma vez só

Na subida, dois minutos depois (`RESGATE_DO_HISTORICO_MS`, opcional),
`resgatarOHistorico` devolve às conversas o que está na caixa e não entrou:

1. **as recebidas** dos três tipos, lidas com as MESMAS funções do webhook
   (`textoDoQueNaoEAnexo`, `extrairResposta`, `horarioDeQuemEnviou`), na conversa
   que o webhook criou antes de descartá-las. Nada de contato nem conversa novos:
   não achando, a conversa foi juntada ou apagada, e ele conta e segue;
2. **os ecos sem mensagem** que casam com um item da fila pela régua acima.
   Primeiro só o id, a marca de edição e o tipo de cada eco (caminho de JSON no
   `select`); o corpo inteiro só dos que faltam. As respostas automáticas saem
   antes, pelo registro do 021;
3. **a conversa volta ao lugar.** O gatilho do banco põe toda mensagem que entra
   como a última — prévia, hora e +1 nas não lidas. A resgatada mais velha que a
   última mensagem devolve a prévia e a hora de antes (só se ainda for o valor
   que o gatilho pôs: uma mensagem nova no meio vale); as não lidas voltam ao que
   eram, com a gravação conferindo o valor de agora; e a espera e a aba são
   recontadas (`zorvin_recontar_espera`, `zorvin_recontar_situacao`).

**Uma vez só, por causa do custo:** procurar um tipo dentro do JSON é ler a
caixa inteira — **1,2 segundo** no banco do escritório, com 64 mil eventos — e a
ponte sobe dezenas de vezes por dia. Terminado sem falha, a chave
`ponte:resgate-do-historico-26-10` em `zorvin_sementes` (o 027) diz que ele
rodou. **Sem a tabela, ele não roda**, e diz por quê: sem como lembrar, a
varredura seria de toda subida.

**A recusa do banco é falha, nas duas metades:** a recebida que o banco recusa,
e o eco cujo item virou `enviada` com a linha recusada pelo histórico. A chave
não é anotada, e a próxima subida confere de novo. Zero linhas na gravação do
item não é falha: alguém mexeu nele no meio (reenviou, ou o eco ao vivo chegou
antes), e não há o que resgatar.

**O que ele ainda tem para devolver:** depois da limpeza de 26/10, só 2 das 27
recebidas continuam na caixa (21/10 e 24/10), e nenhuma das 9 enviadas. A de
21/10 sai do prazo de sete dias em **28/10 às 08h17 (Brasília)**: publicada
depois disso, a ponte já não a encontra. As outras continuam no WhatsApp dos
aparelhos.

**O painel tem de estar no ar ANTES**: a guarda que não toca o aviso para
mensagem de mais de um dia mora nele (`ehHistoricoChegando`, PR do painel de
26/10). Com o painel de antes, cada recebida resgatada tocaria o som.

**E isto se encaixa com a resposta do cliente ao aviso (a #203, do mesmo
dia).** O aviso de audiência confirmado pelo eco vira `enviada`, com o
`enviado_em` do eco e a linha no histórico, e é por esse status e essa hora que
a rodada das respostas o encontra: o "ok" do cliente a um aviso que tinha dado
tempo limite passa a chegar ao Vantoro. E o que o resgate devolve tem a data de
quando foi escrito, fora das 48 horas que aquela rodada relê.

Prova: seção 77, **73 conferências**, com o gatilho do banco imitado na bancada
(`aoGravar`): sem a imitação, a devolução da prévia e das não lidas não teria o
que desfazer. A bancada aprendeu o caminho de JSON nos filtros e no `select`
(`valorDoCaminho`): sem isso, a leitura da caixa por tipo devolvia lista vazia, e
a prova mediria a bancada.

**26 sabotagens, 25 pegas e uma que vaza com razão**, todas rodadas em cópias e
lidas uma a uma:

- **os três tipos:** sem a mensagem com botões; a resposta a um modelo de volta
  ao desvio do modelo; sem o convite; o botão sem texto sempre "do contato"; as
  opções fora do texto;
- **o eco:** ignorado como antes (13 reprovações); a desistência sem a anotação;
  a desistência conferindo a linha, e não o item; sem a janela de tempo; sem dar
  a vez ao que está saindo; o pendente nunca tentado como dono do eco; a edição
  confirmando; a frase antiga do tempo limite;
- **o resgate:** sem devolver a conversa ao lugar; as não lidas que não voltam;
  sem recontar; sem anotar a chave; sem conferir a chave; sem os ecos; sem a
  guarda do que já está (a não lida sai a mais); a conversa que desce na lista;
  o convite sem o rótulo do celular; a recusa do eco sem contar como falha;
- **a limpeza:** de volta depois do "não há pendente"; a primeira na primeira
  volta;
- **e a que vaza:** o resgate sem filtrar as respostas automáticas. O eco de uma
  automática não acha item na fila (elas não passam por lá) e é pulado do mesmo
  jeito: o filtro é a segunda guarda, e poupa ler o corpo delas — a régua de
  25/09.

**Duas conferências minhas mediam antes da hora, e a rodada de sabotagens
mostrou.** "O resgate anota que rodou" reprovou em duas sabotagens que nem mexem
na chave: a cena acordava com a frase do registro, e a chave é gravada DEPOIS
dela — numa máquina ocupada (três cópias ao mesmo tempo), às vezes ainda não
tinha chegado. E as cenas do eco acordavam com o item virando `enviada`, que é a
primeira de duas gravações: liam o histórico antes da segunda. Hoje cada uma
espera o que confere, com teto. **Na integração contínua isso seria um X
vermelho de vez em quando, sem defeito nenhum.**

**E um nome repetido, achado pela prova:** escrevi um `lerEmPaginas` para o
resgate, e já existia outro com o mesmo nome, mais abaixo no arquivo. Função
declarada duas vezes vale a ÚLTIMA, sem aviso nenhum: o resgate chamava a outra,
com outra forma de resposta, e quebrava com "is not iterable". Hoje ele usa a
que existia. **Antes de criar um ajudante, procure o nome no arquivo.**

## A auditoria de 07/10

Varredura inteira da ponte e dos scripts, cada achado conferido antes de
mexer (a do painel está no CLAUDE.md dele). O que mudou aqui:

| o que acontecia | agora |
|---|---|
| a busca do telefone falhando no meio do webhook fazia `return` — com o evento já guardado e o "OK" dado, a caixa o marcava como resolvido e **a mensagem do cliente se perdia** | SOBE (`throw`), a regra 2 da caixa; o aviso "MENSAGEM DE CLIENTE PERDIDA" só sai quando não há caixa (aí a perda é de verdade) |
| edição e "apagar para todos" liam o corpo da resposta da Uazapi **duas vezes** — a segunda dava `null`, e a recusa nunca era vista | o corpo é lido uma vez (`corpoDaResposta`); a troca do `id_uazapi` na edição **fica desligada** até ser medida com resposta de verdade — com o corpo lido duas vezes ela nunca tinha rodado |
| CORS sem `DELETE`: "Tirar este número" da ficha morria no navegador | liberado |
| desligar "Conta ativa" (sem Vantoro) não tirava acesso nenhum | `aplicarPermissoes` tira todas as linhas de quem está desativado, e o Auth bloqueia a entrada (`ban_duration`); reativar devolve |
| juntar conversas apagava (cascade) as tarefas e o "Já tratei" da que sai | mudam de conversa junto |
| a mídia que falhava por URL era reenviada em base64 também em 5xx e 429 — o cliente podia receber o arquivo duas vezes | só no 4xx, a régua da fila |
| a classificação semanal apagava o vínculo com o Vantoro feito à mão | só grava vínculo quando o Vantoro acha alguém |
| um tropeço ao ler a conversa no envio virava erro definitivo "cadastro" | tenta de novo mais tarde |
| sem `trust proxy`, o freio da entrada era só por login | um salto de proxy (a Render) |
| `/permissoes/diagnostico` aceitava administradora desativada | exige `admin` e `ativo` |
| um "entregue" atrasado rebaixava "lida" | nunca rebaixa (duas gravações: `neq` deixa o nulo de fora no Postgres) |
| `/etiqueta/contato` e `/contato/foto` agiam sobre qualquer contato | conferem, lendo como quem pediu (`alcancaConversa`), que a pessoa vê alguma conversa dele |

**E o script 020** (`sql/automaticos/020-a-auditoria-do-banco.sql`), com
quatro consertos conferidos num Postgres 16 — os oito cenários reproduzem o
defeito sem ele e passam com ele:

- **a agendada só se edita antes da hora**: as políticas de UPDATE de
  `fila_envio` se somam por "OU", e a do cancelar (que não olha a hora)
  deixava a do editar valer depois da hora — e deixava um item com erro
  voltar a `pendente`. Um gatilho, que enxerga a linha velha, recusa (42501)
  quando é gente do painel; a ponte não passa por ele;
- **o "Já tratei" só na conversa que a pessoa vê, e assinado por ela**: criar
  e desfazer eram `true`, e `quem` vinha da tela. A leitura continua aberta
  (decisão do 005, para o histórico do cliente);
- **o gatilho da espera nunca derruba a mensagem**: a carência era lida na
  declaração das variáveis, que o `exception` não protege. Este script é,
  daqui para a frente, a versão de referência do gatilho;
- **`tratada_em` no relógio do banco**, e não no do computador de quem clicou.

**O LEIA-ME ganhou a regra 5:** "rode de novo sem medo" vale para a pasta
inteira, na ordem — rodar o 004 sozinho depois do 006 desfaz a espera.

**Ficou de fora, de propósito:** a reação e o envio para grupo com `@g.us`
(depende de como a Uazapi responde — medir com um grupo de verdade); os
avisos de audiência sem as variantes do nono dígito (feito em 27/10: ver "O
aviso de audiência vai para o contato que já existe"); o `/anexos/resgatar`
pedindo mais de 1000 linhas.

Prova: seção 57 (10 conferências) e a seção da busca do advogado refeita em
duas cenas (com e sem a caixa), **5 sabotagens e 5 pegas**.

## A auditoria de 27/10 (28/10)

Pedido do Rodrigo: *"Faça uma auditoria completa, analise todos os arquivos,
encontre possíveis erros, faça os ajustes necessários, me dê sugestões de
melhorias"*. Sete leituras em paralelo (o painel em três pedaços, os
componentes, a ponte em dois e os scripts SQL), e **cada achado conferido no
código, e quando possível medido no banco, antes de mexer**. A lista inteira
está na PR; aqui fica o que mudou na ponte, e por quê. A do painel está no
CLAUDE.md dele.

### Os avisos de audiência: um tropeço não é o desfecho

O Vantoro tira um aviso da lista de pendentes quando ouve `/enviado` ou
`/erro` — **e lá o ERRO é o fim**: o aviso não volta para a fila. Três coisas
erravam isso:

| o que acontecia | agora |
|---|---|
| um tropeço do banco no meio do caminho (ler os telefones, achar o contato, abrir a conversa, gravar na fila) virava `/erro`: o cliente ficava sem saber da audiência por causa de um segundo ruim | **adia** (`adiarAviso`): o aviso continua pendente lá, e a rodada seguinte (5 min) tenta de novo. `/erro` fica para o que não muda sozinho: o cliente sem número, o telefone que o Zorvin não tem, a linha desativada |
| `/enviado` e `/erro` eram mandados sem olhar a resposta: o Vantoro que tossia na confirmação deixava o aviso pendente para sempre — e a ponte tentava enfileirá-lo de novo a cada 5 minutos, o banco recusava (`23505`, o índice único de `aviso_vantoro_id`) e o log ganhava uma linha de "duplicate key" por rodada | **a lista de pendentes reconcilia** (`reconferirAvisoNaFila`): o aviso que já está na fila tem o desfecho dito de novo — saiu, `/enviado`; falhou, foi dispensado ou cancelado, `/erro` com o motivo. O que ainda está saindo fica quieto. A confirmação só diz "confirmado" no 2xx (`confirmarAvisoNoVantoro`) |
| `numeroComPais` lia "começa com 55" como "já tem o país" — e **55 é o DDD de Santa Maria** e do centro do RS: o celular (55) 99999-8888 virava um número que não existe | pelo **tamanho**: 10 ou 11 dígitos ganham o 55; 12 ou 13 já o têm |

**O cliente não recebe duas vezes** em nenhum desses caminhos: reconferir
não põe nada na fila de novo, e a confirmação repetida é só uma chamada ao
Vantoro (`marcar_enviado` lá aceita vir depois).

### A linha do aviso é marcada como automática (script 037)

`sql/automaticos/037-o-aviso-automatico-nao-e-atendimento.sql`. O aviso entra
em `mensagens` como mensagem do escritório (`origem = 'advogado'`, sem autor),
e toda conta que pergunta *"a equipe já agiu?"* o lia como gente respondendo:

- **a fila de espera** (004–006, 020): o cliente que tinha perguntado algo
  saía da fila quando o aviso saía, sem ninguém ter respondido;
- **a situação e o protocolo** (028): o aviso virava a primeira resposta do
  atendimento e tirava a conversa de "Novos";
- por tabela, **a contabilização** (029): o tempo até a primeira resposta era
  o do aviso.

**Medido em 28/10, só contando:** 38 avisos desde 13/08, em 14 conversas; uma
conversa fora da fila só por causa do aviso; 6 protocolos com um aviso como
primeira resposta. E um protocolo foi **aberto** por um aviso — já está
finalizado, e o 037 não mexe nele: protocolo que muda de número deixa de ser
protocolo. **Dos 6, 3 continuam abertos, e os 3 já têm resposta de gente
depois do aviso**: nenhuma conversa muda de aba com o 037. O que muda é o
tempo até a primeira resposta na contabilização, e a conversa que volta para
a fila de espera.

O 037 cria `mensagens.automatica` (padrão falso), marca as linhas que já
existem pelo item da fila que as mandou (mesma conversa, mesmo texto, sem
autor, até 10 minutos da hora do envio), tira a mensagem automática das
contas de "a equipe agiu" (o gatilho da espera, a recontagem e as cinco
funções da situação — **são as versões de referência daqui para a frente**,
regra 5 do LEIA-ME), corrige a primeira resposta dos 6 protocolos e reconta
as conversas com aviso. **A ponte marca a linha nova ao gravá-la**
(`gravarEnviadaNoHistorico`: `automatica = true` quando o item tem
`aviso_vantoro_id`).

**O que não muda, e é decisão:** a origem continua `'advogado'` — a bolha, o
lado dela, a resposta do cliente ao aviso (26/10) e o Controle de atendimento
do Vantoro leem a origem, e o aviso continua sendo do escritório; a resposta
fora do horário (022) continua contando o aviso como conversa em andamento
(responder "estamos fechados" ao "ok, ciente" seria pior do que calar); e a
distribuição (023) continua sem distribuir quem responde a um aviso — é
cliente que o escritório procurou, e não um lead. **A conversa que só tem o
aviso** fica em "Em Atendimento", sem protocolo; quando o cliente responde, o
protocolo é dele e ela vai para "Novos".

### Quem é desligado no Vantoro sai do Zorvin

O Vantoro lista em `/usuarios` só quem tem acesso ativo — quem foi desligado
**some da lista**. E a rodada das permissões só percorria a lista: quem sumiu
nunca era visitado, continuava com as permissões, e a sessão do Zorvin se
renova sozinha. **O Vantoro recusa a senha de quem saiu; a sessão aberta,
não.**

Hoje, ao fim da rodada (`desligarQuemSaiuDoVantoro`), quem estava ativo no
Zorvin e não está na lista é **desligado**: `ativo` falso (a marca que as
regras do banco e a distribuição já leem), as permissões saem, e a conta é
**bloqueada no Auth** (`ban_duration`) — sem isso a sessão aberta continuaria
se renovando. **Quem volta à lista, volta**: ativa e desbloqueada, e com as
permissões na rodada seguinte; entrando antes disso, a própria entrada tira o
bloqueio (`/auth/login` lê como a pessoa estava antes de espelhá-la).

**A trava:** lista vazia, ou mais de `max(3, 20%)` das contas ativas sumindo
de uma vez, **não desliga ninguém**, e o log diz uma vez. Isso é o Vantoro
respondendo errado (outro endereço, um defeito lá), e não meio escritório
demitido no mesmo minuto — desligar por engano é a equipe inteira sem entrar.

**Medido em 28/10, antes de publicar** (impressões digitais md5 do login e do
e-mail nos dois bancos, sem ler nome de ninguém): **as 23 contas do Zorvin
casam, todas, com alguém ativo no Vantoro.** A primeira rodada depois da
publicação não desliga ninguém. **Só vale com Vantoro**: sem
`VANTORO_API_URL`, a rodada nem começa.

Duas variáveis **opcionais**, para a bancada encurtar a rodada:
`PERMISSOES_INTERVALO_MS` (padrão 3 min) e `PERMISSOES_PRIMEIRA_MS` (a
primeira, 20 s depois de subir).

### E a tela passou a saber quem saiu (script 047, 04/11)

Relato do Rodrigo, com a foto do menu "Passar para": *"A Gabriely Mota está
desativada, ela já foi desligada da empresa e não deve mais aparecer no
Zorvin. Ela já não está mais ativa no Vantoro, precisa ter essa comunicação
entre ambos sistemas."*

**A comunicação existia, e funcionou.** Medido no banco em 04/11: a Gabriely
estava com `usuarios.ativo = false`, sem nenhuma permissão e com a entrada
bloqueada no Auth — o que esta rodada faz. Ela era a única desativada, e não
tinha nenhuma conversa nem tarefa no nome dela. **O que faltava era a TELA
saber disso:** o painel monta as listas de escolher pessoa pela vista
`equipe`, que só tinha id, nome e foto, e `usuarios` é fechada para quem
atende.

`sql/automaticos/047-a-lista-da-equipe-diz-quem-saiu.sql` acrescenta `ativo`
à vista, **no fim**. É o que `create or replace view` aceita, e as três
colunas de antes não mudam: o painel de antes, que pede `id, nome, foto_url`,
não percebe nada.

- **quem saiu continua na vista**, de propósito: as mensagens antigas dele
  precisam de nome. É o painel que deixa de oferecê-lo para escolher;
- **`security_invoker = false`**, como no script de agosto: a vista responde
  pelo dono dela, e quem atende lê `ativo` de todo mundo;
- **as permissões não mudam**: `create or replace` não mexe nelas, e a
  conferência confere (quem entrou só lê; quem não entrou não alcança);
- **a vista num formato que não é o de agosto não é mexida**: o `create or
  replace` aceitaria acrescentar colunas a uma vista feita à mão, e ela
  mudaria calada. A conferência diz "NÃO — ela tem …; não mexi";
- **a conferência conta quantas pessoas estão desativadas**, e chama a vista
  no papel de quem atende (a régua 4).

A tela está no CLAUDE.md do painel ("Quem saiu não aparece para escolher").

Prova: seção 97, num Postgres de verdade, com a vista criada pelo próprio
arquivo de agosto e as permissões pelo de setembro (e não uma segunda escrita
delas), num banco com a herança da Supabase. **9 sabotagens e 9 pegas**,
todas limpas, rodadas em cópias e lidas uma a uma:

- sem a coluna `ativo` (8 reprovações);
- a vista no olho de quem pergunta (`security_invoker = true`: quem atende lê
  só a própria linha);
- a vista escondendo quem saiu (`where ativo`);
- a vista refeita do zero (`drop` e `create`): com a herança da Supabase, ela
  volta aberta para quem não entrou e gravável para quem entrou;
- `ativo` no começo (o banco recusa trocar o nome das colunas de antes);
- sem a guarda do formato (a vista feita à mão ganha duas colunas calada);
- sem a guarda do banco limpo;
- a tabela da conferência criada depois da guarda;
- e a conferência rodando como dona do banco, e não como quem atende.

### E quem sai devolve as conversas e as tarefas (script 048, 04/11)

Resposta do Rodrigo à pergunta que ficou do 047: *"Quando alguém sai, as
conversas e tarefas abertas devem voltar para 'Sem responsável'."* Até aqui,
desligar alguém tirava o acesso e deixava no nome dela tudo o que era dela. E
o aviso de mensagem nova de uma conversa com responsável vai **só** para o
responsável: o cliente dela escreveria, e ninguém seria avisado.

`sql/automaticos/048-quem-sai-devolve-as-conversas.sql` põe um gatilho em
`usuarios.ativo`. **No mesmo instante** em que a pessoa é desligada:

| o que era dela | vai para |
|---|---|
| toda conversa em que ela é a responsável — **as finalizadas e as arquivadas também** | "Sem responsável", com as três colunas nulas (como o painel escreve "Deixar sem responsável") |
| toda tarefa **aberta** para ela | sem dono, e aparece em "Da equipe" |
| a tarefa **concluída** | fica: é o registro de quem a fez |

**As finalizadas e as arquivadas vão junto, e é decisão** (dita ao Rodrigo):
no Zorvin elas não estão fechadas para sempre. O cliente que escreve reabre a
finalizada (028), e a arquivada recebe a mensagem e continua na pasta
(04/11). No nome de quem saiu, o aviso iria para ela quando o cliente
voltasse. Quem finalizou e quem respondeu continuam onde sempre estiveram
(os atendimentos, os "Já tratei", as mensagens).

**Quem volta, recebe de volta**, a régua de "quem volta à lista, volta" da
rodada das permissões. Um "Ativo" desmarcado por engano no Vantoro, e
marcado de novo, não pode deixar dezenas de conversas para alguém repassar
uma a uma (o painel não tem como passar em lote). Por isso o que foi
devolvido fica anotado (`zorvin_devolvidas_na_saida`), com o "desde quando" e
o "quem pôs" de antes, e a volta devolve igual. Só volta:

- o que continua sem dono: a conversa que um colega assumiu fica com ele;
- a tarefa que continua aberta: a que alguém concluiu enquanto ela estava
  fora fica como está;
- o que foi devolvido **por último**: se a mesma conversa foi devolvida por
  duas pessoas, ela é da que saiu depois.

E o registro daquela saída fecha (`voltou_em`), voltando ou não. Sem isso, a
conversa que ela largou de propósito depois de voltar voltaria para ela na
volta seguinte.

**Quem decide é o banco, num gatilho, e não a ponte.** São três jeitos de
desligar alguém: a ponte, quando a pessoa some do Vantoro
(`desligarQuemSaiuDoVantoro`); a chave "Conta ativa", sem Vantoro; e o SQL à
mão. O gatilho vale para os três, e uma regra escrita em cada caminho
divergiria no primeiro conserto. **A ponte não mudou uma linha.**

- **o gatilho age como dono do banco** (`security definer`). Quem administra
  pode desligar alguém pela própria sessão (a política `usuarios_admin`), e
  nesse papel o registro não se alcança: sem o poder de dono, a devolução
  falharia calada justamente ali;
- **desligar nunca espera por isto**: a chamada vive num `exception when
  others`. Se devolver falhar, a pessoa é desligada assim mesmo e o banco
  anota um aviso (`raise warning`). Tirar o acesso de quem saiu vale mais do
  que a arrumação das conversas dela. E não há meia devolução: ou volta tudo,
  ou fica tudo;
- **a gravação que não muda `ativo` não faz nada** (o `when` do gatilho): a
  entrada de cada pessoa regrava a linha dela com o mesmo valor;
- **ninguém do painel alcança o registro nem as funções de devolver**: a
  herança da Supabase é tirada de quem entra e de quem não entrou, e o gatilho
  dispara sem a permissão de executar (a nota do 032). Sem isso, quem entra
  poderia devolver as conversas de um colega por uma porta de dono;
- **quem já tinha saído devolve na instalação**. Medido em 04/11: uma pessoa
  desativada, sem nenhuma conversa e nenhuma tarefa aberta — no escritório,
  a instalação não muda nada. Rodar de novo devolve o que alguém tiver posto
  no nome de quem saiu, e a conferência diz quantas.

**É uma gravação em lote**, como o "Marcar todas como lidas": cada conversa
devolvida é um aviso do tempo real para cada aba aberta do escritório. Medido
em 04/11, a maior carteira tinha 171 conversas. Acontece quando alguém sai, e
não no dia a dia.

**O aviso de mensagem nova precisou de um ajuste no painel**, porque devolver
não bastava: a conversa em que só quem saiu tinha respondido continuava
contando como "de outra pessoa", e a regra de 15/09 não avisa ninguém nesse
caso. Ver o CLAUDE.md do painel.

Prova: seção 98, num Postgres de verdade, com o responsável (008) e as
tarefas (018) aplicados a partir dos próprios arquivos, a herança da Supabase
e a regra de `usuarios` do escritório. 40 conferências, **19 sabotagens e 19
pegas**, todas limpas, rodadas em cópias e lidas uma a uma:

- **o gatilho:** sem ele; sem o poder de dono (quem administra desliga pela
  tela e nada volta); sem a guarda do desligar (o desligar falha junto);
- **o que vai:** só as abertas (a finalizada e a arquivada ficam com quem
  saiu); as tarefas concluídas também; só o dono, sem o "desde quando" e o
  "quem pôs";
- **o registro:** sem o "desde quando" e o "quem pôs" de antes; aberto para
  quem entra; as funções abertas para quem entra;
- **a volta:** tomando a conversa que a colega assumiu; sem o "mais novo",
  nas conversas e nas tarefas; sem olhar de quem é o registro (a conversa de
  uma colega vai para quem volta); com o "quem pôs" errado; a tarefa concluída
  voltando; sem fechar o registro;
- **a instalação:** sem devolver quem já tinha saído; sem a guarda do banco
  limpo; a tabela da conferência depois da guarda.

**Uma conferência da prova vinha passando pelo motivo errado**, e a sabotagem
mostrou. Com as funções abertas para quem entra, a chamada delas dava 42501
assim mesmo, só que vindo do registro lá dentro, e não da função. Hoje a prova
exige que a recusa seja da própria função. É a lição do 041 outra vez: **a
chamada pode estourar por outro motivo**, e a conferência do script pergunta ao
banco quem alcança o quê (`has_function_privilege`).

### As senhas saem do histórico de alterações (script 038)

O histórico de alterações do cadastro (`alteracoes`, `tipo = 'cadastro'`)
guardava o "de → para" de cada campo da ficha — **a Senha SERASA e a Senha GOV
inclusive, por extenso**, numa tabela que quem entrou lê. **Medido: 59
linhas.** `sql/automaticos/038-as-senhas-fora-do-historico.sql` esconde as que
existem (`••••••`) e põe um gatilho que esconde as que chegam, de quem quer que
as escreva; **a ponte também esconde ao gravar** (`registrarEdicaoDeCadastro`).
A linha fica — quem trocou, e quando —, e a conta de "mudou?" é feita com o
valor de verdade, antes de esconder.

**Desfeito em 29/10, a pedido do Rodrigo**: a premissa estava errada, e na
ficha todo mundo do Zorvin já vê as senhas. Ver "As senhas voltam ao histórico
(script 039, 29/10)", logo abaixo desta seção.

### E o resto

| o que acontecia | agora |
|---|---|
| o item preso em "enviando" voltava à fila depois de 5 minutos — **mesmo com o eco do WhatsApp provando que saiu** (a ponte caiu no meio do envio, e a nova anotou o eco): o cliente recebia duas vezes | a recuperação confere a anotação do eco (`tirarEcoDoQueEstaSaindo`) e confirma pelo eco; só volta para a fila o que não tem eco |
| o eco do envio procurava o item entre os **50 mais antigos** dos dois dias: numa conversa de muito vaivém, o item de agora ficava de fora | os 50 **mais recentes**, e o mais perto da hora do eco primeiro (`distanciaDoEco`) — dois "ok" na janela, o dono é o que saiu mais perto |
| juntar conversas recontava a situação e não a **espera**: a pergunta sem resposta que veio da outra conversa ficava fora da fila | `zorvin_recontar_espera` antes da situação (na ordem contrária, a espera recontada depois poria a finalizada de volta na fila) |
| um "usuário" de megas ia inteiro para o log, para a memória do freio e para o Vantoro | 400 acima de 200 caracteres de login ou 500 de senha, antes do log |
| o copiloto: o nome do arquivo ia sem `semAEtiqueta` (um `</conversa>` no nome fecharia o bloco), e o aviso chegava ao modelo como "Equipe" | as duas consertadas: o nome passa pela mesma limpeza do texto, e o aviso é dito "Aviso automático do escritório" |

### O que ficou como sugestão, e por quê

- **juntar conversas apaga em cascata** os protocolos, as respostas
  automáticas e as distribuições da conversa que sai — o 036 decidiu igual, e a
  rota não tem botão no painel; mudar é decisão;
- **a classificação semanal** troca o vínculo escolhido à mão quando o Vantoro
  acha outra pessoa pelo número;
- `/transcrever` baixa o áudio inteiro, de qualquer tamanho;
- `contatoDoAviso` desempata pela última atividade, que conta os próprios
  avisos;
- o "desligado até reiniciar" de um recurso pode ser decidido no meio da
  rodada de scripts que o cria;
- `/importar-historico` grava o endereço temporário da Uazapi quando o download
  falha; `juntarConversasDoGrupo` roda em toda mensagem de grupo;
  `fetchComTimeout` só cobre os cabeçalhos; a resposta automática acima de 30
  segundos vira "não saiu";
- nos scripts: a finalizada pode voltar para a fila com uma mensagem atrasada
  ou importada (o 028 só grava `tratada_em` quando havia espera); o banco
  aceita um `quando` escrito por quem grava o "Já tratei" (o painel não manda,
  e o 020 só força o `quem`); e, sem Vantoro, duas primeiras contas criadas no
  mesmo instante nascem as duas administradoras (o 001).

### A bancada

`falso-supabase.mjs` aprendeu `mensagens.automatica` e `fila_envio.erro_detalhe`
(a bancada recusa a coluna que não conhece, como o banco); o Vantoro de mentira
ganhou `pendentesAteODesfecho` (a lista guarda o aviso até ouvir `/enviado` ou
`/erro`, como o de verdade), `desfechosQueFalham` (um 500 de verdade na
confirmação) e `ficha` (o `GET /clientes/:id`).

**E uma conferência minha estava errada, e a prova mostrou.** Na cena da
junção, a pessoa que pedia não era administradora ali (os ids da cena são
UUID, e as contas de mentira de sempre, não), e a ponte recusou com razão. A
conferência reprovava dizendo "a junção não reconta", sobre uma junção que nem
aconteceu. Hoje ela diz também o status da resposta.

Provas: seção 82 (o 037 e o 038 num Postgres de verdade, **com o defeito
conferido antes do conserto**, 28 conferências) e seção 83 (a ponte, 45
conferências). **28 sabotagens, 27 pegas e uma que vaza com razão**, todas
rodadas em cópias e lidas uma a uma:

- **os avisos:** o tropeço nos telefones e a conversa que falha virando
  `/erro`; sem reconferir o que já está na fila (8 reprovações); a confirmação
  sem conferir a resposta; o DDD 55 lido como o país; a linha do aviso sem a
  marca;
- **quem sai do Vantoro:** quem sai fica; o desligamento sem bloquear a
  entrada; quem volta não volta; sem a trava; a entrada que não tira o
  bloqueio;
- **o resto:** a senha por extenso no histórico; o preso com eco saindo de
  novo; o eco entre os mais antigos; o eco sem o mais perto; a junção sem
  recontar a espera; o login gigante; o nome do arquivo sem `semAEtiqueta`; o
  aviso dito como "Equipe";
- **o 037 e o 038:** sem marcar as que existem; o gatilho da espera e as
  funções da situação sem a guarda; a primeira resposta não corrigida; sem
  recontar a espera; a recontagem contando o aviso; sem o gatilho das senhas;
  sem esconder as que existem;
- **e a que vaza:** calar o `23505` em vez de reconferir. A cópia recusada é a
  outra ponte enfileirando o mesmo aviso no mesmo segundo: o item acabou de
  entrar, não há desfecho a dizer, e a conferência do começo do laço o pega na
  rodada seguinte. O trecho foi SIMPLIFICADO para o `continue` — a régua de
  25/09, *sabotagem que o resto do sistema conserta sozinho não prova nada*.

**E uma vazou primeiro, e a culpa era da cena:** tirar a ordem "o mais perto
do eco primeiro" passava, porque a cena só tinha UM item com o texto do eco.
Entrou o caso que a ordem existe para separar: dois "pode ser amanhã?" na
janela, e o mais novo pela criação não é o que saiu mais perto da hora do eco
(o mais velho foi tentado de novo há um minuto e meio). Hoje ela é pega.

**E a cena de quem sai do Vantoro conferia antes da hora (31/10).** Ela
esperava o `ativo` virar falso e já conferia as permissões, o bloqueio e o
registro. Só que a ponte faz as quatro coisas uma depois da outra, e o
registro é a última. Na integração contínua da PR da transcrição ela
reprovou três conferências sem defeito nenhum. Reproduzido aqui com 400 ms
de atraso entre a primeira e a segunda gravação: as mesmas três, e uma
quarta na volta, onde o `ativo` também vem antes do desbloqueio. Hoje as
duas esperas aguardam a linha do registro. Cinco sabotagens e cinco pegas
com a espera nova: quem sai fica, sem tirar as permissões, sem bloquear,
quem volta não volta, volta sem desbloquear. É a régua de 26/10 outra vez:
**espere a ÚLTIMA coisa que o código faz, e não a primeira.**

**E duas cenas dos avisos tinham a mesma corrida (24/11).** Na PR #251, a
83c reprovou uma conferência de 2.965 sem defeito nenhum: ela esperava o
Vantoro de mentira receber a segunda confirmação e lia o log, e a ponte só
escreve "confirmado no Vantoro" depois que a resposta volta. A 83a lia o
histórico logo depois do "/enviado", e a ponte avisa o Vantoro ANTES de
gravar a linha no histórico: aqui ela reprovou uma vez em quatro, sem atraso
nenhum. Reproduzido com 300 ms de atraso antes do log: a prova de antes
reprova as duas, e a de agora passa. As duas esperam a última coisa: a linha
do log e a linha do histórico. Sabotadas (a linha sem a marca de automática,
e a ponte sem dizer "confirmado"), as duas continuam pegas. A seção 113 tem o
mesmo feitio e não precisou: ela já espera 600 ms depois.

## As senhas voltam ao histórico (script 039, 29/10)

Pedido do Rodrigo, logo depois do merge da auditoria: *"As senhas do SERASA e
GOV precisam aparecer, todos os usuários precisam saber qual é a senha."*

**O 038 partia de uma premissa errada, e ela foi medida depois.** A auditoria
supôs que parte da equipe não via as senhas na ficha e as lia pelo histórico.
No Vantoro, quem decide se as senhas vêm é a CHAVE com que se pergunta
(`ChaveDaAPI.ve_segredos`; o token do ambiente vê tudo), e não a pessoa.
**Medido no banco do Vantoro em 29/10:** as duas chaves nomeadas (Andon e
Midório) veem os segredos, e a ponte usa o token do ambiente. **Na ficha, todo
mundo do Zorvin vê as duas senhas.** Esconder no histórico não protegia nada:
só apagava o que a equipe precisa ler.

**O 039 tira o gatilho e a função do 038**, e a ponte voltou a gravar o "de →
para" da senha como o de qualquer campo (`registrarEdicaoDeCadastro`, igual a
antes da auditoria). **O 038 não foi editado** — script aplicado não se edita
(regra 3). **E o 038 não se roda de novo à mão**: quem rodar a pasta inteira,
na ordem, esconde de novo as senhas que existirem.

### O que se perdeu, e a culpa é desta casa

**O 038 rodou às 01:02 UTC de 29/10 (22h02 de Brasília), dois minutos depois
do merge**, e trocou por "••••••" o valor de **62 linhas**. A mensagem do
Rodrigo chegou depois disso, e uma cópia de `alteracoes` tirada às 01:04
(`zorvin_copia_alteracoes_2810`, com RLS e sem acesso de quem entra) já veio
com o "••••••". ~~Ela não serve para nada, e sai na próxima conversa com o
conector do Supabase.~~ **Saiu**: em 02/11 ela já não existia no banco
(conferido em todos os esquemas).

**O valor de antes não está em lugar nenhum deste banco.** O `UPDATE` grava por
cima. A versão velha da linha continua no disco até o próximo `VACUUM`
(medido: 61 linhas mortas, nenhum `VACUUM` ainda), mas só o superusuário a lê
(`pageinspect`, `pg_walinspect`), e o papel do conector (`postgres`) não é
superusuário.

**As senhas ATUAIS de cada cliente continuam inteiras no Vantoro**, que é onde
elas moram. O que sumiu foi o registro das senhas de antes de cada troca.

**O caminho para recuperar é o backup diário do Supabase** (plano Pro, 7 dias,
backup físico): "Restore to a New Project" com o backup de 28/10 cria um
projeto separado, de onde as linhas podem voltar sem que o valor passe aberto
por ninguém (cifrado com `pgcrypto` na ida e decifrado no banco do escritório).
O projeto novo custa enquanto existir, então é decisão do Rodrigo.

**Decidido em 02/11: não recuperar.** Nas palavras dele: *"O importante são
as senhas atuais, não as anteriores."* Medido no mesmo dia, só contando: as 62
linhas são de 46 clientes, de 26/08 a 28/10 (42 da senha GOV e 20 da SERASA);
41 são a primeira vez que a senha foi preenchida e 21 são trocas de senha; e
quem mudou e quando continuam anotados. O backup de 28/10 sai sozinho do
Supabase em 03 ou 04/11, sem custo nenhum. **O assunto está fechado**: não há
mais o que oferecer, e ele não precisa ser trazido de novo.

**A lição que fica:** o merge publica sozinho, e o script roda na subida. **Um
script que reescreve dado de produção sem volta pede a pergunta ANTES do
merge**, e não depois. A decisão de esconder foi minha, numa auditoria, sem
perguntar se a equipe precisava ler aquilo.

### As provas

Seção 82 (82g: o 039 tira o gatilho e a função, a senha nova é gravada como
veio, e as linhas já escondidas são contadas) e seção 83 (83i invertida: a
senha vai para o histórico com o "de → para" de verdade). **4 sabotagens e 4
pegas**, rodadas em cópias e lidas uma a uma:

- o 039 sem tirar o gatilho (a função não sai, e o script para);
- o 039 sem tirar a função;
- a ponte escondendo a senha de novo (3 reprovações);
- o 039 sem a guarda do banco limpo (a 51l-bis diz qual script e o erro).

**A última precisou ser rodada sozinha.** Com duas sabotagens ao mesmo tempo,
a cena 51c reprovou ("a tabela existe no Postgres") e a prova estourou na linha
seguinte, antes de chegar à 51l-bis. A 51c confere 400 ms depois da primeira
linha da rodada, como a 51l-bis conferia até 27/10, e sob carga a rodada dos
dois scripts dela não terminou a tempo. Sozinha, a sabotagem foi pega pela
conferência certa. **A 51c tem o mesmo defeito que a 51l-bis tinha**, e não foi
mexida aqui.

## Mandar SQL para o Rodrigo — a conferência vai DENTRO do script

Em 26/09 a instalação do script 005 custou **dez idas e voltas** e nenhuma
delas era defeito de SQL. A causa, medida no fim: **o editor do Supabase
mostra só o resultado do ÚLTIMO comando**, e eu vinha mandando o script numa
mensagem e a conferência em outra. O Rodrigo rodava ora uma, ora outra — e a
parte que criava as tabelas nunca chegou a rodar inteira, enquanto a
conferência dizia, corretamente, que nada existia.

Pior: cada resposta parecia um defeito novo, e eu chutei duas causas erradas
(`zorvin_admin()` que não existia, a guarda do bloco `do`) antes de perceber
que o problema era **o formato do pedido**, não o conteúdo dele.

**A régua, daqui para a frente:**

1. **Um bloco só por mensagem.** Nunca o script e a conferência separados —
   ele não sabe, e não tem por que saber, que o editor só mostra o último
   resultado.
2. **A conferência é a ÚLTIMA LINHA do próprio script**, um `select` com uma
   coluna por coisa que deveria existir. Assim o que aparece na tela ao apertar
   Run já é a resposta de *"deu certo?"* — sem um segundo passo, sem depender
   de ele copiar o aviso verde, que some.
3. **O script vai no texto da mensagem**, em bloco de código. Saída de
   ferramenta não chega a ele.
4. **Diga que pode rodar de novo sem medo**, e garanta que é verdade
   (`if not exists`, `create or replace`, `drop policy if exists`).

**E uma coisa que o editor faz e assusta:** ele roda tudo numa transação só.
Um comando que falha no meio desfaz os anteriores — então "a tabela não existe"
depois de um erro **não** quer dizer que a criação falhou; quer dizer que algo
depois dela falhou e levou a criação junto. Ao diagnosticar, peça a mensagem de
erro **inteira** antes de formular hipótese: as duas que formulei sem ela
estavam erradas.

~~**Fato lateral medido no mesmo dia:** `zorvin_scripts_aplicados` **não existe**
no banco do escritório, ou seja, `DATABASE_URL` não está no Render e a ponte
**nunca aplicou script sozinha**. Tudo o que está lá foi colado à mão. A
automação de `sql/automaticos/` está escrita, provada e desligada em produção —
enquanto for assim, todo script novo é um pedido ao Rodrigo, e vale o que está
escrito acima.~~ **LIGADA EM 08/10** — ver "Ligado em produção", em "Os
scripts que se aplicam sozinhos". Daqui para a frente:

- **script novo de banco NÃO vai para o chat.** Ele entra em
  `sql/automaticos/` com o próximo número, e a ponte o aplica na publicação
  que vem com o merge. Mandar o mesmo SQL para o Rodrigo colar seria rodá-lo
  duas vezes — e um script que não aguente a segunda rodada quebraria ali;
- **o pedido ao Rodrigo passa a ser CONFERIR**, em Departamentos e acessos →
  **Atualizações do banco**: o script novo aparece com o selo "nesta subida" e
  com a conferência dele (a última linha) sem nada pintado de vermelho. Se
  falhar, a faixa vermelha do painel avisa quem administra sozinha;
- **as quatro regras acima continuam valendo** para o SQL que ainda vai para o
  chat — a consulta só de leitura, para medir alguma coisa, como a que
  conferiu de 001 a 020 antes do marco.

**E o SQL pelo conector do Supabase roda sem pedir permissão a ele (26/10).**
Nas palavras dele: *"Sempre que for para executar o SQL, não precisa me pedir
permissão, pode sempre fazer."* **E de novo em 01/11, pedindo que ficasse
guardado:** *"salva aí na sua memória: sempre que precisar rodar alguma
consulta no banco de dados, não precisa ficar pedindo permissão. Só faz!"*
Vale para consultar e para corrigir dados, e também para não avisar antes:
roda-se, e conta-se depois o que foi feito, quando fizer diferença. Foi o que
aconteceu no mesmo dia: o assunto "SEM RETORNO DO CLIENTE" foi criado direto
em `zorvin_assuntos` (dado, e não estrutura — é o que a tela de assuntos
faz), com a lista conferida antes e depois. O que a autorização não muda:

- **mudança de estrutura** (tabela, coluna, regra) continua indo por
  `sql/automaticos/`. Não é por falta de permissão: é o que mantém o banco e o
  código dizendo a mesma coisa, e o que passa pelas provas antes de chegar ao
  escritório;
- **correção de dados** (mudar ou apagar linhas) se faz quando o pedido dele
  precisa, olhando antes o que vai mudar e contando a ele depois exatamente o
  que mudou;
- **consulta pequena, uma pergunta de cada vez**: a pesada atrasa o webhook
  (ver a limpeza da caixa de 26/10, às 16h25).

## O CRM do Zorvin (30/12)

Para o cliente sem sistema de CRM (a Ropelimi é a primeira). **Desligado por
padrão**: `CRM_PROPRIO=ligado` na ponte, depois de rodar `sql/crm/` no banco
DELE. Fica fora de `sql/automaticos` porque aqueles rodam em todos os clientes.

- **A agenda do celular vem da Uazapi** (`POST /contacts/list`, com
  `contactScope: address_book`; a versão antiga cai no `GET /contacts`), e o
  nome salvo também chega em cada mensagem, em `chat.wa_contactName`.
- **`POST /crm/agenda`** (só quem administra) confere com `aplicar: false` e
  grava com `true`. Quem decide é `zorvin_crm_trazer`, no banco, nos dois casos.
- **Uma vez por dia** a ponte relê a agenda, só depois da primeira vez trazida
  por alguém.
- Nenhum nome ou número vai para o log.

Prova: seção 183 da `testes/prova.mjs`.

## O número de quem escreveu no grupo (script 105, 02/01)

`mensagens.autor_numero`: só dígitos, só nas recebidas em grupo, de
`sender_pn` (o `sender` pode ser o `@lid`, que não é telefone). É por ele que o
painel acha o nome SALVO de quem escreveu (ver "No grupo, o nome que foi salvo",
no CLAUDE.md dele); `enviado_por` continua com o nome do perfil. O script
preenche as antigas pelos eventos guardados e, no resto, pelo nome do perfil
quando só um do grupo o tem. Sem o 105, `salvarMensagem` grava sem o número e
sem perder a citação. O resgate do histórico (`mapearMensagemHistorico`) não o
grava: ali o painel casa pelo perfil. Prova: seção 190.

## A foto de cada número (script 102, 31/12)

Pedido do Rodrigo: *"A foto do contato, por padrão deve vir com a imagem de
perfil que já existe no WhatsApp, e nas configurações precisa ter a opção de
fazer upload de uma nova, para ser usada apenas no sistema. Faça isso para todos
os clientes, inclusive os novos. Para o cliente Canaverde e Aguiar, já possuem
imagens que foram enviadas via upload, mantenha elas."* A imagem que ele mandou
era o número conectado da Ropelimi, só com a letra: é a foto de cada número
NOSSO (`advogados`), e não a dos clientes.

- **`foto_url` é a que a tela mostra; `foto_do_whatsapp` é a nossa cópia da do
  WhatsApp.** `foto_url` vazia ou igual à cópia: a ponte a troca quando a do
  celular mudar. Qualquer outra: alguém a escolheu, **e a ponte nunca a toca**.
  A foto posta à mão no banco (como as do escritório) entra nesta regra sozinha.
- **A cópia existe porque o endereço do WhatsApp vence** em uns dez dias (o
  `oe=` do endereço, medido nos contatos). Fica no balde `avatares`, em
  `numeros/<id>/`.
- **Quando:** 45 segundos depois de a ponte subir, de hora em hora, e ao abrir a
  aba Conexão do WhatsApp (o `GET /linha/:id/conexao` leva a foto junto). O
  número que acabou de ler o QR Code ganha a foto ali mesmo.
- **`POST /linha/:id/foto`** guarda a enviada e **`DELETE`** volta à do WhatsApp,
  as duas só para quem administra. Nenhuma fala com o perfil do WhatsApp.
- O número sem foto, ou desconectado, continua com a inicial. A foto TIRADA do
  WhatsApp não apaga a última: a resposta sem foto é igual à da Uazapi que ainda
  não carregou o perfil.
- **`FOTO_DO_NUMERO_MS`** e **`FOTO_DO_NUMERO_PRIMEIRA_MS`** são para a bancada.
  Cliente novo não precisa de nada: já vem assim.

Prova: seção 187 da `testes/prova.mjs`.

## As provas rodavam duas vezes, e a franquia da conta acabou

**MEDIDO em 28/09**, com a página de cobrança do GitHub aberta: **2.000 de
2.000 minutos usados**, com reposição em 3 dias. E o efeito não foi um aviso —
foi as provas **pararem de rodar nos dois repositórios desde 25/09**, com os
trabalhos falhando em 5 segundos, **sem log e sem passo nenhum**.

**Aquilo tem cara de defeito de código, e eu cheguei a procurar defeito no
código.** O que resolveu foi comparar horários: às 21:00 uma rodada do painel
fechou verde em 30 minutos; às **21:44:49** a da ponte falhou em 5s e às
**21:44:57** a do painel falhou em 4s. Dois repositórios diferentes parando no
mesmo minuto é conta, não código — e trabalho sem passo nenhum é trabalho que
nunca foi despachado.

A conta que estourou:

| | tempo |
|---|---|
| painel, na PR | ~29 min |
| painel, **de novo** depois do merge | ~29 min |
| ponte, na PR | ~7 min |
| ponte, **de novo** depois do merge | ~7 min |
| **por entrega** | **~72 min** → 28 entregas/mês |

**A rodada do `push: main` saiu.** Ela existia por uma razão verdadeira — duas
PRs verdes separadas podem se somar numa `main` vermelha —, mas testava de
novo, minutos depois, o mesmo código que a PR tinha acabado de aprovar. E uma
proteção que se desliga sozinha por falta de minutos protege menos do que uma
que roda. Agora são ~36 min por entrega, ou ~55 entregas.

**O risco que ela cobria não ficou descoberto.** Entrou uma **rodada semanal**
(segunda de manhã) mais o disparo à mão. Neste repositório o caso que ela pega
não é hipótese: foi a estreia deste arquivo que descobriu que **a ponte não
sobe no Node 20**, e o `package-lock.json` está no `.gitignore` — `npm install`
traz o que houver no dia, então a `main` parada pode quebrar sozinha.

**A lição maior é a de sempre nesta casa, com outra roupa:** o alarme ficou
três dias desligado e ninguém soube. Ao mexer em qualquer coisa que AVISA,
pergunte quanto ela custa para continuar de pé — e o que se vê no dia em que
ela parar. Aqui o que se via era um X vermelho igual ao de um defeito de
verdade.

### E o banco de teste deixou de vir do Docker Hub (13/10)

Em 09/10 a PR do script 022 ficou vermelha duas vezes **sem rodar prova
nenhuma**. O passo que sobe o Postgres de teste não conseguiu baixar
`postgres:16` do Docker Hub: primeiro `toomanyrequests` (o limite de downloads
de quem não tem conta), depois o Docker Hub sem responder. A suíte inteira
passava aqui.

Hoje a imagem vem do espelho público da Amazon
(`public.ecr.aws/docker/library/postgres:16`). É a mesma imagem oficial, e a
troca foi decidida com o Rodrigo. **O espelho também tem limite** para quem
baixa sem conta: medido daqui em 13/10, ele respondeu `Data limit exceeded`.
Se isso aparecer na integração contínua, o passo seguinte é o Postgres que já
vem instalado na máquina do GitHub, que não baixa nada.

A lição é a de 25/09 com outra roupa: **antes de procurar defeito no código,
olhe em qual passo o X vermelho parou.**

**Apareceu em 19/10, e o passo seguinte foi dado.** A PR do script 028 ficou
vermelha duas rodadas seguidas, em 11 segundos, com o espelho da Amazon
respondendo `toomanyrequests: Data limit exceeded` às três tentativas de cada
uma. Hoje o banco de teste é o **Postgres que já vem na máquina do GitHub**: o
passo "Ligar o Postgres da máquina" o liga (`systemctl start`), põe a senha e
escreve a versão no registro da rodada. Não baixa nada, e não há limite de
ninguém para esbarrar.

**A máquina ficou escrita (`ubuntu-24.04`, e não `ubuntu-latest`)**, porque a
versão desse Postgres é a do Ubuntu: a 24.04 traz o 16. Com `ubuntu-latest`,
no dia em que o GitHub trocasse a máquina, o banco das provas mudaria de versão
sozinho.

**E ele é o MESMO em que as provas são rodadas à mão** — conferido em 19/10:
Ubuntu 24.04, Postgres 16, `ssl = on` e as regras de entrada de fábrica do
Ubuntu (senha pela rede, `peer` pela porta local). A imagem de antes era outra
coisa (Debian, `ssl = off`). As provas falam com o banco com `sslmode=disable`,
então a diferença do `ssl` não muda nada nelas; a do resto, a suíte inteira
rodada aqui (1095 de 1095) já mostrava.

### O teto da rodada foi de 10 para 20 minutos (27/10)

O teto (`timeout-minutes`, em `provas.yml`) era de 10 minutos, e a suíte
chegava perto dele depressa. Medido nas rodadas do GitHub:

| a rodada | o passo "Rodar as provas" | a rodada inteira |
|---|---|---|
| 22/10, PR do script 031 | 6min50s | 7min05s |
| 26/10, a semanal da `main` | 7min29s | 7min45s |
| 26/10, PR #205 | 8min25s | 8min40s |
| 27/10, PR #206 | 8min28s | 8min42s |

Mais de um minuto e meio em cinco dias, com sete seções novas (da 72 à 78; as
três de 26/10 somaram quase um minuto sozinhas), e sobrava 1min18s. Passando do teto, o GitHub corta a rodada no meio, e o X
vermelho do corte é igual ao de um defeito: foi o que aconteceu no painel em
28/09, com a suíte cortada a segundos do fim.

**Decidido pelo Rodrigo em 27/10: o teto foi para 20.** Não custa nada: os dois
repositórios são públicos, e o GitHub não cobra os minutos de rodada em
repositório público. O teto não muda o que a rodada consome. Ele só decide
quando uma prova travada é derrubada, e vinte minutos ainda a derrubam sem
deixá-la horas de pé.

**Ao acrescentar prova, continue olhando quanto a suíte leva**: o passo "Rodar
as provas" de cada rodada diz.

## A saída (publicação) — a ponte termina o que está no meio

Toda publicação derruba o processo. Ao receber `SIGTERM` (que é o que a Render manda),
a ponte **não morre na hora**: para de começar coisa nova (ciclo de fila, rodada de
permissões, avisos de audiência), fecha a porta para conexões novas, espera o que já
estava em voo — os webhooks sendo gravados e o ciclo da fila aberto — e só então sai.

Isso existe porque o webhook responde "OK" à Uazapi **antes** de gravar: morrer nesse
intervalo é a mensagem do cliente sumindo sem rastro. E um envio já aceito pela Uazapi
cuja marca de "enviada" não chegou ao banco ficaria preso em `enviando`, para ser
reenviado cinco minutos depois — o cliente recebendo duas vezes.

O teto de espera é de 25 segundos (a Render dá 30 antes de matar à força) e sai de
`DESLIGAR_PRAZO_MS`, **opcional**, que existe para a bancada poder encurtá-lo. Estourando
o prazo, a ponte sai assim mesmo e **diz no log** o que ficou pela metade.

Webhook que chega durante a saída recebe `503`, e não um "OK" que não será honrado.

## Qual versão está no ar — e a publicação que não aconteceu (14/10)

Em 14/10 três PRs da ponte (os scripts 025, 026 e 027) foram mesclados à tarde, e
**nenhum foi publicado**. Na Render o serviço não tem um único evento naquele dia.
Rastreadores de status falam de uma pausa nas publicações de serviços gratuitos a
partir de ~20:41 UTC; a página de status da própria Render não abre daqui, então
isso não foi conferido na fonte. Na manhã seguinte o Rodrigo viu a lista do "Já
tratei" na ordem antiga, e a aba **Atualizações do banco** dizia **"Em dia"**.
Ela estava certa para a ponte que estava no ar, que não conhecia script nenhum
depois do 024. Resolveu com **Manual Deploy → Deploy latest commit**.

**Já tinha acontecido em 20/08.** Daquela vez nasceu a linha `versão no ar: commit …`
que a ponte escreve no log ao subir. Nas duas vezes ela dizia a verdade, num lugar
que ninguém abre.

Hoje `GET /scripts/estado` devolve `versao` em toda resposta, também com os scripts
desligados — "qual ponte está no ar?" não depende deles:

| campo | de onde |
|---|---|
| `commit` | `RENDER_GIT_COMMIT`, **inteiro** — é com ele que o painel acha a versão no GitHub |
| `ramo` | `RENDER_GIT_BRANCH` |
| `repositorio` | `RENDER_GIT_REPO_SLUG` |
| `servico` | `RENDER_SERVICE_NAME` — o nome que a frase do Manual Deploy manda abrir |
| `ultimo_script` | o último `.sql` de `sql/automaticos/` (o `LEIA-ME.md` não conta) |

**Fora da Render, as quatro primeiras vêm NULAS.** Nulo quer dizer "não sei"; um
texto vazio o painel leria como uma versão chamada "". E só entram variáveis que a
Render documenta: as outras `RENDER_*` são de uso interno dela e mudam sem aviso.

**Quem compara com o GitHub é o PAINEL, e não a ponte.** O repositório é público e
o GitHub responde a qualquer um, mas limita as perguntas sem senha **por
endereço**. A Render sai para a internet por endereços que muitos serviços
dividem; o navegador do escritório usa um endereço que é só dele. Ver "Qual ponte
está no ar" no CLAUDE.md do painel.

**`ultimo_script` vai junto porque é o número que o Rodrigo confere sozinho**
("conhece as atualizações até a 027"). É ele que mostra que "em dia" quer dizer
em dia com ESTA ponte.

**A lista dos scripts tem uma escrita só** (`nomesDosScripts`): a rodada e o
"último script" saem dela, e duas listas poderiam discordar sobre qual é o último.

Prova: seção 20, agora com 15 conferências e **10 sabotagens, todas pegas** e
lidas uma a uma, rodadas em cópias. Entre elas: a versão fora da janela, o commit
encurtado, o vazio no lugar do nulo, o `LEIA-ME.md` contado como script, a versão
só com os scripts ligados, e a versão indo para quem atende. As cenas sobem **sem**
`DATABASE_URL`, de propósito.

## Uazapi — formato real (confirmado em teste)

Servidor do usuário: `https://novaera.uazapi.com`. Uma instância por advogado.

**Webhook de entrada** (`POST /webhook`), campos relevantes:
```jsonc
{
  "EventType": "messages",
  "owner": "5511945672809",        // número do ADVOGADO (dono da instância)
  "chat":    { "phone": "...", "wa_name": "..." },   // dados do CONTATO
  "message": {
    "messageid": "...",            // id único (usado como id_uazapi, evita duplicata)
    "fromMe": false,
    "wasSentByApi": false,         // true = eco de mensagem enviada pelo Zorvin → IGNORAR
    "type": "text" | "media",
    "mediaType": "image" | "ptt" | "audio" | "video" | "document",
    "text": "...",
    "sender_pn": "5511970598987@s.whatsapp.net",
    "content": { /* string p/ texto; objeto p/ mídia */ }
  }
}
```

**Envio de texto:**
```
POST {servidor}/send/text
Header: token: <token da instância>
Body:   { "number": "5511...", "text": "...", "readchat": true }
```
Campos opcionais úteis ainda não usados: `delay` (mostra "Digitando…"), `readmessages`, `replyid`, `mentions`.

Documentação: https://docs.uazapi.com/ (carrega via JS; não dá para ler com fetch simples).

## Banco de dados (Supabase)

- `advogados` — id, nome, numero, instancia, token, servidor, foto_url, foto_do_whatsapp (102), ativo
- `contatos` — id, numero (unique), nome, foto_url
- `conversas` — id, advogado_id, contato_id (unique juntos), ultima_mensagem, ultima_atividade, nao_lidas; e, desde o 028, situacao ('aguardando'|'aberto'|'finalizado') e protocolo, escritos só pelos gatilhos
- `mensagens` — id, conversa_id, origem ('contato'|'advogado'), tipo, texto, midia_url, midia_mime, id_uazapi (unique), status
- `zorvin_atendimentos` — um por protocolo (028): quando abriu, por quê, a primeira resposta, quando e quem finalizou
- `fila_envio` — id, conversa_id, texto, status ('pendente'|'enviando'|'enviada'|'erro'), erro_detalhe

Trigger em `mensagens` atualiza `conversas` (prévia, ordem, não lidas). Realtime ligado em `mensagens`, `conversas`, `fila_envio`. RLS ligado com políticas para `authenticated` (a ponte não é afetada — usa service_role).

## Armadilhas já encontradas (não repetir)

1. **IPv6**: a connection string direta do Supabase resolve para IPv6 e o Render **não alcança**. Usar sempre a do **Session Pooler** (IPv4).
2. **Duplicação de mensagens enviadas**: a ponte gravava a mensagem E o eco do webhook gravava de novo. Resolvido ignorando `wasSentByApi === true` e gravando o `id_uazapi` retornado no envio.
3. **Plano free do Render** não tem Shell, nem Pre-Deploy Command, nem Background Worker. Qualquer solução que dependa disso não serve.
4. **Vista sem `security_invoker` é um buraco na regra de acesso** (09/09/2026): a
   vista `equipe` (`select id, nome, foto_url from usuarios`) roda com os poderes
   da dona, então a RLS de `usuarios` **não vale por dentro dela** — e ela estava
   liberada para `anon`. Medido: 21 linhas devolvidas a quem não entrou, com a
   chave que vai no código da página. Pior, vista simples de uma tabela só é
   **gravável**: `anon` tinha `UPDATE`/`DELETE` nela, e escrever ali cai em
   `usuarios` sem passar por `usuarios_admin`. Conserto em
   `sql/2026-09-a-lista-da-equipe-nao-e-publica.sql`. **Ligar `security_invoker`
   seria o conserto errado** — `usuarios_leitura` é `id = auth.uid() or
   zorvin_admin()`, então cada atendente passaria a ver só a própria linha e os
   nomes das mensagens antigas sumiriam em silêncio. Ao criar vista nova, decida
   e ESCREVA qual das duas ela é.
5. **A regra de acesso estava sozinha** (09/09/2026): `anon` tinha DELETE,
   INSERT, UPDATE, SELECT e TRUNCATE em **todas** as tabelas — o padrão do
   Supabase. Nada vazava, porque nenhuma política o alcançava; mas bastava UMA
   política escrita para `{anon, ...}` para abrir tudo, e isso aconteceu duas
   vezes (a política da `fila_envio` e a vista `equipe`). Hoje `anon` não tem
   permissão em tabela nem sequência nenhuma, e
   `limpar_eventos_recebidos()` — `security definer`, que APAGA — é só da ponte.
   Conserto em `sql/2026-09-quem-nao-entrou-nao-alcanca-nada.sql`.
   **As funções foram fechadas depois**, uma a uma, em
   `sql/2026-09-as-quatro-funcoes-que-rodam-com-poder-de-dono.sql`. Toda função
   nasce executável por `public` — que inclui `anon` —, e quatro eram
   `security definer`. **A régua é tirar de `public` E DEVOLVER a
   `authenticated` na mesma passada**: `pode_ver_conversa` e `meus_telefones`
   não são chamadas por ninguém, vivem DENTRO das políticas, e sem elas a
   leitura de `conversas` morre com `permission denied` para o escritório
   inteiro. As dez restantes não eram `definer` e já estavam neutralizadas pelo
   `revoke` das tabelas: sem permissão em tabela nenhuma, `anon` não lê nada
   por elas.
   **E a conferência por SQL tem um limite escrito lá**: ela roda sem sessão,
   então uma política do feitio `auth.uid() is not null AND pode_ver_conversa()`
   nem chega a chamar a função — passa na consulta e quebra para quem entra. A
   conferência de verdade é abrir o painel.
   **E aquele `revoke` tinha prazo**: a varredura seguinte mostrou que toda
   tabela, sequência e função NOVA em `public` nascia liberada para `anon`
   (`anon=arwdDxtm`), então a próxima tabela criada reabriria tudo, calada. A
   herança foi fechada em `sql/2026-09-a-tabela-nova-nao-nasce-aberta.sql` —
   só para `anon`; `authenticated` continua herdando o que sempre herdou, e
   tabela nova segue servindo o painel sem passo extra. Ao criar tabela, o que
   continua sendo obrigatório é a POLÍTICA junto.
   **E ela estava aberta de novo em 22/10** — 15 tabelas e 13 funções com
   poder de dono abertas para `anon`. Fechada pela ponte no script 032, com a
   conferência guardada: ver "Quem não entrou não alcança nada (script 032,
   22/10)".
6. **Cache curto em mídia derruba o atendimento** (21/08/2026): a biblioteca do
   Supabase manda `max-age=3600` quando ninguém diz nada, então de hora em hora
   cada atendente rebaixava todas as fotos e áudios das conversas que abrisse.
   Com oito pessoas rolando conversas o dia inteiro e mais de 1 GB guardado, a
   franquia de banda zerou e o workspace foi suspenso. Hoje é um ano e
   `immutable` (`CACHE_DA_MIDIA`), o que é seguro porque o endereço é
   `recebidos/{messageid}` e o messageid não se repete — aquele endereço nunca
   aponta para outro conteúdo.
7. **O balde `anexos` é PÚBLICO de propósito** (14/09/2026), e isto não é
   descuido: medido, são **4.187 arquivos e 1.996 MB**, com ~40 MB entrando por
   dia. Fechá-lo obriga a endereço assinado, e o bilhete do endereço assinado
   **muda a cada vez que é gerado** — para o navegador é outro endereço, então o
   cache de um ano (`CACHE_DA_MIDIA`, com `immutable`) deixa de valer e cada
   foto é rebaixada de novo, por pessoa, a cada expiração. É exatamente o que
   zerou a banda em 21/08 e suspendeu o workspace. O `immutable` **é** o
   conserto daquilo; o endereço assinado o desfaz por construção.
   O que se ganharia é menor do que parece: o endereço é
   `anexos/recebidos/{messageid}`, que não se adivinha — a exposição real é
   "quem tem o link", e não "qualquer um", como era na vista `equipe` (onde
   foram medidas 21 linhas abertas). **Se um dia precisar mudar, o caminho não é
   trocar por endereço assinado e torcer**: é medir a banda primeiro e
   provavelmente servir os arquivos pela ponte, com sessão conferida e cache
   longo preservado.
   O que mudou junto: a política era `ALL` — qualquer pessoa logada podia
   **APAGAR** procuração e contrato, e nada no código apaga arquivo. Hoje são
   três políticas (ler, mandar, regravar) e DELETE não é de ninguém. Ver
   `sql/2026-09-o-deposito-de-anexos.sql`.
   **O balde `avatares` também fica público, e por outro motivo.** O script
   tentou fechá-lo e se recusou, porque a conferência dentro do bloco achou
   fotos de perfil apontando para lá — **medido: 7 das 35**. Fechá-lo teria
   quebrado sete rostos na tela, em silêncio. Decidido em 14/09 deixar como
   está: são fotos de perfil DA EQUIPE, não de cliente, e mover tudo para o
   outro balde reapontando os endereços é risco real por uma porta pequena. O
   que esse episódio ensina vale mais do que a decisão: **a conferência dentro
   do bloco é o que impediu o estrago** — sem ela, o `update` teria passado e as
   fotos sumiriam sem nenhuma mensagem.
8. Chatwoot foi tentado antes e **abandonado** — estourava os 512 MB do plano free (precisa ~2 GB). Não sugerir voltar para ele sem discutir custo.

## Pendências / próximos passos

- ~~Mídias em alta resolução~~ e ~~enviar anexos pelo painel~~ — **as duas foram
  feitas**, e esta lista ficou meses dizendo o contrário. Isso tem custo: em
  11/09 uma sessão leu a lista em vez do código e recomendou refazer o que já
  estava pronto. **Ao terminar algo daqui, risque na mesma entrega.**
  - Enviar: `/send/media` cobre imagem, vídeo, áudio (`ptt`), documento e
    figurinha, com `replyid` e `docName`, e um segundo caminho em base64 para
    quando o endereço público do Storage é recusado.
  - Receber: `baixarMidiaRecebida` procura a rota de download (três endereços,
    por POST e por GET), **lembra o par que serviu** para não martelar o
    serviço, e guarda no Storage (`anexos`) com cache de um ano e `immutable`.
    A porta `/anexos/resgatar` preenche os vazios do passado — e **depende de
    `IMPORT_TOKEN`**, que sem existir recusa todo mundo.
  - **Em aberto, e é empírico, não de programação**: neste servidor as três
    rotas responderam 405 ao POST (medido em 11/09, nos 35 anexos vazios do
    escritório). As tentativas por GET entraram depois e ainda não foram
    confirmadas com anexo de verdade.
- **E-mails (Gmail)**: fase futura, fora do escopo atual.
- Recursos de UX: "Digitando…" (`delay`), marcar como lida (`readmessages`).

## Fluxo de trabalho — PRs (REGRA IMPORTANTE do Rodrigo)

- **Cada entrega/pedido deve ir numa PR NOVA.** Nunca reutilizar nem estender uma PR já mesclada.
- **Mesclar não pede o OK dele** — dito em 01/11: *"Não fica me pedindo ok,
  sempre que estiver tudo certo é só mesclar, não precisa de permissão para
  isso."* "Tudo certo" quer dizer: as provas verdes no último commit da PR, sem
  conflito com a `main`, e nenhum comentário ou revisão esperando resposta. Com
  PR nos dois repositórios, **a da ponte entra primeiro**. Mesclou, conta-se a
  ele o que entrou no ar.
- **O que continua sendo dele é a decisão sobre o conteúdo**, e não o merge.
  O merge publica sozinho e o script de `sql/automaticos/` roda na subida: um
  script que reescreve dado de produção sem volta pede a pergunta ANTES (ver
  "As senhas voltam ao histórico (script 039, 29/10)"). Com uma pergunta dessas
  em aberto, não está "tudo certo".
- Mesclada a PR, a rodada seguinte é **sempre uma PR nova** (não empilhar em cima da anterior).
- Fluxo por rodada: recomeçar a branch a partir da `main` mais recente
  (`git fetch origin main && git checkout -B <branch> origin/main`), aplicar a mudança,
  commit, push, **abrir uma PR nova**, esperar a prova ficar verde e mesclar.
- Passo a passo (SQL, o que conferir depois de publicar, etc.) vai **no chat**, não na descrição da PR.
