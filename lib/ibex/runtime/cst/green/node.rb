# frozen_string_literal: true
# rbs_inline: enabled

require_relative "token" unless defined?(Ibex::Runtime::CST::GreenToken)

module Ibex
  module Runtime
    module CST
      # Immutable position-independent syntax node.
      class GreenNode
        # @rbs! type child = GreenNode | GreenToken

        empty_annotations = [] # @type var empty_annotations: Array[SyntaxAnnotation]
        EMPTY_ANNOTATIONS = empty_annotations.freeze #: Array[SyntaxAnnotation]

        attr_reader :kind #: Integer
        attr_reader :children #: Array[child]
        attr_reader :flags #: Integer
        attr_reader :intrinsic_flags #: Integer
        attr_reader :annotations #: Array[SyntaxAnnotation]
        attr_reader :full_width #: Integer
        attr_reader :leading_width #: Integer
        attr_reader :trailing_width #: Integer
        attr_reader :descendant_count #: Integer
        attr_reader :hash #: Integer

        # @rbs (kind: Integer, children: Array[child], ?flags: Integer, ?annotations: Array[SyntaxAnnotation]) -> void
        def initialize(kind:, children:, flags: 0, annotations: EMPTY_ANNOTATIONS)
          @kind = kind
          @children = children.frozen? ? children : children.dup.freeze
          @annotations = annotations.frozen? ? annotations : annotations.dup.freeze
          @intrinsic_flags = flags
          @intrinsic_flags |= Flags::HAS_ANNOTATION unless @annotations.empty?
          summarize_children
          @hash = [@kind, @children, @intrinsic_flags, @annotations].hash
          freeze
        end

        # @rbs () -> String
        def to_source
          source = String.new(encoding: Encoding::BINARY)
          pending = @children.reverse
          until pending.empty?
            child = pending.pop || raise("green source traversal underflow")
            if child.is_a?(GreenNode)
              child.children.reverse_each { |nested| pending << nested }
              next
            end

            child.leading.each { |trivia| source << trivia.text }
            source << child.text
            child.trailing.each { |trivia| source << trivia.text }
          end
          source
        end

        # @rbs (Object? other) -> bool
        def ==(other)
          return false unless other.is_a?(GreenNode) && same_fields?(other)

          same_children?(other.children) || same_tree?(other)
        end
        alias eql? ==

        # @rbs (GreenNode other) -> bool
        def same_fields?(other)
          @hash == other.hash && @kind == other.kind && @intrinsic_flags == other.intrinsic_flags &&
            @annotations == other.annotations && @children.length == other.children.length
        end
        protected :same_fields?

        private

        # @rbs (GreenNode other) -> bool
        def same_tree?(other)
          pending = [[self, other]] #: Array[[child, child]]
          while (left, right = pending.pop)
            next if left.equal?(right)

            if left.is_a?(GreenNode) && right.is_a?(GreenNode)
              return false unless left.same_fields?(right)

              left.children.each_with_index { |child, index| pending << [child, right.children.fetch(index)] }
            else
              return false unless left == right
            end
          end
          true
        end

        # Interned children are the same objects.
        # @rbs (Array[child] others) -> bool
        def same_children?(others)
          index = @children.length
          while index.positive?
            index -= 1
            return false unless @children.fetch(index).equal?(others.fetch(index))
          end
          true
        end

        # The first and the last child with text give the edge widths.
        # @rbs () -> void
        def summarize_children
          flags = @intrinsic_flags
          full_width = leading_width = trailing_width = 0
          descendant_count = 1
          @children.each do |child|
            flags |= child.flags
            descendant_count += child.descendant_count
            width = child.full_width
            next if width.zero?

            leading_width = child.leading_width if full_width.zero?
            trailing_width = child.trailing_width
            full_width += width
          end
          @flags = flags
          @full_width = full_width
          @leading_width = leading_width
          @trailing_width = trailing_width
          @descendant_count = descendant_count
        end
      end
    end
  end
end
