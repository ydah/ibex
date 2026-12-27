# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  # Renders a grammar diff report for reading. A change shows the parts that differ as removed and added lines.
  module CLIDiffText
    # @rbs!
    #   type diff_text_value = untyped
    #   private def grammar_warning_message: (diff_text_value warning) -> String

    private

    # @rbs (Hash[Symbol, diff_text_value] report) -> void
    def write_diff_text(report)
      %i[symbols rules conflicts warnings].each do |section|
        values = report.fetch(section)
        @stdout.puts("#{section}: +#{values.fetch(:added).length} " \
                     "-#{values.fetch(:removed).length} ~#{values.fetch(:changed).length}")
        diff_text_lines(section, values).each { |line| @stdout.puts("  #{line}") }
      end
      report.fetch(:metrics).except(:warnings).each do |name, change|
        @stdout.puts("#{name}: #{change.fetch(:before)} -> #{change.fetch(:after)}") unless change.fetch(:delta).zero?
      end
    end

    # @rbs (Symbol section, Hash[Symbol, diff_text_value] values) -> Array[String]
    def diff_text_lines(section, values)
      one_sided = { added: "+", removed: "-" }.flat_map do |change, mark|
        values.fetch(change).flat_map do |entry|
          diff_descriptions(section, entry[:id], entry[:value]).map { |text| "#{mark} #{text}" }
        end
      end
      one_sided + values.fetch(:changed).flat_map do |entry|
        before = diff_descriptions(section, entry[:id], entry[:before])
        after = diff_descriptions(section, entry[:id], entry[:after])
        lines = (before - after).map { |text| "- #{text}" } + (after - before).map { |text| "+ #{text}" }
        lines.empty? ? ["~ #{entry[:id]}"] : lines
      end
    end

    # @rbs (Symbol section, String id, diff_text_value value) -> Array[String]
    def diff_descriptions(section, id, value)
      case section
      when :symbols then [diff_symbol_description(id, value)]
      when :rules then value.map { |alternative| diff_alternative_description(id, alternative) }
      when :conflicts then value.map { |resolution| diff_conflict_description(id, resolution) }.uniq
      else value.map { |warning| grammar_warning_message(warning) }.uniq
      end
    end

    # @rbs (String id, diff_text_value resolution) -> String
    def diff_conflict_description(id, resolution)
      chosen = resolution[:chose]
      "#{id} (#{resolution[:by]}#{", #{chosen}" if chosen.is_a?(String)})"
    end

    # @rbs (String id, diff_text_value value) -> String
    def diff_symbol_description(id, value)
      precedence = value[:precedence]
      details = [value[:kind], value[:display_name]&.inspect, value[:semantic_type] && "<#{value[:semantic_type]}>",
                 precedence && "#{precedence[:associativity]} #{precedence[:level]}",
                 value[:start] && "start #{value[:start]}"]
      "#{id} (#{details.compact.join(', ')})"
    end

    # @rbs (String id, diff_text_value alternative) -> String
    def diff_alternative_description(id, alternative)
      rhs = alternative[:rhs].empty? ? "(empty)" : alternative[:rhs].join(" ")
      "#{id}: #{rhs}#{" = #{alternative[:precedence]}" if alternative[:precedence]}"
    end
  end
end
