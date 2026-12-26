# frozen_string_literal: true

module Ibex
  # Named-reference collection and validation shared by ordinary and parameterized items.
  module NormalizeNamedReferences
    # @rbs!
    #   type nameable_item = Frontend::AST::SymbolReference | Frontend::AST::ParameterizedReference |
    #     Frontend::AST::Group | Frontend::AST::SeparatedList

    private

    # @rbs (Frontend::AST::Group group) -> void
    def reject_group_named_references(group)
      # @type self: Normalizer
      reference = group.alternatives.flatten.filter_map { |item| named_reference_in(item) }.first
      fail_at(reference.loc, "named references inside EBNF groups are not supported") if reference
    end

    # @rbs (Frontend::AST::item item) -> nameable_item?
    def named_reference_in(item)
      # @type self: Normalizer
      reference = unwrap_reference(item)
      return reference if reference&.named_reference
      return unless reference.is_a?(Frontend::AST::Group)

      reference.alternatives.flatten.filter_map { |child| named_reference_in(child) }.first
    end

    # In extended mode, NAME: at the start of an indented line names a value and does not start a rule.
    # @rbs (String name) -> String
    def undefined_nonterminal_hint(name)
      # @type self: Normalizer
      pairs = @ast.rules.flat_map(&:alternatives).flat_map { |alternative| alternative.items.each_cons(2).to_a }
      _, item = pairs.find do |previous, current|
        current.is_a?(Frontend::AST::SymbolReference) && current.name == name && current.named_reference &&
          previous && previous.loc.line < current.loc.line
      end
      return suggestion(name) unless item

      "; #{name}: on line #{item.loc.line} does not start a rule, because it is indented more than the rule before it"
    end

    # @rbs (Frontend::AST::item item, Array[IR::named_ref] refs, Integer index) -> void
    def add_named_reference(item, refs, index)
      # @type self: Normalizer
      reference = unwrap_reference(item)
      return unless reference

      name = reference.named_reference
      return unless name

      fail_at(reference.loc, "reserved named reference #{name}") if Normalizer::RESERVED_NAMES.include?(name)
      fail_at(reference.loc, "duplicate named reference #{name}") if refs.any? { |entry| entry[:name] == name }
      refs << { name: name, index: index }
    end

    # @rbs (Frontend::AST::item item) -> nameable_item?
    def unwrap_reference(item)
      # @type self: Normalizer
      return unwrap_separated_list_reference(item) if item.is_a?(Frontend::AST::SeparatedList)
      return item if item.is_a?(Frontend::AST::SymbolReference) || item.is_a?(Frontend::AST::ParameterizedReference) ||
                     item.is_a?(Frontend::AST::Group)
      if item.is_a?(Frontend::AST::Optional) || item.is_a?(Frontend::AST::Star) || item.is_a?(Frontend::AST::Plus)
        return unwrap_reference(item.item)
      end

      nil
    end

    # @rbs (Frontend::AST::SeparatedList list) -> nameable_item?
    def unwrap_separated_list_reference(list)
      # @type self: Normalizer
      inner = unwrap_reference(list.item)
      return inner unless list.named_reference

      fail_at(inner.loc, "separated list already has the name #{list.named_reference}") if inner&.named_reference
      list
    end
  end
end
