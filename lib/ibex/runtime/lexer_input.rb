# frozen_string_literal: true
# rbs_inline: enabled

require "strscan"
require_relative "open_ended_pattern"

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
        @broken_utf8 = false
        @partial_character = "".b
        open_ended = {} #: Hash[Array[Hash[Symbol, untyped]], Regexp?]
        @open_ended = open_ended.compare_by_identity
        @utf8_io = utf8_io?(source)
        @reads_to_end = reads_to_end?(source)
        read_whole_file(source) if @utf8_io && @reads_to_end && source.is_a?(File) && source.stat.file?
        return unless source.is_a?(String)

        append(source)
        @eof = true
      end

      # @rbs () -> bool
      def eof? = @eof

      # Whether the buffer starts with a byte that is not ASCII and has text that made the input stay bytes.
      # @rbs () -> bool
      def broken_utf8? = @broken_utf8 && !peek(1).ascii_only? && !buffer.force_encoding(Encoding::UTF_8).valid_encoding?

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

      # Whether text that was not read yet could change how one of the rules matches at the start of the buffer.
      # @rbs (Array[Hash[Symbol, untyped]] rules) -> bool
      def open_ended?(rules)
        return false if @eof

        pattern = @open_ended.fetch(rules) do
          @open_ended[rules] = OpenEndedPattern.compile(rules.map { |rule| rule.fetch(:regexp) })
        end
        # One character can match two letters when the case is ignored.
        pattern.nil? || (pattern.casefold? && !@scanner.string.ascii_only?) || !match_bytesize(pattern).nil?
      end

      # @rbs (Integer bytesize) -> String
      def peek(bytesize) = @scanner.peek(bytesize)

      # @rbs () -> Integer?
      def first_byte = @scanner.string.getbyte(@scanner.pos)

      # Read until at least one byte is added or EOF is observed.
      # @rbs () -> bool
      def read_more?
        before = buffer_bytesize
        read_chunk until @eof || buffer_bytesize > before
        buffer_bytesize > before
      end

      # Consume the text that `peek` returned for the current position.
      # @rbs (String prefix) -> void
      def consume(prefix)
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

      # With the whole text, no match has to be checked against text that was not read yet.
      # @rbs (File file) -> void
      def read_whole_file(file)
        start = file.pos
        limit = file.size + 1
        text = file.read(limit).to_s.dup.force_encoding(Encoding::UTF_8)
        return file.seek(start) unless text.valid_encoding?

        @eof = text.bytesize < limit
        append(text)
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
          append(read_as_bytes(@partial_character)) unless @partial_character.empty?
          return
        end
        raise TypeError, "lexer input chunks must be Strings" unless chunk.is_a?(String)

        append_chunk(chunk)
      end

      # @rbs (String text) -> void
      def append_chunk(text)
        append(@utf8_io && text.encoding == Encoding::BINARY ? decode_utf8(text) : text)
        @eof = true if last_chunk?(text)
      end

      # @rbs (String chunk) -> bool
      def last_chunk?(chunk) = @reads_to_end && chunk.bytesize < @chunk_size && @partial_character.empty?

      # Whether `read` is a built-in method, which returns less text than requested only at the end.
      # @rbs (String | IO | Fiber source) -> bool
      def reads_to_end?(source)
        source.respond_to?(:read) && %w[IO StringIO].include?(source.method(:read).owner.name)
      end

      # @rbs (String | IO | Fiber source) -> bool
      def utf8_io?(source)
        io = source #: untyped
        io.respond_to?(:external_encoding) && io.external_encoding == Encoding::UTF_8
      end

      # `IO#read` with a length returns bytes and can stop inside a character.
      # @rbs (String chunk) -> String
      def decode_utf8(chunk)
        text = (@partial_character + chunk).force_encoding(Encoding::UTF_8)
        @partial_character = "".b
        return text if text.valid_encoding?

        complete = (1..[3, text.bytesize].min).filter_map do |cut|
          prefix = text.byteslice(0, text.bytesize - cut)
          prefix if prefix&.valid_encoding?
        end.first
        return read_as_bytes(text) unless complete

        @partial_character = (text.byteslice(complete.bytesize, 3) || "").b
        complete
      end

      # Keep input that is not valid UTF-8 as bytes, including the text that was read before.
      # @rbs (String text) -> String
      def read_as_bytes(text)
        @utf8_io = false
        @broken_utf8 = true
        @partial_character = "".b
        @scanner.string = buffer.b
        @archive.force_encoding(Encoding::BINARY)
        text.b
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
