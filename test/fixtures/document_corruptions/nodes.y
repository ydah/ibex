class Nodes
pragma extended
pragma cst
token A B
rule
s: A:first B*:rest @node Pair(first, rest)
 | B:key separated_list(A, B):items @node List(key, items)
end
