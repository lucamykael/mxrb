# Portabilidade real entre Ruby, TypeScript e Mendix

## Editar páginas exportadas

Uma página exportada para `app/pages/*.rb` é uma projeção mais enxuta do seu
documento Mendix, então a compilação aplica suas edições ao documento em vez de
reconstruí-lo. A exportação guarda o código de cada página em
`.mxrb/page_baselines/`. Uma página igual à sua base deixa o documento intocado.
Caso contrário, a compilação avalia as duas versões e aplica só as diferenças:

- o título e a classe e o estilo da página ou de um widget;
- o caption de um widget, nas traduções que tinham o texto antigo. As outras línguas
  ficam como estão, então revise-as depois de mudar um caption;
- remover um widget e reordenar widgets do mesmo pai.

Qualquer outra mudança faz a compilação falhar, indicando a página e o campo:
adicionar um widget, movê-lo para outro pai, papéis, a fonte de dados, outras opções
de widget, como colunas de grid, e remover ou renomear a página. Comentários e
formatação não mudam nada.

O frontend React lê o mesmo Ruby. Um projeto sem bases, exportado antes disso, mantém
seus documentos até ser exportado de novo, e `.mxrb/preserve_native_pages` desliga
esse comportamento para um projeto que mantém páginas só de runtime. Um projeto
vinculado ao Studio Pro
sincroniza pelo `project.rb`, cujas declarações de página são a fonte do documento.

Layouts e snippets em `app/presentation/` seguem as mesmas regras, com as bases em
`.mxrb/presentation_baselines/`. Mudar parâmetros ou variáveis de um snippet faz a
compilação falhar, assim como editar um menu, imagem ou ícone, ou adicionar ou
remover uma declaração.

## Páginas, widgets e actions do mobile nativo

Uma página em layout nativo (`Forms$NativeLayoutContent`) é exportada como o
widget de apresentação `native_layout`, com `layout_type`, `show_bottom_bar` e
`sidebar` e as regiões `content`, `header` (o placeholder do cabeçalho à
direita) e `sidebar`; o conteúdo da página preenche o placeholder em tempo de
requisição como em qualquer layout. O navegador renderiza essa página num shell
de telefone (`.mxrb-phone-shell`): uma coluna na largura de um telefone com o
título da página e os widgets do cabeçalho no topo, o conteúdo, a sidebar quando
o layout tem uma e, quando o layout a mostra, a bottom bar do perfil de
navegação nativo (`navigation.profiles[].bottom_bar`, legendas, ícones de glyph
ou de coleção, página aberta marcada). A navegação web fica fora dessas páginas.

Os pluggable widgets do Native Mobile Resources renderizam por adaptadores web
guiados pelas próprias propriedades (`NativeWidgets.tsx`,
`NativeDataWidgets.tsx`, `NativeSignature.tsx`): accordion, activity indicator,
animation (keyframes CSS por família, com a ação pós-animação no tempo da
animação), app events (load, unload, resume, online e offline com seus timeouts,
timer único ou em intervalo), background gradient e image, badge, bottom sheet
(modal com itens básicos ou conteúdo customizado a partir do atributo gatilho,
ou expansível pelos conteúdos small, large e fullscreen), carousel, floating
action button com botões secundários, gallery (conteúdo por objeto, colunas,
paginação, pull down, placeholder vazio e o text filter da galeria com seus
operadores), image (estática, dinâmica, URL ou ícone), intro screen (slides,
indicadores, padrões de botões, atributo do slide ativo), list view swipe
(arrasto do ponteiro ou setas revelam botões ou disparam a ação do swipe),
gráficos pie/doughnut, bar, column e line pelo adaptador de gráficos, popup menu,
QR code (codificador em `qrCode.ts`, modo byte, nível L, versões 1 a 10,
verificado contra qrencode e zbar), radio buttons a partir da enumeração,
repeater, signature (traços do ponteiro salvos como PNG no objeto de imagem),
video player e web view (iframe, mensagens para a página). Três ficam
aproximados e dizem isso no relatório de portabilidade: maps lista os marcadores
estáticos e dinâmicos com lugar, ação ou link do OpenStreetMap; notifications
recebe só as notificações que a própria aplicação exibe ou agenda; feedback
mantém o formulário no navegador.

As JavaScript actions do Native Mobile Resources, verificadas por digest do
fonte como as do Nanoflow Commons, registram adaptadores de navegador
(`nativeMobileActions.ts`) no lugar do fonte React Native: clipboard, vibração,
conexão, informações do dispositivo, teclado, cor da status bar, badge do app,
in-app browser, download de arquivo, biblioteca de fotos, som, biometria
(confirmação do navegador; suporte via autenticador da plataforma), foto (input
de arquivo, redimensionada pela qualidade, gravada pela API de arquivos),
notificações (exibidas, agendadas e canceladas com a Notification API e
entregues ao widget Notifications), permissões genéricas e de notificação, e
parse de URL em objeto. Token de push e deep link sem handler chamável rejeitam
com erro claro. Uma action cujo fonte importa pacote React Native e não tem
adaptador verificado agora falha a exportação (`JavaScript actions target React
Native and have no web adapter: …`) em vez de embarcar um nanoflow que quebra no
navegador.

Validado no projeto de testes do Native Mobile Resources: exportação, relatório
de portabilidade, gate da aplicação Ruby, 440 testes de frontend e as páginas
nativas no Chromium.

## Predicados OQL: `LIKE`, `IN`, `DISTINCT` e `HAVING`

Views e consultas tabulares aceitam `LIKE`/`NOT LIKE` com `%` e `_`, e
`IN`/`NOT IN` com listas de literais. Como no Mendix 11.12.1, strings são
comparadas sem diferenciar maiúsculas em `=`, `!=`, `<`, `<=`, `>`, `>=`,
`LIKE`, `IN`, `GROUP BY`, `DISTINCT`, `MIN`, `MAX` e `ORDER BY`. `NOT IN` com
`NULL` na lista não retorna linhas; `LIKE NULL` equivale a `LIKE ''`; a string
vazia e `NULL` continuam valores e grupos distintos. `SELECT DISTINCT` e
`HAVING` com agregações, colunas agrupadas, `AND`, `OR`, `NOT` e `IS NULL`
funcionam; `HAVING` exige `GROUP BY`. A primeira linha salva representa um grupo
ou valor distinto que difere apenas por maiúsculas.

O Mendix rejeita `ESCAPE`, `BETWEEN`, `<>`, `HAVING` sem `GROUP BY` e colunas
dentro de `IN`; o MXRB também os rejeita. Funções, `CAST`, `CASE` e aritmética
estão descritos em Expressões OQL. A comparação de maiúsculas usa
`downcase` do Ruby; collations fora de ASCII não estão certificadas.

As 37 consultas foram executadas pelo MxBuild e pelo Runtime oficiais do Mendix
11.12.1 instalados no Linux, com `script/oql_native_oracle`, sem VM Windows. Duas
execuções nativas deram o mesmo resultado, idêntico ao Ruby nas views, nos
microflows interpretados e na aplicação exportada com acesso ao MPR proibido.
[Evidência](../evidence/oql-predicates-2026-10-09.json).

## Ações de dados em nanoflows

Nanoflows exportados para TypeScript executam `Retrieve` do banco (XPath, ordenação,
primeiro objeto, `limit`/`offset`) e por associação, `Commit`, `Delete`, `Rollback`,
operações de lista (`Head`, `Tail`, `Union`, `Intersect`, `Subtract`, `Contains`,
`Sort`, `Find`/`Filter` por atributo ou expressão), `Aggregate` e loops (`for each`,
`while`, `break`, `continue`). O retrieve do banco roda no servidor Ruby, que aplica
XPath, ordem e regras de acesso; variáveis do XPath (`$minimo`, `$objeto`) seguem em
`xpath_variables`, com leitura autorizada dos objetos. Como no cliente Mendix
11.12.1, o `Sort` de lista põe vazios por último nas duas direções, a média de uma
lista vazia é vazia e a soma é 0. Mensagens de log agora substituem `{1}`. Antes,
49 dos 183 nanoflows do corpus de projetos reais usavam alguma dessas ações e falhavam.

`script/client_native_oracle` executa o mesmo fixture no cliente oficial (MxBuild e
Runtime do Linux, Chromium headless) e no app Ruby exportado: os 15 casos coincidem.
[Evidência](../evidence/nanoflow-data-actions-2026-10-09.json).

## Expressões em nanoflows

O cliente Mendix avalia expressões de nanoflow em JavaScript, não em Java, e o
avaliador TypeScript exportado segue essa semântica, medida no cliente 11.12.1:
`trim` remove todos os brancos Unicode (inclusive NBSP), `toLowerCase('İ')` dá
`i̇`, `substring(texto, início, tamanho)` nunca falha fora do intervalo,
`find`/`findLast` são `indexOf`/`lastIndexOf`, `replaceAll`/`replaceFirst`/`isMatch`
usam expressões regulares do JavaScript (`(?i)` é inválido, `isMatch` exige o texto
inteiro) com substituição literal (`$1` não é interpretado), `urlEncode` é
`encodeURIComponent` e `urlDecode` lê `+` como espaço. Argumentos vazios valem `''`,
`'a' + empty` é `'a'` e números concatenados viram texto. Também são avaliados
`getCaption`/`getKey` (com tradução pelo idioma da página), os tokens
`[%CurrentDateTime%]` e `[%BeginOf…%]`/`[%EndOf…%]` de minuto, hora, dia, mês e ano
(fim = início do período seguinte menos 1 ms, no fuso da sessão ou UTC), caminhos
`$obj/Modulo.Assoc/Modulo.Entidade/Atributo` sobre os objetos associados que o
servidor envia e igualdade de objetos pela identidade. Nas 1.146 expressões dos
nanoflows do corpus de projetos reais não resta função nem sintaxe sem suporte. Os 27 casos de
`spec/fixtures/native_nanoflow_expressions` coincidem entre o cliente oficial e o app
Ruby. [Evidência](../evidence/nanoflow-expressions-2026-10-09.json).

## Funções de data e número em nanoflows

O cliente Mendix formata e interpreta datas de nanoflow com a biblioteca date-fns, e o
frontend exportado usa a mesma biblioteca com a conversão de padrões do cliente 11.12.1:
letras Java sem equivalente (`W`, `F`, `z`, `Z`, `X`) viram texto literal, `E`/`EE` e
`S`/`SS` são alargados para `EEE` e `SSS`, `u` é o dia da semana ISO e qualquer outra
letra latina desconhecida gera erro. `formatDateTime[UTC]` sem padrão, `formatDate[UTC]`
e `formatTime[UTC]` usam o estilo curto do idioma da sessão (em inglês `3/5/24, 2:07 PM`,
com espaço fino antes de AM/PM) e `toString` de uma data usa o mesmo estilo com ano de
quatro dígitos. `parseDateTime[UTC]` é estrito (rejeita 30 de fevereiro, sufixos e horas
fora do intervalo), tenta primeiro o ano de dois dígitos e não limita o ano a 1800–9999.
Nomes de mês e dia, AM/PM, era e regras de semana vêm do idioma da sessão.

