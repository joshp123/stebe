# Stebe

**Always-in-sync App Tree and simulator-free visual compiler for SwiftUI.**

Point `stebe` at an iOS SwiftUI `.xcodeproj` (both classic `project.pbxproj` and Xcode 27 `project.xcproj` formats work out of the box). Without booting an iOS Simulator or wrapping your views in custom components, it mounts your real SwiftUI screens headlessly on macOS, explores concrete navigation and state transitions, and outputs a live-reloading spatial App Tree, Retina PNG contact sheets, vector HTML fragments, and component blast-radius maps.

macOS on Apple Silicon · Xcode (iPhoneOS SDK) · MIT licence

![Trailbook App Tree in Stebe](docs/trailbook-app-tree.png)

## Why

Designing and building iOS apps with coding agents usually forces a bad choice:

- **Mocking in HTML/CSS or external canvases** gives you a fast board of screens, but none of it is your Swift code, native iOS controls, or real data, and it drifts out of sync as soon as you edit the app.
- **Booting an iOS Simulator** renders the real app, but costs 2 to 7 GB of RAM per simulator, takes tens of seconds per loop, and only shows one screen and one state at a time.

Stebe compiles your SwiftUI target against the iPhoneOS SDK, retags the Mach-O binary to run headlessly under Mac Catalyst (~200 MB RAM, no Simulator) with a CoreText Dynamic Type interposer, and compiles a self-contained Protobuf + vector HTML bundle alongside every build.

![Trailbook App Tree in Dark Mode](docs/trailbook-app-tree-dark.png)

## Install (one prompt)

Paste this into Claude Code, Codex, T3 Code, or any coding agent on your Mac:

```text
Install Stebe from https://github.com/joshp123/stebe. Download the latest macOS arm64 binary from Releases (or build `./cmd/stebe` from source with Go), place `stebe` on my PATH, and install `SKILL.md` into my agent skills directory. Show me what you will add or change before changing anything.
```

### Manual install

Download `stebe-darwin-arm64.tar.gz` from [Releases](https://github.com/joshp123/stebe/releases/latest) and place `stebe` on your `PATH`, or install with Go 1.24+:

```bash
go install github.com/joshp123/stebe/cmd/stebe@latest
```

`stebe` embeds both the Swift compiler/exporter runtime and the web viewer into a single standalone binary.

## Quickstart

Try it on the bundled `Trailbook` sample Xcode project, or point it straight at your own `.xcodeproj`:

```bash
# Build Protobuf graph, vector HTML fragments, and Retina PNG contact sheet
stebe build examples/Trailbook/Trailbook.xcodeproj

# Launch the live-reloading App Tree web viewer (watches Swift files for edits)
stebe serve examples/Trailbook/Trailbook.xcodeproj --listen 0.0.0.0:7890

# Print the plain-text screen, transition, and shared-component map for agents
stebe map examples/Trailbook/Trailbook.xcodeproj

# Check every screen and user flow affected before editing a shared component
stebe impact examples/Trailbook/Trailbook.xcodeproj ElevationSparkline
```

## Keeping the App Tree locked to Xcode builds

Add a post-build **Run Script** phase in Xcode (with *User Script Sandboxing* disabled for that script phase):

```bash
if command -v stebe >/dev/null 2>&1; then
  stebe xcode-phase "$PROJECT_FILE_PATH"
fi
```

`stebe xcode-phase` hashes your Swift sources in under 50 ms on clean builds, atomically regenerates `.stebe-out/` when Swift code changes, and marks any open `stebe serve` viewer out of sync immediately if a build fails.

## Typed sample scenarios (zero view wrappers)

An untouched `@main App` with a zero-argument `WindowGroup` root builds out of the box with zero Stebe imports.

To render multiple deterministic data states (for example, a populated account and an empty first-launch state) without touching production views, drop a small `Scenarios.swift` file next to your `.xcodeproj`:

```swift
import SwiftUI

struct TrailbookScenarios: StebeApplicationScenarios {
    var applicationIdentifier: String { "dev.stebe.trailbook" }
    var applicationDisplayName: String { "Trailbook" }
    var defaultScenarioIdentifier: String { "alpine-season" }

    var scenarios: [StebeScenario] {
        [
            StebeScenario(
                id: "alpine-season",
                title: "Alpine Season (3 Routes & Pack)",
                exploreTransitions: true,
                makeSession: {
                    StebeScenarioSession(
                        rootView: { TrailbookRootView(store: .alpineSeasonSample()) }
                    )
                }
            ),
            StebeScenario(
                id: "first-launch",
                title: "First Launch (Empty)",
                exploreTransitions: true,
                makeSession: {
                    StebeScenarioSession(
                        rootView: { TrailbookRootView(store: .emptyFirstLaunchSample()) }
                    )
                }
            ),
        ]
    }
}
```

## Honest coverage boundaries

Stebe distinguishes three things on every build:

1. **What exists in source:** SwiftUI screens, presentation modifiers (`.sheet`, `.fullScreenCover`, `NavigationLink`), conditional view branches, and shared components extracted with `SwiftSyntax`.
2. **What rendered:** Concrete screen states mounted and exported across `iphone-17-pro` and `iphone-12-mini`, Light and Dark mode, and `100%` / `AX1` Dynamic Type.
3. **What transitioned:** Verified edges observed by executing real controls and comparing before/after view trees and AST branch signatures.

Screens declared in Swift source that no scenario mounted, closed top-bar menus, custom `DragGesture` interactions, and imperative `UIViewRepresentable` wrappers are surfaced explicitly under **Unmounted** and **Unverified** rather than guessed.

## Requirements

- **macOS on Apple Silicon (`arm64`)**
- **Xcode** with the iPhoneOS SDK installed (`xcode-select -p`)
- **Google Chrome or Chromium** (optional; used during `stebe build` to rasterise `.fragment.html` files into PNG proofs and `.stebe-out/renders/all_screens_contact_sheet.png`)

## Licence

MIT. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Questions or feedback: [@jjpcodes](https://x.com/jjpcodes).
