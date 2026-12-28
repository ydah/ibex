class Tables
pragma extended
pragma cst
%recover sync: SEMI
%on_error_reduce u
start s t
token A B SEMI
prechigh
  left A
preclow
rule
s: s A s | B SEMI | u | v { 1 }
t: t t | A
u: A
v: A
end
