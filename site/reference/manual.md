# Ibex Reference Manual

## Foreword

Ibex is an LR parser generator for Ruby. It turns a grammar, decorated with semantic actions written in Ruby, into a parser. It accepts the grammar files of racc, and it adds tools for understanding conflicts, writing error messages and testing grammars.

This manual explains how to use Ibex. It does not teach context-free grammars or LR parsing. If you have never used a parser generator, read the parsing chapters of a compiler textbook first, or start with [A first parser](#a-first-parser) and return here when you have a question.

### What Ibex produces

By default, the generated parser is a Ruby class that loads the library `ibex-runtime`. With `-E`, Ibex copies that library into the generated file, which then needs no gem. Both forms are pure Ruby.

Ibex can also write reports about the parser, an RBS signature, and the grammar or automaton as JSON.

### Two modes

The *compatible mode* is the default. It accepts racc grammars and is Stable.

The *extended mode* adds syntax that racc does not have. A grammar asks for it with `pragma extended`, or you pass `--mode=extended`. This manual marks such syntax as *extended*.

### Caveat

Most of the extended syntax is Preview. It can change before version 1.0, with a migration note. The [maturity audit](https://ydah.github.io/ibex/docs/maturity/) lists the status of every feature. Read it before you depend on one.

## A first parser

Ibex requires Ruby 3.0 or later. Install it from RubyGems.

```shell
gem install ibex
```

Save this file as `calc.y`.

```text
class Calculator
  prechigh
    left '*'
    left '+'
  preclow
rule
  expr : expr '+' expr { result = val[0] + val[2] }
       | expr '*' expr { result = val[0] * val[2] }
       | '(' expr ')'  { result = val[1] }
       | NUMBER
end

---- inner
def parse(tokens)
  @tokens = tokens
  do_parse
end

def next_token = @tokens.shift
```

Generate the parser with `ibex -o calc.rb calc.y`. Then save this program as `run.rb` in the same directory.

```ruby
require_relative "calc"

tokens = [[:NUMBER, 2], ["+", "+"], [:NUMBER, 3], ["*", "*"], [:NUMBER, 4]]
p Calculator.new.parse(tokens)
```

`ruby run.rb` prints `14`. The rules alone do not say that multiplication comes first. The `prechigh` block does.

An application that ships generated parsers and never runs the generator can depend on the smaller gem `ibex-runtime`.

## Usage

Ibex is invoked as follows.

```text
ibex [options] GRAMMAR
ibex COMMAND [options] ...
```

The first form generates a parser. Unless `-o` says otherwise, `calc.y` produces `calc.rb`. The exit status is 0 on success and 1 on an error. Commands that search within a limit use status 2 when they reach it.

### Output options

| Option | Effect |
| --- | --- |
| `-o`, `--output-file=FILE` | Write the parser, or the form that `--emit` selects, to `FILE` |
| `-E`, `--embedded` | Copy the runtime into the parser |
| `-e`, `--executable [RUBY]` | Add a `#!` line and make the file executable |
| `--superclass=CLASS` | Replace the superclass named in the grammar |
| `--rbs[=FILE]` | Write an RBS signature |
| `--action-source[=FILE]` | Write the actions as a Ruby file for a type checker. Do not load it |
| `--manifest[=FILE]` | Write a JSON list of the inputs and outputs with their digests |
| `--messages=FILE` | Include [messages for syntax errors](#error-handling-messages) |
| `--table=FORMAT` | Write `compact` or `plain` tables. Both parse the same input |
| `--cst-trivia=POLICY` | Choose where a [concrete tree](#concrete-syntax-trees) keeps whitespace |
| `-a`, `--no-omit-actions` | Write a method for each rule without an action |
| `--line-convert-all` | Report grammar lines for errors in every Ruby section |
| `-l`, `--no-line-convert` | Report lines of the generated file |
| `-t`, `--debug` | Generate a parser that can [trace its steps](#tracing-a-parser). `-g` is an old name for this option |

### Construction options

| Option | Effect |
| --- | --- |
| `--mode=MODE` | Read the grammar in `default` or `extended` mode |
| `--algorithm=NAME` | Build `lalr`, `ielr`, `lr1` or `slr` tables. See [Conflicts that LALR creates](#conflicts-that-lalr-creates) |
| `--ielr-strategy=NAME` | Choose how IELR splits states, with `partition` or `direct` |
| `--ielr-report` | Report where the actions of IELR and canonical LR(1) differ |
| `--suggest-ielr` | Say whether IELR would remove conflicts |
| `--remove-unreachable` | Drop states that no input reaches after conflicts are resolved. For IELR only |
| `--entry-isolation` | Build separate states for each [start symbol](#start-symbols) |

### Checks and warnings

| Option | Effect |
| --- | --- |
| `-C`, `--check-only` | Check the grammar and write nothing. Conflicts are not reported |
| `--check` | Compare the existing output with a new result and write nothing |
| `--warnings=CATEGORIES` | Use `all` to print warnings, `error` to fail on them, `all,error` for both, or `none` |
| `-S`, `--output-status` | Print each step |
| `--lang=LANG` | Print diagnostics in English (`en`) or Japanese (`ja`) |

`--warnings=all` reports terminals that are undeclared or unused, rules that nothing reaches, precedence that nothing uses or that is declared twice, actions and code blocks that are not valid Ruby, and actions that read a `val[N]` that no symbol fills. In CI, `ibex -C --warnings=error GRAMMAR` fails on any of these and on an unexpected conflict.

### Reports

| Option | Effect |
| --- | --- |
| `-v`, `--verbose` | Write a description of every state |
| `-O`, `--log-file=FILE` | Choose the file for that description |
| `--counterexamples` | Add an example input for each conflict |
| `--counterexample-max-tokens=N`, `--counterexample-max-configurations=N` | Limit the search for those examples |
| `--dot=FILE`, `--mermaid=FILE` | Draw the automaton as a graph |
| `--html=FILE` | Write a report that opens in a browser |
| `--railroad=FILE` | Draw the grammar as a railroad diagram |

### Other options

| Option | Effect |
| --- | --- |
| `--watch` | Generate again whenever the grammar changes |
| `--emit=FORMAT` | Write an intermediate form to the standard output, or to the file of `-o`: `ast`, `sets`, `lexer-ir`, `grammar-ir` or `automaton-ir` |
| `--from=FORMAT` | Continue from an intermediate form |
| `--version`, `--runtime-version`, `--copyright`, `--help` | Print information and exit |
| `-F`, `--frozen`, `-P`, `-D FLAGS` | Accepted for racc compatibility, without effect |

### Commands

| Command | Purpose |
| --- | --- |
| `explain`, `check --ambiguity`, `fix` | Work on [conflicts](#conflicts) |
| `samples`, `debug`, `test`, `coverage` | [Try a grammar](#trying-a-grammar) |
| `errors` | Maintain [error messages](#error-handling-messages) |
| `diff`, `impact`, `compare`, `equiv` | Review a change to a grammar |
| `verify`, `validate-ir`, `fuzz`, `reduce` | Check tables and find small failing inputs |
| `fmt`, `doc`, `metrics`, `diagnose`, `lsp` | Format, document, measure and edit grammars |
| `migrate-check`, `migrate-harness` | Move [from racc](#comparison-with-racc) |
| `import bison` | Read a Bison grammar for analysis |
| `config` | Show which settings are in effect |

Each command accepts `--help`. The [command reference](https://ydah.github.io/ibex/docs/grammar-reference/#analysis-and-visualizations) describes their limits and reports.

## Lexical conventions

A *terminal* is an uppercase name, such as `NUMBER`, or a quoted string, such as `'+'`. A lowercase name is a *nonterminal*. The name `error` is reserved for [recovery](#error-handling-the-error-token).

A comment starts with `#` and ends with the line, or is enclosed in `/*` and `*/`. A semicolon may end a rule. It has no other meaning.

An action starts at `{` and ends at the matching `}`. Ibex reads Ruby strings, regular expressions, heredocs and comments inside it, so a brace in a string does not end the action.

In compatible mode, a name followed by `:` starts a rule. Put a space after the colon, because `name:value` is extended syntax for [a named value](#names-instead-of-numbers).

## Syntax of grammar files

```text
grammar     ::= class NAME [ < NAME ]
                declaration ...
                rule
                definition ...
                end
                section ...

declaration ::= token TERMINAL ...
              | prechigh level ... preclow
              | preclow level ... prechigh
              | start nonterminal
              | expect NUMBER
              | error_on_expect_mismatch
              | options option ...
              | convert conversion ... end

level       ::= ( left | right | nonassoc ) TERMINAL ...
conversion  ::= TERMINAL 'Ruby expression'

definition  ::= nonterminal : alternative | ... | alternative [ ; ]
alternative ::= [ item ... ] [ = TERMINAL ] [ { Ruby } ]
item        ::= TERMINAL | nonterminal | error | { Ruby }

section     ::= ---- header | ---- inner | ---- footer
                Ruby lines
```

This is the compatible syntax. [Advanced features](#advanced-features) describes the extensions.

The class name may contain `::`. The superclass is `Ibex::Runtime::Parser` unless the grammar names another one, which must inherit from it.

### Tokens

`token` declares terminals. It is optional, but it catches spelling mistakes. Once a grammar declares its tokens, `--warnings=all` reports a terminal that is not in the list.

```text
token NUMBER STRING
```

A lexer returns the Symbol `:NUMBER` for `NUMBER` and the String `"+"` for `'+'`. Use `convert` for a lexer that returns other objects. The right column is Ruby source in quotes.

```text
convert
  NUMBER 'Integer'
  PLUS   ':plus'
end
```

With this block, the lexer returns the class `Integer` for a number and the Symbol `:plus` for `PLUS`.

### Priority and associativity

A block from `prechigh` to `preclow` lists operators from the highest priority to the lowest. Operators on one line share a level.

```text
prechigh
  nonassoc UMINUS
  left     '*' '/'
  left     '+' '-'
  nonassoc '<' '>'
preclow
```

The first word says how operators of one level combine.

- `left` reads `1 - 2 - 3` as `(1 - 2) - 3`.
- `right` reads it as `1 - (2 - 3)`.
- `nonassoc` makes `1 < 2 < 3` a syntax error.

These declarations have one purpose, which is to resolve conflicts. The rules for that are in [When precedence resolves a conflict](#when-precedence-resolves-a-conflict).

### Start symbols

The first rule is the start symbol unless the grammar contains `start NAME`.

In extended mode, `start` accepts several names. `start program expr` gives the parser the methods `parse_program` and `parse_expr`. `do_parse` uses the first name.

### Expected conflicts

`expect N` states that the grammar has exactly `N` unresolved shift/reduce conflicts. Ibex warns when the number differs. With `error_on_expect_mismatch`, it fails instead.

Declare a number only after you have looked at each conflict with `ibex explain`.

### Options

`options no_result_var` makes the last expression of an action its value. Without it, an action assigns `result`.

`options no_omit_action_call` generates a method for every rule, including those without an action.

### Rules

A definition names a nonterminal and lists its alternatives. An alternative without items matches empty input. Put a comment there, or write `%empty` in extended mode.

```text
items : /* empty */    { result = [] }
      | items item     { result = val[0] << val[1] }
```

`= TERMINAL` gives an alternative the priority of that terminal. The usual example is a minus sign with one operand. The lexer never returns `UMINUS`. The name exists only for its priority.

```text
expr : '-' expr = UMINUS { result = -val[1] }
```

### Semantic actions

An action runs when the parser has recognized its alternative. It is a method of the parser, so it can use instance variables and call methods from the `inner` section.

| Name | Meaning |
| --- | --- |
| `val` | An Array with the values of the items |
| `result` | The value of the alternative. It starts as `val[0]` |
| `@1`, `@2`, ... | [Locations](#locations) of the items |
| `@$` | The location of the whole alternative |

Without an action, the value is `val[0]`, or `nil` for an empty alternative.

An action can also stand between two items. It runs before the parser reads what follows, and its value takes a place in `val`.

```text
block : '{' { @scope = Scope.new(@scope) } statements '}'
```

Here `val[1]` is the value of the action and `val[2]` the value of `statements`. Such an action is an empty rule in disguise, so it can create a conflict.

### Ruby sections

`header` is placed before the class, `inner` inside it, and `footer` after it. `inner` is the place for `next_token` and helper methods. A section can appear more than once, and the parts keep their order.

## Advanced features

This chapter describes extended syntax. Start the grammar with `pragma extended` after the class name.

### Repetition and groups

| Syntax | Value |
| --- | --- |
| `item?` | The value of the item, or `nil` |
| `item*` | An Array, possibly empty |
| `item+` | An Array with at least one value |
| `separated_list(item, separator)` | An Array of the items, possibly empty |
| `separated_nonempty_list(item, separator)` | An Array with at least one item |
| `(a b)` | An Array of two values. A group accepts `?`, `*` and `+` |

A group can contain alternatives but no actions. Give the group a name of its own when you need one.

### Names instead of numbers

`item:name` makes a value available as a local variable.

```text
class Assignment
pragma extended
rule
  assignment : NAME:target '=' NUMBER:value { result = { target => value } }
end
```

A name stays correct when you add an item to the alternative. An index in `val` does not.

### Parameterized rules

A rule can take parameters. Each use with different arguments creates its own rules.

```text
class Pairs
pragma extended
token NUMBER WORD
rule
  document : pair(NUMBER) pair(WORD)
  pair(X)  : '(' X:left ',' X:right ')' { result = [left, right] }
end
```

There must be no space between the name and the parenthesis. `pair (NUMBER)` is a symbol followed by a group.

### Inlining

`%inline` replaces each use of a rule with its alternatives before Ibex builds the tables. This can remove a conflict. Consider a rule for operators.

```text
class Operators
pragma extended
prechigh
  left '*'
  left '+'
preclow
rule
  expr : expr op expr { result = val[0].send(val[1], val[2]) }
       | NUMBER
  %inline op : '+' | '*'
end
```

Without `%inline`, this grammar has two conflicts. The alternative `expr op expr` contains no terminal, so it has no priority to compare with `'+'` and `'*'`. With `%inline`, Ibex sees `expr '+' expr` and `expr '*' expr`, and the precedence block applies. The actions and their values stay the same.

### Splitting a grammar

`import "parts/number.y"` adds the declarations and rules of another file. That file starts with `fragment` instead of a class.

```text
fragment
  token NUMBER
rule
  number : NUMBER
end
```

The path is relative to the importing file and cannot leave the directory of the main grammar. A fragment has no Ruby sections, start symbol or options. A file that is imported twice is added once.

### Generated lexers

A `lexer` block replaces a handwritten `next_token`.

```text
class Lists
pragma extended
token NUMBER
lexer
  skip /\s+/
  NUMBER /\d+/ { |text| Integer(text, 10) }
  on /[\[\],]/ { |text| emit text, text }
end
%test accept "[1, 2, 3]"
%test accept "[]"
%test reject "[1, ]"
rule
  list : '[' separated_list(NUMBER, ','):items ']' { result = items }
end
```

`Lists.new.parse("[1, 2, 3]")` returns `[1, 2, 3]`.

At each position, the pattern with the longest match wins. The earlier one wins a tie. `NUMBER /.../` emits that token, `skip` consumes text, and `on` runs a block that calls `emit` or `skip`. `state NAME do ... end` holds patterns that apply only after `push_state :NAME`, such as those inside a string literal.

Patterns are Ruby regular expressions. A pattern with nested repetition can take very long on some input. `--warnings=all` reports common cases.

### Syntax trees

`@node` builds a tree without an action.

```text
class Sums
pragma extended
prechigh
  left '+'
preclow
rule
  expr : expr '+' expr @node Add(left, operator, right)
       | NUMBER        @node Number(value)
end
```

Ibex defines `Sums::AST::Add` and `Sums::AST::Number` with these fields. It also defines `Visitor` and `Listener` classes to walk the tree, and `--rbs` describes all of them.

### Concrete syntax trees

`pragma cst` keeps every token, comment and space, so that a tool can print the source again. `parse_with_syntax(source)` returns the value, the tree and the diagnostics. See the [guide to concrete syntax trees](https://ydah.github.io/ibex/docs/cst/).

### Constructor parameters

`%param context` adds a required keyword argument to `new`. Actions can use `context`, and other methods use `@context`.

## Conflicts

A conflict is a state in which the parser has two possible actions for the same next token. In a *shift/reduce* conflict, it can read the token or finish a rule. In a *reduce/reduce* conflict, it can finish either of two rules.

### When precedence resolves a conflict

For a shift/reduce conflict, Ibex compares the priority of the token with the priority of the rule. A rule has the priority of its last terminal, unless `= TERMINAL` names another. If the last terminal has no priority, neither has the rule.

1. If the rule has the higher priority, the parser reduces.
2. If the token has the higher priority, the parser shifts.
3. If they are equal, `left` reduces, `right` shifts, and `nonassoc` makes the token a syntax error.

Such a conflict is resolved, and Ibex does not report it. If the token or the rule has no priority, the conflict is *unresolved*. Precedence never resolves a reduce/reduce conflict.

### How a conflict is explained

This grammar has the classic conflict.

```text
class Statements
rule
  statement : IF EXPR THEN statement
            | IF EXPR THEN statement ELSE statement
            | OTHER
end
```

Ibex generates a parser and warns.

```text
if.y:1:1: 1 shift/reduce conflicts; expected 0
```

`ibex explain if.y` describes the conflict in terms of the grammar.

```text
Conflict 1: state 6, shift/reduce, token ELSE
  1. Reach state 6 with the witness prefix.
     Unifying counterexample: IF EXPR THEN IF EXPR THEN OTHER • ELSE OTHER
  2. The lookahead permits these competing actions:
     - shift to state 7
     - reduce by production 0
  3. Resolution: default_shift chose shift.
```

The dot marks the position of the parser. Everything before it has been read, and `ELSE` comes next. The example is *unifying*, which means that the whole sentence has two parses. This proves that the grammar is ambiguous.

The report continues with both derivations. The first one belongs to the shift.

```text
statement (production 0)
|- IF
|- EXPR
|- THEN
`- statement (production 1)
   |- IF
   |- EXPR
   |- THEN
   |- statement (production 2)
   |  `- OTHER
   |- ELSE
   `- statement (production 2)
      `- OTHER
```

`ELSE` is part of the inner statement. Reading `ELSE` now is therefore possible. The second derivation belongs to the reduction.

```text
statement (production 1)
|- IF
|- EXPR
|- THEN
|- statement (production 0)
|  |- IF
|  |- EXPR
|  |- THEN
|  `- statement (production 2)
|     `- OTHER
|- ELSE
`- statement (production 2)
   `- OTHER
```

`ELSE` is part of the outer statement. The inner statement must end first, so reducing is possible too. The question for the author is which `IF` the `ELSE` belongs to.

Sometimes the report shows a *nonunifying* witness instead. It is an input that reaches the conflict, but it does not prove that the grammar is ambiguous. `--state` and `--token` select one conflict in a large grammar.

### What happens to an unresolved conflict

Ibex follows yacc. It prefers the shift, and between two rules it prefers the one that is written first. If the parser could shift or finish several rules, Ibex picks the first rule and then compares it with the shift.

For the grammar above, this gives the usual result, because `ELSE` joins the nearest `IF`. Do not rely on it without looking. The same default makes `1 - 2 - 3` mean `1 - (2 - 3)`.

This choice can produce a parser that never stops. In the next grammar, both `opt` and `tail` can be empty.

```text
class Options
rule
  command : opts tail
  opts    : | opts opt
  opt     : 'o' |
  tail    : 'x' |
end
```

At the end of the input, the parser adds an empty `opt` to `opts` again and again. Ibex searches for such an input and reports the rule that repeats.

```text
options.y:4:15: the parser never stops on the input $eof; it repeats this rule of opts without reading a token
```

To correct this grammar, remove the empty alternative of `opt`. The list `opts` can already be empty.

If the grammar uses `error`, the input can contain a syntax error. The parser then stops only if `on_error` raises an exception.

### Removing a conflict

- **State the priority.** For operators, a `prechigh` block is the shortest answer.
- **Rewrite the rules** so that only one parse exists.
- **Inline a rule** that hides an operator. See [Inlining](#inlining).
- **Accept it.** If the default is what you want, write `expect 1`.

`ibex fix GRAMMAR` proposes changes. It offers only those that keep what the parser accepts and builds today, within its search limits. For `expr : expr '-' expr`, it proposes `right`, because the parser shifts today. For an `if` rule with an optional `ELSE`, it proposes `right THEN ELSE`. If you want `left`, you have to decide that yourself.

`ibex check --ambiguity GRAMMAR` searches for a sentence with two parses. Status 1 means that it found one, and status 2 that it reached its limit. Status 0 means that it found none within the limits, which is not a proof.

### Conflicts that LALR creates

LALR merges states to keep tables small. The merge can create a reduce/reduce conflict in a grammar that has none.

```text
class Merged
rule
  s : A x D | B y D | A y E | B x E
  x : C
  y : C
end
```

After `A C`, the next token decides between `x` and `y`. The same is true after `B C`, with the opposite answer. LALR merges the two states and reports two conflicts. IELR keeps them apart and reports none.

| Algorithm | States here | Conflicts here |
| --- | --- | --- |
| `slr` | 13 | 2 |
| `lalr` | 13 | 2 |
| `ielr` | 14 | 0 |
| `lr1` | 14 | 0 |

If a conflict makes no sense in terms of your grammar, run Ibex with `--suggest-ielr`. IELR splits only the states that need it, while `lr1` splits all of them. In extended mode, a `parser algorithm ielr end` block records the choice in the grammar. IELR is Preview.

### The end of the input

Ibex accepts a sentence only when the input ends after it. A parser therefore asks the lexer for one token more than the sentence contains.

This matters when the input does not end, as in a program that reads commands from a terminal. Give each command a final token, and call `yyaccept` when it arrives.

```text
class Commands
rule
  command : expr ';' { result = val[0]; yyaccept }
  expr    : expr '+' NUMBER { result = val[0] + val[2] }
          | NUMBER
end

---- inner
def read(tokens)
  @tokens = tokens
  do_parse
end

def next_token = @tokens.shift
```

`read` returns after the first `;` and leaves the following tokens in the Array. In compatible mode, a parser that can only reduce does so before it asks for a token. In extended mode with a handwritten lexer, it reads the token first.

## Locations

A token can carry a location as a third element.

```text
[:NUMBER, 2, { file: "in.calc", line: 1, column: 3 }]
```

`Ibex::Location.new(line: 1, column: 3)` is an object with the same purpose. Lines and columns start at 1. A [generated lexer](#generated-lexers) supplies locations by itself.

| Expression | Meaning |
| --- | --- |
| `@1` | The location of the first item |
| `loc(1)`, `loc(:name)` | The same, by number or by name |
| `@$`, `result_loc` | The location of the whole alternative |

For a terminal, `@1` is the object that the lexer supplied. For a nonterminal it is a `LocationSpan`, and `@$` always is. A span has the methods `line`, `column`, `end_line` and `end_column`.

A span covers the first to the last item that has a location. An empty alternative has no items, so its span has no width and lies at the next token. For that reason, the parser reads the next token before it reduces an empty alternative in a grammar that uses locations.

A parser does not store locations if its tokens have none and no action uses them.

## Trying a grammar

You can test a grammar before its actions or its lexer exist. The first two commands below work on the grammar alone and never run your Ruby code.

### Sentences of a grammar

`ibex samples GRAMMAR` prints sentences that the grammar accepts, one JSON Array per line. For the grammar with `IF`, two of them are these.

```text
["IF","EXPR","THEN","OTHER"]
["IF","EXPR","THEN","OTHER","ELSE","OTHER"]
```

A sentence that surprises you shows a rule that is too permissive. `--rule=NAME` starts from another rule, and `--strategy=coverage` favors rules that were not used yet.

### Running the tables

`ibex debug` runs the tables on a list of tokens.

```shell
ibex debug calc.y NUMBER "'+'" NUMBER
```

It prints each shift and reduction and ends with `status=accepted` or `status=error`. The exit status is 0 or 1.

### Tests in the grammar

In extended mode, `%test accept` and `%test reject` state what the parser should do with a source text. The grammar in [Generated lexers](#generated-lexers) has three of them.

```shell
ibex test --coverage=100 lists.y
```

```text
ok 1 - accept lists.y:9
ok 2 - accept lists.y:10
ok 3 - reject lists.y:11
3 tests, 0 failures
production coverage: 5/5 (100.0%), required 100%
```

`--coverage=100` fails if a rule was never used, and lists those rules with their positions. This command runs your actions in a separate process. The process is not a sandbox.

### Tracing a parser

Generate with `-t`, then set `yydebug` on the parser object.

```text
ibex: start state 0
ibex: read NUMBER
ibex: shift NUMBER -> state 3
ibex: reduce 3 (1) -> state 1
ibex: read '+'
```

The state numbers are those in the report from `ibex -v`. The trace does not print values, because they may be private. In extended mode, `%printer NUMBER { value.to_s }` prints the values of one symbol.

## Generated parser

A generated class has four interfaces. They use the same tables and actions.

### The parser asks for tokens

`do_parse` calls your method `next_token` until the input ends. The method returns `[type, value]` or `[type, value, location]`. At the end it returns `nil` or `[false, nil]`.

### A method yields tokens

`yyparse(object, :each_token)` calls that method on the object. The method yields each token, and yields `[false, nil]` at the end. It can also yield the type and the value as two arguments.

### The caller supplies tokens

`push` accepts one token and returns `:need_more`. `finish` ends the input and returns the value. This suits input that arrives in pieces, because your code keeps control between tokens.

```ruby
parser = Calculator.new
parser.push(:NUMBER, 1) # => :need_more
parser.push("+", "+")   # => :need_more
parser.push(:NUMBER, 2) # => :need_more
parser.finish           # => 3
```

Call `reset_push` to use the parser again.

### The parser reads source text

With a [generated lexer](#generated-lexers), `parse(source)` accepts a String, an IO or a Fiber.

### Methods for actions

| Method | Effect |
| --- | --- |
| `yyaccept` | Stop and return the current value |
| `yyerror` | Treat the current position as a syntax error |
| `yyerrok` | Leave recovery at once |
| `token_to_str(id)` | Return the name of a token |
| `expected_tokens` | Return the tokens that are possible now |

### Observing a parse

`observe` calls a block for each event. The events are `start`, `shift`, `reduce`, `error`, `recover`, `discard`, `accept` and `reject`.

```ruby
parser = Calculator.new
parser.observe { |event| puts event.type }
```

For a few kinds of event, you can override `on_shift` or `on_reduce` instead.

### Limits and threads

Generated tables are immutable and can be shared. Use one parser object for each parse that runs at the same time.

A parse can use 10,000 stack entries and 100 recoveries. Beyond that it raises `Ibex::Runtime::ResourceLimitError`. You can choose other limits.

```ruby
limits = Ibex::Runtime::ResourceLimits.new(max_stack_depth: 50_000)
Calculator.new(resource_limits: limits)
```

### Trusted code

A generated parser runs the Ruby code in its grammar, both when it is loaded and when it parses. Use only grammars that you trust. Commands that format or analyze a grammar do not run that code.

## Error handling: the error token

When no action is possible for the next token, the parser calls `on_error(token_id, value, stack)`. By default this method raises `Ibex::Runtime::ParseError`.

```text
in.calc:1:3: unexpected NUMBER; expected $eof, '*', '+' (2)
1 2
  ^
```

The exception has the methods `location`, `token_name`, `token_value` and `expected_tokens`. If one error is enough for your application, you can stop reading here.

### Recovering from an error

To report several errors, override `on_error` so that it returns. Then tell the parser where it can continue, with an alternative that contains the terminal `error`.

```text
class Program
rule
  program   : statement         { result = [val[0]] }
            | program statement { result = val[0] << val[1] }
  statement : NUMBER ';'        { result = val[0] }
            | error ';'         { result = :skipped }
end

---- inner
attr_reader :errors

def parse(tokens)
  @tokens = tokens
  @errors = []
  do_parse
end

def next_token = @tokens.shift

def on_error(token_id, _value, _stack)
  @errors << "unexpected #{token_to_str(token_id)}"
end
```

For the tokens `1 ; + ; 2 ;`, this parser returns `[1, :skipped, 2]` and records one error. It proceeds as follows.

1. It calls `on_error`. If the method returns, recovery starts.
2. In compatible mode, it runs the default reduction of its state, if there is one, and repeats this in the next state. These actions run after `on_error`.
3. It removes entries from its stack until it reaches a state in which `error` is possible, and shifts `error`.
4. It discards tokens until one is possible after `error`. Here that is `;`.
5. It continues. It does not call `on_error` again until it has shifted three tokens, so that one mistake is not reported many times. `yyerrok` ends this period.

If no state on the stack accepts `error`, the parse fails.

Place `error` before a token that ends something, such as `;` or `)`. An alternative that consists only of `error` accepts almost anything and tends to create conflicts.

### Recovering without error rules

In extended mode, `%recover sync: ';'` names tokens at which the parser can continue. It applies when no `error` alternative does. The parser discards input up to such a token.

## Error handling: messages

"Unexpected `)`" says what happened. A good message says what is missing. Ibex lets you write a message for each state in which an error can occur.

The numbers of the states change whenever the grammar does. A message is therefore attached to a *sentence* that leads to the error, and Ibex finds the state again.

### The messages file

`ibex errors --update calc.y` writes `calc.messages`. It contains the shortest sentence that Ibex found for each error state. This is one of the entries.

```text
sentence: NUMBER '+' ')'
## E0005
# entry: expr
# state: 5
# expected: '(', NUMBER
| A number or '(' is required after an operator.
end
```

The line that starts with `|` is the message, and you write it. The last token of the sentence causes the error. `E0005` is an identifier that stays the same. The lines with a single `#` are notes that Ibex updates.

Generate the parser with the file.

```shell
ibex --messages=calc.messages -o calc.rb calc.y
```

The exception now has your message, and `error_id` returns `"E0005"`.

```text
(input):1:1: [E0005] A number or '(' is required after an operator.
```

A state without a message keeps the general one.

### Keeping the file up to date

After a change to the grammar, run `ibex errors --update` again. It keeps your messages and prints what needs attention.

- `uncovered` is an error state without an entry. Ibex adds one.
- `moved` is a sentence that now leads to another state. Read its message again.
- `unreachable` is a sentence that is no longer an error.

If you forget, generation fails when a sentence with a message is no longer an error.

### Writing accurate messages

**Describe the state, not the sentence.** Many inputs lead to the same state. In state 5 of the calculator, an operator has been read, and it need not follow a number. "A number is required after `1 +`" is wrong for most of them. The note `expected` and the report from `ibex -v` describe the state.

**Beware of tokens that are not possible.** LALR merges states, so a state can list tokens that are possible in some contexts only.

```text
class Brackets
pragma extended
rule
  s    : '(' expr ')' | '[' expr ']'
  expr : term | expr '+' term
  term : NUMBER
end
```

After `( NUMBER`, the messages file lists `')'`, `']'` and `'+'`. But `]` cannot follow here. A message that offers it misleads the reader.

You can let the parser finish the rules before it reports the error. Add this declaration.

```text
%on_error_reduce term expr
```

The error then occurs in the state after `'(' expr`, where only `')'` and `'+'` are possible. Another remedy is a table without merged states, from `--algorithm=ielr` or `lr1`.

**Wait until the grammar is stable.** Each change to the grammar can move sentences.

## Interaction with build systems

### Rake

```ruby
require "ibex/rake_task"

Ibex::RakeTask.new("calc.rb") do |task|
  task.grammar = "calc.y"
  task.options = ["--rbs"]
end
```

`rake calc.rb` generates the parser when the grammar is newer. Files that the grammar imports count as well. An error in the grammar makes only this task fail; the other tasks of the Rakefile still run.

### Generated files in a repository

If you commit the parser, let CI check that it matches the grammar. Pass the same options as for generation.

```shell
ibex --check -o calc.rb calc.y
```

The exit status is 1 if the file is out of date. If you do not commit it, generate it before you build the gem, so that users do not need Ibex.

### Development

`ibex --watch -o calc.rb calc.y` generates after each change and keeps the last good parser when a change is wrong. `ibex lsp` serves editors. See [Editor setup](https://ydah.github.io/ibex/docs/editor-setup/).

## Comparison with racc

Ibex accepts racc grammars, and its parsers have the same public methods. It does not read tables that racc generated, and it is not a replacement for `require "racc/parser"` in them.

To move a grammar, run `ibex migrate-check grammar.y`, fix what it reports, and generate again. `ibex migrate-harness --samples=20` writes a program that runs both parsers on 20 sentences of the grammar, and on tokens that you add, and compares the results. Write it with `-o harness.rb`, and run it with `ruby harness.rb grammar.y`.

These are the main differences, with the most important ones first.

- Ibex explains conflicts with an example and both derivations.
- Ibex offers IELR and canonical LR(1) tables besides LALR.
- Ibex can attach a message to each kind of syntax error and maintain the messages.
- Extended mode adds repetition, parameterized and inline rules, generated lexers and syntax trees.
- `push` and `finish` accept tokens one at a time.
- The runtime is pure Ruby. racc has an optional C extension.
- The default output is `grammar.rb`. racc writes `grammar.tab.rb`.
- An undeclared token calls `on_error` before recovery starts.
- An undeclared name in `= TERMINAL` is an error. racc ignores it.
- The end of the input is shown as `$eof`. racc shows `$end`.

The [migration guide](https://ydah.github.io/ibex/docs/racc-migration/) has the complete list.

## Questions and answers

**Should a list be left or right recursive?** Left recursive, as in `items : items item`. The parser then reduces after each item, and its stack stays short. With `items : item items`, it reduces only at the end, and a list of 10,000 items exceeds the default stack limit. `item*` is left recursive.

**Why does Ibex report a conflict although I declared priorities?** The rule probably has no priority of its own. It needs a terminal that has one, or `= TERMINAL`. A rule such as `expr op expr` contains no terminal. See [Inlining](#inlining).

**Why does a mid-rule action create a conflict?** It is an empty rule, and the parser has to decide to reduce it before it has read what follows. Move the action to the end, or into a rule that begins where the decision is clear.

**My lexer depends on what the parser has read. Does that work?** In compatible mode, yes, if the action belongs to a rule whose end is clear without the next token. The parser then runs the action before it calls `next_token`. With a generated lexer, assign `lexer_state` in the action.

**Can I ship a parser without a dependency on Ibex?** Yes. Generate it with `-E`.

**Can one grammar serve several entry points?** Yes, in extended mode. See [Start symbols](#start-symbols).

**Does Ibex support GLR parsing?** No. If a grammar needs more than one token of lookahead, rewrite it, or resolve the difference in the lexer.

**How do I show that a change did not alter the language?** `ibex equiv OLD NEW` looks for an input that only one of the two grammars accepts. A result without a difference holds within its limits and is not a proof.

## Technical background

Ibex builds LR(0) states and computes LALR(1) lookahead sets from relations between nonterminal transitions, as DeRemer and Pennello described. Its canonical tables follow Knuth. Its IELR tables keep the language and the conflict decisions of canonical LR(1) with fewer states, which is the goal that Denny and Malloy set out. The [IELR guide](https://ydah.github.io/ibex/docs/ielr/) explains the two strategies.

Attaching error messages to states, and naming a state by a sentence that leads to it, are ideas of Jeffery and Pottier. The [reference manual of Menhir](https://cambium.inria.fr/~fpottier/menhir/manual.html) discusses them in depth. It was also the model for the structure of this manual.

`ibex verify` checks a table against its grammar with separate code. Its [trust boundary](https://ydah.github.io/ibex/docs/verifier-trust-boundary/) says what this does and does not establish.

- Frank DeRemer and Thomas Pennello. *Efficient computation of LALR(1) look-ahead sets.* ACM TOPLAS 4(4), 1982.
- Joel E. Denny and Brian A. Malloy. *The IELR(1) algorithm for generating minimal LR(1) parser tables for non-LR(1) grammars with conflict resolution.* Science of Computer Programming 75(11), 2010.
- Clinton L. Jeffery. *Generating LR syntax error messages from examples.* ACM TOPLAS 25(5), 2003.
- Donald E. Knuth. *On the translation of languages from left to right.* Information and Control 8(6), 1965.
- François Pottier. *Reachability and error diagnosis in LR(1) parsers.* Compiler Construction, 2016.

## License

Ibex is distributed under the [MIT License](https://github.com/ydah/ibex/blob/main/LICENSE.txt).
