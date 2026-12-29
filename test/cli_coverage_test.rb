# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "json_schemer"
require "stringio"
require "tmpdir"

class CLICoverageTest < Minitest::Test
  DIGEST = "sha256:#{'c' * 64}".freeze
  SCHEMA = JSONSchemer.schema(
    JSON.parse(File.read(File.expand_path("../schema/runtime-coverage-v1.schema.json", __dir__)))
  )

  def test_collect_and_merge_are_deterministic
    Dir.mktmpdir do |directory|
      events = File.join(directory, "events.jsonl")
      first = File.join(directory, "first.json")
      merged = File.join(directory, "merged.json")
      write_events(events)

      assert_equal 0, run_cli(["coverage", "collect", events, "-o", first])
      first_document = JSON.parse(File.read(first))
      assert_empty SCHEMA.validate(first_document).to_a
      state_ids = first_document.fetch("state_hits").map { |hit| hit.fetch("id") }
      production_ids = first_document.fetch("production_hits").map { |hit| hit.fetch("id") }
      assert_equal [0, 2, 3], state_ids
      assert_equal [1], production_ids

      assert_equal 0, run_cli(["coverage", "merge", first, first, "-o", merged])
      merged_document = JSON.parse(File.read(merged))
      assert_equal 4, merged_document.fetch("sessions")
      state_counts = merged_document.fetch("state_hits").map { |hit| hit.fetch("count") }
      assert_equal [4, 2, 4], state_counts
    end
  end

  def test_threshold_check_reports_success_and_failure
    Dir.mktmpdir do |directory|
      events = File.join(directory, "events.jsonl")
      report = File.join(directory, "report.json")
      write_events(events)
      assert_equal 0, run_cli(["coverage", "collect", events, "-o", report])

      output = StringIO.new
      arguments = ["coverage", "check", report, "--min-states=50", "--min-productions=25"]
      assert_equal 0, run_cli(arguments, stdout: output)
      assert_includes output.string, "coverage ok: states 60.00% (3/5), productions 25.00% (1/4)"
    end
  end

  def test_a_threshold_is_reached_by_an_equal_percentage
    Dir.mktmpdir do |directory|
      events = File.join(directory, "events.jsonl")
      report = File.join(directory, "report.json")
      write_events(events)
      run_cli(["coverage", "collect", events, "-o", report])

      { %w[--min-states=60 --min-productions=25] => 0, %w[--min-states=60.1] => 1, %w[--min-productions=25.1] => 1,
        %w[--min-states=0 --min-productions=0] => 0, %w[--min-states=100] => 1 }.each do |options, status|
        errors = StringIO.new
        assert_equal status, run_cli(["coverage", "check", report, *options], stderr: errors), options.inspect
        assert_equal status.zero? ? "" : "coverage failed", errors.string[0, 15]
      end
    end
  end

  def test_check_lists_the_missing_productions_of_a_grammar
    Dir.mktmpdir do |temporary|
      directory = File.realpath(temporary)
      grammar = File.join(directory, "list.y")
      other = File.join(directory, "other.y")
      report = File.join(directory, "report.json")
      File.write(grammar, "class P\npragma extended\nrule\n  s: A | B C*\nend\n")
      File.write(other, "class P\nrule\n  s: A\nend\n")
      write_report(grammar, report, production_hits: { 0 => 1 })
      output = StringIO.new
      errors = StringIO.new

      assert_equal 0, run_cli(["coverage", "check", report, grammar], stdout: output)
      assert_equal <<~TEXT, output.string.lines.drop(1).join.gsub("#{directory}/", "")
        missing productions:
          1: $star_1 -> %empty (C* at list.y:4:13)
          2: $star_1 -> $star_1 C (C* at list.y:4:13)
          3: s -> B $star_1 (list.y:4:10)
      TEXT
      assert_equal 1, run_cli(["coverage", "check", report, other], stderr: errors)
      assert_includes errors.string, "coverage was not recorded with the grammar in #{other}"
      assert_equal 1, run_cli(["coverage", "check", report, grammar, other], stderr: errors)
      assert_includes errors.string, "at most one grammar"
    end
  end

  def test_help_names_the_operations
    assert_equal 0, run_cli(%w[coverage --help], stdout: (output = StringIO.new))
    assert_equal "Usage: ibex coverage collect|merge|check [options] FILE...\n", output.string
  end

  def test_a_complete_report_has_no_list
    Dir.mktmpdir do |directory|
      grammar = File.join(directory, "one.y")
      report = File.join(directory, "report.json")
      File.write(grammar, "class P\nrule\n  s: A\nend\n")
      write_report(grammar, report, production_hits: { 0 => 1 })
      output = StringIO.new

      assert_equal 0, run_cli(["coverage", "check", report, grammar], stdout: output)
      assert_equal "coverage ok: states 33.33% (1/3), productions 100.00% (1/1)\n", output.string
    end
  end

  def test_collect_and_merge_write_to_stdout_without_output_option
    Dir.mktmpdir do |directory|
      events = File.join(directory, "events.jsonl")
      report = File.join(directory, "report.json")
      write_events(events)

      collected = StringIO.new
      assert_equal 0, run_cli(["coverage", "collect", events], stdout: collected)
      JSON.parse(collected.string)
      File.write(report, collected.string)

      merged = StringIO.new
      assert_equal 0, run_cli(["coverage", "merge", report], stdout: merged)
      assert_equal JSON.parse(collected.string), JSON.parse(merged.string)
    end
  end

  def test_rejects_invalid_operations_thresholds_arity_and_path_collisions
    Dir.mktmpdir do |directory|
      events = File.join(directory, "events.jsonl")
      report = File.join(directory, "report.json")
      write_events(events)
      run_cli(["coverage", "collect", events, "-o", report])

      cases = [
        ["coverage"],
        ["coverage", "unknown"],
        ["coverage", "collect"],
        ["coverage", "collect", events, events],
        ["coverage", "collect", events, "-o", events],
        ["coverage", "merge"],
        ["coverage", "merge", report, "-o", report],
        ["coverage", "check", report, "--min-states=101"],
        ["coverage", "check", report, "--min-productions=-1"]
      ]
      cases.each do |arguments|
        assert_equal 1, run_cli(arguments), arguments.inspect
      end
    end
  end

  def test_atomic_output_preserves_mode_and_symlink
    Dir.mktmpdir do |directory|
      events = File.join(directory, "events.jsonl")
      target = File.join(directory, "target.json")
      output = File.join(directory, "output.json")
      write_events(events)
      File.write(target, "old\n")
      File.chmod(0o640, target)
      File.symlink(target, output)

      assert_equal 0, run_cli(["coverage", "collect", events, "-o", output])
      assert File.symlink?(output)
      assert_equal 0o640, File.stat(target).mode & 0o777
      assert_equal "runtime-coverage", JSON.parse(File.read(target)).fetch("ibex_coverage")
      assert_equal %w[events.jsonl output.json target.json], Dir.children(directory).sort
    end
  end

  private

  def write_report(grammar_path, path, production_hits:)
    resolution = Ibex::Frontend::Resolver.new(grammar_path).resolve
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(resolution).normalize).build
    report = Ibex::Coverage::Report.new(
      grammar_digest: automaton.grammar_digest, table_format_version: 6, state_count: automaton.states.length,
      production_count: automaton.grammar.productions.length, sessions: 1, event_count: 4,
      state_hits: { 0 => 1 }, production_hits: production_hits
    )
    File.write(path, report.to_json)
  end

  def run_cli(arguments, stdout: StringIO.new, stderr: StringIO.new)
    Ibex::CLI.start(arguments, stdout: stdout, stderr: stderr)
  end

  def write_events(path)
    File.open(path, "w") do |file|
      file.puts(JSON.generate(event(1, "start", start_data)))
      file.puts(JSON.generate(event(2, "shift", { "state" => 3 })))
      file.puts(JSON.generate(event(3, "reduce", { "production_id" => 1, "goto_state" => 2 })))
      file.puts(JSON.generate(event(4, "accept", {})))
      file.puts(JSON.generate(event(1, "start", start_data)))
      file.puts(JSON.generate(event(2, "shift", { "state" => 3 })))
      file.puts(JSON.generate(event(3, "accept", {})))
    end
  end

  def event(sequence, type, data)
    {
      "ibex_runtime_event" => "runtime-event",
      "schema_version" => 1,
      "sequence" => sequence,
      "event" => type,
      "data" => default_event_data(type).merge(data)
    }
  end

  def default_event_data(type)
    token = { "state" => 0, "token_id" => 2, "token" => "TOKEN", "value" => nil, "location" => nil }
    case type
    when "shift" then token.merge("from_state" => 0)
    when "reduce"
      {
        "production_id" => 0, "lhs" => 5, "rhs_length" => 1,
        "pre_state" => 1, "post_state" => 0, "goto_state" => 1,
        "result" => nil, "location" => nil
      }
    when "accept" then { "state" => 0, "result" => nil, "reason" => "table" }
    else {}
    end
  end

  def start_data
    {
      "driver" => "pull",
      "initial_state" => 0,
      "table_format_version" => 3,
      "grammar_digest" => DIGEST,
      "state_count" => 5,
      "production_count" => 4
    }
  end
end
