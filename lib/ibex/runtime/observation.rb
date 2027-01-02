# frozen_string_literal: true
# rbs_inline: enabled

require_relative "event" unless defined?(Ibex::Runtime::Event)

module Ibex
  module Runtime
    # Registration and ordered synchronous dispatch for parser observers.
    module Observation
      # Opaque identity returned by Parser#observe.
      class Subscription
        class << self
          private

          # @rbs () -> Subscription
          def new
            super.freeze
          end

          # @rbs () -> Subscription
          # rubocop:disable Lint/UselessMethodDefinition -- explicit override keeps runtime and generated RBS private.
          def allocate
            super
          end
          # rubocop:enable Lint/UselessMethodDefinition
        end
      end

      # Without steps, the observer gets no shift and reduce events, and the parser does not build them for it.
      # @rbs (?steps: bool) { (Event) -> void } -> Subscription
      def observe(steps: true, &observer)
        __send__(:ensure_runtime_initialized!)
        raise ArgumentError, "observe requires a block" unless observer

        @runtime_observation_mutex.synchronize do
          ensure_observation_thread!
          @runtime_fast_path = false
          subscription = Subscription.__send__(:new)
          @runtime_observers ||= {} #: Hash[Subscription, Proc]
          @runtime_observers[subscription] = observer
          if steps
            @runtime_step_observers ||= {} #: Hash[Subscription, Proc]
            @runtime_step_observers[subscription] = observer
          end
          subscription
        end
      end

      # @rbs (Subscription subscription) -> bool
      def unobserve(subscription)
        __send__(:ensure_runtime_initialized!)
        @runtime_observation_mutex.synchronize do
          ensure_observation_thread!
          observers = @runtime_observers
          next false unless observers

          removed = !observers.delete(subscription).nil?
          @runtime_observers = nil if observers.empty?
          step_observers = @runtime_step_observers
          if step_observers
            step_observers.delete(subscription)
            @runtime_step_observers = nil if step_observers.empty?
          end
          removed
        end
      end

      private

      # @rbs (Symbol type, Hash[Object?, Object?] data, ?observers: Array[Proc]?) -> void
      def emit_runtime_event(type, data, observers: runtime_observer_snapshot)
        return unless observers

        @runtime_event_sequence += 1
        event = Event.new(type: type, sequence: @runtime_event_sequence, data: data)
        observers.each { |observer| observer.call(event) }
      end

      # @rbs () -> Array[Proc]?
      def runtime_observer_snapshot
        @runtime_observers&.values
      end

      # @rbs () -> void
      def ensure_observation_thread!
        return if @driver_status == :idle || @runtime_driver_thread == Thread.current

        raise ThreadError, "parser observers cannot be changed from another thread while a driver is active"
      end
    end
  end
end
