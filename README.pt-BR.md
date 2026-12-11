# MXRB

[English](README.md) · **Português** · [Deutsch](README.de-DE.md)

MXRB é uma ferramenta Ruby-first para ler, escrever, exportar, validar e testar
projetos Mendix (`.mpr`) sem MDL ou `mxcli`.

## Capacidades

- leitura e escrita profunda de MPR v1/v2;
- exportação de projetos para Ruby editável;
- geração idempotente por DSL Ruby;
- scaffold de projeto novo com módulo principal em PascalCase;
- edição profunda em Ruby de toda unit nativa, com baseline sem perdas;
- comparação, diff semântico, referências e análise de impacto;
- renomeação segura com prévia;
- movimentação de units entre pastas do mesmo módulo com prévia;
- remoção de units independentes com verificação de referências e filhos;
- lint e avaliações executáveis de modelo;
- descoberta de OQL nativo e visão SQL lógica somente quando o projeto contém OQL;
- PostgreSQL isolado e sincronizado pelo Runtime para consultas SQL diretas;
- scaffold de demo users com segredos locais no `.env` e consulta segura de credenciais;
- análise de planos PostgreSQL/SQL Server e workload cumulativo PostgreSQL;
- testes funcionais de microflows localmente ou em Docker.
- busca e instalação de módulos Ruby reutilizáveis com SHA-256 travado.
- backend de IDE por JSON-RPC (`mxrb studio serve`): tarefas, arquivos do projeto
  Ruby, edição tipada com desfazer, sincronização Ruby/Mendix com resolução de
  conflitos e escritas coordenadas no MPR ([protocolo](docs/pt-BR/studio-backend.md)).

A matriz preserva estruturalmente projetos Mendix 5.21–11.12. A validação
nativa exata do Mendix 5 roda no CI com o MxBuild 5.21.4 oficial em um runner
Windows; ela cobre compilação e empacotamento, não é um check obrigatório para
merge e não inclui aceitação de Runtime.

## Requisitos

Ruby 4.0+, SQLite3 e, para gates oficiais, o toolchain Mendix exato. O modo
local precisa do Java compatível; o modo Docker fornece JDK e Runtime.

```sh
bundle install
bundle exec mxrb --version
bundle exec mxrb init vet_clinic
bundle exec mxrb validate App.mpr
bundle exec mxrb export App.mpr app-ruby
bundle exec mxrb compare original.mpr reconstruido.mpr
bundle exec mxrb module search
bundle exec mxrb module add shared-kernel
bundle exec mxrb cache status App.mpr
bundle exec mxrb cache warm App.mpr
bundle exec mxrb cache clear App.mpr
bundle exec mxrb oql App.mpr --dialect postgresql
bundle exec mxrb db up App.mpr
bundle exec mxrb db credentials App.mpr --copy
bundle exec mxrb db sql App.mpr 'SELECT * FROM "sales$order" LIMIT 20'
bundle exec mxrb demo-user new manager --entity System.User --role User
```

O MPR armazena o modelo, não os dados da aplicação. `db up` compila o Runtime
portátil exato e permite que ele sincronize um volume PostgreSQL isolado. O
acesso é restrito a loopback e usa um papel somente leitura, salvo quando
`--write` é solicitado explicitamente. Consulte
[OQL e acesso SQL local](docs/pt-BR/oql-sql.md).

## Sugestões de próximos passos

`--recommend` mostra um fluxo numerado usando os exemplos do manual da CLI,
sem executar comandos, carregar `project.rb` ou acessar serviços externos.

```sh
mxrb --recommend
mxrb project inspect ./minha-app --recommend
mxrb export App.mpr minha-app --mode ruby --recommend
mxrb db up App.mpr --recommend
mxrb generate project.rb build/App.mpr --recommend --json
```

Sem projeto, sugere criação, instalação de dependências e execução. Com um MPR,
sugere validação, exploração e exportação. Projetos DSL e aplicações Ruby têm
fluxos distintos com e sem MPR gerado. Na DSL, há checagem de drift quando existe
MPR na raiz; no Ruby, instalação de dependências quando ainda não há MPR,
execução, portabilidade, geração e validação.
A busca considera o diretório atual, seus ancestrais com um projeto
editável e os caminhos informados no comando; MPRs são procurados na raiz e em `build/`.
Se houver vários MPRs, pede que você escolha um, sem selecionar silenciosamente.

Acrescente `--recommend` ao comando ou subcomando do caminho que deseja explorar.
Os passos preservam caminhos informados e completam argumentos ausentes com
exemplos do manual; ajuste nomes e versões ao seu projeto. `--json` apresenta
o contexto, as observações, os passos e os caminhos alternativos em formato estruturado.
Os fluxos por comando distinguem as etapas `before`, `current` e `after`.
Refatorações separam impacto, prévia, aplicação e conferência; exportações nativas
geram sobre uma cópia de trabalho, incluindo `mprcontents/` quando presente.
Pastas vazias oferecem os caminhos DSL e Ruby. A detecção apenas observa arquivos:
não executa checagens de integridade, toolchain ou drift. `--help` continua mostrando
todas as opções de cada comando.

## Ruby DSL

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

## Avaliações e testes funcionais

```ruby
artifact "Sales.Order", kind: :entity
no_call_cycles
no_missing_internal_references
```

```ruby
microflow "cria pedido", call: "Sales.ACT_CreateOrder"
```

```sh
bundle exec mxrb evaluate Shop.mpr evaluation.rb
bundle exec mxrb test Shop.mpr functional_test.rb --docker
```

Não há JUnit ou MDL. A instrumentação, o pacote, o banco e os uploads existem
somente na cópia descartável; o projeto original não é alterado.
As asserções cobrem retorno do microflow e estado persistido por contagens
de entidade/XPath.

## Desenvolvimento

```sh
bundle exec rspec
MXRB_COVERAGE=1 bundle exec rspec
bundle exec ruby script/branch_report.rb
bundle exec rubocop
```

O CI e o helper local exigem 100% de cobertura de linhas e de branches.
O relatório de branches lista cada branch não coberto por arquivo e linha.

Consulte a [documentação completa em português](docs/pt-BR/README.md).

## Licença

MIT.
