# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"

class GenerationTransactionInterruptTest < Minitest::Test
  NAMES = { report: "p.output", rbs: "p.rbs", parser: "p.rb", manifest: "p.json" }.freeze

  def test_an_interrupt_right_after_any_rename_restores_every_output
    [NAMES.keys, %i[rbs parser], []].product((1..NAMES.length).to_a).each do |existing, position|
      Dir.mktmpdir("ibex-transaction") do |directory|
        before = NAMES.slice(*existing).to_h { |kind, name| [name, "old #{kind}"] }
        before.each { |name, content| File.binwrite(File.join(directory, name), content) }

        File.stub(:rename, interrupt_after_rename(position)) do
          assert_raises(Ibex::GenerationTransaction::Error) do
            Ibex::GenerationTransaction.new(artifacts(directory)).commit
          end
        end

        after = Dir.children(directory).to_h { |name| [name, File.binread(File.join(directory, name))] }
        assert_equal before, after, "rename #{position}"
      end
    end
  end

  private

  def artifacts(directory)
    NAMES.each_with_object(Ibex::ArtifactSet.new) do |(kind, name), set|
      set.add(kind: kind, path: File.join(directory, name), content: "new #{kind}")
    end
  end

  def interrupt_after_rename(position)
    original = File.method(:rename)
    count = 0
    lambda do |source, target|
      original.call(source, target)
      raise Interrupt if (count += 1) == position
    end
  end
end
