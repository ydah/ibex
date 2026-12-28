# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../support/racc_command"
require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"

class BlackBoxCompatibilityTest < Minitest::Test # rubocop:disable Metrics/ClassLength
  RUNNER = <<~RUBY
    load ARGV.fetch(0)
    parser = Object.const_get(ARGV.fetch(1)).new
    tokens = eval(ARGV.fetch(2))
    puts parser.parse_tokens(tokens).inspect
  RUBY

  def setup
    skip "racc command is not installed" unless RaccCommand.installed?
  end

  def test_calculator_results_match
    source = File.read(File.expand_path("../fixtures/compat/calculator.y", __dir__))
    compare_result(source, "CompatCalc", [[:NUM, 2], ["+", nil], [:NUM, 3], ["*", nil], [:NUM, 4]])
  end

  def test_empty_rules_string_tokens_convert_and_no_result_var_match
    compare_result(<<~GRAMMAR, "CompatList", [[:ITEM, "a"], [",", nil], [:ITEM, "b"]])
      class CompatList
      rule
      start: items
      items: items ',' ITEM { result = val[0] + [val[2]] }
           | ITEM { result = [val[0]] }
           | { result = [] }
      end
      ---- inner
      def parse_tokens(tokens) = (@tokens = tokens; do_parse)
      def next_token = @tokens.shift
    GRAMMAR

    compare_result(<<~GRAMMAR, "CompatConvert", [[:number, "42"]])
      class CompatConvert
      options no_result_var
      convert
      NUM ':number'
      end
      rule
      start: NUM { val[0].to_i }
      end
      ---- inner
      def parse_tokens(tokens) = (@tokens = tokens; do_parse)
      def next_token = @tokens.shift
    GRAMMAR
  end

  def test_inline_actions_match
    compare_result(<<~GRAMMAR, "CompatInline", [[:A, 3], [:B, 5]])
      class CompatInline
      rule
      start: A { result = 6 } B { result = val[1] + val[2] }
      end
      ---- inner
      def parse_tokens(tokens) = (@tokens = tokens; do_parse)
      def next_token = @tokens.shift
    GRAMMAR
  end

  def test_error_recovery_and_on_error_observations_match
    compare_result(<<~GRAMMAR, "CompatRecovery", [[:BAD, "bad"], [";", nil], [:ITEM, 2], [";", nil]])
      class CompatRecovery
      token ITEM BAD
      rule
      program: program stmt { result = val[0] + [val[1]] }
             | stmt { result = [val[0]] }
      stmt: ITEM ';' { result = val[0] }
          | error ';' { result = :error; yyerrok }
      end
      ---- inner
      def initialize
        super
        @errors = []
      end
      def parse_tokens(tokens)
        @tokens = tokens
        [do_parse, @errors]
      end
      def next_token = @tokens.shift
      def on_error(token, value, values)
        @errors << [token_to_str(token), value, values.length]
      end
    GRAMMAR
  end

  def test_dangling_else_conflict_count_matches
    source = <<~GRAMMAR
      class CompatDangling
      token IF THEN ELSE ID
      expect 1
      rule
      stmt: IF expr THEN stmt
          | IF expr THEN stmt ELSE stmt
          | ID
      expr: ID
      end
    GRAMMAR
    with_compiled_parsers(source) do |_racc_parser, _ibex_parser, racc_errors, ibex_errors|
      assert_equal conflict_count(racc_errors), conflict_count(ibex_errors)
    end
  end

  def test_error_on_expect_mismatch_status_matches
    conflicted = "s: s s | A"
    [["", conflicted], ["expect 1\n", conflicted], ["expect 3\n", conflicted], ["expect 5\n", "s: A"],
     ["", "s: a | b\na: A\nb: A"]].each do |expectation, rules|
      source = "class CompatExpect\n#{expectation}error_on_expect_mismatch\nrule\n#{rules}\nend\n"
      racc_status, ibex_status = generation_statuses(source)
      assert_equal racc_status, ibex_status, source
    end
  end

  def test_large_generated_grammar_matches
    rules = (0...500).map { |index| "n#{index}: #{index == 499 ? 'TOKEN' : "n#{index + 1}"}" }
    source = <<~GRAMMAR
      class CompatLarge
      rule
      start: n0
      #{rules.join("\n")}
      end
      ---- inner
      def parse_tokens(tokens) = (@tokens = tokens; do_parse)
      def next_token = @tokens.shift
    GRAMMAR
    compare_result(source, "CompatLarge", [[:TOKEN, 9]])
  end

  def test_rules_need_no_common_left_margin
    compare_result(<<~GRAMMAR, "CompatIndent", [[:NUM, 1], [:NUM, 2], [";", nil]])
      class CompatIndent
      rule
        program: list ';' { result = [:program, val[0]] }

             list: # empty
                   { result = [] }
                 | list item { result = val[0] + [val[1]] }

           item: NUM
      end
      ---- inner
      def parse_tokens(tokens) = (@tokens = tokens; do_parse)
      def next_token = @tokens.shift
    GRAMMAR
  end

  def test_precedence_override_position_matches
    ["NUM NUM =LOW { result = val }", "NUM NUM { result = val } =LOW", "NUM =LOW NUM { result = val }",
     "NUM =LOW { result = 9 } NUM { result = val }", "NUM NUM { result = 9 } =LOW { result = val }"].each do |body|
      compare_result(<<~GRAMMAR, "CompatPrecedence", [[:NUM, 1], [:NUM, 2]])
        class CompatPrecedence
        prechigh
          left LOW
        preclow
        rule
        start: #{body}
        end
        ---- inner
        def parse_tokens(tokens) = (@tokens = tokens; do_parse)
        def next_token = @tokens.shift
      GRAMMAR
    end
  end

  def test_the_highest_of_duplicate_precedences_matches
    [%w[prechigh preclow], %w[preclow prechigh]].product([%w[* + *], %w[+ * +]]) do |(first, last), operators|
      levels = operators.each_with_index.map { |operator, index| "#{index.zero? ? 'right' : 'left'} '#{operator}'" }
      tokens = "1+2+3*4*5+6".chars.map { |char| char.match?(/\d/) ? [:NUM, char] : [char, char] }
      compare_result(<<~GRAMMAR, "CompatDuplicates", tokens)
        class CompatDuplicates
        #{first}
        #{levels.join("\n")}
        #{last}
        rule
        sum: sum '+' sum { result = val }
           | sum '*' sum { result = val }
           | NUM
        end
        ---- inner
        def parse_tokens(tokens) = (@tokens = tokens; do_parse)
        def next_token = @tokens.shift
      GRAMMAR
    end
  end

  def test_spellings_of_one_quoted_token_match
    tokens = [[:NUM, 1], ["+", "+"], [:NUM, 2], [:star, "*"], [:NUM, 3], ["\n", "end"]]
    compare_result(<<~'GRAMMAR', "CompatQuotes", tokens)
      class CompatQuotes
      token "+" '*' "\n" NUM
      prechigh
        left "*"
        left '+'
      preclow
      convert
        "*" ':star'
      end
      rule
      line: sum "\x0a" { result = val }
      sum: sum '+' sum { result = val }
         | sum '*' sum { result = val }
         | NUM
      end
      ---- inner
      def parse_tokens(tokens) = (@tokens = tokens; do_parse)
      def next_token = @tokens.shift
    GRAMMAR
  end

  def test_legacy_and_decorated_user_code_markers_match
    compare_result(<<~GRAMMAR, "CompatMarkers", [])
      class CompatMarkers
      rule
      start: { result = [FIRST, SECOND, LAST] }
      end
      ---- prepare ----
      FIRST = 1
      ---- Header
      SECOND = 2
      ----inner
      def parse_tokens(_tokens) = do_parse
      def next_token = nil
      ---- driver
      LAST = 3
    GRAMMAR
  end

  def test_token_reads_and_actions_interleave_identically
    source = <<~GRAMMAR
      class CompatOrder
      rule
      program: program statement ';' { @log << :program } | statement ';' { @log << :first }
      statement: ID equals ID { @log << :assign } | '(' statement ')' { @log << :group } | NUM { @log << :num }
      equals: '=' { @log << :equals }
      end
      ---- inner
      def parse_tokens(tokens)
        @tokens = tokens
        @log = []
        do_parse
        @log
      end
      def next_token
        token = @tokens.shift
        @log << [:read, token&.first]
        token
      end
    GRAMMAR
    compare_result(source, "CompatOrder", [[:ID, 1], ["=", nil], [:ID, 2], [";", nil], ["(", nil], [:NUM, 3],
                                           [")", nil], [";", nil]])
  end

  def test_error_values_and_repeated_errors_match
    skip "only racc on CRuby calls on_error once during recovery" unless RUBY_ENGINE == "ruby"

    source = <<~GRAMMAR
      class CompatRepeatedErrors
      token A B C X ';'
      rule
      list: list item | item | list ';' { @log << :empty }
      item: A ';' { @log << [:a, val.dup] }
          | error ';' { @log << [:error, val.dup] }
          | B error C { @log << [:bracketed, val.dup] }
      end
      ---- inner
      def parse_tokens(tokens)
        @tokens = tokens.each_with_index.map { |token, index| [token, "\#{token}\#{index}"] }
        @log = []
        @log << [:result, do_parse.inspect]
      end
      def next_token = @tokens.shift
      def on_error(_token, value, values) = @log << [:on_error, value, values.dup]
    GRAMMAR
    [[:X, ";"], [:X, :A, ";"], [:A, :X, :C, ";", :A, ";"], [:X, ";", :X, ";"], [:X, ";", :A, :X, ";"],
     [:X, ";", :X, ";", :A, ";", :A, ";", :A, ";", :X, ";"], [:B, :X, :X, :C, :A, ";"], [:X, ";", :A]].each do |tokens|
      compare_result(source, "CompatRepeatedErrors", tokens)
    end
  end

  private

  def compare_result(source, class_name, tokens)
    with_compiled_parsers(source) do |racc_parser, ibex_parser, _racc_errors, _ibex_errors|
      racc_result = run_parser(racc_parser, class_name, tokens, include_ibex: false)
      ibex_result = run_parser(ibex_parser, class_name, tokens, include_ibex: true)
      assert_equal racc_result, ibex_result
    end
  end

  def with_compiled_parsers(source)
    Dir.mktmpdir("ibex-compat") do |directory|
      grammar = File.join(directory, "grammar.y")
      racc_parser = File.join(directory, "racc_parser.rb")
      ibex_parser = File.join(directory, "ibex_parser.rb")
      File.write(grammar, source)
      # On JRuby, racc needs more than the default stack for the large grammar.
      _out, racc_errors, racc_status = Open3.capture3({ "JRUBY_OPTS" => "#{ENV.fetch('JRUBY_OPTS', '')} -J-Xss16m" },
                                                      "racc", "-o", racc_parser, grammar)
      _out, ibex_errors, ibex_status = Open3.capture3(RbConfig.ruby, "-Ilib", "exe/ibex", "-o", ibex_parser, grammar,
                                                      chdir: File.expand_path("../..", __dir__))
      assert racc_status.success?, racc_errors
      assert ibex_status.success?, ibex_errors
      yield racc_parser, ibex_parser, racc_errors, ibex_errors
    end
  end

  def generation_statuses(source)
    Dir.mktmpdir("ibex-compat") do |directory|
      grammar = File.join(directory, "grammar.y")
      File.write(grammar, source)
      ibex = [RbConfig.ruby, "-I#{File.expand_path('../../lib', __dir__)}", File.expand_path("../../exe/ibex", __dir__)]
      [["racc"], ibex].map do |command|
        _out, _errors, status = Open3.capture3(*command, "-o", File.join(directory, "parser.rb"), grammar)
        status.exitstatus
      end
    end
  end

  def run_parser(path, class_name, tokens, include_ibex:)
    arguments = [RbConfig.ruby]
    arguments << "-I#{File.expand_path('../../lib', __dir__)}" if include_ibex
    output, errors, status = Open3.capture3(*arguments, "-e", RUNNER, path, class_name, tokens.inspect)
    assert status.success?, errors
    output
  end

  def conflict_count(errors)
    match = errors.match(%r{(\d+) shift/reduce})
    match ? Integer(match[1], 10) : 0
  end
end
