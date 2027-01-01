# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/rake_task"
require "rake"
require "tmpdir"

class RakeTaskTest < Minitest::Test
  def setup
    @previous_rake_application = Rake.application
    Rake.application = Rake::Application.new
  end

  def teardown
    Rake.application = @previous_rake_application
  end

  def test_defines_a_file_task_that_generates_the_parser
    Dir.mktmpdir do |directory|
      grammar = File.join(directory, "calculator.y")
      output = File.join(directory, "calculator.rb")
      File.write(grammar, "class Calculator\nrule\nstart: TOKEN\nend\n")

      Ibex::RakeTask.new(output) do |task|
        task.grammar = grammar
        task.options = ["--mode=default"]
      end

      task = Rake::Task[output]
      assert_equal [grammar], task.prerequisites
      task.invoke
      assert File.exist?(output)
      assert_includes File.read(output), "class Calculator"
    end
  end

  def test_infers_output_and_exposes_a_named_aggregate_task
    Dir.mktmpdir do |directory|
      grammar = File.join(directory, "parser.y")
      File.write(grammar, "class Parser\nrule\nstart: TOKEN\nend\n")

      Ibex::RakeTask.new(:generate_parser) { |task| task.grammar = grammar }

      output = File.join(directory, "parser.rb")
      assert Rake::Task.task_defined?(:generate_parser)
      assert_equal [output], Rake::Task[:generate_parser].prerequisites
      Rake::Task[:generate_parser].invoke
      assert File.exist?(output)
    end
  end

  def test_requires_a_grammar_path
    error = assert_raises(ArgumentError) { Ibex::RakeTask.new(:parser) }
    assert_match(/grammar is required/, error.message)
  end

  def test_rejects_watch_mode_in_task_options
    Dir.mktmpdir do |directory|
      grammar = File.join(directory, "parser.y")
      File.write(grammar, "class Parser\nrule\nstart: TOKEN\nend\n")

      error = assert_raises(ArgumentError) do
        Ibex::RakeTask.new(:parser) do |task|
          task.grammar = grammar
          task.options = ["--watch"]
        end
      end

      assert_match(/must not include --watch/, error.message)
    end
  end

  def test_up_to_date_file_task_does_not_rewrite_the_target
    Dir.mktmpdir do |directory|
      grammar = File.join(directory, "parser.y")
      output = File.join(directory, "parser.rb")
      File.write(grammar, "class Parser\nrule\nstart: TOKEN\nend\n")
      File.write(output, "# already generated\n")
      now = Time.now
      File.utime(now - 20, now - 20, grammar)
      File.utime(now, now, output)

      Ibex::RakeTask.new(output) { |task| task.grammar = grammar }
      Rake::Task[output].invoke

      assert_equal "# already generated\n", File.read(output)
    end
  end

  def test_an_invalid_grammar_fails_only_the_task_that_generates_it
    Dir.mktmpdir do |directory|
      grammar = File.join(directory, "broken.y")
      output = File.join(directory, "broken.rb")
      File.write(grammar, "not a grammar")
      ran = false
      Rake::Task.define_task(:other) { ran = true }
      Ibex::RakeTask.new(output) { |task| task.grammar = grammar }

      Rake::Task[:other].invoke
      assert ran
      _output, message = capture_io do
        error = assert_raises(RuntimeError) { Rake::Task[output].invoke }
        assert_equal "parser generation failed for #{grammar}", error.message
      end
      assert_match(/broken\.y:1:1: expected class/, message)
      refute File.exist?(output)
    end
  end

  def test_a_broken_include_fails_even_when_the_target_is_newer
    Dir.mktmpdir do |directory|
      grammar = File.join(directory, "root.y")
      output = File.join(directory, "parser.rb")
      File.write(grammar, "class P\npragma extended\ninclude \"missing.y\"\nrule\nstart: TOKEN\nend\n")
      File.write(output, "# stale output\n")
      File.utime(Time.now - 20, Time.now - 20, grammar)
      Ibex::RakeTask.new(output) { |task| task.grammar = grammar }
      _output, message = capture_io { assert_raises(RuntimeError) { Rake::Task[output].invoke } }
      assert_match(/include file does not exist/, message)
      assert_equal "# stale output\n", File.read(output)
    end
  end

  def test_another_task_can_create_the_grammar
    Dir.mktmpdir do |directory|
      grammar, output = %w[created.y created.rb].map { |name| File.join(directory, name) }
      Rake::FileTask.define_task(grammar) { File.write(grammar, "class P\nrule\nstart: TOKEN\nend\n") }
      Ibex::RakeTask.new(output) { |task| task.grammar = grammar }

      Rake::Task[output].invoke

      assert_includes File.read(output), "class P"
    end
  end

  def test_included_fragments_are_canonical_file_prerequisites_in_dfs_order
    Dir.mktmpdir do |directory|
      root = File.join(directory, "root.y")
      fragment = File.join(directory, "fragment.y")
      shared = File.join(directory, "shared.y")
      output = File.join(directory, "parser.rb")
      File.write(root, "class P\ninclude \"fragment.y\"\nrule\nstart: helper\nend\n")
      File.write(fragment, "fragment\ninclude \"shared.y\"\nrule\nhelper: shared\nend\n")
      File.write(shared, "fragment\nrule\nshared: TOKEN\nend\n")

      expected = [root, File.realpath(fragment), File.realpath(shared)]
      [["--mode=extended"], %w[--mode extended]].each do |options|
        Rake.application = Rake::Application.new
        Ibex::RakeTask.new(output) do |task|
          task.grammar = root
          task.options = options
        end
        assert_equal expected, Rake::Task[output].prerequisites
      end
    end
  end

  def test_action_source_true_defines_and_generates_the_default_shadow_target
    Dir.mktmpdir do |directory|
      grammar = File.join(directory, "parser.y")
      output = File.join(directory, "parser.rb")
      action_source = File.join(directory, "parser.actions.rb")
      File.write(grammar, "class Parser\nrule\nstart: TOKEN { result = val[0] }\nend\n")

      Ibex::RakeTask.new(output) do |task|
        task.grammar = grammar
        task.action_source = true
      end

      assert Rake::Task.task_defined?(action_source)
      assert_equal [grammar], Rake::Task[action_source].prerequisites
      assert_equal [grammar, action_source], Rake::Task[output].prerequisites
      Rake::Task[output].invoke
      assert File.exist?(output)
      assert File.exist?(action_source)
      assert_includes File.read(action_source), "DO NOT LOAD OR EXECUTE"
    end
  end

  def test_action_source_accepts_an_explicit_path_and_regenerates_a_missing_shadow
    Dir.mktmpdir do |directory|
      grammar = File.join(directory, "parser.y")
      output = File.join(directory, "parser.rb")
      action_source = File.join(directory, "semantic-actions.rb")
      File.write(grammar, "class Parser\nrule\nstart: TOKEN { result = val[0] }\nend\n")

      Ibex::RakeTask.new(output) do |task|
        task.grammar = grammar
        task.action_source = action_source
      end
      Rake::Task[output].invoke
      File.delete(action_source)
      Rake::Task[output].reenable
      Rake::Task[action_source].reenable
      Rake::Task[output].invoke

      assert File.exist?(action_source)
      assert_match(/^private def _ibex_action_0/, File.read(action_source))
    end
  end

  def test_action_source_true_stays_beside_an_extensionless_output_in_a_dotted_directory
    Dir.mktmpdir do |directory|
      output_directory = File.join(directory, "generated.v1")
      Dir.mkdir(output_directory)
      grammar = File.join(directory, "parser.y")
      output = File.join(output_directory, "parser")
      action_source = File.join(output_directory, "parser.actions.rb")
      File.write(grammar, "class Parser\nrule\nstart: TOKEN { result = val[0] }\nend\n")

      Ibex::RakeTask.new(:generate_extensionless_parser) do |task|
        task.grammar = grammar
        task.output = output
        task.action_source = true
      end
      Rake::Task[:generate_extensionless_parser].invoke

      assert File.exist?(output)
      assert File.exist?(action_source)
      assert_equal [grammar, action_source], Rake::Task[output].prerequisites
      refute File.exist?(File.join(directory, "generated.actions.rb"))
    end
  end

  def test_action_source_rejects_empty_and_parser_paths
    Dir.mktmpdir do |directory|
      grammar = File.join(directory, "parser.y")
      output = File.join(directory, "parser.rb")
      File.write(grammar, "class Parser\nrule\nstart: TOKEN\nend\n")

      ["", output].each do |action_source|
        error = assert_raises(ArgumentError) do
          Ibex::RakeTask.new(output) do |task|
            task.grammar = grammar
            task.action_source = action_source
          end
        end
        assert_match(/action_source/, error.message)
      end
    end
  end
end
