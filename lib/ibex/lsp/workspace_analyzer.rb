# frozen_string_literal: true

module Ibex
  module LSP
    # Parses workspace sources, discovers safe include closures, and renders diagnostics.
    class WorkspaceAnalyzer
      GLOB_CHARACTERS = /[*?\[\]{}]/ #: Regexp
      WINDOWS_ABSOLUTE = %r{\A(?:[A-Za-z]:[\\/]|\\\\)} #: Regexp

      # @rbs!
      #   type lsp_diagnostic = lsp_object
      #   type analyzed_document = {
      #     source: String,
      #     document: Frontend::SourceDocument?,
      #     diagnostics: Array[lsp_diagnostic]
      #   }

      # @rbs (Workspace workspace, Frontend::SourceLoader loader) -> void
      def initialize(workspace, loader)
        @workspace = workspace
        @loader = loader
        @analyzed = {} #: Hash[String, analyzed_document]
      end

      # @rbs (String path) -> analyzed_document
      def analyze(path)
        source = @loader.read(path)
        analyzed = @analyzed[path]
        return analyzed if analyzed && analyzed.fetch(:source) == source

        @analyzed[path] = fragment_source?(source, path) ? analyze_fragment(path, source) : analyze_root(path, source)
      rescue SystemCallError
        # The file that includes an unreadable file reports it.
        { source: "", document: nil, diagnostics: [] }
      rescue Ibex::Error => e
        source ||= readable_source(path)
        { source: source, document: nil, diagnostics: [diagnostic(e.message, source, path)] }
      end

      # @rbs (String root) -> [Array[String], Hash[String, analyzed_document]]
      def closure(root)
        files = [] #: Array[String]
        analyzed = {} #: Hash[String, analyzed_document]
        visiting = [root]
        until visiting.empty?
          path = visiting.pop
          next unless path
          next if analyzed.key?(path)

          current = analyze(path)
          analyzed[path] = current
          files << path
          dependencies(current.fetch(:document)).reverse_each do |target|
            visiting << target unless analyzed.key?(target)
          end
        end
        [files, analyzed]
      end

      # @rbs (Frontend::SourceDocument? document) -> Symbol
      def self.mode(document)
        ast = document&.ast
        ast.is_a?(Frontend::AST::Root) && !ast.extended ? :default : :extended
      end

      # @rbs (String root, ?mode: Symbol) -> [Frontend::Resolution?, Array[lsp_diagnostic]]
      def resolve(root, mode: :extended)
        resolution = Frontend::Resolver.new(root, mode: mode, loader: @loader, nodes: parsed_nodes(root)).resolve
        [resolution, []]
      rescue Ibex::Error, SystemCallError => e
        [nil, [diagnostic(e.message, source_for_error(e.message, root), file_for_error(e.message, root))]]
      end

      # @rbs (String path, Integer line, Integer column, String message, code: String, severity: Integer) ->
      #   lsp_diagnostic
      def located_diagnostic(path, line, column, message, code:, severity:)
        {
          "range" => diagnostic_range(readable_source(path), line, column),
          "severity" => severity,
          "code" => code,
          "source" => "ibex",
          "message" => message,
          "data" => { "file" => path }
        }
      end

      private

      # The syntax trees of a closure. A file with a diagnostic is parsed again, so that resolution reports it.
      # @rbs (String root) -> Hash[String, Frontend::AST::Root | Frontend::AST::Fragment]
      def parsed_nodes(root)
        _, analyzed = closure(root)
        nodes = {} #: Hash[String, Frontend::AST::Root | Frontend::AST::Fragment]
        analyzed.each do |path, result|
          ast = result.fetch(:document)&.ast
          nodes[path] = ast if ast && result.fetch(:diagnostics).empty?
        end
        nodes
      end

      # Read a grammar like the command line does, and in extended mode only when that explains it better.
      # @rbs (String path, String source) -> analyzed_document
      def analyze_root(path, source)
        result = Frontend::Parser.new(source, file: path).parse_with_diagnostics(max_diagnostics: 20)
        hints = [] #: Array[lsp_diagnostic]
        unless result.diagnostics.empty?
          extended = Frontend::Parser.new(source, file: path, mode: :extended)
                                     .parse_with_diagnostics(max_diagnostics: 20)
          hints = extended_mode_hint(result.diagnostics.first, source) if extended.diagnostics.empty?
          result = extended if extended.diagnostics.length <= result.diagnostics.length
        end
        diagnostics = hints + result.diagnostics.map { |entry| frontend_diagnostic(entry, source) }
        { source: source, document: result.document, diagnostics: diagnostics }
      end

      # The server cannot know whether a command selects the extended mode, so this is not an error.
      # @rbs (Frontend::Diagnostic rejected, String source) -> Array[lsp_diagnostic]
      def extended_mode_hint(rejected, source)
        message = "only the extended mode accepts this grammar: #{rejected.message}; " \
                  "add `pragma extended` or use --mode=extended"
        [frontend_diagnostic(rejected, source).merge(
          "severity" => 3, "code" => QuickFixes::EXTENDED_MODE, "message" => message
        )]
      end

      # @rbs (String path, String source) -> analyzed_document
      def analyze_fragment(path, source)
        parser = Frontend::Parser.new(source, file: path, mode: :extended)
        { source: source, document: parser.parse_source_document, diagnostics: [] }
      rescue Ibex::Error
        raise unless parser

        result = parser.parse_with_diagnostics(max_diagnostics: 20)
        diagnostics = result.diagnostics.map { |entry| frontend_diagnostic(entry, source) }
        { source: source, document: result.document, diagnostics: diagnostics }
      end

      # @rbs (String source, String path) -> bool
      def fragment_source?(source, path)
        return false unless source.include?("fragment")

        first_token(source, path)&.value == "fragment"
      rescue Ibex::Error
        false
      end

      # @rbs (String source, String path) -> Frontend::Token?
      def first_token(source, path)
        Frontend::Lexer.new(source, file: path).next_token
      rescue Ibex::Error
        document, = Frontend::Lexer.new(source, file: path).tokenize_document_recovering(max_diagnostics: 1)
        document.tokens.first
      end

      # @rbs (Frontend::SourceDocument? document) -> Array[String]
      def dependencies(document)
        return [] unless document

        declarations = document.ast&.declarations || written_includes(document.tokens)
        declarations.filter_map do |declaration|
          next unless declaration.is_a?(Frontend::AST::Include)

          canonical_include(declaration)
        rescue Ibex::Error, SystemCallError
          nil
        end
      end

      # The includes of a grammar with a syntax error, which has no AST.
      # @rbs (Array[Frontend::Token] tokens) -> Array[Frontend::AST::Include]
      def written_includes(tokens)
        declarations = tokens.take_while { |token| token.value != "rule" }
        declarations.each_cons(2).filter_map do |keyword, literal|
          next unless keyword && literal && %w[include import].include?(keyword.value) && literal.type == :literal

          path = literal.value.to_s
          next unless path.start_with?('"')

          Frontend::AST::Include.new(path: Frontend::StringLiteral.decode(path), loc: keyword.location)
        rescue RuntimeError
          nil
        end
      end

      # @rbs (Frontend::AST::Include include_node) -> String
      def canonical_include(include_node)
        path = include_node.path
        return invalid_include(include_node) if path.empty? || path.include?("\0")
        return invalid_include(include_node) if path.start_with?("/") || path.match?(WINDOWS_ABSOLUTE)
        return invalid_include(include_node) if path.split(%r{[\\/]}).include?("..")
        return invalid_include(include_node) if path.match?(GLOB_CHARACTERS)

        candidate = File.expand_path(path, File.dirname(include_node.loc.file))
        canonical = @loader.canonical_path(candidate, allow_missing: true)
        return canonical if @workspace.root_for(canonical)

        invalid_include(include_node)
      end

      # @rbs (Frontend::AST::Include include_node) -> bot
      def invalid_include(include_node)
        raise Ibex::Error, "#{include_node.loc}: unsafe include path"
      end

      # @rbs (String message, String source, String fallback_path) -> lsp_diagnostic
      def diagnostic(message, source, fallback_path)
        file, line, column, text = diagnostic_parts(message, fallback_path)
        {
          "range" => diagnostic_range(source, line, column),
          "severity" => 1,
          "code" => "ibex.frontend",
          "source" => "ibex",
          "message" => text,
          "data" => { "file" => file }
        }
      end

      # @rbs (Frontend::Diagnostic diagnostic, String source) -> lsp_diagnostic
      def frontend_diagnostic(diagnostic, source)
        range = if diagnostic.span
                  PositionCodec.new(source).range(diagnostic.span)
                else
                  diagnostic_range(source, diagnostic.location.line, diagnostic.location.column)
                end
        {
          "range" => range,
          "severity" => 1,
          "code" => diagnostic.code,
          "source" => "ibex",
          "message" => diagnostic.message,
          "data" => { "file" => diagnostic.location.file }
        }
      rescue ArgumentError, Ibex::Error
        {
          "range" => diagnostic_range("", 1, 1),
          "severity" => 1,
          "code" => diagnostic.code,
          "source" => "ibex",
          "message" => diagnostic.message,
          "data" => { "file" => diagnostic.location.file }
        }
      end

      # @rbs (String message, String fallback_path) -> [String, Integer, Integer, String]
      def diagnostic_parts(message, fallback_path)
        match = message.match(/\A(.*?):(\d+):(\d+):\s*(.*)\z/m)
        return [fallback_path, 1, 1, message] unless match

        [match[1] || fallback_path, Integer(match[2]), Integer(match[3]), match[4] || message]
      end

      # @rbs (String source, Integer line, Integer column) -> Hash[String, Hash[String, Integer]]
      def diagnostic_range(source, line, column)
        line_text = source.lines.fetch(line - 1, "").delete_suffix("\n").delete_suffix("\r")
        prefix = line_text.each_char.take([column - 1, 0].max).join
        character = prefix.each_codepoint.sum { |codepoint| codepoint > 0xFFFF ? 2 : 1 }
        point = { "line" => [line - 1, 0].max, "character" => character }
        { "start" => point, "end" => point.dup }
      end

      # @rbs (String path) -> String
      def readable_source(path)
        @loader.read(path)
      rescue SystemCallError
        ""
      end

      # @rbs (String message, String fallback) -> String
      def file_for_error(message, fallback)
        match = message.match(/\A(.*?):\d+:\d+:/)
        return fallback unless match

        match[1] || fallback
      end

      # @rbs (String message, String fallback) -> String
      def source_for_error(message, fallback)
        readable_source(file_for_error(message, fallback))
      end
    end
  end
end
