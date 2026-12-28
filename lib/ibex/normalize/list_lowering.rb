# frozen_string_literal: true

module Ibex
  # Lowers separated lists to helper productions.
  module NormalizeListLowering
    private

    # @rbs (Frontend::AST::SeparatedList item) -> String
    def expand_separated_list(item)
      # @type self: Normalizer
      base = normalize_item(item.item)
      separator = normalize_item(item.separator)
      build_separated_list(item, base, separator)
    end

    # @rbs (Frontend::AST::SeparatedList item, String base, String separator) -> String
    def build_separated_list(item, base, separator)
      # @type self: Normalizer
      return build_nonempty_list(item, base, separator) if item.nonempty

      helper = new_helper("separated_list", item.loc)
      nonempty = Frontend::AST::SeparatedList.new(item: item.item, separator: item.separator, nonempty: true,
                                                  loc: item.loc)
      list = build_nonempty_list(nonempty, base, separator)
      add_production(helper, [], synthetic_action("[]", item.loc), nil, synthetic_origin(:separated_list, item))
      add_production(helper, [list], synthetic_action("val[0]", item.loc), nil,
                     synthetic_origin(:separated_list, item))
      helper
    end

    # @rbs (Frontend::AST::SeparatedList item, String base, String separator) -> String
    def build_nonempty_list(item, base, separator)
      # @type self: Normalizer
      helper = new_helper("separated_nonempty_list", item.loc)
      add_production(helper, [base], synthetic_action("[val[0]]", item.loc), nil,
                     synthetic_origin(:separated_list, item))
      add_production(helper, [helper, separator, base], synthetic_action("val[0] + [val[2]]", item.loc), nil,
                     synthetic_origin(:separated_list, item))
      helper
    end
  end
end
