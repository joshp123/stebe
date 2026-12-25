# Why Stebe: Language Design and Compile-Time Guarantees

Stebe is a compiled UI language targeting native iOS 27 SwiftUI. This document explains the language primitives that make Stebe clear, composable, and fast to verify for both AI coding agents and Swift engineers, and then shows which entire classes of raw SwiftUI failure modes those primitives eliminate automatically.

## 1. First-class UI architecture primitives

Stebe puts the core structures of an iOS app directly in the language grammar and type checker, then compiles them to idiomatic native SwiftUI (`@Observable`, `NavigationStack`, iOS 27 Liquid Glass toolbars, `LocalizedStringResource`) with zero runtime library:

- **Checked design systems (`tokens`, `palette`, `role`, `copy`):** Colours, Light/Dark pairs, typography scales with explicit hierarchy ranks, spacing, radii, and copy strings are declared once as typed symbols. Palettes map Protobuf enums exhaustively to Light and Dark fill/ink pairs, and semantic `role` definitions carry typography, colour, spacing, and `minHit: tap` rules directly into generated SwiftUI.
- **Typed components, sheets, and required `slot` contracts:** `component` and `sheet` declarations accept explicit typed inputs and action callbacks. Components can declare required `slot` contracts so alternative layouts and redesign `variant`s preserve every mandatory control without dropping or hiding it.
- **Typed `flow` state machines (`state`, `route`, `action`, `event`, `request ... fails`):** Every screen state, `NavigationStack` route, sheet, native `alert`, and confirmation `dialog` lives in a typed `flow`. Each `action` declares the exact `from` states where it is valid, external `event`s stay distinct from user taps, and every async `request` declares its `fails { ... }` set and handles every `on fail` branch explicitly with ticket-fenced cancellation.
- **Protobuf data contracts and swappable `service` bindings:** Domain records live in `.proto` files compiled via `protoc --descriptor_set_out` into standalone `Codable` and `Sendable` Swift structs (zero `SwiftProtobuf` dependency), paired with one canonical `.textproto` sample world (`export sample`). External capabilities (`Clock`, `Persistence`, `Speech`, `Network`) are declared as `service` protocols, listed in `model ... needs { ... }`, and bound explicitly in `provide live` and `provide preview`.
- **Hard UI and domain boundary:** All views live in `.stebe` modules; domain stores live in pure Foundation/Observation `.swift` files with zero `import SwiftUI` or `: View` declarations (`E_SWIFTUI_ESCAPE`).

## 2. Built for AI coding agents without an LSP

Stebe is engineered so both frontier reasoning models and small, fast models can navigate, edit, and verify a real iOS app in a plain terminal loop:

- **Hard module caps (`E_MODULE_SIZE`):** UI modules (`component`, `sheet`, `flow`, `variant`, `app`) are capped at **180 lines**; data modules (`tokens`, `palette`, `role`, `copy`, `service`, `sample`) are capped at **300 lines**. Every module fits cleanly in a single read without truncation.
- **Zero-LSP navigation (`app.sig`, `stebe map`, `stebe impact`, `stebe compare`):** Every build emits a flat, line-oriented `app.sig` signature index so any agent can `rg` every exported component, palette, service, flow, state, route, and action in milliseconds. `stebe map` prints the full screen and transition graph; `stebe impact <dir> <Symbol>` prints every caller screen, sheet editor, and flow; `stebe compare` gates structural regressions.
- **Clean module graph:** Symbols are private by default (`E_PRIVATE_SYMBOL`), with no import aliases, no barrel re-exports, no macros, and zero import cycles (`E_IMPORT_CYCLE`).
- **Unambiguous syntax and canonical formatting:** Every non-block statement ends with `;` (`E_MISSING_SEMICOLON`), blocks close cleanly at `}` without `};` (`E_UNEXPECTED_SEMICOLON`), and `stebe fmt` normalises every file identically.
- **Self-repairing diagnostics:** All **94** compile-time error codes emit `file:line:col: error[E_CODE]: message` followed by a concrete `fix:` hint naming the exact edit (such as replacing `.foregroundColor` with `.foregroundStyle(...)`, adding `on fail .failed -> become <errorState>;`, or running `stebe fmt`).

## 3. Single-command native build, storyboards, and optical audit

One `stebe build <appDir>` command compiles, tests, renders, and audits the entire app from the same checked AST:

