---
title: Project site strategy
description: Information architecture and implementation boundaries for the Ibex public site.
---

# Project site strategy

The public site is an adoption path rather than a catalogue of every internal
feature. The intended sequence is:

```text
understand → try → install → investigate → verify → contribute
```

## Information architecture

- The README answers the installation and first-parser decision in roughly 90
  seconds.
- The site root is an RDoc index of the classes that applications use. It links
  to a one-page reference manual at `manual.html`.
- Pages provides the task-oriented documentation hub, with Getting Started,
  Guides, Reference, Concepts, Examples, Playground, API, and Project areas.
- Compatibility, Extensions, Experimental, Gallery, Playground, and API keep
  their existing URLs. They are canonical landing pages or redirects, not
  discarded history.
- Stable, Preview, and Experimental are feature metadata. They do not become
  separate product versions or imply multiple persisted IR versions.

## Content rules

Public copy must distinguish racc migration compatibility from a claim of
byte-for-byte replacement, bounded evidence from proof, and trusted generated
Ruby from sandboxed execution. Comparative claims link to their complete
evidence record. Maturity is read from `docs/registry/maturity.yml`; prose does not
duplicate a second feature registry.

## Build and safety rules

`npm run build:site` is the canonical build. Astro and Starlight render `site/`
and the documents that `docs/index.yml` selects into `tmp/site`.
`tool/build_site.rb` then renders `site/reference/` with RDoc as the site root and
the reference manual, emits the Playground bundle, copies the published registries, and writes each page's CSP. The build must remain reproducible,
self-hosted, and free of runtime gem dependencies. Every page uses a same-origin
CSP that allows inline scripts only by hash. Content pages have a skip link and
canonical metadata. No page sends grammar source to a third party. Playground
actions remain non-executing, bounded, and worker-isolated.

Starlight supplies search, navigation, and color themes, so the project does not
maintain its own Markdown renderer or page shell. Its npm packages are pinned
build-time dependencies and are not part of either gem.

## Operational review

Review the site with keyboard navigation, narrow viewports, zoom, reduced
motion, link/anchor checks, and a clean rebuild. New feature claims must point
to the maturity registry and evidence rather than being inferred from a
landing-page badge.
