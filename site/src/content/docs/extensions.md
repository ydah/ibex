---
title: Extended mode
description: Opt-in grammar syntax, generated lexers, syntax trees, and tooling.
---

Add `pragma extended` after the class header, or pass `--mode=extended`. The
grammar still lowers to the same deterministic parser pipeline.

## Grammar syntax

Extended mode adds EBNF groups, parameterized and inline rules, middle actions,
multiple entries, imports, token aliases, explicit empty rules, and constructor
parameters. The [grammar reference](/ibex/docs/grammar-reference/) covers each one.

## Generated lexers

Ibex can generate a lexer beside the parser. It supports longest-match rules,
lexical states, Unicode-aware locations, and streaming input from a String, IO,
or Fiber. See the [lexer migration guide](/ibex/docs/lexer-migration/).

## Trees and types

A grammar can produce an error-tolerant concrete syntax tree. `@node` Data ASTs
can generate visitors, listeners, and RBS for semantic values. The
[examples](/ibex/gallery/) include complete grammars.

## Tooling

Expected tokens, conflict explanations, ambiguity checks, formatting, LSP
support, diagrams, grammar tests, and production coverage share one versioned
intermediate representation. You can
[inspect a grammar in the playground](/ibex/playground/).

## Support level

Extended features mature independently and never change compatible-mode
defaults. The [maturity audit](/ibex/docs/maturity/) gives the level of each one.
