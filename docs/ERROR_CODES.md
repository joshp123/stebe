# Stebe Error Codes & Optical Redliner Reference

Stebe enforces **124 diagnostic `E_*` codes** (**117** in the Blood compiler in `lang/src/`, **6** in the Go boundary and verification guards in `internal/stebelang/`, and **`E_OPTICAL_REDLINE`** in `lang/optical_redline.swift`, which hard-gates builds using **10** objective optical layout checks). Every compile-time diagnostic reports `file:line:col: error[E_CODE]: message` alongside a concrete `fix:` hint when applicable.

## 1. UI / Backend Boundary & Adapter Isolation (6 codes)

| Code | Trigger | Fix |
|---|---|---|
| `E_SWIFTUI_ESCAPE` | Hand-written `.swift` file imports `SwiftUI`/`SwiftUICore`, re-exports `SwiftUI`, conforms to `View`/`ViewModifier`/`Shape`/`InsettableShape`, or uses SwiftUI property wrappers (`@State`, `@Binding`, `@AppStorage`, etc.) | Keep `.swift` files in pure Foundation/Observation; express all views in `.stebe` |
| `E_UIKIT_ESCAPE` | Hand-written `.swift` file (including inside `Adapters/`) imports `UIKit`, `AppKit`, or `WatchKit`, or conforms to `UIView`/`UIViewController`/`UIViewRepresentable`/`NSView` protocols | Remove imperative UI framework imports; keep UI in `.stebe` |
| `E_DISALLOWED_IMPORT` | Compiler-backed `swiftc -emit-imported-modules` detects an unallowlisted module import in a pure domain store (outside `Swift`/`Foundation`/`Observation`/core runtime) or in `Adapters/` (outside the narrow non-UI OS/persistence/crypto/network allowlist) | Remove the disallowed import or move non-UI OS/persistence adapters into `Adapters/` |
| `E_AMBIENT_SIDE_EFFECT` | Pure domain store reads ambient OS state (`Date()`, `Date.now`, `Date.init()`, `UUID()`, `UUID.init()`, `Calendar.current`, `TimeZone.current`, `Locale.current`, `UserDefaults`, `URLSession.shared`, `FileManager.default`, `ProcessInfo.processInfo`, or `Bundle.main`) | Inject the capability via a declared `service` protocol and place live OS calls in `Adapters/` |
| `E_ADAPTER_EXTENSION` | File inside `Adapters/` declares an `extension` block | Keep adapters as standalone service types rather than extending pure domain stores or models |
| `E_NATIVE_VIEW_REMOVED` | Legacy `native view` or `native component` declaration used | Replace with first-class Stebe components, palettes, shapes, and controls (`Slider`, `Picker`, `Toggle`, `DatePicker`, `ProgressView`, `SegmentedRing`) |

## 2. Syntax, Lexing & Canonical Formatting (9 codes)

| Code | Trigger | Fix |
|---|---|---|
| `E_LEX` | Invalid token or malformed literal | Fix lexical syntax at reported span |
| `E_HEX` | Invalid hex colour literal | Use 6-digit `#RRGGBB` hex literals |
| `E_PARSE` | Grammar error in module, declaration, store, flow, view, or app block | Match grammar in `lang/LANGUAGE.md` |
| `E_MISSING_SEMICOLON` | Non-block statement missing terminating `;` | Add `;` at end of statement or run `stebe fmt` |
| `E_UNEXPECTED_SEMICOLON` | Stray `;` after `}` or between `}` and `.modifier(...)` | Remove `;` after `}`; attach modifier chains directly and end call-terminated chains with `;` |
| `E_OLD_SYNTAX` | Legacy `schema`, `world`, or `app { world ... }` syntax | Use `.proto` + `.textproto` (`import proto`, `export sample`) and `service` / `provide` |
| `E_DEPTH` | View nesting exceeds 48 levels | Extract sub-views into focused `.stebe` components |
| `E_NO_FILES` | Target directory contains no `.stebe` files | Pass a valid `.stebe` project directory or file |
| `E_INTERNAL` | Unexpected compiler internal error or violated internal `FlowIR` invariant | Report with minimal reproduction |

