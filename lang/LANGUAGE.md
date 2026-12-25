# Stebe UI Language Reference

Stebe is a compiled UI language for native iOS SwiftUI applications. `.stebe` modules own views, layouts, design tokens, tokenised palettes, copy decks, Apple HIG guardrails, navigation, presentations, async cancellation, and typed failure handling. Domain stores stay in pure Foundation/Observation Swift behind declared `.proto` records and `service` interfaces (`import SwiftUI` and `: View` in hand-written `.swift` files fail with `E_SWIFTUI_ESCAPE`).

## 1. Syntax Discipline & Canonical Formatting

- **Explicit semicolons (`;`):** Every non-block statement ends with `;` (`module`, `import`, `import proto`, `sample`, `color`, `pair`, `type`, `space`, `radius`, `hitTarget`, `icon`, `case`, `role` and `alert` properties, `copy` entries, `slot` in `requires`, `local`, `state`/`route`, `action`/`event` body transitions, `on`/`on fail`, `button`, `service` methods, `model`, `appearance`, `root`, `tab`, `sheet`, `provide` bindings, `journey` steps, and leaf/call-terminated view expressions including modifier chains ending in `)`).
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
- **Module discipline:** UI modules (`component`, `sheet`, `flow`, `variant`, `app`) max 180 lines; data modules (`tokens`, `palette`, `role`, `copy`, `service`, `sample`) max 300 lines. Private by default; exported symbols require descriptive names (`>= 4` chars); no import cycles (`E_IMPORT_CYCLE`).

## 2. Protobuf Records, Samples & Palettes

- **Protobuf schemas & samples:** Declare domain records and enums in `.proto` files and canonical fixture records in `.textproto` files (legacy `schema` and `world` declarations are rejected with `E_OLD_SYNTAX`):
  ```stebe
  module SchemaAndWorld;
  import proto "syncups.proto";

  export sample defaultSyncUps: SyncUpsCatalog from "default_syncups.textproto";
  ```
- **Tokenised palettes (`palette <Name> for <Enum>`):** Maps a Protobuf enum to WCAG-checked Light/Dark `fill` and `ink` hex pairs plus a display `label`. Emits exhaustive Swift helpers (`.paletteFill`, `.paletteInk`, `.paletteLabel`, and `.selectableCases` excluding `default case`):
  ```stebe
  export palette SyncUpPalette for SyncUpTheme {
      default case unspecified fill #EE80D1 ink #000000 label "Bubblegum";
      case appOrange fill #FF8B42 ink #000000 label "Orange";
  }
  ```

## 3. Tokens, Roles & Copy Decks

- **Semantic & custom colours:** `color ink system.primary;`, `color ground system.groupedBackground;`, `color accent system.tint;` (exempt from custom-hex contrast mutation), or custom pairs `color cockpit #0B0F17 #000000;` verified with `pair fg on bg;` (WCAG 2.1 Light & Dark: 4.5:1 body, 3.0:1 large/UI).
- **Typography, spacing & icons:** Apple Dynamic Type styles (`type cardHead .headline rank 3;`, `type bodyRow .body rank 2;`) or explicit point sizes; `space`, `radius`, `hitTarget` (`>= 44` pt), and SF Symbol `icon add "plus";`.
- **Roles:** Composable visual styles (`type:`, optional `color:`, `fill:`, `border:`, `minHit:`, `radius:`, `padH:`, `padV:`, `shape:`, `buttonStyle:`, `align:`, `fullWidth: true;`, `uppercase: true;`, `tabular: true;`, `strikethrough: true;`, `lineLimit: N;`).
- **Copy decks:** `export copy SyncCopy { listTitle = "Daily Sync-ups"; }` emits `LocalizedStringResource` constants.

## 4. First-Class Controls, Shapes & Bindings

Legacy `native view` / `native component` declarations are removed (`E_NATIVE_VIEW_REMOVED`). Standard iOS controls and shapes are built into Stebe:
- **Controls:** `Button`, `NavigationLink`, `TextField`, `Toggle`, `Slider` (auto-bridged for integer bindings), `Picker` + `.tag(...)` + `.pickerStyle(...)`, `DatePicker`, `ProgressView` (clamped), `Label`, `Icon`, `ContentUnavailableView` (multi-trailing closures), `List`, `Form`, `Section`, `ScrollView`, `Menu`, `.searchable(...)`, `.swipeActions(...)`, `.contextMenu { ... }`, `.toolbar { ToolbarItem(...) { ... } }`.
- **Shapes:** `Circle()`, `Capsule()`, `RoundedRectangle(...)`, `SegmentedRing(completed:, total:, lineWidth:, trackColor:, progressColor:)`.
- **Bindings & local state:** Component/sheet parameters accept `binding(T)` and `effect(T)`; `local edited: SyncUp = draft;` emits safe `init`-seeded `@State`; `ForEach($syncUp.attendees) { $attendee in ... }.onDelete(perform: ...);` supports editable lists.

## 5. Flows, Navigation & Typed Failures

- **Navigation & states:** `navigation: stack` emits `NavigationStack(path:)`. Declare root `state` phases and pushed `route` destinations, with `sample: <expr>` on parameterized states, routes, alerts, and actions for deterministic storyboard rendering.
- **Actions, events & presentations:** `action` (UI-triggered, checked by `E_UNWIRED_ACTION`) and `event` (external/system-triggered) transition via `become`, `push`, `pop`, `popToRoot`, `present Sheet(...)`, `present alert <name>`, or `present dialog <name>`, optionally prefixing `emit <effect>,`.
- **Async requests & exhaustive `fails`:**
  ```stebe
  request reloadSyncUps from list, listLoadError -> loadingSyncUps fails { failed } {
      on .loaded -> become list;
      on fail .failed -> become listLoadError;
  }
  ```
  Every failure listed in `fails { ... }` must have an explicit `on fail .<case>` arm (`E_UNHANDLED_FAILURE`), and every `on fail` arm must appear in `fails { ... }` (`E_UNREACHABLE_FAILURE`).

## 6. Effect Services (`service`, `needs`, `provide`)

- Declare external capabilities as `export service` protocols (`Sendable` in Swift):
  ```stebe
  export service Clock {
      nowIso() -> String;
  }
  ```
- Bind services in `app` with `model <Store> needs { ... };`, `provide live { ... }`, and `provide preview { ... }` (`E_MISSING_PROVIDER` if either omits a required service; legacy `app { world ... }` is rejected with `E_OLD_SYNTAX`). Production binaries wire `provide live`; storyboards and journeys wire `provide preview`.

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
- `stebe check <dir>`: validate SwiftUI escape guard (`E_SWIFTUI_ESCAPE`), syntax, types, tokens, flows, wired controls, and HIG rules.
- `stebe sig <dir>`: print the flat greppable symbol signature index (`app.sig`).
- `stebe map <dir>` / `stebe impact <dir> <symbol>`: print the compiled screen/control map or symbol blast radius.
- `stebe compare <baseDir> <candidateDir>`: structural regression gate (exits 3 on weakened roles or broken/removed wired controls).
- `stebe build <dir> [--out <outDir>]`: compile SwiftUI modules, run contract tests, build `<Product>.app`, render native iOS 27 storyboard PNGs, run optical layout audit (`layout.txt` + `layout.png`), and emit `app_graph.pb`, `map.txt`, and `app.sig`.
- `stebe serve <dir>`: serve the live spatial storyboard viewer from `app_graph.pb`.
