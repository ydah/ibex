---
title: Compatible mode
description: What Ibex keeps when you bring a racc grammar.
---

Compatible mode is the default. It keeps racc's grammar input, token contracts,
semantic actions, error callbacks, and the `do_parse` and `yyparse` runtime API.

## Grammar and generation

- Declarations, precedence, actions, and user-code sections follow racc.
- Output is deterministic LALR(1), with compact or inspectable tables.
- `-E` embeds the runtime so that the generated file runs on its own.

The [grammar reference](/ibex/docs/grammar-reference/) lists the exact syntax.

## Runtime

- Parsers support pull, yielding, and caller-driven push parsing.
- Error recovery and its callbacks are compatible.
- Tables are immutable and shared. Parser sessions are isolated.

The [Ruby API](/ibex/api/) documents each method.

## Boundary

Improvements that you opt into never replace compatible behavior silently.
Extended syntax, exact lookahead defaults, and research algorithms each need an
explicit mode or option. See the [stability policy](/ibex/docs/stability/).

## Moving a grammar

The [migration guide](/ibex/docs/racc-migration/) covers static checks and a
differential harness that compares both parsers before you switch. The
[v1.0 readiness report](/ibex/docs/release-readiness/) records the migration
evidence so far.
