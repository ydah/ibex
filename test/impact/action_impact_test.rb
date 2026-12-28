# frozen_string_literal: true

require_relative "../test_helper"

class ImpactActionImpactTest < Minitest::Test
  def test_rhs_changes_are_reported_without_inspecting_action_source
    before = normalize("class P\ntoken A B\nrule\nstart: A { raise 'before action' }\nend\n")
    after = normalize("class P\ntoken A B\nrule\nstart: A B { raise 'after action' }\nend\n")

    findings = Ibex::Impact::ActionImpact.new(before, after, affected_names: ["start"]).to_a

    assert_equal 1, findings.length
    assert_equal "medium", findings.fetch(0).fetch(:severity)
    assert_equal "rhs_length_changed", findings.fetch(0).fetch(:reason)
  end

  def test_inserting_an_alternative_does_not_realign_existing_actions
    before = normalize(<<~GRAMMAR)
      class P
      token A B C
      rule
      start: A B { result = val[0] } | C { result = val[0] }
      end
    GRAMMAR
    after = normalize(<<~GRAMMAR)
      class P
      token A B C
      rule
      start: A { result = val[0] } | A B { result = val[0] } | C { result = val[0] }
      end
    GRAMMAR

    assert_empty Ibex::Impact::ActionImpact.new(before, after, affected_names: ["start"]).to_a
  end

  def test_changed_numbers_of_values
    changes = {
      "x: A C { a } | B { b }" => {
        "\n\nx: A B C { a } | B { b }" => { "x -> A B C" => [2, 3] },
        "\n\nx: B { b } | A B C { z }" => { "x -> A B C" => [2, 3] },
        "\n\nx: C { c } | A B C { a } | B { b }" => { "x -> A B C" => [2, 3] },
        "\n\nx: A C C { z } | A B C { y } | B { b }" => {},
        "x: A B C | B { b }" => {},
        "x: A B { a } | B { b }" => {},
        "x: A B C { z } | B { b } | C { c }" => { "x -> A B C" => [2, 3] },
        "x: A C { a } = B | B { b }" => {}
      },
      "x: { a }" => { "x: A { a }" => { "x -> A" => [0, 1] } },
      "x: A B { a } C { b } A { c }" => {
        "x: A { a } B C { b } A { c }" => { "$inline_1 -> " => [2, 1] },
        "x: A B { a } C A { c }" => { "x -> A B $inline_1 C A" => [6, 5] },
        "x: A B C { b } A { c }" => { "x -> A B C $inline_1 A" => [6, 5], "$inline_1 -> " => [4, 3] }
      }
    }
    changes.each do |before, afters|
      afters.each do |after, expected|
        findings = Ibex::Impact::ActionImpact.new(*[before, after].map { |rules| rule_grammar(rules) }).to_a
        actual = findings.to_h do |item|
          [item.fetch(:production), item.fetch(:context_length).values_at(:before, :after)]
        end

        assert_equal expected, actual, "#{before} => #{after}"
        assert_equal actual.length, findings.length
      end
    end
  end

  def test_only_the_named_rules_are_compared
    before, after = ["A", "A A"].map { |rhs| rule_grammar("x: y { a }\ny: #{rhs} { b }\nz: #{rhs} { c }") }
    { nil => ["y -> A A", "z -> A A"], ["z"] => ["z -> A A"], ["x"] => [], %w[y missing] => ["y -> A A"] }
      .each do |names, expected|
      findings = Ibex::Impact::ActionImpact.new(before, after, affected_names: names).to_a
      assert_equal(expected, findings.map { |finding| finding.fetch(:production) })
    end
  end

  def test_the_position_of_the_changed_action_is_reported
    findings = Ibex::Impact::ActionImpact.new(rule_grammar("x: A { a }"), rule_grammar("x: A\n B { a }")).to_a

    assert_equal [5, 4], findings.fetch(0).fetch(:loc).values_at(:line, :column)
  end

  private

  def rule_grammar(rules) = normalize("class P\ntoken A B C\nrule\n#{rules}\nend\n")

  def normalize(source)
    ast = Ibex::Frontend::Parser.new(source, file: "impact-action.y").parse
    Ibex::Normalizer.new(ast).normalize
  end
end
