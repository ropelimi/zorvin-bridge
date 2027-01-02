// UM SUPABASE DE MENTIRA, EM HTTP — para rodar a ponte DE VERDADE contra ele.
//
// A ponte não tinha teste nenhum. Testá-la trocando o cliente do Supabase por
// um objeto falso obrigaria a mexer no `index.js` só para poder testá-lo — e um
// código que só é testável depois de alterado não está sendo testado.
//
// Aqui o caminho é outro: sobe um servidor que FALA o mesmo protocolo do
// Supabase (PostgREST + GoTrue + Storage), e a ponte roda sem saber. Ela cria o
// cliente dela, faz as consultas dela, e o que responde é isto.
//
// Cobre o que a ponte usa: select com filtros e junções embutidas, insert,
// upsert com `on_conflict`, patch, delete, a API de admin do Auth e o Storage.
import http from "node:http";
import crypto from "node:crypto";

const eq = (a, b) => String(a ?? "") === String(b ?? "");

/** Converte o valor de um filtro do PostgREST ("eq.5", "in.(1,2)") no teste. */
function testeDoFiltro(bruto) {
  // `not.` INVERTE O QUE VEM DEPOIS. É como o PostgREST escreve `.not('col',
  // 'is', null)`: `col=not.is.null`.
  //
  // Sem isto, "not" caía no `default` e o filtro era IGNORADO — a bancada
  // devolvia tudo e a conferência passava por não haver filtro nenhum, e não
  // por o filtro estar certo. Um verde que fala de outro assunto.
  if (String(bruto).startsWith("not.")) {
    const dentro = testeDoFiltro(String(bruto).slice(4));
    return (v) => !dentro(v);
  }
  const [op, ...resto] = String(bruto).split(".");
  const valor = resto.join(".");
  switch (op) {
    case "eq":  return (v) => eq(v, valor);
    case "neq": return (v) => !eq(v, valor);
    // DATA NÃO É NÚMERO, e `gt`/`gte` fingiam que era: `Number("2026-09-10…")`
    // é `NaN`, e toda comparação com `NaN` é falsa. Quer dizer que um
    // `.gte('criado_em', …)` — o filtro de "dos últimos sete dias" — devolvia
    // LISTA VAZIA na bancada, sempre. A prova que dependesse dele estaria
    // medindo o defeito da bancada em vez do da ponte.
    //
    // `lt` e `lte`, logo abaixo, já faziam certo desde sempre; estes dois é que
    // ficaram para trás.
    case "gt":  return (v) => (isNaN(Number(valor)) ? String(v) > valor : Number(v) > Number(valor));
    case "gte": return (v) => (isNaN(Number(valor)) ? String(v) >= valor : Number(v) >= Number(valor));
    case "lt":  return (v) => (isNaN(Number(valor)) ? String(v) < valor : Number(v) < Number(valor));
    case "lte": return (v) => (isNaN(Number(valor)) ? String(v) <= valor : Number(v) <= Number(valor));
    case "is":  return (v) => (valor === "null" ? v == null : String(v) === valor);
    case "in": {
      const lista = valor.replace(/^\(|\)$/g, "").split(",").map((x) => x.replace(/^"|"$/g, ""));
      return (v) => lista.some((x) => eq(v, x));
    }
    case "like":
    case "ilike": {
      const re = new RegExp("^" + valor.replace(/[.*+?^${}()|[\]\\]/g, "\\$&").replace(/%/g, ".*") + "$", "i");
      return (v) => re.test(String(v ?? ""));
    }
    default: return () => true;
  }
}

/** O valor de uma coluna, ou de um CAMINHO DENTRO DE UM JSON, como o PostgREST
 *  lê: `corpo->message->>messageType`. `->` desce e continua JSON; `->>` desce
 *  e devolve TEXTO — um booleano vira "true", um objeto vira o JSON dele.
 *
 *  Sem isto, um filtro por caminho caía em `linha["corpo->message->>tipo"]`,
 *  que não existe: a consulta devolvia lista vazia, e a prova de uma rotina
 *  que lê a caixa de entrada por tipo de mensagem mediria a bancada (26/10). */
export function valorDoCaminho(linha, chave) {
  const k = String(chave);
  if (!k.includes("->")) return linha[k];
  const partes = k.split(/(->>|->)/);
  let v = linha[partes[0]];
  for (let i = 1; i < partes.length; i += 2) {
    const op = partes[i], nome = partes[i + 1];
    v = v && typeof v === "object" ? v[nome] : undefined;
    if (op === "->>" && i === partes.length - 2) {
      if (v === undefined || v === null) return null;
      return typeof v === "object" ? JSON.stringify(v) : String(v);
    }
  }
  return v;
}

/** As tabelas em que a leitura devolve só as colunas pedidas (ver o GET). */
const COM_PROJECAO = new Set(["notas", "zorvin_captacao"]);

/** As escolhas do `select` que são CAMINHO de JSON, com o nome que voltam:
 *  `mid:corpo->message->>messageid` volta como `mid`; sem apelido, como a
 *  última chave do caminho — que é o que o PostgREST faz. */
function caminhosDoSelect(sel) {
  return String(sel || "").split(",").map((x) => x.trim()).filter((x) => x.includes("->"))
    .map((x) => {
      const m = x.match(/^(\w+):(.*)$/);
      const caminho = m ? m[2] : x;
      const nome = m ? m[1] : caminho.split(/->>|->/).pop();
      return { nome, caminho };
    });
}

/** `select=id, contato:contato_id (numero)` → o que trazer e o que juntar. */
function lerSelect(sel, esquema) {
  const embutidos = [];
  // Tira os parênteses para achar as junções, uma a uma.
  const re = /(\w+):(\w+)\s*\(([^)]*)\)/g;
  let m;
  while ((m = re.exec(sel || "")) !== null) {
    embutidos.push({ apelido: m[1], coluna: m[2], campos: m[3].split(",").map((s) => s.trim()) });
  }
  return { embutidos };
}

