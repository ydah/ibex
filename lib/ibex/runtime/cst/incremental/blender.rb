# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module Runtime
    module CST
      # A Green nonterminal that can replace its old LR shift/reduce sequence.
      class ReusableSubtree
        attr_reader :green #: GreenNode
        attr_reader :lhs #: Integer
        attr_reader :left_state #: Integer
        attr_reader :left_states #: Array[Integer?]
        attr_reader :previous_trailing #: Array[GreenTrivia]

        # @rbs (green: GreenNode, lhs: Integer, left_state: Integer, left_states: Array[Integer?],
        #   previous_trailing: Array[GreenTrivia]) -> void
        def initialize(green:, lhs:, left_state:, left_states:, previous_trailing:)
          @green = green
          @lhs = lhs
          @left_state = left_state
          @left_states = left_states.dup.freeze
          @previous_trailing = previous_trailing.dup.freeze
          freeze
        end
      end

      # A state-aware token source that substitutes validated old subtrees.
      class Blender
        class Candidate
          attr_reader :green #: GreenNode
          attr_reader :preorder #: Integer
          attr_reader :left_state #: Integer
          attr_reader :token_count #: Integer

          # @rbs (green: GreenNode, preorder: Integer, left_state: Integer, token_count: Integer) -> void
          def initialize(green:, preorder:, left_state:, token_count:)
            @green = green
            @preorder = preorder
            @left_state = left_state
            @token_count = token_count
            freeze
          end
        end

        UNSAFE_FLAGS = Flags::CONTAINS_ERROR | Flags::CONTAINS_MISSING | Flags::CONTAINS_SKIPPED #: Integer

        attr_reader :reused_descendants #: Integer
        attr_reader :decomposed_nodes #: Integer
        attr_reader :fallback_reason #: Symbol?

        # @rbs @old_root: SyntaxNode
        # @rbs @parse_memo: ParseMemo
        # @rbs @lexed: LexedSyntax
        # @rbs @edits: Array[TextEdit]
        # @rbs @max_decomposed_nodes: Integer
        # @rbs @enabled: bool
        # @rbs @candidates: Hash[Integer, Array[Candidate]]
        # @rbs @new_offsets: Hash[Integer, Integer]
        # @rbs @old_tokens: Array[GreenToken]
        # @rbs @mismatches: Hash[Integer, Array[Integer]]
        # @rbs @token_index: Integer

        # @rbs (old_root: SyntaxNode, parse_memo: ParseMemo, lexed: LexedSyntax, edits: Array[TextEdit],
        #   max_decomposed_nodes: Integer, ?enabled: bool) -> void
        def initialize(old_root:, parse_memo:, lexed:, edits:, max_decomposed_nodes:, enabled: true)
          @old_root = old_root
          @parse_memo = parse_memo
          @lexed = lexed
          @edits = TextEdit.normalize(edits)
          @max_decomposed_nodes = max_decomposed_nodes
          @enabled = enabled
          @candidates = {} #: Hash[Integer, Array[Candidate]]
          @new_offsets = offset_index(@lexed.memo.offsets)
          @old_tokens = [] #: Array[GreenToken]
          @mismatches = {} #: Hash[Integer, Array[Integer]]
          @token_index = 0
          @reused_descendants = 0
          @decomposed_nodes = 0
          @fallback_reason = nil #: Symbol?
          build_candidates if @enabled && reusable_root?
        end

        # Return the next token or a whole nonterminal valid in the current LR state.
        # @rbs (Integer state) -> (Array[Object?] | ReusableSubtree | false)
        def next_for_state(state)
          subtree = take_subtree(@token_index, state)
          return subtree if subtree

          token = @lexed.raw_tokens[@token_index]
          return false unless token

          @token_index += 1
          token
        end

        # Return a nonterminal that starts with the token returned last and is valid in the current LR state.
        # @rbs (Integer state) -> ReusableSubtree?
        def subtree_from_last_token(state) = take_subtree(@token_index - 1, state)

        # @rbs () -> Integer
        def token_count = @lexed.memo.tokens.length

        private

        # @rbs (Integer token_index, Integer state) -> ReusableSubtree?
        def take_subtree(token_index, state)
          candidate = @candidates[token_index]&.find { |item| item.left_state == state }
          return unless candidate

          @token_index = token_index + candidate.token_count
          @reused_descendants += candidate.green.descendant_count
          reusable_subtree(candidate, token_index)
        end

        # @rbs (Candidate candidate, Integer token_index) -> ReusableSubtree
        def reusable_subtree(candidate, token_index)
          node = candidate.green
          ReusableSubtree.new(
            green: node,
            lhs: @old_root.kinds.nonterminal_of(node.kind),
            left_state: candidate.left_state,
            left_states: @parse_memo.slice(candidate.preorder, node),
            previous_trailing: previous_trailing(token_index)
          )
        end

        # @rbs () -> bool
        def reusable_root?
          @old_root.green.flags.nobits?(UNSAFE_FLAGS) &&
            @parse_memo.left_states.length == @old_root.green.descendant_count
        end

        # @rbs () -> void
        def build_candidates
          @old_tokens = green_tokens(@old_root.green)
          walk(@old_root.green)
          @candidates.each_value do |values|
            values.sort_by! { |candidate| -candidate.green.descendant_count }
          end
        rescue ResourceLimitError
          @candidates.clear
          @fallback_reason = :decomposition_budget
        end

        # @rbs (GreenNode root) -> Array[GreenToken]
        def green_tokens(root)
          tokens = [] #: Array[GreenToken]
          pending = [root] #: Array[GreenNode | GreenToken]
          while (element = pending.pop)
            element.is_a?(GreenToken) ? tokens << element : pending.concat(element.children.reverse)
          end
          tokens
        end

        # Visit nodes in postorder so that inner candidates are added first.
        # @rbs (GreenNode root) -> void
        def walk(root)
          preorder = offset = token_index = 0
          pending = [root] #: Array[GreenNode | GreenToken | [GreenNode, Integer, Integer, Integer]]
          while (element = pending.pop)
            case element
            when Array
              node, node_preorder, start_offset, start_token = element
              add_candidate(node, node_preorder, start_offset, start_token, token_index)
              next
            when GreenToken
              offset += element.full_width
              token_index += 1
            else
              consume_decomposition_budget!
              pending << [element, preorder, offset, token_index]
              pending.concat(element.children.reverse)
            end
            preorder += 1
          end
        end

        # @rbs (GreenNode node, Integer preorder, Integer old_offset, Integer start_token, Integer end_token) -> void
        def add_candidate(node, preorder, old_offset, start_token, end_token)
          return unless reusable_node?(node, old_offset)

          new_offset = translated_offset(old_offset)
          new_index = @new_offsets[new_offset]
          token_count = end_token - start_token
          return unless new_index && token_count.positive?
          return unless matching_tokens?(start_token, new_index, token_count)
          return unless matching_follow_token?(end_token, new_index + token_count)

          left_state = @parse_memo.left_state(preorder)
          return unless left_state

          empty = [] #: Array[Candidate]
          (@candidates[new_index] ||= empty) << Candidate.new(
            green: node, preorder: preorder, left_state: left_state, token_count: token_count
          )
        end

        # @rbs (GreenNode node, Integer old_offset) -> bool
        def reusable_node?(node, old_offset)
          node.full_width.positive? &&
            node.flags.nobits?(UNSAFE_FLAGS) &&
            @old_root.kinds.nonterminal?(node.kind) &&
            outside_damage?(old_offset, old_offset + node.full_width)
        end

        # @rbs (Integer start_offset, Integer finish_offset) -> bool
        def outside_damage?(start_offset, finish_offset)
          @edits.none? do |edit|
            edit.start < finish_offset && edit.start + edit.delete_length > start_offset
          end
        end

        # @rbs (Integer old_offset) -> Integer
        def translated_offset(old_offset)
          delta = @edits.sum do |edit|
            edit.start + edit.delete_length <= old_offset ? edit.insert_text.bytesize - edit.delete_length : 0
          end
          old_offset + delta
        end

        # @rbs (Integer old_index, Integer new_index, Integer count) -> bool
        def matching_tokens?(old_index, new_index, count)
          mismatches = (@mismatches[new_index - old_index] ||= next_mismatches(new_index - old_index))
          mismatches.fetch(old_index) >= old_index + count
        end

        # For each old token, find the first token from there on that differs at the shifted new index.
        # @rbs (Integer shift) -> Array[Integer]
        def next_mismatches(shift)
          mismatch = @old_tokens.length
          @old_tokens.each_index.reverse_each.map do |index|
            new_index = index + shift
            same = new_index >= 0 && @old_tokens.fetch(index).equal?(@lexed.memo.tokens[new_index])
            same ? mismatch : (mismatch = index)
          end.reverse
        end

        # @rbs (Integer old_index, Integer new_index) -> bool
        def matching_follow_token?(old_index, new_index)
          old_follow = @old_tokens[old_index]
          new_follow = @lexed.memo.tokens[new_index]
          old_follow && new_follow ? old_follow.equal?(new_follow) : false
        end

        # @rbs (Integer token_index) -> Array[GreenTrivia]
        def previous_trailing(token_index)
          location = @lexed.raw_tokens.fetch(token_index).fetch(2)
          return [] unless location.is_a?(Hash)

          value = location[:cst_previous_trailing]
          value.is_a?(Array) ? value.grep(GreenTrivia) : []
        end

        # @rbs (Array[Integer] offsets) -> Hash[Integer, Integer]
        def offset_index(offsets)
          result = {} #: Hash[Integer, Integer]
          offsets.each_with_index { |offset, index| result[offset] ||= index }
          result
        end

        # @rbs () -> void
        def consume_decomposition_budget!
          @decomposed_nodes += 1
          return if @decomposed_nodes <= @max_decomposed_nodes

          raise ResourceLimitError.new(
            resource: :incremental_decomposed_nodes,
            limit: @max_decomposed_nodes,
            observed: @decomposed_nodes,
            state: nil,
            location: nil
          )
        end
      end
    end
  end
end