`parseInteger`, `min`/`max` (números ou datas), `pow`, `sqrt`, `random`,
`millisecondsBetween` … `weeksBetween` (valor absoluto, decimal), `calendarMonthsBetween`,
`calendarYearsBetween` e os tokens `[%BeginOf/EndOfCurrentWeek%]`,
`[%BeginOf/EndOfYesterday%]` e `[%BeginOf/EndOfTomorrow%]` (com variantes UTC, cuja semana
começa sempre no domingo) seguem o big.js do cliente: divisões, raízes e intervalos têm 20
casas decimais com o arredondamento do projeto, e números a partir de 1e21 ou abaixo de
1e-6 aparecem em notação exponencial. `formatDecimal` e `trimToWeeks` não existem em
nanoflows. Os 42 casos de `spec/fixtures/native_nanoflow_functions` (9 erros esperados),
medidos com o navegador em America/New_York, coincidem entre o cliente oficial e o app
Ruby. Outros idiomas usam os nomes do navegador e não foram certificados no cliente
oficial. [Evidência](../evidence/nanoflow-functions-2026-10-10.json).

## Funções de expressão em microflows

Diferentemente de XPath e OQL, comparações de texto em expressões (`=`, `<`) e
`contains`, `startsWith` e `endsWith` diferenciam maiúsculas, como no Mendix 11.12.1.
`replaceAll`, `replaceFirst` e `isMatch` usam expressões regulares Java; `isMatch`
exige o texto inteiro e o texto de substituição é literal (`$1` não é grupo). `pow`
calcula em ponto flutuante duplo, `sqrt` com 38 dígitos significativos, `max`/`min`
preservam o tipo, `parseInteger` rejeita espaços e frações, e `formatDecimal` segue o
`DecimalFormat` Java arredondando meio para cima (`'#,##0.00'`, `%`, `E0`, prefixos).
Texto mais número usa a forma de `toString` (`'x' + 1.0` = `x1`) e um valor vazio
entra como texto vazio; texto com booleano é recusado (o literal `empty`, o MxBuild
recusa). `$latestError` existe vazio fora do tratador de erro, o membro de um objeto
vazio é vazio, e um parâmetro vazio de log aparece como `null`
(`spec/fixtures/native_empty_objects`). Parâmetros de mensagens e logs preservam `\` e `$`.
Caminhos como `$Pedido/M.Pedido_Cliente/M.Cliente/Nome` seguem referências pelos dois
lados e ficam vazios quando uma referência no caminho está vazia; atravessar um reference
set falha. `''` não é `empty`, e um atributo String sem valor padrão começa `empty`
(`spec/fixtures/native_empty_strings`, medido no Runtime 11.12.1).
No backend, `@Modulo.Constante` vale o override `MX_<Modulo>_<Constante>` do ambiente
(também dos perfis `.env`), como num deployment Mendix; senão o padrão declarado em Ruby
ou, para padrões privados fora do Ruby público, o valor do sidecar local
`.mxrb/mendix`. Sem valor, a expressão falha indicando a variável a definir.

Os 95 casos foram executados no Runtime oficial com `script/oql_native_oracle` e
coincidem com o interpretador Ruby. [Evidência](../evidence/expression-functions-2026-10-09.json).

## Formatação de datas em microflows

`formatDateTime`, `formatDateTimeUTC`, `formatDate`, `formatTime` e `toString` de
datas seguem o `SimpleDateFormat` do Java em `en_US`, como o Mendix 11.12.1: as
letras `G y Y M L d D E u a h H k K m s S z Z X w W F`, textos entre aspas e `''`.
`S` conta milissegundos (`S` → `45`), `Y` e `w` usam semanas iniciadas no domingo e
`MMMM`/`EEEE` usam nomes completos. As formas sem padrão usam os formatos curtos do
JDK 21 (`3/10/24, 7:05 AM`), com espaço estreito sem quebra antes de AM/PM. As
formas locais usam o fuso da sessão, que é UTC no contexto do sistema. Nomes de fuso
(`z`) só são aceitos para UTC; letras desconhecidas são rejeitadas. Antes, o runtime
Ruby trocava poucos padrões por `strftime` e ignorava `SSS`, `h`, `a` e aspas.

Os 55 casos foram executados no Runtime oficial com `script/oql_native_oracle` e
coincidem com o interpretador Ruby. Os nanoflows TypeScript, que formatam no cliente, continuam em
frente separada. [Evidência](../evidence/date-formatting-2026-10-09.json).

## Interpretação de datas em microflows

`parseDateTimeUTC` e `parseDateTime` em microflows seguem o `SimpleDateFormat` estrito
em `en_US`: nomes de mês e de dia em qualquer caixa (`MMM` aceita também o nome
completo), `yy` com dois dígitos na janela de 80 anos antes a 20 depois da data atual,
`h`/`K`/`k` com `a`, `D` (dia do ano), `w` (semana dos EUA), `G`, e fusos `Z`, `X` e
`z` (`UTC`, `GMT`, `EST` e o nome longo de UTC). Campos ausentes usam 1970-01-01;
um prefixo válido é aceito; dias da semana contraditórios, horas fora do intervalo,
nomes desconhecidos, o ano 0 e espaços extras antes de nomes rejeitam o texto.
`parseDateTime` lê o horário no fuso da sessão (UTC no contexto do sistema).

O Mendix usa o calendário juliano antes de 15/10/1582; o MXRB rejeita
explicitamente essas datas em vez de deslocá-las. Os 80 casos restantes foram
executados no Runtime oficial com `script/oql_native_oracle` e coincidem com o Ruby.
Nanoflows TypeScript continuam com o subconjunto numérico abaixo.
[Evidência](../evidence/date-parsing-2026-10-09.json).

## Expressões OQL

Projeções, `WHERE`, `HAVING` e `ORDER BY` de datasets aceitam aritmética (`+`, `-`,
`*`, divisão `:` e `%`), concatenação com `+`, `CASE` simples e com condições, `CAST`
para `STRING`, `INTEGER`, `LONG`, `DECIMAL`, `BOOLEAN` e `DATETIME`, e as funções
`LOWER`, `UPPER`, `LENGTH`, `REPLACE`, `COALESCE`, `ROUND`, `DATEPART` e `DATEDIFF`.
A semântica foi medida no HSQLDB do Mendix 11.12.1: `/` é separador de caminho, não
divisão; dividir inteiros trunca; dividir decimais trunca na maior escala dos
operandos (`3 : 4.0 = 0.7`); `%` trunca os operandos; `ROUND` arredonda meio para
longe do zero; concatenar trata `NULL` como `''`, mas `UPPER`, `LENGTH` e a
aritmética propagam `NULL`; `REPLACE` diferencia maiúsculas; `CAST` de decimal para
texto usa oito casas; datas usam UTC, `WEEK` é a semana ISO, `WEEKDAY` começa no
domingo e `DATEDIFF` conta fronteiras cruzadas.

Como no Mendix, falham: `NULL` literal sem tipo em aritmética, `REPLACE` com `NULL`,
`CAST` para `INTEGER` fora do intervalo de 32 bits, divisão por zero, textos que não
convertem e partes de data não verificadas. As 78 consultas foram executadas no
MxBuild e no Runtime oficiais com `script/oql_native_oracle` e coincidem com o Ruby.
[Evidência](../evidence/oql-expressions-2026-10-09.json).

## Retrieves com XPath

Como no Mendix 11.12.1, as comparações de strings em XPath (`=`, `!=`, `<`, `>=`)
e `contains`, `starts-with` e `ends-with` não diferenciam maiúsculas. Antes, o
runtime Ruby diferenciava, e `[Name = 'NORTH']` não encontrava `North`. Os 44 casos
do fixture, com `empty`, `not()`, booleanos, decimais, precedência de `and`/`or`,
predicados encadeados, `string-length` e as funções de data, foram executados no
Runtime oficial com `script/oql_native_oracle` e coincidem com o Ruby.
[Evidência](../evidence/xpath-retrieve-2026-10-09.json).

## Ordenação de retrieves e grids

Retrieves de banco com ordenação, DataGrids ordenados no servidor e fontes de
dados de páginas seguem a ordem do banco do Mendix 11.12.1: `NULL` vem primeiro
tanto em `ASC` quanto em `DESC`; a string vazia é uma string comum, a menor;
strings são comparadas sem diferenciar maiúsculas e sem collation numérica
(`a10` antes de `A9`); `false` vem antes de `true`. Empates passam para a próxima
chave e, por fim, mantêm a ordem armazenada. Antes, o Ruby colocava `NULL` por
último em `ASC`, diferenciava maiúsculas e não ordenava booleanos; o TypeScript
usava collation numérica do navegador.

As oito ordenações do fixture foram executadas no Runtime oficial com
`script/oql_native_oracle` e coincidem com o interpretador Ruby, o grid do servidor
e o `sortRecords` do frontend.
[Evidência](../evidence/retrieve-sort-2026-10-09.json).

A ordenação por associação (`"Mod.Order_Customer/Mod.Customer/Name"`, com um ou mais
passos) é lida, gravada de volta como passos de referência de entidade e avaliada em
retrieves, ordenação de listas e data grids; objetos sem o objeto associado vêm
primeiro nas duas direções, como no runtime.
[Evidência da ordenação por associação](../evidence/association-sort-2026-10-14.json).

A operação de lista `Sort` ordena em memória com outra regra, também medida no
Runtime: `NULL` vem por último nas duas direções e, entre strings que diferem só
por maiúsculas, a minúscula vem primeiro, como um collator Java. Antes, o runtime
Ruby ignorava as chaves e a exportação as perdia; agora
`list_operation :sort, :lista, sort: [[atributo, :ascending]], as: :ordenada`
preserva as chaves em dois ciclos Ruby → MPR. Pontuação e acentos não estão
certificados. [Evidência](../evidence/list-sort-2026-10-09.json).

## Datasets OQL e consultas tabulares

Datasets OQL existentes são exportados para `app/datasets` e permitem editar a
consulta em Ruby, com preservação no caminho Ruby → MPR → Ruby. Os adaptadores
verificados de `Hr.RetrieveDatasetOql` e `Hr.RetrieveAdvancedOql` executam a consulta
por nome ou texto no banco Ruby. A seleção exige o hash de uma implementação
Java conhecida; fontes alteradas precisam de adaptação explícita.

O subconjunto inclui joins e agregações relacionais, `ORDER BY` de colunas
projetadas ou aliases, `LIMIT`, `OFFSET` e uma fonte derivada em `FROM`, com até
16 níveis. Subconsultas ordenadas exigem `LIMIT` ou `OFFSET`. `LIMIT 0` não limita
as linhas. A ordenação certificada usa nulos primeiro tanto em `ASC` quanto em
`DESC`, conforme o banco HSQLDB do Mendix 11.12.1; outras collations e bancos não
estão certificados. Empates não têm ordem relativa garantida.

As ações criam objetos distintos, sem commit, copiam atributos compatíveis e
ignoram colunas desconhecidas, como as implementações Java verificadas. A leitura
usa valores salvos e valida nomes, tipos e sintaxe antes de consultar as linhas.
Criação, remoção, renomeação e edição de metadados de datasets pela DSL ainda são
rejeitadas. Nessas duas ações, fontes sem OQL, `SELECT *` e joins com fontes derivadas continuam
fora deste subconjunto e parâmetros ficam com o módulo OQL (adiante); subconsultas estão descritas adiante. Cada projeção requer alias explícito.

A matriz contém 18 consultas, executadas pelas duas ações, incluindo as duas
consultas reais de `QueryApiBlogPost`. O navegador Ruby executa sem acesso ao MPR.
[Evidência](../evidence/oql-datasets-2026-10-08.json).

## Views OQL relacionais

O runtime Ruby aceita joins `INNER`, `LEFT`, `RIGHT` e `FULL` entre entidades
persistentes, com predicado `ON` ou um caminho de associação (também com vários saltos, em `INNER` e `LEFT`). `GROUP BY`,
`COUNT(*)`, `COUNT(coluna)`, `SUM`, `AVG`, `MIN` e `MAX` preservam duplicatas,
grupos nulos, decimais exatos e datas. IDs das entidades ligadas podem projetar
associações de referência compatíveis. A leitura usa valores salvos; os IDs dos
grupos permanecem estáveis após commits. Nomes, cláusulas e tipos são validados
antes da leitura, inclusive com fontes vazias. OQL nunca é executado como SQL.

A gramática relacional começa por `SELECT` e exige aliases nas projeções.
Parâmetros continuam pendentes; subconsultas, `UNION` e views sobre views
estão na seção seguinte;
`LIKE`, `IN`, `DISTINCT` e `HAVING` estão descritos acima. Views nativas
[não permitem `ORDER BY`](https://docs.mendix.com/refguide/use-view-entities/);
a ordenação pertence ao consumidor. A formatação de datas está descrita em
Formatação de datas em microflows.

Os 22 conjuntos de resultados coincidiram no Mendix original, no Mendix
regenerado de Ruby e no navegador Ruby com acesso MPR proibido. Passaram dois
builds/runtimes nativos e 197 passos de navegador, preservando todos os hashes
de entrada. [Evidência](../evidence/oql-relational-views-2026-10-08.json).

## Subconsultas OQL, `UNION` e views sobre views

Views e consultas tabulares aceitam `IN (SELECT …)`, `NOT IN (SELECT …)`,
`EXISTS (SELECT …)`, `NOT EXISTS` e subconsultas de valor em `WHERE`, `HAVING` e
projeções, inclusive correlacionadas com a consulta externa e aninhadas. Como no
Mendix 11.12.1, uma subconsulta de valor exige uma função de agregação como coluna
ou `LIMIT 1`; com `GROUP BY` ela falha ao produzir mais de uma linha. Uma
subconsulta escolhe uma única coluna e pode ordenar por colunas da fonte quando
tem `LIMIT`. `NOT IN` com `NULL` entre os candidatos não seleciona nada e as
comparações de texto ignoram maiúsculas.

`UNION` remove duplicatas sem diferenciar maiúsculas e `UNION ALL` as mantém; as
colunas recebem os nomes da primeira parte. Uma view pode ler outra view em `FROM`
ou em joins, inclusive em cadeia; uma view que lê a si mesma é rejeitada. O Mendix
rejeita `ANY`, `ALL`, `BETWEEN` e `SELECT *`, e `Count` é palavra reservada.

Os 30 casos de `spec/fixtures/native_oql_subqueries` coincidem entre o Runtime
oficial (`script/oql_native_oracle`), o interpretador Ruby e o app Ruby exportado
com acesso ao MPR proibido. [Evidência](../evidence/oql-subqueries-2026-10-10.json).

## Parâmetros OQL e o módulo OQL do Marketplace

`OQL.ExecuteOQLStatement`, `OQL.CountRowsOQLStatement` e as ações `OQL.Add…Parameter`
do módulo OQL do Marketplace têm adaptadores selecionados pelo SHA-256 da fonte de
cada ação e de `oql/implementation/OQL.java`; o MXRB não distribui esse código. Como
no módulo, os parâmetros ficam por thread até a execução, que os descarta salvo com
`preserveParameters`. A instrução pode ser o nome de um dataset ou OQL, com `$Nome`
de texto, inteiro, decimal, booleano, data ou objeto (comparado pelo ID); `amount` e
`offset` paginam depois do `ORDER BY`. Cada coluna preenche o atributo de mesmo nome
ou, para IDs, a associação própria `Módulo.Coluna`; colunas sem destino geram erro.
Um parâmetro vazio em `=` age como `IS NULL`, como o literal `NULL`; parâmetro não
informado gera erro. Atributos enum são lidos pela chave, também em filtros. As releases
auditadas são a 4.1.2 e a 2.10.0; esta só aceita OQL (não nomes de dataset), mapeia
também as colunas reservadas `….ID` e `submetaobjectname`, procura a associação só pelo
nome sem módulo e falha com `NullPointerException` em vez de `RuntimeException`.

Joins aceitam caminhos com vários saltos (`p/M.A_B/M.B/M.B_C/M.C AS c`) em `INNER` e
`LEFT`, e comparações de ordem aceitam datas. Os datasets de um projeto real privado,
inclusive os com parâmetros, compilam e executam no Ruby. Os 15 casos de
`spec/fixtures/native_oql_parameters` (com as fontes do módulo copiadas de
`MXRB_OQL_MODULE_SOURCE`) coincidem entre o Runtime oficial e o app Ruby exportado com
acesso ao MPR proibido. [Evidência](../evidence/oql-parameters-2026-10-10.json).

## Captura e anotação do Feedback Web

`JS_ToggleFeedbackScreenshotWidget` e `JS_ToggleFeedbackAnnotateWidget` têm
adaptadores selecionados pelo hash original. A exportação copia o bundle ESM
verificado de `SprintrFeedbackWidget.mpk` e sua licença do próprio projeto; o
MXRB não distribui esse código. Os três bundles reconhecidos preservam o botão,
as legendas, a ação legada, o contêiner de destino e as opções de captura.
O projeto precisa fornecer também o tema correspondente.

O fluxo permite desenhar, limpar, salvar PNG e cancelar. Cancelar captura retorna
`uploadCancelled`; cancelar anotação mantém o retorno vazio da ação original.
Operações simultâneas são rejeitadas e desmontar o último widget libera a espera.
A certificação usa captura DOM real e compara os pixels do PNG anotado, com
acesso ao MPR proibido no servidor Ruby. O seletor de telas do sistema operacional,
permissões de captura e o cliente mobile/offline não fazem parte dessa prova.

A biblioteca html2canvas embutida no widget rejeita certas cores CSS modernas
(`color()`/`color-mix()`). Os testes de captura usam o tema compatível do SLA Task
App; não certificam captura DOM para todos os temas. Bundles desconhecidos ou
modificados não são registrados automaticamente. Veja a
[evidência de captura](../evidence/feedback-capture-2026-10-08.json).

## Filtros de views OQL

Projeções de uma entidade persistente aceitam `WHERE` com comparações `=`, `!=`,
`<`, `<=`, `>` e `>=`, `AND`, `OR`, `NOT`, parênteses e `IS [NOT] NULL`.
Literais numéricos preservam a precisão decimal; strings aceitam aspas duplicadas.
As formas `FROM ... WHERE ... SELECT` e `SELECT ... FROM ... WHERE` são aceitas.
Palavras como `SELECT` dentro de strings não são interpretadas como cláusulas.

O comportamento de nulos foi comparado com Mendix 11.12.1: igualdade com o literal
`NULL` funciona como `IS NULL`; desigualdade com um literal não nulo inclui os
registros nulos. Comparações entre colunas preservam o resultado desconhecido.
Os filtros leem valores salvos, refletem commits/exclusões e validam todos os
atributos e tipos antes da leitura, mesmo sem registros. O texto nunca é executado
como SQL. Ordenações comparativas exigem números, strings ou datas; parâmetros
estão na seção do módulo OQL. Joins e agregações usam a gramática relacional acima.

A matriz cobre 30 filtros e 125 passos de navegador com MPR proibido.
[Evidência](../evidence/oql-view-filters-2026-10-07.json).

## Usuários do módulo System

O runtime Ruby persiste `System.User`, `System.UserRole`, `System.Language` e
`System.TimeZone`, com `System.UserRoles`, `System.User_Language`,
`System.User_TimeZone` e `System.grantableRoles`, conforme o modelo System do
Mendix 11.12.1. Entidades como `Administration.Account` herdam os atributos de
`System.User`, e consultas a `System.User` incluem as especializações. Na inicialização
cada papel de usuário do projeto ganha seu `System.UserRole` (`ModelGUID` = GUID do
papel, nome e descrição). Como no Runtime portátil, o administrador não é criado na
inicialização; num deploy, `MXRB_ADMIN_PASSWORD` cria ou atualiza o `AdminUserName`
(padrão `MxAdmin`) ativo, com essa senha e só o `AdminUserRole`, como o
`create_admin_user` do M2EE. Com o Sudoku exportado, os microflows reais do módulo
Administration criam a conta (`SaveNewAccount`), recusam a troca com senha antiga
errada e trocam a senha (`ChangeMyPassword`), e o login segue funcionando. Atributos `HashedString`, como `Password`, são gravados com BCrypt (o
algoritmo padrão do Mendix) e nunca são enviados ao navegador.

`System.VerifyPassword` ignora maiúsculas no nome e não considera `Active`, `Blocked`
ou `WebServiceUser`; senha vazia, errada ou usuário inexistente dão `false`. Em
microflows, `length` de uma lista devolve a quantidade de itens. Os 13 resultados de
`spec/fixtures/native_system_users` coincidem entre o Runtime oficial e o app Ruby
exportado com acesso ao MPR proibido. O login (`/api/login`) aceita os usuários de `MXRB_USERS_JSON` e, para os demais nomes,
os `System.User` persistidos, como o Runtime: o nome ignora maiúsculas; usuários
bloqueados, inativos, de web service ou sem papéis são recusados antes da senha; senha
errada ou vazia soma `FailedLogins` e a terceira bloqueia (`Blocked`, `BlockedSince`)
por 5 minutos; o sucesso zera as falhas e grava `LastLogin`. A sessão guarda o ID do
usuário e seus papéis; `$currentUser` e `[%CurrentUser%]` apontam para ele (vazio sem
login). `NanoflowCommons.SignIn` devolve 401 sem consultar o servidor quando nome ou
senha estão vazios, senão o status do login (0 sem rede), e recarrega o app após o
sucesso, como `mx.login`. Ao gravar um usuário cuja senha mudou, vale a política de senha do
projeto (tamanho mínimo, dígito, maiúscula e minúscula, símbolo do conjunto fixo do
Runtime; espaço não é símbolo), com o erro de validação no campo `Password` e os textos
padrão do Mendix; mudar outros atributos não reaplica a política. Os 11 casos de
`spec/fixtures/native_password_policy` coincidem. Os 21 passos de `spec/fixtures/native_system_login`,
executados por `script/login_native_oracle` (`POST /xas/`), coincidem no Runtime oficial
e no app Ruby. [Evidência](../evidence/system-users-2026-10-10.json), [login](../evidence/system-sign-in-2026-10-10.json).

## Envio de imagens do Feedback

`JS_UploadAndConvertToFileBlobURL`, `JS_RevokeUploadedFileFromMemory` e
`JS_Recalculate_MendixModal_Error_PopUp_Zindex` do módulo Feedback têm adaptadores
TypeScript selecionados pelo SHA-256 da fonte. O envio abre um campo de arquivo oculto
e devolve a URL `blob:` ou os textos do módulo (`uploadCancelled`,
`fileTypeNotAccepted`, `fileSizeNotAccepted`, `fileNotConverted`). Como no original,
cada tipo aceito é uma expressão regular aplicada ao tipo MIME e o limite em MB é o
primeiro dígito significativo do valor informado mais 0,1 (`25` permite 2,1 MB). A
revogação libera a URL ou falha sem ela; o ajuste de `z-index` age 500 ms depois, e o
seletor de avisos do módulo, sem ponto, continua sem efeito. Um teste diferencial
executou a fonte original (com big.js) e o adaptador em 294 cenários, sem diferenças.
[Evidência](../evidence/feedback-file-actions-2026-10-10.json).

## Metadados do Feedback no navegador

As versões verificadas de `JS_PopulateFeedbackMetadata` e `JS_isStrictMode`
encontradas nos cinco projetos do corpus têm adaptadores Web. Os metadados incluem
a página atual, o primeiro papel do usuário, URL, navegador e dimensões da tela.
O contexto acompanha chamadas de nanoflows aninhados e papéis de janelas popup.
Alterações nos parâmetros são registradas mesmo quando a ação ignora seu retorno.

A sonda de modo estrito cria e descarta um rascunho. Este runtime Web permite
criação e retorna `false`, inclusive para falhas assíncronas, como a ação original.
Na versão legada, dimensões zeradas reproduzem a falha nativa ao atribuir uma string vazia a um
inteiro: as dimensões anteriores permanecem e o erro é registrado.

O hash original seleciona três comportamentos: tela com falha para zero (Sudoku
e RubyBridgeSandbox), tela aceitando zero (SLA Task App) e janela com `null` para
zero (MyFirstModule e LearnNow). Seis builds e seis runtimes nativos, 203 testes
frontend e 18 passos no navegador sem MPR passaram. Captura/anotação de tela e
clientes nativos/estritos permanecem fora desta certificação.
[Evidência](../evidence/feedback-browser-metadata-2026-10-07.json).

## Leitura e recriação de objetos do Feedback

Os getters verificados `JS_GetFeedbackStorageObject` e `GetStorageItemObject`
reutilizam objetos disponíveis e atualizam o JSON com seus valores atuais.
Quando o objeto não existe, recriam seus atributos, preservam decimais, datas e
booleanos e substituem o GUID no armazenamento. Parâmetros de tipo de entidade
chegam corretamente aos nanoflows TypeScript.

A recriação não confirma o objeto no banco. Objetos persistentes recebem uma
capacidade de rascunho vinculada ao usuário para passar a microflows e serem
salvos explicitamente. Leituras de objetos já persistidos consultam novamente o
servidor; valores locais do contexto têm prioridade sobre snapshots antigos.
Erros de acesso, armazenamento inválido e membros desconhecidos são propagados.

Dois builds e dois runtimes nativos, 21 passos no navegador sem MPR e três casos
do nanoflow real de leitura do SLA Task App passaram. Inteiros restaurados ficam
limitados à precisão exata do frontend; sincronização entre navegadores,
AsyncStorage e uso offline não estão certificados.
[Evidência](../evidence/feedback-object-restore-2026-10-07.json).

## Conversão de datas numéricas em UTC

`parseDateTimeUTC(texto, formato[, alternativa])` funciona em microflows Ruby e
nanoflows TypeScript sem acesso ao MPR. Aceita campos numéricos de ano, mês, dia,
hora, minuto, segundo e milissegundo, literais entre aspas e campos adjacentes.
Em nanoflows, o formato segue a seção Funções de data e número em nanoflows;
microflows seguem a seção Interpretação de datas em microflows. Uma entrada inválida
retorna a alternativa opcional de data/vazio ou gera erro.

Vinte casos foram comparados nos dois modos de execução do Mendix 11.12.1, com
o projeto original e o reconstruído. Ambos rejeitam componentes inválidos.
Microflows aceitam um prefixo válido e deslocamentos numéricos de fuso; nanoflows
rejeitam texto excedente e os formatos de deslocamento testados. Entradas contendo
somente horário usam 1970-01-01 em microflows e a data UTC atual em nanoflows.
Essas diferenças observadas foram preservadas. Nomes, anos com dois dígitos e
`parseDateTime` local valem apenas em microflows.

A suíte Ruby passou nos 2.345 exemplos, com 100% de cobertura de linhas e
ramificações; o frontend passou em 190 testes e 81 passos no navegador sem MPR.
[Evidência](../evidence/parse-datetime-utc-2026-10-07.json).

## Gravação de objetos do Feedback

`JS_SetFeedbackStorageObject` e `SetStorageItemObject` usam adaptadores Web
selecionados pelo hash da fonte. Os nomes dos parâmetros são preservados:
`key`/`value` na primeira ação e `Key`/`Value` na segunda.

O JSON contém `guid`, números como texto, datas em milissegundos e referências
qualificadas por módulo. Valores falsos, nulos e strings vazias são preservados;
objetos relacionados são representados por identificadores. A ação usa o schema
Ruby atual e não altera o objeto recebido. Snapshots incompletos, membros sem
schema e inteiros que já excedem a precisão exata do frontend geram erro explícito.

As duas gravações coincidiram com o Mendix em dois builds e dois runtimes.
Também passaram 12 comparações com o JavaScript original, dois nanoflows reais
sem alterações e 25 passos no navegador sem MPR. A leitura/recriação de objetos
está coberta na seção acima; `AsyncStorage` e sincronização offline continuam pendentes.
[Evidência](../evidence/feedback-object-storage-2026-10-07.json).

## Atualização de parâmetros de página

Quando uma alteração atualiza o objeto de contexto, referências ao mesmo objeto
nos parâmetros nomeados da página recebem o estado atual. Isso mantém data views,
classes condicionais e argumentos de ações sincronizados após nanoflows e
microflows. Outros objetos, valores primitivos e argumentos vazios são preservados.

A regressão reproduzia o modo de anotações do Sudoku: o valor mudava, mas a página
continuava mostrando a cópia inicial. O fluxo real passou em 32 passos sem acesso
ao MPR; o caso isolado cobre alternâncias e atualização por microflow em 19 passos.
[Evidência](../evidence/live-page-parameters-2026-10-07.json).

## Feedback legado e constantes no frontend

`JS_GetSingleLocalStorageObjectItem`, usado por Sudoku e RubyBridgeSandbox,
recebe um adaptador selecionado pelo SHA-256 da fonte. Ele usa os parâmetros
do modelo `LocalStorageKey` e `ObjectItemKey` e preserva o retorno `""` quando
o item está ausente, diferente do getter mais novo que retorna `null`.

Expressões frontend resolvem `@Module.Constant` a partir das definições Ruby
atuais expostas ao cliente. Constantes privadas e excluídas não entram no schema;
inteiros, booleanos e decimais mantêm seus tipos. A carga da aplicação substitui
o registro anterior; referências indisponíveis geram erro explícito.

Os nanoflows exportados, sem alterações, dos dois projetos reais passaram com
armazenamento ausente, vazio e preenchido. O fixture usa uma constante como
chave e verifica o mesmo comportamento no Ruby e no Mendix.
[Evidência](../evidence/legacy-feedback-2026-10-07.json).

## Geração de views OQL consultáveis

Declarar `oql_view` preserva a flag de persistência da entidade. Views novas
usam o padrão persistente exigido pelo Mendix para consultas de banco; a fonte
OQL continua impedindo a criação de uma tabela física no SQLite. A geração
anterior forçava `Persistable=false` e o MxBuild rejeitava atividades de consulta.
Dois builds e dois runtimes na VM passaram após a correção, com original e
reconstruído retornando o mesmo resultado e hashes preservados.
[Evidência](../evidence/oql-view-persistence-2026-10-07.json).

O runtime Ruby também consulta projeções simples de uma entidade persistente:
colunas com aliases opcionais e `ID` projetado como associação de referência.
As views leem valores salvos, refletem commits e exclusões e rejeitam gravações.
O texto OQL é validado e nunca executado diretamente como SQL. Os filtros do
subconjunto descrito acima e a extensão relacional são suportados. Encadeamento
de views continua gerando erro explícito.
Oito resultados coincidiram entre Ruby e os dois runtimes Mendix; 41 passos de
navegador passaram sem acesso ao MPR. A consulta aos modelos dos oito projetos
reais passou nas 98 entidades, incluindo `MyFirstModule.LocationsView`.
[Evidência de execução](../evidence/oql-view-execution-2026-10-07.json).

## Armazenamento Nanoflow Commons

`GetStorageItemString`, `SetStorageItemString`, `RemoveStorageItem`,
`StorageItemExists` e `ClearLocalStorage` têm adaptadores Web selecionados por
SHA-256 da fonte original. Os parâmetros do modelo são `Key` e `Value`.
Preservam os erros de chave/valor obrigatório, a distinção entre chave ausente
e string armazenada vazia, remoção e limpeza. `ClearLocalStorage` limpa todo o
armazenamento da origem atual, como a ação original.

Validação: 60 comparações com o JavaScript original, 176 testes frontend,
51 passos no Chromium sem acesso ao MPR e dois builds/dois runtimes na VM
Windows, com resultados idênticos ao Ruby e hashes preservados. A suíte Ruby
passou 2.326 exemplos com cobertura de linhas e branches de 100%. O Sudoku
real passou auditoria e reconstrução idêntica.
[Evidência](../evidence/commons-storage-2026-10-07.json).
O escopo é `localStorage` Web; `AsyncStorage` React Native ainda não está implementado.

## Ações Nanoflow Commons e listas

O exportador registra `Base64Encode`, `Base64Decode`, `GetGuid`, `GetPlatform`
e `FindObjectWithGUID` somente quando o hash da implementação corresponde à
fonte verificada. Base64 usa `js-base64` 3.7.7, a versão da referência nativa.
O registro preserva o parâmetro `EntityObject` e mantém simultaneamente os
adaptadores Feedback. Nanoflows exportados também executam criação de listas
e adição, remoção e limpeza de objetos, preservando referências à mesma lista.

A validação passou 22 comparações com o JavaScript original, 169 testes de
frontend e 13 etapas no Chromium sem MPR. Dois builds e dois runtimes na VM
confirmaram os mesmos resultados no original e na reconstrução, sem modificar
as fontes. O cenário certifica a plataforma Web; classificação de ambiente
não equivale à certificação de aplicativos React Native ou Cordova.
[Evidências](../evidence/nanoflow-commons-2026-10-07.json).

## CustomChart com Plotly

O `CustomChart` usa Plotly 3.0.1, carregado sob demanda, para aplicar os dados,
o layout e a configuração JSON declarados no modelo. Séries estáticas e de
atributo são concatenadas; alterações no contexto redesenham o gráfico.
Dimensões, limites de altura, legenda, eixos e barra de ferramentas são preservados.
O clique transporta o `bbox` do primeiro ponto ao atributo de evento, executa
a ação configurada e limpa esse atributo. A implementação controla ações
pendentes e libera o gráfico ao sair da página.

A aceitação compara séries, título, escala, tamanho e clique antes/depois de
uma alteração. O frontend passou 160 testes e o fluxo Chromium passou dez
etapas sem acesso ao MPR. O pacote completo adiciona cerca de 1,33 MB gzip
quando solicitado. Playground/editor interno, efeitos de inicialização do editor
sobre dados de exemplo e certificação de todos os tipos de traço ficam fora
deste contrato. As opções dos demais widgets de gráfico mantêm seu escopo anterior.

A VM Windows aprovou os dois builds e os dois runtimes, original e reconstruído,
com resultados idênticos ao Ruby e hashes de entrada preservados.
[Evidências](../evidence/custom-plotly-2026-10-07.json).


## Ações de armazenamento no navegador

Três ações do Feedback Module recebem adaptadores TypeScript quando o hash da
fonte original é reconhecido: leitura de valor, leitura de `ShowEmail` e gravação
de `ImageB64`. O registro preserva os nomes dos parâmetros do modelo, incluindo
maiúsculas e minúsculas. JSON inválido, valores ausentes e falhas de armazenamento
mantêm o comportamento das implementações verificadas.

As 33 comparações com o JavaScript original passaram. O Chromium Ruby executou
dez passos sem MPR, incluindo persistência após nova navegação. A VM certificou
os projetos original e reconstruído com os mesmos resultados. Fontes alteradas,
AsyncStorage nativo e sincronização offline continuam fora desse contrato.
Veja a [evidência](../evidence/feedback-storage-2026-10-07.json).

## Adaptadores Java com fonte verificada

A exportação reconhece duas implementações do Feedback Module pelo SHA-256 do
Java: `ValidateEmail` e `XSS_Sanitizer`. Somente as versões verificadas geram
registros explícitos em `config/adapters.rb`; fontes ausentes ou alteradas
continuam exigindo um adaptador do projeto. O runtime executa Ruby e dispensa
o MPR e a JVM. Os registros são código Ruby editável.

Os testes comparam 32 entradas com o Java original, incluindo Unicode,
entradas vazias e nulas. A ação legada `XSS_Sanitizer` mantém seu comportamento
por expressões regulares; ela não substitui escape de HTML ou uma política de
sanitização da aplicação. Outras ações Java/JavaScript e integrações externas
continuam precisando de implementação e aceitação próprias.

## Captions estruturadas

Captions aceitam traduções, fallback, parâmetros por atributo ou expressão,
formatação numérica/data e referências a objetos da página, snippet ou widget.
As declarações Ruby preservam esses metadados no round-trip. O frontend aplica
a localidade selecionada e mantém a precisão do transporte Decimal, inclusive
acima do limite exato de Number. Atualizar a série não substitui seu contexto.

O cenário chart-captions compara nomes e valores antes/depois de uma alteração
no runtime nativo. Padrões de data não reconhecidos são rejeitados explicitamente.
Opções visuais avançadas de Plotly permanecem uma frente separada.

## Precisão Decimal

Ruby usa `BigDecimal` e o frontend usa `decimal.js`. Literais, soma, subtração,
multiplicação, resto, comparação e divisão evitam conversões intermediárias para
`Float`/`Number`. Divisão usa 38 dígitos significativos, conforme o runtime 11.12.1
instalado; `round` respeita `HalfUp`/`HalfEven`, e o export preserva `DecimalScale`.
`floor`, `ceil`, `abs` e `parseDecimal` também usam valores exatos. `parseDecimal`
aceita padrão e valor padrão (`parseDecimal(texto, '#,##0.00', 0)`) e segue o
`DecimalFormat` Java em en_US: lê o prefixo mais longo, ignora o texto após o número,
divide por `%` e `‰` e devolve o valor padrão quando nada é lido. `random()` é Decimal.

A API interna transporta Decimal como `{"__mxrb_decimal":"9007199254740993.12345678"}`.
Use os helpers de `bridge/decimal` em extensões TypeScript. O contrato inclui
campos editáveis, parâmetros de página, filtros, ordenação, rascunhos e nanoflows.
Coordenadas de gráficos passam para ponto flutuante somente na apresentação.
Long acima de 2^53 − 1 viaja com o mesmo tag e é editado como texto, sem perder dígitos.

SQLite grava Decimal em `TEXT` canônico, aplica escala e arredondamento do projeto
no commit e rejeita valores fora do limite nativo. Colunas `REAL` existentes são
migradas preservando as linhas; dígitos já perdidos em gravações antigas não podem
ser recuperados. SQL externo sobre essas colunas precisa de comparação decimal,
pois a ordenação textual do SQLite não é numérica. Clientes da API devem adotar o
tag Decimal junto com o frontend regenerado. Separadores de outras localidades
continuam fora deste contrato. Na XPath, `div` entre inteiros trunca e aritmética
sobre membro vazio é `NULL`, que nunca compara como verdadeiro.

[Evidência de Decimal](../evidence/decimal-runtime-2026-10-06.json) e
[padrões, random e aritmética XPath](../evidence/decimal-edges-2026-10-14.json).

## Expressões de calendário

O avaliador Ruby e o frontend TypeScript executam `dateTime[UTC]`,
`add`/`subtract` de milissegundos até anos (incluindo semanas e trimestres),
`trimToSeconds/Minutes/Hours/Days/Months/Years` e conversão de epoch em
milissegundos. Operações de calendário têm variantes UTC; o backend usa o fuso
IANA do contexto de segurança e o navegador usa seu fuso local ou `timeZone`
explícito no avaliador. Uma chamada seguinte não herda o fuso do usuário anterior.

Meses e anos ajustam o dia ao último dia válido do destino. Horas e unidades
menores são durações; dias e semanas preservam o horário local através de DST.
Testes cobrem transições de Nova York, o salto de meia hora de Lord Howe e o dia
omitido em Apia. Esses testes locais não substituem a certificação do runtime
Mendix. A matriz nativa acrescenta 16 casos UTC na origem e no round-trip.

Veja os contratos oficiais de [adição de datas](https://docs.mendix.com/refguide/add-date-function-calls/),
[criação](https://docs.mendix.com/refguide/date-creation/) e
[início de períodos](https://docs.mendix.com/refguide/trim-to-date/).
A formatação está descrita em Formatação de datas em microflows; a interpretação
de textos localizados continua em contrato separado.


[Calendar evidence](../evidence/calendar-expressions-2026-10-06.json).

Microflows também avaliam `millisecondsBetween` até `weeksBetween` (a distância
independente da ordem: milissegundos como inteiro, unidades maiores como decimal de
38 dígitos), `calendarMonthsBetween`/`calendarYearsBetween` (meses/anos completos),
`beginOf`/`endOf` de Day, Week, Month e Year, `formatDateUTC`/`formatTimeUTC`, `max`/`min`
de datas e os tokens `[%BeginOf…%]`/`[%EndOf…%]`. A semana começa no domingo, inclusive
no `[%BeginOfCurrentWeek%]` do XPath. Os 80 casos coincidem com o runtime Mendix 11.12.1.
[Evidência das funções de calendário](../evidence/calendar-functions-2026-10-14.json).

## Empilhamento e ações nos pontos — 6 de outubro de 2026

Gráficos de barras e colunas aceitam `barmode: "stack"`, com bases acumuladas
por categoria na ordem das séries, inclusive valores negativos e zero. A escala
inclui as bases e os totais. Ações `staticOnClickAction` e `dynamicOnClickAction`
executam pelo mesmo runtime de eventos usado pelas páginas, com o registro do
ponto, confirmação e bloqueio durante execução. Os pontos aceitam clique, Enter
e Espaço; a tabela acessível também permite executar a ação.

Em séries agregadas, a seleção segue o índice do ponto na lista ordenada de
origem, como no pacote Mendix Charts certificado. Não equivale necessariamente
ao primeiro registro da categoria agregada. Atualizar um ponto preserva o
contexto e os campos da página. O cenário `chart-interactions` verifica barras,
colunas, clique em agregados, valores negativos e criação de uma nova série.

A agregação de barras horizontais permanece não suportada: o pacote Charts agrupa pelo eixo numérico e pode concatenar rótulos. O runtime Ruby informa essa limitação explicitamente. A certificação horizontal usa pontos sem agregação, inclusive categorias repetidas.

## Séries dinâmicas de gráficos — 6 de outubro de 2026

Gráficos de linhas e colunas aceitam séries dinâmicas agrupadas pelo atributo
configurado, com ordenação da fonte e agregação independente por grupo. Alterar
os dados recalcula os pontos e inclui novos grupos. Nomes de série podem usar
`caption("Região {1}", parameters: ["$currentObject/App.Point.Region"])` nas
propriedades Ruby tipadas; o frontend resolve o parâmetro no registro da série.
Valores numéricos e strings de mesmo conteúdo permanecem grupos distintos.

Os testes cobrem parâmetros simples de expressão ou atributo. Traduções,
formatação personalizada e referências a outras variáveis de página ainda não
estão certificadas nessa projeção de captions. Empilhamento, ações em pontos e
opções avançadas de Plotly permanecem fora deste incremento. O workflow Windows
executa o novo cenário `chart-series` no original e no modelo reconstruído.

## Atualização de 5 de outubro de 2026

O catálogo do runtime descobre novos modelos, DTOs, páginas, enums e serviços
nos arquivos Ruby carregados, sem exigir edição manual do manifesto. Aplicações
com `runtime_model: ruby` executam sem abrir MPR; projetos legados precisam ser
exportados novamente para adotar esse contrato. Remoção e renomeação de entradas
legadas ainda precisam de reconciliação explícita.

A UI avalia papéis de módulo e expressões de visibilidade/editabilidade,
combinando-os com a política herdada do Data View. Papéis desconhecidos não
liberam acesso. Isso complementa a autorização do servidor. XPath inclui funções
de strings e datas, palavras de período e fuso horário da sessão; limites de
mês/ano usam calendário, com testes de DST. A cobertura não representa paridade
universal entre bancos e todas as funções nativas.

Callbacks persistentes e transitórios alcançam subtipos. Regras de validação
herdadas agora verificam obrigatoriedade, unicidade entre tabelas de subtipos,
igualdade, intervalos inclusivos e comprimento UTF-16 antes do commit com eventos.
Falhas revertem a transação e retornam feedback estruturado HTTP 422. Expressões
regulares casam como o `Pattern` do Java (`Runtime::JavaRegex`): a sintaxe é
traduzida onde Java e Ruby leem o mesmo texto de forma diferente (`.`, `^`, `$`,
`\h`, `\v`, `\Q...\E`, `\x{...}` e as classes POSIX ASCII), e o que não tem
equivalente fiel falha em vez de casar diferente; um adapter `regular_expression`
registrado continua decidindo no lugar dele. Regras desconhecidas falham
explicitamente. Uma matriz de 21 casos concordou com o Runtime nativo: veja a
[evidência de paridade](../evidence/validation-parity-2026-10-05.json). A sintaxe
de igualdade usa `Value` no armazenamento nativo; datas sem horário foram
certificadas. No 11.12.1, um limite de data com horário aceito pelo MxBuild
falhou ao iniciar o Runtime e permanece fora dessa certificação.

VetClinic editado em Ruby passou criação pelo serviço alterado, nova coluna,
projeção de página, persistência após reabrir, rollback e exclusão com MPR
proibido ([evidência](../evidence/vetclinic-ruby-2026-10-05.json)). Isso também
cobre callbacks nativos que compartilham a transação da API.

A [certificação Windows](windows-studio-pro.md) passou seis builds nativos locais
e CRUD no runtime oficial. VetClinic passou renderização e CRUD pela API nativa.
O [relatório](../evidence/native-2026-10-05.json) separa essas provas de equivalência
visual, formulários, widgets externos, Java/JS customizado e layouts móveis ainda
sem uma matriz completa. O workflow semanal adiciona build e runtime headless.

## Direção principal: Mendix → Ruby + React/TypeScript

O objetivo da conversão é uma aplicação com backend e regras em Ruby e frontend
web editável em React/TypeScript, sem executar o runtime Mendix. Retornar ao MPR
é um contrato adicional, não o critério de autonomia da aplicação Ruby.
`runtime_only` não significa fonte opaco: código Ruby e rotas React próprios
podem ser integralmente editáveis mesmo sem projeção de volta ao Studio Pro.
Por isso, `portability --require-native` verifica a direção Ruby → Mendix;
ele **não** certifica a conclusão de Mendix → Ruby.

Novas exportações declaram `runtime_model: ruby`: o modelo de execução, esquema
de persistência, segurança e grafos vêm das definições Ruby carregadas. Não se
abre nem se gera um MPR para executá-los. O manifesto e metadados de identidade
continuam presentes; não são interpretados como código de negócio. MPR e
sidecar de reconstrução são preservados para round-trip, não como fallback de
execução. Aplicações antigas sem essa configuração mantêm o bridge legado;
faça nova exportação para obter o contrato novo.

Schemas de widgets pluggable são exportados separadamente em
`.mxrb/widget_schemas`, mantendo a revisão exata de cada widget por página,
layout ou snippet. Eles validam as propriedades Ruby sem abrir o MPR; não
contêm os valores de negócio dos widgets. Uma exportação nova exige esses
schemas e falha explicitamente se estiverem ausentes.

Widgets incomuns de layouts podem aparecer como `form_widget(Mxrb::Forms...)`:
suas propriedades continuam editáveis em construtores tipados, sem hashes ou
referências a fragmentos opacos. Essa representação não acrescenta um renderer
web para tipos ainda não suportados.

Isso não traduz automaticamente grafos sem declaração Ruby nem implementações
Java externas: exigem implementação Ruby/adapter explícito. Preservação desses
artefatos não conta como funcionalidade concluída.

### Dez widgets de apresentação e execução sem MPR

`menu_bar` e `navigation_tree` usam menus recursivos de `app/presentation`, com
ações de página/microflow/nanoflow, parâmetros, traduções de legenda, ícones e
filtragem pelas permissões. Referências mantêm o módulo de origem do menu;
ações negadas são removidas mesmo quando seus filhos continuam autorizados. `navigation_list`
preserva conteúdo e ações de seus itens. `snippet` expande widgets reutilizáveis
com parâmetros nomeados de objetos/escalares, mapeamentos e proteção contra
recursão. DataViews podem editar objetos diferentes no mesmo snippet sem trocar
o objeto da página. Parâmetros ausentes são reportados.
`static_image` aponta para arquivos exportados em `frontend/public/assets/images`.
`scroll_container` preserva as cinco regiões, dimensões em pixels/percentual,
layouts headline/sidebar e os modos de abertura/fechamento, sobreposição e
deslocamento. Layouts compartilhados também são declarações Ruby em
`app/presentation`: seus placeholders recebem argumentos nomeados e layouts
aninhados são compostos a cada leitura da página, com detecção de ciclos.

`reference_set_selector`, incluindo a forma nativa InputReferenceSetSelector,
grava coleções de referências e respeita bloqueios herdados. Referências aos
objetos-alvo e leitura das associações são autorizadas no backend. Caminhos
compostos resolvem um único objeto proprietário antes de gravar; caminhos
ambíguos/vazios não viram consultas sem escopo. O servidor avalia XPath antes da
paginação: comparações, booleanos, aritmética, funções de strings, referências
a variáveis, caminhos de associações diretas/inversas e predicados aninhados.
Por exemplo, `[App.Item_Tags/App.Tag[Name = 'Visible']]` filtra pelo objeto
relacionado. Caminhos vazios não correspondem a objetos e comparações de conjuntos
são existenciais. O mesmo avaliador atende retrieves de microflows.
Cada objeto e membro acessado pela consulta HTTP passa por autorização; campos
privados não podem ser usados para inferir resultados. O contexto de
`$currentObject` é recuperado do banco e autorizado. Referências previamente
selecionadas fora do filtro são preservadas. Sintaxe inválida é rejeitada, com
limites de tamanho e profundidade. Isso não implementa todos os eixos, tokens e
funções do XPath nativo.

`file_manager`, `image_uploader` e `image_viewer` usam `/api/files/:entity/:id`.
O backend exige autorização sobre o objeto e seu membro `Contents`; mutações
por cookie também exigem CSRF. Conteúdo binário fica no banco SQLite, com teto
de 20 MiB por arquivo. Nome e MIME fornecidos pelo cliente não controlam caminhos
de disco nem conteúdo executável: somente assinaturas raster reconhecidas são
exibidas inline; os demais arquivos são anexos, com `nosniff` e CSP restritiva.
Limites/extensões próprios do widget são verificações adicionais da UI, não uma
política de segurança do servidor. O modelo Ruby pode declarar
`file_policy max_bytes: 1048576, extensions: %w[png], images_only: true`, aplicada
também contra uploads que ignoram a UI. `Name`, `FileSize` e `HasContents` são
atualizados também quando herdados de `System.FileDocument`. `generalizes`
resolve atributos da cadeia de entidades nas tabelas, nos objetos Ruby e no
schema enviado ao frontend. Consultas pela entidade base encontram seus subtipos,
inclusive associações com destino em `System.FileDocument` ou `System.Image`.
Uploads para subtipos de `System.Image` exigem assinatura raster. CRUD e arquivos
verificam as permissões do tipo concreto: consultar pela base não concede acesso
adicional. As regras de acesso continuam próprias de cada entidade, conforme o
[contrato de segurança do Mendix](https://docs.mendix.com/refguide/access-rules/).
Um trigger transacional remove blobs na exclusão pelo runtime, inclusive com
eventos desativados; rollback SQL e restauração de snapshots do interpretador
restauram registro, conteúdo e miniaturas. Downloads usam cookie de mesma origem.
Imagens usam fontes de contexto, associação, microflow e nanoflow; dimensões
percentuais/automáticas, fallback e abertura da imagem são cobertos.

`show_as_thumbnail` solicita uma miniatura PNG real pelo mesmo endpoint, com
`thumbnail_width` e `thumbnail_height` entre 1 e 1024. A imagem mantém proporção,
não é ampliada e tem orientação corrigida e metadados removidos. GIF/WebP animado
usa o primeiro quadro. O cache no SQLite é invalidado por substituição/exclusão
do arquivo e respeita as mesmas permissões do download original.
O processamento requer ImageMagick 7 (`magick` no PATH), ou ImageMagick 6 com
`MXRB_IMAGEMAGICK=convert`. A ausência do worker ou imagem inválida gera erro
explícito. A execução usa argumentos separados, decodificador raster explícito,
limites de memória/tempo e encerramento após 15 segundos, seguindo as opções de
[recursos do ImageMagick](https://imagemagick.org/security-policy/). A CI instala
e executa esse worker; downloads originais não precisam dele.

O fixture `spec/fixtures/ruby_presentation_widgets/project.rb` testa os dez tipos,
recursos exportados, edição pública e persistência. O cenário
`spec/fixtures/frontend_browser/ruby_presentation_widgets_flow.json` verifica
33 passos no Chromium, inclusive seleção filtrada por associação aninhada,
persistência após recarregar, solicitação de thumbnail, navegação e abertura
de região lateral com largura de 240 px,
com MPR e sidecar removidos da aplicação de teste. Upload é coberto por testes de
componente e API. `ruby_standalone_runtime_spec.rb` proíbe abrir projetos MPR e
verifica alteração de fluxos, chamada interna a Ruby personalizado e reabertura
do banco; custom actions têm teste próprio de resolução sem MPR.

Os contratos de XPath por associação, persistência polimórfica de arquivos e
miniaturas reais têm gates em `spec/runtime/xpath_spec.rb` e
`spec/ruby_runtime_compatibility_spec.rb`, incluindo reinício, permissões,
cache, rollback, HTTP e runtime proibido de abrir MPR.
O Sudoku usado na CI também inicializa 9 módulos, 19 páginas e 4 entidades
persistentes sem MPR. Senhas de demonstração ocultadas na exportação não são
necessárias para construir o modelo de autorização; credenciais do runtime
continuam sendo configuradas no `SessionManager` pelo ambiente da aplicação.

Limites ainda abertos: funções/eixos/tokens restantes do XPath completo,
equivalência de todos os eventos/validações herdados do runtime Mendix,
ações cliente além do recorte abaixo, parâmetros tipados/variáveis locais mais
avançadas e integrações particulares. Layouts móveis/nativos, comportamento
responsivo exato de cada tema e equivalência visual com Studio Pro não estão
certificados. Os limites novos têm testes em `ruby_advanced_presentation_spec.rb`
e nos componentes React; isso não elimina os gates pendentes em projetos reais.
Esse gate certifica o fixture e os contratos descritos, não conversão universal.

### Ações cliente e layout responsivo

`save_changes`, `cancel_changes`, `delete` e `close_page` executam ações cliente
sem procurar microflows com esses nomes. A opção `close_page: true/false` de
salvar/cancelar/excluir é preservada na leitura, no Ruby editável e na reconstrução
Mendix. Efeitos `close_page` de microflows e nanoflows também são aplicados.
Voltar/Avançar restaura a página e seu objeto, atualizado pelo backend; fechar
na primeira página não sai da aplicação.

Páginas com Salvar/Cancelar, inclusive em snippets compartilhados, mantêm
rascunhos dos membros editados. Salvar inclui o texto ainda em foco e envia os
objetos persistentes em uma transação (`POST /api/records/commit`, até 1.000
objetos): erro ou falta de permissão desfaz o lote inteiro. Cancelar restaura a
última versão confirmada. Falhas de gravação preservam o rascunho para nova
tentativa; edições feitas durante uma gravação permanecem pendentes. DTOs
continuam locais. Páginas sem essas ações mantêm a gravação imediata existente.
Uploads e efeitos já persistidos por microflows não pertencem a essa transação
de edição. Excluir usa o objeto de contexto; exclusão múltipla, seleção de
`SourceVariable`, confirmações nativas e os demais tipos de ação continuam
pendentes. Popups são apresentados pela navegação de páginas, sem uma pilha
visual de janelas modais.

Perfis offline (nativos, ou web marcados como offline) trabalham sobre uma
cópia local em IndexedDB das entidades configuradas no perfil. Abrir a
aplicação com `?profile=Nome` escolhe o perfil: ao iniciar e após o login o
cliente sincroniza (`POST /api/sync`), enviando os objetos criados, alterados e
excluídos no dispositivo e baixando as entidades com modo `All` sob a restrição
XPath do perfil; entidades `None` são limpas e `NoneAndPreserveData` ficam como
estão. Os envios passam pela mesma transação e validação de `/api/records/commit`
(um erro mantém todas as alterações pendentes no dispositivo); um objeto que o
servidor já excluiu volta como conflito e sai da cópia local. Nanoflows desses
perfis leem, confirmam, excluem e restauram objetos na cópia local; a atividade
Synchronize sincroniza tudo ou apenas os objetos das variáveis indicadas, e sair
da aplicação apaga a cópia local. `GET /api/sync?profile=Nome` descreve a
configuração; recuperações offline com XPath ainda não são suportadas.

LayoutGrid aplica pesos de 1–12, `grow` e `auto` por desktop, tablet (até 991 px)
e celular (até 767 px), quebra de linha e alinhamentos de linha/coluna. Isso
certifica o grid web declarado; não equivale a aplicativos móveis nativos nem
a todos os breakpoints e estilos de temas particulares.

O fixture de apresentação existente verifica 54 passos no Chromium, incluindo
cancelamento, confirmação, persistência após recarga e retorno à página anterior.
Dois cenários adicionais verificam o mesmo grid em 800 px e 390 px. Os três
rodam com acesso ao MPR proibido. Testes React cobrem texto em foco, falha/retry,
múltiplos objetos e histórico do navegador.

### Campos e Data Views editáveis

A exportação expõe no Ruby da página a editabilidade do campo, condição,
estilo somente leitura, placeholder, senha, limite de tamanho, rótulo acessível,
obrigatoriedade ARIA, tabulação e autocomplete. Alterar essas opções em
`app/pages/**/*.rb` muda a projeção servida pelo backend Ruby; não exige
recompilar um MPR. A apresentação React aplica as opções suportadas.

Data Views propagam o bloqueio de edição aos campos, inclusive em views
aninhadas. Condições booleanas de expressão são avaliadas com tipos, parênteses,
precedência e strings literais, sem `eval`. Condições desconhecidas ou ainda
opacas não liberam edição. Papéis de módulo são combinados com as expressões;
variantes nativas adicionais precisam de seus próprios contratos.
As regras de autorização do backend continuam independentes desse controle UI.

Condições por valor de atributo (booleano ou enumeração) são exportadas como
`input_condition(attribute:, conditions: [["true", true], ...], source:)` e
`editable_when`/`visible_when` com os mesmos pares, sem identificadores do modelo.
Como o MxBuild 11.12.1 compila essas condições, a UI as avalia como "o atributo
é igual a um dos valores marcados", com `(empty)` para valor vazio, lendo o
objeto do Data View indicado em `source:`. Fontes desconhecidas continuam
bloqueadas. Com isso, a exportação Ruby de uma cópia de um projeto real privado passa
a auditoria do código público e o round-trip idêntico.

A Data grid 2 é exportada pela chamada tipada `data_grid`, com `xpath:` da fonte
de dados, `sort: [sort_by(...)]`, `on_click_trigger: "double"` e um bloco
`header` com os widgets do cabeçalho (`filtersPlaceholder`). Cada `column` aceita
`association_path: [[associação, entidade], ...]`, `dynamic_text:` com
`parameters:`, `hidable:`, `width: "auto_fit"|"manual"`, `size:`, `alignment:` e
um bloco com o conteúdo customizado, renderizado com a linha como contexto. Os
filtros usam `grid_filter(:text, operator: :contains)`; `grid_filter(:drop_down)`
lista os valores de atributos booleanos ou de enumeração e não aparece sobre
associações. `filter_attributes: [...]` é a lista de filtros da grid (`filterList`):
o Text filter colocado no cabeçalho busca nos atributos String dessa lista, e a linha
aparece quando qualquer um deles casa, com o operador escolhido (`defaultFilter`,
seletor se `adjustable`), depois do `delay`; `valueAttribute` e `onChange` rodam a
cada valor novo. Uma fonte de microflow, nanoflow ou associação vira `source:`
(`microflow_source(...)`, `nanoflow_source(...)` ou `association(...)`, como no Data View)
na Data grid 2, na Gallery e em `data_source(source: ...)` dos widgets pluggable; o
navegador carrega a lista uma vez, com os mapeamentos de parâmetros, e filtra, ordena e
pagina localmente. A UI grava `grid-template-columns` como o widget nativo: `autoFill`
divide o espaço por `size`, `autoFit` segue o conteúdo e `manual` usa pixels. O
runtime preenche `System.grantableRoles` a partir dos papéis gerenciáveis da
segurança do projeto, e assim a XPath da Account_Overview do módulo
Administration mostra as contas cujos papéis o usuário atual pode conceder.

O schema do cliente inclui as entidades e associações do módulo System (sem a
senha), e um `reference_selector` sobre um reference set, como `System.UserRoles`,
vira uma seleção múltipla dos objetos de destino. Um botão de microflow sem
mapeamento de parâmetros passa o objeto do seu Data View ao único parâmetro não
mapeado de entidade compatível, como o Mendix faz; assim o Save do popup New
Account do módulo Administration cria a conta. Um Data View por associação
mantém os widgets e seus rascunhos montados enquanto recarrega o mesmo objeto.

Numa página com Save/Cancel, uma chamada de microflow leva os objetos editados
(sem commit), como o cliente do Mendix; rascunhos alcançados de novo por uma
associação mantêm o token, e a mudança é aplicada à mesma instância que o
microflow grava. Depois de um microflow num popup, a página de baixo recarrega.
Uma ação de página sem argumentos mapeados recebe o objeto em que o evento age,
como a linha de um grid. Labels importam a legenda e a visibilidade por valor de
atributo (`text ..., visibility: input_condition(...)`), e botões importam o
ícone de coleção (`button ..., icon: "Atlas_Core.Atlas_Filled.pencil"`); uma
legenda vazia continua vazia.
Textos com modo de renderização H1–H6 ou parágrafo
(`text ..., render_mode: :h2`) e botões do tipo Link (`button ..., render_type: :link`)
são renderizados como no cliente Mendix; o Tab Control usa o markup de abas do
Atlas, e a Data grid 2 mostra booleanos como Yes/No.
`input_condition` aceita `roles:` e `ignore_security:` quando a condição também
restringe papéis de módulo; a Data grid 2 em snippets usa a mesma chamada tipada
das páginas; e nanoflows excluídos que citam elementos removidos do modelo (o
Studio Pro não verifica documentos excluídos) geram um corpo vazio em vez de
interromper a exportação. Com isso, cópias de projetos reais privados e o
Sudoku passam a auditoria do código público e o round-trip idêntico.
Os filtros da Data grid 2 têm o seletor de operador do widget (Contains, Starts with,
Greater than, Between, Empty...), e os filtros drop-down mostram Select/Yes/No.
O runtime cria um `System.Language` por idioma do projeto, com a descrição do
Mendix (`en_US` é "English, United States"), e o widget Language selector lista
esses idiomas e troca o idioma da página.
Layout grids são renderizados com as classes do Atlas (`mx-layoutgrid`, `row`,
`col-lg-*`/`col-md-*`/`col-*`, `align-self-*`), de modo que o tema do projeto
cuida do layout; um grid de reserva com especificidade zero cobre temas sem
Atlas.
As design properties de widgets, linhas e colunas de layout grid são declaradas
no Ruby, como `design: design_values(Size: "Large", Spacing:
design_sides("margin-left": "S"))`: Toggle é `true`, opção é o nome e Spacing
lista lados e opções. Data views mantêm suas `design_properties` tipadas. A
aplicação resolve as declarações atuais com os `design-properties.json` do tema
exportado ao servir cada documento (`btn-lg`, `spacing-inner-top`,
`flex-row`...). Alterar, apagar ou mover uma declaração muda as classes
servidas. `.mxrb/design_classes.json` guarda apenas as classes de fragmentos
nativos tipados sem declaração. O botão
de menu lateral mostra o ícone da coleção, o filtro de data da Data grid 2 tem o
botão de calendário e um visualizador de imagem sem conteúdo mostra a imagem
padrão.
Para um usuário autenticado, o Language selector grava o idioma escolhido em
`System.User_Language` (`POST /api/session/language`) e o recupera de
`/api/session`, como o cliente Mendix.
Seletores de referência recarregam as opções só quando os dados do servidor
mudam, não a cada edição mantida no navegador, e colunas da Data grid 2 sobre o
mesmo atributo (como a coluna de ações) mantêm identidades próprias.
Linhas e colunas de layout grid, que não têm nome, levam a declaração consigo, então
reordená-las no Ruby mantém `cards` e `flex-row` nos elementos certos.
Como o MxBuild faz em `dist/widgets.css`, a exportação junta o CSS próprio dos
pacotes `.mpk` dos widgets pluggable usados pelo projeto, com os assets que ele
referencia, em `frontend/src/generated/platform/widgets/widgets.css`, carregado
antes do tema (a seta do Language selector e os estilos do filtro de data vêm
daí). A Data grid 2 mostra a seta da ordenação ativa e o filtro de data segue o
markup nativo.
Classes dinâmicas são avaliadas como expressões (`'sd-pb-' + toString(...)` vira
`sd-pb-12`), e um AutoNumber começa no seu valor padrão, como no Mendix.
Ao abrir uma página, o foco vai para o primeiro elemento focável conforme o
Autofocus da página (Always; DesktopOnly, fora de dispositivos de toque; Never),
salvo se o usuário já focou algo. As classes de design properties de um layout
vão para os widgets do layout embutidos na página, e as da página para os dela,
mesmo quando os nomes se repetem.
Data views seguem a largura de rótulo do modelo: com `label_width` maior que 0,
os campos ficam em `form-group` horizontal (`control-label col-sm-N` e
`col-sm-(12-N)`); com 0, rótulo acima (`no-columns`). A data view usa o markup
nativo (`mx-dataview`, `form-horizontal`/`form-vertical`, `mx-dataview-content`,
`mx-dataview-controls`), o checkbox é um `form-group mx-checkbox`, e seletores de
reference set são o Combo box de multisseleção. Popups focam o primeiro campo
depois que os dados carregam, e dropdowns vazios mostram uma opção em branco.

Eventos de foco, alteração e saída recebem o objeto atualizado; alteração e
saída aguardam a gravação. Respostas da API não remontam o campo nem removem
seu foco. Objetos vindos do servidor permanecem persistentes; falhas de gravação,
inclusive 404, são exibidas em vez de simular sucesso local.

`listen_to` acompanha a seleção da grade nomeada na página, sem confundir a
seleção de outra grade. Fontes por associação percorrem cada etapa usando o
objeto anterior e param em ligações vazias, sem consultar toda a entidade.

O fixture `spec/fixtures/ruby_frontend_editability/project.rb` e o cenário
`spec/fixtures/frontend_browser/ruby_editability_flow.json` verificam edição
condicional, seleção e persistência após recarregar, usando somente Ruby e
React. Testes de componente cobrem escrita rejeitada, foco, eventos, condições
e associações com múltiplas etapas. Isso fecha esse recorte, não toda a matriz
de frontend nem todas as dependências do baseline.

### Seleção por rádio, títulos e abas

`radio_button_group` oferece seleção booleana ou por enumeração, legendas,
orientação horizontal/vertical, navegação nativa por teclado, persistência e
eventos de foco/saída do grupo. Respeita os bloqueios herdados de Data Views;
opções desconhecidas são sinalizadas, sem substituir o valor armazenado.
Valores de enumeração curtos e qualificados são reconhecidos. A gravação
preserva a representação recebida, e comparações com literais de enumeração
em condições reconhecem ambas sem confundir tipos qualificados diferentes.

O schema servido usa os valores e traduções Ruby das enumerações exportadas,
com fallback ao manifesto para definições legadas sem implementação carregada.
Alterar `app/enumerations/**/*.rb` não exige recompilar o MPR; recarregue a
aplicação para obter o schema atualizado. Aplicações `runtime_model: ruby`
descobrem novas declarações carregadas e reconciliam remoções e renomeações;
entradas legadas precisam de nova exportação. O manifesto permanece como
metadado privado de reconstrução, sem exigir cadastro manual do runtime.

`page_title` usa o título da página Ruby carregada. `tab_control` seleciona um
painel por vez, suporta setas/Home/End e mantém os campos dos painéis já abertos
montados, preservando rascunhos. Painéis ainda não abertos são carregados sob
demanda. O fixture `spec/fixtures/ruby_frontend_core_widgets/project.rb` e o
cenário `spec/fixtures/frontend_browser/ruby_core_widgets_flow.json` verificam
esse comportamento, condições por enumeração e persistência após recarregar.
Variantes nativas de abas ainda não projetadas não estão cobertas por esse contrato.

## O que o MXRB garante

O modo Ruby possui três classes explícitas de portabilidade:

- `native`: a declaração Ruby é materializada como documento editável no MPR;
- `preserved_native`: o documento Mendix original permanece no sidecar reversível;
- `runtime_only`: o código funciona no runtime Ruby/TypeScript do MXRB, mas não
  se torna sozinho uma página ou fluxo nativo do Studio Pro.

Audite um projeto antes de entregá-lo:

```bash
bundle exec mxrb portability .
bundle exec mxrb portability . --json
bundle exec mxrb portability . --require-native
```

`--require-native` termina com código diferente de zero quando existe código que
depende do runtime MXRB. Isso impede usar “round-trip sem perda” como sinônimo
incorreto de “todo o código virou documento Mendix”.

O relatório também lista os widgets plugáveis que o frontend gerado renderiza só
de forma aproximada (`[WIDGET APPROXIMATE]`, com o que falta) ou não renderiza
(`[WIDGET UNSUPPORTED]`), com as páginas, snippets e layouts que os usam. Um widget
web que o bridge não renderiza executa o próprio build quando o `widgets/*.mpk` do
projeto traz um (`<Nome>.mjs`): a exportação o copia para
`frontend/src/generated/bridge/vendor/widgets` e um host genérico lhe entrega a API
de widgets plugáveis (`EditableValue`, `ListValue` com filtro, ordenação e
paginação, `ActionValue`, `DynamicValue`, atributos vinculados, expressões e regiões
de widgets, números `Big`, `mendix/filters/builders`); esse widget sai do
relatório. Um widget Dojo (`mxui/widget/_WidgetBase`) dos pacotes do projeto
roda do mesmo jeito por um host legado: um pequeno loader AMD entrega seus próprios
scripts e templates, shims de Dojo, dijit e mxui, um `window.mx` respondido pelo
runtime (`mx.data.get`/`action`/`subscribe`, `mx.ui.action`, `mx.session`,
`mx.parser`) e `MxObject` sobre os registros da página, e os reference sets que ele
altera são gravados como qualquer outra edição. Caminhos de entidade e restrições
desses widgets são projetados como o client os entrega (`Modulo.Assoc/Modulo.Entidade`
e o XPath) e voltam inalterados no round-trip. As JavaScript actions do próprio projeto que os
nanoflows exportados chamam também rodam a partir do `javascriptsource`, salvo
quando um adaptador verificado as cobre: os argumentos chegam como o client os
entrega (`MxObject`, `Big`, `Date`), `mx-global` instala o mesmo `window.mx`, cujas
chamadas de refresh, progresso, confirmação, mensagem e logout chegam à aplicação
em execução, e as mudanças nos objetos voltam ao nanoflow. Actions que importam
pacotes ausentes do próprio `node_modules` seguem indisponíveis; actions escritas
para React Native precisam de adaptador verificado ou falham a exportação. Fora isso, em execução, um widget não suportado mostra um placeholder
visível (`role="alert"`, `data-mxrb-unsupported`) em vez de ficar vazio. Propriedades de microflow e
nanoflow são projetadas como nomes qualificados e strings traduzíveis como
`translatable_text([["en_US", "…"], …])`, preservando todos os idiomas e os ids das
traduções ao gravar; com isso HTML snippets (HTML, ou JavaScript executado com
`this` no elemento e `contextObj`), microflow timers, tabelas CSV e iframes rodam
na aplicação Ruby.

Entidades, atributos e validações `required`/`unique` declarados em Ruby voltam
ao domínio Mendix. O contrato inclui documentação, valor padrão, tamanho de
string, localização de data, referência de enumeração e associações locais ou
cross-module. Associações incluem tipo, owner, storage format, documentação,
delete behavior e identidade nativa estável. Microflows e nanoflows
com grafo coberto pelo DSL são exportados automaticamente com bloco `native` e
`body_fingerprint`; ao editar o corpo Ruby, a recompilação atualiza o documento
Mendix. Grafos ainda não mapeados ficam intactos no sidecar e aparecem como
`runtime_only`.

Novas páginas que precisam existir no Studio Pro devem usar `Page.native`. Uma
rota React manual continua sendo uma rota React — o relatório não a promove
artificialmente a página Mendix.

A matriz por superfície, com a diferença entre leitura, preservação e edição,
está em [Cobertura Ruby nativa](cobertura-ruby-nativa.md).

## TypeScript que roda dentro do Mendix

Para um componente React/TypeScript tornar-se um artefato Mendix, desenvolva-o
como pluggable widget oficial:

```bash
mkdir -p widgets-src
bundle exec mxrb widgets new OrderSummary widgets-src
cd widgets-src/OrderSummary
npm start

cd "$PROJECT_ROOT"
bundle exec mxrb widgets build widgets-src/OrderSummary \
  --project "$PROJECT_ROOT"
bundle exec mxrb widgets sync project.rb build/App.mpr
```

O comando `new` chama o gerador oficial fixado
`@mendix/generator-widget@11.11.0`. `build` executa `npm ci` e `npm run release`;
o resultado é um `.mpk`, o formato oficial descoberto pelo Studio Pro na pasta
`widgets`. O `widgets sync` existente lê o schema do MPK e sincroniza as
propriedades no MPR.

O MXRB falha antes de escrever quando a DSL concisa tenta levar toolbar ou
`on_change` do fallback de Data Grid 2 ao schema oficial: essas formas não são
estruturalmente equivalentes. Use botões core explícitos para chamar microflows
ou nanoflows, ou implemente a interação no próprio pluggable widget.

Referências oficiais:

- <https://docs.mendix.com/apidocs-mxsdk/apidocs/pluggable-widgets/>
- <https://www.npmjs.com/package/@mendix/generator-widget>

## Sessão segura no frontend React

O scaffold não grava bearer token no `localStorage`. Login cria cookie de
sessão `HttpOnly; SameSite=Strict`; requisições de mesma origem usam
`credentials: same-origin`, e mutações autenticadas por cookie exigem
`X-CSRF-Token`. Configure `MXRB_SECURE_COOKIES=true` quando a aplicação for
servida por HTTPS. Bearer tokens estáticos continuam disponíveis para clientes
de integração que não são navegador.

## Editor e LSP

Projetos novos e exportados incluem `.ruby-version` e `ruby-lsp` no grupo de
desenvolvimento. Depois de `bundle install`, o LazyVim detecta Ruby LSP; o
frontend usa o TypeScript language server fornecido pelo projeto.

```bash
bundle install
npm ci --prefix frontend
nvim .
```

Atalhos LazyVim mais úteis: `gd` vai à definição, `gr` mostra referências,
`K` mostra documentação, `<leader>ca` abre code actions, `<leader>cr` renomeia,
`<leader>cf` formata e `<leader>xx` abre diagnósticos.

### Edição reversível de páginas exportadas

A compilação sincroniza bindings de atributos, fontes de DataView, ações e argumentos, parâmetros e variáveis de páginas, roles e propriedades de popup. Inclusão e movimentação usam os slots nativos reconhecidos. Para preservar identidade ao renomear, use `App::HomePage.rename_widget("Old", to: "New")` após a configuração. Trocar o tipo de um widget mantendo o nome substitui o widget no mesmo lugar e preserva os widgets armazenados abaixo dele; a troca é recusada quando outro elemento referencia o widget. Layouts e snippets podem ser criados ou removidos; referências pendentes impedem a remoção. Atualize os chamadores junto com nomes de parâmetros.

Traduções secundárias são explícitas em `title_translations`, `caption_translations`, `placeholder_translations` e `aria_label_translations`; o texto principal continua no campo original. Propriedades Marketplace são aplicadas usando o schema embutido, preservando o restante do widget. Isso descreve o contrato de edição, não uma certificação universal: consulte o [plano e as provas de editabilidade](../planning/ruby-editability.pt-BR.md) para limites e validação nativa.

A declaração `App::HomePage.navigation(caption: "Início", home: true)` também funciona em páginas exportadas com `configure`: atualiza o item de menu e, quando solicitado, a página inicial, preservando os widgets existentes. A segunda conversão mantém essas alterações.

A criação de layouts e snippets respeita o armazenamento de cada versão, incluindo `Widget` singular antes do Mendix 7.17. Propriedades Marketplace escalares usam o campo nativo correspondente; ações locais recebem o módulo e objetos aninhados mantêm campos não editados. As fixtures públicas de negócio e Charts verificam edições reais, persistência, chamada HTTP e segunda conversão nos runtimes Ruby e Mendix. Os resultados e limites estão na [certificação local](../evidence/ruby-editability-local-2026-11-28.json).
