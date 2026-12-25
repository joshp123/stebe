---
name: stebe
description: Build, check, format, and visually verify native iOS SwiftUI apps written in Stebe (.stebe + .proto + pure Foundation Swift stores) or inspect existing SwiftUI .xcodeproj targets without booting an iOS Simulator. Use when starting a greenfield iOS app, editing Stebe UI modules, auditing Apple HIG / WCAG contrast / tap targets, or rendering Light and Dark native iOS 27 storyboards.
---

# Stebe

Stebe is a compiled UI language and simulator-free native storyboard compiler for iOS SwiftUI apps. It emits clean native SwiftUI (`@Observable`, `NavigationStack`, iOS 27 Liquid Glass toolbars, `LocalizedStringResource`) with zero runtime overhead, enforces 94 compile-time wiring/contrast/HIG checks, renders every declared screen, route, sheet, alert, and dialog natively via headless Mac Catalyst (~10s, ~200 MB RAM, no iOS Simulator), and audits layout with 10 automated optical redline checks.

## Core workflow for `.stebe` projects

1. **Discover symbols without an LSP:** Run `stebe sig <dir>` (flat greppable signature index) and `stebe map <dir>` (every screen, state, route, sheet, alert, wired control, and transition).
2. **Check blast radius before editing:** Run `stebe impact <dir> <Symbol>` before modifying any component, sheet, action, or Protobuf type.
3. **Keep UI and domain logic strictly separated:**
   - All views, layouts, tokens, palettes, copy decks, flows, navigation, sheets, alerts, and typed failure paths belong in `.stebe` modules (`<= 180` lines per UI module, `<= 300` lines per data module).
   - Domain models live in `.proto` files with one canonical `.textproto` fixture.
   - Stores live in pure Foundation/Observation `.swift` files behind `export service` interfaces (`provide live` / `provide preview`). Never `import SwiftUI` or declare `: View` in hand-written `.swift` (`E_SWIFTUI_ESCAPE`).
4. **Format and check on every edit:**
   - `stebe fmt <dir>` formats `.stebe` files canonically (explicit `;` on non-block statements, clean `}` on blocks, 4-space indent, idempotent).
   - `stebe check <dir>` runs the SwiftUI escape guard and all 94 compile-time checks (wiring, reachability, WCAG 2.1 Light & Dark contrast, `>= 44pt` hit targets, Apple HIG & iOS 27 guardrails, exhaustive `fails { ... }` handling). Every diagnostic prints an actionable `fix:` line (see `docs/ERROR_CODES.md`).
5. **Gate against regressions:** Run `stebe compare <baseDir> <candidateDir>` to catch weakened visual roles or broken/rewired controls (exits `3` on regression).
6. **Build native app + storyboard + optical audit:** Run `stebe build <dir> --out .stebe-out`. This compiles SwiftUI modules, runs store contract tests, builds `<Product>.app`, captures native Light & Dark iOS 27 PNG frames, writes `layout.txt` and `layout.png`, and emits `app_graph.pb` and `app.sig`. Inspect `layout.txt` (`0 errors`) and view `layout.png` / frame PNGs with your image reader before handing work back.
7. **Live spatial viewer:** Run `stebe serve <dir> --listen 0.0.0.0:7890` to inspect the click-through spatial storyboard over HTTP/SSE.

## Existing SwiftUI `.xcodeproj` workflow

`stebe` also inspects existing iOS SwiftUI `.xcodeproj` projects (classic `project.pbxproj` and Xcode 27 `project.xcproj`) without booting an iOS Simulator:

- `stebe build <App.xcodeproj>` renders variants headlessly (~200 MB RAM) and writes `.stebe-out/renders/all_screens_contact_sheet.png`.
- `stebe xcode-phase [<App.xcodeproj>]` checks the Swift source hash in under 50 ms and rebuilds only when Swift files changed.
- `stebe map <App.xcodeproj>` and `stebe impact <App.xcodeproj> <Symbol>` report screens, transitions, shared components, and blast radius.
- `stebe serve <App.xcodeproj> --listen 0.0.0.0:7890` serves the live-reloading spatial viewer.

## Reference files in the repo

- `lang/LANGUAGE.md`: full `.stebe` syntax, tokens, palettes, first-class controls, flows, and services
- `lang/ARCHITECTURE.md`: UI/backend boundary and single-command build pipeline
- `docs/WHY_STEBE.md`: language-design comparison against raw SwiftUI
- `docs/ERROR_CODES.md`: all 94 compile-time error codes and 10 optical redline codes
- `lang/examples/apple_reminders/RemindersApp.stebe` and `lang/examples/syncups/SyncUpsApp.stebe`: complete verified pure-Stebe apps
