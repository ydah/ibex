# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  # Renders line changes as a unified diff, aligned on lines that occur once on both sides.
  module LineDiff
    CONTEXT = 3 #: Integer
    NO_NEWLINE = "\n\\ No newline at end of file\n" #: String

    # @rbs!
    #   type edit = [String, String]
    #   type pair = [Integer, Integer]

    class << self
      # @rbs (String label, String before, String after) -> String
      def unified(label, before, after)
        edits = edits(before.b.lines, after.b.lines)
        output = +"".b
        position = 0
        old_line = new_line = 1
        hunk_ranges(edits).each do |range|
          old_line += range.begin - position
          new_line += range.begin - position
          hunk = edits[range] || []
          removed = hunk.count { |tag, _line| tag != "+" }
          added = hunk.count { |tag, _line| tag != "-" }
          output << "@@ -#{span(old_line, removed)} +#{span(new_line, added)} @@\n"
          hunk.each { |tag, line| output << tag << line << (line.end_with?("\n") ? "" : NO_NEWLINE) }
          old_line += removed
          new_line += added
          position = range.end
        end
        output.empty? ? output : "--- #{label}\n+++ #{label}\n".b + output
      end

      private

      # @rbs (Integer start, Integer count) -> String
      def span(start, count) = "#{count.zero? ? start - 1 : start},#{count}"

      # @rbs (Array[String] before, Array[String] after) -> Array[edit]
      def edits(before, after)
        result = [] #: Array[edit]
        old_index = new_index = 0
        finish = [before.length, after.length] #: pair
        (matches(before, after) + [finish]).each do |old_match, new_match|
          (old_index...old_match).each { |index| result << ["-", before.fetch(index)] }
          (new_index...new_match).each { |index| result << ["+", after.fetch(index)] }
          result << [" ", before.fetch(old_match)] if old_match < before.length
          old_index = old_match + 1
          new_index = new_match + 1
        end
        result
      end

      # @rbs (Array[edit] edits) -> Array[Range[Integer]]
      def hunk_ranges(edits)
        changed = edits.each_index.reject { |index| edits.fetch(index).first == " " }
        changed.slice_when { |left, right| right - left > (2 * CONTEXT) + 1 }.map do |indexes|
          [indexes.first.to_i - CONTEXT, 0].max...[indexes.last.to_i + CONTEXT + 1, edits.length].min
        end
      end

      # Find the pairs of equal lines that stay in order.
      # @rbs (Array[String] before, Array[String] after) -> Array[pair]
      def matches(before, after)
        pairs = [] #: Array[pair]
        pending = [[0, before.length, 0, after.length]] #: Array[[Integer, Integer, Integer, Integer]]
        while (old_start, old_end, new_start, new_end = pending.pop)
          while old_start < old_end && new_start < new_end && before[old_start] == after[new_start]
            pairs << [old_start, new_start]
            old_start += 1
            new_start += 1
          end
          while old_start < old_end && new_start < new_end && before[old_end - 1] == after[new_end - 1]
            old_end -= 1
            new_end -= 1
            pairs << [old_end, new_end]
          end
          anchors = increasing(unique_pairs(before, after, old_start...old_end, new_start...new_end))
          next if anchors.empty?

          pairs.concat(anchors)
          finish = [old_end, new_end] #: pair
          (anchors + [finish]).each do |old_anchor, new_anchor|
            pending << [old_start, old_anchor, new_start, new_anchor]
            old_start = old_anchor + 1
            new_start = new_anchor + 1
          end
        end
        pairs.sort
      end

      # @rbs (Array[String] before, Array[String] after, Range[Integer] old_range, Range[Integer] new_range) ->
      #   Array[pair]
      def unique_pairs(before, after, old_range, new_range)
        old_lines = unique_lines(before, old_range)
        new_lines = unique_lines(after, new_range)
        old_lines.filter_map { |line, index| (match = new_lines[line]) && [index, match] }
      end

      # @rbs (Array[String] lines, Range[Integer] range) -> Hash[String, Integer]
      def unique_lines(lines, range)
        range.group_by { |index| lines.fetch(index) }.select { |_line, indexes| indexes.one? }.transform_values(&:first)
      end

      # Keep the longest run of pairs whose second members increase.
      # @rbs (Array[pair] pairs) -> Array[pair]
      def increasing(pairs)
        tails = [] #: Array[Integer]
        previous = pairs.each_with_index.map do |(_old, new), index|
          pile = tails.bsearch_index { |tail| pairs.fetch(tail).last > new } || tails.length
          tails[pile] = index
          pile.zero? ? nil : tails.fetch(pile - 1)
        end
        result = [] #: Array[pair]
        index = tails.last
        while index
          result.unshift(pairs.fetch(index))
          index = previous.fetch(index)
        end
        result
      end
    end
  end
end
