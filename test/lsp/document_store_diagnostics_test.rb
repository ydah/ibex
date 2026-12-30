# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "fileutils"
require "stringio"
require "tmpdir"

class LSPDocumentStoreDiagnosticsTest < Minitest::Test
  def test_shared_fragment_diagnostics_survive_closing_one_root
    with_store do |store, directory|
      shared, first, second = write_shared_closure(directory)
      store.open(file_uri(first), 1, File.binread(first))
      store.open(file_uri(second), 1, File.binread(second))
      shared_uri = store.workspace.uri(store.workspace.path(file_uri(shared)))

      publications = store.close(file_uri(first))

      assert_diagnostic_count(publications, shared_uri, 1)
    end
  end

  def test_shared_fragment_diagnostics_survive_other_root_refresh_and_qualification_loss
    with_store do |store, directory|
      shared, first, second = write_shared_closure(directory)
      store.open(file_uri(first), 1, File.binread(first))
      store.open(file_uri(second), 1, File.binread(second))
      shared_uri = store.workspace.uri(store.workspace.path(file_uri(shared)))

      refreshed = store.change(file_uri(first), 2, valid_root)
      assert_diagnostic_count(refreshed, shared_uri, 1)

      store.change(file_uri(first), 3, included_root)
      disqualified = store.change(file_uri(first), 4, valid_fragment)
      assert_diagnostic_count(disqualified, shared_uri, 1)
    end
  end

  def test_fragment_detection_survives_an_earlier_lexical_error
    with_store do |store, directory|
      path = File.join(directory, "part.y")
      publications = store.open(file_uri(path), 1, "@fragment\nhelper: TOKEN\nend\n")

      messages = publications.flat_map { |entry| entry.fetch(:diagnostics) }.map { |entry| entry.fetch("message") }
      assert_equal ['unexpected character "@"', "expected a declaration or rule, got helper; " \
                                                "write `rule` before the first rule"], messages
    end
  end

  def test_a_missing_include_is_reported_once_and_at_the_include
    with_store do |store, directory|
      ["missing.y", "x:7:8: missing.y"].each do |name|
        source = "class A\npragma extended\ninclude \"#{name}\"\nrule\nstart: T\nend\n"
        root = write(directory, "root.y", source)
        found = store.open(file_uri(root), 1, source).flat_map { |publication| publication.fetch(:diagnostics) }

        assert_equal(["include file does not exist: #{name.inspect}"], found.map { |entry| entry.fetch("message") })
        assert_equal({ "line" => 2, "character" => 0 }, found.first.dig("range", "start"))
        store.close(file_uri(root))
      end
    end
  end

  def test_an_include_is_accepted_as_it_is_by_the_command
    accepted = %w[shared.y ./shared.y sub/shared.y sub//shared.y linked.y]
    refused = ["", "..", "../shared.y", "sub/../shared.y", 'sub\..\shared.y', "/shared.y", "C:/shared.y", 'c:\shared.y',
               '\\\\host\shared.y', "*.y", "share?.y", "[s]hared.y", "{shared}.y", "shared..y", "outside.y"]
    (accepted + refused).each do |path|
      command, server = include_diagnostics(path)

      assert_equal command, server, path
      assert_equal accepted.include?(path), command.empty?, path
    end
  end

  def test_a_position_counts_the_utf16_units_of_a_line
    { "'a'" => 11, "'\u00E9'" => 11, "'\uFFFF'" => 11, "'\u{10000}'" => 12, "'\u{1F600}\u{1F600}'" => 14 }
      .each do |literal, character|
      ["fragment", "class A\npragma extended"].each do |header|
        with_store do |store, directory|
          source = "#{header}\nrule\nxyz: #{literal} ( ;\nend\n"
          path = write(directory, "one.y", source)
          found = store.open(file_uri(path), 1, source).flat_map { |publication| publication.fetch(:diagnostics) }

          assert_equal({ "line" => source.lines.index { |line| line.start_with?("xyz") }, "character" => character },
                       found.first.dig("range", "start"), source)
        end
      end
    end
  end

  def test_every_syntax_error_has_all_its_fields
    { "class P\nrule\ns: (\nend\n" => %w[one.y frontend.syntax_error],
      "fragment\nrule\ns: (\nend\n" => %w[part.y frontend.syntax_error],
      "class P pragma extended\ninclude \"none.y\"\nrule\ns: A\nend\n" =>
        %w[root.y ibex.frontend] }.each do |source, (name, code)|
      with_store do |store, directory|
        path = File.realpath(write(directory, name, source))
        found = store.open(file_uri(path), 1, source).flat_map { |publication| publication.fetch(:diagnostics) }

        assert_equal 1, found.length, source
        assert_equal %w[range severity code source message data], found.first.keys, source
        assert_equal [1, code, "ibex", { "file" => path }], found.first.values_at("severity", "code", "source", "data")
      end
    end
  end

  def test_at_most_twenty_syntax_errors_are_reported
    with_store do |store, directory|
      ["class P\n", "class P\npragma extended\n"].each do |header|
        { 19 => 19, 20 => 20, 21 => 20, 40 => 20 }.each do |errors, reported|
          source = "#{header}rule\n#{Array.new(errors) { |index| "s#{index}: A ) B\n;\n" }.join}end\n"
          path = write(directory, "many.y", source)
          found = store.open(file_uri(path), 1, source).flat_map { |publication| publication.fetch(:diagnostics) }

          assert_equal reported, found.length, [header, errors].inspect
          store.close(file_uri(path))
        end
      end
    end
  end

  def test_an_include_that_cannot_be_read_is_reported_once
    { nil => 'include path is not a file: "shared.y"',
      "fragment\nrule\nx: T # \xE9\nend\n" => "input must be valid UTF-8" }.each do |content, message|
      with_store do |store, directory|
        content ? write(directory, "shared.y", content) : FileUtils.mkdir(File.join(directory, "shared.y"))
        source = "class A\npragma extended\ninclude \"shared.y\"\nrule\nstart: T\nend\n"
        root = write(directory, "root.y", source)
        found = store.open(file_uri(root), 1, source).flat_map { |publication| publication.fetch(:diagnostics) }

        assert_equal([[2, message]],
                     found.map { |entry| [entry.dig("range", "start", "line"), entry.fetch("message")] })
      end
    end
  end

  private

  # The errors of the command and those of the language server, as positions and messages.
  def include_diagnostics(path)
    Dir.mktmpdir("ibex-outside") do |outside|
      with_store do |store, directory|
        fragment = "fragment\nrule\nx: T\nend\n"
        %w[shared.y sub/shared.y].each { |name| write(directory, name, fragment) }
        File.symlink("shared.y", File.join(directory, "linked.y"))
        File.symlink(write(outside, "shared.y", fragment), File.join(directory, "outside.y"))
        source = "class A\npragma extended\ninclude \"#{path}\"\nstart start\nrule\nstart: x\nend\n"
        root = File.realpath(write(directory, "root.y", source))
        errors = StringIO.new
        Ibex::CLI.start(["--check-only", root], stdout: StringIO.new, stderr: errors)
        server = store.open(file_uri(root), 1, source).flat_map { |publication| publication.fetch(:diagnostics) }
        command = errors.string.lines(chomp: true).map { |line| line.delete_prefix("#{root}:") }
        [command, server.map { |entry| place(entry) }]
      end
    end
  end

  def place(diagnostic)
    line, character = diagnostic.dig("range", "start").values_at("line", "character")
    "#{line + 1}:#{character + 1}: #{diagnostic.fetch('message')}"
  end

  def with_store
    Dir.mktmpdir("ibex-lsp-diagnostics") do |directory|
      loader = Ibex::Frontend::SourceLoader.new
      workspace = Ibex::LSP::Workspace.new([file_uri(directory)], loader)
      yield Ibex::LSP::DocumentStore.new(workspace, loader), directory
    end
  end

  def write_shared_closure(directory)
    shared = write(directory, "shared.y", "fragment\nrule\nhelper: (\nend\n")
    first = write(directory, "first.y", included_root)
    second = write(directory, "second.y", included_root)
    [shared, first, second]
  end

  def write(directory, relative, source)
    path = File.join(directory, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, source)
    path
  end

  def file_uri(path)
    "file://#{TestURI::PARSER.escape(path)}"
  end

  def included_root
    "class P\ninclude \"shared.y\"\nrule\nstart: helper\nend\n"
  end

  def valid_root
    "class P\nrule\nstart: TOKEN\nend\n"
  end

  def valid_fragment
    "fragment\nrule\nstandalone: TOKEN\nend\n"
  end

  def assert_diagnostic_count(publications, uri, count)
    publication = publications.reverse.find { |entry| entry.fetch(:uri) == uri }
    refute_nil publication
    assert_equal count, publication.fetch(:diagnostics).length
  end
end
