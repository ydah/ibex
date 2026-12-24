# \\Ibex

\\Ibex is an LR parser generator for Ruby. It reads racc-compatible grammar files and writes parsers in pure Ruby. When a grammar has a conflict, \\Ibex can show an input that reaches it.

## Quick Start

Install the gem and check its version.

```shell
gem install ibex
ibex --version
```

Save this grammar as `calc.y`.

```text
class Calculator
  prechigh
    left '*'
    left '+'
  preclow
rule
  expr : expr '+' expr { result = val[0] + val[2] }
       | expr '*' expr { result = val[0] * val[2] }
       | NUMBER
end

---- inner
def parse(tokens)
  @tokens = tokens
  do_parse
end

def next_token = @tokens.shift
```

Generate the parser and run it.

```shell
ibex -o calc.rb calc.y
ruby -r ./calc -e 'p Calculator.new.parse([[:NUMBER, 2], ["+", "+"], [:NUMBER, 3], ["*", "*"], [:NUMBER, 4]])'
```

The last command prints `14`.

[Open the Playground](https://ydah.github.io/ibex/playground/) to analyze a grammar in your browser.

## Reference Manual

The [\\Ibex Reference Manual](https://ydah.github.io/ibex/manual.html) covers installation, grammar files, conflicts, generated parsers, error handling and testing on one page.

- [Getting started](https://ydah.github.io/ibex/docs/getting-started/)
- [Migrating from racc](https://ydah.github.io/ibex/docs/racc-migration/)
- [Examples](https://ydah.github.io/ibex/gallery/) and [project overview](https://ydah.github.io/ibex/project/)
- [All guides and reference pages](https://ydah.github.io/ibex/docs/)

## Classes

The sidebar lists the classes that applications use with a generated parser. The [complete API reference](https://ydah.github.io/ibex/api/) also covers the generator.

## Development Documents

- [Architecture](https://ydah.github.io/ibex/docs/architecture/)
- [Development and quality checks](https://ydah.github.io/ibex/docs/development/)
- [Contributing to \\Ibex](https://github.com/ydah/ibex/blob/main/CONTRIBUTING.md)

## Supported Ruby Version

\\Ibex and its generated parsers require Ruby 3.0 or later. They have no native extension.

## License

\\Ibex is distributed under the [MIT License](https://github.com/ydah/ibex/blob/main/LICENSE.txt).
