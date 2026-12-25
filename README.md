# Stebe

**A compiled UI language for native iOS SwiftUI apps, built for AI coding agents and Swift engineers.**

Stebe compiles `.stebe` UI modules and `.proto` data contracts directly into idiomatic native iOS 27 SwiftUI (`@Observable`, `NavigationStack`, Liquid Glass toolbars, `LocalizedStringResource`) with zero proprietary runtime library.

macOS on Apple Silicon (`arm64`) · Xcode (iPhoneOS SDK / iOS 27) · MIT licence · Live demos: [stebe-demo.jjpcodes.com](https://stebe-demo.jjpcodes.com)

![Trailbook App Tree in Stebe](docs/trailbook-app-tree.png)

- **First-class UI architecture, declarative motion, and formal flow checks.** Declare `tokens`, `motion` curves with mandatory Reduce Motion fallbacks, WCAG-checked `palette`s, semantic `role`s, `copy` decks, typed `component`s with required `slot` contracts, `sheet`s, `store` contracts, and `flow` state machines (including auto-cancelling `after` timers) directly in `.stebe`. Every `flow` lowers into a single typed `FlowIR` verified by a `< 5 ms` exhaustive model checker proving modal exclusivity, dismissibility, deadlock freedom, acyclic push stacks, and non-reentrant requests.
- **Clean three-way split (UI, typed contracts, pure Swift business logic).** Define domain records once in `.proto` with validated `.textproto` sample worlds (`import proto`, `export sample`, `provide preview "empty"`), declare external capabilities as `service` protocols, and declare `store` contracts enforced via emitted `@MainActor protocol StebeStore_<Name>` and Swift 6 typed throws (`async throws(<Req>Error)`). A compiler-backed `swiftc -emit-imported-modules` guard keeps domain stores in pure Foundation/Observation Swift and isolates live OS/persistence code in `Adapters/`.
- **Built for AI agents without an LSP.** Hard module caps (`<= 180` lines per UI module, `<= 300` per data module), private-by-default visibility, zero import cycles, explicit `;` statement termination, canonical `stebe fmt`, flat greppable `app.sig` (`stebe sig`), `stebe map`, `stebe impact`, `stebe compare`, and **124** diagnostic `E_*` codes with concrete `fix:` hints.
- **Unified check and single-command native build.** `stebe check` runs the strict fast prefix (boundary guards, Blood static + `< 5 ms` `FlowIR` model checking, and `swiftc -typecheck` with `#sourceLocation` mapping back to `.stebe`). `stebe build` runs the complete gate: native SwiftUI emission, compiled `.stebe` journeys + 500-step `FlowIR` differential bisimulation + store contract checks, clean runnable `<Product>.app`, multi-world native iOS 27 rendering (~2 to 5s warm via sharded headless Mac Catalyst at ~200 MB RAM, or ~3.7 to 5.5s warm on real iOS 27 Simulator via `STEBE_RENDERER=simulator`), hard-gating optical redlining (`E_OPTICAL_REDLINE`, 10 checks), and the 60fps interactive spatial viewer (`stebe serve`).
- **Written in Anomaly's Blood, zero runtime lock-in.** Stebe's compiler is written in [Anomaly's Blood](https://github.com/anomalyco/blood) ([blood-lang.org](https://blood-lang.org)) for sub-second incremental checks, compile-time ownership without lifetime churn or GC, and effect-isolated compiler passes. Every build outputs plain, readable native SwiftUI with zero Stebe runtime dependency.

## Language at a glance

Every non-block statement ends with `;`, blocks close cleanly at `}`, trailing commas are standard, and `stebe fmt` produces one canonical layout.

### Typed flows, routes, and exhaustive async failures

Flows declare every screen state, navigation route, sheet presentation, and async failure path in one checked module lowered to `FlowIR`:

```stebe
export flow RemindersMainFlow(store: RemindersStore) navigation: stack {
    local searchQuery: String = "";

    state overview;
    state loadingReminders;
    state loadError;
    route todayList;
    route customList(listId: String) sample: store.sampleListId;

    request reloadReminders from overview, loadError -> loadingReminders fails { failed } {
        on .loaded -> become overview;
        on fail .failed -> become loadError;
    }

    action openNewReminder(listId: String) from overview, todayList sample: store.sampleListId {
        present NewReminderSheet(
            draft: store.beginNewReminder(listId: listId),
            lists: store.lists,
            onSave: store.createReminder,
        );
    }
}
```

### Design systems checked at compile time

Tokens, Light/Dark palettes (checked exhaustively against `.proto` enums), contrast pairs, type ranks, and semantic roles live in checked `.stebe` declarations:

```stebe
export palette ReminderListPalette for ReminderListColor {
    default case unspecified fill #0066D6 #0A6CFF ink #FFFFFF label "Blue";
    case orange fill #FF9500 #FF9F0A ink #000000 label "Orange";
    case green fill #1F7A36 #30D158 ink #FFFFFF #000000 label "Green";
}

export role infoIconButton {
    type: rowTitle;
    color: accent;
    minHit: tap;
    buttonStyle: plain;
    align: center;
}
```

### Protobuf contracts, typed `store` protocols, services, and named preview worlds

Domain records and canonical fixtures come from `.proto` and `.textproto`. Stores declare their public `query`, `command`, and typed-throw `request` contract, and the app binds live and multiple named preview worlds explicitly:

```stebe
module SchemaAndWorld;
import proto "reminders.proto";

export sample defaultReminders: RemindersCatalog from "default_reminders.textproto";

export service Clock { nowIso() -> String; }
export service Persistence {
    loadCatalog() throws -> RemindersCatalog?;
    saveCatalog(catalog: RemindersCatalog) throws -> Void;
}

export store RemindersStore needs { Clock, Persistence } {
    query lists: [ReminderList];
    query list(id: String) -> ReminderList?;
    command toggleComplete(id: String);
    request reloadReminders() fails { failed };
}
```

```stebe
app AppleReminders {
    model RemindersStore needs { Clock, Persistence };
    root -> RemindersMainFlow(store: model, run_reloadReminders: model.reloadReminders);

    provide live { seed: defaultReminders; Clock.Live; Persistence.File; }
    provide preview { seed: defaultReminders; Clock.Fixed("2026-12-25T09:41:00Z"); Persistence.InMemory; }
    provide preview "empty" { Clock.Fixed("2026-12-25T09:41:00Z"); Persistence.InMemory; }
}
```

Full grammar and primitives reference: [lang/LANGUAGE.md](lang/LANGUAGE.md).

## Failure modes prevented automatically

Because layout architecture, design tokens, `FlowIR` state machines, store contracts, services, and preview worlds are first-class language constructs, entire classes of raw SwiftUI and coding-agent bugs become compile-time and build-time errors:

| Failure class prevented | Raw SwiftUI + iOS Simulator | Stebe |
|---|---|---|
| Modal collisions, trapped sheets, deadlocked states & nav cycles | Competing `.sheet`/`.alert` flags and infinite pushes compile cleanly | `< 5 ms` exhaustive `FlowIR` model checker proves modal exclusivity, dismissibility, deadlock freedom, acyclic push stacks, and non-reentrant requests (`E_MODAL_COLLISION`, `E_MODAL_TRAP`, `E_DEADLOCK_STATE`, `E_NAV_CYCLE`, `E_REQUEST_REENTRANT`, `E_STATE_SPACE_LIMIT`) |
| Dead buttons and silently unwired actions or requests | Empty closures and broken state wiring compile cleanly | Compiler proves every `action` and `request` is wired in every declared `from` state (`E_UNWIRED_ACTION`, `E_UNWIRED_REQUEST`, `E_DEAD_BUTTON`, `E_ILLEGAL_ACTION`); `stebe compare` exits `3` if an edit breaks or rewires a control |
| UI, UIKit, and ambient OS state leaking into business logic | Agents mix `import SwiftUI`/`UIKit`, `Date()`, `UUID()`, and singletons across files | Compiler-backed `swiftc -emit-imported-modules` allowlist + token scanner enforces pure Foundation/Observation stores and isolates OS/persistence code in `Adapters/` (`E_SWIFTUI_ESCAPE`, `E_UIKIT_ESCAPE`, `E_DISALLOWED_IMPORT`, `E_AMBIENT_SIDE_EFFECT`, `E_ADAPTER_EXTENSION`) |
| Imperative view callbacks and animation-coupled state races | `.onAppear`, `.task`, `.onChange`, and animation completion callbacks corrupt domain state | Imperative modifiers and `raw(...)` escape hatches fail at compile time (`E_IMPERATIVE_MODIFIER`, `E_UNKNOWN_MODIFIER`, `E_RAW_ESCAPE_REMOVED`); declarative `motion` tokens require Reduce Motion fallbacks (`E_MOTION_MISSING_REDUCED`) with zero completion callbacks, and state-owned `after` timers cancel automatically on exit (`E_AFTER_DURATION`, `E_AFTER_TARGET`) |
| Unhandled async failures and store contract drift | Optional flags drift; error states go unbuilt; store signatures silently diverge | Every `request` declares `fails { ... }` aligned with its `store` contract (`E_UNHANDLED_FAILURE`, `E_UNREACHABLE_FAILURE`, `E_STORE_REQUEST_MISMATCH`) and compiles to Swift 6 `async throws(<Req>Error)` enforced by `StebeStore_<Name>` |
| Incomplete palettes and broken fixture references | Enum cases miss colours; sample data carries dangling foreign keys | `protoc`-backed checks prove palette enum exhaustiveness (`E_PALETTE_INCOMPLETE`, `E_PALETTE_UNKNOWN_CASE`) and `.textproto` primary/foreign-key integrity (`E_DUP_ENTITY_ID`, `E_DANGLING_REF`) |
| Design drift, broken Dark Mode contrast, tiny tap targets & stale HIG APIs | Raw literals, failing contrast, `NavigationView`, `.foregroundColor`, fake back chevrons, duplicate sheet CTAs | Raw colour/font/spacing/copy literals, WCAG 2.1 Light/Dark contrast, `>= 44pt` hit targets, and 8 iOS 27 HIG rules fail before Swift compiles (`E_CONTRAST`, `E_HIT_TARGET`, `E_SOFT_DEPRECATED`, `E_TOOLBAR_ROLE`, `E_DUPLICATE_SHEET_CTA`, `E_CONTENT_BUILDER_OVERLOAD`) |
| Unverified codegen, empty test suites & clipped layouts | Simulator QA catches clipped text late; empty test suites pass | `stebe build` requires compiled `.stebe` journeys or store contract tests (`E_MISSING_VERIFICATION`), runs 500-step `FlowIR` differential bisimulation per flow, renders every preview world natively, and hard-fails on any optical layout error (`E_OPTICAL_REDLINE`) |

For the full language-design rationale, shift-left ladder, Armin Ronacher and Anomaly Blood influences, and proof table, read [docs/WHY_STEBE.md](docs/WHY_STEBE.md), [lang/ARCHITECTURE.md](lang/ARCHITECTURE.md), and [docs/BACKLOG.md](docs/BACKLOG.md).

## Verified apps and measured numbers

All metrics below are measured directly from this repository (`lang/verify.sh`):

| Metric | Measured value |
|---|---|
| Diagnostic `E_*` codes | **124** distinct codes (**117** Blood compiler + **6** Go boundary & verification guards + `E_OPTICAL_REDLINE`), with concrete `fix:` hints ([docs/ERROR_CODES.md](docs/ERROR_CODES.md)) |
| Optical layout redliner checks | **10** automated checks gating `stebe build` via `E_OPTICAL_REDLINE` (5 hard errors: `TEXT_TRUNCATED`, `SMALL_HIT_TARGET`, `WRAPPED_BADGE`, `TEXT_OVERLAP`, `BAR_OVERLAP`; 5 alignment warnings: `EXCESSIVE_RAILS`, `RAIL_DRIFT`, `ICON_OFF_FIRST_LINE`, `ICON_TEXT_MISALIGNED`, `DIVIDER_OFF_RAIL`) |
| Compiler codebase | **50** Blood modules in `lang/src/`, **12,750** lines total (max 350 lines, every module `<= 350`) |
| Automated test suite | **35** Blood compiler tests + **22** Go integration/guard/CLI tests + per-app compiled `.stebe` journeys, 500-step `FlowIR` differential bisimulation suites, and Swift store contract tests |
| Module line caps (enforced) | `<= 180` lines per UI module (`component`, `sheet`, `flow`, `variant`, `app`); `<= 300` lines per data module |
| Full native build + multi-world storyboard + optical audit | **~2 to 5 seconds** warm (sharded native Catalyst, ~200 MB RAM) or **~3.7 to 5.5 seconds** warm on real iOS 27 Simulator (`STEBE_RENDERER=simulator`) |
| Hand-written SwiftUI / UIKit imports in pure-Stebe apps | **0** lines (`E_SWIFTUI_ESCAPE`, `E_UIKIT_ESCAPE`, `E_DISALLOWED_IMPORT`) |

### Pure-Stebe example apps

| Benchmark app | `.stebe` UI | `.proto`, Store & `Adapters/` | Flows, Worlds & Journeys | Storyboard & Optical Audit | Source |
|---|---|---|---|---|---|
| **Apple Reminders** | 15 modules, 1,570 lines (max 173 UI / 261 tokens) | 72-line `.proto`, 605-line pure-Foundation store + 45-line `Adapters/LiveAdapters.swift` | 3 states, 6 routes, 3 sheets, 1 alert, 1 dialog · 2 preview worlds (`preview` + `empty`) · 6 compiled journeys + 500-step bisimulation | **28** native multi-world frames (`preview` + `empty`) · `0 errors, 0 warnings` · contract tests pass | [RemindersApp.stebe](lang/examples/apple_reminders/RemindersApp.stebe) |
| **Point-Free SyncUps** | 13 modules, 938 lines (max 180 lines) | 52-line `.proto`, 326-line pure-Foundation store + 51-line `Adapters/LiveAdapters.swift` | 3 states, 3 routes, 2 sheet actions (shared form sheet), 6 alerts · 9 compiled journeys + 500-step bisimulation | **14** default frames (**28** Light & Dark) · `0 errors, 0 warnings` · contract tests pass | [SyncUpsApp.stebe](lang/examples/syncups/SyncUpsApp.stebe) |
| **Flighty (iOS 27)** | 15 modules, 1,986 lines (max 163 UI / 236 tokens) | 85-line `.proto`, 939-line pure-Foundation store + 45-line `Adapters/LiveAdapters.swift` | 3 tabs, 3 flows, 16 screens, 2 sheets, 1 alert · 5 compiled journeys + 3 x 500-step bisimulation | **16** native OLED Dark frames · `0 errors, 0 warnings` · contract tests pass | [FlightyApp.stebe](lang/examples/flighty/FlightyApp.stebe) |

## Install

### One-prompt agent install

Paste this into Claude Code, Codex, T3 Code, or any coding agent on macOS:

```text
Install Stebe from https://github.com/joshp123/stebe. Download the latest macOS arm64 binary from Releases (or build `./cmd/stebe` from source with Go), place `stebe` on my PATH, and install `SKILL.md` into my agent skills directory. Show me what you will add or change before changing anything.
```

### Manual install

Download `stebe-darwin-arm64.tar.gz` from [Releases](https://github.com/joshp123/stebe/releases/latest) and place `stebe` on your `PATH`, or install with Go 1.24+:

```bash
go install github.com/joshp123/stebe/cmd/stebe@latest
```

`stebe` embeds the Blood compiler sources, Swift storyboard runtime, optical redliner, and decoupled web viewer in a single standalone binary.

## CLI commands

### For `.stebe` language projects

```bash
# Format .stebe files canonically (or fail in CI if unformatted)
stebe fmt lang/examples/apple_reminders
stebe fmt --check lang/examples/apple_reminders

# Fast strict check: Swift boundary allowlist + Blood static & <5ms FlowIR model checker + swiftc -typecheck
stebe check lang/examples/apple_reminders

# Print the flat greppable symbol index (no LSP needed)
stebe sig lang/examples/apple_reminders

# Print every screen, state, route, sheet, alert, wired control, and transition
stebe map lang/examples/apple_reminders

# Print exact blast radius before editing a component, action, or Protobuf type
stebe impact lang/examples/apple_reminders Reminder

# Structural regression gate (exits 3 on weakened visual roles or broken/rewired controls)
stebe compare base_dir candidate_dir

# Full build: native SwiftUI, compiled journeys + 500-step bisimulation, store tests, .app binary, multi-world PNG storyboards, hard-gating optical audit, app_graph.pb
stebe build lang/examples/apple_reminders --out .stebe-out

# Fast non-rendering build (static + FlowIR + Swift compile + compiled journeys + bisimulation + store tests)
stebe build lang/examples/apple_reminders --no-render

# Launch the live-reloading spatial storyboard viewer
stebe serve lang/examples/apple_reminders --listen 0.0.0.0:7890
```

### For existing SwiftUI `.xcodeproj` projects

`stebe` also inspects existing iOS SwiftUI `.xcodeproj` targets (classic `project.pbxproj` and Xcode 27 `project.xcproj`) without booting an iOS Simulator:

```bash
stebe build examples/Trailbook/Trailbook.xcodeproj
stebe serve examples/Trailbook/Trailbook.xcodeproj --listen 0.0.0.0:7890
stebe map examples/Trailbook/Trailbook.xcodeproj
stebe impact examples/Trailbook/Trailbook.xcodeproj ElevationSparkline
```

To keep an Xcode project's App Tree locked to Xcode builds, add a post-build Run Script phase (with *User Script Sandboxing* disabled):

```bash
if command -v stebe >/dev/null 2>&1; then
  stebe xcode-phase "$PROJECT_FILE_PATH"
fi
```

## Documentation index

- [llms.txt](llms.txt): compact machine-readable summary for AI agents
- [SKILL.md](SKILL.md): installable agent skill for Claude Code, Codex, OpenClaw, and Antigravity
- [docs/WHY_STEBE.md](docs/WHY_STEBE.md): shift-left architecture, three-way split, 3-tier animation non-interference, Armin Ronacher & Anomaly Blood influences, and verification proof table
- [docs/ERROR_CODES.md](docs/ERROR_CODES.md): complete catalogue of all 124 diagnostic `E_*` codes and 10 optical redline checks with exact fixes
- [docs/BACKLOG.md](docs/BACKLOG.md): deliberately parked roadmap items (Accessibility Golden Path, safe UIKit boundary, single resident Simulator daemon, incremental builds)
- [lang/LANGUAGE.md](lang/LANGUAGE.md): `.stebe` syntax, tokens, palettes, controls, `store` contracts, `FlowIR` flows, and services reference
- [lang/ARCHITECTURE.md](lang/ARCHITECTURE.md): three-way UI/contracts/business-logic boundary, `FlowIR`, and unified build pipeline architecture
- [lang/examples/apple_reminders/RemindersApp.stebe](lang/examples/apple_reminders/RemindersApp.stebe): Apple Reminders entry module (multi-world `preview` + `empty`)
- [lang/examples/syncups/SyncUpsApp.stebe](lang/examples/syncups/SyncUpsApp.stebe): Point-Free SyncUps entry module
- [lang/examples/flighty/FlightyApp.stebe](lang/examples/flighty/FlightyApp.stebe): Flighty iOS 27 entry module
- [lang/verify.sh](lang/verify.sh): end-to-end verification script for compiler, Go bridge, examples, and regression gates

## Requirements

- **macOS on Apple Silicon (`arm64`)**
- **Xcode** with the iPhoneOS SDK installed (`xcode-select -p`)
- **Protobuf (`protoc`)** and [Anomaly's Blood](https://github.com/anomalyco/blood) compiler when building `.stebe` language projects from source (Go 1.24+ for `./cmd/stebe`)

## Licence

MIT. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Questions or feedback: [@jjpcodes](https://x.com/jjpcodes).

---

[For AI agents](https://jjpcodes.com/agents/stebe/)
