---
title: Direct IELR decision dossier
description: Evidence and release boundary for the experimental direct IELR construction strategy.
---

# Direct IELR decision dossier

I001 is **NO-GO** for release promotion. An experimental direct IELR
implementation may exist behind an explicit opt-in, but it is not authorized as
the default or as a release-readiness claim; I002 remains
blocked. This decision is a feature gate, not a claim that direct IELR has no
future value.

The machine record marks the decision `final_no_go`, its basis
`repository_evidence`, and its review state `validated`.
The reviewed evidence date is `2026-12-24` at revision
`49b01c78bbfcf0aaa80852ac468ddaca4d89350f`. It asserts no signer, consent, or personal
decision attribution.

The closed machine record is
[`direct-ielr-decision-v1.json`](../../../tool/quality/evidence/direct-ielr-decision-v1.json),
validated by
[`direct-ielr-decision-v1.schema.json`](../../../schema/direct-ielr-decision-v1.schema.json).
Run its evidence and policy gate with:

```sh
bundle exec ruby -Ilib -r./tool/quality/direct_ielr_decision \
  -e 'Ibex::Quality::DirectIELRDecision.new.verify!'
```

## Decision rules

A GO requires every GO condition. A single NO-GO condition is sufficient.
The machine dossier is the canonical source for the conditions, statuses, and
observed evidence rendered below.

| GO condition | Status | Current evidence |
| --- | --- | --- |
| Representative practical canonical cost | Not satisfied | one measured real grammar; at least two representative real grammars are required |
| Ielr required by representative grammars | Not satisfied | zero real IELR-required workloads and zero semantically reviewed conflict removals |
| Algorithm and specification owner | Not satisfied | no accepted owner is recorded |
| Noncanonical verification plan | Not satisfied | no accepted scale-independent verification plan; current verification does not require full canonical LR(1), but leaves IELR adequacy unverified |
| Maintenance budget accepted | Not satisfied | no accepted maintenance budget is recorded |

| NO-GO condition | Status | Current evidence |
| --- | --- | --- |
| No real ielr required workload | Satisfied | zero real workloads currently require IELR |
| Canonical lr1 completes within current measured budget | Satisfied | the one measured real grammar completes canonical LR(1) without observed exhaustion; no broader budget claim is made |
| Lr1 or grammar rewrite is simpler | Not assessable | there is no concrete real conflict case on which to compare alternatives |
| Verifier still enumerates full canonical collection | Not satisfied | ielr1 verification derives one state for each LR(0) kernel; strict V9 derives only the canonical states that its bounded witness reaches |
| Only state count benefit | Satisfied | no semantic conflict-removal benefit is established; structural state and item counts alone do not justify direct IELR |
## Bound observations and verification gaps

Measured real grammars: **1**.
Verified public checkouts: **0**.
Real IELR-required workloads: **0**.
Semantically reviewed conflict removals: **0**.

Current real workload `ibex-frontend` records:

| Measurement | Value |
| --- | ---: |
| LR(0) states | 233 |
| LR(0) items | 668 |
| Canonical states | 593 |
| Canonical items | 14850 |
| Final states | 233 |
| Unresolved IELR conflicts | 0 |

Canonical scale status: `unresolved`.
Current verified workflow: `ielr1_verification_derives_merged_lalr1_and_bounded_canonical_witness`.
Scope: completion is established only for the one measured real grammar; no general scale bound is claimed

V001 verification gaps remain explicit:

- `ielr_adequacy`: `not_verified`
- `split_witnesses`: `not_verified`
- `conflict_preservation`: `not_verified`

## Reconsideration gate

Reconsideration requires all of the following new evidence:

1. **Representative real grammars:** at least two verified representative real grammars.
2. **Material canonical cost:** material canonical state or item cost, or observed bounded exhaustion, on those grammars.
3. **Meaningful ielr need:** IELR removes semantically reviewed meaningful conflicts on those grammars.
4. **Scale independent verification:** a bounded verification plan does not make full canonical LR(1) enumeration mandatory.
5. **Algorithm and specification owner:** an identified owner accepts the algorithm and specification.
6. **Maintenance budget:** the ongoing implementation, verification, review, and maintenance budget is accepted.

State-count reduction without a real semantic or operational need does not
reopen the gate.

## Legal and implementation provenance

Design lineage: `independent_design_from_papers_and_specifications`.
Permitted design inputs: `papers`, `specifications`.
GPL implementation source used: `false`.
GPL implementation source translated: `false`.

future direct IELR design must remain independent; GPL implementation source must not be inspected or translated

## Evidence identity

The machine dossier binds the evidence sources by path and SHA-256. It also binds:

- H005 capture base revision `faf80ee1511efb2e5c5b9e11708ee7a2834be40b`;
- H005 bound-path digest `7c20b370a9c0fd29b1081d3ab92587d790e2ca9d8fa80745a0ec64f363621a33`;
- H005 implementation digest `922adbfdbd370dfbedfb186f1de4dce6400a58190d1efd9200655c098be10f14`;
- V001 revision `f9d2c54eb4b27fc5ffe798bb0b29d038d97ee35c`.

| Source ID | Path | Role | SHA-256 |
| --- | --- | --- | --- |
| `h005-human-report` | `docs/records/profiles/construction-profiling.md` | H005 thresholds, observations, NO-GO rationale, and reconsideration evidence | `ca0bea0da194db0617e6dd4647828a5ced60020f89742f0284ca04479a7ad3b4` |
| `h005-machine-evidence` | `tool/profile/evidence/construction-profile-v1.json` | machine-readable workload measurements, thresholds, decision, and capture provenance | `52c9fff1e7d67b3f2d6f5afd5158e4873d501626e6bd6282e8887396d3a8549f` |
| `h005-evidence-schema` | `schema/construction-profile-v1.schema.json` | closed H005 evidence contract | `0cdac1514e965800701286084c18411a190ac424527ebf9de2163cbc204b4462` |
| `v001-trust-boundary` | `docs/policy/verifier-trust-boundary.md` | verifier reference cost, assurance boundary, and explicit IELR non-goals | `df2ecbb341fd2ac2d3f1ccc7837a00d5c14f40bd57d06c3307f40f16cbc8111d` |
| `v001-reference-collection` | `lib/ibex/verify/reference_collection.rb` | independent reference collection implementation reviewed by V001 | `624b0e7965af035fb56e12610ba8565dc952de967cc3417fa56fa0d7424dc4cf` |
| `v001-verifier` | `lib/ibex/verify/verifier.rb` | current verifier checks reviewed by V001 | `7121939d28ba22b23324c4f4201cf936d5482e8bb083363c64f21ef3b1e2a35e` |

Aggregate source-list digest: `671acb2721f38d88cc4fdc9c017f870e59769c24f3a63ceac8a130232a05e554`.

Exact reviewed history is part of the evidence contract. A shallow checkout
that omits the decision or V001 revision fails closed with an unavailable
revision error. Jobs running this gate must fetch complete history; they must
not silently weaken source verification to accommodate a depth-one checkout.
