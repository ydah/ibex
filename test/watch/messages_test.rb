# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"
require "tmpdir"

class WatchMessagesTest < Minitest::Test
  def test_the_messages_are_watched_before_and_after_the_first_success
    Dir.mktmpdir("ibex-watch") do |directory|
      grammar, parser, messages = %w[p.y p.rb p.messages].map { |name| File.join(directory, name) }
      File.binwrite(grammar, "class P\nrule\nstart: TOKEN\nend\n")
      File.binwrite(messages, "broken\n")
      errors = StringIO.new
      texts = %w[First Second]
      sleeps = 0
      hook = lambda do |event, iteration, _paths|
        raise "watch did not converge" if iteration > 10
        next unless event == :after_build
        next :stop if File.exist?(parser) && File.read(parser).include?("Second")
        next if texts.length == 1 && !File.exist?(parser)

        text = texts.shift
        File.binwrite(messages, "# ibex-messages v1\n\nstate 0\n| #{text}\nend\n") if text
        nil
      end

      status = Ibex::CLI.start(["--watch", "--messages=#{messages}", "-o", parser, grammar],
                               stdout: StringIO.new, stderr: errors, watch_iteration_hook: hook,
                               watch_sleeper: ->(_seconds) { flunk if (sleeps += 1) > 1_000 })

      assert_equal 0, status
      assert_empty texts
      assert_equal 1, errors.string.scan(messages).length, errors.string
    end
  end
end
