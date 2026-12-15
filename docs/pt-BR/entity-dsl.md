# DSL de entidades

**Português** · [English](../en-US/entity-dsl.md) · [Deutsch](../de-DE/entity-dsl.md)

Arquivos criados por `mxrb entity new Modulo.Entidade` são avaliados dentro do
bloco do módulo. Por isso, a declaração usa somente o nome local:

```ruby
entity :Animal do
  documentation "Animal atendido pela clínica"
  string :Name, required: true, unique: true, length: 120,
                default: "", documentation: "Nome de exibição"
  integer :Age, default: 0
  long :ExternalId
  float :Weight
  decimal :Balance
  boolean :Active, default: true
  datetime :BirthDate
  autonumber :Sequence
  hashstring :PasswordHash
  binary :Document
  enum :Species, enumeration: "VetClinic.AnimalSpecies"
end
```

Os tipos disponíveis são `string`, `integer`, `long`, `float`, `decimal`,
`boolean`, `datetime`, `autonumber`, `hashstring`, `binary` e `enum`. As opções
comuns são `default:`, `documentation:`, `required:` e `unique:`. Strings
também aceitam `length:`; `enum` exige `enumeration:`. A enumeração é declarada
separadamente com `enumeration`; um atributo de enum usa `enum`, não
`enumeration`.

Um atributo calculado declara o microflow que o calcula:

```ruby
string :FullName, calculated: "VetClinic.CalcFullName"
string :Today, calculated: "VetClinic.CalcToday", pass_entity: false
```

Como no Runtime Mendix 11.12.1, o valor não é guardado: o microflow roda a cada
leitura do atributo numa expressão e quando o objeto é enviado ao cliente, e
não ao criar, alterar, commitar ou recuperar o objeto. Ele recebe o objeto no
seu parâmetro, a menos que `pass_entity: false`.

```ruby
enumeration :AnimalSpecies do
  value :Dog, caption: "Dog"
  value :Cat, caption: "Cat"
end
```

## Associações

O primeiro argumento é a entidade de destino qualificada. `name:` define o
nome estável da associação.

```ruby
entity :Animal do
  # Reference padrão: vários Animal podem apontar para um Owner (N:1).
  association "VetClinic.Owner", name: "Animal_Owner"

  # Reference 1:1: ambos os lados são proprietários da associação.
  association "VetClinic.Passport", name: "Animal_Passport", owner: :Both

  # ReferenceSet: muitos para muitos (N:N).
  association "VetClinic.Tag", name: "Animal_Tags", type: :ReferenceSet

  # ReferenceSet com propriedade em ambos os lados.
  association "VetClinic.Group", name: "Animal_Groups",
              type: :ReferenceSet, owner: :Both
end
```

`type:` aceita `:Reference` (padrão) ou `:ReferenceSet`; `owner:` aceita
`:Default` (padrão) ou `:Both`.

## Índices, membros do sistema e generalização

```ruby
entity :Animal do
  string :Name, required: true
  datetime :BirthDate

  index :Name
  index :BirthDate, :Name

  system_members owner: true, created_date: true,
                 changed_date: true, changed_by: true
end

entity :VetUser do
  generalizes "System.User"
  string :Registration
end
```

Índices são declarados dentro da entidade passando os atributos na ordem
desejada. `system_members` habilita os membros de sistema Mendix.
`generalizes` recebe a entidade base qualificada.

## Persistência, eventos e acesso

```ruby
entity :AnimalSearchResult do
  non_persistent!
  string :Name
end

entity :AnimalSummaryView do
  oql_view source: "VetClinic.AnimalSummarySource"
  string :Name
  integer :Total
end

entity :Animal do
  before_commit microflow: "VetClinic.VAL_Animal"
  after_commit microflow: "VetClinic.ACT_AfterAnimalCommit"
  before_delete microflow: "VetClinic.VAL_DeleteAnimal"
  after_delete microflow: "VetClinic.ACT_AfterAnimalDelete"

  access_rule "VetClinic.User",
              create: true,
              delete: false,
              read: :all,
              write: %i[Name BirthDate],
              xpath: "[Active = true()]"
end
```

Em `access_rule`, `read:` e `write:` aceitam `:all`, `:none` ou uma lista de
atributos. Declare um ou mais papéis qualificados como primeiros argumentos.

Uma regra exportada também lista os direitos exatos em `default_rights:` e
`members:`. Edite qualquer uma das formas: um `read:` ou `write:` alterado é
aplicado aos membros e mantém a identidade deles, e um `members:` alterado vale
como está. Alterar os dois de modo que discordem interrompe a geração com uma
mensagem. Um atributo ou associação que você acrescenta entra em todas as regras
com o direito padrão de cada uma, e o que você remove sai delas; ninguém recebe
direito de escrita em atributo calculado ou `autonumber`.

`oql_view` liga a entidade ao `ViewEntitySourceDocument`; ao exportar um projeto
existente, a consulta OQL aparece junto da entidade em `domain/oql_views`.

Use `mxrb entity --help` para o comando e `mxrb generate project.rb` seguido de
`mxrb validate App.mpr` para validar o resultado.
