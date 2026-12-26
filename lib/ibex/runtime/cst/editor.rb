# frozen_string_literal: true
# rbs_inline: enabled

require_relative "editing" unless defined?(Ibex::Runtime::CST::Editing)

module Ibex
  module Runtime
    module CST
      class EditConflictError < StandardError; end

      # Applies multiple occurrence-addressed replacements in one path-copying pass.
      class SyntaxEditor
        # @rbs! type element = SyntaxNode | SyntaxToken
        # @rbs! type green = GreenNode | GreenToken
        # @rbs! type edit = [element, green]

        # @rbs @root: SyntaxNode
        # @rbs @edits: Hash[element, green]

        # @rbs (SyntaxNode root) -> void
        def initialize(root)
          @root = root
          edits = {} #: Hash[element, green]
          @edits = edits.compare_by_identity
        end

        # @rbs (element target, green | element replacement) -> self
        def replace(target, replacement)
          raise ArgumentError, "edit target belongs to a different root" unless target.root.equal?(@root)

          green = Editing.green_element(replacement)
          existing = @edits[target]
          if existing && !existing.equal?(green)
            return self if inside_replacement?(target)

            raise EditConflictError, "the same syntax occurrence has conflicting replacements"
          end

          @edits[target] = green
          self
        end

        # @rbs () -> SyntaxNode
        def apply
          replacement = ->(element) { @edits[element] } #: ^(element) -> green?
          green = Editing.rebuild(@root, replacement: replacement) { |_element, rebuilt| rebuilt }
          return @root if green.equal?(@root.green)
          raise TypeError, "a syntax root must remain a GreenNode" unless green.is_a?(GreenNode)

          Editing.red_root(@root, green)
        end

        private

        # @rbs (element element) -> bool
        def inside_replacement?(element)
          parent = element.parent
          while parent
            return true if @edits.key?(parent)

            parent = parent.parent
          end
          false
        end
      end
    end
  end
end
