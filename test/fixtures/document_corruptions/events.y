class Events
pragma extended
token A B BAD
%recover sync: ';'
rule
items: items item | item
item: A ';' { val[0] } | B ';' { [1, { a: 1 }] }
end
---- inner
def parse_tokens(tokens) = (@tokens = tokens; do_parse)
def next_token = @tokens.shift
def on_error(*) = nil
