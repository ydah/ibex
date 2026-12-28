# frozen_string_literal: true

require_relative "samples"
require_relative "analysis/recognizer"
require_relative "racc_migration/report"
require_relative "racc_migration/checker"
require_relative "racc_migration/harness"

module Ibex
  # Static checks and explicitly generated differential tooling for migration
  # from racc grammar files.
  module RaccMigration
  end
end