## 3. Module, Visibility & Naming Hygiene (12 codes)

| Code | Trigger | Fix |
|---|---|---|
| `E_MODULE_SIZE` | UI module exceeds 180 lines or data module exceeds 300 lines | Split into smaller focused modules |
| `E_IMPORT` | Unresolved module import | Import an existing module in the project |
| `E_IMPORT_CYCLE` | Cyclic module imports detected | Move shared tokens, palettes, services, or types into a lower-level module |
| `E_DUP_MODULE` | Two files declare the same module name | Give every `.stebe` file a unique module name |
| `E_DUP_SYM` | Duplicate symbol declared in the same module | Rename one of the colliding declarations |
| `E_AMBIGUOUS` | Unqualified reference matches multiple imported symbols | Qualify as `Module.Symbol` |
| `E_PRIVATE_SYMBOL` | Cross-module reference to a non-exported symbol | Add `export` to the declaration in its owning module |
| `E_GLOBAL_STATE` | Component reaches into global model state directly | Pass values explicitly as typed component parameters or `local` state |
| `E_SHALLOW_WRAPPER` | Component is a zero-value pass-through wrapper around one view | Inline the call or add real layout structure / required slots |
| `E_TERSE_NAME` | Exported symbol has a terse (`< 4` chars) or generic name | Use a descriptive domain name (`>= 4` chars) |
| `E_CALL_ARGS` | Component/sheet call arguments do not match declared parameters | Pass all required labelled arguments with matching types |
| `E_VARIANT_TARGET` | `variant` targets a nonexistent component or flow | Point the variant at a declared component or flow |

## 4. Design Tokens, Motion, WCAG Contrast, Palettes, Modifiers & Copy Decks (27 codes)

