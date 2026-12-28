# frozen_string_literal: true

require_relative "../test_helper"

# Checks what a reader sees in the diagram and not the chosen sizes, so that a change of style needs no change here.
class RailroadLayoutTest < Minitest::Test
  GRAMMAR = <<~GRAMMAR.freeze
    class Layout
    pragma extended
    token ID WIDE
    display WIDE "a name that needs a long box"
    rule
    ## #{'説明の文' * 40}
    list: list ',' item | item |
    item: ID | WIDE '=' ID item
    end
  GRAMMAR
  ROWS = [
    [["nonterminal", "list"], ["terminal", "','"], ["nonterminal", "item"]],
    [%w[nonterminal item]],
    [],
    [%w[terminal ID]],
    [["terminal", "a name that needs a long box"], ["terminal", "'='"], ["terminal", "ID"], ["nonterminal", "item"]]
  ].freeze

  def test_each_row_is_one_unbroken_line_through_its_symbols
    rows = productions(svg)

    assert_equal(ROWS, rows.map { |row| row[:symbols] })
    rows.each do |row|
      position = row[:start]
      row[:parts].each do |from, to|
        assert_equal position, from, row.inspect
        assert_operator to, :>, from, row.inspect
        position = to
      end
      assert_equal position, row[:finish], row.inspect
      assert_equal row[:boxes].map { |from, to| (from + to) / 2 }, row[:labels]
    end
  end

  def test_an_empty_row_shows_epsilon_and_each_row_starts_with_its_number
    rows = productions(svg)

    assert_equal(%w[p0 p1 p2 p3 p4], rows.map { |row| row[:id] })
    rows.each do |row|
      assert_operator row[:id_end], :<, row[:start]
      assert_equal row[:symbols].empty? ? [(row[:start] + row[:finish]) / 2] : [], row[:epsilon]
    end
  end

  def test_boxes_have_room_for_their_labels
    productions(svg).each do |row|
      row[:symbols].zip(row[:boxes]) do |(_kind, label), (from, to)|
        assert_operator to - from, :>, text_width(label), label
      end
    end
  end

  def test_everything_is_on_the_page_and_no_two_rows_overlap
    [GRAMMAR, "class Layout\nrule\nstart: A\nend\n", "class #{'Long' * 30}\nrule\nstart: A\nend\n",
     "class Layout\nrule\n#{'long_' * 30}: A\nend\n", "class Layout\nrule\n#{'long_' * 30}:\nend\n",
     "class Layout\nrule\nstart: #{'A ' * 30}\nend\n",
     "class Layout\nrule\n#{%w[a b c d e f g h].each_cons(2).map { |name, rest| "#{name}: #{rest}\n" }.join}h:\nend\n",
     "class Layout\nrule\nstart: #{Array.new(9) { |count| 'A ' * count }.join('| ')}\nend\n"].each do |source|
      image = svg(source)
      width, height = image[/viewBox="0 0 (\d+ \d+)"/, 1].split.map(&:to_i)
      assert_match(/ width="#{width}" +height="#{height}" /, image.tr("\n", " "))
      texts = image.scan(%r{<text class="(?:diagram-title|rule-name|rule-documentation)" x="(\d+)"[^>]*>([^<]*)</text>})
      texts.each { |x, text| assert_operator x.to_i + text_width(text), :<=, width, text }

      bottom = 0
      productions(image).each do |row|
        assert_operator row[:right], :<, width
        assert_operator row[:top], :>, bottom
        bottom = row[:bottom]
      end
      assert_operator bottom, :<, height
    end
  end

  def test_rule_names_are_above_their_rows
    sections = svg.split('class="rule"').drop(1)

    assert_equal(%w[list item], sections.map { |section| section[%r{class="rule-name"[^>]*>([^<]+)</text>}, 1] })
    assert_equal([3, 2], sections.map { |section| section.scan('class="production"').length })
    sections.each do |section|
      name_y = section[/class="rule-name"[^>]* y="(\d+)"/, 1].to_i
      assert_operator section[/class="production"[^>]*translate\(0 (\d+)\)/, 1].to_i, :>, name_y
    end
  end

  def test_every_element_is_closed
    open_elements = []
    svg.scan(%r{<(/?)([a-z]+)[^>]*?(/?)>}) do |close, name, empty|
      if close == "/"
        assert_equal name, open_elements.pop
      elsif empty.empty?
        open_elements.push(name)
      end
    end

    assert_empty open_elements
    assert svg.end_with?("</svg>\n")
  end

  private

  def svg(source = GRAMMAR)
    ast = Ibex::Frontend::Parser.new(source, file: "layout.y", mode: :extended).parse
    Ibex::Codegen::Railroad.render(Ibex::Normalizer.new(ast, mode: :extended).normalize)
  end

  def productions(image)
    image.split('class="rule"').drop(1).flat_map do |section|
      section_y = section[/translate\(0 (\d+)\)/, 1].to_i
      section.split('<g class="production"').drop(1).map do |row|
        production(row.split("</g>").first, section_y + row[/translate\(0 (\d+)\)/, 1].to_i)
      end
    end
  end

  def production(row, center)
    boxes = row.scan(/<rect [^>]*x="(\d+)" y="-(\d+)" width="(\d+)" height="(\d+)"/).map { |values| values.map(&:to_i) }
    start_x, start_radius = circle(row, "start")
    end_x, end_radius = circle(row, "end")
    assert_equal end_x, circle(row, "end-dot").first
    above, height = boxes.empty? ? [end_radius, end_radius * 2] : boxes.first.values_at(1, 3)
    {
      id: row[%r{class="production-id"[^>]*>([^<]+)</text>}, 1],
      id_end: row[/class="production-id" x="(\d+)"/, 1].to_i,
      start: start_x + start_radius, finish: end_x - end_radius, right: end_x + end_radius,
      top: center - above, bottom: center - above + height
    }.merge(row_symbols(row), row_line(row, boxes.map { |x, _above, width, _height| [x, x + width] }))
  end

  def row_symbols(row)
    kinds = row.scan(/class="symbol (\w+)"/).flatten
    names = row.scan(%r{class="symbol-label"[^>]*>([^<]*)</text>}).flatten.map { |name| name.gsub("&apos;", "'") }
    { symbols: kinds.zip(names), labels: row.scan(/class="symbol-label" x="(\d+)"/).flatten.map(&:to_i),
      epsilon: row.scan(%r{class="epsilon" x="(\d+)"[^>]*>ε</text>}).flatten.map(&:to_i) }
  end

  def row_line(row, boxes)
    tracks = row.scan(/<line [^>]*x1="(-?\d+)" y1="0" x2="(-?\d+)"/).map { |values| values.map(&:to_i) }
    { boxes: boxes, parts: (boxes + tracks).sort }
  end

  def circle(row, name)
    row.match(/<circle class="#{name}" cx="(\d+)" cy="0" r="(\d+)"/).captures.map(&:to_i)
  end

  def text_width(text)
    text.each_char.sum { |character| character.ascii_only? ? 8 : 16 }
  end
end
