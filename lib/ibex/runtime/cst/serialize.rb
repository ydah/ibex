# frozen_string_literal: true
# rbs_inline: enabled

require "json"

module Ibex
  module Runtime
    module CST
      class SerializationError < StandardError; end

      # Stable JSON serialization for `ibex_cst` schema version 1.
      module Serialize
        # @rbs!
        #   type json_value = String | Integer | bool | nil | Array[json_value] | Hash[String, json_value]

        SCHEMA_VERSION = 1 #: Integer
        MAX_NESTING = 10_000 #: Integer

        # @rbs (SyntaxNode | SerializedTree value, ?grammar_digest: String?, ?table_format: Integer?,
        #   ?state_count: Integer?, ?production_count: Integer?, ?memo: ParseMemo?) -> String
        def dump(value, grammar_digest: nil, table_format: nil, state_count: nil, production_count: nil, memo: nil)
          tree = serialization_tree(
            value, grammar_digest: grammar_digest, table_format: table_format,
                   state_count: state_count, production_count: production_count, memo: memo
          )
          document = {
            "ibex_ir" => "cst",
            "schema_version" => SCHEMA_VERSION,
            "grammar_digest" => tree.grammar_digest,
            "table_format" => tree.table_format,
            "state_count" => tree.state_count,
            "production_count" => tree.production_count,
            "trivia_policy" => tree.trivia_policy.to_s,
            "kinds" => kinds_document(tree.kinds),
            "root" => element_document(tree.green_root),
            "memo" => tree.memo&.to_h
          }
          "#{generate(document)}\n"
        end
        module_function :dump

        # Indentation grows with the square of the depth, so a deeply nested document is written without it.
        # @rbs (Hash[String, json_value] document) -> String
        def generate(document)
          JSON.pretty_generate(document)
        rescue JSON::NestingError
          members = document.map do |key, value|
            "#{JSON.generate(key)}:#{key == 'root' ? compact_element(value) : JSON.generate(value)}"
          end
          "{#{members.join(',')}}"
        end
        module_function :generate
        private_class_method :generate

        # Write an element document without the recursion of `JSON.generate`.
        # @rbs (json_value root) -> String
        def compact_element(root)
          output = +""
          nesting = 1
          pending = [root] #: Array[json_value]
          while (item = pending.pop)
            unless item.is_a?(Hash) && (children = item["c"]).is_a?(Array)
              nesting -= 2 if item == "]}"
              output << (item.is_a?(String) ? item : JSON.generate(item))
              next
            end

            nesting += 2
            raise SerializationError, "CST nesting exceeds #{MAX_NESTING} JSON levels" if nesting > MAX_NESTING

            output << "{\"k\":#{item['k']},\"f\":#{item['f']},\"c\":["
            pending << "]}"
            children.each_with_index.reverse_each { |child, index| pending.push(child, index.zero? ? "" : ",") }
          end
          output
        end
        module_function :compact_element
        private_class_method :compact_element

        # @rbs (String source, ?grammar_digest: String?, ?state_count: Integer?,
        #   ?production_count: Integer?) -> SerializedTree
        def load(source, grammar_digest: nil, state_count: nil, production_count: nil)
          Validator.validate(
            source,
            grammar_digest: grammar_digest,
            state_count: state_count,
            production_count: production_count
          )
        end
        module_function :load

        # @rbs (SyntaxNode | SerializedTree value, grammar_digest: String?, table_format: Integer?,
        #   state_count: Integer?, production_count: Integer?, memo: ParseMemo?) -> SerializedTree
        def serialization_tree(value, grammar_digest:, table_format:, state_count:, production_count:, memo:)
          return value if value.is_a?(SerializedTree)

          missing = {
            grammar_digest: grammar_digest, table_format: table_format,
            state_count: state_count, production_count: production_count
          }.select { |_name, item| item.nil? }.keys
          raise ArgumentError, "missing CST serialization metadata: #{missing.join(', ')}" unless missing.empty?

          SerializedTree.new(
            grammar_digest: grammar_digest || "", table_format: table_format || 0,
            state_count: state_count || 0, production_count: production_count || 0,
            trivia_policy: value.trivia_policy, kinds: value.kinds, green_root: value.green, memo: memo
          )
        end
        module_function :serialization_tree
        private_class_method :serialization_tree

        # @rbs (Kind kinds) -> Hash[String, json_value]
        def kinds_document(kinds)
          metadata = kinds.to_h
          {
            "names" => metadata.fetch(:names),
            "terminal_range" => metadata.fetch(:terminal_range),
            "nonterminal_range" => metadata.fetch(:nonterminal_range),
            "named" => metadata.fetch(:named),
            "named_nonterminals" => metadata.fetch(:named_nonterminals).to_h { |key, value| [key.to_s, value] },
            "trivia" => metadata.fetch(:trivia),
            "synthetic" => metadata.fetch(:synthetic)
          }
        end
        module_function :kinds_document
        private_class_method :kinds_document

        # @rbs (GreenNode root) -> Hash[String, json_value]
        def element_document(root)
          documents = [] #: Array[json_value]
          pending = [[root, documents]] #: Array[[GreenNode | GreenToken, Array[json_value]]]
          while (element, siblings = pending.pop)
            if element.is_a?(GreenToken)
              siblings << token_document(element)
              next
            end
            raise SerializationError, "annotated Green nodes cannot be serialized" unless element.annotations.empty?

            children = [] #: Array[json_value]
            siblings << { "k" => element.kind, "f" => element.intrinsic_flags, "c" => children }
            element.children.reverse_each { |child| pending << [child, children] }
          end
          documents.fetch(0) #: Hash[String, json_value]
        end
        module_function :element_document
        private_class_method :element_document

        # @rbs (GreenToken token) -> Hash[String, json_value]
        def token_document(token)
          {
            "k" => token.kind,
            "f" => token.flags,
            "e" => token.expected_kind,
            "t" => encode_text(token.text),
            "l" => token.leading.map { |trivia| trivia_document(trivia) },
            "r" => token.trailing.map { |trivia| trivia_document(trivia) }
          }
        end
        module_function :token_document
        private_class_method :token_document

        # @rbs (GreenTrivia trivia) -> Array[json_value]
        def trivia_document(trivia) = [trivia.kind, encode_text(trivia.text)]
        module_function :trivia_document
        private_class_method :trivia_document

        # @rbs (String text) -> (String | Hash[String, String])
        def encode_text(text)
          utf8 = text.dup.force_encoding(Encoding::UTF_8)
          return utf8 if utf8.valid_encoding?

          { "b64" => [text.b].pack("m0") }
        end
        module_function :encode_text
        private_class_method :encode_text
      end
    end
  end
end
