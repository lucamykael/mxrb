# Criação e edição de projetos

**Português** · [English](../en-US/writing.md) · [Deutsch](../de-DE/writing.md)

`mxrb generate` avalia uma definição Ruby e cria ou atualiza o MPR. Nomes
Mendix são chaves estáveis, portanto reaplicar a definição não duplica units.

Operações demoradas exibem progresso em `stderr` quando executadas em um
terminal interativo. Quando o total é conhecido, o MXRB mostra barra e
porcentagem; operações externas sem total confiável mostram spinner e tempo
decorrido. Pipes, redirecionamentos e saídas `--json` permanecem limpos. Use
`--no-progress` ou `MXRB_PROGRESS=0` para desativar explicitamente.

Para iniciar em uma pasta vazia:

```sh
mxrb init vet_clinic
cd vet_clinic
bundle install
bundle exec mxrb generate project.rb
bundle exec mxrb validate VetClinic.mpr
```

`init` aceita snake_case ou PascalCase, cria `Gemfile`, `project.rb` e o módulo
principal em `modules/VetClinic`. O scaffold inclui somente código próprio: o
módulo `System` é implícito no Runtime; Administration e Atlas são módulos de
marketplace. O comando aborta sem alterar nada quando o diretório já existe.

Para adicionar outro módulo de aplicação a partir da raiz do projeto:

```sh
mxrb module new appointments
```

O comando cria `modules/Appointments`, reutiliza o mesmo scaffold de
domain/application e conecta o `module.rb` no `project.rb`. A operação aborta
atomicamente se o módulo já existir ou se o arquivo de projeto não puder ser
atualizado. Use `--target DIR` ao executar fora da raiz do projeto.

Os scaffolds de artefatos, apresentação, infraestrutura, testes, design e CI
estão no [catálogo de scaffolds](scaffolds.md). Para entidades, consulte a
[referência completa da DSL](entity-dsl.md).

```ruby
Mxrb.define("Shop.mpr") do
  mendix_version "11.12.1"
  self.module :Sales do
    entity :Order do
      string :Number, documentation: "Número estável do pedido"
      decimal :Total, default: 0
    end
  end
end
```

```sh
bundle exec mxrb generate shop.rb
bundle exec mxrb validate Shop.mpr
bundle exec mxrb export Shop.mpr exported-shop
bundle exec mxrb compare original.mpr rebuilt.mpr
```

## Avaliações de modelo

```ruby
artifact "Sales.Order", kind: :entity
no_call_cycles
no_missing_internal_references
check("Order possui Total") do |project|
  project.find_artifact("Sales.Order.Total", kind: :attribute)
end
```

Execute com `mxrb evaluate App.mpr evaluation.rb`.

## Testes funcionais

```ruby
microflow "cria pedido",
          call: "Sales.ACT_CreateOrder",
          before: { call: "Sales.TEST_Preparar" },
          after: { call: "Sales.TEST_Limpar" },
          expect: {
            return: "true",
            count: { entity: "Sales.Order", xpath: "[Status = 'Open']", equals: 1 }
          }
```

Use `mxrb test App.mpr functional_test.rb`; acrescente `--docker` para executar
JDK, MxBuild e Runtime em containers descartáveis. Use `--native` para executar
o grafo do microflow no Runtime de modelo em Ruby, sem Java, `mx` ou `mxbuild`.
O modo nativo cobre CRUD, variáveis, decisões, chamadas, agregações e logs em
uma store transacional; Java, REST, UI e conectores ainda falham explicitamente
e fazem rollback. Não há JUnit nem MDL. O MPR original nunca é alterado.
Sem `--native`, o build usa o materializador do MXRB e o Runtime oficial. Fluxos
com o mesmo nome em módulos diferentes (inclusive o `RunAll` gerado pelo teste)
recebem IDs estáveis qualificados pelo módulo; antes, essa colisão impedia a
inicialização do Mendix com `NoSuchElementException: ModelStartEvent`.
Use `--json resultado.json` e/ou `--junit resultado.xml` para relatórios de CI.
JUnit é apenas o formato XML de intercâmbio neste caso; o MXRB o grava
diretamente em Ruby, sem instalar ou executar o framework Java JUnit.

