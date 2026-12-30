# frozen_string_literal: true

require_relative "../test_helper"

# rubocop:disable Metrics/ClassLength -- cases cover one normalization boundary.
class NormalizerTest < Minitest::Test
  def normalize(source, mode: :default)
    ast = Ibex::Frontend::Parser.new(source, file: "normalize.y", mode: mode).parse
    Ibex::Normalizer.new(ast, mode: mode).normalize
  end

  def test_reserves_symbols_and_round_trips_stably
    grammar = normalize("class P\ntoken INT\nrule\nstart: INT\nend\n")
    assert_equal Ibex::IR::SCHEMA_VERSION, grammar.schema_version
    assert_equal :default, grammar.mode
    assert_equal({ file: "normalize.y", root: nil, byte_span: nil }, grammar.source_provenance)
    assert_equal ["$eof", "error"], grammar.symbols.first(2).map(&:name)
    assert_equal [0, 1], grammar.symbols.first(2).map(&:id)

    dumped = Ibex::IR::Serialize.dump(grammar)
    assert_equal dumped, Ibex::IR::Serialize.dump(Ibex::IR::Serialize.load(dumped))
    assert_raises(FrozenError) { grammar.options[:result_var] = false }
    assert_nil grammar.symbol_by_id(10_000)
  end

  def test_extended_mode_round_trips_as_optional_current_metadata
    grammar = normalize("class P\nrule\nstart: TOKEN\nend\n", mode: :extended)
    dumped = Ibex::IR::Serialize.dump(grammar)

    assert_equal :extended, grammar.mode
    assert_includes dumped, '"mode": "extended"'
    assert_equal :extended, Ibex::IR::Serialize.load(dumped).mode

    compatible = Ibex::IR::Serialize.dump(normalize("class P\nrule\nstart: TOKEN\nend\n"))
    refute_includes compatible, '"mode"'
  end

  def test_extended_pragma_sets_the_normalized_mode
    grammar = normalize("class P\npragma extended\nrule\nstart: TOKEN\nend\n")

    assert_equal :extended, grammar.mode
  end

  def test_cst_pragma_round_trips_as_optional_current_metadata
    grammar = normalize("class P\npragma cst\nrule\nstart: TOKEN\nend\n")
    dumped = Ibex::IR::Serialize.dump(grammar)
    loaded = Ibex::IR::Validator.validate(dumped)

    assert_equal :extended, grammar.mode
    assert_equal true, grammar.options.fetch(:cst)
    assert_equal true, loaded.options.fetch(:cst)
    assert_includes dumped, '"cst": true'
    refute_includes Ibex::IR::Serialize.dump(normalize("class P\nrule\nstart: TOKEN\nend\n")), '"cst"'
  end

  def test_multiple_start_symbols_round_trip_as_optional_current_metadata
    grammar = normalize(<<~GRAMMAR, mode: :extended)
      class P
      pragma extended
      start program expression
      rule
      program: PROGRAM
      expression: EXPRESSION
      end
    GRAMMAR
    dumped = Ibex::IR::Serialize.dump(grammar)

    assert_equal "program", grammar.start
    assert_equal %w[program expression], grammar.starts
    assert_equal grammar.starts, Ibex::IR::Serialize.load(dumped).starts
    assert_includes dumped, '"starts"'
    refute(grammar.warnings.any? { |warning| warning[:type] == :unreachable_nonterminal })
  end

  def test_desugars_inline_actions_with_stack_context
    grammar = normalize(<<~GRAMMAR)
      class P
      rule
      start: A { result = val[0] } B { result = val[0] + val[2] }
      end
    GRAMMAR
    inline = grammar.productions.find { |production| production.origin[:kind] == :inline_action }
    user = grammar.productions.find { |production| production.origin[:kind] == :user }
    assert_equal 1, inline.action.context_length
    assert_equal 3, user.rhs.length
    assert grammar.symbol_by_id(user.rhs[1]).name.start_with?("$inline_")
  end

  def test_desugars_extended_items_and_records_named_references
    grammar = normalize(<<~GRAMMAR, mode: :extended)
      class P
      token ITEM ','
      rule
      list: ITEM:first ITEM? ITEM* ITEM+ separated_list(ITEM, ',') { result = first }
      end
    GRAMMAR
    user = grammar.productions.last
    assert_equal [{ name: "first", index: 0 }], user.action.named_refs
    origins = grammar.productions.map { |production| production.origin[:kind] }
    assert_includes origins, :optional_expansion
    assert_includes origins, :star_expansion
    assert_includes origins, :plus_expansion
    assert_includes origins, :separated_list_expansion
    expressions = grammar.productions.filter_map { |production| production.origin[:expression] }
    assert_includes expressions, "ITEM?"
    assert_includes expressions, "ITEM*"
    assert_includes expressions, "ITEM+"
    assert_includes expressions, "separated_list(ITEM, ',')"
  end

  def test_desugars_nested_grouped_ebnf
    grammar = normalize("class P\nrule\nstart: ((A B) | C)+\nend\n", mode: :extended)
    origins = grammar.productions.map { |production| production.origin[:kind] }
    assert_operator origins.count(:group_expansion), :>=, 3
    assert_includes origins, :plus_expansion
    expressions = grammar.productions.filter_map { |production| production.origin[:expression] }
    assert_includes expressions, "((A B) | C)+"
    assert_includes expressions, "(A B)"
  end

  def test_rejects_named_references_hidden_inside_groups
    error = assert_raises(Ibex::Error) do
      normalize("class P\nrule\nstart: ((A:name B) | C)+\nend\n", mode: :extended)
    end
    assert_match(/named references inside EBNF groups are not supported/, error.message)
  end

  def test_options_precedence_conversions_and_user_code
    grammar = normalize(<<~GRAMMAR)
      class P
      token INT PLUS
      preclow
      left PLUS
      right UMINUS
      prechigh
      options no_result_var no_omit_action_call
      expect 2
      convert
      INT '"Number"'
      end
      rule
      start: INT = UMINUS
      end
      ---- header
      HEADER
      ---- header
      MORE
    GRAMMAR
    assert_equal({ result_var: false, omit_action_call: false }, grammar.options)
    assert_equal 2, grammar.expect
    assert_equal({ associativity: :left, level: 1 }, grammar.symbol("PLUS").precedence)
    assert_equal({ associativity: :right, level: 2 }, grammar.symbol("UMINUS").precedence)
    assert_equal "\"Number\"", grammar.conversions["INT"]
    assert_equal "HEADER\nMORE\n", grammar.user_code["header"]
  end

  def test_constructor_parameters_round_trip_as_optional_current_metadata
    grammar = normalize(<<~GRAMMAR, mode: :extended)
      class P
      pragma extended
      %param context "Hash[Symbol, Integer]"
      %param lexer
      rule
      start: TOKEN
      end
    GRAMMAR

    expected = [
      { name: "context", semantic_type: "Hash[Symbol, Integer]" },
      { name: "lexer", semantic_type: nil }
    ]
    assert_equal expected, grammar.parser_parameters
    dumped = Ibex::IR::Serialize.dump(grammar)
    assert_equal expected, Ibex::IR::Serialize.load(dumped).parser_parameters
    assert_includes dumped, '"params"'

    plain = normalize("class P\nrule\nstart: TOKEN\nend\n")
    refute_includes Ibex::IR::Serialize.dump(plain), '"params"'
  end

  def test_value_printers_round_trip_as_optional_current_metadata
    grammar = normalize(<<~'GRAMMAR', mode: :extended)
      class P
      pragma extended
      %printer TOKEN { "token=#{value}" }
      %printer start { value.inspect }
      rule
      start: TOKEN
      end
    GRAMMAR

    assert_equal(
      %w[TOKEN start],
      grammar.value_printers.map { |printer| printer[:symbol] }
    )
    dumped = Ibex::IR::Serialize.dump(grammar)
    assert_equal grammar.value_printers, Ibex::IR::Serialize.load(dumped).value_printers
    assert_includes dumped, '"printers"'

    plain = normalize("class P\nrule\nstart: TOKEN\nend\n")
    refute_includes Ibex::IR::Serialize.dump(plain), '"printers"'
  end

  def test_recovery_policy_round_trips_as_optional_current_metadata
    grammar = normalize(<<~GRAMMAR, mode: :extended)
      class P
      pragma extended
      %recover sync: ';' NUM
      %on_error_reduce expression
      %on_error_reduce statement
      rule
      statement: expression ';'
      expression: NUM
      end
    GRAMMAR
    expected = {
      sync_tokens: ["';'", "NUM"],
      on_error_reduce: [%w[expression], %w[statement]]
    }

    assert_equal expected, grammar.recovery
    dumped = Ibex::IR::Serialize.dump(grammar)
    assert_equal expected, Ibex::IR::Serialize.load(dumped).recovery
    assert_includes dumped, '"recovery"'

    plain = normalize("class P\nrule\nstart: TOKEN\nend\n")
    assert_equal({ sync_tokens: [], on_error_reduce: [] }, plain.recovery)
    refute_includes Ibex::IR::Serialize.dump(plain), '"recovery"'
  end

  def test_grammar_tests_round_trip_as_optional_current_metadata
    grammar = normalize(<<~GRAMMAR)
      class P
      pragma extended
      %test accept "ok"
      %test reject "bad"
      rule
      start: TOKEN
      end
    GRAMMAR

    assert_equal(
      [[:accept, "ok"], [:reject, "bad"]],
      grammar.grammar_tests.map { |test| [test[:expectation], test[:source]] }
    )
    dumped = Ibex::IR::Serialize.dump(grammar)
    assert_equal grammar.grammar_tests, Ibex::IR::Serialize.load(dumped).grammar_tests
    assert_includes dumped, '"tests"'

    plain = normalize("class P\nrule\nstart: TOKEN\nend\n")
    assert_empty plain.grammar_tests
    refute_includes Ibex::IR::Serialize.dump(plain), '"tests"'
  end

  def test_rejects_duplicate_grammar_tests
    error = assert_raises(Ibex::Error) do
      normalize(<<~GRAMMAR)
        class P
        pragma extended
        %test accept "same"
        %test accept "same"
        rule
        start: TOKEN
        end
      GRAMMAR
    end

    assert_includes error.message, "duplicate %test accept source"
  end

  def test_rejects_missing_sync_tokens
    missing = <<~GRAMMAR
      class P
      pragma extended
      %recover sync: MISSING
      rule
      start: TOKEN
      end
    GRAMMAR
    error = assert_raises(Ibex::Error) { normalize(missing) }
    assert_includes error.message, "%recover sync references nonterminal or missing token MISSING"
  end

  def test_rejects_terminal_on_error_reduction_symbols
    terminal = <<~GRAMMAR
      class P
      pragma extended
      %on_error_reduce TOKEN
      rule
      start: TOKEN
      end
    GRAMMAR
    error = assert_raises(Ibex::Error) { normalize(terminal) }
    assert_includes error.message, "%on_error_reduce references terminal or missing nonterminal TOKEN"
  end

  def test_rejects_duplicate_on_error_reduction_symbols
    duplicate = <<~GRAMMAR
      class P
      pragma extended
      %on_error_reduce expression
      %on_error_reduce expression
      rule
      start: expression
      expression: TOKEN
      end
    GRAMMAR
    error = assert_raises(Ibex::Error) { normalize(duplicate) }
    assert_includes error.message, "duplicate %on_error_reduce symbol expression"
  end

  def test_rejects_duplicate_or_missing_value_printer_symbols
    duplicate = <<~GRAMMAR
      class P
      pragma extended
      %printer TOKEN { value }
      %printer TOKEN { value.inspect }
      rule
      start: TOKEN
      end
    GRAMMAR
    error = assert_raises(Ibex::Error) { normalize(duplicate) }
    assert_includes error.message, "duplicate %printer declaration for TOKEN"

    missing = "class P\npragma extended\n%printer MISSING { value }\nrule\nstart: TOKEN\nend\n"
    error = assert_raises(Ibex::Error) { normalize(missing) }
    assert_includes error.message, "%printer references missing symbol MISSING"
  end

  def test_rejects_duplicate_or_keyword_constructor_parameters
    duplicate = <<~GRAMMAR
      class P
      pragma extended
      %param context
      %param context
      rule
      start: TOKEN
      end
    GRAMMAR
    error = assert_raises(Ibex::Error) { normalize(duplicate) }
    assert_includes error.message, "duplicate %param declaration for context"

    keyword = "class P\npragma extended\n%param class\nrule\nstart: TOKEN\nend\n"
    error = assert_raises(Ibex::Error) { normalize(keyword) }
    assert_includes error.message, '%param name "class" is a Ruby keyword'

    constant = "class P\npragma extended\n%param Context\nrule\nstart: TOKEN\nend\n"
    error = assert_raises(Ibex::Error) { normalize(constant) }
    assert_includes error.message, '%param name "Context" must be a Ruby local identifier'
  end

  def test_preserves_each_user_code_chunk_location_through_ir
    grammar = normalize(<<~GRAMMAR)
      class P
      rule
      start: TOKEN
      end
      ---- header
      HEADER
      ---- header
      MORE
    GRAMMAR
    chunks = grammar.user_code_chunks["header"]
    assert_equal %W[HEADER\n MORE\n], chunks.map(&:code)
    chunk_lines = chunks.map { |chunk| chunk.location[:line] }
    assert_equal [6, 8], chunk_lines

    dumped = Ibex::IR::Serialize.dump(grammar)
    loaded = Ibex::IR::Serialize.load(dumped)
    assert_equal dumped, Ibex::IR::Serialize.dump(loaded)
    loaded_lines = loaded.user_code_chunks["header"].map { |chunk| chunk.location[:line] }
    assert_equal [6, 8], loaded_lines
  end

  def test_loads_current_grammar_without_user_code_chunks
    grammar = normalize("class P\nrule\nstart: TOKEN\nend\n")
    data = JSON.parse(Ibex::IR::Serialize.dump(grammar))
    data.delete("user_code_chunks")

    loaded = Ibex::IR::Serialize.load(JSON.generate(data))

    assert_empty loaded.user_code_chunks
    refute_includes Ibex::IR::Serialize.dump(loaded), "user_code_chunks"
  end

  def test_rejects_misplaced_names_on_groups_and_lists
    {
      "((A | B):x)" => /named references inside EBNF groups are not supported/,
      "(separated_list(A, B):x)" => /named references inside EBNF groups are not supported/,
      "wrap((A | B):x)" => /named references are not allowed in parameter arguments/,
      "wrap(separated_list(A, B):x)" => /named references are not allowed in parameter arguments/,
      "separated_list(A:x, B):y" => /separated list already has the name y/,
      "(A | B):x A:x" => /duplicate named reference x/,
      "(A | B):val" => /reserved named reference val/
    }.each do |item, message|
      error = assert_raises(Ibex::Error, item) do
        normalize("class P\nrule\nstart: #{item}\nwrap(X): X\nend\n", mode: :extended)
      end
      assert_match(message, error.message)
    end
  end

  def test_suggests_a_similar_name_for_an_undefined_one
    {
      "rule\nstart: exprs\nexpr: X" => "3:8: undefined nonterminal exprs; did you mean expr?",
      "start expresion\nrule\nexpression: X" => "2:1: undefined start symbol expresion; did you mean expression?",
      "prechigh\nleft UMINUS\npreclow\nrule\nstart: X = UMINS" =>
        "6:8: undefined precedence symbol UMINS; did you mean UMINUS?",
      "options no_reslt_var\nrule\nstart: X" => "2:1: unknown option no_reslt_var; did you mean no_result_var?",
      "pragma extended\nrule\nstart: separated_lst(',', X)" =>
        "4:8: undefined parameterized rule separated_lst; did you mean separated_list?",
      "pragma extended\n%on_error_reduce exp\nrule\nstart: expr\nexpr: X" =>
        "3:1: %on_error_reduce references terminal or missing nonterminal exp; did you mean expr?",
      "pragma extended\ntoken SEMI\nrecover sync: SEMMI\nrule\nstart: SEMI" =>
        "4:1: %recover sync references nonterminal or missing token SEMMI; did you mean SEMI?",
      "pragma extended\nrecover sync: expr\nrule\nstart: expr\nexpr: EXPR" =>
        "3:1: %recover sync references nonterminal or missing token expr",
      "pragma extended\nrecover sync: eror\nrule\nstart: error X" =>
        "3:1: %recover sync references nonterminal or missing token eror",
      "pragma extended\ndisplay NUMBR \"n\"\nrule\nstart: NUMBER" =>
        "3:1: display declaration references undefined symbol NUMBR; did you mean NUMBER?",
      "pragma extended\ntype exprs \"Integer\"\nrule\nstart: expr\nexpr: X" =>
        "3:1: type declaration references undefined symbol exprs; did you mean expr?",
      "pragma extended\nprinter NUMBR { 1 }\nrule\nstart: NUMBER?" =>
        "3:1: %printer references missing symbol NUMBR; did you mean NUMBER?"
    }.each do |body, message|
      error = assert_raises(Ibex::Error, body) { normalize("class P\n#{body}\nend\n") }
      assert_equal "normalize.y:#{message}", error.message
    end
  end

  def test_reports_every_grammar_error_in_one_run
    source = "class P\npragma extended\nrule\nstart: exp stmt exp | wrap(oops) N\nexpr: N:a N:a\nstmt: foo wrap(N)\n" \
             "wrap(X): X | wrap(X) X\nend\n"
    error = assert_raises(Ibex::Error) { normalize(source, mode: :extended) }

    assert_equal ["normalize.y:4:8: undefined nonterminal exp; did you mean expr?",
                  "normalize.y:4:28: undefined nonterminal oops",
                  "normalize.y:5:11: duplicate named reference a",
                  "normalize.y:6:7: undefined nonterminal foo"], error.messages
  end

  def test_an_error_inside_a_parameterized_rule_does_not_cause_others
    source = "class P\npragma extended\nrule\nstart: A pair(A) | pair(B) | gone\npair(X): X:x X:x\nend\n"
    error = assert_raises(Ibex::Error) { normalize(source, mode: :extended) }

    assert_equal ["normalize.y:5:14: duplicate named reference x",
                  "normalize.y:4:30: undefined nonterminal gone"], error.messages
  end

  def test_reports_every_wrong_call_and_every_undefined_precedence
    { "start: gone(A) wrap(A, B)\n | wrap(wrop(A))\nwrap(X): X" =>
        ["4:8: undefined parameterized rule gone", "4:16: parameterized rule wrap expects 1 arguments, got 2",
         "5:9: undefined parameterized rule wrop; did you mean wrap?"],
      "start: A = ONE\n | B = TWO" =>
        ["4:8: undefined precedence symbol ONE", "5:4: undefined precedence symbol TWO"] }.each do |rules, expected|
      error = assert_raises(Ibex::Error) do
        normalize("class P\npragma extended\nrule\n#{rules}\nend\n", mode: :extended)
      end
      assert_equal(expected.map { |message| "normalize.y:#{message}" }, error.messages)
    end
  end

  def test_an_inline_rule_cannot_give_a_precedence
    { "e: A | '-' e = w | w\n%inline w: B" => ["5:8"], "%inline w: B\ne: A | w | '-' e = w" => ["6:12"],
      "e: A | w\n%inline w: B = w" => ["6:12"], "e: p(w)\np(X): '-' A = X\n%inline w: B" => ["6:7"] }
      .each do |rules, places|
      error = assert_raises(Ibex::Error, rules) do
        normalize("class P\npragma extended\nrule\ns: e\n#{rules}\nend\n", mode: :extended)
      end
      assert_equal(places.map { |place| "normalize.y:#{place}: undefined precedence symbol w" }, error.messages)
    end
  end

  def test_limits_the_errors_of_one_run
    rules = Array.new(30) { |index| "missing#{index}" }.join(" | ")
    error = assert_raises(Ibex::Error) { normalize("class P\nrule\nstart: #{rules}\nend\n") }

    assert_equal Ibex::NormalizeErrors::MAX_ERRORS, error.messages.length
  end

  def test_explains_an_indented_rule_that_extended_mode_reads_as_a_named_reference
    source = "class P\nrule\nprogram: list\n  list: A\n    | list A\nend\n"
    error = assert_raises(Ibex::Error) { normalize(source, mode: :extended) }

    assert_equal "normalize.y:3:10: undefined nonterminal list; list: on line 4 does not start a rule, " \
                 "because it is indented more than the rule before it", error.message
    assert normalize(source).symbol("list").nonterminal?
  end

  def test_accepts_the_precedence_of_a_terminal_that_a_later_rule_introduces
    grammar = normalize("class P\nprechigh\nleft '+'\npreclow\nrule\ne: e '+' e = LOW | X\nf: LOW\nend\n")
    production = grammar.productions.find { |entry| entry.rhs.length == 3 }

    assert_equal grammar.symbol("LOW").id, production.precedence_override
    assert_equal 1, Ibex::LALR::Builder.new(grammar).build.conflict_summary[:sr]
  end

  def test_uses_the_highest_of_duplicate_precedences_and_rejects_a_second_table
    [%w[prechigh A B A preclow], %w[preclow A B A prechigh]].each do |first, *names, last|
      table = "#{first}\n#{names.map { |name| "left #{name}\n" }.join}#{last}\n"
      grammar = normalize("class P\n#{table}rule\nstart: A B\nend\n")

      assert_equal([3, 2], %w[A B].map { |name| grammar.symbol(name).precedence[:level] })
      assert_includes grammar.warnings.map { |warning| warning.slice(:type, :symbol) },
                      { type: :duplicate_precedence, symbol: "A" }
      error = assert_raises(Ibex::Error) { normalize("class P\n#{table}#{table}rule\nstart: A B\nend\n") }
      assert_equal "normalize.y:7:1: precedence table defined twice", error.message
    end
  end

  def test_rejects_a_repeated_expectation
    { "expect" => "", "%expect-rr" => "pragma extended\n" }.each do |name, pragma|
      error = assert_raises(Ibex::Error) { normalize("class P\n#{pragma}#{name} 0\n#{name} 0\nrule\nstart: A\nend\n") }
      assert_equal "normalize.y:#{pragma.lines.length + 3}:1: duplicate #{name} declaration", error.message
    end
  end

  def test_rejects_undefined_nonterminal_and_bad_named_references
    error = assert_raises(Ibex::Error) { normalize("class P\nrule\nstart: missing\nend\n") }
    assert_equal "normalize.y:3:8: undefined nonterminal missing", error.message

    source = "class P\nrule\nstart: X:a Y:a\nend\n"
    error = assert_raises(Ibex::Error) { normalize(source, mode: :extended) }
    assert_match(/normalize\.y:3:12: duplicate named reference a/, error.message)

    source = "class P\nrule\nstart: X:result\nend\n"
    error = assert_raises(Ibex::Error) { normalize(source, mode: :extended) }
    assert_match(/reserved named reference result/, error.message)
  end

  def test_warns_about_declared_and_unreachable_symbols
    grammar = normalize(<<~GRAMMAR)
      class P
      token USED UNUSED
      rule
      start: USED EXTRA
      dead: USED
      end
    GRAMMAR
    warning_types = grammar.warnings.map { |warning| warning[:type] }
    assert_includes warning_types, :undeclared_terminal
    assert_includes warning_types, :unused_terminal
    assert_includes warning_types, :unreachable_nonterminal
  end

  def test_warns_when_the_start_symbol_cannot_derive_a_terminal_sentence
    grammar = normalize("class P\nrule\nstart: loop\nloop: start\nend\n")
    warning = grammar.warnings.find { |item| item[:type] == :empty_language }
    assert_equal "start", warning[:symbol]
    assert_equal 3, warning.dig(:loc, :line)
  end

  def test_explicit_empty_suppresses_the_implicit_empty_warning
    explicit = normalize("class P\npragma extended\nrule\nstart: %empty\nend\n", mode: :extended)
    implicit = normalize("class P\npragma extended\nrule\nstart:\nend\n", mode: :extended)

    refute_includes explicit.warnings.map { |warning| warning[:type] }, :implicit_empty
    assert_includes implicit.warnings.map { |warning| warning[:type] }, :implicit_empty
  end

  def test_a_token_cannot_be_a_rule
    { default: 4, extended: 5 }.each do |mode, line|
      pragma = mode == :extended ? "pragma extended\n" : ""
      error = assert_raises(Ibex::Error) { normalize("class P\n#{pragma}token s\nrule\ns: A\nend\n", mode: mode) }
      assert_equal "normalize.y:#{line}:1: symbol s is both terminal and nonterminal", error.message
    end
  end

  def test_a_wrong_named_reference_of_a_parameter_is_reported_in_its_rule
    { "(x:a B)" => "8: named references inside EBNF groups are not supported",
      "(x:a B)?" => "8: named references inside EBNF groups are not supported",
      "x:a B:a" => "11: duplicate named reference a", "B:a x:a" => "11: duplicate named reference a",
      "x:val" => "7: reserved named reference val" }.each do |items, message|
      error = assert_raises(Ibex::Error, items) do
        normalize("class P\npragma extended\nrule\ns: w(A) | w(C)\nw(x): #{items}\nend\n", mode: :extended)
      end
      assert_equal "normalize.y:5:#{message}", error.message
    end
  end

  def test_rejects_empty_marker_mixed_with_rhs_symbols
    error = assert_raises(Ibex::Error) do
      normalize("class P\npragma extended\nrule\nstart: %empty TOKEN\nend\n", mode: :extended)
    end
    assert_equal "normalize.y:4:8: %empty must be the only item in an alternative", error.message
  end

  def test_rejects_unknown_schema_version_with_position
    error = assert_raises(Ibex::Error) do
      Ibex::IR::Serialize.load('{"ibex_ir":"grammar","schema_version":99}')
    end
    assert_equal "(ir):1:1: unsupported schema_version 99; expected the current format (1)", error.message
  end
end
# rubocop:enable Metrics/ClassLength
