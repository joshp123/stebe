# Why Stebe: Shift-Left UI Architecture and Compile-Time Verification

Stebe is a compiled UI language targeting native iOS 27 SwiftUI. It puts design systems, navigation graphs, modal presentations, async failure handling, and typed store contracts directly into the language grammar, verifies them before the app ever runs, and compiles them into idiomatic native SwiftUI (`@Observable`, `NavigationStack`, iOS 27 Liquid Glass toolbars, `LocalizedStringResource`) with zero proprietary runtime library.

This document explains why Stebe exists, how its shift-left verification pipeline works, why its three-way architecture separates UI from injected state and pure Swift business logic, how it solves fluid animations without state races, what it learned from Armin Ronacher's agent-first language essays and Anomaly's Blood language, and which entire classes of raw SwiftUI failure modes it eliminates automatically.

## 1. The Shift-Left Economics Ladder

Writing UI code with coding agents is cheap. Debugging subtle UI regressions in a live iOS Simulator is slow and expensive, whether you run a frontier reasoning model or a small, fast model. Every bug caught later in the loop costs orders of magnitude more wall-clock time, tokens, and human attention.

Stebe is engineered around one core economic principle: shift every check as far left as possible, from human eyes down into the grammar itself.

| Stage | Latency | What Stebe checks | Cost of a defect |
|---|---|---|---|
| **0. Grammar (unrepresentable)** | 0 ms | No `import SwiftUI` or `import UIKit` in hand-written Swift (`E_SWIFTUI_ESCAPE`, `E_UIKIT_ESCAPE`), no `raw(...)` escape hatches (`E_RAW_ESCAPE_REMOVED`), no imperative view modifiers like `.onAppear`, `.task`, or `.onChange` (`E_IMPERATIVE_MODIFIER`), no animation completion callbacks. | Impossible to write |
| **1. Lexical, token, HIG & contract checks** | ~20 ms | 117 Blood diagnostics + 6 Go boundary guards: syntax, module size caps, acyclic imports, WCAG 2.1 Light/Dark contrast, 44pt hit targets, type ranks, declarative `motion` tokens with mandatory Reduce Motion fallbacks (`E_MOTION_MISSING_REDUCED`), Apple iOS 27 HIG rules, `protoc` enum exhaustiveness (`E_PALETTE_INCOMPLETE`), `.textproto` foreign-key integrity (`E_DANGLING_REF`), and `swiftc -emit-imported-modules` allowlist + ambient-effect guard (`E_DISALLOWED_IMPORT`, `E_AMBIENT_SIDE_EFFECT`). | Instant self-repair from `fix:` hint |
| **2. Exhaustive `FlowIR` model checking** | < 5 ms | Finite product-state BFS and liveness analysis over `(phase, nav_stack, active_modal, pending_request)` proving modal exclusivity (`E_MODAL_COLLISION`), modal dismissibility (`E_MODAL_TRAP`), deadlock freedom (`E_DEADLOCK_STATE`), acyclic navigation (`E_NAV_CYCLE`), non-reentrant requests (`E_REQUEST_REENTRANT`), and bounded state space (`E_STATE_SPACE_LIMIT`). | Shortest trace in plain app nouns |
| **3. Swift 6 typecheck, compiled journeys & bisimulation** | ~1 s | `swiftc -typecheck` checks emitted views, `@MainActor protocol StebeStore_<Name>` conformance, and Swift 6 typed throws (`async throws(<Req>Error)`). `stebe build` compiles and executes every `.stebe` `journey`, runs 500-step `FlowIR` <-> Swift `<Flow>Machine` differential bisimulation per flow, and runs pure-Swift store contract checks (`E_MISSING_VERIFICATION`). | Deterministic, zero Simulator boot |
| **4. Multi-world native renders & optical redline** | ~2 to 5 s | Direct-mounts every declared state, route, sheet, alert, and dialog across every declared preview world (`preview`, `empty`, etc.) on Apple's native iOS 27 stack, then hard-gates the build with 10 objective geometry and alignment checks (`E_OPTICAL_REDLINE`). | Pinpointed frame + `layout.png` |
| **5. Human review in spatial viewer / Simulator** | Minutes | Visual taste, product judgement, and interactive feel in `stebe serve` or Xcode, freed from checking dead buttons, truncated text, or missing error screens. | Reserved for human design decisions |