## Cobertura

```sh
bundle exec rspec
MXRB_COVERAGE=1 bundle exec rspec
```

## Marketplace de módulos Ruby

```sh
mxrb module search
mxrb module search security
mxrb module add shared-kernel
mxrb module add ./pacote-local --target ./projeto-exportado
```

Catálogos JSON podem vir da gem, de um caminho local ou de HTTPS com
`--registry`. Pacotes possuem `mxrb-module.json` e podem ser embutidos,
diretórios locais ou repositórios Git. A instalação usa staging, rejeita
caminhos inseguros e grava `.mxrb/modules.lock.json` com versão, origem, ref e
SHA-256 dos arquivos instalados.

## Metadados do módulo

Um módulo declara o que o Studio Pro sabe sobre o próprio módulo:

```ruby
self.module :Atlas_Core do
  sort_index 38.0
  theme_module
  marketplace package_id: "117187", version: "4.1.3"
end
```

`sort_index` é a posição dele no app e a ordem em que os módulos de tema são
aplicados. `theme_module` marca um módulo cujo estilo vale para o app inteiro.
`marketplace` registra o pacote de onde o módulo foi instalado; aceita também
`guid:` e `version_guid:`. A exportação escreve essas linhas, então elas
sobrevivem a uma reconstrução sem o baseline nativo.

## Pastas de documentos

Um módulo coloca seus documentos em pastas do Studio Pro pelo caminho:

```ruby
self.module :Sales do
  folder "Orders/Approval", :Approve, :Reject
  folder "Orders/Approval", page: :Overview
  folder "Archive"
end
```

Pastas que faltam são criadas, e um documento muda de pasta quando a linha dele
muda. Uma pasta sem documentos é declarada sozinha. Quando dois documentos do
módulo têm o mesmo nome, o tipo os distingue (`page:`, `microflow:`,
`constant:`, `java_action:` e assim por diante). Um nome que o módulo não tem,
ou que corresponde a documentos de tipos diferentes, é recusado. Uma pasta cujo
próprio nome contém barra é dada como lista: `folder ["Docs", "In/Out"], :Readme`. A exportação escreve uma
linha por documento, então as pastas sobrevivem a uma reconstrução sem o
baseline nativo.

## Tipos de variável e ações de página

Uma variável criada recebe um tipo primitivo ou nomeia o que ela guarda:

```ruby
create_variable :State, type: enum_of("Sales.Status"), value: "Sales.Status.Open"
create_variable :Current, type: object_of("Sales.Order"), value: "$Order"
create_variable :Others, type: list_of("Sales.Order"), value: "empty"
create_variable :Label, type: :string, value: "''"
```

A exportação escreve as mesmas formas, então a enumeração ou a entidade
sobrevive a uma reconstrução feita só a partir do Ruby. Uma ação de página
nomeada sem o módulo, como `on_click microflow: :Save`, é um documento do
módulo da página.

## Baseline nativo e estruturas profundas

`mxrb export` grava `.mxrb/native_units.json` como baseline sem perdas e
`.mxrb/native_units.rb` com cada payload BSON expandido em Hashes Ruby
editáveis. Entradas `native_unit` expõem todos os campos de imagens, constantes,
datasets, serviços, configurações, templates e tipos futuros; valores binários
usam `bson_binary`. Alterações nesse Ruby sobrepõem o baseline antes das escritas
tipadas. Corpos de flow possuem `body_fingerprint`: o grafo nativo é reutilizado
quando o Ruby não mudou e regenerado após uma edição.

Export mappings, import mappings e JSON structures são materializados por
módulo em `infrastructure/mappings/{exports,imports,json_structures}`. Esses
arquivos mantêm `UnitID` e container/pasta originais, podem editar toda a
estrutura profunda em Ruby e têm precedência sobre o baseline durante o
`generate`.

