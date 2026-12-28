# frozen_string_literal: true

require_relative "../test_helper"
require "fileutils"
require "ibex/watch"
require "stringio"
require "tmpdir"

# Edits files at random moments. The last output must always come from the last contents.
class WatchRunnerInterleavingTest < Minitest::Test
  Result = Struct.new(:text, :source_paths, :attempted_paths)

  def test_the_last_contents_are_published_whenever_the_edits_happen
    outcomes = Array.new(150) { |seed| Dir.mktmpdir { |directory| simulate(directory, Random.new(seed)) } }

    assert_equal %i[built failed], outcomes.uniq.sort
  end

  private

  def simulate(directory, random)
    @directory = directory
    @random = random
    @edits = random.rand(1..6)
    @published = nil
    @idle = 0
    write("root", "a")
    errors = StringIO.new

    assert_equal 0, runner(errors).run
    expected = contents
    unless expected.include?("!")
      assert_equal expected, @published
      return :built
    end

    assert_equal "bad #{expected}", errors.string.lines.last&.chomp
    :failed
  end

  def runner(errors)
    Ibex::Watch::Runner.new(
      paths: [path("root")], build: -> { build }, publish: ->(result, snapshot, _) { publish(result, snapshot) },
      failure_paths: -> { %w[root a b].map { |name| path(name) } }, stderr: errors, sleeper: ->(_seconds) { edit },
      iteration_hook: ->(event, iteration, _paths) { stop_when_idle(event, iteration) }
    )
  end

  # The runner cannot notice a file that appears and disappears during one build, so a build removes nothing.
  def build
    edit(removal: false)
    text = contents
    edit(removal: false)
    raise Ibex::Error, "bad #{text}" if text.include?("!")

    Result.new(text, [path("root"), path(text[0])], [])
  end

  def publish(result, snapshot)
    edit
    unless Ibex::Watch::SourceSnapshot.new(snapshot.paths) == snapshot
      raise Ibex::GenerationTransaction::SourceChanged, "changed"
    end

    @published = result.text
    edit
  end

  def stop_when_idle(event, iteration)
    flunk("the runner never rests") if iteration > 100
    @idle = event == :poll && @edits.zero? ? @idle + 1 : 0
    :stop if @idle > 3
  end

  def edit(removal: true)
    return unless @edits.positive? && @random.rand(3).zero?

    @edits -= 1
    name = %w[root a b].sample(random: @random)
    return write(name, %w[a b a! b!].sample(random: @random)) if name == "root"
    return FileUtils.rm_f(path(name)) if removal && @random.rand(4).zero?

    write(name, %w[1 2 3!].sample(random: @random))
  end

  # The first character of the root names its include. A "!" makes the build fail.
  def contents
    root = File.read(path("root"))
    included = path(root[0])
    "#{root}:#{File.exist?(included) ? File.read(included) : '!missing'}"
  end

  def path(name) = File.join(@directory, name)

  def write(name, text) = File.write(path(name), text)
end
