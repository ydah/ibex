---
title: Experimental features
description: Research features, their limits, and what is not shipped.
---

Experimental features need explicit activation. They publish their resource
budgets and failure modes, and they can change. Pin your Ibex version if you
use one, and test what happens when a budget runs out.

## Bounded minimum repair

An optional search tries insertions, deletions, and replacements on the tables
without running actions. It then replays one selected repair through the normal
runtime. See the [error UX evidence](/ibex/docs/error-ux/).

## Incremental syntax trees

Syntax-only incremental CST sessions are shipped as Experimental. They reuse
Green subtrees conservatively and suppress parser actions. They still run
generated lexer actions. The [CST guide](/ibex/docs/cst/) describes the trust
boundary.

## Not shipped

Generalized LR and GLR ambiguity handling are not shipped. IELR is a separate
algorithm, shipped as Preview.

## Budgets

Ambiguity, counterexample, repair, and parser-session work is bounded. Running
out of budget gives an explicit result or a structured exception. The
[Ruby API](/ibex/api/) documents the limits.

## Promotion

A feature is promoted when it has a public contract, representative use,
adversarial tests, performance evidence, migration notes, and complete
documentation. The [stability policy](/ibex/docs/stability/) has the full rule.