| Code | Trigger | Fix |
|---|---|---|
| `E_TOKEN` | Malformed token declaration in `tokens` block | Fix token syntax (`color`, `pair`, `type`, `space`, `radius`, `hitTarget`, `icon`) |
| `E_UNKNOWN_TOKEN` | Reference to undeclared `color.*`, `space.*`, `radius.*`, `hitTarget.*`, or `icon.*` token | Declare the token in `DesignSystem` |
| `E_CONTRAST` | Foreground/background colour pair fails WCAG 2.1 in Light or Dark mode (`< 4.5:1` body, `< 3.0:1` large/UI) | Adjust Light/Dark hex values to meet WCAG 2.1 contrast |
| `E_HIT_TARGET` | `hitTarget` token or control frame is under `44pt` | Increase token or control frame to `>= 44pt` |
| `E_TYPE_HIERARCHY` | Typography token sizes invert declared `rank` ordering | Keep higher-rank display/headline styles larger than lower-rank body/caption styles |
| `E_HIERARCHY_OVERRIDE` | View overrides typographic hierarchy directly outside a typed role | Declare a typed visual `role` and attach `.role(...)` |
| `E_CONCENTRIC_RADIUS` | Invalid `.concentricBorder(color, outer: radius, inset: space)` arguments or negative inner radius | Ensure `outer > inset` using declared radius and space tokens |
| `E_FRAME_NUMBER` | Invalid or overflowing numeric value in `.frame(...)` | Supply a valid non-negative numeric value or token |
| `E_RAW_COPY` | Hardcoded user-facing string literal in a view | Move text into `export copy <Deck> { key = "..."; }` |
| `E_RAW_COLOR` | Raw hex colour literal used directly in a view | Use a named `color.*` token or tokenised `palette` |
| `E_RAW_SPACING` | Raw numeric padding/spacing/radius literal in a view | Use a named `space.*` or `radius.*` token |
| `E_RAW_FONT` | Raw `.font(...)` modifier used in a view | Declare a typed `role` and apply `.role(<name>)` |
| `E_RAW_ESCAPE_REMOVED` | Legacy silent `raw(...)` escape hatch used inside a view argument, `.font(...)`, `.padding(...)`, `.cornerRadius(...)`, or `.frame(...)` | Replace with a typed token, visual `.role(...)`, copy key, or valid dimension |
| `E_IMPERATIVE_MODIFIER` | Imperative lifecycle or callback modifier used on a view (`.onAppear`, `.onDisappear`, `.onChange`, `.task`, `.gesture`, `.simultaneousGesture`, `.highPriorityGesture`, `.onTapGesture`, `.onLongPressGesture`, `.onReceive`, `.onSubmit`, `.onOpenURL`, `.onContinueUserActivity`, `.onHover`, `.onKeyPress`, `.onPreferenceChange`) | Express lifecycle, async work, and mutations via checked flow actions, requests, or events |
| `E_UNKNOWN_MODIFIER` | SwiftUI modifier is outside Stebe's allowlisted declarative modifier set | Use an allowlisted declarative modifier or a typed visual `.role(...)` |
| `E_COPY` | Malformed `copy` deck declaration | Fix key-value string entries inside `copy` |
| `E_UNKNOWN_COPY_KEY` | Reference to an undeclared key in a `copy` deck | Add the key to the referenced `copy` block |
| `E_ROLE` | Malformed `role` declaration or unknown `.role(...)` name | Declare the role cleanly and pass a single role name |
| `E_DUP_ROLE` | View attaches more than one `.role(...)` modifier | Combine styling into one semantic visual `role` |
| `E_PALETTE` | Malformed `palette` declaration | Declare `palette <Name> for <Enum>` with valid `fill`/`ink`/`label` cases |
| `E_PALETTE_ENUM` | Palette references an undeclared Protobuf enum | Declare `enum <Name>` in an imported `.proto` file |
| `E_PALETTE_INCOMPLETE` | Palette omits one or more cases declared on its target Protobuf enum | Add palette entries for every case of the target Protobuf enum |
| `E_PALETTE_UNKNOWN_CASE` | Palette declares a case that does not exist on its target Protobuf enum | Rename or remove the case to match the `.proto` enum |
| `E_DUP_PALETTE_CASE` | Duplicate enum case inside a `palette` | Keep one entry per enum case |
| `E_MOTION_MISSING_REDUCED` | `motion` token omits mandatory `reduced:` Reduce Motion fallback curve | Add `reduced: fade(0.18)` or `reduced: instant` to the `motion` declaration |
| `E_MOTION_INVALID` | `motion` token uses an unknown curve or non-positive/out-of-range duration or damping parameter | Use `spring(response: ..., damping: ...)`, `snappy(...)`, `easeOut(...)`, `fade(...)`, or `instant` with valid positive parameters |
| `E_UNKNOWN_MOTION` | Flow transition references an undeclared `with motion.<name>` token | Declare and import `export motion <name> ... reduced: ...;` |

## 5. Shift-Left Apple HIG & iOS 27 Guardrails (8 codes)

| Code | Trigger | Fix |
|---|---|---|
| `E_SOFT_DEPRECATED` | Uses `NavigationView`, `.cornerRadius`, `.foregroundColor`, `.accentColor`, `.navigationBarTitle`, `.navigationBarItems`, `.navigationBarHidden`, `.tabItem`, `.statusBarHidden`, or `.toolbarBackground` | Replace with the iOS 27 equivalent printed in the diagnostic (`NavigationStack`, `.clipShape`, `.foregroundStyle`, `.tint`, `.navigationTitle`, `.toolbar`, `.toolbarVisibility`, `Tab(...)`, `.toolbarBackgroundVisibility`) |
| `E_TOOLBAR_ROLE` | `.role(...)` attached inside `.toolbar` / `ToolbarItem` | Remove `.role(...)` so native iOS 27 Liquid Glass styles toolbar controls |
| `E_DUPLICATE_SHEET_CTA` | Sheet pairs a `.confirmationAction` toolbar button with a prominent/filled full-width body CTA button | Keep a single native confirmation button in `.toolbar` |
| `E_FAKE_BACK_CHROME` | Hand-rolled back chevron button inside a `navigation: stack` flow | Use `route` + `push` / `pop` + native `NavigationLink` back navigation |
| `E_MULTI_LIST_ROW` | `List` `ForEach` emits multiple sibling views or a bare `when`/`unless` without `else` | Wrap row contents in one unary row view |
| `E_SINGLE_CHILD_GROUP` | `Group` wrapping a single child view | Remove the redundant `Group` |
| `E_CONTENT_BUILDER_OVERLOAD` | `.overlay(View(...))` or `.background(View(...))` argument form (SDK 27 `@ContentBuilder` hazard) | Use trailing-closure `.overlay { ... }` / `.background { ... }` |
| `E_MONOSPACE_PROSE` | Full `monospaced` font family on low-rank prose (`rank <= 2`) without `custom` | Use proportional SF Pro with `tabular: true` (`.monospacedDigit()`) or mark `custom` |

