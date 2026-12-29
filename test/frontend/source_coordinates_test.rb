# frozen_string_literal: true

require_relative "../test_helper"

# Counts every coordinate again from the text before it.
class FrontendSourceCoordinatesTest < Minitest::Test
  SOURCES = ["", "\n", "ab\ncd", "a\r\nb\n\n", "é\nあい\n😀x\n", "aé", "あ\r\n#",
             "\u0800\u{10000}\u07ff\u0080\u007f\uffff!"].freeze

  def test_a_cursor_reads_the_character_at_every_offset
    SOURCES.each do |source|
      (0..source.length).each do |index|
        cursor = cursor_at(source, index)
        assert_equal source[index..], cursor.rest, source
        assert_equal index == source.length, cursor.eof?, source
        (-index..(source.length - index + 1)).each do |offset|
          expected = source[index + offset]
          assert cursor.peek(offset) == expected, "#{source.inspect}: #{offset} from #{index}"
        end
      end
    end
  end

  def test_a_cursor_position_counts_lines_characters_and_bytes
    SOURCES.each do |source|
      (0..(source.length + 2)).each do |index|
        cursor = cursor_at(source, index)
        assert_equal coordinates(source, [index, source.length].min),
                     [cursor.byte_offset, cursor.line, cursor.column], source
        assert_equal [cursor.line, cursor.column], [cursor.location.line, cursor.location.column]
        assert_equal cursor.byte_offset, cursor.position.byte_offset
      end
    end
  end

  def test_a_document_converts_every_byte_offset_both_ways
    grammar = "class P # é\r\nrule\n\n\ts: 'あ' {😀}\nend"
    document = Ibex::Frontend::Parser.new(grammar, file: "p.y").parse_document
    starts = (0..grammar.length).to_h { |index| [grammar[0...index].bytesize, index] }
    (0..grammar.bytesize).each do |byte|
      unless starts.key?(byte)
        assert_raises(ArgumentError) { document.position_at(byte) }
        next
      end
      position = document.position_at(byte)
      assert_equal coordinates(grammar, starts[byte]), [position.byte_offset, position.line, position.column]
      assert_equal byte, document.byte_offset_at(position.line, position.column)
      assert_equal grammar.byteslice(0, byte), document.slice(document.span(0, byte))
    end
  end

  def test_a_document_rejects_coordinates_outside_the_source
    document = Ibex::Frontend::Parser.new("class P\nrule\ns: A\nend", file: "p.y").parse_document
    [[0, 1], [1, 0], [5, 1], [1, 9], [4, 5]].each do |line, column|
      assert_raises(ArgumentError, "#{line}:#{column}") { document.byte_offset_at(line, column) }
    end
    [-1, 22].each { |byte| assert_raises(ArgumentError, byte.to_s) { document.position_at(byte) } }
    other = Ibex::Frontend::Parser.new("class P\nrule\ns: A\nend", file: "q.y").parse_document
    assert_raises(ArgumentError) { document.slice(other.span(0, 1)) }
  end

  private

  def cursor_at(source, index)
    Ibex::Frontend::SourceCursor.new(source, "source.y").tap { |cursor| cursor.advance(index) }
  end

  def coordinates(source, index)
    before = source[0...index]
    [before.bytesize, before.count("\n") + 1, before.length - (before.rindex("\n") || -1)]
  end
end
