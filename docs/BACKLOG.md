# Stebe Backlog

Tracked engineering items parked deliberately so core compiler soundness lands cleanly first.

## 1. Accessibility Golden Path (Levels 1, 2, 3)

Enforce real iOS accessibility progressively rather than forcing full compliance on day one:

- **Tiered golden path:** Apps declare an accessibility tier (starting fast at Level 3 with minimal annotations while prototyping, stepping up to Level 2, and reaching Level 1 for full accessibility compliance).
- **Native Dynamic Type rendering ("granny mode" / AX1 to AX5):** Render extreme Apple Dynamic Type sizes natively inside the storyboard viewer so developers and coding agents see broken layouts at large text scales directly alongside default frames.
- **Progressive accessibility-tree linting:** Audit labels, traits, touch targets, heading order, and focus grouping at compile and optical-audit time with concrete fix hints tied to the app's declared level.
- **Mandatory Reduce Motion verification:** Check that every declared motion token provides a clean Reduce Motion fallback and that state transitions stay identical when animations are replaced with instant transitions.

## 2. Safe UIKit Boundary (Deliberately Parked)

UIKit is imperative, mutable, and side-effectful, which makes it the UI equivalent of `unsafe`. Allowing raw `import UIKit` inside hand-written Swift files undermines Stebe's `UI = f(state)` guarantees, so `UIKit` is intentionally excluded today (`E_UIKIT_ESCAPE`).

When an app later hits a genuine OS capability that SwiftUI cannot express (custom Metal or camera surfaces, PencilKit, low-level map overlays), revisit UIKit strictly behind a narrow, capability-gated leaf boundary:

- Immutable typed inputs in and typed event callbacks out.
- Zero direct store write access or flow mutation.
- Mandatory storyboard preview representation.
- Explicit visibility in `app.sig` and `stebe compare` so every escape hatch stays auditable.

## 3. Native Capture and Browser Representation

Evaluate native PNG, mechanically generated HTML/SVG, and hybrid representations against the same native Simulator captures:

- Compare native controls, materials, typography, clipping, scrolling, animation, accessibility, copy editing, component inspection, output size, build time, and browser performance across real applications.
- Use the compiler's structured capture data (stable source and component-instance IDs, frames, clipping, scroll extents, safe areas, text runs, fonts, truncation, and structured findings). Preserve native reference images and identify unsupported rendering features explicitly.
- Decide which browser representation to ship after a head-to-head evaluation on real apps.
- Evaluate a persistent resident Simulator daemon separately if measured build times justify it.

## 4. Incremental Content-Addressed Builds

Add makefile-style incremental compilation and rendering (skipping unchanged `.stebe` modules, Swift units, and rendered storyboard frames based on input hashes).

This is parked intentionally until core compiler soundness and `FlowIR` invariants are locked down so cache staleness cannot mask compiler bugs during early development.

## 5. Domain-Store Persistence and Sync (Out of Scope)

Stebe is a UI language, not a database or sync engine. Persisted on-disk storage, schema migrations across app versions, and multi-device sync belong in the pure Swift business-logic layer behind explicit `Persistence` and sync service adapters (`Adapters/`), outside `.stebe` UI modules.
