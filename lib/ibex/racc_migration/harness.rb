# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module RaccMigration
    # Emits, but never executes, a subprocess-separated differential harness.
    class Harness
      LITERAL_TOKEN = /\A(?::\w+|'[^'\\]*'|"[^"\\#]*")\z/ #: Regexp
      ATTEMPTS = 4 #: Integer
      private_constant :ATTEMPTS
      CLASS_NAME = /\A[A-Z]\w*(?:::[A-Z]\w*)*\z/ #: Regexp

      # @rbs (String class_name, ?cases: Array[String]) -> String
      def self.generate(class_name, cases: [])
        raise ArgumentError, "invalid parser class name #{class_name.inspect}" unless class_name.match?(CLASS_NAME)

        source = template.sub("__PARSER_CLASS_NAME__", class_name.dump)
        return source if cases.empty?

        source.sub(/^  # \{ name: "example".*$/) { cases.map { |test_case| "  #{test_case}" }.join(",\n") }
      end

      # Ruby source of one case for each generated sentence. The value of a token is its text.
      # @rbs (IR::Grammar grammar, count: Integer) -> Array[String]
      def self.sample_cases(grammar, count:)
        render_cases(grammar, "sample", sample_sentences(grammar, count * ATTEMPTS).first(count))
      end

      # Sentences with one token removed, added, or replaced, so that the grammar does not derive them.
      # @rbs (IR::Grammar grammar, count: Integer) -> Array[String]
      def self.invalid_cases(grammar, count:)
        random = Random.new(0)
        names = grammar.terminals.reject(&:reserved).map(&:name)
        recognizer = Analysis::Recognizer.new(grammar)
        changed = sample_sentences(grammar, count).cycle(ATTEMPTS * 3).lazy.map do |sentence|
          change_token(sentence, names, random)
        end
        render_cases(grammar, "invalid", changed.uniq.reject { |tokens| recognizer.accept?(tokens) }.first(count))
      end

      # @rbs (IR::Grammar grammar, Integer count) -> Array[Array[String]]
      def self.sample_sentences(grammar, count) = Samples.new(grammar, strategy: :coverage).generate(count: count).uniq
      private_class_method :sample_sentences

      # @rbs (Array[String] sentence, Array[String] names, Random random) -> Array[String]
      def self.change_token(sentence, names, random)
        position = random.rand(sentence.length + 1)
        added = names.sample(random.rand(2), random: random)
        [*sentence.take(position), *added, *sentence.drop(position + random.rand(2))]
      end
      private_class_method :change_token

      # @rbs (IR::Grammar grammar, String label, Array[Array[String]] sentences) -> Array[String]
      def self.render_cases(grammar, label, sentences)
        sentences.each_with_index.map do |sentence, index|
          tokens = sentence.map { |name| sample_token(grammar, name) }
          "{ name: \"#{label} #{index + 1}\", tokens: [#{tokens.join(', ')}] }"
        end
      end
      private_class_method :render_cases

      # @rbs (IR::Grammar grammar, String name) -> String
      def self.sample_token(grammar, name)
        literal = name.start_with?("'", '"')
        token = grammar.conversions[name] || (literal ? name : ":#{name}")
        token = "{ code: #{token.dump} }" unless token.match?(LITERAL_TOKEN)
        "[#{token}, #{literal ? name : name.dump}]"
      end
      private_class_method :sample_token

      # @rbs () -> String
      def self.template
        <<~'RUBY'
          #!/usr/bin/env ruby
          # frozen_string_literal: true

          # Generated migration differential harness.
          # Running this file executes both generated parsers and all grammar
          # user code in child Ruby processes. Review the grammar and CASES,
          # then run this only in an isolation boundary you trust.

          require "rbconfig"
          require "tempfile"
          require "tmpdir"

          PARSER_CLASS = __PARSER_CLASS_NAME__
          TIMEOUT_SECONDS = 15
          MAX_OUTPUT_BYTES = 1_048_576
          CASES = [
            # { name: "example", tokens: [[:TOKEN, "value"], ["+", nil], [{ code: "Lexer::NUMBER" }, 1]] }
          ].freeze

          CHILD_RUNNER = <<~'CHILD'
            finish = lambda do |outcome|
              outcome = outcome.map { |item| item.is_a?(String) ? item.gsub(/0x\h+/, "0x") : item }
              puts "IBEX_HARNESS_RESULT=#{[Marshal.dump(outcome)].pack("m0")}"
            end
            begin
              load ARGV.fetch(0)
              parser_class = ARGV.fetch(1).split("::").inject(Object) { |scope, name| scope.const_get(name, false) }
              tokens = Marshal.load(ARGV.fetch(2).unpack1("m0")).map do |token, *value|
                [token.is_a?(Hash) ? parser_class.class_eval(token.fetch(:code)) : token, *value]
              end
              parser = parser_class.new
              parser.define_singleton_method(:next_token) { tokens.shift }
              finish.call([:ok, parser.do_parse.inspect])
            rescue StandardError => error
              if (error.class.ancestors.map(&:name) & %w[Racc::ParseError Ibex::Runtime::ParseError]).empty?
                finish.call([:error, error.class.name, error.message])
              else
                # The runtimes word their own messages differently.
                own = error.message.match?(/\A(?:parse error on value |.*:\d+:\d+: unexpected )/)
                finish.call([:rejected, { tokens_left: tokens.length }, own ? nil : error.message])
              end
            end
          CHILD

          def terminate(pid)
            Process.kill("TERM", pid)
          rescue Errno::ESRCH
            nil
          ensure
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 0.5
            while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
              waited = Process.waitpid2(pid, Process::WNOHANG)
              return waited.last if waited

              sleep 0.01
            end
            Process.kill("KILL", pid)
            Process.waitpid2(pid).last
          end

          def run_command(*command)
            Tempfile.create("migration-stdout") do |stdout|
              Tempfile.create("migration-stderr") do |stderr|
                pid = Process.spawn(*command, out: stdout, err: stderr)
                deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT_SECONDS
                status = nil
                until status
                  waited = Process.waitpid2(pid, Process::WNOHANG)
                  status = waited.last if waited
                  break if status
                  if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
                    status = terminate(pid)
                    stdout.rewind
                    stderr.rewind
                    return [
                      stdout.read(MAX_OUTPUT_BYTES) || "", stderr.read(MAX_OUTPUT_BYTES) || "", status, true, false
                    ]
                  end
                  if stdout.size > MAX_OUTPUT_BYTES || stderr.size > MAX_OUTPUT_BYTES
                    status = terminate(pid)
                    stdout.rewind
                    stderr.rewind
                    return [
                      stdout.read(MAX_OUTPUT_BYTES) || "", stderr.read(MAX_OUTPUT_BYTES) || "", status, false, true
                    ]
                  end
                  sleep 0.01
                end
                stdout.rewind
                stderr.rewind
                [
                  stdout.read(MAX_OUTPUT_BYTES) || "", stderr.read(MAX_OUTPUT_BYTES) || "", status, false,
                  stdout.size > MAX_OUTPUT_BYTES || stderr.size > MAX_OUTPUT_BYTES
                ]
              end
            end
          end

          def compile!(label, *command)
            stdout, stderr, status, timed_out, output_limited = run_command(*command)
            abort "#{label} generation timed out" if timed_out
            abort "#{label} generation exceeded #{MAX_OUTPUT_BYTES} output bytes" if output_limited
            return if status.success?

            abort "#{label} generation failed\n#{stdout}#{stderr}"
          end

          def observe(parser_path, tokens)
            payload = [Marshal.dump(tokens)].pack("m0")
            stdout, stderr, status, timed_out, output_limited = run_command(
              RbConfig.ruby, "-e", CHILD_RUNNER, parser_path, PARSER_CLASS, payload
            )
            return { timeout: true } if timed_out
            return { output_limit: MAX_OUTPUT_BYTES } if output_limited

            lines = stdout.lines
            marker = lines.reverse.find { |line| line.start_with?("IBEX_HARNESS_RESULT=") }
            unless status.success? && marker
              return {
                infrastructure_error: File.basename(parser_path),
                status: status.exitstatus,
                stdout: stdout,
                stderr: stderr
              }
            end
            outcome = marker && Marshal.load(marker.split("=", 2).last.strip.unpack1("m0"))
            {
              status: status.exitstatus,
              outcome: outcome,
              stdout: lines.reject { |line| line.equal?(marker) }.join,
              stderr: stderr.lines.grep_v(/:\d+: warning: /).join
            }
          end

          abort "add at least one reviewed entry to CASES before running the harness" if CASES.empty?
          abort "usage: ruby #{$PROGRAM_NAME} GRAMMAR" if ARGV.empty?
          grammar = File.expand_path(ARGV.fetch(0))
          abort "grammar file does not exist: #{grammar}" unless File.file?(grammar)
          racc = ENV.fetch("RACC", "racc")
          ibex = ENV.fetch("IBEX", "ibex")

          failures = 0
          Dir.mktmpdir("ibex-migration-harness-") do |directory|
            racc_parser = File.join(directory, "racc_parser.rb")
            ibex_parser = File.join(directory, "ibex_parser.rb")
            compile!("racc", racc, "-o", racc_parser, grammar)
            compile!("ibex", ibex, "-E", "-o", ibex_parser, grammar)

            CASES.each do |test_case|
              name = test_case.fetch(:name)
              tokens = test_case.fetch(:tokens)
              expected = observe(racc_parser, tokens)
              actual = observe(ibex_parser, tokens)
              if expected == actual
                puts "ok #{name}"
              else
                failures += 1
                warn "difference #{name}"
                warn "  racc: #{expected.inspect}"
                warn "  ibex: #{actual.inspect}"
              end
            end
          end
          exit(failures.zero? ? 0 : 1)
        RUBY
      end
      private_class_method :template
    end
  end
end
