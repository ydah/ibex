---
title: Editor setup
description: Connect the Ibex language server to an editor for grammar diagnostics and assistance.
---

# Editor setup

Ibex ships an LSP 3.17 server for grammar files:

```sh
ibex lsp --stdio
```

Configure an editor language client to start that command for `.y` files and pass the project directory as `rootUri` or an
initial `workspaceFolders` entry. The server uses standard Content-Length framing on stdin/stdout. Do not wrap it with a command
that writes banners or logs to stdout; Ibex writes its own logs to stderr.

The server negotiates UTF-16 positions and full-document text synchronization. It provides:

- bounded parse and include diagnostics, including unsaved included fragments;
- grammar errors, the warnings of `--warnings=all`, and conflicts that `expect` does not cover;
- definition and references for rules, formal parameters, terminals, lexer states, include targets, and names of values such
  as `a` in `NUM:a`;
- guarded cross-file prepare-rename and rename. A lexer state is renamed only if every `:NAME` in the code is understood;
- hover for rule signatures/documentation, terminal metadata/precedence, include targets, and the symbol that fills `val[N]`
  in an action;
- completion of rule and terminal names, also in an unfinished grammar. In an action, completion offers the terminals after
  `emit :`, the states after `push_state :`, and the names of values;
- a quick fix for a misspelled name when the error suggests a similar one;
- a quick fix that adds the missing `token` declaration of a lexer rule;
- a note, with a quick fix that adds `pragma extended`, when only the extended mode accepts the grammar;
- highlights for the symbol under the cursor and an outline of terminals and rules;
- a search for terminals and rules by name in the open grammars and their included files;
- folding of rules, actions, block comments, and user code;
- semantic tokens that color keywords, rules, terminals, parameters, and literals, also in an unfinished grammar; and
- whole-document formatting with the same result as `ibex fmt`.

Formatting returns no edits while the grammar has a syntax error.

A conflict appears at each rule that the parser does not reduce, with the tokens of the conflict. A grammar with more than 500
productions is checked for conflicts when you open or save it. After that, the conflicts stay until you change a rule.

Only local `file:` URIs below the initialized workspace roots are accepted. Symlink escapes, traversal, remote authorities,
query/fragment URI components, and ambiguous encoded separators are rejected. Open buffers override disk until `didClose`;
closing first clears the buffer diagnostics and then restores the disk snapshot.

For a generic editor configuration, use command `ibex`, arguments `lsp --stdio`, language id `ibex`, and file pattern `*.y`.
Ibex never executes parser actions, generated lexer actions, or `header`, `inner`, or `footer` code while serving editor
requests.
