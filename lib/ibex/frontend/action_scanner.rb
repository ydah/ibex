# frozen_string_literal: true

module Ibex
  module Frontend
    # Extracts a balanced Ruby action while ignoring braces inside literals.
    class ActionScanner
      # @rbs!
      #   type heredoc = {
      #     identifier: String,
      #     indented: bool,
      #     length: Integer,
      #     location: Location
      #   }

      PAIRED_DELIMITERS = { "(" => ")", "[" => "]", "{" => "}", "<" => ">" }.freeze #: Hash[String, String]
      # Ruby reads `/`, `%`, `?`, `<<`, and `:` as the start of a literal where it expects a value.
      VALUE_POSITION = /
        (?:\A | \n | [=(\[{,:;&|+\-*\/%^~<>] | \.\. | (?<!\w)[?!] |
        (?<![\w.@$:])(?:and|begin|case|do|else|elsif|ensure|if|in|not|or|rescue|return|then|unless|until|when|while|
                       yield) |
        (?<![\w.@$:])def\s+[\w.]+[?!]?\([^()]*\))
        \s*\z
      /x #: Regexp
      # After a name and a space, Ruby decides by whether the name is a local variable.
      OPERATOR_POSITION = /(?:\S|[^\w?!\s]\s+|(?<![\w.@$:])(?:result|val|\d+)\s+)\z/ #: Regexp

      # @rbs @cursor: SourceCursor
      # @rbs @start: Integer
      # @rbs @pending_heredocs: Array[heredoc]
      # @rbs @literal_end: Integer?

      # @rbs (SourceCursor cursor) -> void
      def initialize(cursor)
        @cursor = cursor
        @pending_heredocs = [] #: Array[heredoc]
      end

      # @rbs () -> Token
      def scan
        location = @cursor.location
        @cursor.advance
        @start = @cursor.index
        scan_code("#{location}: unterminated action")
        finish = @cursor.index
        @cursor.advance
        Token.new(type: :action, value: @cursor.source[@start...finish], location: location)
      rescue Ibex::Error
        raise
      rescue StandardError => e
        raise Ibex::Error, "#{location}: unable to scan action: #{e.message}"
      end

      private

      # Stops at the brace that closes the code.
      # @rbs (String message) -> void
      def scan_code(message)
        depth = 1
        until @cursor.eof?
          if @cursor.peek == "\n" && @pending_heredocs.any?
            @cursor.advance
            scan_pending_heredocs
            next
          end

          index = @cursor.index
          scan_special_character
          next @literal_end = @cursor.byte_offset if @cursor.index != index

          depth += 1 if @cursor.peek == "{"
          depth -= 1 if @cursor.peek == "}"
          return if depth.zero?

          @cursor.advance
        end
        raise Ibex::Error, message
      end

      # @rbs () -> void
      def scan_special_character
        character = @cursor.peek
        case character
        when "'", '"', "`" then scan_quoted(character)
        when "%" then scan_percent_literal
        when "/" then scan_regexp if regexp_start?
        when "#", "=" then scan_comment
        when "?" then scan_character_literal
        when "$" then @cursor.advance(2)
        when ":" then scan_symbol
        when "<" then scan_heredoc
        end
      end

      # @rbs () -> (:value | :operator | :either)
      def position
        # The last character of a literal, such as `%w<a>` or `?+`, can look like an operator.
        gap = @cursor.source.byteslice(@literal_end...@cursor.byte_offset) if @literal_end
        return :operator if gap&.match?(/\A[^\S\n]*\z/)

        code = recent_code
        return :value if code.match?(VALUE_POSITION)

        code.match?(OPERATOR_POSITION) ? :operator : :either
      end

      # The end of the code is enough to decide, and a long action stays fast.
      # @rbs () -> String
      def recent_code
        @cursor.source[[@start, @cursor.index - 200].max...@cursor.index] || ""
      end

      # `:/` is a symbol, but in `a ? b :/c/` the colon starts the other branch.
      # @rbs () -> void
      def scan_symbol
        return unless ["/", "%", "`"].include?(@cursor.peek(1))
        return if position == :operator
        return if position == :either && recent_code[/.*\z/].to_s.include?("?")

        @cursor.advance(2)
      end

      # @rbs (String quote) -> void
      def scan_quoted(quote)
        start = @cursor.location
        @cursor.advance
        until @cursor.eof?
          if @cursor.peek == "\\"
            @cursor.advance(2)
          elsif quote != "'" && @cursor.rest.start_with?("\#{")
            scan_interpolation
          elsif @cursor.peek == quote
            @cursor.advance
            return
          else
            @cursor.advance
          end
        end
        raise Ibex::Error, "#{start}: unterminated #{quote} string in action"
      end

      # @rbs () -> void
      def scan_interpolation
        start = @cursor.location
        @cursor.advance(2)
        scan_code("#{start}: unterminated string interpolation")
        @cursor.advance
      end

      # @rbs () -> void
      def scan_percent_literal
        match = @cursor.rest.match(/\A%([qQwWiIxrs]?)([^\w\s])/)
        return if match.nil? || position == :operator

        opener = match[2] || ""
        start = @cursor.location
        @cursor.advance(match[0].to_s.length)
        interpolated = !%w[q w i s].include?(match[1])
        scan_delimited(opener, PAIRED_DELIMITERS.fetch(opener, opener), start, interpolated: interpolated)
      end

      # @rbs (String opener, String closer, Location start, interpolated: bool) -> void
      def scan_delimited(opener, closer, start, interpolated:)
        depth = 1
        until @cursor.eof?
          next @cursor.advance(2) if @cursor.peek == "\\"
          next scan_interpolation if interpolated && @cursor.rest.start_with?("\#{")

          depth += 1 if opener != closer && @cursor.peek == opener
          depth -= 1 if @cursor.peek == closer
          @cursor.advance
          return if depth.zero?
        end
        raise Ibex::Error, "#{start}: unterminated percent literal"
      end

      # Ruby reads `puts /a/` as a call with a regular expression, but `x /a/ b` as a division if `x` is a variable.
      # @rbs () -> bool
      def regexp_start?
        place = position
        return place == :value unless place == :either && @cursor.rest.match?(%r{\A/[^\s=/][^\n]*/})

        code = @cursor.source[@start...@cursor.index] || ""
        !code.match?(/\b#{code[/\w+(?=\s+\z)/]}\s*(?:[,|]|=[^=~])/)
      end

      # @rbs () -> void
      def scan_regexp
        start = @cursor.location
        @cursor.advance
        in_class = false
        until @cursor.eof?
          case @cursor.peek
          when "\\" then next @cursor.advance(2)
          when "#" then next scan_interpolation if @cursor.peek(1) == "{"
          when "[" then in_class = true
          when "]" then in_class = false
          when "/"
            return @cursor.advance(@cursor.rest[%r{\A/[a-z]*}i].to_s.length) unless in_class
          end
          @cursor.advance
        end
        raise Ibex::Error, "#{start}: unterminated regular expression"
      end

      # @rbs () -> void
      def scan_comment
        return if @cursor.peek == "=" && @cursor.column != 1

        @cursor.advance(@cursor.rest[/\A(?:#[^\n]*|=begin\s.*?^=end\b[^\n]*)/m].to_s.length)
      end

      # @rbs () -> void
      def scan_character_literal
        return if position == :operator || @cursor.peek(1)&.match?(/\s/)

        @cursor.advance(@cursor.rest[/\A\?(?:\\(?:(?:[CM]-|c)\\?)*)?.?/m].to_s.length)
      end

      # @rbs () -> void
      def scan_heredoc
        opener = heredoc_opener
        return if opener.nil? || position == :operator

        @cursor.advance(opener[:length])
        @pending_heredocs << opener
      end

      # @rbs () -> heredoc?
      def heredoc_opener
        prefix = @cursor.rest.match(/\A<<([~-]?)/)
        return unless prefix

        marker = prefix[0] || ""
        quote = @cursor.rest[marker.length]
        identifier, length = if quote && ["'", '"', "`"].include?(quote)
                               quoted_heredoc_identifier(marker, quote)
                             else
                               bare_heredoc_identifier(marker)
                             end
        return unless identifier

        modifier = prefix[1] || ""
        { identifier: identifier, indented: !modifier.empty?, length: length,
          location: @cursor.location } #: heredoc
      end

      # @rbs (String prefix, String quote) -> [String, Integer]?
      def quoted_heredoc_identifier(prefix, quote)
        start = prefix.length + 1
        finish = @cursor.rest.index(quote, start)
        return unless finish

        identifier = @cursor.rest[start...finish] || ""
        return if identifier.match?(/[\r\n]/)

        [identifier, finish + 1]
      end

      # @rbs (String prefix) -> [String?, Integer]
      def bare_heredoc_identifier(prefix)
        suffix = @cursor.rest[prefix.length..] || ""
        identifier = suffix.match(/\A[A-Za-z_]\w*/)&.[](0)
        [identifier, prefix.length + identifier.to_s.length]
      end

      # @rbs () -> void
      def scan_pending_heredocs
        @pending_heredocs.shift.then { |heredoc| scan_heredoc_body(heredoc) } until @pending_heredocs.empty?
      end

      # @rbs (heredoc heredoc) -> void
      def scan_heredoc_body(heredoc)
        identifier = heredoc[:identifier]
        escaped_identifier = Regexp.escape(identifier)
        prefix = heredoc[:indented] ? "[ \\t]*" : ""
        terminator = /\A#{prefix}#{escaped_identifier}\r?\z/
        until @cursor.eof?
          line = @cursor.rest[/\A[^\n]*(?:\n|\z)/] || ""
          content = line.delete_suffix("\n")
          @cursor.advance(line.length)
          return if content.match?(terminator)
        end
        raise Ibex::Error, "#{heredoc[:location]}: unterminated heredoc #{identifier}"
      end
    end
  end
end
