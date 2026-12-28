# frozen_string_literal: true

require_relative "test_helper"
require "ibex/line_diff"

class LineDiffTest < Minitest::Test
  LINES = ["a\n", "b\n", "c\n", "}\n", "\n", "é\n"].freeze

  def test_equal_texts_have_no_diff
    ["", "a", "a\nb\n"].each { |text| assert_equal "", Ibex::LineDiff.unified("f", text, text) }
  end

  def test_a_diff_shows_three_lines_around_each_change
    before = (1..18).map { |line| "#{line}\n" }
    after = before.each_with_index.map { |line, index| [4, 12, 13].include?(index) ? "x\n" : line }
    assert_equal <<~DIFF.b, Ibex::LineDiff.unified("f.y", before.join, "#{after.join}end")
      --- f.y
      +++ f.y
      @@ -2,7 +2,7 @@
       2
       3
       4
      -5
      +x
       6
       7
       8
      @@ -10,9 +10,10 @@
       10
       11
       12
      -13
      -14
      +x
      +x
       15
       16
       17
       18
      +end
      \\ No newline at end of file
    DIFF
  end

  def test_changes_share_a_hunk_when_their_context_touches
    hunks = [5, 6, 7, 8].map do |distance|
      same = (1..distance).map { |number| "#{number}\n" }.join
      Ibex::LineDiff.unified("f", "a\n#{same}b\n", "x\n#{same}y\n").scan(/^@@/).length
    end

    assert_equal [1, 1, 2, 2], hunks
  end

  def test_a_diff_turns_one_text_into_the_other
    random = Random.new(7)
    400.times do
      before = Array.new(random.rand(0..25)) { LINES.sample(random: random) }
      after = before.dup
      random.rand(0..3).times { after.insert(random.rand(0..after.length), LINES.sample(random: random)) }
      random.rand(0..3).times { after.delete_at(random.rand(0..after.length)) }
      old = before.join.delete_suffix(["\n", ""].sample(random: random))
      new = after.join.delete_suffix(["\n", ""].sample(random: random))
      assert_equal new.b, apply(old, Ibex::LineDiff.unified("f", old, new)), [old, new].inspect
    end
  end

  private

  # Follows the hunk headers, and requires each context and removed line to be where the header says.
  def apply(text, diff)
    lines = text.b.lines
    result = []
    position = 0
    diff.gsub("\n\\ No newline at end of file\n", "\0").lines.drop(2)
        .flat_map { |line| line.split(/(?<=\0)/) }.each do |line|
      if (header = line.match(/\A@@ -(\d+),(\d+) \+(\d+),(\d+) @@$/))
        start = header[1].to_i - (header[2] == "0" ? 0 : 1)
        result.concat(lines[position...start])
        position = start
        assert_equal header[3].to_i - (header[4] == "0" ? 0 : 1), result.length
        next
      end
      content = line[1..].delete_suffix("\0")
      unless line.start_with?("+")
        assert_equal lines[position], content
        position += 1
      end
      result << content unless line.start_with?("-")
    end
    (result + lines[position..]).join
  end
end
