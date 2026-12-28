---
title: Verifier trust boundary
description: Define what Ibex verification checks, what it trusts, and which claims remain out of scope.
---

# Verifier trust boundary

`ibex verify` checks a validated Automaton IR document, or the automaton that it builds from a grammar, against expectations
derived from the Grammar IR embedded in that document. It is a semantic
cross-check for the current Automaton IR. It is not a proof checker for a
generated parser, a verifier for arbitrary Ruby, or a security sandbox.

## Input and result boundary

A grammar source operand is normalized and built in memory with `--algorithm`
and `--mode`, and the resulting Automaton is checked as below without JSON.
This suits canonical LR(1) tables, whose JSON can take gigabytes.

For Automaton IR, the command reads one complete JSON document with `File.binread`.
`IR::Validator` first parses it and validates its raw shape, schema version,
symbol/state/production references, and conflict records and summaries. It
then calls `IR::Serialize.load` to construct immutable Grammar and Automaton
IR objects. Finally, before returning the Automaton, it recomputes and checks
the embedded-grammar digest. Those validation and construction steps are a
prerequisite to, not a substitute for, the semantic checks below.

The embedded Grammar IR is the verifier's semantic source of truth. Supplying
`--grammar=GRAMMAR.json` requires byte-deterministic serialized equality with
that embedded Grammar IR, but does not bind either IR to an original `.y`
file. Recomputing `grammar_digest` detects accidental inconsistency inside the
document; an author who changes both the embedded grammar and its digest has
created a different self-consistent input, not a verifier failure.

A semantic violation produces an invalid result and CLI exit status 1. A
completed run with no named violation produces a valid result and exit status
0 within this document's boundary. Reference-construction exhaustion is a
separate result with exit status 2; it is neither validity nor a violation.

## Named invariants

The report's invariant IDs are stable schema values. “Default” means every
run; “strict” means the ID is listed only for `--strict`.

<!-- verifier-checks:start -->
| ID | Mode | What the implementation checks |
| --- | --- | --- |
| V1 | default | The embedded grammar digest, state item soundness against the algorithm-specific reference, transition shift preservation (exact for LR(1)), a transition for exactly the symbols that an item shifts, nonterminal transition/GOTO agreement, and exact single-candidate ACTION selection. Unsupported programmatic algorithm values are also V1. |
| V2 | strict | Collection completeness: exact LR(0) core coverage for SLR; exact derived-state/item coverage for LALR(1) and LR(1); and canonical-core lookahead-union coverage for IELR(1). |
| V3 | default | Every completed SLR item has exactly its independently requested FOLLOW lookaheads (or EOF for an augmented production). Non-completed SLR lookaheads cannot select ACTION cells and are deliberately outside this check. |
| V4 | default | Default actions are reductions, terminals with no candidate remain errors after expanding defaults and explicit masks or, except for `error`, select the one completed production of the last matching `%on_error_reduce` group, and rebuilt plain/compact ACTION, GOTO, and default rows are equal. A table transformation failure is also V4 in default mode. |
| V5 | strict | The same rebuilt plain/compact row equality that default mode reports as V4 is classified as V5 in strict mode. Strict mode does not consume a separately supplied table artifact. |
| V6 | default | Every submitted state is reachable from an entry through submitted transitions, GOTOs, or shift actions, and every embedded-grammar nonterminal derives some terminal sentence. |
| V7 | default | For each terminal, effective zero-length reductions and their submitted GOTOs do not form a state cycle that can reduce forever without consuming that terminal. |
| V8 | default | A cell with multiple derived candidates has a declared resolver; resolver records name exactly the cell candidates and choose the effective ACTION (or an allowed error). A cell has at most one reduce/reduce and one shift/reduce record; if it has both, the first supplies the reduction of the second. |
| V9 | strict | For IELR, the ACTION of the submitted table equals the resolved canonical LR(1) ACTION in every canonical context, for inputs of any length. Where canonical LR(1) has no action, the table must not shift or accept. It reports the first difference. Non-IELR algorithms do not execute this check. |
<!-- verifier-checks:end -->

Default and strict both construct the algorithm-specific reference and both
rebuild and compare plain and compact rows. Strict adds the V2 completeness
requirements. It also changes a row mismatch's identifier from V4 to V5; it
does not add another table representation or inspect generated table bytes.
In particular, default-mode item checks are soundness/subset checks and can
accept an incomplete collection that strict mode rejects. For `ielr1`, strict
mode additionally runs V9. LR(1) closure and GOTO treat each lookahead terminal
independently, so V9 follows one terminal at a time. A context is a submitted
state and the kernel items that the terminal can follow. This covers every
canonical state without enumerating the collection. A clean result relies on
V1 and on the trusted components below; it is not a machine-checked proof.

