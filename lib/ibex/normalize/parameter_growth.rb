# frozen_string_literal: true

module Ibex
  # Finds the calls that make the arguments of a recursive parameterized rule grow without end.
  module NormalizeParameterGrowth
    # @rbs!
    #   type formal = [String, String]
    #   type flow = { from: formal, to: formal, grows: bool, call: Frontend::AST::ParameterizedReference }

    private

    # The rule names around the cycle for each call that passes a formal inside a larger argument, and through which
    # the formal comes back to itself. Without such a call, a recursion only passes a finite set of arguments.
    # @rbs () -> Hash[[Frontend::Location, String], Array[String]]
    def growing_parameter_calls
      flows = parameter_flows
      targets = flows.group_by { |flow| flow.fetch(:from) }
                     .transform_values { |group| group.map { |flow| flow.fetch(:to) }.uniq }
      calls = {} #: Hash[[Frontend::Location, String], Array[String]]
      flows.each do |flow|
        path = formal_path(targets, flow.fetch(:to), flow.fetch(:from)) if flow.fetch(:grows)
        call = flow.fetch(:call)
        calls[[call.loc, call.name]] ||= [flow.fetch(:from), *path].map(&:first) if path
      end
      calls
    end

    # @rbs () -> Array[flow]
    def parameter_flows
      # @type self: Normalizer
      liveness = parameter_formal_liveness
      @parameter_templates.flat_map do |name, rules|
        formals = @parameter_formals.fetch(name)
        items = rules.flat_map { |rule| rule.alternatives.flat_map(&:items) }
        parameter_calls(items, liveness).flat_map { |call| call_flows(name, formals, call) }
      end
    end

    # The calls that every expansion of the items reaches.
    # @rbs (Array[Frontend::AST::item] items, Hash[String, Set[Integer]] liveness) ->
    #   Array[Frontend::AST::ParameterizedReference]
    def parameter_calls(items, liveness)
      items.flat_map do |item|
        next parameter_calls(item_children(item), liveness) unless item.is_a?(Frontend::AST::ParameterizedReference)

        [item, *parameter_calls(item.arguments.values_at(*liveness.fetch(item.name).to_a).compact, liveness)]
      end
    end

    # @rbs (String name, Array[String] formals, Frontend::AST::ParameterizedReference call) -> Array[flow]
    def call_flows(name, formals, call)
      # @type self: Normalizer
      call.arguments.zip(@parameter_formals.fetch(call.name)).flat_map do |argument, target|
        (formals & item_symbols(argument)).map do |formal|
          { from: [name, formal], to: [call.name, target], call: call,
            grows: !argument.is_a?(Frontend::AST::SymbolReference) }
        end
      end
    end

    # @rbs (Frontend::AST::item item) -> Array[String]
    def item_symbols(item)
      return [item.name] if item.is_a?(Frontend::AST::SymbolReference)

      item_children(item).flat_map { |child| item_symbols(child) }
    end

    # @rbs (Frontend::AST::item item) -> Array[Frontend::AST::item]
    def item_children(item)
      case item
      when Frontend::AST::ParameterizedReference then item.arguments
      when Frontend::AST::Group then item.alternatives.flatten
      when Frontend::AST::Optional, Frontend::AST::Star, Frontend::AST::Plus then [item.item]
      when Frontend::AST::SeparatedList then [item.item, item.separator]
      else []
      end
    end

    # @rbs (Hash[formal, Array[formal]] targets, formal from, formal to) -> Array[formal]?
    def formal_path(targets, from, to)
      paths = [[from]] #: Array[Array[formal]]
      seen = { from => true } #: Hash[formal, bool]
      paths.each do |path|
        return path if path.last == to

        targets.fetch(path.fetch(-1), []).each do |target|
          next if seen[target]

          seen[target] = true
          paths << [*path, target]
        end
      end
      nil
    end
  end
end