## 6. Component Slot & Variant Contracts (5 codes)

| Code | Trigger | Fix |
|---|---|---|
| `E_MISSING_SLOT` | Component declares a `requires` slot that is omitted from its view body | Place every required `slot <name> { ... }` unconditionally |
| `E_DROPPED_SLOT` | Variant omits a required slot from its base component | Keep all required slots in the variant body |
| `E_DEMOTED_SLOT` | Variant hides a required slot inside a `Menu` without explicit permission | Keep the slot visible or declare `demote <slot> to menu` |
| `E_UNKNOWN_SLOT` | `slot <name>` not declared in `requires` | Declare the slot in `requires { slot <name>; }` |
| `E_MISSING_VARIANT_STATE` | Flow variant omits a view for one of the base flow's declared states/routes | Provide views for every state and route in the flow |

## 7. Flows, `FlowIR` Model Checking, Navigation, Timers, Wiring & Typed Failures (31 codes)

| Code | Trigger | Fix |
|---|---|---|
| `E_FLOW` | Flow declares zero states or routes without a root `state` | Declare at least one root `state` |
| `E_STATE` | Reference to undeclared state/route, or `become` used on a `route` / `push` used on a root `state` | Match declared `state` (`become`) vs `route` (`push`) |
| `E_STATE_PAYLOAD` | Missing or mismatched payload argument for parameterised state/route/alert | Supply the declared payload argument |
| `E_DUP_STATE` | Duplicate state or route name in a flow | Give each state/route a unique name |
| `E_MISSING_VIEW` | Declared state or route has no corresponding `view` block | Add `view <stateName> { ... }` |
| `E_DUP_VIEW` | Duplicate `view` block for the same state/route | Keep one `view` block per state/route |
| `E_UNREACHABLE_STATE` | Declared state or route has no incoming transition or request arm | Add a transition reaching it or remove the dead state |
| `E_DUP_ACTION` | Duplicate `action`, `event`, or `request` name in a flow | Use unique names within the flow |
| `E_UNKNOWN_ACTION` | View control or alert references an undeclared action/effect | Declare the `action` or emit a valid store effect |
| `E_ACTION_ARG` | Action call arguments do not match its declared parameters | Pass matching arguments |
| `E_ILLEGAL_ACTION` | View wires an action that does not list the current state in its `from` clause | Add the state to `from` or remove the control from this view |
| `E_UNWIRED_ACTION` | Declared `action` is not triggered by any control in one of its `from` states | Wire a control to the action, remove the state from `from`, or declare it as `event` if external |
| `E_UNWIRED_REQUEST` | Declared `request` is not triggered by any control in one of its `from` states | Wire a control to trigger the request or remove the state from `from` |
| `E_DEAD_BUTTON` | `Button` or interactive control has no wired action/effect/dismiss | Wire the control to a declared action, effect, or `dismiss` |
| `E_ALERT_REF` | Action presents an undeclared `alert` or `dialog` | Declare the `alert` / `dialog` in the flow |
| `E_DUP_ALERT` | Duplicate `alert` or `dialog` name in a flow | Rename one declaration |
| `E_SHEET_REF` | Action presents an undeclared `sheet` | Declare and import the target `sheet` |
| `E_REQUEST` | Async `request` handles zero outcomes | Add at least one `on .<case> -> ...;` arm |
| `E_DUP_CASE` | Duplicate outcome arm inside a `request` | Keep one arm per outcome case |
| `E_DUP_FAILURE` | Duplicate failure case in `fails { ... }` | List each failure case once |
| `E_UNHANDLED_FAILURE` | Failure declared in `fails { ... }` lacks an `on fail .<case>` arm | Add `on fail .<failure> -> become <errorState>;` |
| `E_UNREACHABLE_FAILURE` | `on fail .<case>` arm is not listed in `fails { ... }` | Add the case to `fails { ... }` or remove the arm |
| `E_SAMPLE_UNUSED` | `sample:` clause placed on an unparameterised state, route, alert, or action | Remove `sample:` when there are no parameters to seed |
| `E_MODAL_COLLISION` | `FlowIR` model checker finds a reachable state where an external `event` can present a modal while another modal is already active | Mark the event `whenIdle` or move it to a state without competing modals |
| `E_MODAL_TRAP` | `FlowIR` model checker finds a reachable sheet, alert, or dialog with no reachable dismissal path | Add a `Button` with `action: dismiss` inside the sheet or at least one button inside the alert/dialog |
| `E_DEADLOCK_STATE` | `FlowIR` model checker finds a reachable non-terminal state (including loading/error states) that cannot return to the live root phase | Add a recovery, back, or cancel action, or declare `terminal state <name>;` if intentionally terminal |
| `E_NAV_CYCLE` | `FlowIR` model checker detects a navigation push cycle onto a route not declared `recursive` | Break the push cycle or declare `recursive route <name>` if unbounded drill-down is intended |
| `E_REQUEST_REENTRANT` | Async `request` lists its own pending state in its `from` states, allowing self-reentrant re-entry | Remove the pending state from the request's `from` list |
| `E_STATE_SPACE_LIMIT` | `FlowIR` model checker exceeds the 4,096-state finite exploration bound with an unexpanded frontier | Split the flow into smaller flows or mark unbounded drill-down routes as `recursive route` |
| `E_AFTER_DURATION` | State-owned `after <ms>ms` timer specifies a non-positive or invalid duration | Supply a positive integer duration in milliseconds (such as `after 1200ms -> become overview;`) |
| `E_AFTER_TARGET` | State-owned `after <ms>ms -> become <target>` targets an undeclared, route, or parameterised state | Target a parameterless root `state` declared in the same flow |

