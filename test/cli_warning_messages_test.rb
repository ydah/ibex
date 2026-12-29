# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "tmpdir"

# Checks each message about conflicts and warnings, and when it is an error.
class CLIWarningMessagesTest < Minitest::Test
  INVALID_ACTION = "class P\nrule\ns: A { result = val[0 }\nend\n"
  SHIFT_REDUCE = "class P\nrule\ns: s s | A\nend\n"
  REDUCE_REDUCE = "class P\nrule\ns: x | y\nx: A\ny: A\nend\n"
  # LALR adds two reduce/reduce conflicts. The conflicts of `s s` stay with IELR.
  MIXED = <<~GRAMMAR
    class P
    rule
    s: s s | A f D | B f E | A g E | B g D | x | y
    f: C
    g: C
    x: Z
    y: Z
    end
  GRAMMAR

  def test_warning_categories
    required = "a warning category is required"
    combined = "warning category none cannot be combined"
    { "" => required, "," => required, "none,error" => combined, "all,none" => combined,
      "all,bogus" => "unknown warning category bogus" }.each do |value, message|
      status, errors = generate(INVALID_ACTION, "--warnings=#{value}")
      assert_equal 1, status, value
      assert_equal "invalid argument: --warnings=#{value} (#{message})\n", errors
    end
  end

  def test_an_action_that_is_not_ruby_is_a_warning_or_an_error
    warning = "g.y:3:6: warning: the action is not valid Ruby\n"
    error = "g.y:3:6: warning treated as error: the action is not valid Ruby\n"

    [[], ["--warnings=none"], ["--warnings= none "]].each do |options|
      assert_equal [0, ""], generate(INVALID_ACTION, *options)
    end
    assert_equal [0, warning], generate(INVALID_ACTION, "--warnings=all")
    ["error", "all,error", " error , all "].each do |value|
      assert_equal [1, error], generate(INVALID_ACTION, "--warnings=#{value}"), value
    end
  end

  def test_conflicts_are_reported_unless_the_grammar_expects_them
    shift = "g.y:1:1: 1 shift/reduce conflicts; expected"
    reduce = "g.y:1:1: 1 reduce/reduce conflicts"

    assert_equal [0, "#{shift} 0\n"], generate(SHIFT_REDUCE)
    assert_equal [0, "#{shift} 2\n"], generate(expecting(SHIFT_REDUCE, "expect 2"))
    assert_equal [0, ""], generate(expecting(SHIFT_REDUCE, "expect 1"))
    assert_equal [0, "#{reduce}\n"], generate(REDUCE_REDUCE)
    assert_equal [0, ""], generate(expecting(REDUCE_REDUCE, "pragma extended\nexpect_rr 1"))
    assert_equal [0, "#{reduce}; expected 2\n"], generate(expecting(REDUCE_REDUCE, "pragma extended\nexpect_rr 2"))
    assert_equal [1, "#{reduce}; conflict treated as error\n"], generate(REDUCE_REDUCE, "--warnings=error")
  end

  def test_a_wrong_count_is_an_error_when_the_grammar_says_so
    message = "g.y:1:1: 1 shift/reduce conflicts; expected 2\n"
    strict = "error_on_expect_mismatch\nexpect"

    assert_equal [1, message], generate(expecting(SHIFT_REDUCE, "#{strict} 2"))
    assert_equal [0, ""], generate(expecting(SHIFT_REDUCE, "#{strict} 1"))
  end

  def test_the_suggestion_counts_only_the_conflicts_that_ielr_avoids
    note = "note: --algorithm=ielr avoids 2 reduce/reduce conflicts; " \
           "consider --algorithm=ielr --ielr-strategy=direct"

    assert_includes generate(MIXED, "--suggest-ielr").last, "g.y:1:1: #{note}\n"
    [[SHIFT_REDUCE], [REDUCE_REDUCE], [MIXED, "--algorithm=slr"], [MIXED, "--algorithm=lr1"]].each do |arguments|
      refute_match(/ielr/, generate(*arguments, "--suggest-ielr").last)
    end
  end

  private

  def expecting(source, declaration) = source.sub("rule\n", "#{declaration}\nrule\n")

  def generate(source, *options)
    Dir.mktmpdir("ibex-warnings") do |directory|
      Dir.chdir(directory) do
        File.write("g.y", source)
        errors = StringIO.new
        status = Ibex::CLI.start([*options, "-o", "g.rb", "g.y"], stdout: StringIO.new, stderr: errors)
        assert_equal status.zero?, File.exist?("g.rb")
        [status, errors.string]
      end
    end
  end
end
