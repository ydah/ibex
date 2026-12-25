# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  # Gives every spelling of one quoted token, such as `'+'` and `"+"`, the name that the grammar uses first.
  module NormalizeLiteralNames
    NAME_MEMBERS = %i[name names symbols sync_tokens token precedence].freeze #: Array[Symbol]

    # @rbs (Frontend::AST::Root ast) -> Frontend::AST::Root
    def self.unify(ast)
      spellings = {} #: Hash[String, Array[String]]
      unified = rewrite(ast, spellings, false)
      spellings.each_value.all?(&:one?) ? ast : unified
    end

    # @rbs (untyped node, Hash[String, Array[String]] spellings, bool named) -> untyped
    def self.rewrite(node, spellings, named)
      case node
      when Struct
        members = node.each_pair.to_h do |member, value|
          [member, member == :loc ? value : rewrite(value, spellings, NAME_MEMBERS.include?(member))]
        end
        node.class.__send__(:new, **members)
      when Array then node.map { |item| rewrite(item, spellings, named) }
      when String then named && node.start_with?("'", '"') ? first_spelling(node, spellings) : node
      else node
      end
    end
    private_class_method :rewrite

    # @rbs (String name, Hash[String, Array[String]] spellings) -> String
    def self.first_spelling(name, spellings)
      known = spellings[value(name)] ||= [] #: Array[String]
      known << name unless known.include?(name)
      known.fetch(0)
    end
    private_class_method :first_spelling

    # The string that Ruby reads, or the spelling itself if it needs evaluation.
    # @rbs (String name) -> String
    def self.value(name)
      body = name[1...-1].to_s
      return body.gsub(/\\([\\'])/) { Regexp.last_match(1).to_s } if name.start_with?("'")
      return name if body.match?(/#[{$@]/)

      body.include?("\\") ? name.undump : body
    rescue RuntimeError
      name
    end
    private_class_method :value
  end
end