## 8. Protobuf Contracts, Sample Integrity, Store Contracts, Services & App Assembly (25 codes)

| Code | Trigger | Fix |
|---|---|---|
| `E_PROTO` | Unresolved `.proto` import or invalid contract index | Check relative `.proto` path and run `stebe check` / `stebe build` |
| `E_SAMPLE` | Unresolved `.textproto` sample file, unknown sample reference in `provide`, or invalid sample type | Match sample message type, name, and `.textproto` path |
| `E_DUP_ENTITY_ID` | `.textproto` sample fixture contains a duplicate or empty entity `id` | Assign a unique non-empty `id` to every entity entry in the `.textproto` file |
| `E_DANGLING_REF` | `.textproto` sample fixture contains a `*_id` foreign key pointing to a nonexistent entity `id` | Reference a valid entity `id` in the `.textproto` file |
| `E_STORE` | `store` declaration defines zero `query`, `command`, or `request` members | Declare the store's public `query`, `command`, and `request` surface |
| `E_DUP_STORE_MEMBER` | Duplicate `query`, `command`, or `request` name inside a `store` declaration | Give every member inside the `store` a unique name |
| `E_UNKNOWN_STORE_MEMBER` | Flow `action` or `alert` emits `store.<member>` that is not declared as a `command` on that `store` | Declare `command <member>(...);` inside the `store` declaration |
| `E_STORE_REQUEST_MISMATCH` | `fails { ... }` set on a flow `request` disagrees with the matching `request` declared on its `store` | Align `fails { ... }` between the `store` and `flow` declarations |
| `E_SERVICE` | Malformed `service` method declaration | Declare valid typed methods in `export service` |
| `E_UNKNOWN_SERVICE` | `needs { ... }` or `provide` references an undeclared service | Declare and import `export service <Name>` |
| `E_MISSING_PREVIEW_WORLD` | `app` omits `provide preview { ... }` | Add at least one `provide preview { ... }` world so storyboards and journeys can run deterministically |
| `E_MISSING_PROVIDER` | Required service in `needs { ... }` missing from `provide live` or a `provide preview` world | Bind every required service in `provide live` and every declared `provide preview` world |
| `E_DUP_PROVIDE` | Duplicate `provide live` or duplicate named `provide preview` world | Give each `provide` world a unique name (such as `provide preview "empty"`) |
| `E_DUP_PROVIDER` | Same service bound twice inside one `provide` block | Bind each service once per world |
| `E_APP` | `app` declares neither `root -> Flow` nor any `tab` | Declare `root -> <Flow>` or one or more `tab` entries |
| `E_DUP_TAB` | Duplicate `tab` name in `app` | Give each tab a unique name |
| `E_FLOW_REF` | `root`, `tab`, or `sheet` references an unknown flow/sheet | Import and reference a declared flow or sheet |
| `E_LAUNCH_MODEL` | `app` missing required `model <Store>` binding for Swift emission | Declare `model <Store> needs { ... };` on `app` |
| `E_UNKNOWN_VARIANT` | Requested variant name does not exist | Pass a declared variant name |
| `E_JOURNEY` | Journey references unknown start tab, unknown world/preview, or has zero steps | Reference valid tab/provider and add journey steps |
| `E_JOURNEY_STEP` | Invalid journey step target or missing capture name | Provide valid tab/action/reply/capture target |
| `E_JOURNEY_ILLEGAL` | Journey taps or emits an action illegal in the current simulated state | Sequence journey steps through legal transitions |
| `E_JOURNEY_TAP_EVENT` | Journey uses `tap` on a system `event` instead of `emit` | Use `emit <eventName>;` for external/system events |
| `E_JOURNEY_EMIT_ACTION` | Journey uses `emit` on a user `action` instead of `tap` | Use `tap <actionName>;` for user-triggered actions |
| `E_MISSING_VERIFICATION` | `.stebe` app has zero compiled `journey` blocks and zero store contract tests in `Tests/` during `stebe build` | Add at least one `journey` in your `.stebe` app or a store contract test in `Tests/Exercise<Store>.swift` (or pass `--allow-unverified` explicitly) |

