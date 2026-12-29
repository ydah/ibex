# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"

class LSPPositionCodecTest < Minitest::Test
  def test_converts_ascii_astral_and_combining_characters
    source = "a😀e\u0301z\n"
    codec = Ibex::LSP::PositionCodec.new(source)

    assert_equal({ "line" => 0, "character" => 0 }, codec.position(0))
    assert_equal({ "line" => 0, "character" => 1 }, codec.position(1))
    assert_equal({ "line" => 0, "character" => 3 }, codec.position(5))
    assert_equal({ "line" => 0, "character" => 5 }, codec.position(8))
    assert_equal 5, codec.byte_offset("line" => 0, "character" => 3)
    assert_equal 8, codec.byte_offset("line" => 0, "character" => 5)
  end

  def test_excludes_crlf_and_rejects_invalid_positions
    codec = Ibex::LSP::PositionCodec.new("a😀\r\nb\n")

    assert_equal 5, codec.byte_offset("line" => 0, "character" => 3)
    assert_equal({ "line" => 1, "character" => 0 }, codec.position(7))
    assert_raises(ArgumentError) { codec.byte_offset("line" => 0, "character" => 2) }
    assert_equal 5, codec.byte_offset("line" => 0, "character" => 4)
    assert_raises(ArgumentError) { codec.byte_offset("line" => 9, "character" => 0) }
    assert_raises(ArgumentError) { codec.position(6) }
  end

  def test_every_offset_of_every_short_document
    alphabet = ["a", "\u00C0", "\u00BF", "\uFFFF", "\u{10000}", "\r", "\n"]
    (0..4).flat_map { |length| alphabet.repeated_permutation(length).to_a }.each do |characters|
      source = characters.join
      codec = Ibex::LSP::PositionCodec.new(source)
      positions = expected_positions(source)
      actual = (-1..(source.bytesize + 1)).to_h { |offset| [offset, attempt { codec.position(offset).values }] }.compact

      assert_equal positions, actual, source.inspect
      (0..(source.count("\n") + 1)).to_a.product((0..9).to_a) do |line, character|
        expected = positions.key([line, character]) || past_the_end(positions, line, character)
        assert_equal [expected], [attempt { codec.byte_offset("line" => line, "character" => character) }],
                     [source, line, character].inspect
      end
    end
  end

  def test_rejects_negative_positions
    codec = Ibex::LSP::PositionCodec.new("ab\ncd")
    [[-1, 0], [0, -1]].each do |line, character|
      error = assert_raises(ArgumentError) { codec.byte_offset("line" => line, "character" => character) }
      assert_equal "line and character must be non-negative", error.message
    end
  end

  def test_builds_lsp_ranges_from_frontend_spans
    source = "# 😀\n"
    document = Ibex::Frontend::Lexer.new(source, file: "emoji.y").tokenize_document
    span = document.span(2, 6)

    assert_equal(
      { "start" => { "line" => 0, "character" => 2 }, "end" => { "line" => 0, "character" => 4 } },
      Ibex::LSP::PositionCodec.new(source).range(span)
    )
  end

  private

  # The byte offsets of the characters and of the ends of the lines, with the line and the UTF-16 units before them.
  def expected_positions(source)
    return { 0 => [0, 0] } if source.empty?

    start = 0
    lines = source.split("\n", -1)
    lines.each_with_index.with_object({}) do |(line, number), positions|
      text = number == lines.length - 1 ? line : line.delete_suffix("\r")
      (0..text.length).each do |length|
        before = text[0, length]
        positions[start + before.bytesize] = [number, before.encode("UTF-16LE").bytesize / 2]
      end
      start += line.bytesize + 1
    end
  end

  def past_the_end(positions, line, character)
    offset, (_, last) = positions.select { |_, position| position.first == line }.max_by(&:first)
    offset if last && character > last
  end

  def attempt
    yield
  rescue ArgumentError
    nil
  end
end