// COLUNA QUE NÃO EXISTE: O POSTGREST RECUSA A CONSULTA INTEIRA.
// ---------------------------------------------------------------------------
//
// Este falso guarda objetos JavaScript. Pedir um campo que nenhum deles tem
// devolvia `undefined` e seguia adiante — quer dizer, QUALQUER PROVA PODIA
// PASSAR PEDINDO UMA COLUNA QUE O BANCO DE VERDADE NÃO TEM. É a lacuna mais
// perigosa que uma bancada pode ter: ela não deixa um teste falhar por engano,
// ela deixa o teste passar por engano.
//
// E não é hipótese. Foi exatamente assim que a subida das notas ficou meses
// sem funcionar: o painel pedia `contatos.vantoro_cliente_id`, a coluna não
// existia no Supabase, o PostgREST recusava a consulta INTEIRA, e o código
// descia para o conjunto antigo de colunas sem que ninguém visse erro. Aqui, a
// mesma consulta passava verde.
//
// O de verdade responde 400 com `42703`, e a consulta inteira morre — não é um
// campo que vem nulo, é a leitura que não acontece. É esse comportamento que
// dispara os defeitos, e é ele que este falso passa a imitar.
//
// COMO ELE SABE QUAIS COLUNAS EXISTEM: pela união de duas coisas.
//
//   1. AS CHAVES DAS LINHAS que a montagem deu;
//   2. A LISTA ABAIXO, para as colunas que existem no banco e que uma amostra
//      pode não mencionar.
//
// A LISTA PRECISA EXISTIR, e isso foi medido: deduzir só das linhas recusou 81
// consultas CORRETAS numa rodada — `permissoes.telefone_id`, `conversas.arquivada`,
// `fila_envio.enviando_em`, `usuarios.foto_url`, `notas.vantoro_atividade_id`.
// Todas essas colunas existem lá; o que não existe é uma amostra que as
// mencione, porque numa amostra de três linhas quase toda coluna está vazia.
//
// Uma amostra incompleta é normal e não deve reprovar nada — obrigar cada
// montagem a listar a tabela inteira só faria as pessoas encherem as amostras
// de `null` até o falso calar a boca, que é ruído sem informação.
//
// QUANDO UMA COLUNA NOVA ENTRAR NO BANCO, ela entra aqui junto. O sintoma de
// esquecer é claro e imediato: a prova reprova dizendo o nome exato da coluna.
// É o erro barato — o caro é o contrário, e é o que existia antes.
const COLUNAS_DO_BANCO = {
  // as do 088: com a tabela em COM_PROJECAO, a leitura pede colunas que a
  // linha plantada pela prova não traz (o `erro`, 18/12)
  zorvin_captacao: ["aluno_id", "contato_id", "conversa_id", "advogado_id", "fila_id", "dados",
                    "situacao", "informado", "tentativas", "erro", "enfileirada_em", "enviada_em",
                    "respondeu_em", "saiu_em", "atualizado_em"],
  contatos: ["id", "numero", "nome", "nome_zorvin", "foto_url", "vantoro_cliente_id",
             "vantoro_nome", "criado_em", "atualizado_em"],
  conversas: ["id", "contato_id", "advogado_id", "arquivada", "fixada", "favorita",
              "nao_lidas", "ultima_mensagem", "ultima_em", "ultima_atividade", "criado_em"],
  // AS COLUNAS QUE A PONTE USA, e não a tabela inteira do banco. A lista serve
  // para o falso saber recusar o que não existe; uma coluna real que a ponte
  // nunca toca não faz falta aqui, e inventá-la de memória seria pior.
  //
  // Esta linha estava incompleta e o defeito ficou ESCONDIDO pelas amostras: a
  // união com as chaves das linhas gravadas durante a prova cobria o que
  // faltava, então uma consulta a `tipo` passava por causa das linhas que a
  // própria ponte tinha acabado de inserir. Uma prova que lesse `tipo` ANTES de
  // qualquer inserção teria reprovado sem motivo.
  mensagens: ["id", "conversa_id", "origem", "tipo", "texto", "criado_em",
              "id_uazapi", "status", "midia_url", "midia_mime", "midia_nome",
              "midia_segundos", "enviado_por", "enviado_por_id",
              "enviado_por_foto", "apagada", "apagada_pelo_contato", "reacoes",
              "resposta_previa", "resposta_autor", "responder_id_uazapi",
              "transcricao", "transcrita_em",
              // O AVISO AUTOMÁTICO (script 037).
              "automatica",
              // A RESPOSTA DO QUAZAR À NOITE, VALENDO (script 059).
              "pelo_quazar",
              // A MENSAGEM QUE SAIU DO "SUGERIR RESPOSTA" (script 060).
              "sugestao_quazar"],
  notas: ["id", "conversa_id", "texto", "autor", "criado_em", "apagada_em",
          "vantoro_atividade_id", "atualizado_em",
          // O ANEXO DA NOTA (script 053).
          "midia_url", "midia_tipo", "midia_mime", "midia_nome"],
  advogados: ["id", "nome", "numero", "departamento_id", "foto_url", "ativo", "token"],
  usuarios: ["id", "login", "email", "nome", "admin", "ativo", "foto_url",
             // QUEM SÓ VÊ A FILA RESTRITA (script 094).
             "so_encaminhadas"],
  permissoes: ["id", "usuario_id", "departamento_id", "telefone_id"],
  departamentos: ["id", "nome", "slug", "cor", "ordem", "ativo"],
  // `status`, `aviso_vantoro_id` e `enviado_em` existem lá desde os avisos de
  // audiência; a rodada das respostas aos avisos lê por elas antes de qualquer
  // linha que as mencione.
  fila_envio: ["id", "conversa_id", "texto", "estado", "criado_em", "enviando_em",
               "tentativas", "erro", "tentar_em", "agendada_para",
               "status", "aviso_vantoro_id", "enviado_em",
               // O MOTIVO DA FALHA, que existe desde a primeira fila. A conferência
               // do aviso que já está na fila (auditoria de 27/10) o lê antes de
               // qualquer linha que o mencione.
               "erro_detalhe",
               // A RESPOSTA DO QUAZAR À NOITE, VALENDO (script 059).
               "pelo_quazar",
               // A MENSAGEM QUE SAIU DO "SUGERIR RESPOSTA" (script 060).
               "sugestao_quazar",
               // QUEM A MENSAGEM MARCA NUM GRUPO (script 093).
               "mencoes"],
  // A etiqueta pendurada numa conversa. A ponte passou a escrever aqui quando
  // a etiqueta virou coisa do CONTATO — e não da caixa em que ele falou.
  conversa_tags: ["id", "conversa_id", "tag_id"],
  // A CAIXA DE ENTRADA DO WEBHOOK. Declarada aqui para o falso saber recusar
  // uma coluna inventada: sem a lista, a tabela nasce da primeira gravação e
  // qualquer nome de coluna passaria — a prova aprovaria um campo que o banco
  // de verdade não tem.
  eventos_recebidos: ["id", "corpo", "recebido_em", "processado_em",
                      "processando_em", "tentativas", "erro"],
};

// A OUTRA LIMITAÇÃO, ESCRITA PARA NÃO VIRAR SURPRESA: numa tabela que não está
// na lista acima E não tem nenhuma linha, não há como saber nada, e aí nada é
// recusado. Uma prova que queira exercitar coluna inexistente numa tabela assim
// continua precisando do `quebrar`. Recusar por não saber seria pior:
// transformaria "não sei" em "não existe", e reprovaria consulta correta.
const RESERVADAS = new Set(["select", "order", "limit", "offset", "on_conflict", "or", "and", "columns"]);

/** As colunas de primeiro nível de um `select`, sem as junções embutidas. */
export function colunasDoSelect(sel) {
  // Tira `apelido:coluna(campos)` inteiro: a coluna da junção é conferida pelo
  // nome dela, que sobra na lista de fora depois deste corte.
  const semJuncoes = String(sel || "").replace(/(\w+):(\w+)\s*\([^)]*\)/g, "$2");
  // O CAMINHO DE JSON confere a COLUNA de onde ele sai (`corpo`), e não o
  // caminho inteiro, que nenhuma tabela tem como coluna.
  return semJuncoes.split(",").map((s) => s.trim())
    .map((s) => (s.includes("->") ? s.replace(/^\w+:/, "").split("->")[0].trim() : s))
    .filter((s) => s && s !== "*");
}

/** O erro do PostgREST, ou `null` quando está tudo bem.
 *
 *  `semColunas` é para imitar uma base ATRASADA — aquela em que o SQL ainda não
 *  foi rodado. É o estado mais interessante de todos, porque é o que estava
 *  acontecendo de verdade: a coluna existe no código e não no banco.
 */
export function recusarColunaInexistente(dados, tabela, pedidas, semColunas = {}) {
  const linhas = dados[tabela] || [];
  const declaradas = COLUNAS_DO_BANCO[tabela];
  // Nada sabido sobre a tabela: não há o que conferir.
  if (!linhas.length && !declaradas) return null;
  const existe = new Set(declaradas || []);
  for (const l of linhas) for (const k of Object.keys(l)) existe.add(k);
  for (const c of (semColunas[tabela] || [])) existe.delete(c);
  for (const c of pedidas) {
    if (!c || RESERVADAS.has(c) || existe.has(c)) continue;
    return {
      code: "42703",
      message: `column ${tabela}.${c} does not exist`,
      // O de verdade manda estes dois; a ponte já lê `message`, mas quem for
      // depurar uma prova vai procurar o resto aqui.
      details: null,
      hint: null,
    };
  }
  return null;
}

// O TETO DE MIL LINHAS.
//
// O PostgREST devolve no máximo 1000 linhas por consulta e NÃO avisa: a
// resposta vem com 1000 linhas e cara de resposta inteira. Quem escreveu
// `select(...)` sem paginar acha que leu tudo, e o que passar de mil some em
// silêncio. É o defeito que mais se repetiu neste projeto — apareceu no Painel,
// na busca, na lista de conversas, nos selos de não lidas, na agenda.
//
// Um falso que devolve tudo esconde justamente esse defeito: o teste passa aqui
// e quebra em produção, no dia em que a tabela cresce. Então este falso também
// corta em mil.
const TETO_POSTGREST = 1000;

