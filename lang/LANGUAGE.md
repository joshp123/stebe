# Stebe UI Language Reference

Stebe is a compiled UI language for native iOS 27 SwiftUI applications. `.stebe` modules own views, layouts, design tokens, tokenised palettes, copy decks, Apple HIG guardrails, typed `store` contracts, `FlowIR` navigation and modal state machines, async ticket fencing, and typed failure handling. Pure domain stores stay in Foundation/Observation Swift behind declared `.proto` records, `service` protocols, and `store` contracts, while live OS and persistence adapters live in `Adapters/` (`E_SWIFTUI_ESCAPE`, `E_UIKIT_ESCAPE`, `E_DISALLOWED_IMPORT`, `E_AMBIENT_SIDE_EFFECT`, `E_ADAPTER_EXTENSION`).

## 1. Syntax Discipline & Canonical Formatting

- **Explicit semicolons (`;`):** Every non-block statement ends with `;` (`module`, `import`, `import proto`, `sample`, `color`, `pair`, `type`, `space`, `radius`, `hitTarget`, `icon`, `case`, `role` and `alert` properties, `copy` entries, `slot` in `requires`, `local`, `state`/`terminal state`/`route`/`recursive route`, `action`/`event` body transitions, `on`/`on fail`, `button`, `service` methods, `store` members, `model`, `appearance`, `root`, `tab`, `sheet`, `seed`, `provide` bindings, `journey` steps, and leaf/call-terminated view expressions including modifier chains ending in `)`).
- **Clean block termination:** Block constructs (`{ ... }`) end at `}` with zero `};` noise (`E_UNEXPECTED_SEMICOLON`). Never place `;` between `}` and a chained `.modifier(...)`. If a block construct is followed by a modifier chain ending in `)`, terminate the chain with `;`:
  ```stebe
  VStack(spacing: space.gutter) {
      ProgressView();
      Text(SyncCopy.loadingLabel).role(rowSecondary);
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(color.ground);
  ```
- **Trailing commas & formatting:** Multi-line parameter and argument lists use trailing commas. Run `stebe fmt <dir>` to format canonically (4-space indent, explicit `;`, idempotent) or `stebe fmt --check <dir>` in CI. Missing semicolons fail with `E_MISSING_SEMICOLON`.
- **Module discipline:** UI modules (`component`, `sheet`, `flow`, `variant`, `app`) max 180 lines; data modules (`tokens`, `palette`, `role`, `copy`, `service`, `store`, `sample`) max 300 lines (`E_MODULE_SIZE`). Private by default (`E_PRIVATE_SYMBOL`); exported symbols require descriptive names (`>= 4` chars, `E_TERSE_NAME`); no import cycles (`E_IMPORT_CYCLE`).

## 2. Protobuf Records, Samples & Exhaustive Palettes

- **Protobuf schemas & samples:** Declare domain records and enums in `.proto` files and canonical fixture records in `.textproto` files (legacy `schema` and `world` declarations are rejected with `E_OLD_SYNTAX`):
  ```stebe
  module SchemaAndWorld;
  import proto "syncups.proto";

  export sample defaultSyncUps: SyncUpsCatalog from "default_syncups.textproto";
  ```
  Stebe validates every `.textproto` sample fixture for primary-key uniqueness (`E_DUP_ENTITY_ID`) and `*_id` foreign-key integrity (`E_DANGLING_REF`).
- **Tokenised palettes (`palette <Name> for <Enum>`):** Maps a Protobuf enum exhaustively to WCAG-checked Light/Dark `fill` and `ink` hex pairs plus a display `label`. Missing enum cases fail with `E_PALETTE_INCOMPLETE`; unknown cases fail with `E_PALETTE_UNKNOWN_CASE`. Emits exhaustive Swift helpers (`.paletteFill`, `.paletteInk`, `.paletteLabel`, and `.selectableCases` excluding `default case`):
  ```stebe
  export palette SyncUpPalette for SyncUpTheme {
      default case unspecified fill #EE80D1 ink #000000 label "Bubblegum";
      case appOrange fill #FF8B42 ink #000000 label "Orange";
  }
  ```

## 3. Tokens, Roles & Copy Decks

- **Semantic & custom colours:** `color ink system.primary;`, `color ground system.groupedBackground;`, `color accent system.tint;`, or custom pairs `color cockpit #0B0F17 #000000;` verified with `pair fg on bg;` (WCAG 2.1 Light & Dark: 4.5:1 body, 3.0:1 large/UI via `E_CONTRAST`).
- **Typography, spacing & icons:** Apple Dynamic Type styles (`type cardHead .headline rank 3;`, `type bodyRow .body rank 2;`) or explicit point sizes; `space`, `radius`, `hitTarget` (`>= 44` pt via `E_HIT_TARGET`), and SF Symbol `icon add "plus";`.
- **Roles:** Composable visual styles (`type:`, optional `color:`, `fill:`, `border:`, `minHit:`, `radius:`, `padH:`, `padV:`, `shape:`, `buttonStyle:`, `align:`, `fullWidth: true;`, `uppercase: true;`, `tabular: true;`, `strikethrough: true;`, `lineLimit: N;`).
- **Copy decks:** `export copy SyncCopy { listTitle = "Daily Sync-ups"; }` emits `LocalizedStringResource` constants.

