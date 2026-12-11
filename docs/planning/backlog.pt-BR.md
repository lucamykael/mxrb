# Backlog do MXRB

Atualizado em 11 de dezembro de 2026. Lote iniciado após `1151aec` (PR #258)
e entregue no [PR #259](https://github.com/lucamykael/mxrb/pull/259).

A continuação de editabilidade foi integrada no
[PR #268](https://github.com/lucamykael/mxrb/pull/268) e publicada na versão
0.1.7 em 29 de novembro de 2026. O [backlog de
editabilidade](ruby-editability.pt-BR.md) registra os contratos EDIT-001 a EDIT-009,
as correções e as provas de negócio, Marketplace e recursos compartilhados.
A [evidência local](../evidence/ruby-editability-local-2026-11-28.json) complementa
o lote anterior. As demandas dos dois lotes estão concluídas. As recomendações contextuais da CLI (`--recommend`,
[PR #272](https://github.com/lucamykael/mxrb/pull/272)) entraram na `main`
depois da 0.1.7.

## Continuação após a 0.1.7

Entregue na `main` em 11 de dezembro de 2026, ainda sem versão publicada:

| Entrega | PR | Resultado verificado |
|---|---|---|
| Formato de entidade preservado em projeto com formatos mistos | [#278](https://github.com/lucamykael/mxrb/pull/278) | Round trip sem diferenças nos modos Mendix e Ruby. |
| Conector AMQP no registro de protocolos | [#279](https://github.com/lucamykael/mxrb/pull/279) | Módulo RabbitMQ oficial registrado e instalado em projeto descartável. |
| Consistência de `max_length` e rótulos em inputs editados | [#281](https://github.com/lucamykael/mxrb/pull/281) | Edição inválida recusada antes de gravar a página. |
| Regra de camadas em `mxrb lint` | [#282](https://github.com/lucamykael/mxrb/pull/282) | Aviso `forbidden_layer_dependency`; zero ocorrências nas fixtures públicas. |
| Troca de tipo de widget em página exportada | [#283](https://github.com/lucamykael/mxrb/pull/283) | MxBuild 11.12.1 e `mx check` sem erros no projeto editado. |
| Doze cops fora do `.rubocop_todo.yml` | [#284](https://github.com/lucamykael/mxrb/pull/284) | RuboCop 1.93.0 fixado e sem ofensas. |
| Recusa explícita do Mendix 5 na compilação nativa | [#285](https://github.com/lucamykael/mxrb/pull/285) | Specs do compilador e do bootstrap. |
| Limites da reconstrução sem baseline nativo | [#280](https://github.com/lucamykael/mxrb/pull/280), [#286](https://github.com/lucamykael/mxrb/pull/286) | Sudoku 11.12.1: zero diferenças com baseline; 2.983 sem `native_units.json`, com falha no MxBuild (corrigida depois; hoje 2.903 e pacote gerado). |
| Cache das dependências do oráculo legado no CI | [#287](https://github.com/lucamykael/mxrb/pull/287) | Downloads repetidos do Maven Central evitados entre execuções. |

Limites que permanecem abertos:

- Modbus não tem componente oficial no Marketplace; o registro não o lista.
- Seeds do compilador para Mendix 5.x e 8.x dependem de um `model.mdp` gerado
  pelo MxBuild da família. Não há toolchain 8.x configurada e o 5.21.4 roda
  apenas no Windows.
- A reconstrução sem baseline nativo não é equivalente; mantenha o baseline.
- O export em modo Mendix ainda grava senhas de usuários demo e de banco no
  Ruby exportado.
- Cops de métricas, `Style/Documentation` e os que alteram a DSL pública
  continuam no `.rubocop_todo.yml`.
- O catálogo de budget do CI não cobre todos os modelos de CPU dos runners;
  um runner fora do catálogo falha o gate e exige nova execução.

## Demandas

| Demanda | Prioridade | Status | Resultado verificado |
|---|---|---|---|
| MXRB-001 Preservar o destino do chamador na falha de compilação | P0 | Concluída | `RubyApp::Compilation` mantém `MXRB_OUTPUT_PATH`, inclusive quando o manifesto falha. |
| MXRB-002 Impedir falsos positivos no oráculo MxBuild | P0 | Concluída | Recusa timeout, pacote antigo/vazio, falha sem diagnóstico e novos erros; registra tamanho e SHA-256 dos pacotes. |
| MXRB-003 Validar entradas antes de copiar projetos | P0 | Concluída | Recusa labels/caminhos inválidos, duplicatas e arquivos ausentes antes de criar saída; preserva a origem. |
| MXRB-004 Tornar verificações locais e CI reproduzíveis | P1 | Concluída | JDK 21 explícito, instalação por lockfile, testes Studio, build reproduzível, lint, cobertura integral e Chromium. |
| MXRB-005 Versionar o budget de desempenho | P1 | Concluída | Medianas de três amostras, identidade exata de modelo/assets/ambiente e limites por etapa e total. |
| MXRB-006 Certificar edições em projetos reais | P1 | Concluída | Página, layout e snippet nas famílias 7, 9 e 11 pelo Ruby público; comparação integral e pacotes nativos positivos. |
| MXRB-007 Eliminar o alerta transitivo de picomatch | P2 | Concluída | esbuild substitui Vite/plugin no modeler; auditoria completa com zero vulnerabilidades e quatro interfaces verificadas. |
| MXRB-008 Completar a projeção pública Mendix 7 | P1 | Concluída | `Widget`/`FooterWidget` singulares, contêineres, `EntityPath` e apresentação legada preservados e editáveis. |
| MXRB-009 Certificar comportamento e persistência | P1 | Concluída | Sudoku com 43 passos; persistência com 26 passos, recarga, validação visível e nenhuma gravação inválida. |
| MXRB-010 Aplicar budget calibrado no CI | P1 | Concluída | Gate obrigatório em todo PR/push para main; cinco classes de CPU medidas, 54 amostras e falha explícita em regressão/incompatibilidade. |

## Certificação nativa

A comparação estrutural fixa três repositórios/revisões e reconstrói sem cópia
de runtime. A origem é preservada e a edição resultante deve coincidir com o
modelo esperado, sem alterações adicionais. Os três casos de apresentação
usam `--require-build`: falhas equivalentes não atendem ao aceite.

- Mendix 7.5: 20 bibliotecas Java declaradas pela fixture, fixadas por hash;
  87 fontes Java compilados e pacotes de origem/edição gerados por MxBuild.
- Mendix 9.6: Atlas Core 3.0.7, Atlas Web Content 3.0.6, AnyChart 3.0.2 e
  Data Widgets 2.0.1 restaurados de distribuições oficiais verificadas.
  A configuração `theme/web/settings.json` habilita layouts flexíveis e o
  arquivo de variáveis importa os padrões Atlas. Todos os documentos e
  pesos originais são preservados; nenhuma remoção de erro por exclusão.
- Mendix 11.12.1: `mx check` sem erros, ambos os pacotes completos gerados,
  apresentação e gameplay conferidos em Chromium.

Os [relatórios do lote](../evidence/backlog-2026-11-18.json) distinguem
comparação estrutural, build nativo, navegador e cada run remoto.
O [guia de certificação](../guides/certificacao-edicoes.pt-BR.md) documenta
os comandos, fixtures e recursos necessários. Na continuação para a versão 0.1.6, os cinco casos legados também passaram
com pacotes positivos, incluindo MxBuild 5.21.4 exato no Windows. Todos os
oito casos agora exigem `--require-build`; equivalência não atende ao gate.
Consulte as [evidências da release](../evidence/release-0.1.6.json).

## Dependências e interfaces

`picomatch` não tinha versão corrigida no registro. A solução removeu a cadeia
Vite/plugin/tinyglobby/fdir/picomatch do modeler e adotou esbuild 0.28.2.
O lockfile e os assets distribuídos na gem foram atualizados. Não há downgrade,
supressão de alertas nem exclusão das dependências de desenvolvimento da auditoria.

O build produz quatro entradas HTML, preserva os outros bundles ao recompilar
apenas Studio e gera arquivos idênticos em builds limpos. O servidor de
desenvolvimento encaminha `/api` ao Ruby e recarrega alterações. Foram verificados
os 28 testes Studio, o contrato do build, os fluxos Chromium de domínio,
catálogo, UML e Studio, e o servidor de desenvolvimento. As aplicações Ruby
exportadas mantêm seu próprio frontend Vite; a troca cobre o workspace modeler.
A auditoria completa de dependências permanece ativa.

## Desempenho

O [budget local](../benchmarks/sudoku-linux-ruby4.json) continua separado do
[catálogo de CI](../benchmarks/sudoku-ci.json). O catálogo usa Ubuntu 24.04,
Ruby 4.0.5, quatro processadores e a fixture Sudoku fixada. Cada uma das cinco
classes de CPU possui pelo menos três relatórios independentes de três amostras;
Xeon 6975P-C foi medido duas vezes. Os [54 resultados](../evidence/benchmark-ci-2026-11-18.json)
registram imagens dos runners e hashes das fontes.

A margem de 50% incide sobre a maior mediana observada de cada métrica.
`CI / performance / benchmark` seleciona exatamente uma identidade compatível,
verifica sete etapas e total e publica medições/diagnósticos mesmo na falha.
O check obrigatório `test` exige que esse job termine com sucesso.
Ambiente desconhecido, catálogo ambíguo e arquivo ausente falham; não há fallback
local nem recalibração automática. Consulte o [guia](../guides/benchmark-budget.pt-BR.md).

## Verificações

A suíte completa passou localmente com 3.249 exemplos, zero falhas e 100% de
linhas/branches. O CI passou com 3.259 exemplos, JDK 21 e as fixtures públicas
fixadas, exigindo cobertura integral.
A continuação acrescentou testes de scripts, seleção de budgets e build.
A certificação Windows geral gerou 26 casos sem falhas e executou os cenários
de Runtime/navegador. Evidências e contagens finais constam no relatório do lote.

Os gates exigem `MXRB_ACCEPTANCE_MPRS` e `MXRB_CONNECTOR_FIXTURE`, JDK 21,
Chromium e loopback. Falhas não são substituídas por skips. Na execução remota,
o prazo de inicialização do DevTools passou de cinco para trinta segundos,
sem relaxar as verificações funcionais nem os erros de console.

O gate Windows recebe o JDK 21 explicitamente e valida `java` e `javac`.
Uma sondagem expirada ou uma versão incompatível falha antes dos builds;
a seleção não recorre silenciosamente ao JDK 17 do PATH. O teste PowerShell
reproduz timeout, runtime/compilador incorretos e erro de execução.
