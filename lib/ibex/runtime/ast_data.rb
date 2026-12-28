# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module Runtime
    # Builds Data classes on Ruby 3.2+ and an immutable Struct-compatible
    # fallback on older supported Rubies.
    module ASTData
      # A node without fields. Struct needs at least one member on the Rubies that have no Data.
      class EmptyNode
        # @rbs () -> Array[Symbol]
        def self.members = []

        # @rbs () -> void
        def initialize = freeze

        # @rbs () -> Array[Symbol]
        def members = []

        # @rbs () -> Hash[Symbol, Object?]
        def to_h = {}

        # @rbs (Array[Symbol]? _keys) -> Hash[Symbol, Object?]
        def deconstruct_keys(_keys) = {}

        # @rbs (Object? other) -> bool
        def ==(other) = other.instance_of?(self.class)
        alias eql? ==

        # @rbs () -> Integer
        def hash = self.class.hash

        # @rbs () -> String
        def inspect = "#<struct #{self.class}>"
      end

      # @rbs (*Symbol members) -> singleton(Object)
      def define(*members)
        return ::Data.define(*members) if defined?(::Data)

        if members.empty?
          empty = Class.new(EmptyNode) #: singleton(EmptyNode)
          return empty
        end

        immutable = Module.new
        immutable.send(:define_method, :initialize) do |*arguments, **keywords|
          super(*arguments, **keywords)
          freeze
        end
        Struct.new(*members, keyword_init: true).tap { |node| node.prepend(immutable) }
      end
      module_function :define
    end
  end
end
