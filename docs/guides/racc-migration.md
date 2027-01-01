---
title: Migrating from racc
description: Move a racc grammar to Ibex with explicit compatibility checks and runtime boundaries.
---

# Migrating from racc

Ibex targets grammar-file compatibility, generated parser public API compatibility, and the main racc CLI options. It does not
copy racc's internal table arrays, internal method names, native runtime, or generated source layout.

## Typical migration

1. Run `ibex migrate-check grammar.y` and resolve any errors. Use `--format=json` for CI.
2. Generate a reviewable parity harness with
   `ibex migrate-harness --samples=20 --invalid=20 -o migration_harness.rb grammar.y`. It starts with up to 20 different
   sentences of the grammar, and up to 20 inputs that the grammar rejects, in which the value of each token is its text. The
   rejected inputs compare how both parsers handle syntax errors. See [Known differences](#known-differences) for the results
   that can differ. A token that `convert` maps to a constant is written as `{ code: "Lexer::NUMBER" }` and evaluated in the
   parser class. Add cases with real token values, and run `ruby migration_harness.rb grammar.y` inside an isolation boundary
   appropriate for the grammar code. The environment variables `RACC` and `IBEX` name other commands than `racc` and `ibex`.
3. Run `ibex -o parser.rb grammar.y` in place of `racc -o parser.rb grammar.y`.
4. Change the generated-file runtime dependency from deployment packaging only; application calls to `do_parse`, `yyparse`,
   `next_token`, `on_error`, `token_to_str`, `yyerror`, `yyerrok`, and `yyaccept` remain the same.
5. Use `-E` if the generated parser must be a single file with no installed Ibex gem.
6. Keep the default `--mode=default` until intentionally adopting EBNF or names. Extended grammars can make that choice locally by
   placing `pragma extended` immediately after their class header instead of requiring `--mode=extended` at each invocation.

## CLI mapping

| Option | Ibex behavior |
|---|---|
| `-o`, `--output-file` | Select generated parser path |
| `-t`, `--debug`; `-g` | Generate a debug-capable parser; `-g` is accepted as an obsolete alias |
| `-v`, `-O` | Write the independent state report and optional path |
| `-e [RUBY]` | Add a shebang and executable permission |
| `-E`, `--embedded` | Embed the Pure Ruby runtime |
| `-F`, `--frozen` | Accepted; Ibex always emits frozen-string magic comments |
| `--rbs[=FILE]` | Ibex extension; emit a generated parser signature |
| `--action-source[=FILE]` | Ibex extension; emit a non-executable Steep shadow of semantic methods |
| `--warnings=all,error` | Ibex extension; display or promote structured grammar diagnostics |
| `--line-convert-all`, `-l` | Map header/inner/footer too, or disable all source mapping |
| `-a` | Generate methods for implicit actions |
| `--superclass` | Override the grammar superclass |
| `-C`, `-S` | Check only; show pipeline status |
| `-P`, `-D` | Accepted no-ops because they expose generator internals |
| `--version`, `--runtime-version`, `--copyright`, `--help` | Informational output |

Ibex defaults to `<input>.rb`; racc 1.8.1 was observed to default to `<input>.tab.rb`. Use `-o` for portable scripts.
With `-v` and `-o out/p.rb`, racc writes the report to `out/p.output`. Ibex writes it next to the grammar. Use `-O` to choose the
same file in both.
By default, semantic actions and `inner` methods report grammar-file lines while `header` and `footer` retain generated-file
lines. `--line-convert-all` maps every user-code section; `-l` maps none. The mapping is retained through IR JSON resumption.
For static action checking, combine `--rbs --action-source`; configure the generated `.rbs` and `.actions.rb` in the
application's Steep target, and run Steep separately. The shadow is check-only input and must not replace or be required by the
runtime parser.

`migrate-check` never executes semantic actions or `header`/`inner`/`footer` code. `migrate-harness` also only writes source. The
generated harness is the explicit execution step: after reviewed cases are added, it invokes both generators and executes both
generated parsers in bounded child processes. It compares results by `inspect` without object addresses. For rejected input it
compares the number of tokens left, and the message only if your code raised it. This is not a sandbox; use a container or VM for untrusted grammar code. See
[ADR 0012](../decisions/0012-bounded-nonexecuting-analysis.md).

## Compatibility baseline

The repository probes and their exact reproduction commands are recorded in
[`racc-migration-evidence.md`](../records/racc-migration-evidence.md). That matrix is an
internal evidence index: it distinguishes self-authored black-box coverage
from the separately pinned public-gem migration suites and does not turn either
set into a claim of third-party adoption or performance parity.

The compatibility claims above were checked on 2026-07-22 against racc 1.8.1 using only its public documentation, `racc --help`,
and black-box execution. Ibex does not inspect racc implementation files or generated source. Self-authored probes compare
observable results for arithmetic precedence, empty rules, string tokens, `convert`, `no_result_var`, inline actions,
dangling-else `expect`, error recovery, source-line conversion, and a generated 500-production grammar.

Precedence-resolved conflicts remain visible in Automaton IR but are excluded from the CLI conflict count and `expect`. Error
recovery probes compare result values and the public `on_error` arguments. These tests skip when the `racc` executable is absent.

Application-defined parser initializers do not have to call `super`; the runtime completes its isolated session state on first
use while retaining application-owned instance variables. During parsing, the historical `@vstack` and `@racc_vstack` names
both refer to the live semantic-value stack for read compatibility. They are internal aliases: applications may inspect them
while tokenizing but must not mutate, replace, or retain them across parser sessions.

When a state has exactly one action and that action is a reduction, a compatible-mode parser reduces before it requests the
next token, as racc does. A lexer that reads state set by semantic actions therefore observes the same order. In a grammar
that uses `@$`, `@1`, or `result_loc`, empty productions still wait for the lookahead because it supplies their location.
Extended-mode parsers without generated lexer states always read the lookahead first.

An unqualified `ParseError` in a parser method or semantic action resolves through `Runtime::Parser`, so application actions can
keep their existing explicit rejection path. Structured failures remain available as `Ibex::Runtime::ParseError`.

## Known differences

- Generated source and internal table representations are intentionally different.
- `.output` report formatting is independent and contains additional resolved-conflict and witness data.
- An undeclared invalid token was observed to enter racc's `error` production without `on_error`. Ibex intentionally reports the
  unknown lookahead through `on_error` first, then recovers if the callback returns. Declared invalid tokens match in the
  black-box recovery probe.
- `expect` mismatches are warnings unless the grammar declares `error_on_expect_mismatch`. The declaration follows racc: it
  covers shift/reduce conflicts only and is ignored when the grammar has none. Unlike racc, Ibex writes no parser when it
  fails. `ibex --warnings=error` fails on every mismatch.
- Racc silently ignores an undeclared symbol in a precedence override such as `= LOW`. Ibex reports it as an error.
- A user-code marker cannot name an external file. `---- header = file.rb` is an error; move the code into the section.
- In compatible mode, `name:value` with no surrounding spaces is reported as an extended-mode named reference. Put a space
  after the colon when `name` starts a rule on the same line as the previous one.
- When a state has several actions, Ibex reports a syntax error before running a default reduction, so `on_error` can see an
  earlier value stack than under racc. If `on_error` returns, Ibex runs the default reductions and then recovers as racc does.
  Reductions that need no lookahead run first in both.
- Recovery can still differ when a reduction, such as a middle action, comes directly before `error` in a rule.
- In a middle action, `val` holds the values of the symbols before it in Ibex. Racc was observed to pass an empty array.
- `yyaccept` in an action returns the current `result` in Ibex. Racc was observed to return the bottom of the value stack without
  the current rule, which is `nil` when the start rule calls it. `migrate-check` warns about these actions.
- Racc raises an error when a token is not an array of two elements, or when the `yyparse` method returns before it yields an
  end token. Ibex reads a bare type as a token without a value, and reads the return as the end of the input.
- A token of type `nil`, such as `[nil, "?"]`, ends the input in Ibex, so the parser can accept only the part before it. Racc
  reports it as a syntax error. Make your lexer raise an error, or return another type, for text that it cannot read.
- The end-of-input token is displayed as `$eof`; racc displays `$end`.
- After `yyerror` in the action at the end of a rule, racc was observed to discard one more stack entry than Ibex before it
  looks for an `error` production. In `list: item | list item`, racc then loses the items before the error, and Ibex keeps
  them. Both agree if an action before the last symbol of the rule calls `yyerror`. `migrate-check` warns about these actions.
- In a grammar whose start symbol derives itself, racc counts the conflict between accepting and reducing. Ibex accepts and
  does not report it.
- `require "racc/parser"` replacement and previously generated racc parser table compatibility are out of scope.
