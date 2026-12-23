# frozen_string_literal: true
# rbs_inline: enabled

require "strscan"

module Ibex
  module Runtime
    # Incremental String, IO, or Fiber input used by generated lexers.
    class LexerInput
      DEFAULT_CHUNK_SIZE = 16 * 1024 #: Integer

      # @rbs (String | IO | Fiber source, ?chunk_size: Integer) -> void
      def initialize(source, chunk_size: DEFAULT_CHUNK_SIZE)
        raise ArgumentError, "lexer chunk_size must be positive" unless chunk_size.positive?
        unless source.is_a?(String) || source.respond_to?(:read) || source.is_a?(Fiber)
          raise ArgumentError, "lexer input must be a String, IO, or Fiber"
        end

        @source = source
        @chunk_size = chunk_size
        @scanner = StringScanner.new("")
        @archive = +""
        @line_starts = [0]
        @current_line = [0, ""]
        @eof = false
        return unless source.is_a?(String)

        append(source)
        @eof = true
      end

      # @rbs () -> bool
      def eof? = @eof

      # Return every source byte read so far, including the unconsumed buffer.
      # @rbs () -> String
      def source_bytes = @archive.dup

      # Return the source text that was read but not consumed.
      # @rbs () -> String
      def buffer = @scanner.rest

      # @rbs () -> Integer
      def buffer_bytesize = @scanner.rest_size

      # Return the byte length that the pattern matches at the start of the buffer.
      # @rbs (Regexp pattern) -> Integer?
      def match_bytesize(pattern) = @scanner.scan_full(pattern, false, false)

      # @rbs (Integer bytesize) -> String
      def peek(bytesize) = @scanner.peek(bytesize)

      # Read until at least one byte is added or EOF is observed.
      # @rbs () -> bool
      def read_more?
        before = buffer_bytesize
        read_chunk until @eof || buffer_bytesize > before
        buffer_bytesize > before
      end

      # @rbs (String prefix) -> void
      def consume(prefix)
        raise ArgumentError, "lexer input prefix does not match the buffer" unless peek(prefix.bytesize) == prefix

        @scanner.pos += prefix.bytesize
        discard_consumed_text unless prefix.ascii_only? || @scanner.string.encoding == Encoding::UTF_8
      end

      # Return one source line, reading ahead only to its line boundary.
      # @rbs (Integer line) -> String
      def source_line(line)
        raise ArgumentError, "source line must be positive" unless line.positive?

        @current_line = [line, read_source_line(line)] unless @current_line.fetch(0) == line
        @current_line.fetch(1).dup
      end

      private

      # @rbs (Integer line) -> String
      def read_source_line(line)
        read_more? while !@eof && @line_starts.length <= line
        start = @line_starts[line - 1]
        return "" unless start

        finish = @line_starts[line] || @archive.bytesize
        (@archive.byteslice(start, finish - start) || "").delete_suffix("\n").delete_suffix("\r")
      end

      # A Unicode pattern rejects the whole string while consumed bytes in another encoding remain in it.
      # @rbs () -> void
      def discard_consumed_text
        @scanner.string = buffer
      end

      # @rbs () -> void
      def read_chunk
        source = @source
        chunk = if source.is_a?(Fiber)
                  resume_fiber(source)
                elsif source.respond_to?(:read)
                  source.read(@chunk_size)
                end
        if chunk.nil? || chunk == ""
          @eof = true
          return
        end
        raise TypeError, "lexer input chunks must be Strings" unless chunk.is_a?(String)

        text = chunk #: String
        append(text)
      end

      # @rbs (Fiber source) -> Object?
      def resume_fiber(source)
        supports_alive = source.respond_to?(:alive?)
        if supports_alive && !source.alive?
          @eof = true
          return
        end

        value = source.resume
        @eof = true if supports_alive && !source.alive?
        value
      rescue FiberError => e
        terminated = /\A(?:dead fiber called|attempt to resume a terminated fiber)\z/.match?(e.message)
        raise unless !supports_alive && terminated

        @eof = true
        nil
      end

      # @rbs (String chunk) -> void
      def append(chunk)
        offset = @archive.bytesize
        @scanner.string = buffer << chunk
        @archive << chunk
        chunk.each_line do |text|
          offset += text.bytesize
          @line_starts << offset if text.end_with?("\n")
        end
      end
    end
  end
end
