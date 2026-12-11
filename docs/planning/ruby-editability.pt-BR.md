# Editabilidade após converter MPR para Ruby

Auditoria iniciada em 18/11/2026. Escopo inicial: páginas, layouts e snippets
exportados com `--mode ruby`. A preservação de um documento e a geração de um
pacote executável não demonstram, sozinhas, que suas propriedades podem ser
alteradas pelo código Ruby da aplicação.

## Critério de aceite

Cada operação precisa demonstrar, separadamente:

1. Qual declaração pública Ruby representa o campo original.
2. Qual edição foi aplicada nessa declaração, sem editar o sidecar ou a baseline.
3. Que o MPR reconstruído contém exatamente a edição nativa esperada, comparando
   todas as units e preservando campos e identidades não relacionados.
4. Que uma segunda exportação e reconstrução mantém a edição.
5. Que o MxBuild da versão do projeto gera um pacote quando o cenário é nativo.
6. Que o comportamento observável funciona no runtime correspondente quando
   a alteração afeta interação ou persistência.

O relatório `portability` descreve a materialização em Mendix; seu status
`native` não deve ser interpretado como cobertura de todas as operações de
edição Ruby. Uma operação não testada permanece não certificada. O JSON de `portability`
agora inclui `ruby_page_editing`, com as opções escalares e as limitações
explícitas desse contrato, sem convertê-las em alegação de certificação.

## Achados reproduzidos

- **Estilo de botão e hierarquia de texto:** o Sudoku exportava `button_style`
  e `render_mode`, mas a reconstrução recusava mudanças nesses campos. Os dois
  ensaios reais anteriores à correção falharam com `PageEdits::UnsupportedEdit`.
- **Propriedades de inputs e DataViews:** a apresentação Ruby expunha opções
  que `PageEdits` não transferia para o documento. O primeiro lote acrescenta
  sincronização explícita de escalares, sem reconstruir o widget inteiro.
- **Contrato da página:** parâmetros, variáveis, popup, autofocus e `excluded`
  não participavam da comparação das páginas Ruby. Agora uma alteração não
  suportada nesses valores interrompe a compilação, em vez de desaparecer.
- **Diferença entre versões:** DataView usa `Editable: true/false` nas fixtures
  Mendix 7/9 e `Editability: Always/Never` no Mendix 11. A correção preserva o
  campo original; `conditional` não é aceito na representação booleana.

## Primeiro lote de operações

O plano [property_cases.json](../../spec/fixtures/presentation_edits/property_cases.json)
fixa três projetos públicos e 33 alterações em campos existentes:

| Projeto | Versão | Alterações |
|---|---|---:|
| ConnectorKitDemo | 7.5.0 | 10 |
| FirstMedix App | 9.6.1 | 10 |
| Sudoku | 11.12.1 | 13 |

As operações cobrem `editable`, `read_only_style`, `password`, `max_length`,
`tab_index`, `label_width`, `show_footer`, `aria_required`, `button_style` e
`render_mode`. A suíte isolada também verifica `render_type`, uma segunda
exportação, rejeição de valores inválidos, campos inexistentes, tipos nativos
incompatíveis e divergência da baseline. Também permite definir `render_type`
e `render_mode` quando seus valores padrão foram omitidos da declaração exportada. Campos não presentes na versão de
origem continuam sendo recusados; nenhum default de outra versão é introduzido.

```sh
bundle exec ruby script/certify_presentation_edits \
  --plan spec/fixtures/presentation_edits/property_cases.json \
  --fixtures local-projects/matrix --output /tmp/property-edits
bundle exec rspec spec/ruby_page_property_edits_spec.rb
```

O diretório de saída deve ser novo. A raiz das fixtures deve conter
`ConnectorKitDemo`, `MendixApp` e `mxcli-sudoku`, nas revisões/checksums do plano.
A certificação remove a cópia de runtime do MPR antes de compilar. A fixture
original permanece intacta. `edits.json` registra cada valor anterior e novo;
`cases.json` encaminha somente casos aprovados ao oráculo nativo.