export function subirFalsoSupabase({ tabelas, usuarios = [], porta = 0, aoGravar, quebrar, semColunas = {}, bilhetesQueFalham = 0, authNoChao = false, jwksAssimetrico = false,
                                    // A TABELA QUE AINDA NÃO FOI CRIADA — o SQL que
                                    // ninguém rodou. É o estado normal deste projeto no
                                    // dia seguinte a uma entrega, e sem poder imitá-lo
                                    // não há como provar que a ponte SEGUE FUNCIONANDO
                                    // sem ela. O falso criava a tabela sozinha na
                                    // primeira gravação, então esse caminho não existia
                                    // aqui — e é justamente ele que roda em produção
                                    // enquanto o SQL não é aplicado.
                                    semTabelas = [],
                                    // AS FUNÇÕES DO BANCO QUE A PROVA RESPONDE, por nome:
                                    // `{ nome: (corpo, dados) => ({ status, corpo }) }`.
                                    // A que não está aqui continua caindo no caminho de
                                    // sempre (vira "tabela"), como caía antes — e as
                                    // provas de antes não mudam de assunto por isso.
                                    rpcs = {},
                                    // O QUE JÁ ESTÁ NO DEPÓSITO quando a ponte sobe:
                                    // `{ "anexos/recebidos/x.pdf": tamanho }`. É o caso de
                                    // 22/10 — o arquivo guardado, e a ponte caída antes de
                                    // ligá-lo à mensagem. Sem poder começar assim, o
                                    // resgate depois de subir só seria provado com o
                                    // depósito vazio, que é o caso que não aconteceu.
                                    deposito = {} } = {}) {
  const dados = tabelas;                       // { nome: [linhas] }
  const contas = usuarios.slice();             // Auth
  const arquivos = new Map(Object.entries(deposito));   // Storage
  // A IMPRESSÃO DIGITAL de cada arquivo que subiu (sha256 dos bytes). O
  // tamanho sozinho não prova que o arquivo chegou inteiro e certo: um base64
  // decodificado aos pedaços com o corte no lugar errado dá o mesmo tamanho e
  // outro arquivo.
  const digitais = new Map();
  // O CABEÇALHO importa tanto quanto os bytes: é ele que decide se cada
  // navegador vai rebaixar o arquivo de novo daqui a uma hora ou daqui a um ano.
  const cabecalhosDeUpload = new Map();         // caminho → cache-control enviado
  const chamadas = [];                         // tudo o que a ponte pediu
  // De qual tabela cada coluna de junção aponta. Só o que a ponte usa.
  const esquema = { contato_id: "contatos", advogado_id: "advogados", conversa_id: "conversas",
                   departamento_id: "departamentos" };
  let seq = 1000;

  const servidor = http.createServer(async (req, res) => {
    const url = new URL(req.url, "http://x");
    const caminho = url.pathname;
    // OS BYTES, e não um texto montado aos pedaços: `corpo += pedaço` passa
    // cada pedaço por UTF-8, e um arquivo binário chegaria aqui estragado — o
    // depósito de mentira guardaria outro arquivo, e a impressão digital
    // acusaria a ponte por um defeito daqui.
    const pedacosDoCorpo = [];
    for await (const p of req) pedacosDoCorpo.push(p);
    const bruto = Buffer.concat(pedacosDoCorpo);
    let corpo = bruto.toString("utf8");
    const json = corpo ? (() => { try { return JSON.parse(corpo); } catch (_) { return null; } })() : null;
    // `autorizacao` vai junto: há rotas que leem COMO QUEM PEDIU (o bilhete da
    // pessoa, e não a chave da ponte), e é por ele que se prova que a regra de
    // acesso do banco foi consultada.
    chamadas.push({ metodo: req.method, caminho, busca: url.search, corpo: json,
                    autorizacao: req.headers.authorization || null });

    // `.single()` e `.maybeSingle()` pedem UM OBJETO, e não uma lista: o
    // cliente manda `Accept: application/vnd.pgrst.object+json` e espera o
    // objeto cru. Devolvendo lista, `dado.advogado` vem indefinido e a ponte lê
    // "conversa não encontrada" — foi assim que a primeira versão deste falso
    // reprovou a fila de envio inteira, que estava certa.
    const umSo = String(req.headers.accept || "").includes("pgrst.object");
    const responder = (codigo, obj) => {
      const corpoFinal = umSo && Array.isArray(obj) ? (obj.length ? obj[0] : null) : obj;
      if (umSo && Array.isArray(obj) && obj.length === 0) {
        res.writeHead(406, { "Content-Type": "application/json" });
        return res.end(JSON.stringify({ code: "PGRST116", message: "0 rows" }));
      }
      res.writeHead(codigo, { "Content-Type": "application/json" });
      res.end(corpoFinal === undefined ? "" : JSON.stringify(corpoFinal));
    };

    // ---------------- Auth ----------------
    // O AUTH INTEIRO NO CHÃO, que foi o que aconteceu em 19/08: o banco
    // respondendo em 168ms e o `/auth/v1/*` devolvendo uma página do
    // Cloudflare com "Error 521 — o servidor de origem não está respondendo".
    // Sem poder imitar isso aqui, o caminho que existe justamente para esse
    // dia seria código que ninguém nunca viu funcionar. Repare que é só o
    // Auth: as rotas de banco continuam respondendo, como continuaram lá.
    if (authNoChao && caminho.startsWith("/auth/v1/")) {
      res.writeHead(521, { "Content-Type": "text/html" });
      return res.end("<html><title>xnhc… | 521: Web server is down</title></html>");
    }
    // A LISTA PÚBLICA DE CHAVES. Vazia quer dizer "este projeto assina com o
    // segredo compartilhado de sempre"; com uma chave de curva elíptica
    // dentro, quer dizer que ele migrou — e aí os bilhetes que a ponte assina
    // deixam de valer.
    if (caminho === "/auth/v1/.well-known/jwks.json") {
      return responder(200, { keys: jwksAssimetrico
        ? [{ kty: "EC", crv: "P-256", alg: "ES256", kid: "abc", x: "x", y: "y" }]
        : [] });
    }
    if (caminho === "/auth/v1/user") {
      const jwt = String(req.headers.authorization || "").replace(/^Bearer /i, "");
      const u = contas.find((x) => x.jwt === jwt);
      if (!u) return responder(401, { message: "invalid claim" });
      return responder(200, { id: u.id, email: u.email, user_metadata: u.user_metadata || {} });
    }
    if (caminho === "/auth/v1/admin/users" && req.method === "POST") {
      const existe = contas.find((x) => eq(x.email, json.email));
      if (existe) return responder(422, { message: "User already registered" });
      const nova = { id: `u-${seq++}`, email: json.email, user_metadata: json.user_metadata || {} };
      contas.push(nova);
      return responder(200, nova);
    }
    if (caminho === "/auth/v1/admin/users" && req.method === "GET") {
      return responder(200, { users: contas, aud: "authenticated" });
    }
    if (caminho.startsWith("/auth/v1/admin/users/")) {
      const id = caminho.split("/").pop();
      const u = contas.find((x) => eq(x.id, id));
      if (!u) return responder(404, { message: "not found" });
      if (req.method === "PUT") Object.assign(u, json, { user_metadata: { ...(u.user_metadata || {}), ...(json.user_metadata || {}) } });
      return responder(200, u);
    }
    if (caminho === "/auth/v1/admin/generate_link") {
      // O AUTH QUE FALHA NA PRIMEIRA E RESPONDE NA SEGUNDA. É o que aconteceu
      // em produção: 20 segundos sem responder numa tentativa, pronto na
      // seguinte. Sem poder imitar isso, a segunda chance seria código que
      // ninguém nunca viu funcionar.
      if (bilhetesQueFalham > 0) { bilhetesQueFalham -= 1; return responder(500, { message: "auth indisponível" }); }
      // A FORMA É PLANA, como o GoTrue de verdade responde: `hashed_token` e
      // companhia no primeiro nível, junto com os campos do usuário. Quem
      // agrupa isso em `properties` é o cliente do Supabase, depois de receber.
      //
      // Aqui estava agrupado já — e por isso o cliente devolvia `properties`
      // vazio, a entrada falhava em "não consegui abrir a sessão", e NENHUM
      // teste pegava, porque nenhum chegava a entrar de verdade. Um falso que
      // responde numa forma que o de verdade não usa não está provando nada.
      const u = contas.find((x) => eq(x.email, json.email));
      return responder(200, {
        ...(u || {}),
        action_link: "http://x/verify?token=hash",
        email_otp: "000000",
        hashed_token: "hash-" + (u ? u.id : "x"),
        verification_type: json.type || "magiclink",
        redirect_to: "http://x/",
      });
    }
    if (caminho === "/auth/v1/verify" || caminho === "/auth/v1/token") {
      return responder(200, { access_token: "jwt-de-mentira", refresh_token: "r", user: contas[0] || null });
    }

    // ---------------- Storage ----------------
    if (caminho.startsWith("/storage/v1/object/")) {
      const chave = caminho.replace("/storage/v1/object/", "").replace(/^authenticated\//, "");
      if (req.method === "POST" || req.method === "PUT") {
        arquivos.set(chave, bruto.length);
        digitais.set(chave, crypto.createHash("sha256").update(bruto).digest("hex"));
        cabecalhosDeUpload.set(chave, String(req.headers["cache-control"] || ""));
        return responder(200, { Key: chave });
      }
      if (req.method === "GET") { res.writeHead(200); return res.end("bytes"); }
      // "ESTE ARQUIVO EXISTE?", pelo endereço público, sem baixar nada. O de
      // verdade responde 200 com o tamanho, e 400 ("Object not found") quando
      // não existe. O GET acima responde a qualquer chave, de propósito (as
      // provas antigas baixam arquivos que nunca subiram); a pergunta do HEAD,
      // não: respondendo sempre que sim, o resgate ligaria a mensagem a um
      // arquivo que não está lá.
      if (req.method === "HEAD") {
        const tamanho = arquivos.get(chave.replace(/^public\//, ""));
        if (tamanho === undefined) { res.writeHead(400); return res.end(); }
        res.writeHead(200, { "Content-Length": String(tamanho), "Content-Type": "application/octet-stream" });
        return res.end();
      }
    }

    // ---------------- Funções (RPC) ----------------
    // O PostgREST devolve o valor da função CRU — um `jsonb` volta como o
    // objeto, e não numa lista —, e é assim que a ponte o lê.
    if (caminho.startsWith("/rest/v1/rpc/")) {
      const nome = caminho.replace("/rest/v1/rpc/", "");
      if (rpcs[nome]) {
        const r = (await rpcs[nome](json, dados)) || {};
        res.writeHead(r.status || 200, { "Content-Type": "application/json" });
        return res.end(JSON.stringify(r.corpo === undefined ? null : r.corpo));
      }
    }

    // ---------------- PostgREST ----------------
    if (caminho.startsWith("/rest/v1/")) {
      const tabela = caminho.replace("/rest/v1/", "");
      if (!dados[tabela]) dados[tabela] = [];
      const linhas = dados[tabela];

      // Para provar o que acontece quando UMA escrita falha no meio de uma
      // rotina de várias. A rede cai, o banco recusa, o Supabase devolve 500 —
      // e o que importa é o estado em que a rotina deixa os dados.
      // A TABELA QUE NÃO EXISTE responde como o PostgREST responde: 42P01, e
      // não uma lista vazia. São coisas diferentes, e a ponte decide o que
      // fazer justamente olhando o código.
      if (semTabelas.includes(tabela)) {
        res.writeHead(404, { "Content-Type": "application/json" });
        return res.end(JSON.stringify({
          code: "42P01", message: `relation "public.${tabela}" does not exist`,
          details: null, hint: null,
        }));
      }

      if (quebrar) {
        const motivo = quebrar(req.method, tabela, url.search);
        if (motivo) {
          res.writeHead(500, { "Content-Type": "application/json" });
          return res.end(JSON.stringify({ message: String(motivo), code: "XX000" }));
        }
      }

      const filtros = [];
      // AS COLUNAS QUE ESTA CONSULTA ENCOSTA, guardadas para serem conferidas
      // logo abaixo. Ver `recusarColunaInexistente`.
      const pedidas = [];
      let ordem = null, limite = Infinity, deslocamento = 0, sel = "*";
      for (const [k, v] of url.searchParams.entries()) {
        if (k === "select") { sel = v; pedidas.push(...colunasDoSelect(v)); continue; }
        if (k === "order") {
          // VÁRIAS COLUNAS (`order=criado_em.desc,id.desc`), na ordem em que
          // vieram: a primeira manda, e as seguintes desempatam. Lida como uma
          // só, "desc,id" não era "desc" e a ordem saía ao contrário (24/11).
          ordem = v.split(",").map((parte) => { const [c, d] = parte.split("."); return { c, asc: d !== "desc" }; });
          pedidas.push(...ordem.map((o) => o.c)); continue;
        }
        if (k === "limit") { limite = Number(v); continue; }
        if (k === "offset") { deslocamento = Number(v); continue; }
        if (k === "on_conflict") continue;
        if (k === "or") {
          const partes = v.replace(/^\(|\)$/g, "").split(",");
          pedidas.push(...partes.map((p) => p.slice(0, p.indexOf("."))));
          filtros.push((l) => partes.some((p) => {
            const i = p.indexOf(".");
            return testeDoFiltro(p.slice(i + 1))(l[p.slice(0, i)]);
          }));
          continue;
        }
        pedidas.push(k.split("->")[0]);
        const teste = testeDoFiltro(v);
        filtros.push((l) => teste(valorDoCaminho(l, k)));
      }

      // COLUNA QUE NÃO EXISTE RECUSA A CONSULTA INTEIRA — como o de verdade.
      const recusa = recusarColunaInexistente(dados, tabela, pedidas, semColunas);
      if (recusa) {
        res.writeHead(400, { "Content-Type": "application/json" });
        return res.end(JSON.stringify(recusa));
      }

      const casam = () => linhas.filter((l) => filtros.every((f) => f(l)));

      // A CONTAGEM, que o PostgREST responde no cabeçalho `Content-Range`.
      //
      // `select('id', { count: 'exact', head: true })` quer dizer "não me mande
      // as linhas, me diga QUANTAS são" — e isso vira, na rede, um HTTP HEAD
      // com `Prefer: count=exact`. Foi MEDIDO, não suposto:
      //
      //     método : HEAD
      //     headers: [['prefer', 'count=exact']]
      //
      // Este falso não tratava HEAD: a consulta caía no fim do arquivo e o
      // cliente recebia contagem indefinida. Uma conferência sobre contagem
      // passaria medindo zero — verde falando de outro assunto.
      //
      // O NÚMERO É O TOTAL QUE CASA COM O FILTRO, e não o que caberia numa
      // página. É justamente essa diferença — "quantos existem" contra "quantos
      // vieram" — que faz alguém pedir a contagem em vez de contar a resposta.
      if (req.method === "HEAD") {
        const total = casam().length;
        res.writeHead(200, {
          "Content-Type": "application/json",
          "Content-Range": `0-${Math.max(total - 1, 0)}/${total}`,
        });
        return res.end();
      }

      if (req.method === "GET") {
        let saida = casam();
        // AS TABELAS QUE RESPONDEM SÓ O QUE FOI PEDIDO, como o PostgREST.
        // Aqui toda leitura devolvia a linha inteira, e uma consulta que pedisse
        // `id, texto` recebia também `midia_url`: a ponte que lesse a nota pelas
        // colunas de antes passava na prova e, em produção, não saberia que a
        // nota tem anexo (05/11, a volta da nota do Vantoro). Só nas tabelas da
        // lista, para não mudar o que as outras provas medem.
        if (COM_PROJECAO.has(tabela) && sel.trim() !== "*") {
          const pedidasAqui = colunasDoSelect(sel);
          if (!pedidasAqui.includes("*")) {
            saida = saida.map((l) => Object.fromEntries(pedidasAqui.filter((c) => c in l).map((c) => [c, l[c]])));
          }
        }
        if (ordem) saida = saida.slice().sort((a, b) => {
          for (const o of ordem) {
            const x = a[o.c], y = b[o.c];
            const cmp = x === y ? 0 : (x > y ? 1 : -1);
            if (cmp) return o.asc ? cmp : -cmp;
          }
          return 0;
        });
        saida = saida.slice(deslocamento, deslocamento + Math.min(limite, TETO_POSTGREST));
        // O QUE O SELECT PEDE DE DENTRO DE UM JSON volta com o nome pedido. A
        // linha inteira continua vindo junto, como sempre veio aqui — só o
        // caminho é acrescentado.
        const caminhos = caminhosDoSelect(sel);
        if (caminhos.length) {
          saida = saida.map((l) => {
            const copia = { ...l };
            for (const c of caminhos) copia[c.nome] = valorDoCaminho(l, c.caminho);
            return copia;
          });
        }
        const { embutidos } = lerSelect(sel, esquema);
        if (embutidos.length) {
          saida = saida.map((l) => {
            const copia = { ...l };
            for (const e of embutidos) {
              const alvo = (dados[esquema[e.coluna]] || []).find((x) => eq(x.id, l[e.coluna]));
              copia[e.apelido] = alvo ? Object.fromEntries(e.campos.map((c) => [c, alvo[c]])) : null;
            }
            return copia;
          });
        }
        return responder(200, saida);
      }

      if (req.method === "POST") {
        // A GRAVAÇÃO NOVA SÓ RECUSA QUANDO A PROVA PEDE (`"POST mensagens"`, 02/01):
        // `semColunas` sozinho nunca valeu aqui, e há provas que contam com isso.
        const falta = (semColunas[`POST ${tabela}`] || []).find((c) => [].concat(json || []).some((l) => c in l));
        if (falta) {
          res.writeHead(400, { "Content-Type": "application/json" });
          return res.end(JSON.stringify({ code: "PGRST204", message: `Could not find the '${falta}' column of '${tabela}' in the schema cache` }));
        }
        const novas = Array.isArray(json) ? json : [json];
        const conflito = url.searchParams.get("on_conflict");
        const merge = String(req.headers.prefer || "").includes("merge-duplicates");
        const ignora = String(req.headers.prefer || "").includes("ignore-duplicates");
        const gravadas = [];
        for (const n of novas) {
          let alvo = null;
          if (conflito) alvo = linhas.find((l) => conflito.split(",").every((c) => eq(l[c], n[c])));
          if (alvo) {
            if (merge) Object.assign(alvo, n);
            if (!ignora || merge) gravadas.push(alvo);
            continue;
          }
          const linha = { id: n.id != null ? n.id : seq++, ...n };
          linhas.push(linha);
          gravadas.push(linha);
        }
        if (aoGravar) aoGravar(tabela, gravadas, "POST");
        return responder(201, gravadas);
      }

      if (req.method === "PATCH") {
        // GRAVAR NUMA COLUNA QUE NÃO EXISTE TAMBÉM RECUSA.
        //
        // `semColunas` só valia para LEITURA, e isso deixava de fora toda uma
        // família de caminhos: o código tem vários "se a coluna não existir,
        // grava sem ela" (erro_motivo, editada, apagada, enviado_por…), e
        // nenhum deles tinha como ser exercitado — a bancada aceitava a
        // gravação e o desvio nunca rodava. Uma prova que dissesse "sem a
        // coluna, tudo como antes" passaria sem que nada disso fosse verdade.
        //
        // Só as colunas DECLARADAS ausentes são recusadas, e não toda coluna
        // desconhecida: a lista de `COLUNAS_DO_BANCO` é parcial de propósito, e
        // recusar o que não está nela derrubaria provas que escrevem colunas
        // reais que ninguém listou.
        const ausentes = semColunas[tabela] || [];
        const proibida = Object.keys(json || {}).find((c) => ausentes.includes(c));
        if (proibida) {
          res.writeHead(400, { "Content-Type": "application/json" });
          return res.end(JSON.stringify({
            code: "42703", message: `column ${tabela}.${proibida} does not exist`,
            details: null, hint: null,
          }));
        }
        const alvos = casam();
        alvos.forEach((l) => Object.assign(l, json));
        if (aoGravar) aoGravar(tabela, alvos, "PATCH");
        return responder(200, alvos);
      }

      if (req.method === "DELETE") {
        const alvos = casam();
        alvos.forEach((l) => { const i = linhas.indexOf(l); if (i >= 0) linhas.splice(i, 1); });
        return responder(200, alvos);
      }
    }

    responder(404, { message: "não implementado: " + req.method + " " + caminho });
  });

  return new Promise((resolve) => {
    servidor.listen(porta, "127.0.0.1", () => {
      resolve({
        url: `http://127.0.0.1:${servidor.address().port}`,
        dados, contas, arquivos, digitais, cabecalhosDeUpload, chamadas,
        parar: () => new Promise((r) => servidor.close(r)),
      });
    });
  });
}

// UM VANTORO DE MENTIRA — o dono da permissão.
//
// Quem pode ver o quê é decidido no Vantoro; a ponte só copia a decisão para
// dentro do Zorvin. Para conferir essa cópia sem um Vantoro de verdade, basta
// alguém que responda `/usuarios` com a mesma forma que ele responde.
// `naoJson` faz este Vantoro responder o que uma HOSPEDAGEM responde quando o
// serviço não está lá: uma página, e não os dados. É o caso real de 21/08 — o
// workspace suspenso por consumo devolvendo HTML —, que a ponte resumia a
// "Resposta inválida do Vantoro" e emendava com "confira o token".
//   naoJson: { status: 503, corpo: "<html>…</html>" }
export function subirFalsoVantoro({ usuarios = [], porta = 0, demora = 0, naoJson = null,
                                    dormeAsPrimeiras = 0,
                                    // O QUE ELE RESPONDE NA CLASSIFICAÇÃO.
                                    //
                                    // Isto faltava, e o falso respondia `{ok:true}` seco — sem
                                    // `frente`. A ponte lia `resposta.frente` como indefinida e não
                                    // gravava etiqueta nenhuma, então a conversa terminava com
                                    // `frente = null` e NENHUMA prova reclamava. Um falso que não
                                    // responde como o de verdade esconde exatamente o que ele
                                    // deveria expor.
                                    classificar = { frente: "DESCONHECIDA", cliente: null },
                                    // Os avisos de audiência que este Vantoro tem para entregar.
                                    avisos = [],
                                    // OS CLIENTES QUE ELE ACHA, e o motivo de existirem aqui:
                                    // enquanto `/clientes/buscar` caía no `{ok:true}` seco, nada
                                    // que dependa da FORMA da resposta da busca podia ser provado
                                    // — e é dela que o painel tira nome e telefone para oferecer
                                    // "começar conversa".
                                    clientes = [],
                                    // AS PRIMEIRAS N RESPOSTAS AOS AVISOS levam a página de erro
                                    // do Vantoro acordando — e a ponte tem de tentar de novo na
                                    // rodada seguinte, e não perder a resposta do cliente.
                                    respostasQueFalham = 0,
                                    // O Vantoro de ANTES da rota: as primeiras N respostas levam o
                                    // 404 de página do Django, e não o 404 em JSON do aviso que
                                    // não existe.
                                    respostasSemRota = 0,
                                    // Os avisos que o Vantoro diz não conhecer (404 em JSON).
                                    avisosQueNaoExistem = [],
                                    // COMO ELE LÊ CADA RESPOSTA: `(corpo) => resposta`. Sem isto, o
                                    // Vantoro de ANTES da leitura da IA — confirmou, e sem dizer
                                    // `lida_pela_ia` —, que é o que faz a ponte não perguntar à IA.
                                    lerResposta = null,
                                    // O AVISO FICA NA LISTA ATÉ O DESFECHO, como no de verdade
                                    // (`audiencias/api.py`, `pendentes`: os de status PENDENTE).
                                    // Sem isto, cada aviso é entregue uma vez só — e o defeito de
                                    // 27/10, o aviso que a ponte tentava enfileirar de novo a cada
                                    // rodada porque o Vantoro não tinha ouvido o desfecho, não
                                    // tinha como aparecer aqui. Ligado só nas cenas que o medem,
                                    // para não mudar a conta de pedidos das outras.
                                    pendentesAteODesfecho = false,
                                    // AS PRIMEIRAS N CONFIRMAÇÕES ("/enviado") respondem 500.
                                    desfechosQueFalham = 0,
                                    // A FICHA que `GET /clientes/:id` devolve — é dela que a ponte
                                    // lê o "antes" de uma edição do cadastro.
                                    ficha = null,
                                    // A HOSPEDAGEM PEDINDO PAUSA (05/11): as primeiras N chamadas
                                    // (só as do caminho que casar com `recusaSo`, se vier) levam o
                                    // 429 em PÁGINA que a Render devolve, com o `Retry-After` que
                                    // a cena escolher. O 429 do próprio Vantoro vem em JSON, e é
                                    // outra coisa: o da senha.
                                    recusaAsPrimeiras = 0, recusaRetryAfter = null, recusaSo = null,
                                    // QUEM PEDE ATENÇÃO (25/11): a lista de `GET /clientes/atencao`.
                                    // Sem ela, o Vantoro de ANTES da rota: o 404 de página do Django.
                                    // Uma função responde por si: `() => ({ status, corpo })`.
                                    atencao = null,
                                    // AS ETIQUETAS (27/11): a lista de `GET /clientes/etiquetas`,
                                    // com a mesma régua de `atencao`.
                                    etiquetas = null } = {}) {
  // `dormeAsPrimeiras` imita a Render hibernando: as N primeiras chamadas
  // levam uma página de erro NA HORA, e a partir daí o serviço está de pé.
  let aindaDormindo = dormeAsPrimeiras;
  // Contador de atividades, para cada nota receber um id diferente — dois ids
  // iguais esconderiam uma nota gravada em cima da outra.
  let atividades = 0;
  const recebidas = [];
  const lista = usuarios.slice();
  const servidor = http.createServer(async (req, res) => {
    const url = new URL(req.url, "http://x");
    let corpo = "";
    for await (const p of req) corpo += p;
    const json = corpo ? (() => { try { return JSON.parse(corpo); } catch (_) { return corpo; } })() : null;
    // A CONSULTA (`?cpf=...`) ENTRA JUNTO. Ela guardava só o caminho, e havia
    // rota cujo pedido inteiro vai na consulta — "de quem é este CPF" é uma —,
    // então a prova não tinha como conferir o que foi perguntado. Ficava
    // aprovando "chegou ao Vantoro" sem saber COM O QUÊ.
    recebidas.push({ metodo: req.method, caminho: url.pathname, corpo: json,
                     busca: url.search || "", autorizacao: req.headers.authorization || null });
    if (demora) await new Promise((r) => setTimeout(r, demora));
    if (recusaAsPrimeiras > 0 && (!recusaSo || recusaSo.test(url.pathname))) {
      recusaAsPrimeiras -= 1;
      const cab = { "Content-Type": "text/html; charset=utf-8", server: "cloudflare", "cf-ray": "falso-429-GRU" };
      if (recusaRetryAfter != null) cab["Retry-After"] = String(recusaRetryAfter);
      res.writeHead(429, cab);
      return res.end("<!DOCTYPE html><html><head><title>Too Many Requests</title></head>"
        + "<body>Too many requests</body></html>");
    }
    if (aindaDormindo > 0) {
      aindaDormindo -= 1;
      res.writeHead(502, { "Content-Type": "text/html" });
      return res.end("<html><body>Service is starting</body></html>");
    }
    if (naoJson) {
      res.writeHead(naoJson.status || 503, { "Content-Type": naoJson.tipo || "text/html" });
      return res.end(naoJson.corpo === undefined
        ? "<html><body>Service Suspended</body></html>" : naoJson.corpo);
    }
    if (respostasQueFalham > 0 && /\/avisos\/[^/]+\/resposta$/.test(url.pathname)) {
      respostasQueFalham -= 1;
      res.writeHead(502, { "Content-Type": "text/html" });
      return res.end("<html><body>Service is starting</body></html>");
    }
    if (respostasSemRota > 0 && /\/avisos\/[^/]+\/resposta$/.test(url.pathname)) {
      respostasSemRota -= 1;
      res.writeHead(404, { "Content-Type": "text/html" });
      return res.end("<h1>Not Found</h1><p>The requested resource was not found on this server.</p>");
    }
    if (desfechosQueFalham > 0 && /\/avisos\/[^/]+\/enviado$/.test(url.pathname)) {
      desfechosQueFalham -= 1;
      res.writeHead(500, { "Content-Type": "application/json" });
      return res.end(JSON.stringify({ ok: false, erro: "o Vantoro tossiu" }));
    }
    if (avisosQueNaoExistem.some((id) => url.pathname.endsWith(`/avisos/${id}/resposta`))) {
      res.writeHead(404, { "Content-Type": "application/json" });
      return res.end(JSON.stringify({ ok: false, erro: "Aviso não encontrado." }));
    }
    if (url.pathname === "/clientes/etiquetas") {
      if (etiquetas === null) {
        res.writeHead(404, { "Content-Type": "text/html" });
        return res.end("<!doctype html><html><head><title>Not Found</title></head><body><h1>Not Found</h1></body></html>");
      }
      const r = typeof etiquetas === "function" ? etiquetas() : { status: 200, corpo: { ok: true, clientes: etiquetas } };
      res.writeHead(r.status || 200, { "Content-Type": "application/json" });
      return res.end(JSON.stringify(r.corpo));
    }
    if (url.pathname === "/clientes/atencao") {
      if (atencao === null) {
        res.writeHead(404, { "Content-Type": "text/html" });
        return res.end("<!doctype html><html><head><title>Not Found</title></head><body><h1>Not Found</h1></body></html>");
      }
      const r = typeof atencao === "function" ? atencao() : { status: 200, corpo: { ok: true, clientes: atencao } };
      res.writeHead(r.status || 200, { "Content-Type": "application/json" });
      return res.end(JSON.stringify(r.corpo));
    }
    res.writeHead(200, { "Content-Type": "application/json" });
    if (url.pathname === "/usuarios") return res.end(JSON.stringify({ ok: true, usuarios: lista }));
    if (ficha && req.method === "GET" && /^\/clientes\/[^/]+$/.test(url.pathname) && url.pathname !== "/clientes/buscar") {
      return res.end(JSON.stringify({ ok: true, cliente: ficha }));
    }

    // A BUSCA DE CLIENTES, com o recorte `leve` como o Vantoro de verdade faz.
    //
    // O leve devolve só id, nome, cpf, telefone, telefone2 e email, e MARCA
    // cada ficha com `leve:true` — campo ausente ali quer dizer "não pedi", e
    // nunca "o cliente não tem". Um falso que devolvesse tudo nos dois casos
    // aprovaria uma ponte que pede o resumo curto e uma que não pede.
    if (url.pathname === "/clientes/buscar") {
      const leve = ["1", "true", "sim"].includes(url.searchParams.get("leve") || "");
      const achados = clientes.map((c) => (leve
        ? { id: c.id, nome: c.nome, cpf: c.cpf, telefone: c.telefone,
            telefone2: c.telefone2, email: c.email, leve: true }
        : c));
      return res.end(JSON.stringify({ ok: true, encontrado: achados.length > 0,
                                      total: achados.length, clientes: achados }));
    }

    // OS AVISOS DE AUDIÊNCIA — o caminho AUTOMÁTICO.
    //
    // Faltava aqui, e por isso ele não tinha prova nenhuma: é o Vantoro que
    // pede, a ponte que escolhe a linha e manda, sem ninguém no meio. Justamente
    // o caminho onde um defeito sai para o cliente sem passar por uma tela.
    //
    // O `/enviado` e o `/erro` são a volta: a ponte diz ao Vantoro o que
    // aconteceu com cada aviso, e é por ele que se sabe que um aviso NÃO saiu.
    if (url.pathname.endsWith("/avisos/pendentes")) {
      const devolver = avisos.slice();
      if (!pendentesAteODesfecho) avisos.length = 0;
      return res.end(JSON.stringify({ ok: true, avisos: devolver }));
    }
    if (/\/avisos\/[^/]+\/(enviado|erro)$/.test(url.pathname)) {
      if (pendentesAteODesfecho) {
        const id = url.pathname.split("/").slice(-2)[0];
        const i = avisos.findIndex((a) => String(a.id) === id);
        if (i >= 0) avisos.splice(i, 1);
      }
      return res.end(JSON.stringify({ ok: true }));
    }
    // A RESPOSTA DO CLIENTE AO AVISO, respondida como o Vantoro de verdade
    // (`audiencias/api.py`, rota `api_aviso_resposta`).
    if (/\/avisos\/[^/]+\/resposta$/.test(url.pathname)) {
      if (lerResposta) return res.end(JSON.stringify({ ok: true, ...lerResposta(json || {}) }));
      return res.end(JSON.stringify({ ok: true, nova: true, entendida_como: "CONFIRMOU",
                                      marcou_confirmou: true, confirmou: "Sim" }));
    }

    // A CONFERÊNCIA DA SENHA. É o Vantoro quem responde se a pessoa é quem diz
    // ser — a ponte não guarda senha nenhuma. Sem esta rota aqui, a entrada
    // nunca chegava aos passos seguintes na bancada, e eles ficavam sem prova.
    if (url.pathname === "/auth/login") {
      const quem = lista.find((u) => String(u.login) === String(json && json.login));
      if (!quem) {
        res.writeHead(401, { "Content-Type": "application/json" });
        return res.end(JSON.stringify({ ok: false, erro: "Login ou senha incorretos." }));
      }
      return res.end(JSON.stringify({ ok: true, usuario: quem }));
    }

    // A NOTA, RESPONDIDA COMO O VANTORO DE VERDADE RESPONDE: com o id da
    // atividade que ela virou (`core/api.py`, rota `api_cliente_nota`).
    //
    // Isto não é enfeite. É por esse id que a ponte grava
    // `notas.vantoro_atividade_id`, e é essa marca que faz o retroativo rodado
    // duas vezes não subir tudo de novo. Enquanto este de mentira respondia
    // `{ok:true}` seco, a ponte certa parecia errada na bancada.
    if (/^\/clientes\/[^/]+\/nota$/.test(url.pathname)) {
      atividades += 1;
      return res.end(JSON.stringify({ ok: true, criada: true,
                                      atividade: { id: atividades, processo_id: null } }));
    }

    // QUEM É A PESSOA DO OUTRO LADO — cliente, parte contrária, lead.
    // O formato é o que a ponte lê em `definirFrente`: `frente` e, quando há
    // cadastro, o `cliente` com id e nome.
    if (url.pathname === "/contatos/classificar") {
      return res.end(JSON.stringify({ ok: true, ...classificar }));
    }

    res.end(JSON.stringify({ ok: true }));
  });
  return new Promise((resolve) => {
    servidor.listen(porta, "127.0.0.1", () => {
      resolve({
        url: `http://127.0.0.1:${servidor.address().port}`,
        recebidas, usuarios: lista,
        parar: () => new Promise((r) => servidor.close(r)),
      });
    });
  });
}

// Uma Uazapi de mentira: aceita tudo e anota o que recebeu.
//
// `historico` é o que ela devolve em /message/find, paginado como a de verdade.
// `sufixo` é a terminação de chatid que ela reconhece — a Uazapi varia entre
// `@s.whatsapp.net` e `@c.us` conforme a versão, e a ponte descobre qual é
// tentando as duas.
//
// `rotaDeDownload` é a única rota de download que responde; as outras devolvem
// 404, como as que não existem naquela versão. É por isso que dá para MEDIR
// quantas tentativas perdidas a ponte faz por mídia.
export function subirFalsaUazapi({
  porta = 0, historico = [], sufixo = "@s.whatsapp.net",
  // A AGENDA DO CELULAR (30/12): a lista que `/contacts/list` pagina. Com
  // `agendaAntiga`, a rota com páginas não existe e só `GET /contacts` responde.
  agenda = null, agendaAntiga = false, agendaFalha = null,
  rotaDeDownload = "/message/downloadmedia", arquivo = null,
  // A rota atende e diz que a mensagem NÃO TEM arquivo. O texto é o da Uazapi
  // de verdade; passar outro serve para provar que a ponte só para diante das
  // frases que ela reconhece, e insiste em todo o resto.
  recusaDefinitiva = null,
  // Como o envio falha, quando se quer que ele falhe: `{ status, corpo }`.
  // É o único jeito de exercitar a tradução do motivo do erro sem depender de
  // uma Uazapi de verdade recusando uma mensagem.
  falharEnvio = null,
  // Como o `/chat/read` responde, por endereço: `(number) => ({ status, corpo })`.
  // Devolver `null` é o de sempre (200).
  aoMarcarLida = null,
  // A foto de perfil, e por qual rota ela é servida. Como no download de
  // mídia, a rota varia com a versão do servidor — as outras devolvem 404, e é
  // isso que faz a ponte ter de procurar (e faz o teste medir se ela procura).
  // `null` em `rotaDeFoto` é o servidor em que NENHUMA serve.
  rotaDeFoto = "/chat/details",
  foto = { imagePreview: "https://falsa/mini.jpg", imgUrl: "https://falsa/cheia.jpg" },
  // O que o endereço direto (`/files/…`) devolve. `null` é o endereço que já
  // não serve mais — que é o caso realista de um resgate tardio demais.
  arquivoPorEndereco = Buffer.from("%PDF-1.4 um documento de mentira"),
  // QUANTO O DOWNLOAD DEMORA A RESPONDER, em milissegundos.
  //
  // Na Uazapi de verdade isto não é zero nunca: ela vai buscar o arquivo nos
  // servidores do WhatsApp, e uma foto de celular são alguns megabytes. Com a
  // bancada respondendo instantaneamente, uma lentidão que existe em produção
  // não aparece em prova nenhuma — foi exatamente o que aconteceu, e o relato
  // veio de quem usa ("demora para aparecer o arquivo na conversa"), não daqui.
  //
  // Com o botão, dá para MEDIR: quanto tempo passa entre o webhook chegar e a
  // mensagem existir no banco, que é o instante em que a bolha nasce na tela.
  demoraDoDownload = 0,
  // QUANTO O ENVIO DEMORA A RESPONDER, em milissegundos.
  //
  // Serve para segurar um ciclo da fila aberto e ver o que acontece com um
  // pedido que chega no MEIO dele. Com a bancada respondendo na hora, o ciclo
  // começa e termina antes de qualquer outra coisa acontecer, e um toque
  // perdido durante o ciclo não tem como aparecer em prova nenhuma.
  demoraDoEnvio = 0,
  // QUANTAS VEZES O DOWNLOAD RESPONDE 200 SEM ARQUIVO DENTRO.
  //
  // É a falha que a bancada não sabia imitar, e é a do relato de 10/09: o
  // servidor ATENDE — não é 404, não é queda de rede —, devolve um JSON e
  // dentro dele não vem arquivo nenhum. A Uazapi vai buscar o arquivo nos
  // servidores do WhatsApp na hora do pedido, e falhar uma vez e servir na
  // seguinte é comportamento normal dela.
  //
  // Com `rotaDeDownload: null` imitava-se só o outro caso, o do servidor que
  // não responde — e os dois caminhos, dentro da ponte, eram diferentes.
  falhasDeDownload = 0,
  // O tipo e o nome do que o download devolve. A bancada só sabia devolver
  // foto, então o caminho do DOCUMENTO — que é o do relato — nunca foi
  // exercitado com um arquivo de verdade chegando.
  mimeDoDownload = "image/jpeg",
  // QUAL MÉTODO O DOWNLOAD ACEITA.
  //
  // MEDIDO no servidor do escritório, em 11/09: `POST /message/downloadmedia`
  // responde 405 — "método não permitido" —, nas 35 mensagens sem exceção. O
  // endereço existe; o POST é que não serve ali. A bancada só sabia imitar
  // servidor que aceita POST, então a rota preferida da ponte podia estar
  // quebrada em produção desde sempre sem reprovar uma prova sequer.
  //
  // O corpo da recusa também é de verdade: é nele que a Uazapi diz o que
  // queria receber, e era ele que a ponte jogava fora.
  metodoDoDownload = "POST",
  // COMO O ARQUIVO VEM NA RESPOSTA DO DOWNLOAD.
  //
  // "base64" é o arquivo dentro do JSON (`file`), que é o que esta bancada
  // sempre fez. "endereco" é o JSON trazendo só um endereço (`fileURL`), e o
  // arquivo servido nele — a outra forma que a ponte sabe ler. Não se sabe
  // qual das duas a Uazapi do escritório usa (a resposta não fica guardada
  // em lugar nenhum), então a prova da memória passa pelas duas.
  formatoDoDownload = "base64",
  // A RESPOSTA SEM TAMANHO NO CABEÇALHO, mandada aos pedaços. É o caminho em
  // que a ponte não sabe o tamanho antes de ler, e tem de contar enquanto lê.
  respostaEmPedacos = false,
  // O JSON COM AS BARRAS ESCAPADAS (`\/` no lugar de `/`), como alguns
  // servidores mandam.
  // Dentro do base64 isso troca os bytes de lugar, e é por isso que a ponte
  // volta ao `JSON.parse` inteiro quando vê uma barra invertida no campo.
  escaparBarras = false,
  // O NOME DO ARQUIVO DENTRO DA RESPOSTA DO DOWNLOAD (`fileName`). Com uma
  // letra fora do latim — o travessão que o Word põe no lugar do hífen —, o
  // JSON inteiro vira texto de dois bytes por letra no JavaScript. É o caso
  // em que ler o JSON do jeito de sempre custa mais caro.
  nomeNaResposta = null,
  // UMA ISCA DENTRO DA RESPOSTA: um texto longo, com um dos nomes que a
  // ponte procura, num campo DE DENTRO do JSON e antes do arquivo de
  // verdade — a miniatura que uma resposta poderia trazer junto. A leitura
  // direta acha os nomes pelos bytes, em qualquer lugar, e tem de escolher o
  // mesmo campo que o `JSON.parse` de sempre escolheria.
  // `{ nome: "data", bytes }` põe o arquivo em `base64`; `{ nome: "file",
  // bytes }`, em `file`, o mesmo nome da isca. E `{ forma: "nome-antes",
  // bytes }` é o primeiro nível com um nome de arquivo curto em `file`, a
  // isca em `data` e o arquivo no endereço: o caminho de sempre pega o
  // endereço, porque `file` vem antes na ordem e não é arquivo.
  isca = null,
} = {}) {
  const recebidas = [];
  let downloadsFalhados = 0;
  // QUANTOS DOWNLOADS ESTÃO NO AR AO MESMO TEMPO, e o máximo que já
  // estiveram. A memória da ponte é a medida que importa, mas depende do
  // coletor de lixo; quantos arquivos ela baixa juntos, não — é o número que
  // diz, sem depender de nada, se a fila por tamanho está de pé.
  let downloadsNoAr = 0;
  let picoDeDownloadsJuntos = 0;
  const contarDownload = (res) => {
    downloadsNoAr++;
    picoDeDownloadsJuntos = Math.max(picoDeDownloadsJuntos, downloadsNoAr);
    res.on("close", () => { downloadsNoAr--; });
  };
  const ROTAS_DE_DOWNLOAD = ["/message/downloadmedia", "/message/download", "/downloadmedia"];
  const servidor = http.createServer(async (req, res) => {
    const url = new URL(req.url, "http://x");
    let corpo = "";
    for await (const p of req) corpo += p;
    const json = (() => { try { return JSON.parse(corpo); } catch (_) { return corpo; } })();
    recebidas.push({ caminho: req.url, corpo: json, quando: Date.now() });
    const responder = (codigo, obj) => {
      res.writeHead(codigo, { "Content-Type": "application/json" });
      res.end(JSON.stringify(obj));
    };

    if (demoraDoEnvio > 0 && /^\/send\//.test(url.pathname)) {
      await new Promise((r) => setTimeout(r, demoraDoEnvio));
    }

    if (falharEnvio && /^\/send\//.test(url.pathname)) {
      res.writeHead(falharEnvio.status || 400, { "Content-Type": "application/json" });
      return res.end(typeof falharEnvio.corpo === "string"
        ? falharEnvio.corpo : JSON.stringify(falharEnvio.corpo || {}));
    }

    if (url.pathname === "/message/find") {
      const pedido = json || {};
      if (!String(pedido.chatid || "").endsWith(sufixo)) return responder(200, { messages: [] });
      const de = Number(pedido.offset || 0);
      const quantas = Number(pedido.limit || 100);
      return responder(200, { messages: historico.slice(de, de + quantas) });
    }

    if (url.pathname === "/chat/read") {
      const r = aoMarcarLida ? aoMarcarLida(String((json && json.number) || "")) : null;
      if (r) return responder(r.status || 200, r.corpo || {});
      return responder(200, { response: "Chat read status updated successfully" });
    }
    if (agenda && /^\/contacts(\/list)?$/.test(url.pathname)) {
      const emErro = (codigo) => { res.writeHead(codigo, { "Content-Type": "application/json" }); return res.end(JSON.stringify({ error: "de mentira" })); };
      if (agendaFalha) return emErro(agendaFalha);
      if (url.pathname === "/contacts") return req.method === "GET" ? responder(200, agenda) : emErro(405);
      if (agendaAntiga) return emErro(404);
      const de = Number((json && json.offset) || 0), quantas = Number((json && json.limit) || 100);
      return responder(200, { contacts: agenda.slice(de, de + quantas), totalDeviceContacts: agenda.length,
        pagination: { totalRecords: agenda.length, limit: quantas, offset: de, hasMore: de + quantas < agenda.length, nextOffset: de + quantas } });
    }

    const ROTAS_DE_FOTO = ["/chat/details", "/chat/GetNameAndImageURL", "/contact/picture"];
    if (ROTAS_DE_FOTO.includes(url.pathname)) {
      if (url.pathname !== rotaDeFoto) return responder(404, { erro: "não existe nesta versão" });
      return responder(200, foto);
    }

    // AOS PEDAÇOS, sem `Content-Length`: o Node manda em "chunked".
    const mandarAosPedacos = (codigo, tipo, corpo) => {
      const tudo = Buffer.isBuffer(corpo) ? corpo : Buffer.from(corpo);
      res.writeHead(codigo, { "Content-Type": tipo });
      const PEDACO = 256 * 1024;
      for (let i = 0; i < tudo.length; i += PEDACO) res.write(tudo.subarray(i, i + PEDACO));
      return res.end();
    };

    // O ENDEREÇO QUE O DOWNLOAD DEVOLVE quando o formato é "endereco".
    if (url.pathname.startsWith("/baixar-arquivo/")) {
      contarDownload(res);
      const bytes = arquivo || Buffer.from("uma-foto-de-mentira".repeat(20));
      if (respostaEmPedacos) return mandarAosPedacos(200, mimeDoDownload, bytes);
      res.writeHead(200, { "Content-Type": mimeDoDownload });
      return res.end(bytes);
    }

    // O ARQUIVO SERVIDO POR ENDEREÇO DIRETO. É o que a Uazapi manda no
    // `FileURL` de um `messages_update`, e é por onde o resgate do anexo vazio
    // passa. Sem isto, a prova do resgate provaria só a intenção.
    if (url.pathname.startsWith("/files/")) {
      if (arquivoPorEndereco === null) { res.writeHead(404); return res.end("sumiu"); }
      res.writeHead(200, { "Content-Type": "application/pdf" });
      return res.end(arquivoPorEndereco);
    }

    if (ROTAS_DE_DOWNLOAD.includes(url.pathname)) {
      if (url.pathname !== rotaDeDownload) return responder(404, { erro: "não existe nesta versão" });
      if (req.method !== metodoDoDownload) {
        res.writeHead(405, { "Content-Type": "application/json" });
        return res.end(JSON.stringify({ error: `use ${metodoDoDownload} aqui` }));
      }
      contarDownload(res);
      if (demoraDoDownload > 0) {
        await new Promise((r) => setTimeout(r, demoraDoDownload));
      }
      // A RECUSA DEFINITIVA — a rota funcionando e dizendo NÃO.
      //
      // É diferente de tudo o que estava aqui. `falhasDeDownload` imita a
      // Uazapi que ATENDE e não traz o arquivo (passageiro, e a ponte insiste
      // com razão). Isto imita a que atende e diz que a mensagem não TEM
      // arquivo — medido em 11/09, nos anexos vazios do escritório:
      //
      //     400 {"error":"Message does not contain downloadable media"}
      //
      // Sem este estado, a bancada não tinha como exercitar a diferença, e um
      // painel que insistisse para sempre passaria igual a um que para.
      if (recusaDefinitiva) {
        res.writeHead(400, { "Content-Type": "application/json" });
        return res.end(JSON.stringify({ error: String(recusaDefinitiva) }));
      }
      // ATENDE, E NÃO TRAZ NADA. O corpo é o que a Uazapi devolve quando não
      // conseguiu o arquivo no WhatsApp: uma resposta de sucesso sem arquivo.
      if (downloadsFalhados < falhasDeDownload) {
        downloadsFalhados++;
        return responder(200, { status: "ok", mimetype: mimeDoDownload });
      }
      const idPedido = (json && json.id) || url.searchParams.get("id") || "x";
      const doArquivo = (arquivo || Buffer.from("uma-foto-de-mentira".repeat(20))).toString("base64");
      const resposta = formatoDoDownload === "endereco"
        ? { mimetype: mimeDoDownload,
            fileURL: `http://127.0.0.1:${servidor.address().port}/baixar-arquivo/${encodeURIComponent(idPedido)}` }
        : isca && isca.forma === "nome-antes"
          ? { file: "contrato.pdf", data: isca.bytes.toString("base64"), mimetype: mimeDoDownload,
              fileURL: `http://127.0.0.1:${servidor.address().port}/baixar-arquivo/${encodeURIComponent(idPedido)}` }
        : isca
          ? { mensagem: { conteudo: { [isca.nome]: isca.bytes.toString("base64") } },
              mimetype: mimeDoDownload,
              [isca.nome === "file" ? "file" : "base64"]: doArquivo }
          : { mimetype: mimeDoDownload,
              ...(nomeNaResposta ? { fileName: nomeNaResposta } : {}),
              file: doArquivo };
      const texto = escaparBarras ? JSON.stringify(resposta).replace(/\//g, "\\/") : JSON.stringify(resposta);
      if (respostaEmPedacos) return mandarAosPedacos(200, "application/json", texto);
      res.writeHead(200, { "Content-Type": "application/json" });
      return res.end(texto);
    }

    responder(200, { id: "uazapi-" + recebidas.length, messageid: "uazapi-" + recebidas.length });
  });
  return new Promise((resolve) => {
    servidor.listen(porta, "127.0.0.1", () => {
      resolve({
        url: `http://127.0.0.1:${servidor.address().port}`,
        recebidas,
        picoDeDownloadsJuntos: () => picoDeDownloadsJuntos,
        // O SERVIDOR VOLTA A SERVIR, no meio da prova.
        //
        // É o caso do resgate: o arquivo não veio naquele minuto e vem agora.
        // Sem poder mudar de ideia, a única prova possível seria a de um
        // servidor que nunca serve — e aí "não resgatou" não distingue "a
        // porta não funciona" de "não havia arquivo para trazer".
        servirDownloadDeNovo: (mime) => {
          rotaDeDownload = "/message/downloadmedia";
          if (mime) mimeDoDownload = mime;
          downloadsFalhados = falhasDeDownload;
        },
        parar: () => new Promise((r) => servidor.close(r)),
      });
    });
  });
}
