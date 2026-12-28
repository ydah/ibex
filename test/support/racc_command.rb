# frozen_string_literal: true

# Starting a process can take seconds on JRuby, so the racc command is looked up once.
module RaccCommand
  def self.installed?
    @installed = system("racc", "--version", out: File::NULL, err: File::NULL) if @installed.nil?
    @installed
  end
end
