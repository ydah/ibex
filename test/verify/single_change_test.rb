# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/verify"
require "json"

# A grammar has one automaton for each algorithm. So the loader or the verifier finds every change of one value.
class VerifySingleChangeTest < Minitest::Test
  GRAMMARS = [
    "class T\ntoken A B\nrule\ns: s A t | \nt: B | A B\nend\n",
    "class T\ntoken N\nprechigh\nleft '+'\npreclow\nrule\ne: e '+' e | N\nend\n"
  ].freeze

  %i[slr lalr ielr lr1].each do |algorithm|
    define_method(:"test_every_change_of_an_#{algorithm}_automaton_is_found") do
      GRAMMARS.each do |source|
        text = Ibex::IR::Serialize.dump(automaton(source, algorithm))
        original = JSON.parse(text)
        assert_equal :accepted, outcome(original)
        counts = Hash.new(0)
        changes(original) do |changed, path|
          result = outcome(changed)
          counts[result] += 1
          assert unread?(algorithm, original, path), [source, path].inspect if result == :accepted
        end
        assert_operator counts[:reported], :>, 100, counts.inspect
      end
    end
  end

  private

  # The verifier ignores the lookaheads of an item that an SLR state does not reduce, and the reason of a resolution.
  def unread?(algorithm, document, path)
    return true if path.include?("associativity")
    return false unless algorithm == :slr && path.include?("lookaheads")

    item = document.dig(*path.take(4))
    length = item["production"].negative? ? 1 : document.dig("grammar", "productions", item["production"], "rhs").length
    item["dot"] < length
  end

  def outcome(document)
    automaton = Ibex::IR::Validator.validate(JSON.generate(document))
    Ibex::Verify::Verifier.new(automaton, strict: true).verify.violations.empty? ? :accepted : :reported
  rescue Ibex::Error
    :rejected
  end

  def changes(document, &block)
    numbers = (-2..document.fetch("grammar").fetch("symbols").length).to_a
    each_value(document.fetch("states"), ["states"]) do |value, path|
      case value
      when Integer, nil then (numbers + [nil] - [value]).each { |other| replace(document, path, other, &block) }
      when Array then value.each_index { |index| remove(document, [*path, index], &block) }
      when Hash
        value.each_key { |key| remove(document, [*path, key], &block) }
        added_cells(document, path).each { |key, cell| replace(document, [*path, key], cell, &block) }
      end
    end
  end

  def replace(document, path, value)
    changed = JSON.parse(JSON.generate(document))
    changed.dig(*path[0...-1])[path.last] = value
    yield changed, path unless changed == document
  end

  def remove(document, path)
    changed = JSON.parse(JSON.generate(document))
    parent = changed.dig(*path[0...-1])
    parent.is_a?(Hash) ? parent.delete(path.last) : parent.delete_at(path.last)
    yield changed, path
  end

  def added_cells(document, path)
    grammar = document.fetch("grammar")
    symbols, productions = grammar.values_at("symbols", "productions").map { |part| part.each_index.to_a }
    states = document.fetch("states").each_index.to_a
    reductions = productions.map { |id| { "type" => "reduce", "production" => id } }
    return reductions.map { |action| ["default_action", action] } if path.length == 2

    cells = { "actions" => [{ "type" => "error" }, { "type" => "accept" }, *reductions,
                            *states.map { |id| { "type" => "shift", "state" => id } }],
              "gotos" => states, "transitions" => states }.fetch(path.last, [])
    (symbols.map(&:to_s) - document.dig(*path).keys).product(cells)
  end

  def each_value(value, path, &block)
    block.call(value, path)
    case value
    when Hash then value.each { |key, child| each_value(child, [*path, key], &block) }
    when Array then value.each_with_index { |child, index| each_value(child, [*path, index], &block) }
    end
  end

  def automaton(source, algorithm)
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "t.y").parse).normalize
    Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build
  end
end
