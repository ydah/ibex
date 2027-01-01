# frozen_string_literal: true
# rbs_inline: enabled

require_relative "../ir"

module Ibex
  module Codegen
    # Finds lexer rules that are never selected, and actions that name an unknown terminal or lexer state.
    module LexerChecks
      # @rbs!
      #   type source = [String, IR::location, Array[String]]

      PARAMETER = /\A\s*\|([a-z_][a-zA-Z0-9_]*)\|/ #: Regexp
      NAME = /\A[A-Za-z_]\w*\z/ #: Regexp
      EMISSION = /(?<![.\w])emit(?: *\( *| +):([A-Za-z_]\w*)/ #: Regexp
      COMPUTED_EMISSION = /\bemit\b(?! *\(? *(?::[A-Za-z_]|'[^']*'|"[^"#]*"))/ #: Regexp
      STATE = /(?<![.\w])(?:push_state(?: *\( *| +)|self\.lexer_state *= *):([A-Za-z_]\w*)/ #: Regexp
      FIXED_TEXT = /\A((?:\\[nrtfv\W]|[^\\\[\](){}.*+?|^$])+)(?:\\b)?\z/ #: Regexp
      ESCAPES = { '\n' => "\n", '\r' => "\r", '\t' => "\t", '\f' => "\f", '\v' => "\v" }.freeze #: Hash[String, String]
      OWN_CALL = /\b(?:push_state|pop_state|self\.lexer_state)\b/ #: Regexp
      ASSIGNMENT = %r{\A(?:[-+*/%|&^]|\*\*|\|\||&&|<<|>>)?=\z} #: Regexp
      CONTEXT = /\\[bBAzZGK]|(?<!\[)\^|\$|\(\?(?:[=!~(]|<[=!])/ #: Regexp

      # @rbs (IR::Grammar grammar) -> Array[source]
      def self.sources(grammar)
        (grammar.lexer&.rules || []).filter_map do |rule|
          code = rule.action
          [code.sub(PARAMETER, ""), rule.location, [code[PARAMETER, 1]].compact] if code
        end
      end

      # @rbs (IR::Grammar grammar, Array[source] actions) -> Array[IR::grammar_warning]
      def self.warnings(grammar, actions)
        lexer = grammar.lexer
        return [] unless lexer

        unselected_rules(lexer) + unknown_states(lexer, actions) + undeclared_emissions(grammar) +
          unemitted_terminals(grammar, lexer, actions) + silent_rules(lexer)
      end

      # An `on` action that calls no method of the parser cannot call `emit` or `skip`.
      # @rbs (IR::Lexer lexer) -> Array[IR::grammar_warning]
      def self.silent_rules(lexer)
        silent = lexer.rules.select { |rule| rule.kind == :on && !calls_parser?(rule.action.to_s) }
        silent.map { |rule| { type: :silent_lexer_rule, loc: rule.location } }
      end
      private_class_method :silent_rules

      # @rbs (String action) -> bool
      def self.calls_parser?(action)
        code = action.sub(PARAMETER, "").gsub(OWN_CALL, "nil")
        ignored = %i[on_sp on_comment on_ignored_nl on_embdoc_beg on_embdoc on_embdoc_end]
        tokens = Object.const_get(:Ripper).__send__(:lex, code).reject { |token| ignored.include?(token[1]) }
        locals = tokens.each_cons(2).filter_map { |name, operator| name[2] if operator[2].match?(ASSIGNMENT) }
        locals << action[PARAMETER, 1]
        [nil, *tokens].each_cons(2).any? do |before, token|
          next token[2] == "self" if token[1] == :on_kw

          token[1] == :on_ident && !locals.include?(token[2]) && !%i[on_period on_symbeg].include?(before&.at(1))
        end
      end
      private_class_method :calls_parser?

      # An earlier rule that matches the whole text of a later one is at least as long on every input.
      # @rbs (IR::Lexer lexer) -> Array[IR::grammar_warning]
      def self.unselected_rules(lexer)
        lexer.rules.group_by(&:state).values.flat_map do |rules|
          earlier = [] #: Array[[IR::LexerRule, Regexp]]
          rules.filter_map do |rule|
            text = fixed_text(rule)
            winner, = earlier.find { |_rule, regexp| regexp.match(text)&.end(0) == text.length } if text
            earlier << [rule, IR::LexerPattern.regexp(rule.pattern, rule.options)] unless rule.pattern.match?(CONTEXT)
            next unless winner

            name = "#{winner.token || "/#{winner.pattern}/"} (line #{winner.location[:line]})"
            { type: :unselected_lexer_rule, symbol: name, loc: rule.location } #: IR::grammar_warning
          end
        end
      end
      private_class_method :unselected_rules

      # The only text that a rule matches, if there is one.
      # @rbs (IR::LexerRule rule) -> String?
      def self.fixed_text(rule)
        return unless rule.options.empty?

        rule.pattern[FIXED_TEXT, 1]&.gsub(/\\./m) { |escape| ESCAPES.fetch(escape, escape[1..].to_s) }
      end
      private_class_method :fixed_text

      # @rbs (IR::Lexer lexer, Array[source] actions) -> Array[IR::grammar_warning]
      def self.unknown_states(lexer, actions)
        actions.uniq.flat_map do |code, location, _names|
          (names(code, STATE) - lexer.states).map do |name|
            similar = similar(name, lexer.states)
            { type: :unknown_lexer_state, symbol: "#{name}#{similar}", loc: location } #: IR::grammar_warning
          end
        end
      end
      private_class_method :unknown_states

      # An action can emit an unknown token to cause a syntax error, so only a name like a terminal is a mistake.
      # @rbs (IR::Grammar grammar) -> Array[IR::grammar_warning]
      def self.undeclared_emissions(grammar)
        return [] unless grammar.conversions.empty?

        terminals = grammar.symbols.select(&:terminal?).map(&:name)
        sources(grammar).flat_map do |code, location, _names|
          (names(code, EMISSION) - terminals).filter_map do |name|
            similar = similar(name, terminals.grep(NAME))
            { type: :undeclared_emission, symbol: "#{name}#{similar}", loc: location } unless similar.empty?
          end
        end
      end
      private_class_method :undeclared_emissions

      # The terminals of the rules that no lexer rule has and no code mentions.
      # @rbs (IR::Grammar grammar, IR::Lexer lexer, Array[source] actions) -> Array[IR::grammar_warning]
      def self.unemitted_terminals(grammar, lexer, actions)
        code = (actions.map(&:first) + grammar.user_code.values).join("\n")
        return [] if !grammar.conversions.empty? || code.match?(COMPUTED_EMISSION)

        emitted = lexer.rules.map(&:token)
        missing = rule_terminals(grammar).reject do |symbol|
          emitted.include?(symbol.name) || code.include?(symbol.name.delete(%('")))
        end
        missing.map { |symbol| { type: :unemitted_terminal, symbol: symbol.name, loc: symbol.location } }
      end
      private_class_method :unemitted_terminals

      # The declared terminals and the literals of the rules. Another warning reports an undeclared terminal.
      # @rbs (IR::Grammar grammar) -> Array[IR::GrammarSymbol]
      def self.rule_terminals(grammar)
        used = grammar.productions.flat_map(&:rhs).uniq.filter_map { |id| grammar.symbol_by_id(id) }
        undeclared = grammar.warnings.select { |warning| warning[:type] == :undeclared_terminal }
        ignored = undeclared.map { |warning| warning[:symbol] } + ["error"]
        used.select { |symbol| symbol.terminal? && !ignored.include?(symbol.name) }
      end
      private_class_method :rule_terminals

      # @rbs (String name, Array[String] candidates) -> String
      def self.similar(name, candidates)
        return "" unless Object.const_defined?(:DidYouMean)

        found = Object.const_get(:DidYouMean)::SpellChecker.new(dictionary: candidates).correct(name).first
        found ? "; did you mean #{found}?" : ""
      end
      private_class_method :similar

      # The names that the pattern finds outside comments and strings.
      # @rbs (String code, Regexp pattern) -> Array[String]
      def self.names(code, pattern)
        return [] unless code.match?(pattern)

        tokens = Object.const_get(:Ripper).__send__(:lex, code)
        ignored = %i[on_comment on_tstring_content on_embdoc]
        tokens.map { |token| ignored.include?(token[1]) ? " " : token[2] }.join.scan(pattern).flatten.uniq
      end
      private_class_method :names
    end
  end
end
