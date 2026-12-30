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
The reviewed evidence date is `2026-12-30` at revision
`8ec27e1dc052917fd1c8c649f0899125abb45243`. It asserts no signer, consent, or personal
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
| Noncanonical verification plan | Not satisfied | no accepted scale-independent verification plan; current verification does not require full canonical LR(1), but no independent IELR adequacy review has accepted it |
| Maintenance budget accepted | Not satisfied | no accepted maintenance budget is recorded |

| NO-GO condition | Status | Current evidence |
| --- | --- | --- |
| No real ielr required workload | Satisfied | zero real workloads currently require IELR |
| Canonical lr1 completes within current measured budget | Satisfied | the one measured real grammar completes canonical LR(1) without observed exhaustion; no broader budget claim is made |
| Lr1 or grammar rewrite is simpler | Not assessable | there is no concrete real conflict case on which to compare alternatives |
| Verifier still enumerates full canonical collection | Not satisfied | ielr1 verification derives one state for each LR(0) kernel; strict V9 compares actions in every canonical context without deriving canonical states |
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
Current verified workflow: `ielr1_verification_derives_merged_lalr1_and_compares_canonical_contexts`.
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

- H005 capture base revision `b80017d7a359f6daa3bd12f6ea695639807f93fe`;
- H005 bound-path digest `f4fd8ece22f3b329e447207911a1dd5fc564aefddd371ecd041962e80de5e301`;
- H005 implementation digest `46d88e699b20aa13dcd9846d34bc5f03e67f8b2c21216624fbc00ef51ec3c570`;
- V001 revision `f9d2c54eb4b27fc5ffe798bb0b29d038d97ee35c`.

| Source ID | Path | Role | SHA-256 |
| --- | --- | --- | --- |
| `h005-human-report` | `docs/records/profiles/construction-profiling.md` | H005 thresholds, observations, NO-GO rationale, and reconsideration evidence | `434905c59c0ac085d23db7edca3905a0060aeb2ee7eb1009db837010b299d251` |
| `h005-machine-evidence` | `tool/profile/evidence/construction-profile-v1.json` | machine-readable workload measurements, thresholds, decision, and capture provenance | `6538b0abac1d7a9ef13bfde8881c583abd3b6edbc7c22813ddc9e55e965ff29d` |
| `h005-evidence-schema` | `schema/construction-profile-v1.schema.json` | closed H005 evidence contract | `0cdac1514e965800701286084c18411a190ac424527ebf9de2163cbc204b4462` |
| `v001-trust-boundary` | `docs/policy/verifier-trust-boundary.md` | verifier reference cost, assurance boundary, and explicit IELR non-goals | `823a6fd467e47867b174e55d9b01bab492e367319d9269a5dfe54c738dd03fca` |
| `v001-reference-collection` | `lib/ibex/verify/reference_collection.rb` | independent reference collection implementation reviewed by V001 | `a4f4deb68311f1d18dc6cac8b8ef9f185a67b14668739b82f37b771e5cbe4c08` |
| `v001-verifier` | `lib/ibex/verify/verifier.rb` | current verifier checks reviewed by V001 | `64721ddbba189bc139b71b1f044f75c5d3d94daffa66b75612ba766584df8755` |

Aggregate source-list digest: `e26443daec375cccbc5810c3047fc85183de0c0693ac023a3cfab9f80f468ef3`.

Exact reviewed history is part of the evidence contract. A shallow checkout
that omits the decision or V001 revision fails closed with an unavailable
revision error. Jobs running this gate must fetch complete history; they must
not silently weaken source verification to accommodate a depth-one checkout.
