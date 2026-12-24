class Calculator
  prechigh
    left '*'
    left '+'
  preclow
rule
  expr : expr '+' expr { result = val[0] + val[2] }
       | expr '*' expr { result = val[0] * val[2] }
       | NUMBER
end

---- inner
def parse(tokens)
  @tokens = tokens
  do_parse
end

def next_token = @tokens.shift
