# frozen_string_literal: true

require_relative "../test_helper"
require "open3"
require "rbconfig"
require "tmpdir"

# Runs racc and Ibex on seeded ambiguous grammars with precedence, and compares results and error stacks.
class RandomGrammarCompatibilityTest < Minitest::Test
  SEEDS = (100..195)
  TOKENS = %w[A B C D].freeze
  HELPERS = <<~RUBY
    ---- inner
    def self.observe(tokens) = new.observe(tokens)
    def observe(tokens)
      @steps = 0
      @tokens = tokens.map { |token| [token.to_sym, token.downcase] }
      catch(:stop) { [:accepted, do_parse] }
    end
    def next_token = @tokens.shift || [false, nil]
    def on_error(_token, value, _stack) = throw(:stop, [:rejected, value, @tokens.length])
    def node(name, values)
      throw(:stop, :endless) if (@steps += 1) > 200
      [name, *values]
    end
  RUBY
  RUNNER = <<~RUBY
    directory, library = ARGV
    $LOAD_PATH.unshift(library) if library
    inputs = Marshal.load(File.binread(File.join(directory, "inputs")))
    results = inputs.to_h do |seed, tokens|
      load File.join(directory, "\#{library ? 'ibex' : 'racc'}\#{seed}.rb")
      [seed, tokens.map { |input| Object.const_get("RandomGrammar\#{seed}").observe(input) }]
    end
    $stdout.binmode.write(Marshal.dump(results))
  RUBY

  def setup
    skip "racc command is not installed" unless system("racc", "--version", out: File::NULL, err: File::NULL)
  end

  def test_parsers_agree_with_racc
    Dir.mktmpdir("ibex-random") do |directory|
      workers = SEEDS.each_slice(24).map do |seeds|
        Thread.new { seeds.map { |seed| [seed, generate(directory, seed)] } }
      end
      inputs = workers.flat_map(&:value).to_h
      File.binwrite(File.join(directory, "inputs"), Marshal.dump(inputs))
      racc = observe(directory)
      ibex = observe(directory, File.expand_path("../../lib", __dir__))
      compared = inputs.sum { |seed, tokens| compare(directory, seed, tokens, racc.fetch(seed), ibex.fetch(seed)) }
      assert_operator compared, :>, 2_000
    end
  end

  private

  # racc can reduce forever before it notices an invalid token, so those inputs have no racc result to compare.
  def compare(directory, seed, inputs, racc, ibex)
    inputs.each_index.count do |index|
      next if racc[index] == :endless

      assert_equal racc[index], ibex[index], <<~MESSAGE
        seed #{seed}, input #{inputs[index].join(' ')}
        #{File.read(File.join(directory, "#{seed}.y"))}
      MESSAGE
      true
    end
  end

  def generate(directory, seed)
    random = Random.new(seed)
    source = File.join(directory, "#{seed}.y")
    File.write(source, "class RandomGrammar#{seed}\n#{precedence(random)}rule\n#{rules(random)}end\n#{HELPERS}")
    output, status = Open3.capture2e("racc", "-o", File.join(directory, "racc#{seed}.rb"), source)
    assert status.success?, output
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(File.read(source), file: source).parse).normalize
    parser = Ibex::Codegen::Ruby.new(Ibex::LALR::Builder.new(grammar).build, table: :compact).generate
    File.write(File.join(directory, "ibex#{seed}.rb"), parser)
    Array.new(40) { Array.new(random.rand(1..8)) { TOKENS.sample(random: random) } }.uniq
  end

  def precedence(random)
    levels = TOKENS.sample(random.rand(1..4), random: random).map do |token|
      "  #{%w[left right nonassoc].sample(random: random)} #{token}\n"
    end
    "prechigh\n#{levels.join}preclow\n"
  end

  # The first rule uses every token, because racc and Ibex treat undeclared tokens differently.
  def rules(random)
    names = Array.new(random.rand(1..3)) { |index| "n#{index}" }
    names.map do |name|
      alternatives = Array.new(random.rand(1..3)) { alternative(random, names) }
      alternatives << [TOKENS.sample(random: random)]
      alternatives << TOKENS if name == "n0"
      "#{name}: #{alternatives.uniq.map { |rhs| "#{rhs.join(' ')} { result = node(:#{name}, val) }" }.join("\n  | ")}\n"
    end.join
  end

  def alternative(random, names)
    return [names, TOKENS, names].map { |symbols| symbols.sample(random: random) } if random.rand < 0.5

    Array.new(random.rand(0..3)) { (random.rand < 0.5 ? TOKENS : names).sample(random: random) }
  end

  def observe(directory, *library)
    output, status = Open3.capture2(RbConfig.ruby, "-e", RUNNER, directory, *library, binmode: true)
    assert status.success?
    Marshal.load(output) # rubocop:disable Security/MarshalLoad -- this test wrote the data.
  end
end