## 4. First-Class Controls, Shapes, Bindings & Declarative Modifiers

Legacy `native view`, `native component`, and silent `raw(...)` escape hatches are removed (`E_NATIVE_VIEW_REMOVED`, `E_RAW_ESCAPE_REMOVED`). Standard iOS controls and shapes are built into Stebe:
- **Controls:** `Button`, `NavigationLink`, `TextField`, `Toggle`, `Slider` (auto-bridged for integer bindings), `Picker` + `.tag(...)` + `.pickerStyle(...)`, `DatePicker`, `ProgressView` (clamped), `Label`, `Icon`, `ContentUnavailableView` (multi-trailing closures), `List`, `Form`, `Section`, `ScrollView`, `Menu`, `.searchable(...)`, `.swipeActions(...)`, `.contextMenu { ... }`, `.toolbar { ToolbarItem(...) { ... } }`.
- **Shapes:** `Circle()`, `Capsule()`, `RoundedRectangle(...)`, `SegmentedRing(completed:, total:, lineWidth:, trackColor:, progressColor:)`.
- **Bindings & local state:** Component/sheet parameters accept `binding(T)` and `effect(T)`; `local edited: SyncUp = draft;` emits safe `init`-seeded `@State`; `ForEach($syncUp.attendees) { $attendee in ... }.onDelete(perform: ...);` supports editable lists.
- **Declarative modifier allowlist:** Only allowlisted declarative SwiftUI modifiers are permitted (`E_UNKNOWN_MODIFIER`). Imperative lifecycle and callback modifiers (`.onAppear`, `.onDisappear`, `.onChange`, `.task`, `.gesture`, `.onTapGesture`, `.onReceive`, `.onSubmit`, etc.) are rejected statically (`E_IMPERATIVE_MODIFIER`).

## 5. Flows, `FlowIR` Model Checking, Navigation & Typed Failures

Every `flow` lowers into typed `FlowIR` and runs Stebe's `< 5 ms` exhaustive product-state model checker over `(phase, nav_stack, active_modal, pending_request)`:
- **Navigation, states & annotations:** `navigation: stack` emits `NavigationStack(path:)`. Declare root `state` phases (or `terminal state <name>;` when a state is intentionally terminal) and pushed `route` destinations (or `recursive route <name>;` when unbounded drill-down is intended), with `sample: <expr>` on parameterised states, routes, alerts, and actions for deterministic storyboard rendering.
- **Actions, events & presentations:** `action` (UI-triggered, checked by `E_UNWIRED_ACTION`) and `event` (external/system-triggered, supporting `whenIdle` to suppress modal presentation while another modal is active) transition via `become`, `push`, `pop`, `popToRoot`, `present Sheet(...)`, `present alert <name>`, or `present dialog <name>`, optionally prefixing `emit <effect>,`.
- **Async requests & exhaustive `fails`:**
  ```stebe
  request reloadSyncUps from list, listLoadError -> loadingSyncUps fails { failed } {
      on .loaded -> become list;
      on fail .failed -> become listLoadError;
  }
  ```
  Every request must be wired in every declared `from` state (`E_UNWIRED_REQUEST`), cannot list its own pending state in `from` (`E_REQUEST_REENTRANT`), must handle every `fails { ... }` case (`E_UNHANDLED_FAILURE`, `E_UNREACHABLE_FAILURE`), and invalidates `activeTicket` on every navigation, modal, or tab change.
- **Declarative `motion` tokens & auto-cancelling `after` timers (3-tier non-interference):**
  ```stebe
  export motion cardSpring spring(response: 0.35, damping: 0.82) reduced: fade(0.18);
  export motion quickSnap snappy(0.25) reduced: instant;
  ```
  Every `motion` token requires an explicit `reduced:` fallback (`E_MOTION_MISSING_REDUCED`, `E_MOTION_INVALID`), emits `StebeMotion.<name>(reduceMotion: Bool) -> Animation?` with zero completion closures, and attaches to flow actions via `with motion.<name>` (`E_UNKNOWN_MOTION`). State-owned timers (`state savedBanner after 1200ms -> become overview;`) validate positive durations (`E_AFTER_DURATION`) and root state targets (`E_AFTER_TARGET`), are verified inside `FlowIR`, cancel automatically on exit/navigation/tab switch, and can be stepped in journeys with `timeout <state>;`.
- **Model-checked flow invariants:** `E_MODAL_COLLISION` (no competing modals), `E_MODAL_TRAP` (every modal is dismissible), `E_DEADLOCK_STATE` (every non-terminal state reaches live root), `E_NAV_CYCLE` (no accidental push cycles unless `recursive route`), `E_REQUEST_REENTRANT`, and `E_STATE_SPACE_LIMIT` (4,096-state bound).

## 6. Typed `store` Contracts, Effect Services & Named Preview Worlds

- **Effect services (`export service`):** Declare external capabilities as `Sendable` Swift protocols:
  ```stebe
  export service Clock {
      nowIso() -> String;
  }
  ```
