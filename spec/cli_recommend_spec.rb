# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'open3'
require 'rbconfig'

# rubocop:disable Metrics/BlockLength
RSpec.describe Mxrb::CLI::Recommend do
  around do |example|
    Dir.mktmpdir('mxrb-recommend-') do |directory|
      @directory = directory
      example.run
    end
  end

  def write(path, content = '')
    destination = File.join(@directory, path)
    FileUtils.mkdir_p(File.dirname(destination))
    File.write(destination, content)
    destination
  end

  def recommend(*arguments, cwd: @directory)
    described_class.new(arguments, cwd:)
  end

  def commands(report)
    report.to_h.fetch(:steps).map { Shellwords.split(_1.fetch(:command)) }
  end

  def current_command(report)
    Shellwords.split(report.to_h.fetch(:steps).find { _1[:phase] == 'current' }.fetch(:command))
  end

  it 'offers a complete creation flow when there is no project, without creating anything' do
    report = recommend('--recommend')
    expect(report.to_h[:context]).to include(project_file: false, ruby_app: false, mprs: [])
    expect(commands(report)).to eq([
                                     %w[mxrb init MyApp --mode ruby], %w[cd MyApp], %w[bundle install],
                                     %w[mxrb project inspect .], %w[npm ci --prefix frontend], %w[mxrb run .],
                                     %w[mxrb portability .], %w[mxrb generate project.rb build/App.mpr],
                                     %w[mxrb validate build/App.mpr]
                                   ])
    expect(report.render).to include('No project found', '1. [next] Create', '6. [next] Start',
                                     'no commands are executed')
    expect(Dir.children(@directory)).to be_empty
  end

  it 'inspects a Ruby DSL workspace without loading its code and validates the suggested output' do
    write('project.rb', "raise 'must not load project code'")
    report = recommend
    steps = commands(report)
    expect(steps).to include(%w[mxrb project inspect .], %w[mxrb doctor .])
    expect(steps.last(2)).to eq([
                                  %w[mxrb generate project.rb build/App.mpr], %w[mxrb validate build/App.mpr]
                                ])
    expect(report.render).to include('Editable project found')
  end

  it 'uses the Ruby app marker to suggest running an existing exported application' do
    write('.mxrb/ruby-app.json', 'invalid JSON is not evaluated')
    expect(commands(recommend)).to include(%w[mxrb run . --server-port 9292 --client-port 5173])
    expect(recommend.to_h[:context]).to include(ruby_app: true)
    expect(recommend.render).to include('Editable project found')
  end

  it 'discovers an ancestor project from a nested directory' do
    write('project.rb')
    nested = File.join(@directory, 'app', 'models')
    FileUtils.mkdir_p(nested)
    report = recommend(cwd: nested)
    expect(report.to_h[:context][:root]).to eq(@directory)
    expect(commands(report)).to include(%w[mxrb project inspect ../..])
    expect(commands(report).last).to eq(%w[mxrb validate ../../build/App.mpr])
  end

  it 'discovers an ancestor Ruby app even without a project.rb file' do
    write('.mxrb/ruby-app.json')
    nested = File.join(@directory, 'app')
    FileUtils.mkdir_p(nested)
    expect(recommend(cwd: nested).to_h[:context][:root]).to eq(@directory)
  end

  it 'offers native inspection and export for a lone MPR without opening it' do
    write('Sample App.mpr', 'not a database')
    report = recommend
    expect(commands(report)).to eq([
                                     ['mxrb', 'validate', 'Sample App.mpr'], ['mxrb', 'tree', 'Sample App.mpr'],
                                     ['mxrb', 'export', 'Sample App.mpr', 'shop-ruby']
                                   ])
    expect(report.render).to include('Mendix project found')
    expect(File.read(File.join(@directory, 'Sample App.mpr'))).to eq('not a database')
  end

  it 'finds built MPRs and does not silently choose between multiple projects' do
    write('build/One.mpr')
    expect(commands(recommend).first).to eq(%w[mxrb validate build/One.mpr])
    write('Two.mpr')
    expect(recommend.render).to include('Multiple MPRs found')
    expect(commands(recommend).first).to eq(%w[mxrb validate App.mpr])
    report = recommend('validate', 'Two.mpr')
    expect(report.render).not_to include('Multiple MPRs found', 'Source not found')
    expect(commands(report)[1]).to eq(%w[mxrb lint Two.mpr])
  end

  it 'does not mistake a directory ending in .mpr for a model' do
    FileUtils.mkdir_p(File.join(@directory, 'folder.mpr'))
    expect(recommend.to_h[:context][:scenario]).to eq('empty')
  end

  it 'reports a missing explicit source and keeps that path throughout the database flow' do
    report = recommend('db', 'up', 'Missing.mpr', '--port', '55433', '--recommend')
    expect(report.to_h[:selected]).to eq('db up')
    expect(report.render).to include('Source not found: Missing.mpr')
    expect(commands(report)).to include(
      %w[mxrb db up Missing.mpr --port 55433], %w[mxrb db status Missing.mpr],
      ['mxrb', 'db', 'sql', 'Missing.mpr', 'SELECT 1'], %w[mxrb db down Missing.mpr],
      %w[mxrb db up --help]
    )
  end

  it 'respects explicit directories, target options and paths outside the current directory' do
    root = File.dirname(write('another app/project.rb'))
    report = recommend('project', 'inspect', root)
    expect(report.to_h[:context][:root]).to eq(root)
    expect(commands(report)[1]).to eq(['mxrb', 'doctor', 'another app'])
    expect(recommend('entity', 'new', 'Sales.Order', '--target', root).to_h[:context][:root]).to eq(root)
    expect(recommend('upgrade', '--target=another app').to_h[:context][:root]).to eq(root)
    expect(recommend('doctor', 'missing-dir').to_h[:context]).to include(project_file: false)
  end

  it 'resolves an explicit input MPR back to its owning workspace' do
    write('workspace/project.rb')
    path = write('workspace/build/Source.mpr')
    report = recommend('validate', path)
    expect(report.to_h[:context][:root]).to eq(File.join(@directory, 'workspace'))
    expect(commands(report)[1]).to eq(['mxrb', 'lint', path])
  end

  it 'uses marketplace and query source options, including attached values' do
    path = write('app/Source.mpr')
    report = recommend('marketplace', 'pull', 'charts', '--mpr', path)
    expect(report.to_h[:context][:root]).to eq(File.dirname(path))
    expect(commands(report)).to include(['mxrb', 'marketplace', 'verify', '--mpr', path])
    expect(recommend('marketplace', 'list', "--mpr=#{path}").render).not_to include('Source not found')
    query = recommend('query', 'SELECT 1', '--from', 'sql', '--project', path)
    expect(commands(query)[1][2]).to eq(path)
    component = recommend('marketplace', 'pull', '170', '--mpr', path)
    expect(commands(component)).to include(%w[mxrb marketplace versions 170])
  end

  it 'keeps supplied names, modes and destinations while completing partially specified examples' do
    report = recommend('init', 'Orders', '--mode=mendix')
    expect(commands(report)).to include(%w[cd Orders], %w[mxrb generate project.rb build/App.mpr])
    expect(commands(report)).not_to include(%w[mxrb run .])
    ruby_report = recommend('init', 'Orders', '--mode=ruby')
    expect(commands(ruby_report)).to include(%w[mxrb run .])
    default_mode = recommend('init', 'ruby')
    expect(commands(default_mode)).not_to include(%w[mxrb run .])

    export = recommend('export', 'Input.mpr', 'output dir', '--mode', 'ruby')
    expect(current_command(export)).to eq(['mxrb', 'export', 'Input.mpr', 'output dir', '--mode', 'ruby'])
    expect(commands(export)).to include(['cd', 'output dir'], %w[mxrb run .])
    expect(current_command(recommend('export', 'Input.mpr'))).to eq(%w[mxrb export Input.mpr shop-ruby])
  end

  it 'includes the required Studio version when omitted and preserves either supplied version spelling' do
    expect(current_command(recommend('convert', 'Input.mpr', 'app'))).to eq(
      %w[mxrb convert Input.mpr app --studio 11.12.1]
    )
    %w[--studio --mendix].each do |flag|
      report = recommend('convert', 'Input.mpr', 'app', flag, '10.24.0')
      expect(current_command(report)).to eq(['mxrb', 'convert', 'Input.mpr', 'app', flag, '10.24.0'])
      expect(commands(report)).to include(%w[cd app], %w[mxrb run .])
    end
  end

  it 'uses the selected generation destination consistently without executing the definition' do
    path = write('nested/custom.rb', "raise 'must not run'")
    report = recommend('generate', path, 'output file.mpr')
    expect(report.to_h[:context][:root]).to eq(File.dirname(path))
    expect(commands(report)[1]).to eq(['mxrb', 'validate', 'output file.mpr'])
    expect(commands(report)[2]).to eq(['mxrb', 'lint', 'output file.mpr'])
    expect(report.to_h).to eq(report.to_h)
    expect(commands(recommend('generate', path)).first.last).to eq('nested/build/App.mpr')
  end

  it 'supports scaffold commands, page alternatives and the query-new overlap' do
    %w[entity page query].each do |name|
      arguments = name == 'query' ? %w[query new Sales.Find] : [name]
      report = recommend(*arguments)
      expect(commands(report).first.take(3)).to eq(['mxrb', name, 'new'])
      expect(commands(report)[1].take(2)).to eq(%w[mxrb generate])
      expect(commands(report).last.last).to eq('--help')
    end
  end

  it 'normalizes the diagram alias and accepts both its direct and managed forms' do
    expect(recommend('domain-model', 'App.mpr').to_h[:selected]).to eq('diagram-er')
    expect(recommend('diagram-er', 'up', 'App.mpr').to_h[:selected]).to eq('diagram-er up')
    expect(commands(recommend('diagram-er', '--module', 'Sales')).first).to include('--module', 'Sales')
  end

  it 'keeps the selected artifact, comparison inputs and archive output in subsequent steps' do
    report = recommend('describe', 'App.mpr', 'Billing.Invoice')
    expect(commands(report)[1]).to eq(%w[mxrb refs App.mpr Billing.Invoice])
    expect(commands(report)[2]).to eq(%w[mxrb impact App.mpr Billing.Invoice])
    comparison = recommend('compare', 'old.mpr', 'new.mpr')
    expect(commands(comparison)[1]).to eq(%w[mxrb diff old.mpr new.mpr])
    archive = recommend('pack', 'App.mpr', '--output', 'deploy/Release.mda')
    expect(commands(archive)).to include(%w[mxrb mda inspect deploy/Release.mda])
  end

  it 'lists page templates without adding creation arguments' do
    expect(commands(recommend('page', 'templates')).first).to eq(%w[mxrb page templates])
  end

  it 'distinguishes all six manual scenarios and offers both project creation paths' do
    expect(recommend.to_h[:context][:scenario]).to eq('empty')
    alternatives = recommend.to_h[:alternatives].map { Shellwords.split(_1[:command]) }
    expect(alternatives).to include(%w[mxrb init MyApp --mode mendix --recommend],
                                    %w[mxrb init MyApp --mode ruby --recommend])
    write('App.mpr')
    expect(recommend.to_h[:context][:scenario]).to eq('native')
    expect(recommend.render).to include('Other paths:', 'mxrb convert App.mpr', 'mxrb export App.mpr')
    write('project.rb')
    expect(recommend.to_h[:context][:scenario]).to eq('dsl_ready')
    expect(commands(recommend)).to include(%w[mxrb migrate plan .], %w[mxrb migrate check .])
    File.delete(File.join(@directory, 'App.mpr'))
    expect(recommend.to_h[:context][:scenario]).to eq('dsl_unbuilt')
    write('.mxrb/ruby-app.json')
    expect(recommend.to_h[:context][:scenario]).to eq('ruby_unbuilt')
    expect(commands(recommend)).to include(%w[bundle install --gemfile Gemfile], %w[npm ci --prefix frontend])
    write('build/App.mpr')
    expect(recommend.to_h[:context][:scenario]).to eq('ruby_ready')
    expect(commands(recommend)).not_to include(%w[bundle install --gemfile Gemfile])
    expect(recommend.render).to include('integrity, toolchain availability and drift have not been tested')
  end

  it 'does not recommend migrate when the current CLI cannot find an MPR in the root' do
    write('project.rb')
    write('build/App.mpr')
    expect(commands(recommend)).not_to include(%w[mxrb migrate check .])
    expect(commands(recommend)).to include(%w[mxrb generate project.rb build/App.mpr])
  end

  it 'shows impact, preview, application and verification as separate refactoring stages' do
    write('project.rb')
    write('App.mpr')
    %w[rename move remove].each do |name|
      args = [name, 'App.mpr', 'Billing.Order']
      args << 'Billing.NewOrder' unless name == 'remove'
      report = recommend(*args)
      stages = report.to_h[:steps]
      expect(Shellwords.split(stages.first[:command])).to eq(%w[mxrb impact App.mpr Billing.Order])
      expect(stages.first[:phase]).to eq('before')
      expect(current_command(report)).not_to include('--apply')
      expect(commands(report)).to include(['mxrb'] + args + ['--apply'])
      expect(commands(report)).to include(%w[mxrb validate App.mpr], %w[mxrb lint App.mpr], %w[mxrb migrate check .])
      expect(commands(report)).to include(%w[mxrb diff before.mpr App.mpr])
      expect(report.render).to include('working copy', '[before]', '[current]', '[after]')

      applied = recommend(*args, '--apply')
      expect(current_command(applied)).to include('--apply')
      preview = applied.to_h[:steps].find { _1[:description] == 'Review the preview before applying' }
      expect(Shellwords.split(preview[:command])).to eq(['mxrb'] + args)
      expect(preview[:phase]).to eq('before')
    end
  end

  it 'does not silently apply the mutating examples from help' do
    ['rename', 'upgrade', 'frontend migrate', 'design migrate', 'marketplace update',
     'marketplace remove'].each do |path|
      report = recommend(*path.split)
      expect(current_command(report)).not_to include('--apply')
      expect(report.to_h[:steps].map { _1[:description] }).to include('Apply only after reviewing the preview')
    end
  end

  it 'keeps native exports on a preserving working copy, including v2 contents when present' do
    source = write('source/App.mpr', 'unchanged')
    write('source/mprcontents/unit.mxunit', 'unchanged')
    report = recommend('export', source, 'editable', '--mode', 'mendix')
    expect(commands(report)).to include(['cp', source, 'work/App.mpr'],
                                        ['cp', '-R', File.join(@directory, 'source/mprcontents'), 'work/mprcontents'],
                                        %w[mxrb generate project.rb work/App.mpr],
                                        ['mxrb', 'diff', source, 'work/App.mpr'])
    expect(report.to_h[:steps].first[:phase]).to eq('before')
    expect(File.read(source)).to eq('unchanged')
    expect(File.directory?(File.join(@directory, 'editable'))).to be(false)
  end

  it 'recommends checking and reading release notes before installing an update' do
    expect(commands(recommend('update'))).to eq([
                                                  %w[mxrb update --check], %w[mxrb changelog], %w[mxrb update]
                                                ])
  end

  it 'rejects unknown commands, unknown actions and missing context option values' do
    expect { recommend('missing') }.to raise_error(ArgumentError, /No help is registered/)
    expect { recommend('db', 'missing') }.to raise_error(ArgumentError, /Unknown db action/)
    expect { recommend('doctor', '--target') }.to raise_error(ArgumentError, /requires a value/)
    expect { recommend('doctor', '--target', '--json') }.to raise_error(ArgumentError, /requires a value/)
    expect { recommend('convert', '--studio', '--mode').to_h }.to raise_error(ArgumentError, /requires a value/)
  end

  it 'builds recommendations from every registered command and subcommand in the manual' do
    paths = Mxrb::CLI::Help::COMMANDS.keys + Mxrb::CLI::Help::SUBCOMMAND_HELP.keys
    paths += Mxrb::CLI::Help.scaffold_commands.map(&:name)
    paths.each do |path|
      report = recommend(*path.split)
      expect(report.to_h[:steps].size).to be >= 2
      expect(report.to_h[:steps]).to all(include(:command, :description))
    end
  end

  it 'keeps shell metacharacters inside arguments when rendering commands' do
    name = 'A $(touch injected); project.mpr'
    report = recommend('validate', name)
    expect(commands(report).first).to eq(['mxrb', 'validate', name])
    expect(commands(report)[1]).to eq(['mxrb', 'lint', name])
    expect(File.exist?(File.join(@directory, 'injected'))).to be(false)
  end

  it 'intercepts recommendation mode before normal dispatch, even for modifying commands' do
    executable = File.expand_path('../bin/mxrb', __dir__)
    [%w[--recommend init Demo --json], %w[db destroy Missing.mpr --yes --recommend --json],
     %w[update --recommend --no-progress --json]].each do |arguments|
      stdout, stderr, status = Open3.capture3(RbConfig.ruby, executable, *arguments, chdir: @directory)
      expect(status).to be_success
      expect(stderr).to be_empty
      expect(JSON.parse(stdout).fetch('steps')).not_to be_empty
      expect(Dir.children(@directory)).to be_empty
    end
  end

  it 'renders CLI text, reports CLI errors without backtraces, and advertises discovery in help' do
    executable = File.expand_path('../bin/mxrb', __dir__)
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, executable, '--recommend', chdir: @directory)
    expect(status).to be_success
    expect(stderr).to be_empty
    expect(stdout).to include('Recommended MXRB workflow', 'mxrb init')
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, executable, 'missing', '--recommend', chdir: @directory)
    expect(status).not_to be_success
    expect(stdout).to be_empty
    expect(stderr).to start_with('[mxrb] No help is registered')
    expect(stderr).not_to include('.rb:')
    expect(Mxrb::CLI::Help.overview).to include('mxrb --recommend', 'mxrb COMMAND --recommend')
    expect(Mxrb::CLI::Help.command('entity')).to include('--recommend')
  end
end
# rubocop:enable Metrics/BlockLength
