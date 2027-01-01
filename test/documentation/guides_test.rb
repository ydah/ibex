# frozen_string_literal: true

require_relative "../test_helper"
require "open3"
require "rbconfig"
require "tmpdir"

# Runs the examples of the guides as they are written.
class GuidesTest < Minitest::Test
  ROOT = File.expand_path("../..", __dir__)

  def test_getting_started_prints_the_documented_result
    grammar = examples("getting-started.md", "text").first

    assert_equal "14\n", run_examples(grammar)
  end

  def test_cst_examples_run
    grammar = examples("concepts/cst.md", "text").first
    code = [*examples("concepts/cst.md", "ruby"), "puts loaded.syntax_root.to_source"].join

    assert_equal "1 + 3\n", run_examples(grammar, code)
  end

  def test_syntax_session_examples_run_until_the_cancellation
    grammar = examples("concepts/cst.md", "text").first
    *code, cancellation = examples("concepts/syntax-sessions.md", "ruby")
    code = <<~RUBY
      #{code.join}
      puts result.status
      source = "1 + 2"
      edits = []
      begin
        #{cancellation}
      rescue Ibex::Runtime::SyntaxSessionCancelled
        puts "cancelled"
      end
    RUBY

    assert_equal "ok\ncancelled\n", run_examples(grammar, code)
  end

  def test_both_lexers_of_the_lexer_migration_give_the_same_tokens
    handwritten, wrapper = examples("guides/lexer-migration.md", "ruby")
    rules = examples("guides/lexer-migration.md", "text").first
    grammar = "class Sum\n#{rules}rule\ns: '(' NUMBER '+' NUMBER ')'\nend\n---- inner\n#{wrapper}"
    code = <<~RUBY
      require "strscan"
      class Handwritten
        def initialize(source) = @scanner = StringScanner.new(source)
        #{handwritten}
      end
      [Handwritten.new("(12 + 3)"), Sum.new.lex("(12 + 3)")].each do |lexer|
        p(Array.new(5) { lexer.next_token.take(2) })
        token, = lexer.next_token
        puts "end" unless token
      end
    RUBY

    tokens = %([["(", nil], [:NUMBER, 12], ["+", nil], [:NUMBER, 3], [")", nil]]\nend\n)
    assert_equal tokens * 2, run_examples(grammar, code)
  end

  private

  def examples(path, language)
    File.read(File.join(ROOT, "docs", path)).scan(/^```#{language}\n(.*?)^```$/m).flatten
  end

  def run_examples(grammar, code = nil)
    Dir.mktmpdir("ibex-guides") do |directory|
      File.write(File.join(directory, "parser.y"), grammar)
      File.write(File.join(directory, "examples.rb"), "require_relative \"parser\"\n#{code}")
      ruby("exe/ibex", File.join(directory, "parser.y"))
      ruby(File.join(directory, code ? "examples.rb" : "parser.rb"))
    end
  end

  def ruby(*arguments)
    output, errors, status = Open3.capture3(RbConfig.ruby, "-W0", "-Ilib", *arguments, chdir: ROOT)
    assert status.success?, errors
    output
  end
end