1. Compiles clean native SwiftUI modules (`swift/*.swift`) and `Application.swift`.
2. Runs pure-Swift store contract tests (`Tests/*.swift`) against the canonical `.textproto` fixture and deterministic `Clock.Fixed` / `Persistence.InMemory` providers to verify mutations and derived counts.
3. Builds the clean runnable binary `<Product>.app` **without** `STEBE_EXPORT_HOST`, so zero exporter or preview code ships in the app.
4. Runs the compiler-emitted direct-mount storyboard harness headlessly (~2 to 5 seconds warm via sharded Mac Catalyst at ~200 MB RAM, or ~3.7 to 5.5 seconds warm on a real iOS 27 Simulator via `STEBE_RENDERER=simulator`), rendering native iOS 27 Retina PNGs and foreground element bounding boxes (`element_boxes.pb`) for every declared state, route, sheet, alert, and dialog in Light and Dark mode.
5. Runs `optical_redline` across every captured frame, checking **10** objective layout rules (`TEXT_TRUNCATED`, `SMALL_HIT_TARGET`, `WRAPPED_BADGE`, `TEXT_OVERLAP`, `BAR_OVERLAP`, `EXCESSIVE_RAILS`, `RAIL_DRIFT`, `ICON_OFF_FIRST_LINE`, `ICON_TEXT_MISALIGNED`, `DIVIDER_OFF_RAIL`) and writing `layout.txt` plus an annotated contact sheet `layout.png`.
6. Emits `app_graph.pb` (Protobuf `CompiledApplicationGraph`), `map.txt`, and `app.sig`, ready for `stebe serve` (a live-reloading 60fps click-through spatial viewer).

## 4. Failure classes prevented automatically (vs raw SwiftUI)

Raw SwiftUI assumes a human working inside Xcode with SourceKit autocomplete, live Canvas previews, and manual Simulator QA. In a headless agent loop, raw SwiftUI lets broken wiring, view/logic entanglement, stale APIs, contrast failures, and layout collisions compile cleanly. Stebe's language primitives eliminate those failure classes mechanically before a human ever opens the app:

| Language mechanism in Stebe | Emitted native SwiftUI | Failure class prevented vs raw SwiftUI | Enforcing codes |
|---|---|---|---|
| **Typed `flow` + `route` + `action` / `event`** | `NavigationStack(path:)`, typed route enums, sheet/alert/dialog presenters | Silent empty `Button` closures, unwired actions, unreachable states, cross-state illegal transitions, accidental UI tapping of system events | `E_UNWIRED_ACTION`, `E_DEAD_BUTTON`, `E_UNREACHABLE_STATE`, `E_ILLEGAL_ACTION`, `E_JOURNEY_TAP_EVENT`, `E_JOURNEY_ILLEGAL` |
| **Exhaustive async `request ... fails { ... }`** | `UInt64` ticket-fenced async transitions with cancellation | Ignored network/disk errors, missing loading/error states, unreachable failure branches | `E_UNHANDLED_FAILURE`, `E_UNREACHABLE_FAILURE`, `E_DUP_FAILURE` |
| **Pure UI / pure store boundary** | Clean `.swift` views generated from `.stebe`; stores in pure Foundation/Observation Swift | Agents sneaking `import SwiftUI`, `@AppStorage`, or `: View` wrappers into hand-written Swift logic files | `E_SWIFTUI_ESCAPE`, `E_NATIVE_VIEW_REMOVED` |
| **Protobuf `.proto` + `.textproto` + `service`/`needs`/`provide`** | Standalone `Codable` / `Sendable` structs + typed service protocols (`Clock.Live` vs `Clock.Fixed`, `Persistence.File` vs `Persistence.InMemory`) | Ambient singletons, `Date()` flake in tests, hardcoded fake counts drifting from real domain data | `E_PROTO`, `E_SAMPLE`, `E_MISSING_PROVIDER`, `E_UNKNOWN_SERVICE`, `E_DUP_PROVIDE` |
| **Tokens, WCAG-checked `palette`, semantic `role`, `copy`** | Asset/semantic colours, Dynamic Type styles, `LocalizedStringResource`, exhaustive Swift palette helpers | Raw hex/font/spacing/copy literals, unreadable Dark Mode contrast, sub-44pt buttons, inverted type ranks, broken concentric radii | `E_RAW_COLOR`, `E_RAW_FONT`, `E_RAW_SPACING`, `E_RAW_COPY`, `E_CONTRAST`, `E_HIT_TARGET`, `E_TYPE_HIERARCHY`, `E_HIERARCHY_OVERRIDE`, `E_CONCENTRIC_RADIUS` |
| **Shift-left Apple HIG & iOS 27 guardrails** | Modern iOS 27 SwiftUI (`NavigationStack`, Liquid Glass toolbars, unary `List` rows, trailing-closure `.overlay`/`.background`) | Training-data lag (`NavigationView`, `.foregroundColor`, `.cornerRadius`, `.tabItem`), broken Liquid Glass toolbars, duplicate sheet primary CTAs, fake back buttons, SDK 27 `@ContentBuilder` overload errors | `E_SOFT_DEPRECATED`, `E_TOOLBAR_ROLE`, `E_DUPLICATE_SHEET_CTA`, `E_FAKE_BACK_CHROME`, `E_MULTI_LIST_ROW`, `E_SINGLE_CHILD_GROUP`, `E_CONTENT_BUILDER_OVERLOAD`, `E_MONOSPACE_PROSE` |
| **Required component `slot` contracts** | Verified SwiftUI view compositions across variants | Redesign variants silently dropping required controls or burying them inside an overflow `Menu` | `E_MISSING_SLOT`, `E_DROPPED_SLOT`, `E_DEMOTED_SLOT`, `E_MISSING_VARIANT_STATE` |
| **Structural diff gate (`stebe compare`)** | Exits `3` with exact symbol diff on regression | Refactors that weaken visual roles (demoting a headline to body) or break/rewire controls (`Done` dropping `onSave`, or `Edit` firing `Delete`) | `stebe compare` exit code `3` |

