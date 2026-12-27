# frozen_string_literal: true
# rbs_inline: enabled

require_relative "coverage/runtime_event_validator"
require_relative "coverage/event_stream"
require_relative "coverage/report"
require_relative "coverage/collector"
require_relative "coverage/missing_productions"

module Ibex
  # Deterministic state and production coverage derived from runtime event streams.
  module Coverage
  end
end
