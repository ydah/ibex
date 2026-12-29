# frozen_string_literal: true

require_relative "test_helper"

class BisonImportTokensTest < Minitest::Test
  # Nested brackets, an arrow, and a lone backslash, none of which end the type early.
  TAGS = ["<ival>", "<std::pair<std::vector<int>, foo>>", "<decltype(p->q)>", "<a<b->c, d>>", "<x\\>", "<>",
          "<*>"].freeze
  DECLARATIONS = <<~BISON
    %define lr.type ielr
    %expect 12
    %expect-rr 010
    %start s-t
    %start other
    %precedence LOW
    %nonassoc A 1 B
    %token A B C 7 "c c" /* D */ E
    %%
    s-t[name]: A "c c" %prec LOW %dprec 2 | %merge <f> B %dprec 1
    other: s_t %prec 'x' | C error
    s_t: { a } E { b } | %empty ;
    class: E ;
  BISON
  IMPORTED = <<~SOURCE
    # unsupported %dprec at 10:30
    # unsupported %merge at 10:41
    # unsupported %dprec at 10:54
    class Grammar9Lives
    pragma extended
    token A
    token B
    token C "c c"
    token E
    token 'x'
    preclow
      %precedence LOW
      nonassoc A B
    prechigh
    expect 12
    %expect-rr 10
    start bison_nt_s_t bison_nt_other
    rule
    bison_nt_s_t: A C = LOW
      | B
    bison_nt_other: bison_nt_s_t_2 = 'x'
      | C error
    bison_nt_s_t_2: { __ibex_foreign_action_c__("206120") } E { __ibex_foreign_action_c__("206220") }
      |
    bison_nt_class: E
    end
  SOURCE

  def test_each_kind_of_token
    {
      "a.B_$9-c" => [[:symbol, "a.B_$9-c"]],
      "_x$y" => [[:symbol, "_x$y"]], ".a" => [[:symbol, ".a"]], "9-" => [[:other, "9"], [:other, "-"]],
      "'\\'' \"\\\"\\\\\"x" => [[:literal, "'\\''"], [:literal, '"\\"\\\\"'], [:symbol, "x"]],
      "a:b|c;,>" => [[:symbol, "a"], [:colon, ":"], [:symbol, "b"], [:pipe, "|"], [:symbol, "c"], [:semicolon, ";"],
                     [:other, ","], [:other, ">"]],
      "%prec %% %empty%x" => [[:directive, "%prec"], [:directive, "%%"], [:directive, "%empty"], [:directive, "%x"]],
      "[n]x" => [[:tag, "[n]"], [:symbol, "x"]], "<open" => [[:tag, "<open"]], "'open" => [[:literal, "'open"]],
      "'open\\" => [[:literal, "'open\\"]]
    }.each { |source, expected| assert_equal expected, kinds(source), source }
    TAGS.each { |tag| assert_equal [[:tag, tag], [:symbol, "x"]], kinds("#{tag}x"), tag }
  end

  def test_an_action_ends_at_its_own_brace
    ["", " x; ", "{}{{}}", " '}' '\\'' \"}\\\"}\" ", " /* } ' */ ", " // } '\n", " a / b * c ",
     " a[{1}] "].each do |body|
      assert_equal [[:action, body], [:symbol, "x"]], kinds("{#{body}}x"), body
    end
    ["{", "\n {{}", "\n { '}", "\n { /* }", "\n { // }"].each do |source|
      error = assert_raises(Ibex::Error, source) { tokenize(source) }
      position = [source.lines.length + 3, source.lines.last.length + 1].join(":")
      assert_equal "(bison-import):#{position}: unterminated C action", error.message
    end
  end

  def test_blanks_and_comments_separate_tokens
    ["\t", "\n", "\v", "\f", "\r", " ", "/**/", "/***/", "/* * / */", "//\n", "// x\n", "# line 1\n",
     " /* a */ // b\n #\n "]
      .each do |blank|
      assert_equal [[:symbol, "a"], [:symbol, "b"]], kinds("#{blank}a#{blank}b#{blank}"), blank
    end
    ["/* a", "// a", "# a", "/*", ""].each { |source| assert_empty kinds(source), source }
    assert_equal [[:other, "/"], [:symbol, "a"], [:other, "*"], [:other, "/"]], kinds("/a*/")
  end

  def test_positions_count_lines_and_bytes
    source = "a 'é' b\n  {\n } <x\ny> c /*\n*/ d // e\n[f] %g"
    expected = [[4, 1], [4, 3], [4, 8], [5, 3], [6, 4], [7, 4], [8, 4], [9, 1], [9, 5]]

    assert_equal(expected, tokenize(source).map { |token| [token.line, token.column] })
  end

  def test_positions_and_braces_in_the_declarations
    result = import(<<~BISON)
      %union { int a; struct { int %left; } b; } %code { "}" } %token A
      %{ %left X
      %}  %right /* %left Y */ '%' // %left Z
      %foo %% s: A %dprec 1 '%'
        | B %dprec 2;
      %% %left W
    BISON
    directives = result.directives.map { |directive| [directive.name, directive.line, directive.column] }
    expected = [["union", 1, 1], ["code", 1, 44], ["token", 1, 58], ["right", 3, 5], ["foo", 4, 1],
                ["dprec", 4, 14], ["dprec", 5, 7]]

    assert_equal expected, directives
    assert_includes result.source, "bison_nt_s: A '%'\n  | B\n"
    refute_match(/left/, result.source)
  end

  def test_names_that_need_a_change
    result = import("%token _x _X q-1 'a'\n%%\na-b: _x _X q-1 'a' ;\na_b: a.b ;\n")

    given = ["ab9", "日本", ""].map { |name| import("%%\ns: A ;", class_name: name).class_name }

    assert_equal %w[Ab9 Grammar Grammar], given
    assert_equal "ImportedBParser", result.class_name
    assert_includes result.source,
                    "bison_nt_a_b: BISON_T__X BISON_T__X_2 BISON_T_Q_1 'a'\nbison_nt_a_b_2: BISON_T_A_B\n"
  end

  def test_the_token_budget_is_the_number_of_tokens
    assert_equal 3, tokenize("a b c", max_tokens: 3).length
    assert_raises(Ibex::BisonImport::BudgetExceeded) { tokenize("a b c", max_tokens: 2) }
  end

  def test_types_do_not_become_symbols
    TAGS.each do |tag|
      source = <<~BISON
        %token #{tag} NUM 300 "num" #{tag} ID
        %nterm #{tag} s
        %left #{tag} '<' '>'
        %%
        s: NUM #{tag}{ $#{tag}$ = $#{tag}1 + @#{tag}1; } ID | s '<' s | s '>' s ;
      BISON
      result = Ibex::BisonImport::Importer.new(source, file: "types.y").run
      ast = Ibex::Frontend::Parser.new(result.source, file: "types.y", mode: :extended).parse
      names = Ibex::Normalizer.new(ast, mode: :extended).normalize.terminals.map(&:name)

      assert_equal ["$eof", "'<'", "'>'", "ID", "NUM", "error"], names.sort, tag
      assert_equal [" result = val[0] + @1; "], result.actions.map(&:transformed), tag
    end
  end

  def test_declarations_and_rules_keep_their_meaning
    result = import(DECLARATIONS, class_name: "9 lives!")

    assert_equal IMPORTED, result.source.lines.drop(3).join
  end

  def test_a_later_declaration_can_add_the_alias
    ["%token NUM\n%token NUM \"num\"\n", "%token NUM \"num\"\n%token NUM\n"].each do |declarations|
      lines = import("#{declarations}%%\ns: NUM \"num\";\n").source.lines(chomp: true)

      assert_equal ["token NUM", "token NUM \"num\""], lines.grep(/\Atoken/)
      assert_equal "bison_nt_s: NUM NUM", lines.fetch(-2)
    end
  end

  def test_unusable_sources
    {
      "%token A\n" => "b.y:1:1: expected a Bison %% section marker",
      "%%\n" => "b.y:1:1: Bison grammar section contains no productions",
      "%%\ns: A\n | %prec ;\n" => "b.y:3:4: %prec requires a symbol",
      "%%\ns: A %prec" => "b.y:2:6: %prec requires a symbol",
      "%%\ns: '\xFF' ;" => "b.y:1:1: Bison grammar must be valid UTF-8"
    }.each { |source, message| assert_equal message, assert_raises(Ibex::Error) { import(source) }.message }
  end

  def test_budgets_allow_exactly_the_limit
    source = "%%\ns: A {} | B {} ;\nt: C ;\n"
    { max_bytes: source.bytesize, max_rules: 2, max_actions: 2, max_tokens: 12 }.each do |name, limit|
      assert_equal 2, import(source, name => limit).rule_count
      assert_raises(Ibex::BisonImport::BudgetExceeded) { import(source, name => limit - 1) }
      assert_raises(ArgumentError) { import(source, name => 0) }
    end
  end

  private

  def import(source, **options) = Ibex::BisonImport::Importer.new(source, file: "b.y", **options).run

  def tokenize(source, max_tokens: 100)
    Ibex::BisonImport::Tokenizer.new(source, start_line: 4, max_tokens: max_tokens).tokenize
  end

  def kinds(source) = tokenize(source).map { |token| [token.type, token.value] }
end