Serviços REST, OData e web services publicados são exportados para
`infrastructure/endpoints`; recursos, operações, métodos HTTP, paths,
parâmetros e referências a microflows permanecem no mesmo arquivo Ruby.
Serviços consumidos são roteados para `infrastructure/integrations`, enquanto
message definitions e XML schemas ficam em `infrastructure/mappings`.

O Domain Model exportado separa entidades persistentes em `domain/entities`,
DTOs/non-persistent em `domain/dtos` e entidades de OQL View em
`domain/oql_views`. O arquivo da OQL View também contém seu
`DomainModels$ViewEntitySourceDocument`, portanto a consulta `Oql` pode ser
editada no mesmo Ruby sem perder a referência da entidade. Datasets OQL ficam
em `application/queries/datasets`; enumerations e constants ficam em
`domain/enumerations` e `domain/constants`. Scheduled events ficam em
`application/jobs/scheduled_events`. O `domain/model.rb` e o
`application/application.rb` carregam automaticamente todas essas categorias.

A DSL cobre criação/alteração/retrieve/commit/delete, chamadas de microflow,
Java, JavaScript, nanoflow e app service, páginas, REST, listas, decisões,
loops, eventos de erro e rescue.

## Páginas, navegação e segurança

Controles core possuem métodos concisos: `text`, `text_box`, `number_input`,
`text_area`, `check_box`, `date_picker`, `button`, `container`, `snippet` e
`tab_control` com widgets dentro de cada `tab_page`. Esses controles usam o
modelo Forms moderno do Mendix 11. `data_grid` gera Data Grid 2; `drop_down` e
`reference_selector` geram Combo Box.

Widgets pluggable precisam dos `.mpk` em `widgets/`. Depois de instalar os
pacotes, sincronize o schema específico da versão e aplique as propriedades
Ruby com:

```bash
bundle exec mxrb widgets sync project.rb MeuApp.mpr
```

Para outros MPKs existe `pluggable_widget`, com widget id e mapa de
propriedades. Widgets importados ainda desconhecidos são preservados como
`native_widget` e `deep_structure`, sem perder configuração no ciclo
export/generate. Toda página importada também expõe `deep_structure({...})`.
Menus combinam DSL curta e estrutura profunda.

Páginas importadas do Mendix 10 e 11 são exportadas em um único bloco tipado
`form`. Ele guarda todas as propriedades da página, inclusive widgets plugáveis
e suas fontes de dados, e por isso uma reconstrução feita só a partir do Ruby as
mantém:

```ruby
page :Edit_Order do
  form do
    popup_width 640
    # layout, widgets, título e as demais propriedades da página
  end
end
```

No Mendix 10, uma página que o formato tipado não consegue representar continua
com os métodos concisos. Versões anteriores do Mendix mantêm o formato acima.

Project roles, module roles e `allowed_roles` são editáveis em Ruby.

## MPR v2

O manifesto registra `format_version: v2`; a geração cria automaticamente os
arquivos `mprcontents/*.mxunit`.

## Análise semântica

```ruby
project.references_to("Sales.Order")
project.callers_of("Sales.Process")
project.impact_of("Sales.Order")
project.plan_rename("Sales.Order", to: "Invoice")
project.plan_remove("Sales.FluxoSemUso")
project.plan_move("Sales.Processar", to: "Sales.Automacao")
project.analyze
```

Na CLI, use `refs`, `callers`, `callees`, `impact`, `rename`, `remove`, `move`,
`lint`, `report`, `diff`, `find`, `describe` e `tree`. O lint nativo verifica
acesso de entidades persistentes, papéis de páginas/flows, documentação de
contratos públicos, alvos de navegação, mapeamentos duplicados de module role
e dependências proibidas entre camadas (`forbidden_layer_dependency`, aviso).
Use `mxrb cache status|warm|clear app.mpr` para métricas e manutenção do índice.
Refatorações apenas
mostram a prévia, salvo quando `--apply` é informado. A remoção é bloqueada se
houver referências recebidas ou units filhas; movimentos ficam no mesmo
módulo e rejeitam ciclos de pastas.
