---
title: Stability policy
description: Compatibility, promotion, deprecation, and feature-development rules for Ibex.
---

# Stability, compatibility, and deprecation

Ibex separates support level from activation. Opt-in controls do not determine
maturity: a documented opt-in API can be Stable, Preview, or Experimental.

## Maturity ladder

| Level | Activation | Guarantee |
|---|---|---|
| Stable | Default compatible mode or a documented stable API | Semantic versioning; compatible-mode behavior remains unchanged |
| Preview | Feature-specific; compatible/default or explicit as recorded in the maturity audit | Before v1.0: changeable with a migration note; after v1.0: one-minor notice |
| Experimental | Explicit policy/object or research entry point | May change without notice; budgets and failure modes are part of the experiment |

After v1.0, promotion requires representative use in a shadow or gallery
grammar, feature-specific invariant/property tests, two released versions
without a specification change, dependent-tool support where applicable, and
complete public documentation. For the initial v1.0 contract, accepted ADRs,
versioned benchmark evidence, invariant/property coverage, dependent-tool
support where applicable, and complete public documentation replace the
impossible two-prior-release requirement. Only Stable features may be adopted
by the production self-hosted grammar.

Before v1.0, Preview is an evolving product boundary rather than a general
backward-compatibility promise. A pre-v1 Preview change is allowed when the
same change includes a release-note or migration note, updated black-box
regressions, and a refreshed maturity record. Consumers of a Preview feature
must therefore pin a pre-release or be prepared to migrate. After v1.0,
Preview receives the one-minor notice described in the deprecation policy.

Middle actions are accepted in compatible/default grammar productions and
therefore remain under the Stable compatibility lock; their Preview row is
retained only for traceability while its redundant classification is
redesigned. Most other Preview surfaces require an extended declaration,
command, or option. The [maturity audit](maturity.md) records activation and
Stable overlap separately.

## Execution trust is independent of maturity

Stable, Preview, and Experimental describe compatibility and promotion, not
sandbox strength. Static grammar and IR tools do not execute parser actions,
generated lexer actions, or `header` / `inner` / `footer` sections. Generated
lexer semantic parses execute parser and lexer actions. Handwritten pull and
caller-fed semantic parses execute parser actions but do not invoke the
generated lexer. Generated syntax-only parses suppress parser production
actions but still execute generated lexer actions. All generated runtime paths
may load user sections and are trusted application code, not sandboxes.

