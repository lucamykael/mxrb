# Navegação e design system

**Português** · [English](../en-US/design-system.md) · [Deutsch](../de-DE/design-system.md)

Perfis são dados nativos Mendix. O MXRB lê e escreve home por página ou
microflow, login, título traduzido, ícone, home por papel e menus recursivos.

```ruby
navigation do
  profile :Responsive, home_page: "Sales.Home", app_title: "Loja",
                       sign_in_page: "Sales.Login",
                       sign_in_title: { pt_BR: "Entrar" },
                       not_found_page: "Sales.NotFound",
                       throw_partial_sync_error: false do
    title :en_US, "Shop"
    home_for :Administrator, microflow: "Sales.OpenDashboard"
    item "Pedidos", page: "Sales.Order_Overview", icon: "shopping_cart"
  end
end
```

Perfis legados também expõem `enabled` e `offline_enabled`. Ao alterar campos
suportados, o writer mantém os IDs nativos do perfil e das estruturas internas;
configurações PWA e offline ainda não representadas permanecem opacas e
inalteradas.

Ícones de navegação aceitos: `home`, `pets`/`heart`, `calendar`/
`calendar_today`, `user`, `search`, `settings`, `trash`, `file`, `time` e
`shopping_cart`. Também é possível informar diretamente um código Glyphicons
inteiro válido do Mendix; nomes desconhecidos falham durante a geração.

A exportação DSL sempre gera `app/navigation/navigation.rb` quando o projeto
tem documento de navegação, inclusive projetos criados no Studio Pro sem
metadados de arquitetura do MXRB. Editar esse arquivo e carregar `project.rb`
reconstrói o documento nativo de navegação; perfis não alterados são
reconstruídos de forma idêntica.

### Ações dos itens de menu

Itens de um perfil e de um documento `menu` abrem uma página (`page:`) ou chamam
um `microflow:` ou `nanoflow:`, com as mesmas opções:

```ruby
item "Pedidos", page: "Sales.Order_Overview", close_pages: 1, title: { en_US: "Orders" }
item "Atualizar", nanoflow: "Sales.Refresh", progress_bar: "Blocking",
                progress_message: { en_US: "Please wait" }
item({ "pt_BR" => "Sair" }, microflow: "Sales.SignOut", disabled_during_execution: true)
```

- página: `title`, `location` (Mendix 7 e anteriores) e `close_pages`, o número de
  páginas a fechar antes de abrir;
- microflow e nanoflow: `progress_bar`, `progress_message` e `confirmation`;
- só microflow: `form_validations`, `asynchronous` e `use_all_pages`;
- todos: `disabled_during_execution`.

O que o Ruby não declara mantém o valor do item com a mesma legenda. Uma ação
que o Ruby não descreve, como a de sair, também é mantida. Uma legenda sem texto
em inglês informa os idiomas em um hash.

A exportação usa a navegação que está no modelo, então uma alteração feita no
Studio Pro depois de um `generate` aparece no Ruby.

## Perfis nativos (mobile)

Um perfil `Navigation$NativeNavigationProfile` é lido como `kind: "Native"`.
Ele tem home page ou nanoflow nativos, home pages por papel, itens da bottom
bar e as opções de OTA, logs, criptografia, transições, timeout de rede e
navegação nativa. Ele não tem menu web, título nem página de login. O writer
gera e mescla o documento nativo, nunca campos de perfil web.

```ruby
navigation do
  profile :NativePhone, kind: "Native", home_page: "Field.Home",
                        settings: { ota_enabled: true, network_timeout_ms: 30_000 } do
    home_for :Inspector, page: "Field.Inspections", nanoflow: nil
    bottom_bar_item "Home", page: "Field.Home", icon: { collection: "Atlas_Core.Atlas_Filled.home" }
    bottom_bar_item "Inspections", page: "Field.Inspections", translations: { pt_BR: "Inspeções" }
  end
end
```

```ruby
module Field
  class TasksPage < Mxrb::RubyApp::Page
    mendix_name "Field.Tasks"
    native do
      layout "Atlas_Core.NativePhone_Default"
      title "Tasks"
      text :Heading, caption: "Tasks"
    end
    navigation caption: "Tasks", profile: "NativePhone"
  end
end
```

No modo Ruby, `navigation profile: "NativePhone"` em uma página `native`
acrescenta ou atualiza o item da bottom bar daquela página. Com `home: true`,
ele também passa a ser a home nativa. Configurações desconhecidas falham na
avaliação da DSL. A certificação usou uma cópia do Sudoku salva pelo Studio
Pro 11.12.1 com perfil nativo: a página nativa e o item da bottom bar
declarados em Ruby passaram em `mx check` e no Studio Pro com 0 erros.

`project.design_system` inventaria propriedades CSS, variáveis Sass, temas e
catálogos `design-properties.json`. O lint encontra tokens ausentes, cores
literais e contratos de contraste abaixo do nível WCAG declarado.

Tokens declarados na DSL Ruby são materializados em
`theme/web/_mxrb-design-system.scss`, importado uma única vez por
`theme/web/main.scss`. Tokens de cor também viram propriedades `ColorPicker`
do Studio em `themesource/mxrb/web/design-properties.json`. Temas resolvem
herança e override antes da escrita; conteúdo existente do `main.scss` é
preservado. Ciclos, nomes inválidos e valores CSS estruturalmente inseguros são
rejeitados.

Themes, widgets, resources, fontes Java, assets do app nativo (`nativemobile/`)
e o snapshot de dados (`data-snapshot.zip`) fazem round-trip por
`.mxrb/assets.json`, com SHA-256 e validação contra traversal.

Migrações de literais são preview-first:

```ruby
plan = project.plan_design_token_migration(
  "#3366ff" => "var(--brand-primary)"
)
plan.changes.each { puts "#{_1.path}: #{_1.occurrences}" }
plan.apply!
```

O apply rejeita arquivos alterados desde o preview e substitui cada arquivo
atomicamente.

Os mesmos fluxos estão disponíveis no CLI:

```sh
bundle exec mxrb design scan App.mpr
bundle exec mxrb design scan App.mpr --json
bundle exec mxrb design migrate App.mpr '#3366ff' 'var(--brand-primary)'
bundle exec mxrb design migrate App.mpr '#3366ff' 'var(--brand-primary)' --apply
```

`scan` mostra nome, valor, tipo, tema e localização de cada token, além dos
totais de cores literais e referências não resolvidas. `migrate` apenas mostra
o plano até receber `--apply`. Pares de contraste declarados na DSL continuam
sendo verificados por `mxrb lint` contra o nível WCAG configurado.

[Voltar ao índice](README.md)
