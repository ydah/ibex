---
title: Examples
description: Complete grammars that CI runs and covers.
---

Each grammar keeps its accept and reject cases beside its rules with `%test`. CI
runs those cases in isolated processes and requires 100% production coverage.

| Grammar | What it shows |
| --- | --- |
| [`calculator.y`](https://github.com/ydah/ibex/blob/main/examples/calculator.y) | Integer arithmetic, parentheses, and a handwritten lexer |
| [`json.y`](https://github.com/ydah/ibex/blob/main/examples/json.y) | A generated lexer with conversion actions, and recursive objects and arrays |
| [`csv.y`](https://github.com/ydah/ibex/blob/main/examples/csv.y) | Quoted fields, escaped quotes, and newline-aware tokens |
| [`ini.y`](https://github.com/ydah/ibex/blob/main/examples/ini.y) | Line-oriented scanning into a nested Hash |
| [`tiny_language.y`](https://github.com/ydah/ibex/blob/main/examples/tiny_language.y) | Variables, assignment, print statements, and AST execution |

## Try one in the browser

The playground has simplified grammars that you can edit.

- [Calculator](/ibex/playground/?sample=calculator)
- [JSON](/ibex/playground/?sample=json)
- [Ambiguous expression](/ibex/playground/?sample=conflict)
- [Expression with precedence](/ibex/playground/?sample=expression)

## Test your own grammar

Add `%test` cases to a grammar, then run:

```sh
ibex test --mode=extended --coverage=100 grammar.y
```

The [examples README](https://github.com/ydah/ibex/blob/main/examples/README.md)
explains how to run the grammars above.