A future nonexecuting syntax profile is a separate product contract. It must
require a declarative built-in-only lexer and reject all user-code sections;
neither the Stable batch CST API nor the Experimental incremental API currently
makes that guarantee. See the [execution trust matrix](../../README.md#execution-trust-matrix).

## Feature development budget

Feature development is not frozen. A `HOLD` release decision blocks publication
of that release candidate, not investigation or feature development. The
following limits keep new work reviewable:

- at most three active new Preview development tracks;
- at most one of those tracks may introduce grammar syntax; and
- at most five Experimental product features.

A development track starts when its first user-visible change is merged and
ends when the feature becomes Stable or Experimental, or is removed. An
investigation, an ADR, and an unmerged spike do not consume the budget. An
existing Preview feature consumes a track only while its specification is being
changed; promotion work that preserves its specification does not.

There is currently one active Preview development track: root declarative
parser construction. It consumes the one grammar-syntax slot while extending
the existing Preview IELR and multiple-entry surfaces; it is not a Stable
promotion. A pull request that starts or ends a track must update this
statement and the inventory below.
These limits do not relax the core IR contracts described under
[Core IR contract](#core-ir-contract), but they do permit retiring an unpromoted
Preview implementation when its maintenance cost exceeds its evidence.

## v1 inventory

Stable:

- racc-compatible grammar input and generated `do_parse`/`yyparse` runtime;
- default direct LALR construction, parser tables, recovery callbacks,
  observation events, resource limits, migration checks, and bounded
  counterexample/ambiguity analysis;
- current core Grammar IR and Automaton IR, independently versioned Lexer IR, table formats, report
  schemas, and their validators;
- format-v6 Red/Green batch CST parsing, typed syntax views, persistent editing
  and diffing, and the closed `ibex_cst` schema v1 serialization contract.

Preview and Experimental:

The machine-readable [maturity audit](maturity.md) re-evaluates every current
feature. All eighteen Preview and both Experimental features remain at their
current maturity. The canonical summary below is generated from that registry
and checked against both public documents.

<!-- maturity-summary:start -->
Inventory: **19 Preview, 2 Experimental**. Active new Preview tracks: **2/3** (grammar syntax: **1/1**). Experimental product features: **2/5**.
Release dependency state: R001 **hold_external**; R002 **pending_exact_revision**; no feature is promoted by this audit.

| Stable ID | Feature | Current maturity | Decision | External use | Release gate |
| --- | --- | --- | --- | --- | --- |
| `ebnf-groups` | EBNF groups | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `parameterized-rules` | parameterized rules | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `inline-rules` | inline rules | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `middle-actions` | middle actions | Preview | Redesign Preview | not demonstrated | Blocked: R001, R002 |
| `multiple-entries` | multiple entries | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `canonical-imports` | canonical imports | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `generated-lexers` | generated lexers | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `semantic-locations-types` | semantic locations/types | Preview | Redesign Preview | not demonstrated | Blocked: R001, R002 |
| `ast-generation` | AST generation | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `grammar-tests` | grammar tests | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `documentation-tooling` | documentation tooling | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `impact` | Grammar impact analysis | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `ielr` | IELR | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `lsp` | LSP | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `watch` | watch | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `debug` | debug | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `coverage` | coverage | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `browser-playground` | browser playground | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `action-shadow` | action-shadow | Preview | Keep Preview | not demonstrated | Blocked: R001, R002 |
| `bounded-repair` | bounded repair | Experimental | Keep Experimental | not demonstrated | Blocked: R001, R002 |
| `incremental-cst` | incremental CST | Experimental | Keep Experimental | not demonstrated | Blocked: R001, R002 |
<!-- maturity-summary:end -->

The batch CST contract is selected for the initial v1 API under the
initial-major evidence rule above. The remaining Preview features have not
completed the normal two-release field period. Repair passed its usefulness
spike but remains Experimental because two of ten baseline plans were not
useful and inserted semantic values may be nil.

## Research decisions

- The Stage A matrix, golden, reproducibility, schema, adversarial, gallery,
  fuzzing, dependency, and network gates now make feature-off and
  algorithm-crossing regressions reviewable before promotion.
- Independent verification detects all twenty committed structural table
  faults across every gallery/algorithm/table combination.
- Bounded grammar comparison distinguishes concrete shortest differences from
  completed searches with no difference and never labels the latter a proof.
- Conflict repair passed its first fixed twenty-case capability measurement at
  20/20. The corpus is intentionally described as a regression baseline, not
  a general repair-rate claim.
- The analysis-only Bison adapter imports and builds five checksum-pinned
  external grammars. Bison-era CRuby production counts match, its one-state
  acceptance-convention delta is explained, and current Lrama-only `%rule`
  structure is reported as incomplete instead of receiving unsafe repairs.
- IELR passed its correctness/state-bound spike and remains preview while it
  gains field experience. Direct LALR remains the default.
- Bounded repair passed SP-4 with 8/10 useful plans and remains experimental.
- GLR and `%dprec`/`%merge` did not enter the product: no delayed-action spike
  met the ≤5% deterministic-overhead and ambiguity-policy gates.
- Syntax-only incremental parsing entered as experimental after fixed-seed
  structural edits matched fresh Green trees and the representative benchmark
  measured 1.04–2.83x over Stage A and 1.66–4.48x over fresh syntax sessions.
  It remains experimental until it completes the two-release field period.

The supported alternatives are canonical LR(1) or IELR for LALR inadequacy,
bounded ambiguity/counterexample analysis for ambiguous grammars, and
`--watch` with full deterministic reparsing for editing workflows.

## Core IR contract

Grammar IR and Automaton IR each have one current closed format. Their required
fields, meanings, identity rules, ordering, and validation semantics are
reviewed as one contract. Older documents are rejected at the load boundary;
there is no compatibility reader or migration command for either document.

Before v1.0, an incompatible change to either current IR is a coordinated
contract change: update the writer, reader, schemas, fixtures, and downstream
consumers together. No legacy format is retained only to avoid a pre-release
breaking change.

Additive fields and meaning changes are deliberate schema changes with updated
evidence. Current schemas remain closed and reject unknown fields.

The `x-` namespace is reserved for future experimental data and is not frozen.
Current closed schemas intentionally reject unknown fields and do not emit
`x-` data. Introducing an experimental envelope therefore requires a new
additive schema version; it cannot silently place fields into an existing
closed document. Promotion moves reviewed data into a documented core field in
a later schema version.

## Compatibility policy

<!-- stable:compatibility-policy:v1 -->

Compatible mode is the permanent default. Opt-in extensions, exact lookahead
defaults, repair, and research algorithms do not silently replace compatible
behavior. Public migration evidence uses public commands and black-box
behavior; implementation and generated-source layouts are not compatibility
surfaces.

An undeclared invalid token intentionally calls `on_error` before ordinary yacc
recovery. This is the documented recommended behavior and is not changed by
the freeze.

Parser-table format v6 is the only runtime table contract and the only table
writer. Older generated tables fail before token consumption with a
regeneration instruction; they are not a pre-v1 compatibility obligation.
The current Grammar IR adds generator-owned parser configuration without changing that
runtime table contract. The closed `ibex_cst` schema v1 is a versioned
interchange contract. Additive meaning requires a new schema version; readers
do not accept unknown fields.

## Evidence is not compatibility

Exact source digests and clean-revision bindings establish what an evidence
record measured. They are audit-integrity requirements, not promises that a
consumer can execute an old generated artifact or reuse an old working-tree
capture. Historical evidence remains immutable for auditability; current
evidence must be regenerated and rebound after a relevant source or policy
change. A stale-evidence failure therefore means “refresh the measurement,”
not “preserve the old implementation forever.”

## Deprecation policy

After v1.0, a Stable API or syntax first emits a migration warning for at least
two minor releases. The release notes and documentation must name the first
warning release, replacement, migration command or procedure, and earliest
removal release. Automated migration is supplied when practical; policy does
not promise a command that the product does not provide. Preview features
receive at least one minor release of notice only after v1.0; before v1.0 the
release-note and maturity-evidence rule above applies. Experimental features
may change without notice.

The pre-v1 mixed semantic/syntax CST was a Preview contract and is removed
while selecting the initial stable API. Its parser tables are rejected with a
regeneration instruction. There are no Stable removals scheduled.
