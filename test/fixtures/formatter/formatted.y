# first
class P::Q < Base # name
pragma extended
token A B # tokens
    C
token
    D /* d */ E
prechigh
  left '*' /* star */ '/'
  # plus
  left '+'
  nonassoc UMINUS
  # last
preclow
convert # c
  A "a"
  # b
  B 'b' # two
  # end of pairs
end
expect 2
%param ctx
%printer A { p value }
%recover sync:A B
%on_error_reduce s t
%test accept "a b"
start s
lexer
  skip /[ ]+/
  A /a/ # letter a
  state STR do
    B /b/ /* in state */ end
end
parser # p
  # lalr
  algorithm lalr
  # end
end # after
rule
  s : A:left (B | C)* { val[0] } # end of s
    | t?:maybe B = A
    # before an alternative
    | separated_list(A, B) = UMINUS @node N (xs)
  # before t
  %inline t : A
  /* x */
  u :
    | t+ /* y */
end
---- header
h   h
---- inner
  i
