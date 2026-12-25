# Stebe Architecture

Stebe is a compiled UI language and deterministic storyboard compiler for native iOS SwiftUI applications. Its compiler, written in [Anomaly's Blood](https://github.com/anomalyco/blood) (`lang/src/`), produces the runnable native app, pure-Foundation state machines and store protocols, compiled journey and bisimulation runners, agent-readable maps, and rendered multi-world native storyboards from one single source of truth.

## Scope and Explicit Non-Goals

- **Stebe owns the UI layer.** Views, layouts, design tokens, tokenised palettes, copy decks, Apple HIG guardrails, navigation structure, sheets, alerts, loading/error phases, and async ticket fencing live in `.stebe`.
- **Stebe is a UI language, separate from application persistence and sync.** Domain calculations, recurrence rules, sorting, search indexing, persisted on-disk storage, schema migrations, multi-device sync, and Apple OS integrations stay outside `.stebe` behind typed `store` and `service` contracts.
- **UIKit is deliberately excluded today (`E_UIKIT_ESCAPE`).** Imperative mutable `UIViewController` hierarchies act like `unsafe` for UI side effects. Future capability-gated UIKit leaf interop is tracked in [docs/BACKLOG.md](../docs/BACKLOG.md).
- **Stebe preserves Apple's native rendering and memory optimisations.** Generated SwiftUI relies directly on `@Observable` per-property invalidation, `List` / `LazyVGrid` virtualisation, `NavigationStack(path:)`, SDK 27 Liquid Glass toolbars, `AsyncImage` HTTP caching, and native storage APIs.

## The Three-Way Boundary (UI, Contracts, Pure Business Logic)

### 1. Pure Stebe UI and Single Typed `FlowIR`

- All views live in `.stebe` modules using Stebe's allowlisted declarative SwiftUI modifiers. Imperative modifiers (`.onAppear`, `.onDisappear`, `.onChange`, `.task`, `.gesture`, `.onReceive`, etc.) and silent `raw(...)` escape hatches fail compilation (`E_IMPERATIVE_MODIFIER`, `E_UNKNOWN_MODIFIER`, `E_RAW_ESCAPE_REMOVED`).
- Every `flow` lowers once into a single typed **`FlowIR`** (`lang/src/flow_ir.blood`). Six subsystems consume that exact `FlowIR` so static verification and emitted Swift cannot drift:
  1. `< 5 ms` exhaustive product-state model checker (`lang/src/flow_verify.blood`)
  2. Journey verifier & executable `StebeJourneyRunner.swift` + 500-step differential bisimulation emitter (`lang/src/swift_journey_emit.blood`)
  3. Storyboard screen planner (`lang/src/storyboard_plan.blood`)
  4. Wired-control graph extractor (`lang/src/view_graph.blood`)
  5. Protobuf `CompiledApplicationGraph` emitter (`lang/src/proto_emit.blood`)
  6. Pure-Foundation `FlowMachines.swift` + SwiftUI view emitters (`lang/src/swift_machine_emit.blood`, `lang/src/swift_flow_emit.blood`)
- Each `<Flow>Machine` lives in pure-Foundation `FlowMachines.swift` (zero `import SwiftUI`), unifying sheets, alerts, and dialogs into one exclusive `ActiveModal?` and invalidating `activeTicket` across every transition (`become`, `push`, `pop`, `popToRoot`, modal presentation/dismissal, and tab changes).

### 2. `.proto` Records, `.textproto` Worlds, `service` Protocols, and Typed `store` Contracts

- Domain records and enums live in standard `.proto` schemas compiled by `protoc --descriptor_set_out` into standalone `Codable` and `Sendable` Swift structs (zero `SwiftProtobuf` dependency).
- `protoc` descriptors and parsed `.textproto` fixtures feed compile-time checks for palette enum exhaustiveness (`E_PALETTE_INCOMPLETE`, `E_PALETTE_UNKNOWN_CASE`) and finite relational integrity (`E_DUP_ENTITY_ID`, `E_DANGLING_REF`).
- External capabilities (`Clock`, `Persistence`, `Speech`, `Network`, `FlightFeed`) are declared as `export service` protocols (`Sendable` in Swift).
- Store surfaces are declared in `.stebe` via `export store <Name> needs { ... }`, listing every `query`, `command`, and `request ... fails { ... }`. The compiler checks flow commands and failure rows against the `store` (`E_UNKNOWN_STORE_MEMBER`, `E_STORE_REQUEST_MISMATCH`) and emits `@MainActor protocol StebeStore_<Name>` + `extension <Name>: StebeStore_<Name> {}` plus standalone Swift 6 typed-throw error enums (`<Request>Error`) with `#sourceLocation` pointing back to `.stebe`.
- Production apps wire `provide live`; storyboards and journeys wire one or more named preview worlds (`provide preview`, `provide preview "empty"`, etc., with `E_MISSING_PREVIEW_WORLD` requiring at least one preview world).

### 3. Pure Foundation Stores and Isolated `Adapters/`

A compiler-backed boundary guard (`internal/stebelang/swiftui_guard.go`, using `swiftc -emit-imported-modules` plus a token scanner with zero regexes) enforces two strict zones in hand-written Swift:

- **Pure domain stores (`*Store.swift`):** Allowed to import only `Swift`, `Foundation`, `Observation`, `Darwin`, `CoreFoundation`, and core Swift concurrency/runtime overlays (`E_DISALLOWED_IMPORT`). Rejects `SwiftUI` (`E_SWIFTUI_ESCAPE`), `UIKit`/`AppKit`/`WatchKit` (`E_UIKIT_ESCAPE`), and ambient OS calls (`Date()`, `Date.now`, `Date.init()`, `UUID()`, `UUID.init()`, `Calendar.current`, `TimeZone.current`, `Locale.current`, `UserDefaults`, `URLSession.shared`, `FileManager.default`, `ProcessInfo.processInfo`, and `Bundle.main`, all flagged with `E_AMBIENT_SIDE_EFFECT`).
- **Live OS & persistence adapters (`Adapters/*.swift`):** Permitted to import a narrow non-UI allowlist (`Foundation`, `Dispatch`, `SwiftData`, `CoreData`, `SQLite3`, `CloudKit`, `CryptoKit`, `Security`, `OSLog`, `UniformTypeIdentifiers`, `Network`, etc.) and call live OS APIs (`Date.now`, `FileManager.default`, etc.). UI frameworks remain banned (`E_SWIFTUI_ESCAPE`, `E_UIKIT_ESCAPE`, `E_DISALLOWED_IMPORT`) and `extension` blocks are rejected (`E_ADAPTER_EXTENSION`) so adapters cannot mutate or extend domain stores.

Because stores never import `SwiftUI` or reference generated `FlowMachine` types, and emitted SwiftUI has zero proprietary runtime library, Stebe UI and raw SwiftUI stay cleanly swappable.

## Unified Check & Single-Command Build Pipeline

### `stebe check <appDir>` (Strict Fast Prefix)

1. Runs the compiler-backed Swift boundary guard (`swiftc -emit-imported-modules` allowlist + token scanner) across `*Store.swift` and `Adapters/*.swift`.
2. Resolves `.proto` descriptors and `.textproto` fixtures via `protoc`, then runs all 117 Blood static checks and the `< 5 ms` exhaustive `FlowIR` model checker (`E_MODAL_COLLISION`, `E_MODAL_TRAP`, `E_DEADLOCK_STATE`, `E_NAV_CYCLE`, `E_REQUEST_REENTRANT`, `E_STATE_SPACE_LIMIT`).
3. Emits Swift and runs `swiftc -typecheck` across generated SwiftUI, `FlowMachines.swift`, `StebeStore_*` protocols, domain stores, and adapters, mapping Swift errors straight back to `.stebe` lines via `#sourceLocation`.

### `stebe build <appDir>` (Complete Verification & Build Gate)

Runs every `stebe check` step and then completes the full verification and artifact pipeline from the same checked AST:

1. **Compile & emit:** Produces clean SwiftUI modules (`swift/*.swift`), `FlowMachines.swift`, `Application.swift`, `app_graph.pb` (Protobuf `CompiledApplicationGraph`), `map.txt`, `app.sig`, an export-only `#if STEBE_EXPORT_HOST` storyboard harness (`StebeStoryboardHost.swift`), and a test-only `#if STEBE_JOURNEY_TEST` runner (`StebeJourneyRunner.swift`).
2. **Build clean runnable app (`<Product>.app`):** Compiles the shipping SwiftUI sources **without** `STEBE_EXPORT_HOST` or `STEBE_JOURNEY_TEST`, guaranteeing zero preview, exporter, or journey symbols ship in the binary.
3. **Compiled journeys, 500-step `FlowIR` bisimulation & store tests:** Compiles and executes `StebeJourneyRunner.swift` (running every declared `.stebe` `journey` plus 500-step deterministic `FlowIR` <-> Swift `<Flow>Machine` differential bisimulation per flow) alongside pure-Swift store contract tests in `Tests/`. Fails with `E_MISSING_VERIFICATION` if an app has neither journeys nor store tests (unless `--allow-unverified` is passed explicitly). Pass `--no-render` to stop cleanly after this stage.
4. **Multi-world native storyboard capture:** Runs the compiler-emitted storyboard host headlessly across every declared preview world (`preview`, `empty`, etc.) on Apple's native iOS 27 stack (Mac Catalyst by default, or real iOS 27 Simulator via `STEBE_RENDERER=simulator`), capturing Retina PNG frames and foreground-only `element_boxes.pb`.
5. **Hard-gating optical layout audit (`E_OPTICAL_REDLINE`):** Runs `lang/optical_redline.swift` across every captured frame to produce `layout.txt` and `layout.png`, failing `stebe build` with exit code `1` if any optical error (`TEXT_TRUNCATED`, `SMALL_HIT_TARGET`, `WRAPPED_BADGE`, `TEXT_OVERLAP`, `BAR_OVERLAP`) occurs.
6. **Live spatial viewer (`stebe serve`):** Serves the compiled graph, multi-world native PNG frames, clickable control hitboxes, optical alignment redline overlay, and live source-file rebuilds over HTTP/SSE.

## Language Design Principles

- **Explicit over implicit:** Braces `{ ... }`, trailing commas, explicit statement semicolons `;`, and one canonical formatter (`stebe fmt`).
- **Local reasoning without an LSP:** Hard module caps (`<= 180` UI / `<= 300` data), flat greppable `app.sig` index, `stebe map`, `stebe impact`, no import aliases, no barrel re-exports, no import cycles, and no macros.
- **Typed failures over hidden exceptions:** Every `async` request declares its failure outcomes aligned between `store` and `flow`, compiled to Swift 6 typed throws (`async throws(<Req>Error)`), and wired exhaustively in the UI.
- **Actionable diagnostics:** Every compiler and guard error carries a stable `E_*` code and a concrete `fix:` hint; obsolete syntax and unsafe escape hatches fail cleanly with the replacement spelled out.