## Supported algorithms and reference cost

The CLI validator accepts only the following serialized algorithm identities.

<!-- verifier-algorithms:start -->
| Automaton IR value | Reference and comparison |
| --- | --- |
| `slr` | Derive the LR(0) cores of the merged collection. Completed submitted items use FOLLOW sets for lookaheads. Strict mode requires exact LR(0) core coverage. |
| `lalr1` | Derive one state for each LR(0) kernel and join the lookaheads of all paths to it until they no longer change. Submitted items are subsets by default; strict mode requires the complete merged states. |
| `ielr1` | Derive the same merged collection as for `lalr1`, whose states are the LALR core unions. Each submitted partition must be a subset of its core union; strict mode requires the union of submitted partitions to cover it and runs V9 over all canonical contexts. This does not prove the reason for each split or provide split witnesses. |
| `lr1` | Build the full canonical LR(1) collection. Submitted items are subsets by default; strict mode requires the complete canonical states. |
<!-- verifier-algorithms:end -->

An automaton with isolated entries is compared with one collection for each
entry, except for `ielr1`, whose union covers all entries.

Only LR(1) verification enumerates the canonical LR(1) collection. That
collection can grow exponentially with the grammar. The other algorithms
enumerate one state for each LR(0) kernel, which is still a whole-collection
operation. The current verifier is consequently a bounded reference oracle, not a
scale-independent certificate checker. A serialized unknown algorithm is
rejected structurally before the CLI verifier runs; an Automaton object made
directly with an unknown value receives V1.

The supported `ielr1` check is intentionally narrower than a future direct
IELR verifier: it checks membership, union coverage, and (in strict mode)
resolved actions in canonical contexts. It does not establish conflict preservation,
canonical state correspondence, or split witnesses. Raw ACTION-cell
correspondence remains a diagnostic: IELR state merging can produce a
canonical error cell versus a target reduction cell. V9 accepts such a
reduction, because no later state shifts the terminal.

## Limits and exhaustion

The two CLI limits must be positive and apply only to reference collection
construction.

<!-- verifier-limits:start -->
| Limit | Default | Meaning |
| --- | ---: | --- |
| `--max-states` | `100000` | Maximum distinct states inserted in one reference collection, and maximum V9 contexts of one terminal. |
| `--max-items` | `1000000` | Maximum items in the derived states of one reference collection. An item counts once in each state, whatever its number of lookaheads. |
<!-- verifier-limits:end -->

A complete automaton has as many states and items as its reference. An omitted
limit is therefore raised to the number of submitted states or items if that is
larger, and the report records the limit used. An explicit limit is never raised.

Exceeding either limit raises `Verify::BudgetExceeded`; the CLI emits
`result: "budget_exhausted"` with the bounds and exits 2. Strict mode uses the
same two limits and has no separate completeness budget.

These limits do **not** bound input bytes, JSON parsing, IR validation,
embedded grammar size, submitted state/table size, nullable/FIRST/FOLLOW
analysis, table compression, all verifier loops, wall-clock time, Ruby heap,
or process resources. An operating-system failure, timeout, or memory
exhaustion is not converted into a verifier budget result. Callers handling
hostile inputs need an outer byte/time/memory/process boundary.

## Trusted computing base and independence

Here, “independent” means only that `Verify::ReferenceCollection` implements
its own LR(1) closure, GOTO, lookahead merging, and collection traversal and does not require
or call `LALR::Builder`. It does not mean independently authored, third-party
reviewed, formally verified, cryptographically certified, or free of shared
implementation defects.

The result trusts all of the following:

| Trusted component or input | Why it is in the TCB |
| --- | --- |
| Embedded Grammar IR | It defines the grammar against which the submitted automaton is checked. |
| `IR::Validator`, `IR::Serialize`, IR migration and IR model classes | They validate, decode, canonicalize, hash, and expose the input. |
| `Verify::Verifier`, `Verify::ReferenceCollection`, and result classes | They derive and evaluate all named semantic invariants. |
| `Analysis::Sets` | It supplies nullable, FIRST, and FOLLOW data. The parser builder also uses this component, so defects here can be correlated. |
| `Tables.build`, `Tables::Compact`, and `Tables::CompactActions` | The verifier rebuilds both in-memory table views with production table code. Plain/compact comparison is therefore not an independent compact-table implementation. |
| Ruby runtime and standard library (`JSON`, `Set`, `Digest`, file I/O) | They parse, enumerate, compare, hash, and allocate the checked data. |
| Host resource isolation | The verifier itself supplies only the two reference-work limits above. |