O workflow `Legacy MxBuild oracle` inclui três casos adicionais para essas
propriedades e exige `--require-build`. Comparação estrutural e aprovação
nativa têm resultados separados. O cenário
`page_property_edits_flow.json` verifica em 44 passos o título `h2`, o estilo
do botão, recarga e gameplay no Chromium, sem erros de console. A cobertura sintética de uma propriedade
não certifica automaticamente todas as versões, widgets ou combinações.

### Reprovação nativa que a comparação estrutural não detectou

No [primeiro ensaio nativo](https://github.com/lucamykael/mxrb/actions/runs/44364326890),
os três casos de propriedades foram reprovados: ocultar o rodapé externo de
`Administration.Account_New` deixava botões incompatíveis com a regra do Mendix
para rodapés ocultos. O MPR correspondia exatamente à edição solicitada, mas essa
edição não formava uma página válida. O plano passou a mostrar o rodapé interno,
originalmente vazio, mantendo os botões externos. A reprovação fica registrada
como evidência de que comparação integral não substitui compilação nativa;
`PageEdits` implementa apenas as regras de consistência do Studio Pro listadas
neste documento.

## Textos de inputs, popup e preservação da base

O sincronizador também aplica `placeholder` e `aria_label` em text boxes,
inputs numéricos e text areas, quando o contêiner nativo existe. A edição altera
a primeira tradução, que é a representada na declaração Ruby; as outras
traduções, o fallback, os parâmetros e suas identidades são preservados. Para
um texto sem traduções, uma tradução é criada no idioma padrão do projeto.
Referências como `{1}` precisam permanecer presentes no texto parametrizado.

Em popups existentes, `width`, `height` e `resizable` passam a ser editáveis.
O lote seguinte acrescenta ação de fechamento, parâmetros, variáveis, acesso e
autofocus. Mudanças de modo precisam concordar com o layout selecionado. Dimensões devem ser inteiros não negativos representáveis no campo
nativo; a disposição final também depende do layout e do tema.

A prova começa com uma reconstrução sem edições. Ela detectou dois casos de
perda agora cobertos por regressões: documentação REST com uma seção legada
`Responses:` e marcadores diferentes nas listas de atributos de índices do
mesmo domínio. A extração de metadados de respostas mantém a documentação
original; cada índice existente conserva seu marcador individual.

`ruby_page_text_popup_edits_spec.rb` compara edições com documentos esperados
independentes e verifica reexportação. O cenário
`ruby_text_popup_edits_flow.json` confere os textos e dimensões editados, ausência
dos controles de redimensionamento e continuidade dos fluxos de popup aninhado.
Essas provas não substituem as regras de consistência do Mendix. Duas delas
são verificadas por `PageEditConsistency` nos inputs que a edição tocou: um
`max_length` maior que o tamanho do atributo string vinculado é recusado, e um
input não pode ter legenda visual e rótulo de leitor de tela ao mesmo tempo.
Com rótulo de leitor de tela, o contêiner de legenda vazio é removido, como na
fixture de acessibilidade, que mantém `LabelTemplate: nil` na base nativa.
Inputs que a edição não tocou não são verificados, para que uma inconsistência
já existente na baseline não bloqueie outras edições.

A [evidência pública](../evidence/ruby-text-popup-edits-2026-11-18.json) registra
zero diagnósticos nos dois modelos, dois pacotes novos gerados pelo MxBuild
11.12.1 e os 21 passos aprovados no Chromium. Projetos privados e seus
diagnósticos ficam fora desses artefatos públicos.

## Consultas de views no Mendix 10

No Mendix 10.24, a consulta precisa estar em `Source.Oql` da entidade. Manter
somente `SourceDocument` e o documento de consulta pode causar `CE6775`, mesmo
com o texto OQL preservado no projeto. A escrita e a sincronização Ruby agora
mantêm a consulta inline no Mendix 10 e atualizam o documento correspondente;
o Mendix 11 continua usando a referência ao documento.

`legacy_oql_view_spec.rb` cobre geração, os dois modos de exportação, edição
da consulta por Ruby e preservação de uma consulta existente quando somente a
referência é declarada. A fixture pública está em
`spec/fixtures/legacy_oql_view/project.rb`; para checagem nativa, aplique-a a
um projeto Blank criado pelo `mx create-project` do Mendix 10.24, que fornece
as configurações e recursos completos dessa versão.
O [ensaio nativo](../evidence/mendix10-oql-repair-2026-11-18.json) gerou pacotes
novos antes e depois da edição da consulta pelo Ruby, com zero erros e os
mesmos 21 avisos da fixture Blank.

## Backlog de editabilidade

| ID | Prioridade | Operação | Situação e prova necessária |
|---|---|---|---|
| EDIT-001 | P0 | Detectar alterações de contrato de página ignoradas | Implementado: alterações não suportadas em parâmetros, variáveis, popup, autofocus e exclusão falham explicitamente. |
| EDIT-002 | P1 | Sincronizar propriedades escalares já exportadas | 33 campos reais aprovados na comparação integral; 15 ensaios isolados também cobrem reexportação. A certificação nativa é registrada separadamente. |
| EDIT-003 | P1 | Alterar bindings, fontes de dados e ações de widgets | Implementado para atributos, DataView, variáveis, chamadas e argumentos. Testes de edição, preservação e segunda conversão; certificação nativa limitada aos cenários executados. |
| EDIT-004 | P1 | Adicionar, mover e renomear widgets em páginas existentes | Implementado nos slots reconhecidos; renomeação explícita atualiza referências de widget. Listas, campos singulares e identidades têm regressões. Trocar o tipo de um widget mantendo o nome substitui o widget no mesmo lugar e preserva os widgets já armazenados abaixo dele; a troca é recusada quando outro elemento referencia o widget (`ListenTarget`, `Widget`, `PopupCloseAction`) ou quando envolve a chamada de layout. Um projeto público 11.12.1 com um texto trocado por botão compilou no MxBuild 11.12.1 sem erros. |
| EDIT-005 | P1 | Editar parâmetros, variáveis, popup e acesso à página | Implementado; chamadas devem acompanhar alterações de nomes. Referências são verificadas após sincronizar páginas e recursos compartilhados. Fixture pública exercita contratos editados e segunda conversão. |
| EDIT-006 | P1 | Criar/remover layouts e snippets; mudar seus parâmetros | Implementado com rejeição de remoções ainda referenciadas ou com units filhas. Criação e segunda conversão preservadas em sete versões; chamadas verificadas na fixture nativa de contratos. A evidência abaixo distingue comparação estrutural e compilação nativa. |
| EDIT-007 | P1 | Editar propriedades e eventos de widgets Marketplace | Implementado e verificado em ColumnChart/BarChart com expectativa nativa independente, duas conversões e eventos persistidos. Quatorze regressões cobrem tipos de valor, objetos aninhados e baseline divergente; a certificação permanece limitada aos pacotes e operações testados. |
| EDIT-008 | P2 | Editar placeholder, acessibilidade, traduções e textos parametrizados | Implementadas traduções secundárias explícitas, parâmetros de caption e criação de contêiner de acessibilidade suportado. Formatação nativa não editada permanece preservada. |
| EDIT-009 | P1 | Inventário do projeto de uso real | Inventário revisado em 28/11/2026, com distinção entre declaração pública, preservação e execução. As provas públicas abaixo acrescentam domínio, associação, regra, microflow, nanoflow e navegação; a fixture pública de negócio acrescenta execução e chamada HTTP controlada. |

Os contratos desta tabela estão implementados e têm provas de edição explícita.
A certificação aplica-se às operações e versões documentadas, sem extensão
automática a combinações não testadas. Novas operações devem reproduzir a falha
e comparar o resultado com uma expectativa nativa independente.

## Contratos, referências e recursos compartilhados

A fixture `spec/fixtures/ruby_page_contract_edits/project.rb` parte do projeto
público de contratos, exporta Ruby e edita os arquivos da aplicação. Ela altera
nomes e referências de parâmetros e variáveis, acrescenta um snippet chamado
por uma página e um layout, e renomeia um botão explicitamente. A matriz Windows
inclui esse modelo editado e uma segunda reconstrução dele. O [registro público](../evidence/ruby-contract-edits-2026-11-18.json) separa checker, pacote e execução; a execução desta fixture passou no Runtime Mendix 11.12.1 em Linux em 28/11/2026, incluindo o chamador em snippet, a variável editada, o popup filho, o fechamento dos dois popups e a ação renomeada, sem erros de console. O mesmo cenário passou na VM Windows local, no modelo editado e na segunda reconstrução. O workflow repete essa prova; os resultados locais ficam separados da execução remota. No aplicativo Ruby, o cenário `ruby_contract_edits_flow.json` verifica a abertura pelo snippet, a edição da variável, sua passagem ao popup seguinte, o fechamento dos dois popups e a ação renomeada, sem erros de console.

`Page.rename_widget("Old", to: "New")`, chamada após `configure`, declara a
intenção de renomear. Alterar somente o nome no corpo do widget continua sendo
remoção/inclusão, sem promessa de preservar sua identidade. Referências de
widget, listen source e ação de fechamento acompanham a renomeação explícita.

`title_translations`, `caption_translations`, `placeholder_translations` e
`aria_label_translations` representam idiomas secundários. A primeira tradução
continua no título ou texto principal. As opções secundárias rejeitam mudanças
no idioma principal e baselines divergentes. Criar um rótulo de acessibilidade
em um input exige limpar sua legenda visual; um contêiner de legenda vazio é
removido para satisfazer a regra nativa que impede ambos simultaneamente.

As regressões de contratos incluem a atualização coordenada de um chamador em
snippet, remoção de variável sem uso e recusa de referências pendentes. A nova
fixture não certifica todos os widgets, versões ou fluxos de negócio. Regras
semânticas adicionais do Studio Pro continuam sendo verificadas pelo checker e
pelo MxBuild, separadamente da comparação estrutural.

### Alteração de valores em flows

Uma mudança isolada de mensagem também deve manter o diagrama. A regressão
`ruby_flow_edit_preservation_spec.rb` usa ordem de armazenamento diferente da
ordem de execução, curvas personalizadas e casos vazios legados. Depois da
edição Ruby, ela compara o documento inteiro, incluindo identidades, e repete
a exportação. A sincronização preserva a ordem quando os membros do grafo são
os mesmos, reconhece a equivalência entre caso vazio e `NoCase` e mantém
metadados não declarados. Alterações de estrutura continuam exigindo validação
própria; esta prova cobre mudanças de valores em um grafo existente.


## Auditoria além da apresentação — 28/11/2026

O inventário foi reconciliado com as declarações exportadas e os sincronizadores.
Seus resultados descrevem a superfície de edição; não convertem preservação ou
inventário em certificação de comportamento. Dados e relatórios de projetos
privados permanecem locais.

| Grupo | Superfície auditada | Prova pública desta continuação |
|---|---|---|
| Domínio | Classes `Record`, atributos, índices, validações e acesso | Alteração do comprimento de um atributo, com comparação integral e segunda conversão. |
| Associações | Declarações `association` dos modelos | Mudança de armazenamento de coluna para tabela, com comparação integral e segunda conversão. |
| Regras | Serviços com `flow :rule` | Mudança do retorno booleano, mantendo o restante do documento. |
| Microflows | Serviços com `flow :microflow` | Edição da mensagem e comparação integral do modelo reconstruído. |
| Nanoflows | Serviços com `flow :nanoflow` | Edição da mensagem, além da regressão existente de geometria e identidades. |
| Navegação | `Page.navigation` e DSL do projeto Mendix | Página inicial e item de menu declarados em uma página exportada, sem reescrever seus widgets. |
| Integrações | Contratos Mendix, rotas Ruby e adaptadores explícitos | URL e corpo REST editados em Ruby, com chamada a servidor HTTP local independente nos runtimes Ruby e Mendix. |

`spec/ruby_nonpresentation_edits_spec.rb` modifica somente as declarações públicas
Ruby nos seis cenários. Os cinco primeiros usam expectativas nativas editadas
independentemente e comparam o modelo inteiro. A prova de navegação confere o
destino, o item de menu, a preservação integral das páginas e a segunda conversão.
Ela reproduziu uma falha: páginas exportadas com `configure` eram ignoradas pelo
sincronizador de navegação porque não tinham um bloco `native`. A seleção agora
considera a declaração de navegação e envia somente páginas com definição nativa
para a reconstrução de widgets.

### Complemento local de 28/11/2026

A fixture `ruby_business_edits` altera somente fontes públicas exportadas: tamanho
de atributo, armazenamento da associação, condição da regra, valores do microflow,
mensagem do nanoflow, página inicial e URL/corpo de uma chamada REST. Nos runtimes
Ruby e Mendix, um texto de 65 caracteres é persistido, recuperado por associação e
aceito pela regra editada. O consumidor HTTP envia `edited=payload` a um servidor
local independente. O navegador verifica também a navegação e a mensagem do cliente.
O MxBuild 11.12.1 gerou pacotes novos do modelo editado e da segunda conversão;
os dois cenários nativos passaram sem erros de console.

A fixture `ruby_marketplace_edits` edita os pacotes reais ColumnChart e BarChart:
booleano, inteiro, enumeração, caption parametrizado, filtro XPath e ação em objetos
aninhados. Ela reproduziu a escrita incorreta de referências de atributos em
`PrimitiveValue`, nomes de ações sem qualificação de módulo e a substituição integral
de coleções que continham campos não projetados. O escritor usa o campo nativo do
tipo e o patch percorre individualmente membros com identidade estável; inserções,
remoções e reordenações continuam no reconciliador de coleções. Os cenários nativos
verificam o filtro, a apresentação e os dois eventos com persistência/refresh.
A própria fixture compara o modelo inteiro com uma expectativa nativa editada independentemente, incluindo todos os assets. O teste `ruby_marketplace_value_edits_spec.rb` compara documentos esperados
independentes para os tipos listados, incluindo recusa de baseline divergente.

`ruby_legacy_presentation_edits_spec.rb` cria layout e snippet em sete versões:
5.21.4, 6.10.8, 7.5.0, 7.17.0, 9.6.1, 10.24.0 e 11.12.1. O ensaio encontrou perda
de conteúdo de layouts até o Mendix 7 e o uso indevido de `Widgets` nos snippets
anteriores ao 7.17. A correção respeita o campo singular `Widget`, o contêiner
`VerticalFlow` para múltiplos filhos e a localização de `LayoutType` de cada geração.
O checker 5.21.4 também reproduziu uma falha por `FormCall: nil` e a ausência de um placeholder principal válido. Layouts novos recebem um `Forms$LayoutCall` vazio; no Mendix 5, `MainPlaceholder` usa a referência qualificada, enquanto as versões seguintes mantêm `MainPlaceholderName`. Todos os sete casos preservam o conteúdo na segunda conversão. A comparação
estrutural e a execução de compiladores nativos são registradas separadamente.
Na fixture pública completa TreeViewAndGridView, o MxBuild 5.21.4 no Windows
gerou pacotes novos da baseline, do modelo com layout/snippet adicionados e
da segunda conversão corrigida. Esse ensaio certifica compilação, sem alegar
execução do cenário no runtime legado.

A [evidência consolidada](../evidence/ruby-editability-local-2026-11-28.json)
registra os cenários executados. Na VM Windows, os seis builds 11.12.1 e os
seis cenários de runtime passaram: contratos de página, negócio e Marketplace,
cada um no modelo editado e na segunda conversão. O executor HTTP declara
o tipo de conteúdo e permite interrupção; a limpeza do runtime aguarda a
liberação de arquivos temporários pelo Edge antes de registrar sucesso.
A suíte completa passou com 3.381 exemplos,
zero falhas e 100% de cobertura de linhas e branches; o RuboCop passou em 975
arquivos. Os workflows incluem as novas fixtures e repetem os cenários nos dois
modelos. Após concluir a certificação local, o usuário autorizou a publicação
da próxima release; os checks remotos e a publicação são etapas posteriores
a este registro local.

A certificação tem os limites dos contratos e pacotes testados. A troca de
tipo de widget foi compilada nativamente em um único caso (texto para botão);
os demais pares de tipos, schemas futuros e combinações não exercitadas não
recebem certificação universal por consequência destes resultados.