Stebe's direction of travel is explicit: keep shifting guarantees further left into **Proved** at compile time. Whenever a bug shows up in optical redlining or runtime tests, we ask whether a static check or a tighter language primitive can prove its absence in milliseconds.

## 2. First-Class Primitives and the Three-Way Split

Stebe enforces a clean three-way separation between declarative UI, typed contracts and injected state, and pure Swift business logic.

### Layer 1: Pure `.stebe` UI and Unified `FlowIR`

All views, design tokens, WCAG-checked palettes, semantic visual roles, copy decks, required component slots, sheets, alerts, and navigation flows live in `.stebe` files. Every `flow` lowers once into a single typed intermediate representation, `FlowIR`. The `< 5 ms` model checker, journey verifier, storyboard planner, wired-control graph, Protobuf exporter, and Swift code generator all consume that same `FlowIR`, so static checks and emitted SwiftUI stay locked in sync.

From `FlowIR`, Stebe emits two clean outputs:
1. A pure-Foundation `<Flow>Machine` struct (`FlowMachines.swift`, zero `import SwiftUI`) that holds the flow's `Phase`, `Route` stack, single exclusive `ActiveModal?` (unifying sheets, alerts, and confirmation dialogs), and `UInt64` `activeTicket` fencing.
2. Idiomatic SwiftUI views (`swift/*.swift`) that bind directly to the machine and store.

### Layer 2: Typed Contracts, `.proto` Records, Services, and Named Worlds

Domain records and enums live in standard `.proto` schemas compiled by `protoc --descriptor_set_out` into standalone `Codable` and `Sendable` Swift structs with zero `SwiftProtobuf` runtime dependency. Sample fixtures live in `.textproto` files (`export sample`) validated for primary-key uniqueness (`E_DUP_ENTITY_ID`) and foreign-key integrity (`E_DANGLING_REF`).

External capabilities (`Clock`, `Persistence`, `Speech`, `Network`, `FlightFeed`) are declared as `export service` protocols. The store surface itself is declared in `.stebe` via `export store`:

```stebe
export store RemindersStore needs { Clock, Persistence } {
    query lists: [ReminderList];
    query list(id: String) -> ReminderList?;
    command toggleComplete(id: String);
    request reloadReminders() fails { failed };
}
```

For every declared `store`, Stebe emits a `@MainActor protocol StebeStore_<Name>` plus `extension <Name>: StebeStore_<Name> {}` (with `#sourceLocation` pointing back to the `.stebe` declaration) and standalone Swift 6 typed-throw error enums (`ReloadRemindersError`). The Swift compiler verifies that the hand-written store implements every query, command, and typed-throw request signature exactly, without the store ever importing a Stebe `FlowMachine` type.

The `app` block binds services and seed samples for production (`provide live`) and one or more deterministic preview worlds (`provide preview`, `provide preview "empty"`). Every app must declare at least one preview world (`E_MISSING_PREVIEW_WORLD`), and every required service must be bound in every declared world (`E_MISSING_PROVIDER`).

### Layer 3: Pure Swift Business Logic and Isolated `Adapters/`