Excluding `LALR::Builder` is useful deliberate duplication, but the shared
sets, IR, table transformation, language runtime, and embedded input remain in
the TCB. A valid report is evidence against the implemented fault model, not
an unqualified correctness proof.

## Explicit non-goals

<!-- verifier-non-goals:start -->
| Boundary | What is not verified |
| --- | --- |
| `source-to-ir` | Correct parsing or normalization of the original grammar source, or provenance from that source to the embedded Grammar IR. |
| `generated-ruby` | Generated Ruby source, wrapper structure, digests, loading behavior, or binding between generated output and this Automaton IR. |
| `runtime` | The parser runtime implementation, actual parser execution, recovery behavior under application callbacks, or plain/compact behavior after code generation. |
| `semantic-actions` | Meaning, type safety, termination, side effects, or correctness of parser actions and user-code sections. Their text is opaque and is never evaluated. |
| `lexer-actions` | Lexer IR, tokenization, generated lexer actions, handwritten lexers, or parser-to-lexer feedback. |
| `resolver-policy` | Whether a resolver's claimed `by` reason correctly applies grammar precedence/associativity policy; V8 checks record/candidate/selected-cell consistency. |
| `grammar-properties` | Unambiguity, language equivalence to another grammar/parser, completeness of `%expect` as a design claim, or application semantics. |
| `ielr-adequacy` | Unbounded language equivalence as a machine-checked proof, preservation of conflict records, why an IELR state was split, or a proof that every split has the required canonical correspondence. Strict V9 compares resolved actions within the trusted components of this document. |
| `data-only-artifact` | The standalone `ibex verify` command does not consume a supplied executable table artifact, compact-table bytes, generated bundle, manifest/report binding, or artifact digest. The current Automaton IR contains states and actions, and the verifier rebuilds table views from them. The separate bundle report records this verifier result and binds table identities without widening V1-V9. |
| `security` | Authenticity, trusted publication, signatures, sandboxing, confidentiality, or availability under hostile resource use. |
<!-- verifier-non-goals:end -->

Opaque action and user-code strings participate in serialized Grammar IR and
therefore its digest, but checking that self-contained digest is not semantic
verification of the code and never executes it.

The data-only table and scoped bundle are separate layers around this
verifier. Their validators check closed formats and digest relationships, but
they do not make the standalone V1-V9 implementation consume or independently
verify sidecar bytes. Consequently `ibex verify` must still not be described
as validating generated Ruby, table artifacts, or manifests.

## Committed fault corpus

`test/verify/verifier_test.rb` mutates a generated document in twenty named
ways while keeping it acceptable to `IR::Validator`, then requires strict
verification to reject it. The table records the invariant IDs currently
observed for each mutation. Multiple IDs mean one mutation violates more than
one invariant; they do not turn the finite corpus into completeness evidence.

<!-- verifier-faults:start -->
| Fault | Observed invariant IDs |
| --- | --- |
| `add_lookahead` | V1, V2 |
| `remove_item` | V1, V2 |
| `remove_lookahead` | V2 |
| `move_item_dot` | V1, V2 |
| `remove_transition` | V1, V4 |
| `redirect_transition` | V1 |
| `remove_action` | V1 |
| `redirect_shift` | V1 |
| `replace_reduction` | V1 |
| `remove_goto` | V1 |
| `redirect_goto` | V1 |
| `add_default` | V4 |
| `remove_default` | V1 |
| `remove_error_mask` | V4 |
| `remove_conflict` | V8 |
| `duplicate_conflict` | V8 |
| `redirect_conflict_shift` | V8 |
| `change_conflict_choice` | V8 |
| `add_unreachable_state` | V1, V6 |
| `epsilon_cycle` | V1, V4, V7 |
<!-- verifier-faults:end -->

The corpus demonstrates detection of these twenty constructed, structurally
valid mutations on its committed grammars and construction harness. It does
not establish that all corruptions, all combinations of faults, or faults in
the TCB are detected.
