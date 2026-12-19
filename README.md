<div align="center">

# Ibex

<p align="center">
  <a href="https://rubygems.org/gems/ibex"><img src="https://img.shields.io/gem/v/ibex?style=flat-square&amp;label=ibex&amp;color=319e8c&amp;logo=rubygems&amp;logoColor=white" alt="ibex version"></a>
  <a href="https://rubygems.org/gems/ibex"><img src="https://img.shields.io/gem/dt/ibex?style=flat-square&amp;label=ibex+downloads&amp;color=4d69af" alt="ibex total downloads"></a>
  <a href="https://rubygems.org/gems/ibex-runtime"><img src="https://img.shields.io/gem/v/ibex-runtime?style=flat-square&amp;label=ibex-runtime&amp;color=319e8c&amp;logo=rubygems&amp;logoColor=white" alt="ibex-runtime version"></a>
  <a href="https://rubygems.org/gems/ibex-runtime"><img src="https://img.shields.io/gem/dt/ibex-runtime?style=flat-square&amp;label=ibex-runtime+downloads&amp;color=4d69af" alt="ibex-runtime total downloads"></a>
  <a href="ibex.gemspec"><img src="https://img.shields.io/badge/Ruby-3.0%2B-cc342d?style=flat-square&amp;logo=ruby&amp;logoColor=white" alt="Ruby &gt;= 3.0.0"></a>
</p>

<p align="center">
  <a href="https://github.com/ydah/ibex/actions/workflows/main.yml"><img src="https://img.shields.io/github/actions/workflow/status/ydah/ibex/main.yml?style=flat-square&amp;branch=main&amp;label=CI" alt="CI status"></a>
  <a href="LICENSE.txt"><img src="https://img.shields.io/badge/license-MIT-356aa0?style=flat-square" alt="MIT license"></a>
</p>

<p align="center">
  <a href="https://github.com/ydah/ibex/actions/workflows/codeql.yml"><img src="https://img.shields.io/github/actions/workflow/status/ydah/ibex/codeql.yml?style=flat-square&amp;branch=main&amp;label=CodeQL" alt="CodeQL status"></a>
  <a href="https://ydah.github.io/ibex/api/"><img src="https://img.shields.io/badge/documentation-reference-317a66?style=flat-square" alt="Documentation"></a>
  <a href="https://github.com/ydah/ibex/issues"><img src="https://img.shields.io/github/issues/ydah/ibex?style=flat-square&amp;label=issues" alt="Open issues"></a>
</p>

<p align="center">
  <a href="#install">Install</a> · <a href="#development">Development</a>
</p>

</div>

Ibex is a Pure Ruby LR parser generator. It reads racc-compatible grammar
files, generates parsers with the familiar `do_parse` / `yyparse` API, and
requires no native extension.

