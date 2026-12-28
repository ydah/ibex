# frozen_string_literal: true

require_relative "../test_helper"

# Changes one value so that the document still has the right shape but refers to the wrong thing.
class IRValidatorReferencesTest < Minitest::Test
  SOURCE = <<~GRAMMAR
    class P
    pragma extended
    token A B
    start s t
    %param first
    %param second
    %printer A { value }
    %test accept "a"
    %test reject "a"
    %recover sync: A B
    %on_error_reduce s
    rule
    s: A:left t:right { left } | both
    t: B
    both: pair { val[0] }
    %inline pair: A B { val[1] }
    end
  GRAMMAR

  CHANGES = {
    %w[start] => { "nope" => ".start references missing symbol", "A" => ".start must reference a nonterminal",
                   "t" => ".starts[0] must equal start" },
    %w[mode] => { "default" => ".mode must be extended for" },
    ["starts", 1] => { "s" => ".starts[1] duplicates start symbol", "nope" => ".starts[1] references missing symbol",
                       "A" => ".starts[1] must reference a nonterminal" },
    %w[starts] => { ["s"] => ".starts must contain at least two start symbols" },
    ["params", 1, "name"] => { "first" => ".params[1].name duplicates parameter",
                               "end" => ".params[1].name must not be a Ruby keyword",
                               "One" => ".params[1].name must be a Ruby local identifier" },
    ["printers", 0, "symbol"] => { "nope" => ".printers[0].symbol references missing symbol" },
    ["tests", 1, "expectation"] => { "accept" => ".tests[1] duplicates grammar test" },
    ["symbols", 0, "name"] => { "end" => ".symbols[0] must be reserved terminal \"$eof\"" },
    ["symbols", 1, "reserved"] => { false => ".symbols[1] must be reserved terminal \"error\"" },
    ["symbols", 2, "id"] => { 3 => ".symbols[2].id must equal its array index 2" },
    ["symbols", 2, "name"] => { "error" => ".symbols[2].name duplicates symbol" },
    %w[recovery sync_tokens] => { %w[A A] => ".recovery.sync_tokens[1] duplicates symbol",
                                  %w[s] => ".recovery.sync_tokens[0] must reference a terminal",
                                  %w[nope] => ".recovery.sync_tokens[0] references missing symbol",
                                  %w[error] => ".recovery.sync_tokens[0] must not reference the synthetic error" },
    %w[recovery on_error_reduce] => { [["A"]] => ".recovery.on_error_reduce[0][0] must reference a nonterminal",
                                      [%w[s], %w[s]] => ".recovery.on_error_reduce[1][0] duplicates symbol",
                                      [[]] => ".recovery.on_error_reduce[0] must not be empty" },
    %w[recovery] => { { "sync_tokens" => [], "on_error_reduce" => [] } =>
                        ".recovery must declare at least one recovery policy" },
    ["productions", 0, "id"] => { 1 => ".productions[0].id must equal its array index 0" },
    ["productions", 0, "lhs"] => { 2 => ".productions[0].lhs must reference a nonterminal",
                                   99 => ".productions[0].lhs references missing symbol id 99" },
    ["productions", 0, "rhs", 0] => { 99 => ".productions[0].rhs[0] references missing symbol id 99" },
    ["productions", 0, "prec_override"] => { 99 => ".productions[0].prec_override references missing symbol id 99" },
    ["productions", 0, "action", "named_refs", 1, "name"] =>
      { "left" => ".productions[0].action.named_refs[1].name duplicates named reference" },
    ["productions", 0, "action", "named_refs", 1, "index"] =>
      { 2 => ".productions[0].action.named_refs[1].index must be less than the action context length 2" }
  }.freeze

  PLAN_CHANGES = {
    %w[physical] => { 1 => ".physical must equal production RHS length 2" },
    %w[steps] => { [] => ".steps must not be empty" },
    ["steps", 0, "kind"] => { "rule" => ".steps[0].kind must match the corresponding fragment" },
    ["steps", 0, "rule"] => { nil => ".steps[0].rule must name an inline rule", "" => ".steps[0].rule must name an" },
    ["steps", 0, "inputs", 1] => { 2 => ".steps[0].inputs[1] must reference an available slot below 2" },
    ["steps", 1, "inputs", 0] => { 3 => ".steps[1].inputs[0] must reference an available slot below 3" },
    ["steps", 0, "lookahead"] => { 2 => ".steps[0].lookahead must reference a physical slot below 2", 1 => nil }
  }.freeze

  SHAPES = {
    %w[expect_rr] => { -1 => ".expect_rr must be greater than or equal to 0" },
    ["starts", 1] => { "" => ".starts[1] must not be empty" },
    %w[options error_on_expect_mismatch] => {
      true => nil, false => ".options.error_on_expect_mismatch must be true"
    },
    ["symbols", 2, "kind"] => { "rule" => ".symbols[2].kind must be one of terminal, nonterminal" },
    ["productions", 0, "rhs", 0] => { -1 => ".productions[0].rhs[0] must be greater than or equal to 0" },
    ["productions", 0, "action", "composition"] => {
      { "strategy" => "sequence", "fragments" => [] } =>
        ".productions[0].action.composition.fragments must not be empty",
      { "strategy" => "sequence", "fragments" => [{ "kind" => "rules", "source" => nil }] } =>
        ".productions[0].action.composition.fragments[0].kind must be one of rule, inline",
      { "strategy" => "sequence", "fragments" => [{ "kind" => "inline", "source" => nil }] } => nil
    },
    %w[source_provenance] => {
      { "file" => nil, "root" => nil, "byte_span" => { "start" => 3, "end" => 3 } } => nil,
      { "file" => nil, "root" => nil, "byte_span" => { "start" => 3, "end" => 2 } } =>
        ".source_provenance.byte_span.end must be greater than or equal to start",
      { "file" => nil, "root" => nil, "byte_span" => { "start" => -1, "end" => 2 } } =>
        ".source_provenance.byte_span.start must be greater than or equal to 0"
    },
    %w[parser_contract algorithm] => {
      { "value" => "glr", "explicit" => true, "loc" => nil } => ".parser_contract.algorithm.value must be one of slr,"
    }
  }.freeze

  AUTOMATON = "class P\nexpect 1\nrule\ns: s A s | N | x | y\nx: N N\ny: N N\nend\n"
  AUTOMATON_CHANGES = {
    %w[states] => { [] => ".states must contain at least one state" },
    %w[grammar_digest] => { "sha256:0" => ".grammar_digest must be a sha256 digest" },
    ["states", 0, "transitions"] => { { "nope" => 1 } => ".states[0].transitions.nope references missing symbol",
                                      { "s" => 99 } => ".states[0].transitions.s references missing state id 99",
                                      { "s" => -1 } => ".states[0].transitions.s must be greater than or equal to 0" },
    ["states", 0, "actions"] => {
      { "s" => { "type" => "error" } } => ".states[0].actions.s must reference a terminal",
      { "A" => { "type" => "go" } } => ".states[0].actions.A.type must be one of",
      { "A" => { "type" => "shift", "state" => 99 } } => ".states[0].actions.A.state references missing state id 99",
      { "A" => { "type" => "reduce", "production" => 99 } } =>
        ".states[0].actions.A.production references missing production id 99"
    },
    ["states", 0, "gotos"] => { { "A" => 1 } => ".states[0].gotos.A must reference a nonterminal" },
    ["states", 0, "items", 0, "dot"] => {
      1 => nil, 2 => ".states[0].items[0].dot must not exceed 1 for the augmented production"
    },
    ["states", 0, "items", 0, "lookaheads"] => {
      [1] => ".states[0].items[0].lookaheads[0] must be a string",
      ["s"] => ".states[0].items[0].lookaheads[0] must reference a terminal"
    },
    %w[conflict_summary sr] => { nil => ".conflict_summary.sr must be an integer",
                                 2 => ".conflict_summary.sr must equal the 1 recorded shift/reduce conflicts" },
    %w[conflict_summary rr] => { 0 => ".conflict_summary.rr must equal the 2 recorded reduce/reduce conflicts" },
    %w[conflict_summary expectation_met] => { 1 => ".conflict_summary.expectation_met must be a boolean",
                                              false => ".conflict_summary.expectation_met must be true" },
    %w[conflict_summary expected_sr] => { 2 => ".conflict_summary.expected_sr must equal embedded grammar expect 1" }
  }.freeze

  def test_each_reference_is_checked
    assert_changes([], CHANGES)
    assert_changes([], SHAPES)
  end

  def test_each_part_of_an_automaton_is_checked
    @document = automaton
    assert_changes([], AUTOMATON_CHANGES)
  end

  def test_each_extension_requires_the_extended_mode
    { "%test accept \"a\"" => "for grammar tests", "start s t" => "for multiple start symbols",
      "%recover sync: A" => "for recovery declarations" }.each do |declaration, message|
      @document = dump(grammar("class P\npragma extended\n#{declaration}\nrule\ns: A\nt: A\nend\n"))
      assert_changes([], { %w[mode] => { "default" => ".mode must be extended #{message}" } })
    end
  end

  def test_the_reserved_symbols_are_required
    @document = dump(grammar("class P\nrule\ns: A\nend\n"))
    assert_changes([], { %w[symbols] => { [] => ".symbols must contain reserved symbol \"$eof\" at id 0" } })
  end

  def test_each_field_of_a_node_is_checked
    @document = dump(grammar("class P\npragma extended\nrule\ns: A B @node Pair(left, right)\nend\n"))
    assert_changes(["productions", 0, "node"],
                   ["fields", 1] => { "left" => ".fields[1] duplicates field \"left\"", "other" => nil,
                                      "end" => ".fields[1] must be a Ruby local identifier" },
                   ["name"] => { "pair" => ".name must be a Ruby constant identifier" },
                   ["fields"] => { ["left"] => ".fields must contain 2 entries" })
  end

  def test_each_step_of_a_composed_action_is_checked
    index = document["productions"].index { |production| production.dig("action", "composition", "plan") }

    assert_changes(["productions", index, "action", "composition", "plan"], PLAN_CHANGES)
  end

  private

  def assert_changes(prefix, changes)
    place = prefix.map { |key| key.is_a?(Integer) ? "[#{key}]" : ".#{key}" }.join
    changes.each do |path, values|
      values.each do |value, message|
        found = error_of([*prefix, *path], value)
        next assert_nil(found, path.inspect) unless message

        assert_equal "(ir):1:1: $#{place}#{message}", found.to_s[0, 11 + place.length + message.length], path.inspect
      end
    end
  end

  def error_of(path, value)
    changed = document
    path[0...-1].reduce(changed) { |node, key| node.fetch(key) }[path.last] = value
    Ibex::IR::Validator.validate(JSON.generate(changed))
    nil
  rescue Ibex::Error => e
    e.message
  end

  def document = JSON.parse(@document ||= dump(grammar(SOURCE)))

  def dump(value) = Ibex::IR::Serialize.dump(value)

  def grammar(source) = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "g.y").parse).normalize

  def automaton = dump(Ibex::LALR::Builder.new(grammar(AUTOMATON)).build)
end
