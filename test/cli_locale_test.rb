# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "tmpdir"

# The locale of the process must not decide whether a grammar can be read.
class CLILocaleTest < Minitest::Test
  EXECUTABLE = File.expand_path("../exe/ibex", __dir__)
  LIBRARY = File.expand_path("../lib", __dir__)
  GRAMMAR = <<~GRAMMAR
    class P
    pragma extended
    token A
    display A "数"
    %test accept "é"
    lexer
      A /é/
    end
    rule
    # コメント
    s: A { raise "壊れた" }
    end
  GRAMMAR

  def setup
    skip "the JVM cannot open such paths in the C locale" unless RUBY_ENGINE == "ruby"
  end

  def test_paths_and_messages_do_not_depend_on_the_locale
    Dir.mktmpdir do |directory|
      directory = File.join(directory, "dé")
      Dir.mkdir(directory)
      File.write(File.join(directory, "gé.y"), GRAMMAR)

      output, status = ibex(directory, "-o", "é.rb", "gé.y")
      assert_equal ["", true], [output, status.success?]
      assert_includes File.read(File.join(directory, "é.rb"), encoding: "UTF-8"), "数"

      output, status = ibex(directory, "test", File.join(directory, "gé.y"))
      refute_predicate status, :success?
      assert_includes output, "dé/gé.y:5 (RuntimeError: 壊れた)"
    end
  end

  def test_an_argument_with_invalid_bytes_is_rejected
    output, status = ibex(__dir__, "\xFF.y")

    assert_equal 1, status.exitstatus
    assert_equal "(cli):1:1: arguments must be valid UTF-8\n", output
  end

  private

  def ibex(directory, *arguments)
    output, status = Open3.capture2e(
      { "LC_ALL" => "C" }, RbConfig.ruby, "-W0", "-I#{LIBRARY}", EXECUTABLE, *arguments, chdir: directory
    )
    [output.force_encoding(Encoding::UTF_8), status]
  end
end
