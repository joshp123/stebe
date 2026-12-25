# Stebe

**A compiled UI language for native iOS SwiftUI apps, built for AI coding agents and Swift engineers.**

Stebe compiles `.stebe` UI modules and `.proto` data contracts directly into idiomatic native iOS 27 SwiftUI (`@Observable`, `NavigationStack`, Liquid Glass toolbars, `LocalizedStringResource`) with zero runtime dependency.

macOS on Apple Silicon (`arm64`) · Xcode (iPhoneOS SDK / iOS 27) · MIT licence · Live demos: [stebe-demo.jjpcodes.com](https://stebe-demo.jjpcodes.com)

![Trailbook App Tree in Stebe](docs/trailbook-app-tree.png)

- **First-class UI architecture primitives.** Declare `tokens`, WCAG-checked `palette`s, semantic `role`s, `copy` decks, typed `component`s with required `slot` contracts, `sheet`s, and `flow` state machines (`state`, `route`, `action`, `event`, `request ... fails { ... }`) directly in the language.
- **Typed data contracts and swappable services.** Define domain records once in `.proto` with a canonical `.textproto` fixture (`import proto`, `export sample`). Declare external capabilities (`Clock`, `Persistence`, `Network`, `Speech`) as `service` protocols bound in `provide live` and `provide preview`.
- **Designed for AI agents without an LSP.** Hard module caps (`<= 180` lines per UI module, `<= 300` per data module), private-by-default visibility, zero import cycles, explicit `;` statement termination, canonical `stebe fmt`, flat greppable `app.sig` (`stebe sig`), `stebe map`, `stebe impact`, `stebe compare`, and **94** compile-time diagnostics with concrete `fix:` hints.
- **Single-command native build, storyboards, and optical audit.** One `stebe build` emits clean native SwiftUI, runs pure-Swift store contract tests, builds the runnable `.app`, renders every declared state, route, sheet, alert, and dialog natively in Light and Dark mode (~2 to 5 seconds warm via sharded headless Mac Catalyst at ~200 MB RAM, or ~3.7 to 5.5 seconds warm on a real iOS 27 Simulator via `STEBE_RENDERER=simulator`), runs **10** optical alignment and hit-target checks (`layout.txt` + `layout.png`), and feeds a 60fps interactive spatial viewer (`stebe serve`).
- **Zero lock-in with immediate greenfield payoff.** Every build outputs standard, readable SwiftUI with zero proprietary runtime library. Because AI coding agents make rewriting an app inexpensive today, starting new greenfield iOS apps in Stebe delivers compile-time UI safety immediately and scales cleanly to larger apps as tooling matures.

## Language at a glance

Every non-block statement ends with `;`, blocks close cleanly at `}`, trailing commas are standard, and `stebe fmt` produces one canonical layout.

### Typed flows, routes, and exhaustive async failures

Flows declare every screen state, navigation route, sheet presentation, and async failure path in one checked module:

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

Tokens, Light/Dark palettes, contrast pairs, type ranks, and semantic roles live in checked `.stebe` declarations rather than scattered modifier literals:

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

### Protobuf contracts and swappable services

Domain models and canonical preview data come from `.proto` and `.textproto`. Stores declare the services they need, and the app binds live and preview providers explicitly:

```stebe
module SchemaAndWorld;
import proto "reminders.proto";

export sample defaultReminders: RemindersCatalog from "default_reminders.textproto";

export service Clock { nowIso() -> String; }
export service Persistence {
    loadCatalog() throws -> RemindersCatalog?;
    saveCatalog(catalog: RemindersCatalog) throws -> Void;
}
```

```stebe
app AppleReminders {
    model RemindersStore needs { Clock, Persistence };
    root -> RemindersMainFlow(store: model, run_reloadReminders: model.reloadReminders);

    provide live { Clock.Live; Persistence.File; }
    provide preview { Clock.Fixed("2026-12-25T09:41:00Z"); Persistence.InMemory; }
}
```

Full grammar and primitives reference: [lang/LANGUAGE.md](lang/LANGUAGE.md).

## Failure modes prevented automatically

Because layout architecture, design tokens, state transitions, services, and preview fixtures are first-class language constructs, entire classes of raw SwiftUI and coding-agent bugs become compile-time errors for both frontier models and small, fast models:

| Failure class prevented | Raw SwiftUI + iOS Simulator | Stebe |
|---|---|---|
| Dead buttons and silently unwired actions | Compiles cleanly with empty closures or mismatched state flags | Compiler proves every `action` is wired in every declared `from` state (`E_UNWIRED_ACTION`, `E_DEAD_BUTTON`, `E_ILLEGAL_ACTION`); `stebe compare` exits `3` if an edit breaks or rewires a control |
| UI and business logic tangled in views | Agents mix networking, clocks, singletons, and `import SwiftUI` across files | Hard compiler boundary: hand-written `.swift` files cannot import `SwiftUI` or declare `: View` (`E_SWIFTUI_ESCAPE`); all views live in `.stebe`, all stores in pure Foundation/Observation Swift |
| Unhandled async failures and unreachable screens | Optional flags drift; error screens go unbuilt or unreachable | Every `request` declares `fails { ... }` and must wire every `on fail` arm exhaustively (`E_UNHANDLED_FAILURE`, `E_UNREACHABLE_FAILURE`, `E_UNREACHABLE_STATE`) |
| Design drift, broken Dark Mode contrast, tiny tap targets | Raw hex literals, `.font(.system(...))`, ad-hoc padding, unverified contrast | Raw colour, font, spacing, and copy literals fail compilation (`E_RAW_COLOR`, `E_RAW_FONT`, `E_RAW_SPACING`, `E_RAW_COPY`); WCAG 2.1 contrast (4.5:1 body, 3.0:1 large/UI in Light and Dark) and `>= 44pt` hit targets checked at compile time (`E_CONTRAST`, `E_HIT_TARGET`) |
| Stale training-data SwiftUI APIs and non-idiomatic iOS UI | Agents emit `NavigationView`, `.foregroundColor`, `.cornerRadius`, fake back chevrons, duplicate sheet CTAs, styled toolbar buttons | 8 shift-left Apple HIG & iOS 27 checks reject obsolete APIs and anti-patterns before Swift compilation (`E_SOFT_DEPRECATED`, `E_TOOLBAR_ROLE`, `E_DUPLICATE_SHEET_CTA`, `E_FAKE_BACK_CHROME`, `E_MULTI_LIST_ROW`, `E_SINGLE_CHILD_GROUP`, `E_CONTENT_BUILDER_OVERLOAD`, `E_MONOSPACE_PROSE`) |
| Context bloat and LSP dependence on small models | 800-line view files, implicit imports, macro expansion, SourceKit required for symbol lookup | Hard file caps (`<= 180` lines per UI module, `<= 300` per data module via `E_MODULE_SIZE`), private-by-default, zero import cycles (`E_IMPORT_CYCLE`), explicit `;`, canonical `stebe fmt`, and flat greppable `app.sig` + `stebe map` + `stebe impact` without an LSP |
| Slow or drifted visual verification | Booting an iOS Simulator takes 2 to 7 GB RAM and tens of seconds for one screen at a time; HTML/Figma mocks drift immediately | One `stebe build` direct-mounts every declared state, route, sheet, alert, and dialog natively (~2 to 5s warm via sharded headless Mac Catalyst at ~200 MB RAM, or ~3.7 to 5.5s warm on a real iOS 27 Simulator via `STEBE_RENDERER=simulator`), runs 10 optical redliner checks (`layout.txt` + `layout.png`), and serves the live 60fps graph in `stebe serve` |
| Non-deterministic previews and ambient singletons | Views read `Date()`, singletons, or hardcoded fake counts | Domain records live in `.proto` + one canonical `.textproto` fixture; external capabilities (`Clock`, `Persistence`, `Speech`, `Network`) are explicit `service` protocols bound in `provide live` and `provide preview` (`E_MISSING_PROVIDER`) |

For the full language-design rationale and architecture details, read [docs/WHY_STEBE.md](docs/WHY_STEBE.md) and [lang/ARCHITECTURE.md](lang/ARCHITECTURE.md).

## Verified apps and measured numbers

All metrics below are measured directly from this repository (`lang/verify.sh`):

| Metric | Measured value |
|---|---|
| Compile-time diagnostic codes | **94** distinct `E_*` codes (93 in the Blood compiler + `E_SWIFTUI_ESCAPE` in the Go build guard), each with a concrete `fix:` hint ([docs/ERROR_CODES.md](docs/ERROR_CODES.md)) |
| Optical layout redliner checks | **10** automated checks (5 hard errors: `TEXT_TRUNCATED`, `SMALL_HIT_TARGET`, `WRAPPED_BADGE`, `TEXT_OVERLAP`, `BAR_OVERLAP`; 5 alignment warnings: `EXCESSIVE_RAILS`, `RAIL_DRIFT`, `ICON_OFF_FIRST_LINE`, `ICON_TEXT_MISALIGNED`, `DIVIDER_OFF_RAIL`) |
| Compiler codebase | **41** Blood modules, **9,888** lines total (max 348 lines, every module `<= 350`) |
| Automated test suite | **29** Blood compiler shift-left tests + **13** Go build/guard integration tests + per-app Swift store contract tests |
| Module line caps (enforced) | `<= 180` lines per UI module (`component`, `sheet`, `flow`, `variant`, `app`); `<= 300` lines per data module |
| Full native build + Light/Dark storyboard + optical audit | **~2 to 5 seconds** warm (sharded native Catalyst, ~200 MB RAM) or **~3.7 to 5.5 seconds** warm on real iOS 27 Simulator (`STEBE_RENDERER=simulator`) |
| Hand-written SwiftUI views in pure-Stebe apps | **0** lines (`import SwiftUI` rejected by `E_SWIFTUI_ESCAPE`) |

### Pure-Stebe example apps

| Benchmark app | `.stebe` UI | `.proto` + Store | States / Routes / Sheets / Alerts | Storyboard & Optical Audit | Source |
|---|---|---|---|---|---|
| **Apple Reminders** | 15 modules, 1,529 lines (max 173 UI / 258 tokens) | 72-line `.proto`, 634-line pure-Foundation store | 3 states, 6 routes, 3 sheets, 1 alert, 1 dialog, 5 journeys | **28** native Light & Dark frames · `0 errors, 0 warnings` · live contract tests pass | [RemindersApp.stebe](lang/examples/apple_reminders/RemindersApp.stebe) |
| **Point-Free SyncUps** | 13 modules, 905 lines (max 178 lines) | 52-line `.proto`, 330-line pure-Foundation store | 3 states, 3 routes, 1 shared form sheet, 6 alerts, 9 journeys | **28** native Light & Dark frames · `0 errors, 0 warnings` · live contract tests pass | [SyncUpsApp.stebe](lang/examples/syncups/SyncUpsApp.stebe) |
| **Flighty (iOS 27)** | 15 modules, 1,956 lines (max 163 UI / 236 tokens) | 85-line `.proto`, 958-line pure-Foundation store | 3 tabs, 16 screens, 39 edges, 2 sheets, 1 alert, 3 flows | **16** native OLED Dark frames · `0 errors, 0 warnings` · live contract tests pass | [FlightyApp.stebe](lang/examples/flighty/FlightyApp.stebe) |

### Planned public benchmarks

1. **Cross-model agent reliability benchmark (Stebe vs raw SwiftUI):** Identical multi-screen iOS app specifications executed cold by frontier models and small, fast models, measuring first-pass build rate, dead/unwired control rate, Dark Mode contrast and tap-target defect rate, optical layout errors, and total tokens + wall-clock time to a passing app.
2. **Incremental storyboard latency benchmark:** Target 10x faster rebuilds for unchanged modules at identical native iOS 27 rendering fidelity.
3. **Interruptible gesture phases & generated nominal typed IDs:** Deterministic replay of rapid interleaved swipe/cancel transitions in flows, and automatic nominal ID structs from `.proto` field annotations.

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

`stebe` embeds the Blood compiler sources, Swift Catalyst storyboard runtime, optical redliner, and decoupled web viewer in a single standalone binary.

## CLI commands

### For `.stebe` language projects

```bash
# Format .stebe files canonically (or fail in CI if unformatted)
stebe fmt lang/examples/apple_reminders
stebe fmt --check lang/examples/apple_reminders

# Run all 94 compile-time checks (wiring, WCAG contrast, Apple HIG, SwiftUI escape guard)
stebe check lang/examples/apple_reminders

# Print the flat greppable symbol index (no LSP needed)
stebe sig lang/examples/apple_reminders

# Print every screen, state, route, sheet, alert, wired control, and transition
stebe map lang/examples/apple_reminders

# Print exact blast radius before editing a component, action, or Protobuf type
stebe impact lang/examples/apple_reminders Reminder

# Structural regression gate (exits 3 on weakened visual roles or broken/rewired controls)
stebe compare base_dir candidate_dir

# Full build: native SwiftUI, contract tests, .app binary, Light/Dark PNG storyboards, optical audit, app_graph.pb
stebe build lang/examples/apple_reminders --out .stebe-out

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
- [docs/WHY_STEBE.md](docs/WHY_STEBE.md): language-design architecture and compile-time failure-mode guarantees
- [docs/ERROR_CODES.md](docs/ERROR_CODES.md): all 94 compile-time error codes and 10 optical redline checks with exact fixes
- [lang/LANGUAGE.md](lang/LANGUAGE.md): `.stebe` syntax, tokens, palettes, controls, flows, and services reference
- [lang/ARCHITECTURE.md](lang/ARCHITECTURE.md): UI/backend boundary, Protobuf contracts, and build pipeline architecture
- [lang/examples/apple_reminders/RemindersApp.stebe](lang/examples/apple_reminders/RemindersApp.stebe): Apple Reminders entry module
- [lang/examples/syncups/SyncUpsApp.stebe](lang/examples/syncups/SyncUpsApp.stebe): Point-Free SyncUps entry module
- [lang/examples/flighty/FlightyApp.stebe](lang/examples/flighty/FlightyApp.stebe): Flighty iOS 27 entry module
- [lang/verify.sh](lang/verify.sh): end-to-end verification script for compiler, Go bridge, examples, and regression gates

## Requirements

- **macOS on Apple Silicon (`arm64`)**
- **Xcode** with the iPhoneOS SDK installed (`xcode-select -p`)
- **Protobuf (`protoc`)** and **Blood** compiler when building `.stebe` language projects from source (Go 1.24+ for `./cmd/stebe`)

## Licence

MIT. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Questions or feedback: [@jjpcodes](https://x.com/jjpcodes).
