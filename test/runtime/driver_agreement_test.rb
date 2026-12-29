# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lalr/reduction_loop"

# Random grammars give the same result, errors, and hooks for every way to run a parser and both table formats.
class DriverAgreementTest < Minitest::Test
  # :D is not a token of the grammars.
  TOKENS = %i[A B C D].freeze
  INNER = <<~RUBY
    ---- inner
    attr_reader :notes
    def note(*values) = (@notes ||= []) << values.map(&:dup)
    def on_error(token, value, values) = note(:error, [token, 0].max, value, values)
  RUBY
  HOOKS = Module.new do
    def on_shift(*values) = note(:shift, *values)
    def on_reduce(*values) = note(:reduce, *values)
  end

  def test_every_driver_agrees
    random = Random.new(1)
    outcomes = Hash.new(0)
    40.times do
      parsers = parsers(source(random))
      next unless parsers

      20.times do
        tokens = Array.new(random.rand(0..6)) { TOKENS.sample(random: random) }
                      .each_with_index.map { |token, index| [token, "#{token}#{index}"] }
        expected = compare(parsers, tokens)
        outcomes[expected.first] += 1
        outcomes[:errors] += 1 if expected.last&.any? { |note| note.first == :error }
      end
    end
    assert_operator outcomes[:result], :>, 300
    assert_operator outcomes[:errors], :>, 100
  end

  def test_every_driver_stops_at_the_same_stack_depth
    random = Random.new(2)
    outcomes = Hash.new(0)
    40.times do
      parsers = parsers(source(random))
      next unless parsers

      6.times do
        tokens = Array.new(random.rand(1..6)) { |index| [TOKENS.sample(random: random), index] }
        (2..7).each do |depth|
          expected = run_with_depth(parsers.first, tokens, :pull, depth)
          outcomes[expected.first] += 1
          parsers.product(%i[pull located yyparse push], [[], [HOOKS]]).each do |parser, driver, extensions|
            actual = run_with_depth(parser, tokens, driver, depth, *extensions)
            assert_equal expected, actual, [driver, tokens, depth].inspect
          end
        end
      end
    end
    assert_operator outcomes[:limit], :>, 100
    assert_operator outcomes[:result], :>, 100
  end

  # The value of each token is its position, so an action can check the locations of the tokens that it reads.
  def test_locations_stay_with_their_values_after_recovery
    random = Random.new(3)
    checked = Hash.new(0)
    60.times do
      parsers = parsers(located_source(random))
      next unless parsers

      20.times do
        tokens = Array.new(random.rand(1..8)) { |index| [TOKENS.sample(random: random), index, index] }
        parsers.product(%i[pull push]).each do |parser_class, driver|
          recovered = false
          parser = parser_class.new
          parser.define_singleton_method(:on_error) { |*| recovered = true }
          parser.define_singleton_method(:check) do |values, places|
            checked[recovered] += 1
            raise "#{values} #{places}" unless values == places
          end
          begin
            send(driver, parser, tokens.dup)
          rescue Ibex::Runtime::ParseError
            next
          end
        end
      end
    end
    assert_operator checked[false], :>, 500
    assert_operator checked[true], :>, 500
  end

  private

  def compare(parsers, tokens)
    expected = run_parser(parsers.first, tokens, :pull)
    hooks = run_parser(parsers.first, tokens, :pull, HOOKS)
    parsers.product(%i[pull located yyparse push]).each do |parser, driver|
      assert_equal expected, run_parser(parser, tokens, driver), [driver, tokens].inspect
      next if driver == :located

      assert_equal hooks, run_parser(parser, tokens, driver, HOOKS), [driver, tokens].inspect
    end
    expected
  end

  def run_parser(parser_class, tokens, driver, *extensions)
    parser = parser_class.new
    parser.extend(*extensions) if extensions.any?
    [:result, send(driver, parser, tokens.dup), parser.notes]
  rescue Ibex::Runtime::ParseError
    [:failed, nil, parser.notes]
  end

  def run_with_depth(parser_class, tokens, driver, depth, *extensions)
    parser = parser_class.new
    parser.extend(*extensions) if extensions.any?
    parser.resource_limits = Ibex::Runtime::ResourceLimits.new(max_stack_depth: depth)
    [:result, send(driver, parser, tokens.dup)]
  rescue Ibex::Runtime::ResourceLimitError => e
    [:limit, e.resource, e.limit, e.observed, e.state]
  rescue Ibex::Runtime::ParseError
    [:failed]
  end

  def pull(parser, tokens)
    parser.define_singleton_method(:next_token) { tokens.shift || [false, nil] }
    parser.do_parse
  end

  def located(parser, tokens)
    pull(parser, tokens.each_with_index.map { |token, index| [*token, { line: 1, column: index + 1 }] })
  end

  def yyparse(parser, tokens)
    source = Object.new
    source.define_singleton_method(:each_token) { |&block| [*tokens, [false, nil]].each(&block) }
    parser.yyparse(source, :each_token)
  end

  def push(parser, tokens)
    tokens.each do |token|
      outcome = parser.push(*token)
      return outcome.last unless outcome == :need_more
    end
    parser.finish
  end

  def parsers(source)
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "drivers.y").parse).normalize
    automaton = Ibex::LALR::Builder.new(grammar).build
    return if Ibex::LALR::ReductionLoop.new(automaton).call

    %i[compact plain].map do |table|
      namespace = Module.new
      namespace.module_eval(Ibex::Codegen::Ruby.new(automaton, table: table).generate, "drivers.rb", 1)
      namespace.const_get(:Drivers)
    end
  end

  def located_source(random)
    rules = %w[s x y].map do |name|
      alternatives = Array.new(random.rand(2..3)) do
        items = Array.new(random.rand(0..4)) { %w[A B C A B error x y].sample(random: random) }
        slots = items.each_index.select { |index| items[index].match?(/[A-C]/) }
        values = slots.map { |index| "val[#{index}]" }.join(", ")
        "#{items.join(' ')} { check([#{values}], [#{slots.map { |index| "loc(#{index + 1})" }.join(', ')}]) }"
      end
      "#{name}: #{alternatives.uniq.join("\n | ")}\n"
    end
    "class Drivers\ntoken A B C\nrule\n#{rules.join}end\n---- inner\ndef on_error(*) = nil\n"
  end

  def source(random)
    rules = %w[s x y z].map do |name|
      alternatives = Array.new(random.rand(1..3)) do
        Array.new(random.rand(0..4)) do
          ["error", *%w[A B C].sample(3, random: random), *%w[s x y z].sample(3, random: random)].sample(random: random)
        end
      end
      "#{name}: #{alternatives.uniq.map { |items| "#{items.join(' ')} #{action(items, random)}" }.join("\n | ")}\n"
    end
    "class Drivers\ntoken A B C\nrule\n#{rules.join}end\n#{INNER}"
  end

  def action(items, random)
    reads = items.each_index.map { |index| "val[#{index}]" }.join(", ")
    ["", "{ result = [#{reads}] }", "{ note(:values, val); result = val.length }",
     "{ yyerrok; result = [:ok, val[0]] }", "{ val << 1; result = val }", "{ result = [_values.dup, val[-1]] }",
     "{ note(:expected, expected_tokens.sort) }",
     random.rand < 0.3 ? "{ yyaccept; result = :accepted }" : "{ a, b = val; result = [a, b] }",
     random.rand < 0.3 ? "{ yyerror; result = :raised }" : "{ result }"].sample(random: random)
  end
end
