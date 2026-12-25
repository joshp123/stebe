# Stebe Architecture

Stebe is a compiled UI language and deterministic storyboard compiler for native iOS SwiftUI applications. Its compiler produces the runnable native app, its typed screen and control graph, its agent-readable maps, and its rendered native storyboards from one single source of truth.

## Scope and Explicit Non-Goals

- **Stebe owns the UI layer.** Views, layouts, design tokens, copy decks, Apple HIG guardrails, navigation structure, sheets, alerts, loading/error phases, and async cancellation live in `.stebe`.
- **Stebe is not a general-purpose application-logic language.** Persistence, domain calculations, recurrence rules, sorting, search indexing, networking, and Apple framework integrations stay outside `.stebe` behind typed contracts.
- **Stebe never fights Apple's native memory or rendering optimisations.** Generated SwiftUI relies directly on `@Observable` per-property invalidation, `List` / `LazyVGrid` virtualisation, `NavigationStack(path:)`, SDK 27 Liquid Glass toolbars, `AsyncImage` HTTP caching, and native storage APIs.

## The UI / Backend Boundary

### 1. Pure Stebe UI (Zero Hand-Written SwiftUI)
- Hand-written `.swift` files inside a Stebe project cannot import `SwiftUI` or declare `: View` types (`E_SWIFTUI_ESCAPE`). Every standard iOS control, shape, and tokenised palette is a first-class Stebe primitive.
- Stebe owns **structural UI state**: active tab, `NavigationStack` route path, presented sheet and its initial seed draft, active alert or confirmation dialog, loading/error phases, and `UInt64` async ticket fencing.
- Native SwiftUI keeps **ephemeral interaction mechanics**: scroll offset, `@FocusState`, CJK/IME text composition, spring animations, and live uncommitted form edits before confirmation.

### 2. Protobuf Record & Intent Contracts over Fine-Grained `@Observable` Stores
- Domain entities (for example `Reminder`, `ReminderList`, `SyncUp`, `Meeting`) and typed intents/requests live in real `.proto` schemas compiled by `protoc`.
- Rather than copying one monolithic whole-app snapshot on every tap or keystroke, views read fine-grained, screen-scoped queries from a typed `@Observable` store protocol.
- Instant local mutations (`toggleComplete`, `updateSyncUp`, `createReminder`) are synchronous protocol calls. Real I/O (`reload`, `transcribeSpeech`, network sync) are `async` calls with explicit typed failure cases (`fails { ... }`) wired to exhaustive UI error states.

### 3. Explicit Effect Substitution (`needs` / `provide`) and Replay Checks
- External capabilities (`Clock`, `Persistence`, `Ids`, `Speech`, `Network`) are declared as explicit services.
- Production apps wire live implementations (`Clock.Live`, `Persistence.File`, native storage).
- Storyboards and compile-time contract checks substitute deterministic implementations (`Clock.Fixed`, `Persistence.InMemory`) seeded from one canonical `.textproto` of raw domain records (never hardcoded derived counts).
- Replaying typed intent sequences against the real store during `stebe build` deterministically verifies that actions mutate real records and update derived views/counts without silent no-ops.

## Single-Command Build Pipeline (`stebe build`)

One `stebe build <appDir>` command builds every artifact from the same checked AST:

1. **Compile (`.stebe` + `.proto` + `.textproto`):** Produces clean SwiftUI modules (`swift/*.swift`), `Application.swift`, `app_graph.pb` (Protobuf `CompiledApplicationGraph`), `map.txt` (human and agent map), `app.sig` (flat greppable signature index), and an export-only `#if STEBE_EXPORT_HOST` storyboard harness.
2. **Build native runnable app (`<Product>.app`):** Compiles the clean SwiftUI sources without `STEBE_EXPORT_HOST` so zero preview or inspection code ships in the app binary.
3. **Direct-mount native storyboard capture:** Runs the compiler-emitted storyboard harness on Apple's headless Mac Catalyst host to capture native iOS 27 PNG frames and foreground-only `element_boxes.pb` for every declared state, route, sheet, alert, empty, loading, and error screen in seconds (no AST reverse-engineering, no UI tap-crawling, no HTML re-rendering, no headless Chrome).
4. **Optical layout audit:** Runs `optical_redline` against foreground-only element boxes to produce `layout.txt` and `layout.png` (contact sheet with rails, findings, and unique per-state labels).
5. **Live spatial viewer (`stebe serve`):** Serves the exact compiled graph (`application_screen_graph.pb` translated from `app_graph.pb`), native PNG frames, clickable control hitboxes, and live source-file rebuilds over HTTP/SSE.

## Language Design Principles

- **Explicit over implicit:** Braces `{ ... }`, trailing commas, explicit statement semicolons `;`, and one canonical formatter (`stebe fmt`) so there is one obvious way to format every file.
- **Local reasoning without an LSP:** Package-qualified greppable names, a flat generated `app.sig` index for `rg`, no import aliases, no barrel re-exports, no import cycles, and no macros.
- **Typed failures over hidden exceptions:** Every `async` request declares its failure outcomes and the UI must wire every error path exhaustively.
- **Actionable diagnostics:** Every compiler error carries a stable code and a concrete one-line fix; obsolete syntax forms are rejected cleanly with the replacement spelled out.
