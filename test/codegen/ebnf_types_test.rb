# frozen_string_literal: true

require_relative "../test_helper"
require "json"
require "open3"
require "tmpdir"

class EBNFTypesTest < Minitest::Test
  TYPE_GEMFILE = File.expand_path("../../Gemfile", __dir__)
  TYPES = <<~GRAMMAR
    class Typed
    pragma extended
    token NUM ID CALL OTHER END
    type NUM "Integer"
    type ID "String"
    type CALL "^() -> void"
    rule
  GRAMMAR

  def test_signatures_describe_the_values_of_repeated_optional_and_grouped_items
    {
      "NUM*" => "Array[Integer]", "NUM+" => "Array[Integer]", "NUM?" => "Integer?", "OTHER*" => "Array[untyped]",
      "OTHER?" => "untyped", "separated_list(NUM, ',')" => "Array[Integer]", "(NUM ID)+" => "Array[[Integer, String]]",
      "separated_nonempty_list(NUM?, ',')" => "Array[Integer?]", "(NUM | ID)" => "(Integer | String)",
      "(NUM | CALL |)" => "(Integer | (^() -> void) | nil)", "(NUM ID)?" => "([Integer, String])?",
      "(NUM | OTHER)" => "untyped", "either*" => "untyped"
    }.each do |item, type|
      automaton = build("#{TYPES}start: #{item} END { result = 1 }\n%inline either: NUM | ID\nend\n")

      assert_includes Ibex::Codegen::RBS.new(automaton).generate, ": (#{type}, untyped) -> untyped", item
    end
  end

  def test_groups_that_refer_to_each_other_in_an_edited_ir_have_a_type
    document = JSON.parse(JSON.generate(build("#{TYPES}start: (NUM ID)* (NUM NUM)\nend\n").grammar.to_h))
    groups = document["symbols"].select { |symbol| symbol["name"].start_with?("$group") }.map { |symbol| symbol["id"] }
    document["productions"].each do |production|
      index = groups.index(production["lhs"])
      production["rhs"][0] = groups.fetch(index - 1) if index
    end
    grammar = Ibex::IR::Serialize.load(JSON.generate(document))

    assert_includes Ibex::Codegen::RBS.new(Ibex::LALR::Builder.new(grammar).build).generate, "untyped"
  end

  def test_steep_accepts_generated_helpers_and_reports_a_wrong_use_of_an_optional_value
    skip "the optional Steep toolchain is not installed" unless type_toolchain_available?

    output, status = steep("result = (val[2] || 0) + 1")
    assert_predicate status, :success?, output
    output, status = steep("result = val[2] + 1")
    refute_predicate status, :success?
    assert_match(/Integer \| nil/, output)
  end

  private

  def build(source)
    ast = Ibex::Frontend::Parser.new(source, file: "typed.y", mode: :extended).parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
  end

  def steep(action)
    automaton = build("#{TYPES}start: NUM* ID NUM? leaf { #{action} }\nleaf: END @node Leaf(value)\nend\n")
    Dir.mktmpdir do |directory|
      FileUtils.cp_r(File.expand_path("../../sig", __dir__), directory)
      File.write(File.join(directory, "sig/typed.rbs"), Ibex::Codegen::RBS.new(automaton).generate)
      File.write(File.join(directory, "typed.actions.rb"), Ibex::Codegen::ActionSource.new(automaton).generate)
      File.write(File.join(directory, "Steepfile"), <<~RUBY)
        target :typed do
          signature "sig"
          check "typed.actions.rb"
          library "digest", "json", "optparse", "strscan", "uri"
        end
      RUBY
      Open3.capture2e({ "BUNDLE_GEMFILE" => TYPE_GEMFILE }, "bundle", "exec", "steep", "check", "--jobs=1",
                      chdir: directory)
    end
  end

  def type_toolchain_available?
    system({ "BUNDLE_GEMFILE" => TYPE_GEMFILE }, "bundle", "exec", "steep", "--version",
           out: File::NULL, err: File::NULL)
  end
end
