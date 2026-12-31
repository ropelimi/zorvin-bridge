# O CRM do Zorvin (30/12)

Para o cliente que não tem sistema próprio de CRM: os contatos com o nome salvo
no celular, e a ficha de cada um, dentro do Zorvin. A Ropelimi é a primeira.

**Estes scripts não rodam sozinhos.** Os de `sql/automaticos` rodam em todos os
clientes; o CRM é só de quem o liga.

## Ligar num cliente

1. rode `001-o-crm-do-zorvin.sql` no banco dele (SQL Editor da Supabase). A
   última linha tem de dizer `sem_ficha = 0`;
2. na ponte dele, na Render, ponha `CRM_PROPRIO` = `ligado` e publique;
3. no painel aparece **Contatos** na barra lateral. "Trazer pelo WhatsApp"
   confere antes e só muda depois do sim.

Desligar é tirar a variável: a tela some, e os nomes trazidos ficam.

## O que ele nunca faz

Apagar contato, trocar nome escrito à mão no Zorvin, juntar conversas, ou
passar por cima de empresa e e-mail já preenchidos.

## Quem vê

Quem enxerga o contato enxerga a ficha: as regras perguntam a `contatos`. Uma
permissão por usuário para ver todos os contatos ou não muda só lá.