The shortest path is the [Getting Started guide](https://ydah.github.io/ibex/getting-started/):
install the gem, try the calculator grammar, and then choose the compatible or
extended contract you need. You can also [inspect a grammar in the browser](https://ydah.github.io/ibex/playground/)
without uploading its source.

## Release status

Ibex is pre-1.0. The v1.0 publication decision is on hold pending an
independent review of the published error-experience evidence; feature
development continues. The default compatible mode and its current IR
contracts are the conservative adoption baseline. See the [release status](https://ydah.github.io/ibex/project/status/)
and [stability policy](docs/policy/stability.md) for the human-readable boundaries.

<!-- r001-review-status:start -->
R001: `HOLD` — [`awaiting_independent_review`](docs/evidence/error-ux-review-status-v1.json).
<!-- r001-review-status:end -->

<!-- type-stats:start -->
The current whole-library `steep stats` result is 29,971 typed calls and 2,928 untyped calls out of 33,006 (90.8% typed).
The generated signature tree contains 588 explicit `untyped` occurrences across 44 files.
<!-- type-stats:end -->

## Install

Add the generator to an application or tool project:

```sh
gem install ibex
# or, in a Gemfile:
bundle add ibex
```

Applications that only run generated parsers can depend on the smaller runtime:

```sh
bundle add ibex-runtime
```

## First parser

Save this as `calculator.y`:

<!-- calculator-grammar:start -->
```text
class Calculator
token NUM
preclow
  left '+'
  left '*'
prechigh
rule
  expr : expr '+' expr { result = val[0] + val[2] }
       | expr '*' expr { result = val[0] * val[2] }
       | NUM { result = val[0] }
end
---- inner
def parse_tokens(tokens)
  @tokens = tokens
  do_parse
end

def next_token
  @tokens.shift
end
---- footer
if $PROGRAM_NAME == __FILE__
  tokens = [[:NUM, 2], ['+', nil], [:NUM, 3], ['*', nil], [:NUM, 4]]
  puts Calculator.new.parse_tokens(tokens)
end
```
<!-- calculator-grammar:end -->

Generate and run it:

```sh
ibex -o calculator.rb calculator.y
ruby calculator.rb
# 14
```

The generated parser uses compact immutable tables and depends on
`ibex-runtime`. Use `-E` when a single self-contained generated file is more
convenient. Use `--check` in CI to detect stale generated output.

## Choose a contract

| Surface | Use it for | Maturity |
| --- | --- | --- |
| Compatible mode | Existing racc grammars and conservative migrations | Stable baseline |
| Extended mode | EBNF, imports, generated lexers, trees, types, and tooling | Preview; explicit opt-in |
| `ibex impact` | Grammar propagation, automaton, action metadata, and coverage review | Preview; read-only |
| Browser playground and incremental CST sessions | Local analysis and evaluation | Preview/Experimental; bounded |

The default frontend remains unchanged unless a grammar opts into
`pragma extended` or the command line uses `--mode=extended`. Read the
[grammar reference](https://ydah.github.io/ibex/docs/grammar-reference/),
[racc migration guide](https://ydah.github.io/ibex/docs/racc-migration/), and
[maturity audit](https://ydah.github.io/ibex/docs/maturity/) before adopting a
Preview or Experimental surface.

Use [`ibex impact`](docs/concepts/impact.md) to review where a changed nonterminal can
propagate. Its reports are deterministic and read-only; nullable boundaries and
source-only action references remain explicit limitations.

IELR is also explicit: `--algorithm=ielr` uses the conservative partition
strategy by default, while `--ielr-strategy=direct` enables the experimental
LR(0)-based construction. Direct IELR is profiled and reviewable, but it is not
the default release strategy; see the [IELR guide](docs/concepts/ielr.md).

## Trust boundary

Static frontend, formatting, documentation, LSP, IR, verification, and
browser analysis treat grammar actions and user sections as opaque source.
Generated parsers and semantic parses execute application Ruby and are not
sandboxes. The playground runs in a local Web Worker, does not upload grammar
source, and never executes parser actions or user-code sections. Its limits and
non-goals are documented in the [playground guide](https://ydah.github.io/ibex/playground/).

## Where to go next

- [Documentation hub](https://ydah.github.io/ibex/docs/) — task-oriented entry points.
- [Grammar gallery](https://ydah.github.io/ibex/gallery/) — executable examples with declared tests.
- [API reference](https://ydah.github.io/ibex/api/) — generated Ruby API documentation.
- [Configuration model](https://ydah.github.io/ibex/docs/configuration-model/) — grammar-owned and invocation-owned settings.
- [Project status and evidence](https://ydah.github.io/ibex/project/) — release, roadmap, and bounded claims.
- [Contributing](CONTRIBUTING.md) and [security reporting](SECURITY.md) — community workflow.

## Development

Clone the repository only when you need to contribute or run the complete
quality suite:

```sh
git clone https://github.com/ydah/ibex.git
cd ibex
bundle install
bundle exec rake
npm ci
npm run test:site
```

The [development guide](https://ydah.github.io/ibex/docs/development/) lists
the focused frontend, type, evidence, browser, and workflow checks.

## Decisions and evidence

The public reference also indexes the [direct IELR decision](docs/records/ielr/direct-ielr-decision.md),
[direct multi-entry decision](docs/records/ielr/direct-multi-entry-decision.md),
[verifier trust boundary](docs/policy/verifier-trust-boundary.md), and the
[error-experience review status](docs/evidence/error-ux-review-status-v1.json). These
records scope claims to their evidence and revision; they do not change the
compatible installation path above.

Ibex is available under the [MIT License](LICENSE.txt).