Hand-written Swift splits into two compiler-enforced zones verified by `swiftc -emit-imported-modules` (using Apple's compiler directly, with zero regex heuristics):

- **Pure domain stores (`*Store.swift`):** May import only `Swift`, `Foundation`, `Observation`, `Darwin`, `CoreFoundation`, and Swift standard concurrency/runtime overlays (`E_DISALLOWED_IMPORT`). They cannot import `SwiftUI` (`E_SWIFTUI_ESCAPE`), `UIKit`/`AppKit`/`WatchKit` (`E_UIKIT_ESCAPE`), or read ambient OS state (`Date()`, `Date.now`, `Date.init()`, `UUID()`, `UUID.init()`, `Calendar.current`, `TimeZone.current`, `Locale.current`, `UserDefaults`, `URLSession.shared`, `FileManager.default`, `ProcessInfo.processInfo`, or `Bundle.main`, all rejected with `E_AMBIENT_SIDE_EFFECT`).
- **Isolated live adapters (`Adapters/*.swift`):** The only Swift files permitted to call real OS APIs (`Date.now`, `FileManager.default`, `SwiftData`, `CoreData`, `SQLite3`, `CloudKit`, `CryptoKit`, `Security`, `OSLog`, `Network`). They remain restricted to a strict non-UI module allowlist (`E_DISALLOWED_IMPORT`, `E_SWIFTUI_ESCAPE`, `E_UIKIT_ESCAPE`) and may not declare `extension` blocks (`E_ADAPTER_EXTENSION`), stopping adapters from sneaking methods onto pure domain stores.

### Tracing One User Tap End-to-End

Follow a single tap on **Reload** in `AppleReminders`:

1. **UI (`.stebe`):** The user taps a button wired to `reloadReminders` in `RemindersFlow.stebe`. The compiler already proved that `reloadReminders` is legal in the current state (`E_ILLEGAL_ACTION`), wired to a real control (`E_UNWIRED_REQUEST`), non-reentrant (`E_REQUEST_REENTRANT`), and handles every failure case (`E_UNHANDLED_FAILURE`).
2. **State machine (`FlowMachines.swift`):** `RemindersMainFlowMachine.start_reloadReminders()` checks the current screen and modal state, allocates a fresh `UInt64` ticket, clears the navigation stack, and transitions `phase` to `.loadingReminders`. Any concurrent navigation (`push`, `pop`, `become`, modal presentation, or tab switch) invalidates `activeTicket`, so stale completions drop silently.
3. **Typed contract (`StebeStore_RemindersStore`):** The generated flow invokes `store.reloadReminders() async throws(ReloadRemindersError)`. The store owns the business rules and calls its injected `Persistence` and `Clock` service protocols.
4. **Live adapter vs preview world:** In the shipping `.app`, `provide live` injects `Adapters/LiveAdapters.swift` (`LiveClock`, `FilePersistence`). In `stebe build` journeys, contract tests, and storyboards, `provide preview` and `provide preview "empty"` inject `Clock.Fixed` and `Persistence.InMemory`, giving deterministic execution in milliseconds.
5. **Exhaustive outcome:** When `reloadReminders()` returns or throws `ReloadRemindersError.failed`, `finish_reloadReminders(ticket:outcome:)` verifies the ticket still matches and transitions cleanly to `.overview` or `.loadError`.

### Persistence, Sync, and Clean Swappability

Because `.stebe`, generated `.proto` structs, and `*Store.swift` compile into one Mach-O binary, the in-memory UI-to-store contract stays in exact lockstep with zero wire skew. Persisted storage, schema migrations across app versions, and multi-device sync belong to the business-logic layer behind `Persistence` and sync adapters in `Adapters/`, outside the UI language.

This boundary makes Stebe UI and raw SwiftUI genuinely swappable:
- Pure domain stores import only `Foundation` and `Observation` and never reference SwiftUI or `FlowMachine` types.
- Every `stebe build` emits plain, readable SwiftUI source files with zero `import StebeRuntime`. A team can adopt Stebe for the UI layer over an existing Swift store, or eject directly to standard SwiftUI in Xcode at any time.

## 3. 3-Tier Animation Non-Interference

Native iOS apps need fluid 120Hz ProMotion springs, interactive drags, and smooth transitions. At the same time, animation-coupled state bugs are one of the most stubborn failure classes produced by both humans and coding agents in SwiftUI.

### Why Animation Completion Callbacks Break SwiftUI

SwiftUI separates every animated value across two timelines:
1. **Model / Target State (in-process, AttributeGraph):** `@State` and `@Observable` store the logical destination synchronously on frame 0.
2. **Presentation State (out-of-process, Core Animation render server):** The render server tracks the live pixels, interpolated position, and spring velocity at 120Hz.

Consider a common card-swipe meal planner or task triage screen built in raw SwiftUI:

```swift
// Broken pattern: coupling domain state to animation completion
withAnimation(.spring) {
    cardOffset = 500 // visual state says accepted; store still says count == 6
} completion: {
    store.accept(card) // commits 350 ms later
    if store.selectedItems.count == 7 { activeTab = .plan }
}
```

This pattern breaks four invariants at once:
- **Split-brain re-entrancy:** For 350 ms, the screen shows the card accepted while the store still holds 6 items. A rapid second swipe reads `6 < 7`, accepts a second card, and both completion closures fire to produce 8 items in a 7-slot plan.
- **Detached lifetimes:** If the user switches tabs or pops a route mid-flight, the view's AttributeGraph identity is destroyed while the completion closure still mutates the surviving store or jumps tabs unexpectedly.
- **Retargeting ambiguity:** Interrupting a spring mid-flight causes `.removed` completion callbacks to fire on cancellation rather than settlement, or delivers callbacks out of order.
- **Hardware-clock nondeterminism:** Domain mutations now depend on 60Hz vs 120Hz ProMotion frame rates, thermal throttling, and Reduce Motion settings.

### Stebe's 3-Tier Stratification

Stebe enforces static non-interference between visual motion and application state by dividing state into three strict tiers:

1. **Tier 1: Domain State (Pure Swift Store).** Atomic, synchronous mutations (`store.accept(card)`). When the user crosses a swipe threshold, the store validates `selectedItems.count < 7`, commits the change immediately on frame 0, and removes the card from the active deck so the next card is ready at once with zero race.
2. **Tier 2: Structural UI State (`FlowIR` + State-Owned Timers).** Discrete phases, navigation routes, exclusive modals, async requests, and explicit UX sequencing delays (such as pausing 350 ms after the 7th item before advancing) expressed as state-owned `after` timers in `FlowIR`. At runtime, emitted SwiftUI runs `.task(id: machine)` with structured `Task.sleep(for: .milliseconds(...))` and guards `activeModal == nil`, `path.isEmpty`, and `case .<state> = phase` inside `FlowMachine.timeout_<state>()`, so any navigation, modal presentation, or tab switch cancels the sleep cleanly and clears `activeTicket`. In compiled `.stebe` journeys (`timeout <state>;`) and 500-step differential bisimulation, `timeout_<state>()` replays synchronously in 0 ms.
3. **Tier 3: Ephemeral Presentation Motion (`motion` tokens).** Purely declarative spring and timing tokens with mandatory Reduce Motion fallbacks and zero completion callbacks. Visual interpolation (`motion` transitions, interactive drag offsets, and non-interactive departure flights) reacts strictly as a pure function of Tier 1 and Tier 2 state changes. Removing every animation or enabling Reduce Motion leaves every domain invariant and every state transition mathematically identical.

Imperative lifecycle and callback modifiers (`.onAppear`, `.onDisappear`, `.onChange`, `.task`, `.gesture`, `.onReceive`, `.onTapGesture`) are rejected statically in `.stebe` views (`E_IMPERATIVE_MODIFIER`), closing the back door that lets agents smuggle state mutations into presentation callbacks.

## 4. Agent-First Language Design (Armin Ronacher's Principles)

Stebe's ergonomics build directly on the lessons Armin Ronacher laid out in *A Language For Agents* (9 February 2026) and *A Language For Nobody* (13 December 2026) on `lucumr.pocoo.org`:

- **Why a dedicated iOS UI language makes sense now:** Ronacher specifically noted that Swift and Apple's Xcode/SourceKit toolchain remain hard for coding agents despite abundant training data, and that as coding costs fall, small, focused languages with familiar syntax and strong compiler guardrails outperform loose ecosystems.
- **Zero LSP split:** Agents navigate repositories with `rg`, file reads, and unified diffs rather than a live language server. Stebe makes types, design tokens, store contracts, and flow states explicit in source, and emits a flat greppable `app.sig` index alongside `stebe map` and `stebe impact` so every symbol and caller is one command away.
- **Braces over significant whitespace:** Explicit `{ ... }` blocks and trailing commas prevent indentation drift during surgical line edits and keep diffs minimal.
- **Explicit capability context (`needs` / `provide`):** Directly reflects Ronacher's explicit dependency-passing model so missing services surface as clear compile-time errors and tests never flake on ambient clocks or filesystems.
- **Typed failures (`fails { ... }`):** Agents write defensive, silent catch-and-swallow handlers around untyped exceptions. Making failure cases part of every `request` signature forces explicit, checked `on fail` recovery states.
- **Zero hidden magic and one honest verdict:** No macros, no barrel re-exports, no import aliases, and zero import cycles. `stebe check` runs the exact static prefix of `stebe build` including `swiftc -typecheck` (so broken Swift expressions never report `OK`), and `stebe build` runs the full compile, journey, bisimulation, render, and optical gate.
- **Neutralising *A Language For Nobody*:** Ronacher cautioned that adopting a niche language risks getting stranded in a small ecosystem. Stebe eliminates that lock-in by compiling to clean, zero-runtime native SwiftUI that any Swift engineer can maintain directly in Xcode.

## 5. Anomaly's Blood Influences and Why the Compiler Is Written in Blood

Stebe owes major language-design debt to **Anomaly / Kit Langton's Blood** (`https://github.com/anomalyco/blood`, `https://blood-lang.org`), and Stebe's own compiler (`lang/src/`) is written in Blood.

### What Stebe Inherited from Anomaly's Blood

- **Compile-time capability services (`needs` / `provide`):** Blood resolves service dependencies statically at compile time, inspiring Stebe's `service`, `store ... needs { ... }`, `provide live`, and named `provide preview` worlds.
- **Typed failure rows (`fails { ... }`):** Blood's explicit `fails` clauses and exhaustive error handling directly shaped Stebe's `request ... fails { ... }` (`E_UNHANDLED_FAILURE`, `E_UNREACHABLE_FAILURE`, `E_STORE_REQUEST_MISMATCH`).
- **Verification-first culture:** Blood treats fast static checking, ownership safety without unsafe escape hatches, and built-in property and state-machine verification as core language features rather than optional add-on tools.

### Why Stebe's Compiler Is Written in Blood

Stebe's compiler spans **50** Blood modules and **12,750** lines (maximum 350 lines per module, every module capped at 350 lines):

- **Sub-second incremental compiler checks:** Blood's content-addressed query engine checks edits in roughly 0.2 seconds, keeping compiler iteration fast for both humans and coding agents.
- **Compile-time ownership without lifetime churn or GC:** Compilers manipulate ASTs, graphs, and symbol tables heavily. Blood checks ownership at compile time without requiring manual lifetime annotations or pausing for garbage collection.
- **Effect-isolated compiler passes:** Every pass declares its exact I/O and failure surface (`needs { std.sys.Fs }`, `fails { Problem }`), keeping parsing, type checking, `FlowIR` lowering, model checking, and Swift emission pure and directly unit-testable.
- **Zero shipping risk:** Blood runs strictly at build time on the developer's Mac. The user's iOS binary contains only standard Swift compiled by Apple's `swiftc` and verified by store contract checks, compiled journeys, and native renders.

### Where Stebe Goes Further for Native UI

Stebe extends those ideas specifically for graphical user interfaces:
- A single typed `FlowIR` shared across model checking, storyboard planning, graph emission, and Swift code generation.
- A built-in `< 5 ms` exhaustive product-state model checker proving UI safety and liveness properties on every check.
- Multi-world native Apple rendering paired with a hard-gating 10-check optical geometry and alignment auditor (`E_OPTICAL_REDLINE`).

## 6. Syntax Choices and Rationale

Every syntactic rule in Stebe exists to make code unambiguous for both humans reading diffs and coding agents editing individual lines:

- **Explicit `;` statement termination:** Explicit beats implicit. Newline-sensitive grammars let line wrapping or multi-line edits silently split expressions or detach chained modifiers. Requiring `;` on non-block statements (`E_MISSING_SEMICOLON`) makes statement boundaries exact.
- **Clean `{ ... }` block termination without `};`:** Blocks end at `}` (`E_UNEXPECTED_SEMICOLON`), so modifier chains attach directly to containers and close cleanly with one `;` at the end of the chain.
- **Trailing commas everywhere:** Multi-line argument and parameter lists keep trailing commas so adding or reordering a field touches one line in git diffs.
- **Private-by-default visibility:** Symbols stay module-private unless marked `export` (`E_PRIVATE_SYMBOL`), and exported names must be descriptive (`>= 4` characters, `E_TERSE_NAME`).
- **Hard module size caps (`E_MODULE_SIZE`):** UI modules (`component`, `sheet`, `flow`, `variant`, `app`) are capped at **180 lines**; data modules (`tokens`, `palette`, `role`, `copy`, `service`, `store`, `sample`) are capped at **300 lines**. Every module fits cleanly in one read without context truncation, while `E_SHALLOW_WRAPPER` stops agents from splitting files into trivial pass-through wrappers.
- **Acyclic module graph (`E_IMPORT_CYCLE`):** Imports form a strict DAG with no aliases, no barrel re-exports, and no macros.
- **One canonical formatter (`stebe fmt`):** Four-space indentation, explicit semicolons, and idempotent output (`stebe fmt --check` in CI) eliminate style drift.
- **Source-mapped Swift diagnostics (`#sourceLocation`):** Emitted Swift views, `FlowMachines.swift`, and `StebeStore_*` protocols carry `#sourceLocation(file:line:)` directives so any `swiftc` type error points straight back to the originating `.stebe` file and line.

## 7. Formal Verification and Proof Table

Stebe separates what is mathematically **proved at compile time**, what is **verified by differential bisimulation and deterministic execution**, and what is **observed optically on real Apple frames**.

| Assurance tier | Mechanism | Concrete guarantees | Enforcing checks |
|---|---|---|---|
| **Proved statically (compile time)** | Blood static checker + Go boundary guard (`swiftc -emit-imported-modules`) + `< 5 ms` exhaustive `FlowIR` BFS & liveness model checker + `swiftc -typecheck` | Exhaustive product-state proof over `(phase, nav_stack, active_modal, pending_request)` up to 4,096 states with loud overflow failure: modal exclusivity, modal dismissibility, deadlock freedom, acyclic push stacks (unless `recursive route`), non-reentrant requests, state-owned `after` timer liveness, stale-ticket invalidation on every transition; declarative `motion` tokens with mandatory Reduce Motion fallbacks; `protoc` enum exhaustiveness on palettes; `.textproto` primary-key uniqueness and foreign-key integrity; `StebeStore_*` protocol conformance and Swift 6 typed throws; strict domain-store and `Adapters/` import allowlists and ambient-effect ban; WCAG 2.1 Light/Dark contrast, 44pt hit targets, type ranks, Apple iOS 27 HIG rules, wired actions/requests, and required slot preservation. | 117 Blood codes + 6 Go codes (`E_MODAL_COLLISION`, `E_MODAL_TRAP`, `E_DEADLOCK_STATE`, `E_NAV_CYCLE`, `E_REQUEST_REENTRANT`, `E_STATE_SPACE_LIMIT`, `E_MOTION_MISSING_REDUCED`, `E_AFTER_DURATION`, `E_AFTER_TARGET`, `E_PALETTE_INCOMPLETE`, `E_DANGLING_REF`, `E_DISALLOWED_IMPORT`, `E_AMBIENT_SIDE_EFFECT`, `E_ADAPTER_EXTENSION`, `E_UIKIT_ESCAPE`, etc.) |
| **Verified by differential bisimulation & deterministic execution** | Compiled `.stebe` `StebeJourneyRunner` (`#if STEBE_JOURNEY_TEST`) + pure-Swift store contract checks (`stebe build`) | 500-step deterministic differential bisimulation per flow stepping the `FlowIR` reference semantics lockstep against the compiled Swift `<Flow>Machine` (verifying every action, route push/pop, modal open/dismiss, alert button, and request start/finish arm); compiled execution of every declared `.stebe` `journey` against real stores and deterministic preview worlds; mandatory verification gate rejecting unverified apps. | `E_MISSING_VERIFICATION`, `precondition` bisimulation assertions, store contract assertions, `stebe compare` exit code `3` |
| **Observed optically on real Apple frames** | Direct-mount native Apple rendering across every declared preview world + hard-gating `optical_redline` (`stebe build`) | Native iOS 27 rendering of every declared state, route, sheet, alert, and dialog across every preview world (`preview`, `empty`, etc.), audited against foreground element bounding boxes (`element_boxes.pb`) for 5 hard errors (`TEXT_TRUNCATED`, `SMALL_HIT_TARGET`, `WRAPPED_BADGE`, `TEXT_OVERLAP`, `BAR_OVERLAP`) and 5 alignment rail warnings (`EXCESSIVE_RAILS`, `RAIL_DRIFT`, `ICON_OFF_FIRST_LINE`, `ICON_TEXT_MISALIGNED`, `DIVIDER_OFF_RAIL`). | `E_OPTICAL_REDLINE` (non-zero build failure on any optical error) |

**Trusted Computing Base (TCB):** Apple's `swiftc`, SwiftUI, Foundation, `protoc`, and the Blood compiler remain in the TCB. Stebe focuses its verification budget where coding agents actually fail: structural UI invariants, state-machine soundness, store/UI boundary integrity, deterministic replay, and rendered Apple geometry. Over time, Stebe continues moving guarantees left from Observed and Verified into Proved.

## 8. Failure Classes Eliminated Automatically (vs Raw SwiftUI)

Raw SwiftUI assumes a human working interactively in Xcode with SourceKit autocomplete, Canvas previews, and manual Simulator testing. In an agent-driven workflow, raw SwiftUI allows dead buttons, tangled views and business logic, stale APIs, modal collisions, ambient singletons, contrast bugs, and clipped layouts to compile cleanly. Stebe turns those failure classes into immediate compiler and build errors:

| Language mechanism in Stebe | Emitted native SwiftUI / Swift | Failure class prevented vs raw SwiftUI | Enforcing codes |
|---|---|---|---|
| **Unified `FlowIR` + `< 5 ms` model checker** | Pure-Foundation `<Flow>Machine` with single `ActiveModal?` and `UInt64` ticket fencing on every transition | Competing modal sheets/alerts, undismissable sheets, deadlocked loading/error states, accidental infinite navigation loops, re-entrant requests, stale async replies overwriting newer screens | `E_MODAL_COLLISION`, `E_MODAL_TRAP`, `E_DEADLOCK_STATE`, `E_NAV_CYCLE`, `E_REQUEST_REENTRANT`, `E_STATE_SPACE_LIMIT`, `E_UNREACHABLE_STATE` |
| **Checked actions, events & requests** | Wired SwiftUI controls + `NavigationStack(path:)` + Swift 6 `async throws(<Req>Error)` | Empty button closures, unwired actions or requests, cross-state illegal buttons, UI buttons firing system events, unhandled network/disk failure branches | `E_UNWIRED_ACTION`, `E_UNWIRED_REQUEST`, `E_DEAD_BUTTON`, `E_ILLEGAL_ACTION`, `E_UNHANDLED_FAILURE`, `E_UNREACHABLE_FAILURE`, `E_JOURNEY_TAP_EVENT` |
| **Typed `store` contracts + 3-zone Swift boundary** | `@MainActor protocol StebeStore_<Name>` + pure Foundation/Observation stores + isolated `Adapters/` | Agents importing `SwiftUI`/`UIKit` in stores, calling `Date()`/`UUID()`/`FileManager.default` in pure logic, drifting store signatures, or extending stores from adapters | `E_SWIFTUI_ESCAPE`, `E_UIKIT_ESCAPE`, `E_DISALLOWED_IMPORT`, `E_AMBIENT_SIDE_EFFECT`, `E_ADAPTER_EXTENSION`, `E_UNKNOWN_STORE_MEMBER`, `E_STORE_REQUEST_MISMATCH` |
| **Declarative view allowlist** | Pure declarative SwiftUI views | Agents sneaking side effects into `.onAppear`/`.task`/`.onChange`, inventing unsupported modifiers, or bypassing design checks with `raw(...)` | `E_IMPERATIVE_MODIFIER`, `E_UNKNOWN_MODIFIER`, `E_RAW_ESCAPE_REMOVED`, `E_NATIVE_VIEW_REMOVED` |
| **`.proto` schemas + `.textproto` worlds + `palette`** | Standalone `Codable`/`Sendable` Swift structs + exhaustive palette helpers | Incomplete enum colour maps, unknown enum cases, duplicate IDs or dangling foreign keys in fixtures, missing preview worlds | `E_PALETTE_INCOMPLETE`, `E_PALETTE_UNKNOWN_CASE`, `E_DUP_ENTITY_ID`, `E_DANGLING_REF`, `E_MISSING_PREVIEW_WORLD`, `E_MISSING_PROVIDER` |
| **Tokens, WCAG contrast, roles & copy decks** | Semantic colours, Dynamic Type styles, `LocalizedStringResource` | Raw hex/font/spacing/string literals, failing Dark Mode contrast, sub-44pt buttons, inverted type hierarchy, broken concentric radii | `E_RAW_COLOR`, `E_RAW_FONT`, `E_RAW_SPACING`, `E_RAW_COPY`, `E_CONTRAST`, `E_HIT_TARGET`, `E_TYPE_HIERARCHY`, `E_HIERARCHY_OVERRIDE`, `E_CONCENTRIC_RADIUS` |
| **Shift-left Apple HIG & iOS 27 guardrails** | Modern iOS 27 SwiftUI (`NavigationStack`, Liquid Glass toolbars, unary `List` rows, trailing-closure overlays) | Training-data lag (`NavigationView`, `.foregroundColor`, `.cornerRadius`, `.tabItem`), styled toolbar buttons, duplicate sheet CTAs, fake back chevrons, SDK 27 `@ContentBuilder` traps | `E_SOFT_DEPRECATED`, `E_TOOLBAR_ROLE`, `E_DUPLICATE_SHEET_CTA`, `E_FAKE_BACK_CHROME`, `E_MULTI_LIST_ROW`, `E_SINGLE_CHILD_GROUP`, `E_CONTENT_BUILDER_OVERLOAD`, `E_MONOSPACE_PROSE` |
| **Required component `slot`s + `stebe compare`** | Verified view compositions across variants; exit `3` on regression | Redesign variants dropping mandatory controls, hiding them in menus, weakening headline roles, or silently rewiring a button action | `E_MISSING_SLOT`, `E_DROPPED_SLOT`, `E_DEMOTED_SLOT`, `E_MISSING_VARIANT_STATE`, `stebe compare` exit `3` |
| **Compiled journeys, bisimulation & optical gate** | `StebeJourneyRunner.swift` + multi-world native PNGs + `layout.txt`/`layout.png` | Untested apps, codegen drift between model checker and Swift state machine, clipped text, overlapping labels, or sub-44pt rendered buttons | `E_MISSING_VERIFICATION`, `E_OPTICAL_REDLINE` |

## 9. Deliberate UIKit Boundary and Roadmap

Stebe intentionally excludes `UIKit` (along with `AppKit` and `WatchKit`) from both `.stebe` modules and hand-written Swift files today (`E_UIKIT_ESCAPE`). Imperative, mutable `UIViewController` hierarchies and delegate callbacks act like `unsafe` for UI side effects: they can mutate navigation stacks, present competing modals, and bypass declarative state guarantees outside `FlowIR`.

Planned capabilities that build on top of this verified core are tracked in [docs/BACKLOG.md](BACKLOG.md):
- **Safe capability-gated UIKit leaf interop:** Revisit `UIKit` strictly behind a narrow, auditable leaf surface (immutable typed inputs in, typed events out, zero direct store or flow mutation, mandatory storyboard preview, explicit listing in `app.sig` and `stebe compare`) when an app genuinely needs OS capabilities SwiftUI cannot express.
- **Accessibility Golden Path (Levels 1, 2, and 3):** Tiered accessibility enforcement, native large Dynamic Type rendering (AX1 to AX5) inside the storyboard viewer, progressive accessibility-tree linting, and mandatory Reduce Motion verification.
- **Single resident headless Simulator renderer & incremental builds:** One fast resident iOS Simulator daemon plus content-addressed incremental compilation and rendering once core compiler soundness settles.

## 10. Measured Numbers in This Repository

All metrics below are verified directly against HEAD via [lang/verify.sh](../lang/verify.sh):

- **Compiler:** **50** Blood modules in `lang/src/`, **12,750** lines total (max 350 lines, every module `<= 350`).
- **Diagnostics:** **124** distinct `E_*` codes (**117** Blood compiler + **6** Go boundary/verification guards + `E_OPTICAL_REDLINE` backed by **10** optical layout checks).
- **Automated tests:** **35** Blood compiler tests + **22** Go integration, guard, and CLI tests + per-app compiled `.stebe` journeys, 500-step `FlowIR` differential bisimulation suites, and store contract checks.
- **Apple Reminders (`lang/examples/apple_reminders`):** 15 `.stebe` modules (1,570 lines), 72-line `.proto`, 605-line pure-Foundation store + 45-line `Adapters/LiveAdapters.swift`, **0** `import SwiftUI` lines, 14 screens rendered across 2 preview worlds (`preview` + `empty`) = **28** native frames, 6 compiled `.stebe` journeys + 500-step bisimulation, **`0 errors, 0 warnings`** optical audit.
- **Point-Free SyncUps (`lang/examples/syncups`):** 13 `.stebe` modules (938 lines), 52-line `.proto`, 326-line pure-Foundation store + 51-line `Adapters/LiveAdapters.swift`, **0** `import SwiftUI` lines, 14 screens (**14** default frames; **28** Light & Dark frames with `STEBE_STORYBOARD_APPEARANCES=light,dark`), 9 compiled `.stebe` journeys + 500-step bisimulation, **`0 errors, 0 warnings`** optical audit.
- **Flighty (`lang/examples/flighty`):** 15 `.stebe` modules (1,986 lines), 85-line `.proto`, 939-line pure-Foundation store + 45-line `Adapters/LiveAdapters.swift`, **0** `import SwiftUI` lines, 3 tabs + 3 flows + 16 screens, 5 compiled `.stebe` journeys + 3 x 500-step bisimulation suites, **16** native OLED Dark frames, **`0 errors, 0 warnings`** optical audit.
