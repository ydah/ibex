# frozen_string_literal: true

require_relative "test_helper"

# A repair depends on what a grammar means and not on where its lines break or where its comments are.
class FixLayoutsTest < Minitest::Test
  DANGLING_ELSE = [
    "class P\nexpect 1\nrule\ns: IF s\n | IF s ELSE s\n | A\nend\n",
    "class P\n  expect  1  # one\nrule # rules\ns: IF s # é\n | IF s ELSE s /* x */\n | A\nend\n---- inner\nexpect 9\n",
    "class P expect 1 rule s: IF s | IF s ELSE s | A end\n",
    "class P\n/*\nrule\nexpect 7\n*/\nexpect 1\nrule\ns: IF\n s | IF s ELSE\n s | A ;\nend\n"
  ].freeze
  # The rule for a sign has no level, so only an override can give it the level of the operator.
  OVERRIDE = {
    "s: IF s { a\n } # c" => "s: IF s { a\n } = ELSE # c", "s: IF s" => "s: IF s = ELSE",
    "s:\n IF\n s" => "s:\n IF\n s = ELSE"
  }.freeze

  def test_the_layout_does_not_change_the_proposals
    expected = [["declare right precedence for IF and ELSE"], 7]
    DANGLING_ELSE.each do |source|
      report = fixer(source).run
      proposals = report.fetch(:proposals).map { |proposal| proposal.fetch(:description) }
      assert_equal expected, [proposals, report.fetch(:rejections).length], source
    end
  end

  def test_a_proposal_changes_only_the_declarations
    changes = DANGLING_ELSE.map { |source| proposed(source, "precedence_declaration") }
    level = "preclow\n  right IF ELSE\nprechigh\n"

    assert_equal DANGLING_ELSE[0].sub("expect 1\n", "expect 0\n#{level}"), changes[0]
    assert_equal DANGLING_ELSE[1].sub("1  # one\n", "0  # one\n#{level}"), changes[1]
    assert_equal DANGLING_ELSE[2].sub("1 ", "0 \n#{level}"), changes[2]
    assert_equal DANGLING_ELSE[3].sub("expect 1\n", "expect 0\n#{level}"), changes[3]
  end

  def test_an_override_goes_to_the_end_of_its_alternative
    OVERRIDE.each do |written, edited|
      ["\n | ", " | "].each do |separator|
        source = "class P\npragma extended\nprechigh\n right ELSE\npreclow\nrule\n" \
                 "#{written}#{"\n" if written.end_with?('c')}#{separator}IF s ELSE s | A\nend\n"
        assert_equal "expect 0\nrule".then { |text| source.sub("rule", text) }.sub(written, edited),
                     proposed(source, "precedence_override"), source
      end
    end
  end

  def test_edits_keep_the_rest_of_the_source
    source = "class P\n%expect-rr 3 # é\npreclow # low\n # note\n left A\nprechigh\n" \
             "/* é */ rule s: x | ( A | B ) = A | ;\nend\n"
    edits = Ibex::Fix::SourceEdits.new(source, extended: true)

    assert_equal source.sub("3", "12"), edits.expect(12, reduce_reduce: true)
    assert_equal source.sub("rule", "\nexpect 2\nrule"), edits.expect(2, reduce_reduce: false)
    assert_equal source.sub(" left", " right B\n left"), edits.insert_lowest_level(" right B\n")
    assert_equal source.sub(") = A", ") = A = B"), edits.append_to_alternative({ line: 7, column: 21 }, "= B")
    assert_equal source.sub("| ;", "| = B ;"), edits.append_to_alternative({ line: 7, column: 37 }, "= B")
    assert_nil edits.append_to_alternative({ line: 7, column: 22 }, "= B")
    assert_nil edits.inline("x")
  end

  def test_edits_of_small_sources
    edits = Ibex::Fix::SourceEdits.new("class P prechigh left A preclow rule a: b c; b: A\nend", extended: false)

    assert_equal "class P prechigh left A \nleft B\npreclow rule a: b c; b: A\nend",
                 edits.insert_lowest_level("left B\n")
    assert_equal "class P prechigh left A preclow rule a: b c; %inline b: A\nend", edits.inline("b")
    error = assert_raises(Ibex::Error) { Ibex::Fix::SourceEdits.new("class P", extended: false).insert_before_rule("") }
    assert_equal "(fix):1:1: source has no rule section", error.message
  end

  def test_every_candidate_for_conflicts_that_have_no_safe_repair
    prefix = "class P\npragma extended\ntoken M N X Y Z\n"
    sources = {
      "%expect-rr 2\nrule\ns: x X\n | y X Y\n | M v X\n | M w X\nx: Z\ny: Z\nv: Z\nw: Z\nend\n" =>
        ["%expect-rr 2", [["inline nonterminal x", "conflict_count_did_not_decrease"]]],
      "expect 2\nrule\ns: opt X Y\n | X Z\n | N opt X Y\n | N X Z\nopt:\n | M\nend\n" =>
        ["expect 2", [*["left", "right", "nonassoc", "%precedence"].map do |associativity|
          ["declare #{associativity} precedence for X", "target_conflict_remains"]
        end, ["override production 4 precedence with X", "target_conflict_remains"],
                      ["inline nonterminal opt", "bounded_language_or_tree_difference"]]]
    }
    algorithms = %w[ielr lr1].map { |name| ["construct with #{name}", "target_conflict_remains"] }
    sources.each do |source, (declaration, expected)|
      report = fixer(prefix + source.sub(/\d/, "1")).run
      rejections = report.fetch(:rejections).map { |entry| entry.values_at(:description, :reason) }

      assert_empty report.fetch(:proposals)
      assert_equal (expected + algorithms).sort, rejections.sort
      assert_includes report.fetch(:advice).first.fetch(:unified_diff), "+#{declaration}\n"
    end
  end

  private

  def proposed(source, category)
    subject = fixer(source)
    proposal = subject.run.fetch(:proposals).find { |entry| entry.fetch(:category) == category }
    subject.sources.fetch(proposal.fetch(:id))
  end

  def fixer(source)
    ast = Ibex::Frontend::Parser.new(source, file: "g.y").parse
    grammar = Ibex::Normalizer.new(ast).normalize
    automaton = Ibex::LALR::Builder.new(grammar).build
    Ibex::Fix.new(source, file: "g.y", grammar: grammar, automaton: automaton, algorithm: :lalr, mode: :default,
                          equiv_samples: 20)
  end
end
