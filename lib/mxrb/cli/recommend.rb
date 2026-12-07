# frozen_string_literal: true

require 'shellwords'

module Mxrb
  module CLI
    # Builds read-only, contextual walkthroughs from the CLI's manual catalog.
    # rubocop:disable Metrics
    class Recommend
      DIRECTORY_COMMANDS = %w[doctor env migrate portability project run].freeze
      ARTIFACT_COMMANDS = %w[describe refs impact callers callees].freeze
      REFACTOR_COMMANDS = %w[rename move remove].freeze
      PREVIEW_COMMANDS = ['rename', 'move', 'remove', 'upgrade', 'frontend migrate',
                          'design migrate', 'marketplace update', 'marketplace remove'].freeze
      BEFORE = {
        'export' => %w[validate], 'convert' => %w[validate], 'lint' => %w[validate],
        'run' => %w[env], 'preflight' => %w[validate], 'pack' => %w[validate preflight],
        'portable' => %w[preflight], 'test' => %w[validate], 'oql' => %w[validate],
        'upgrade' => %w[doctor], 'marketplace pull' => ['marketplace versions', 'marketplace dependencies']
      }.freeze
      FLOWS = {
        'validate' => %w[lint tree], 'lint' => %w[evaluation evaluate functional-test test],
        'tree' => %w[modules report], 'modules' => %w[tree report],
        'inspect' => %w[tree validate], 'doctor' => ['project inspect', 'env'],
        'project' => %w[doctor], 'generate' => %w[validate lint preflight],
        'run' => %w[portability generate validate], 'portability' => %w[generate validate],
        'find' => %w[describe impact], 'search' => %w[describe impact],
        'describe' => %w[refs impact], 'refs' => %w[impact],
        'rename' => %w[validate lint diff], 'move' => %w[validate lint diff], 'remove' => %w[validate lint diff],
        'preflight' => ['pack', 'mda inspect', 'portable'], 'pack' => ['mda inspect', 'mda compare', 'portable'],
        'oql' => %w[analyze], 'analyze' => ['db up', 'db workload', 'db indexes'],
        'db up' => ['db status', 'db credentials', 'db sql', 'db explain', 'db workload', 'db indexes', 'db down'],
        'db sync' => ['db status', 'db sql'], 'db sql' => ['db explain', 'db indexes'],
        'db down' => ['db status'], 'db destroy' => ['db status'],
        'marketplace search' => ['marketplace show', 'marketplace versions', 'marketplace dependencies',
                                 'marketplace pull', 'marketplace verify', 'validate'],
        'marketplace pull' => ['marketplace verify', 'validate'],
        'marketplace import' => ['marketplace verify', 'validate'],
        'migrate plan' => ['migrate check', 'generate', 'validate'],
        'widgets new' => ['widgets build', 'widgets sync'],
        'widgets build' => ['widgets sync', 'frontend migrate', 'validate'],
        'changelog' => %w[update],
        'cache' => %w[search], 'benchmark' => ['cache status'],
        'callees' => %w[describe], 'callers' => %w[impact], 'compare' => %w[diff],
        'design' => %w[validate], 'diagram-er' => %w[uml], 'dump-unit' => %w[inspect],
        'env' => %w[run], 'evaluate' => %w[lint], 'frontend' => %w[validate],
        'functional-instrument' => %w[test], 'java-actions' => %w[run],
        'impact' => %w[refs], 'marketplace' => ['marketplace versions', 'marketplace dependencies',
                                                'marketplace pull', 'marketplace verify', 'validate'],
        'mda' => ['mda compare'], 'migrate' => %w[generate validate],
        'module' => ['project inspect', 'generate', 'validate'],
        'protocols' => %w[preflight], 'report' => %w[tree],
        'scaffold' => ['project inspect'], 'serve' => %w[oql], 'sql' => %w[oql],
        'query' => %w[oql], 'studio' => ['project inspect'],
        'team-server' => ['team-server projects', 'team-server clone', 'team-server status'],
        'test' => %w[ci preflight pack],
        'uml' => %w[tree], 'upgrade' => ['generate', 'validate', 'preflight', 'frontend migrate'],
        'widgets' => ['widgets build', 'widgets sync', 'frontend migrate'],
        'db' => ['db up', 'db credentials', 'db sql', 'db explain', 'db down']
      }.freeze

      def initialize(arguments = [], cwd: Dir.pwd)
        @cwd = File.expand_path(cwd)
        @arguments = arguments.reject { %w[--recommend --json --no-progress].include?(_1) }
        @name = @arguments.shift
        @name = 'diagram-er' if @name == 'domain-model'
        select_command
        @positionals = @arguments.take_while { !_1.start_with?('-') }
        @root = project_root
        @mprs = %w[*.mpr build/*.mpr].flat_map { Dir.glob(_1, base: @root) }
                                     .select { File.file?(File.join(@root, _1)) }.sort
        @mpr = explicit_mpr || (@mprs.one? ? relative(File.join(@root, @mprs.first)) : 'App.mpr')
        @definition = relative(File.join(@root, 'project.rb'))
      end

      def to_h
        {
          context: { root: @root, project_file: project?, ruby_app: ruby?, mprs: @mprs, scenario: scenario },
          selected: @path, notes: notes, steps: steps, alternatives: alternatives,
          continue: 'Append --recommend to any command to explore that path; use --help for all options.'
        }
      end

      def render
        report = to_h
        lines = ['Recommended MXRB workflow', "Directory: #{@root}", "Scenario: #{report[:context][:scenario]}"]
        lines.concat(report[:notes]).push('')
        report[:steps].each_with_index do |step, index|
          lines << "#{index + 1}. [#{step.fetch(:phase)}] #{step.fetch(:description)}"
          lines << "   #{step.fetch(:command)}"
        end
        lines.push('', 'Other paths:')
        report[:alternatives].each { lines << "  #{_1[:command]} — #{_1[:description]}" }
        lines.push('', report[:continue]).join("\n")
      end

      private

      def select_command
        return unless @name

        raise ArgumentError, Help.unknown([@name]) unless Help.known?(@name)

        @path = @name
        actions = Help::SUBCOMMANDS.fetch(@name, [])
        candidate = @arguments.first
        if actions.include?(candidate) || (@name == 'query' && candidate == 'new')
          @path = "#{@name} #{@arguments.shift}"
        elsif actions.any? && candidate && !candidate.start_with?('-') && @name != 'diagram-er'
          raise ArgumentError, "Unknown #{@name} action #{candidate.inspect}. Run `mxrb #{@name} --commands`."
        end
      end

      def option(name)
        attached = @arguments.find { _1.start_with?("#{name}=") }
        return attached.split('=', 2).last if attached

        index = @arguments.index(name)
        return unless index

        value = @arguments[index + 1]
        raise ArgumentError, "#{name} requires a value" if !value || value.start_with?('-')

        value
      end

      def explicit_mpr
        option('--mpr') || (@name == 'query' ? option('--project') : nil) ||
          (@name == 'generate' ? nil : @positionals.find { _1.end_with?('.mpr') })
      end

      def project_root
        target = option('--target')
        target ||= @positionals.first if DIRECTORY_COMMANDS.include?(@name)
        source = explicit_mpr
        return File.expand_path(target, @cwd) if target

        start = source ? File.expand_path(File.dirname(source), @cwd) : @cwd
        start = File.expand_path(File.dirname(@positionals.first), @cwd) if @name == 'generate' && @positionals.any?
        Pathname.new(start).ascend do |directory|
          return directory.to_s if File.file?(directory.join('project.rb')) ||
                                   File.file?(directory.join('.mxrb', 'ruby-app.json'))
        end
        start
      end

      def relative(path)
        Pathname.new(path).relative_path_from(Pathname.new(@cwd)).to_s
      end

      def project? = File.file?(File.join(@root, 'project.rb'))
      def ruby? = File.file?(File.join(@root, '.mxrb', 'ruby-app.json'))

      def scenario
        return @mprs.empty? ? 'ruby_unbuilt' : 'ruby_ready' if ruby?
        return @mprs.empty? ? 'dsl_unbuilt' : 'dsl_ready' if project?

        @mprs.empty? ? 'empty' : 'native'
      end

      def migration_available?
        project? && @mprs.any? { !_1.include?('/') }
      end

      def notes
        result = ['Suggestions only; no commands are executed. Example names and versions can be changed.']
        result << 'Detection checks files only; integrity, toolchain availability and drift have not been tested.'
        result << if project? || ruby?
                    'Editable project found.'
                  elsif @mprs.any?
                    'Mendix project found; export it to obtain an editable Ruby project.'
                  else
                    'No project found. Use `mxrb init MyApp --recommend` or provide an existing project path.'
                  end
        result << 'Multiple MPRs found; replace App.mpr with the intended file.' if @mprs.size > 1 && !explicit_mpr
        if explicit_mpr && !File.file?(File.expand_path(explicit_mpr, @cwd))
          result << "Source not found: #{explicit_mpr}. Supply an existing MPR before executing these steps."
        end
        if project?
          result << 'If migration reports drift, choose Ruby or Mendix as the source of truth before regenerating.'
        end
        if REFACTOR_COMMANDS.include?(@name)
          result << 'Refactor a working copy; keep mprcontents/ with a v2 MPR and retain the original for diff.'
        end
        result
      end

      def steps
        return default_steps unless @name

        selected = selected_tokens
        return update_steps if @name == 'update'

        result = before_steps(selected)
        result << step(selected, catalog(@path).summary, phase: 'current')
        if PREVIEW_COMMANDS.include?(@path) && !selected.include?('--apply')
          result << step(selected + ['--apply'], 'Apply only after reviewing the preview', phase: 'after')
        end
        if %w[init export convert].include?(@name)
          result.concat(creation_steps(selected).map { _1.merge(phase: 'after') })
        else
          result.concat(followup_steps(selected))
        end
        result << step(['mxrb'] + @path.split + ['--help'], 'Review options and prerequisites in the manual')
        result
      end

      def default_steps
        return ruby_steps if ruby?

        if project?
          result = ['project inspect', 'doctor'].map { example_step(_1) }
          if migration_available?
            return result + ['migrate plan', 'migrate check', 'validate', 'lint'].map { example_step(_1) }
          end

          generated = example_tokens('generate')
          result << step(generated, catalog('generate').summary)
          result << step(['mxrb', 'validate', generated.last], catalog('validate').summary)
          return result
        end
        return %w[validate tree export].map { example_step(_1) } if @mprs.any?

        selected = example_tokens('init')
        [step(selected, catalog('init').summary)] + creation_steps(selected)
      end

      def ruby_steps
        result = [example_step('project inspect')]
        if @mprs.empty?
          result << step(['bundle', 'install', '--gemfile', relative(File.join(@root, 'Gemfile'))],
                         'Install the Ruby dependencies')
          result << step(['npm', 'ci', '--prefix', relative(File.join(@root, 'frontend'))],
                         'Install the frontend dependencies')
        end
        result.concat(%w[run portability generate].map { example_step(_1) })
        result << step(['mxrb', 'validate', example_tokens('generate').last], catalog('validate').summary)
        result
      end

      def alternatives
        if scenario == 'empty'
          return %w[mendix ruby].map do |mode|
            step(['mxrb', 'init', 'MyApp', '--mode', mode, '--recommend'], "Create a #{mode} project")
          end
        end

        paths = scenario == 'native' ? %w[convert export tree db] : %w[lint preflight marketplace widgets doctor]
        paths << 'export' if project?
        paths.map { step(example_tokens(_1) + ['--recommend'], catalog(_1).summary) }
      end

      def before_steps(selected)
        paths = BEFORE.fetch(@path) { BEFORE.fetch(@name, []) }
        result = paths.map { example_step(_1, phase: 'before') }
        if REFACTOR_COMMANDS.include?(@name)
          result << step(['mxrb', 'impact', selected[2], selected[3]], catalog('impact').summary, phase: 'before')
        end
        if PREVIEW_COMMANDS.include?(@path) && selected.include?('--apply')
          result << step(selected - ['--apply'], 'Review the preview before applying', phase: 'before')
        end
        result
      end

      def update_steps
        [step(%w[mxrb update --check], 'Check the latest published version', phase: 'before'),
         example_step('changelog', phase: 'before'),
         step(%w[mxrb update], catalog('update').summary, phase: 'current')]
      end

      def followups
        return %w[generate validate] if Help.scaffold_command?(@name) || @path == 'query new'

        paths = FLOWS.fetch(@path) { FLOWS.fetch(@name, []) }
        paths += ['migrate check'] if REFACTOR_COMMANDS.include?(@name) && migration_available?
        paths
      end

      def followup_steps(selected)
        mpr = @name == 'generate' ? selected[3] : @mpr
        result = followups.map do |path|
          tokens = example_tokens(path, mpr:)
          mpr = tokens.last if path == 'generate'
          step(tokens, catalog(path).summary, phase: 'after')
        end
        result.reject { _1[:command] == Shellwords.join(selected) }
      end

      def catalog(path)
        return Help::SUBCOMMAND_HELP.fetch(path) if Help::SUBCOMMAND_HELP.key?(path)
        return Help::COMMANDS.fetch(path) if Help::COMMANDS.key?(path)

        name = path.split.first
        usage, summary, = Mxrb::Scaffold::Help::COMMANDS.fetch(name)
        example = case name
                  when 'page' then 'mxrb page new Sales.Home'
                  when 'query' then 'mxrb query new Sales.Find'
                  else "mxrb #{name} #{usage.split(' [').first}"
                  end
        Help::Command.new(path, usage, summary, example)
      end

      def example_tokens(path, mpr: @mpr)
        return ['mxrb', 'tree', mpr] if path == 'tree'
        return ['mxrb', 'export', mpr, 'shop-ruby'] if path == 'export'

        return ['mxrb', 'generate', @definition, relative(File.join(@root, 'build', 'App.mpr'))] if path == 'generate'

        Shellwords.split(catalog(path).example).map do |token|
          case token
          when 'Shop.mpr' then mpr
          when 'Shop.mda' then @name == 'pack' ? (option('--output') || token) : token
          when 'project.rb' then @definition
          when '.' then relative(@root)
          when 'Sales.Order', 'Sales.Submit' then artifact_name || token
          when 'charts', 'charts@2.1.0' then marketplace_component || token
          when 'before.mpr', 'after.mpr' then comparison_file(token)
          else token
          end
        end
      end

      def artifact_name
        @positionals[1] if ARTIFACT_COMMANDS.include?(@name)
      end

      def marketplace_component
        @positionals.first if @name == 'marketplace' && @path != 'marketplace import'
      end

      def comparison_file(token)
        return @mpr if REFACTOR_COMMANDS.include?(@name) && token == 'after.mpr'
        return token unless %w[compare diff].include?(@name)

        @positionals.fetch(token == 'before.mpr' ? 0 : 1, token)
      end

      def selected_tokens
        return ['mxrb', @name] + @arguments if @name == 'page' && @arguments.first == 'templates'

        template = example_tokens(@path)
        template -= ['--apply'] if PREVIEW_COMMANDS.include?(@path)
        return template if @arguments.empty?

        prefix = ['mxrb'] + @path.split
        defaults = template.drop(prefix.size).take_while { !_1.start_with?('-') }
        positional = defaults.each_with_index.map { |value, index| @positionals.fetch(index, value) }
        positional.concat(@positionals.drop(defaults.size))
        flags = @arguments.drop(@positionals.size)
        if @name == 'convert' && !option('--studio') && !option('--mendix')
          flags += template.drop_while { _1 != '--studio' }
        end
        prefix + positional + flags
      end

      def creation_steps(tokens)
        destination = tokens[@name == 'init' || @name.nil? ? 2 : 3]
        mode_index = tokens.index('--mode')
        ruby_mode = @name == 'convert' || (mode_index && tokens[mode_index + 1] == 'ruby') ||
                    tokens.include?('--mode=ruby')
        result = [step(['cd', destination], 'Enter the project directory'),
                  step(%w[bundle install], 'Install the project dependencies')]
        result << step(%w[mxrb project inspect .], catalog('project inspect').summary)
        if ruby_mode
          result << step(%w[npm ci --prefix frontend], 'Install the frontend dependencies')
          result << step(%w[mxrb run .], catalog('run').summary)
          result << step(%w[mxrb portability .], 'After stopping the server, audit native portability')
          result << step(%w[mxrb generate project.rb build/App.mpr], catalog('generate').summary)
          result << step(%w[mxrb validate build/App.mpr], catalog('validate').summary)
        elsif @name == 'export'
          result.concat(preserving_export_steps(tokens))
        else
          result << step(%w[mxrb generate project.rb build/App.mpr], catalog('generate').summary)
          result << step(%w[mxrb validate build/App.mpr], catalog('validate').summary)
        end
        result
      end

      def preserving_export_steps(tokens)
        source = File.expand_path(tokens[2], @cwd)
        target = File.join('work', File.basename(source))
        result = [step(%w[mkdir -p work], 'Prepare a working directory'),
                  step(['cp', source, target], 'Copy the original MPR before editing')]
        contents = File.join(File.dirname(source), 'mprcontents')
        if File.directory?(contents)
          result << step(['cp', '-R', contents, 'work/mprcontents'], 'Keep the v2 contents beside the MPR copy')
        end
        result + [step(['mxrb', 'generate', 'project.rb', target], 'After editing Ruby, generate into the copy'),
                  step(['mxrb', 'validate', target], catalog('validate').summary),
                  step(['mxrb', 'diff', source, target], 'Confirm that only the intended changes appear')]
      end

      def example_step(path, mpr: @mpr, phase: 'next')
        step(example_tokens(path, mpr:), catalog(path).summary, phase:)
      end

      def step(tokens, description, phase: 'next')
        { command: Shellwords.join(tokens), description:, phase: }
      end
    end
    # rubocop:enable Metrics
  end
end
