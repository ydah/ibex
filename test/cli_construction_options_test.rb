# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "tmpdir"

# The options of the command line build the same automaton as the options of the builder.
class CLIConstructionOptionsTest < Minitest::Test
  # LALR merges the states after C of `x` and `y`.
  MERGED = <<~GRAMMAR
    class P
    pragma extended
    start s t
    rule
      s: D x D | E y D | D y E | E x E
      t: x
      x: C
      y: C
    end
  GRAMMAR
  # HIGH reduces `head` before it can shift B, so no input reaches the states after `A B`.
  UNREACHABLE = <<~GRAMMAR
    class P
    prechigh
      nonassoc HIGH
      nonassoc B
    preclow
    rule
      s: head | head B tail | C s | s D
      head: A =HIGH | A B C
      tail: C | C tail
    end
  GRAMMAR

  def test_construction_options_give_the_automaton_of_the_builder
    assert_same_automata(
      MERGED,
      [] => {},
      ["--algorithm=slr"] => { algorithm: :slr },
      ["--algorithm=lr1"] => { algorithm: :lr1 },
      ["--algorithm=ielr"] => { algorithm: :ielr },
      ["--algorithm=ielr", "--ielr-strategy=direct"] => { algorithm: :ielr, ielr_strategy: :direct },
      ["--entry-isolation"] => { entry_isolation: true }
    )
    assert_same_automata(
      UNREACHABLE,
      ["--algorithm=ielr"] => { algorithm: :ielr },
      ["--algorithm=ielr", "--remove-unreachable"] => { algorithm: :ielr, remove_unreachable: true }
    )
  end

  private

  def assert_same_automata(source, options)
    documents = Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        File.write("g.y", source)
        grammar = Ibex::Normalizer.new(Ibex::Frontend::Resolver.new("g.y").resolve).normalize
        options.map do |arguments, settings|
          expected = Ibex::IR::Serialize.dump(Ibex::LALR::Builder.new(grammar, **settings).build)
          assert_equal expected.strip, emit(*arguments).strip, arguments.inspect
          expected
        end
      end
    end
    assert_equal documents.uniq.length, documents.length, "each option changes the automaton"
  end

  def emit(*arguments)
    output = StringIO.new
    errors = StringIO.new
    status = Ibex::CLI.start([*arguments, "--emit=automaton-ir", "g.y"], stdout: output, stderr: errors)
    assert_equal 0, status, errors.string
    output.string
  end
end
