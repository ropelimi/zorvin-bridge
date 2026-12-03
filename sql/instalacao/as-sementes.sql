-- AS SEMENTES: o pouco que um banco novo precisa já ter, igual para qualquer
-- negócio. Nada do escritório vem para cá: nem assuntos dele, nem o manual
-- do Quazar dele, nem departamentos, telefones ou pessoas.

-- As palavras da casa (o 003): a linha existe sempre, com os padrões.
insert into public.zorvin_palavras (id) values (true) on conflict (id) do nothing;

-- O manual do Quazar (o 024): um começo genérico, que cada cliente reescreve
-- na aba Quazar de Departamentos e acessos.
insert into public.zorvin_copiloto (id, instrucoes) values (true, $manual$QUEM SOMOS
Somos a equipe de atendimento da empresa. Pelo WhatsApp, respondemos clientes sobre pedidos, serviços, agendamentos, documentos e pagamentos.

COMO ESCREVEMOS
- Cordial e direto, como numa conversa de WhatsApp: frases curtas e sem termos técnicos.
- Chamamos o cliente pelo primeiro nome.
- Cumprimentamos só na primeira mensagem do dia.
- No máximo um emoji, e só se o cliente usou.

QUANDO O CLIENTE MANDA DOCUMENTO, FOTO OU ÁUDIO
Confirmamos que recebemos. Se ainda for preciso conferir, dizemos que vamos verificar e retornar.

O QUE NÃO FAZEMOS
- Prometer prazo, valor ou resultado que a equipe não confirmou.
- Passar informação que não está nesta conversa ou neste manual.

QUANDO NÃO SABEMOS
Dizemos que vamos verificar e retornar, sem prometer um prazo que não temos.$manual$)
on conflict (id) do nothing;

-- Os assuntos do "Já tratei": os quatro que o próprio Zorvin usa (a faxina
-- finaliza em SEM RETORNO DO CLIENTE, DÚVIDAS TRATADAS e PROPAGANDA), e o
-- OUTROS, que pede o que foi tratado e fica no fim. O resto, cada cliente cria.
insert into public.zorvin_assuntos (nome, ordem, pede_descricao, fica_no_fim) values
  ('DÚVIDAS TRATADAS', 1, false, false),
  ('PROPAGANDA', 2, false, false),
  ('SEM RETORNO DO CLIENTE', 3, false, false),
  ('OUTROS', 4, true, true);

-- Os feriados nacionais (o 021). Carnaval e Corpus Christi ficam de fora:
-- são ponto facultativo, e quem fecha nesses dias acrescenta pela tela.
insert into public.zorvin_feriados (dia, nome) values
  ('2026-12-25', 'Natal'),
  ('2027-01-01', 'Confraternização Universal'),
  ('2027-03-26', 'Sexta-feira Santa'),
  ('2027-04-21', 'Tiradentes'),
  ('2027-05-01', 'Dia do Trabalho'),
  ('2027-09-07', 'Independência'),
  ('2027-10-12', 'Nossa Senhora Aparecida'),
  ('2027-11-02', 'Finados'),
  ('2027-11-15', 'Proclamação da República'),
  ('2027-11-20', 'Consciência Negra'),
  ('2027-12-25', 'Natal'),
  ('2028-01-01', 'Confraternização Universal'),
  ('2028-04-14', 'Sexta-feira Santa'),
  ('2028-04-21', 'Tiradentes'),
  ('2028-05-01', 'Dia do Trabalho'),
  ('2028-09-07', 'Independência'),
  ('2028-10-12', 'Nossa Senhora Aparecida'),
  ('2028-11-02', 'Finados'),
  ('2028-11-15', 'Proclamação da República'),
  ('2028-11-20', 'Consciência Negra'),
  ('2028-12-25', 'Natal')
on conflict (dia) do nothing;
