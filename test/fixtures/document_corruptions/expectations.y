class Expectations
pragma extended
expect 1
%expect-rr 4
start s t
token A B C
parser
  algorithm ielr
  entries isolated
end
rule
s: A { 1 } B | A { 2 } B | A B | t t
t: u | v
u: C
v: C
end