- **Store contracts (`export store`):** Declare the store's public `query`, `command`, and `request ... fails { ... }` surface:
  ```stebe
  export store RemindersStore needs { Clock, Persistence } {
      query lists: [ReminderList];
      query list(id: String) -> ReminderList?;
      command toggleComplete(id: String);
      request reloadReminders() fails { failed };
  }
  ```
  Stebe validates emitted commands (`E_UNKNOWN_STORE_MEMBER`) and request failure alignment (`E_STORE_REQUEST_MISMATCH`), and emits `@MainActor protocol StebeStore_<Name>` + `extension <Name>: StebeStore_<Name> {}` plus Swift 6 typed-throw error enums (`ReloadRemindersError`) checked by `swiftc -typecheck`.
- **Named preview worlds (`provide live`, `provide preview`, `provide preview "<name>"`):** Bind `seed:` samples and service providers in `app`. Every app must declare at least one `provide preview` world (`E_MISSING_PREVIEW_WORLD`), and every required service in `needs { ... }` must be bound in `provide live` and every `provide preview` world (`E_MISSING_PROVIDER`):
  ```stebe
  provide live { seed: defaultReminders; Clock.Live; Persistence.File; }
  provide preview { seed: defaultReminders; Clock.Fixed("2026-12-25T09:41:00Z"); Persistence.InMemory; }
  provide preview "empty" { Clock.Fixed("2026-12-25T09:41:00Z"); Persistence.InMemory; }
  ```
- **Compiled journeys & bisimulation:** Declare `journey <name> [from <tab>] using <world> { ... }` blocks inside `app`. `stebe build` compiles them into `StebeJourneyRunner.swift` alongside 500-step `FlowIR` differential bisimulation per flow and requires at least one compiled journey or `Tests/` store contract test (`E_MISSING_VERIFICATION`).
- **Isolated `Adapters/`:** Pure domain stores (`*Store.swift`) may only import `Foundation`/`Observation` and cannot call ambient OS APIs (`E_DISALLOWED_IMPORT`, `E_AMBIENT_SIDE_EFFECT`). Live service implementations (`LiveClock`, `FilePersistence`, etc.) live in `Adapters/*.swift` without `extension` blocks (`E_ADAPTER_EXTENSION`) or UI imports (`E_SWIFTUI_ESCAPE`, `E_UIKIT_ESCAPE`).

## 7. Shift-Left Apple HIG Guardrails (`stebe check`)

- `E_SOFT_DEPRECATED`: rejects `.cornerRadius`, `.foregroundColor`, `.accentColor`, `NavigationView`, `.navigationBarTitle`, `.navigationBarItems`, `.navigationBarHidden`, `.tabItem`, `.statusBarHidden`, `.toolbarBackground`.
- `E_TOOLBAR_ROLE`: rejects `.role(...)` inside `.toolbar` / `ToolbarItem`.
- `E_SINGLE_CHILD_GROUP`: rejects `Group` wrapping a single view.
- `E_MULTI_LIST_ROW`: rejects multi-view rows or bare `when` without `else` inside `List` `ForEach`.
- `E_CONTENT_BUILDER_OVERLOAD`: requires trailing-closure `.overlay { ... }` / `.background { ... }` for view constructors.
- `E_FAKE_BACK_CHROME`: rejects hand-rolled back chevron buttons inside `navigation: stack` flows.
- `E_DUPLICATE_SHEET_CTA`: structurally rejects sheets that pair a `.confirmationAction` toolbar button with a body button styled with `.buttonStyle(.borderedProminent)` or a filled `fullWidth: true` role.
- `E_MONOSPACE_PROSE`: rejects full `monospaced` font family on low-rank prose (`rank <= 2`); use `tabular: true` or mark `custom`.

## 8. CLI Commands

- `stebe fmt <dir> [--check]`: format `.stebe` files canonically (or verify formatting in CI).
- `stebe check <dir>`: run the strict fast prefix of `stebe build` (compiler-backed Swift boundary allowlist, all 117 Blood static & `< 5 ms` `FlowIR` checks, and `swiftc -typecheck` with `#sourceLocation` mapping back to `.stebe`).
- `stebe sig <dir>`: print the flat greppable symbol signature index (`app.sig`).
- `stebe map <dir>` / `stebe impact <dir> <symbol>`: print the compiled screen/control map or symbol blast radius.
- `stebe compare <baseDir> <candidateDir>`: structural regression gate (exits 3 on weakened roles or broken/removed wired controls).
- `stebe build <dir> [--out <outDir>] [--no-render] [--allow-unverified]`: compile SwiftUI modules, run compiled journeys + 500-step `FlowIR` bisimulation + store contract tests (`E_MISSING_VERIFICATION`), build clean `<Product>.app`, render multi-world native iOS 27 storyboard PNGs, run hard-gating optical layout audit (`E_OPTICAL_REDLINE`, `layout.txt` + `layout.png`), and emit `app_graph.pb`, `map.txt`, and `app.sig`.
- `stebe serve <dir>`: serve the live spatial storyboard viewer from `app_graph.pb`.