## 5. Measured numbers and benchmark suite

### Verified in this repository (`lang/verify.sh`)

- **Compiler:** 41 Blood modules, **9,888** total lines (max 348 lines, every module `<= 350`), 29 Blood shift-left compiler tests + 13 Go integration/guard tests.
- **Diagnostics:** 94 compile-time error codes + 10 optical redliner checks.
- **Apple Reminders (`lang/examples/apple_reminders`):** 15 `.stebe` modules (1,529 lines), 72-line `.proto`, 634-line pure-Foundation store, **0** `import SwiftUI` lines in hand-written Swift, 3 states + 6 routes + 3 sheets + 1 alert + 1 dialog + 5 journeys, **28** Light & Dark native PNG frames, **`0 errors, 0 warnings`** optical audit, full store contract tests passing.
- **Point-Free SyncUps (`lang/examples/syncups`):** 13 `.stebe` modules (905 lines), 52-line `.proto`, 330-line pure-Foundation store, **0** `import SwiftUI` lines in hand-written Swift, 3 states + 3 routes + 1 shared form sheet + 6 alerts + 9 journeys, **28** Light & Dark native PNG frames, **`0 errors, 0 warnings`** optical audit, full store contract tests passing.
- **Flighty (`lang/examples/flighty`):** 15 `.stebe` modules (1,956 lines), 85-line `.proto`, 958-line pure-Foundation store, **0** `import SwiftUI` lines in hand-written Swift, 3 tabs + 3 flows + 16 screens + 39 edges + 2 sheets + 1 alert, **16** native OLED Dark PNG frames, **`0 errors, 0 warnings`** optical audit, full store contract tests passing.

### Planned benchmarks

1. **Agent reliability benchmark (Stebe vs raw SwiftUI):** Same iOS app specs built cold by frontier models and small/fast models, measuring first-pass compile rate, unwired-control rate, WCAG/hit-target failures, optical layout errors, and total tokens + wall-clock time.
2. **Incremental build speed:** 10x faster storyboard rebuilds for partial edits at identical native iOS 27 fidelity.
3. **Interruptible transition phases & nominal typed IDs:** Deterministic replay of rapid swipe/cancel gesture races in flows and automatic nominal ID generation from `.proto` annotations.

## 6. Choosing Stebe for new iOS apps

Stebe is a new, experimental language with zero runtime lock-in: every `stebe build` emits readable, idiomatic SwiftUI files that compile with Apple's standard toolchain and zero Stebe runtime dependency. Because coding agents have made rewriting an app inexpensive, choosing Stebe for new greenfield iOS apps today captures compile-time wiring, HIG, contrast, failure-handling, and native storyboard guarantees from the first commit, keeping those apps safer to maintain and expand as the compiler and ecosystem mature.
