# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "tmpdir"

# Opens, changes, saves, and closes documents in random orders. The diagnostics and the symbols then depend only on the
# open documents and the files, so a new store that opens the same documents gives the same answers.
class LSPDocumentHistoryTest < Minitest::Test
  RUNS = 120
  ROOTS = [
    "include \"f.y\"\nrule\ns: A t\nend\n", "include \"f.y\"\nrule\ns: A t | t A | t\nt: A\nend\n",
    "rule\ns: s s | 'x'\nend\n", "include \"missing.y\"\nrule\ns: A\nend\n", "include \"h.y\"\nrule\ns: A\nend\n",
    "rule\ns: ) A\nend\n", "include \"f.y\"\ninclude \"h.y\"\nrule\ns: t u\nend\n"
  ].map { |body| "class P\npragma extended\n#{body}" }.freeze
  FRAGMENTS = [
    "token A\nrule\nt: A\nend\n", "rule\nt: A | A\nend\n", "include \"h.y\"\nrule\nt: u\nend\n", "rule\nt: ) A\nend\n",
    "rule\nu: A\nend\n", "token B B\nrule\nt: B zz\nend\n"
  ].map { |body| "fragment\n#{body}" }.freeze
  SOURCES = { "g.y" => [*ROOTS, FRAGMENTS.first, ""], "f.y" => [*FRAGMENTS, ROOTS[2], "x"],
              "h.y" => ROOTS + FRAGMENTS }.freeze

  # Records the last diagnostics of each document, as an editor does.
  class Editor
    attr_reader :store, :published, :open

    def initialize(directory)
      loader = Ibex::Frontend::SourceLoader.new
      @directory = directory
      @store = Ibex::LSP::DocumentStore.new(Ibex::LSP::Workspace.new(["file://#{directory}"], loader), loader)
      @published = {}
      @open = {}
      @version = 0
    end

    def apply(action, name, source = nil)
      uri = "file://#{@directory}/#{name}"
      publications = case action
                     when :open, :change then @store.public_send(action, uri, @version += 1, source)
                     when :save then @store.save(uri, source: source)
                     when :close then @store.close(uri)
                     end
      publications.each { |entry| @published[File.basename(entry.fetch(:uri))] = entry.fetch(:diagnostics) }
      action == :close ? @open.delete(name) : @open[name] = source || @open.fetch(name)
    end

    def answers
      @open.to_h do |name, source|
        path = "#{@directory}/#{name}"
        index = Ibex::LSP::SymbolIndex.new(@store, path)
        references = positions(source).map do |position|
          sorted(index.references(path, position, include_declaration: true))
        end
        [name, [sorted(@published[name] || []), sorted(index.document_symbols(path)), references]]
      end
    end

    private

    def positions(source)
      source.lines.each_with_index.flat_map do |line, number|
        Array.new(line.length) { |column| { "line" => number, "character" => column } }
      end
    end

    def sorted(values) = values.map { |value| JSON.generate(value) }.sort
  end

  def test_a_closed_document_gives_its_place_back_to_the_file
    Dir.mktmpdir("ibex-lsp-close") do |directory|
      directory = File.realpath(directory)
      File.write("#{directory}/f.y", FRAGMENTS.first)
      editor = Editor.new(directory)
      editor.apply(:open, "g.y", ROOTS.first)
      clean = [editor.answers, editor.published.fetch("g.y")]

      # The fragment misses the rule that the root uses, and then the whole rule section.
      [FRAGMENTS[4], "fragment\n"].each do |source|
        editor.apply(:open, "f.y", source)
        refute_equal clean.last, editor.published.fetch("g.y"), source
        editor.apply(:close, "f.y")
        assert_equal clean, [editor.answers, editor.published.fetch("g.y")], source
        assert_empty editor.published.fetch("f.y")
      end
    end
  end

  def test_answers_do_not_depend_on_the_history
    random = Random.new(11)
    messages = []
    RUNS.times do
      Dir.mktmpdir("ibex-lsp-history") do |directory|
        directory = File.realpath(directory)
        files = write_files(directory, random)
        editor = Editor.new(directory)
        history = Array.new(random.rand(2..9)) { step(editor, random).tap { |change| editor.apply(*change) } }
        fresh = reopened(directory, editor.open.to_a.shuffle(random: random))
        # A save runs the checks that a change leaves out.
        [editor, fresh].each { |each| editor.open.each_key { |name| each.apply(:save, name) } }

        assert_equal fresh.answers, editor.answers, [files, history].inspect
        messages |= editor.published.values.flatten.map { |diagnostic| diagnostic.fetch("message")[/\A[a-z ]+/] }
      end
    end
    assert_operator messages.length, :>, 5
  end

  def test_closing_a_document_removes_its_diagnostics_from_the_others
    root = "class P\npragma extended\ninclude \"h.y\"\nrule\ns: A\nend\n"
    other = "class P\nrule\ns: A\nend\n"
    [root, nil].each do |disk|
      [[root], [root, ROOTS[5]]].each do |versions|
        Dir.mktmpdir("ibex-lsp-history") do |directory|
          directory = File.realpath(directory)
          File.binwrite("#{directory}/g.y", disk) if disk
          editor = Editor.new(directory)
          editor.apply(:open, "h.y", other)
          editor.apply(:open, "g.y", versions.first)
          refute_empty editor.published.fetch("h.y")
          versions.drop(1).each { |source| editor.apply(:change, "g.y", source) }
          editor.apply(:close, "g.y")
          editor.apply(:save, "h.y")

          assert_empty editor.published.fetch("h.y"), [disk, versions].inspect
        end
      end
    end
  end

  private

  def write_files(directory, random)
    files = SOURCES.select { random.rand < 0.6 }.transform_values { |sources| sources.sample(random: random) }
    files.each { |name, source| File.binwrite(File.join(directory, name), source) }
  end

  def reopened(directory, documents)
    documents.each_with_object(Editor.new(directory)) { |(name, source), editor| editor.apply(:open, name, source) }
  end

  def step(editor, random)
    name = SOURCES.keys.sample(random: random)
    source = SOURCES.fetch(name).sample(random: random)
    return [:open, name, source] unless editor.open.key?(name)

    [[:change, name, source], [:change, name, source], [:save, name, [nil, source].sample(random: random)],
     [:close, name]].sample(random: random)
  end
end
