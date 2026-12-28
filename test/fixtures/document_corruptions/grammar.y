class A::Rich < Base
pragma extended
pragma cst
%param scale "Integer"
%recover sync: SEMI
%on_error_reduce stmt
%printer NUM { value.to_s }
%test accept "1 ;"
%test reject ";"
token NUM SEMI ID
type NUM "Integer"
display NUM "number"
prechigh
  left '*'
  nonassoc UMINUS
  right '^'
preclow
expect 0
convert
  ID "Token::ID"
end
lexer
  skip /[ \n]+/
  NUM /\d+/i { |t| t.to_i }
  SEMI ";"
  ID /[a-z]+/
  on '"' { push_state :STR; skip }
  on '*' { emit '*' }
  on '^' { emit '^' }
  on '-' { emit '-' }
  on '(' { emit '(' }
  on ')' { emit ')' }
  state STR do
    on '"' { pop_state; skip }
  end
end
start program list
rule
## The program.
program: stmts
stmts: stmt SEMI | stmts stmt SEMI
stmt: expr:e { result = [e, loc(:e)] } | ID { mid(1) } ID?:opt
expr: expr '*' expr | expr '^' expr | '-' expr =UMINUS | NUM @node Num(value) | wrapped
%inline wrapped: '(' ID:inner ')' { inner }
list: separated_list(NUM, SEMI) ID* ID+ (ID NUM)?
end
---- header
# header
---- inner
def x = 1
