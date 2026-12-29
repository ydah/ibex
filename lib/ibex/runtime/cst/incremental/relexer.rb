# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module Runtime
    module CST
      # Result of comparing one fresh lexical pass with the prior token memo.
      class RelexResult
        attr_reader :memo #: TokenMemo
        attr_reader :reused_count #: Integer
        attr_reader :scanned_count #: Integer
        attr_reader :resynchronized_at #: Integer?

        # @rbs (memo: TokenMemo, reused_count: Integer, scanned_count: Integer,
        #   resynchronized_at: Integer?) -> void
        def initialize(memo:, reused_count:, scanned_count:, resynchronized_at:)
          @memo = memo
          @reused_count = reused_count
          @scanned_count = scanned_count
          @resynchronized_at = resynchronized_at
          freeze
        end

        # @rbs () -> Float
        def reused_ratio
          return 0.0 if @memo.tokens.empty?

          @reused_count.fdiv(@memo.tokens.length)
        end
      end

      # Sound Stage-A comparison: scan from the beginning and reuse only exact
      # token/state/boundary matches at both ends of the edited text.
      class Relexer
        # @rbs (TokenMemo previous, TokenMemo current, Array[TextEdit] edits) -> RelexResult
        def self.reconcile(previous, current, edits)
          normalized = TextEdit.normalize(edits)
          return RelexResult.new(memo: current, reused_count: 0, scanned_count: 0, resynchronized_at: nil) if
            normalized.empty?

          damage, delta, resync_boundary = edit_window(normalized)
          tokens = current.tokens.dup
          reused, scanned, resynchronized_at = reuse_tokens(
            previous, current, tokens, damage, delta, resync_boundary
          )
          memo = TokenMemo.new(tokens: tokens, offsets: current.offsets, states: current.states)
          RelexResult.new(
            memo: memo,
            reused_count: reused,
            scanned_count: scanned,
            resynchronized_at: resynchronized_at
          )
        end

        # @rbs (Array[TextEdit] edits) -> [Integer, Integer, Integer]
        def self.edit_window(edits)
          delta = edits.sum { |edit| edit.insert_text.bytesize - edit.delete_length }
          prefix_delta = edits.take(edits.length - 1).sum do |edit|
            edit.insert_text.bytesize - edit.delete_length
          end
          last_edit = edits.last
          [edits.first.start, delta, last_edit.start + prefix_delta + last_edit.insert_text.bytesize]
        end

        # @rbs (TokenMemo previous, TokenMemo current, Array[GreenToken] tokens,
        #   Integer damage, Integer delta, Integer boundary) -> [Integer, Integer, Integer?]
        def self.reuse_tokens(previous, current, tokens, damage, delta, boundary)
          length = current.tokens.length
          suffix = reusable_suffix_length(previous, current, delta, boundary)
          scanned = length - suffix
          prefix = (0...scanned).select do |index|
            current.offsets.fetch(index) < damage && reusable_token?(previous, index, current, index)
          end
          prefix.each { |index| tokens[index] = previous.tokens.fetch(index) }
          tokens.pop(suffix)
          tokens.concat(previous.tokens.last(suffix))
          [prefix.length + suffix, scanned, (scanned if suffix.positive?)]
        end

        # An edit can change the lexer states below the current one, so each token of the suffix is compared.
        # @rbs (TokenMemo previous, TokenMemo current, Integer delta, Integer boundary) -> Integer
        def self.reusable_suffix_length(previous, current, delta, boundary)
          shift = previous.tokens.length - current.tokens.length
          index = current.tokens.length - 1
          while reusable_token?(previous, index + shift, current, index)
            offset = current.offsets.fetch(index)
            break if offset < boundary || previous.offsets.fetch(index + shift) != offset - delta

            index -= 1
          end
          current.tokens.length - 1 - index
        end

        # @rbs (TokenMemo previous, Integer old_index, TokenMemo current, Integer new_index) -> bool
        def self.reusable_token?(previous, old_index, current, new_index)
          return false unless old_index.between?(0, previous.tokens.length - 1)
          return false unless new_index.between?(0, current.tokens.length - 1)

          previous.states.fetch(old_index) == current.states.fetch(new_index) &&
            previous.tokens.fetch(old_index) == current.tokens.fetch(new_index)
        end
        private_class_method :edit_window, :reuse_tokens, :reusable_suffix_length, :reusable_token?
      end
    end
  end
end
