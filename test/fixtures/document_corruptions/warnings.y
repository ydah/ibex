class Warnings
pragma extended
token A B UNUSED
lexer
  A /(a+)+b/
  B "b"
end
rule
s: pair(A, B) | pair(B, A)
pair(X, Y): X Y
unreachable: A
same: B | B
end
