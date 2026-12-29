# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "tmpdir"

class LSPParserConfigurationAssistanceTest < Minitest::Test
  def test_completion_offers_only_admitted_keys_and_values_inside_a_root_parser_block
    source = "class P\nparser\n  algorithm \nend\nrule\nstart: TOKEN\nend\n"

    with_assistance(source) do |assistance|
      values = assistance.completion("line" => 2, "character" => 12).fetch("items").map { |item| item["label"] }
      assert_equal %w[slr lalr ielr lr1], values

      keys = assistance.completion("line" => 2, "character" => 2).fetch("items").map { |item| item["label"] }
      assert_equal %w[algorithm entries cst_trivia], keys

      outside = assistance.completion("line" => 4, "character" => 0)
      assert_empty outside.fetch("items")
    end
  end

  def test_hover_describes_parser_keys_and_values_without_executing_grammar_code
    source = <<~GRAMMAR
      class P
      parser
        entries isolated
        algorithm ielr
      end
      rule
      start: TOKEN
      end
    GRAMMAR

    with_assistance(source) do |assistance|
      key = assistance.hover("line" => 2, "character" => 4)
      value = assistance.hover("line" => 3, "character" => 14)

      assert_includes key.dig("contents", "value"), "parser.entries"
      assert_includes key.dig("contents", "value"), "shared"
      assert_includes value.dig("contents", "value"), "IELR"
      assert_nil assistance.hover("line" => 6, "character" => 2)
    end
  end

  def test_completion_and_hover_count_bytes_after_multibyte_comments
    source = "# 日本語のコメント\nclass P\nparser\n  algorithm ielr\nend\nrule\nstart: TOKEN # 開始\nend\n"

    with_assistance(source) do |assistance|
      values = assistance.completion("line" => 3, "character" => 12).fetch("items").map { |item| item["label"] }
      hover = assistance.hover("line" => 3, "character" => 14)

      assert_equal %w[slr lalr ielr lr1], values
      assert_includes hover.dig("contents", "value"), "IELR"
      assert_equal({ "line" => 3, "character" => 12 }, hover.dig("range", "start"))
    end
  end

  def test_completion_is_offered_only_inside_the_parser_block_of_a_root
    { "class P\nparser\n" => true, "# c\n\nclass P < Q\n  parser # settings\n\n" => true,
      "class P\nparser\nend\nparser\n" => true, "class P\n" => false, "class P\nparser\nend\n" => false,
      "parser\n" => false, "fragment\nparser\n" => false, "class P\nparser\nrule\n" => false,
      "class P\nparser x\n" => false }.each do |before, offered|
      with_assistance("#{before}\n") do |assistance|
        items = assistance.completion("line" => before.count("\n"), "character" => 0).fetch("items")
        assert_equal offered, items.any?, before
      end
    end
  end

  def test_each_setting_and_value_has_its_kind_and_documentation
    settings = { "algorithm" => %w[slr lalr ielr lr1], "entries" => %w[shared isolated],
                 "cst_trivia" => %w[leading balanced drop] }
    settings.each do |setting, values|
      with_assistance("class P\nparser\n#{setting} x\n") do |assistance|
        keys, choices = [0, setting.length + 1].map do |column|
          assistance.completion("line" => 2, "character" => column)
        end

        assert_equal([false, false], [keys, choices].map { |list| list.fetch("isIncomplete") })
        assert_equal(settings.keys.map { |name| [name, 10] }, keys.fetch("items").map { |item| item.values.first(2) })
        assert_equal(values.map { |name| [name, 12] }, choices.fetch("items").map { |item| item.values.first(2) })
        choices.fetch("items").each { |item| assert_match(/\A`#{item['label']}`/, item.dig("documentation", "value")) }
      end
    end
  end

  def test_hover_covers_exactly_the_setting_and_the_value
    with_assistance("class P\nparser\n  entries  shared # c\nend\n") do |assistance|
      ranges = (0..22).map { |column| assistance.hover("line" => 2, "character" => column)&.fetch("range") }
      expected = (0..22).map do |column|
        first, last = [[2, 9], [11, 17]].find { |from, to| column.between?(from, to - 1) }
        first && { "start" => { "line" => 2, "character" => first }, "end" => { "line" => 2, "character" => last } }
      end
      assert_equal expected, ranges
      assert_nil assistance.hover("line" => 1, "character" => 1)
    end
    with_assistance("class P\nparser\n  entries other\nend\n  entries shared\n") do |assistance|
      assert_nil assistance.hover("line" => 2, "character" => 3)
      assert_nil assistance.hover("line" => 4, "character" => 3)
    end
  end

  private

  def with_assistance(source)
    Dir.mktmpdir("ibex-lsp-parser-configuration") do |directory|
      path = File.join(directory, "grammar.y")
      File.binwrite(path, source)
      loader = Ibex::Frontend::SourceLoader.new
      workspace = Ibex::LSP::Workspace.new([file_uri(directory)], loader)
      store = Ibex::LSP::DocumentStore.new(workspace, loader)
      store.open(file_uri(path), 1, source)
      canonical = workspace.path(file_uri(path))
      yield Ibex::LSP::ParserConfigurationAssistance.new(store, canonical)
    end
  end

  def file_uri(path)
    "file://#{TestURI::PARSER.escape(path)}"
  end
end