## 9. Optical Layout Redliner Hard Gate (`E_OPTICAL_REDLINE` + 10 checks in `stebe build`)

Run automatically on every rendered native storyboard frame (`layout.txt` + annotated `layout.png`). Any optical **error** fails `stebe build` with exit code `1` and `error[E_OPTICAL_REDLINE]`, preserving `layout.txt` and `layout.png` for inspection:

| Code | Severity | What it catches |
|---|---|---|
| `E_OPTICAL_REDLINE` | **build error** | Hard-gate diagnostic emitted when one or more frames report any optical error below |
| `TEXT_TRUNCATED` | **error** | Rendered label clips or ellipses text inside its frame |
| `SMALL_HIT_TARGET` | **error** | Interactive control box renders below Apple's `44pt` touch-target minimum |
| `WRAPPED_BADGE` | **error** | Compact pill/badge wraps onto multiple lines |
| `TEXT_OVERLAP` | **error** | Two sibling text elements collide (`> 6x6pt` overlap) |
| `BAR_OVERLAP` | **error** | Foreground text collides with bottom tab/toolbar chrome |
| `EXCESSIVE_RAILS` | warning | Screen fragments into too many inconsistent left-alignment rails |
| `RAIL_DRIFT` | warning | Element drifts off the screen's primary alignment rail |
| `ICON_OFF_FIRST_LINE` | warning | Leading icon does not align with the first line of multi-line text |
| `ICON_TEXT_MISALIGNED` | warning | Leading icon vertical centre is off-axis from its label |
| `DIVIDER_OFF_RAIL` | warning | List/section divider inset misses the content text rail |
