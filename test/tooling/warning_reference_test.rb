# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/messages"

class WarningReferenceTest < Minitest::Test
  REFERENCE = File.expand_path("../../docs/grammar-reference.md", __dir__)

  def test_the_reference_explains_every_warning
    section = File.read(REFERENCE, encoding: "UTF-8")[/^## Strict diagnostics$.*?(?=^## )/m].gsub(/\s+/, " ")

    Ibex::CLIOutputs::WARNING_MESSAGE_IDS.each_value do |id|
      parts = Ibex::Messages.translate(id, symbol: "\0", production: "\0", original: "\0").split("\0", -1)

      assert_match(/`#{parts.map { |part| Regexp.escape(part) }.join('[^`]+')}/, section, id)
    end
  end
end
