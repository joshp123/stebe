#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$ROOT/.." && pwd)"
BLOOD="${BLOOD:-blood}"
WORK="$(mktemp -d /tmp/stebe-lang-verify.XXXXXX)"
cleanup() {
    if [ "${STEBE_KEEP_WORK:-0}" != "1" ] && [ -d "$WORK" ]; then
        rm -r "$WORK"
    fi
}
trap cleanup EXIT

echo "=== 1. File-size discipline check ==="
for f in "$ROOT"/src/*.blood; do
    lines=$(wc -l < "$f" | tr -d ' ')
    if [ "$lines" -gt 350 ]; then
        echo "FAIL: $f has $lines lines (> 350 limit)" >&2
        exit 1
    fi
done
for example_dir in "$ROOT"/examples/syncups "$ROOT"/examples/apple_reminders "$ROOT"/examples/flighty; do
    for f in "$example_dir"/*.stebe; do
        lines=$(wc -l < "$f" | tr -d ' ')
        is_ui=0
        if grep -qE '^(export )?(component|sheet|flow|variant|app)[[:space:]]' "$f"; then
            is_ui=1
        fi
        limit=300
        kind="data"
        if [ "$is_ui" -eq 1 ]; then
            limit=180
            kind="UI"
        fi
        if [ "$lines" -gt "$limit" ]; then
            echo "FAIL: $f has $lines lines (> $limit $kind module limit)" >&2
            exit 1
        fi
    done
done
echo "PASS: all compiler modules <= 350 lines, SyncUps, Apple Reminders & Flighty UI modules <= 180, data modules <= 300"

echo "=== 2. Blood check, lint, unit tests, and release build ==="
(
    cd "$ROOT"
    "$BLOOD" --db "$WORK/db" check --all-errors
    "$BLOOD" --db "$WORK/db" lint
    "$BLOOD" --db "$WORK/db" test
    "$BLOOD" --db "$WORK/db" build --release -o "$WORK/stebe-lang"
)

echo "=== 3. Go build and full test suite ==="
(cd "$REPO_ROOT" && go build -o "$WORK/stebe" ./cmd/stebe && go test -count=1 ./...)
export STEBE_LANG="$WORK/stebe-lang"

echo "=== 4. Canonical formatter check (stebe fmt --check) ==="
"$WORK/stebe" fmt --check "$ROOT/examples/syncups"
"$WORK/stebe" fmt --check "$ROOT/examples/apple_reminders"
"$WORK/stebe" fmt --check "$ROOT/examples/flighty"

echo "=== 5. Full native build & storyboard audit on SyncUps, Apple Reminders, and Flighty ==="
"$WORK/stebe" build "$ROOT/examples/syncups" --out "$WORK/gen_syncups"
test -x "$WORK/gen_syncups/SyncUps.app/SyncUps"
test -s "$WORK/gen_syncups/layout.png"
test -s "$WORK/gen_syncups/layout.txt"
test -s "$WORK/gen_syncups/app.sig"
grep -q "0 errors" "$WORK/gen_syncups/layout.txt"
echo "PASS: SyncUps.app, layout.png, layout.txt (0 errors), and app.sig verified"

"$WORK/stebe" build "$ROOT/examples/apple_reminders" --out "$WORK/gen_reminders"
test -x "$WORK/gen_reminders/AppleReminders.app/AppleReminders"
test -s "$WORK/gen_reminders/layout.png"
test -s "$WORK/gen_reminders/layout.txt"
test -s "$WORK/gen_reminders/app.sig"
grep -q "0 errors, 0 warnings" "$WORK/gen_reminders/layout.txt"
if grep -rn "import SwiftUI" "$ROOT/examples/apple_reminders/"; then
    echo "FAIL: hand-written SwiftUI import found in apple_reminders" >&2
    exit 1
fi
echo "PASS: AppleReminders.app, layout.png, layout.txt (0 errors, 0 warnings), zero SwiftUI imports, and app.sig verified"

"$WORK/stebe" build "$ROOT/examples/flighty" --out "$WORK/gen_flighty"
test -x "$WORK/gen_flighty/Flighty.app/Flighty"
test -s "$WORK/gen_flighty/layout.png"
test -s "$WORK/gen_flighty/layout.txt"
test -s "$WORK/gen_flighty/app.sig"
grep -q "0 errors, 0 warnings" "$WORK/gen_flighty/layout.txt"
if grep -rn "import SwiftUI" "$ROOT/examples/flighty/"; then
    echo "FAIL: hand-written SwiftUI import found in flighty" >&2
    exit 1
fi
echo "PASS: Flighty.app, layout.png, layout.txt (0 errors, 0 warnings), zero SwiftUI imports, and app.sig verified"

echo "=== 6. Signature index, map, and impact checks ==="
"$WORK/stebe" sig "$ROOT/examples/syncups" > "$WORK/syncups.sig"
grep -q "service SchemaAndWorld.Clock" "$WORK/syncups.sig"
grep -q "palette DesignSystem.SyncUpPalette" "$WORK/syncups.sig"
grep -q "flow SyncUpsFlow.SyncUpsMainFlow" "$WORK/syncups.sig"
"$WORK/stebe" map "$ROOT/examples/syncups" | grep -q "SwipeAction SyncCopy.editLabel -> sheet SyncUpFormSheet"
"$WORK/stebe" map "$ROOT/examples/syncups" | grep -q "ToolbarButton SyncCopy.editLabel -> sheet SyncUpFormSheet"
"$WORK/stebe" map "$ROOT/examples/syncups" | grep -q "request reloadSyncUps"
"$WORK/stebe" impact "$ROOT/examples/syncups" SyncUpFormSheet | grep -q "SyncUpsFlow.SyncUpsMainFlow"
"$WORK/stebe" impact "$ROOT/examples/syncups" SyncUpFormSheet.SyncUpFormSheet | grep -q "SyncUpsFlow.SyncUpsMainFlow"
"$WORK/stebe" impact "$ROOT/examples/syncups" openEditSyncUp | grep -q "(3 direct callers)"
"$WORK/stebe" impact "$ROOT/examples/syncups" SyncUpsFlow.SyncUpsMainFlow.openEditSyncUp | grep -q "(3 direct callers)"
"$WORK/stebe" impact "$ROOT/examples/syncups" SyncUp | grep -q "editor SyncUpFormSheet.SyncUpFormSheet"
"$WORK/stebe" impact "$ROOT/examples/syncups" SyncUp | grep -q "SyncUpsFlow.SyncUpsMainFlow.list"
"$WORK/stebe" impact "$ROOT/examples/syncups" SyncUp | grep -q "SyncUpsFlow.SyncUpsMainFlow.detail"
"$WORK/stebe" sig "$ROOT/examples/apple_reminders" > "$WORK/reminders.sig"
grep -q "service SchemaAndWorld.Clock" "$WORK/reminders.sig"
grep -q "palette DesignSystem.ReminderListPalette" "$WORK/reminders.sig"
grep -q "flow RemindersFlow.RemindersMainFlow" "$WORK/reminders.sig"
"$WORK/stebe" map "$ROOT/examples/apple_reminders" | grep -q "request reloadReminders"
"$WORK/stebe" impact "$ROOT/examples/apple_reminders" Reminder | grep -q "editor NewReminderSheet.NewReminderSheet"
"$WORK/stebe" impact "$ROOT/examples/apple_reminders" Reminder | grep -q "editor ReminderInspectorSheet.ReminderInspectorSheet"
"$WORK/stebe" sig "$ROOT/examples/flighty" > "$WORK/flighty.sig"
grep -q "service SchemaAndWorld.Clock" "$WORK/flighty.sig"
grep -q "flow FlightsFlow.MyFlightsFlow" "$WORK/flighty.sig"
echo "PASS: sig, map, and impact checks verified (SyncUps, Apple Reminders & Flighty)"

echo "=== 7. Structural regression gate (stebe compare) ==="
mkdir -p "$WORK/weakened_role_syncups"
cp "$ROOT/examples/syncups"/*.stebe "$ROOT/examples/syncups"/*.proto "$ROOT/examples/syncups"/*.textproto "$WORK/weakened_role_syncups/"
sed -i '' '/export role cardHeadline {/,/}/s/type: cardHead;/type: bodyRow;/' "$WORK/weakened_role_syncups/DesignSystem.stebe"
set +e
"$WORK/stebe" compare "$ROOT/examples/syncups" "$WORK/weakened_role_syncups" > "$WORK/compare_role.txt"
COMPARE_RC=$?
set -e
if [ "$COMPARE_RC" -ne 3 ]; then
    echo "FAIL: expected compare exit code 3 on weakened role, got $COMPARE_RC" >&2
    exit 1
fi
grep -q "weakened visual role DesignSystem.cardHeadline" "$WORK/compare_role.txt"
echo "PASS: compare rejected weakened visual role (exit 3)"

mkdir -p "$WORK/rewired_syncups"
cp "$ROOT/examples/syncups"/*.stebe "$ROOT/examples/syncups"/*.proto "$ROOT/examples/syncups"/*.textproto "$WORK/rewired_syncups/"
sed -i '' 's/Button(SyncCopy.editLabel, action: openEditSyncUp(syncUp));/Button(SyncCopy.editLabel, action: requestDelete(syncUp.id));/' "$WORK/rewired_syncups/SyncUpsFlow.stebe"
set +e
"$WORK/stebe" check "$WORK/rewired_syncups" > "$WORK/rewired_check.txt" 2>&1
REWIRE_CHECK_RC=$?
set -e
if [ "$REWIRE_CHECK_RC" -eq 0 ]; then
    echo "FAIL: expected check to reject unwired openEditSyncUp after Edit->Delete mutation" >&2
    exit 1
fi
grep -q "E_UNWIRED_ACTION" "$WORK/rewired_check.txt"
sed -i '' 's/action openEditSyncUp(syncUp: SyncUp) from list, detail/action openEditSyncUp(syncUp: SyncUp) from list/' "$WORK/rewired_syncups/SyncUpsFlow.stebe"
sed -i '' '/capture detailScreen;/{n;s/tap openEditSyncUp;/tap requestDelete;/;}' "$WORK/rewired_syncups/SyncUpsApp.stebe"
set +e
"$WORK/stebe" compare "$ROOT/examples/syncups" "$WORK/rewired_syncups" > "$WORK/rewired_compare.txt"
REWIRE_CMP_RC=$?
set -e
if [ "$REWIRE_CMP_RC" -ne 3 ]; then
    echo "FAIL: expected compare exit code 3 on Edit->Delete rewire, got $REWIRE_CMP_RC" >&2
    exit 1
fi
grep -q "changed/removed wired control" "$WORK/rewired_compare.txt"
echo "PASS: Edit->Delete mutation caught by both check (E_UNWIRED_ACTION) and compare (exit 3)"

mkdir -p "$WORK/reversed_sheet_syncups"
cp "$ROOT/examples/syncups"/*.stebe "$ROOT/examples/syncups"/*.proto "$ROOT/examples/syncups"/*.textproto "$WORK/reversed_sheet_syncups/"
sed -i '' 's/Button(SyncCopy.doneLabel, action: onSave(edited), dismiss);/Button(SyncCopy.doneLabel, action: dismiss);/' "$WORK/reversed_sheet_syncups/SyncUpFormSheet.stebe"
set +e
"$WORK/stebe" compare "$ROOT/examples/syncups" "$WORK/reversed_sheet_syncups" > "$WORK/sheet_compare.txt"
SHEET_CMP_RC=$?
set -e
if [ "$SHEET_CMP_RC" -ne 3 ]; then
    echo "FAIL: expected compare exit code 3 when Done drops onSave inside SyncUpFormSheet, got $SHEET_CMP_RC" >&2
    exit 1
fi
grep -q "SyncUpFormSheet.SyncUpFormSheet.sheet" "$WORK/sheet_compare.txt"
echo "PASS: compare caught reversed/broken Done action inside shared SyncUpFormSheet (exit 3)"

echo "=== 8. Decode compiled graphs with Protobuf schema ==="
test -s "$WORK/gen_syncups/app_graph.pb"
"${PROTOC:-protoc}" -I "$ROOT/proto" --decode=stebe.lang.v1.CompiledApplicationGraph \
    stebe_lang_graph.proto < "$WORK/gen_syncups/app_graph.pb" > /dev/null
test -s "$WORK/gen_reminders/app_graph.pb"
"${PROTOC:-protoc}" -I "$ROOT/proto" --decode=stebe.lang.v1.CompiledApplicationGraph \
    stebe_lang_graph.proto < "$WORK/gen_reminders/app_graph.pb" > /dev/null
test -s "$WORK/gen_flighty/app_graph.pb"
"${PROTOC:-protoc}" -I "$ROOT/proto" --decode=stebe.lang.v1.CompiledApplicationGraph \
    stebe_lang_graph.proto < "$WORK/gen_flighty/app_graph.pb" > /dev/null
echo "ALL CHECKS PASSED."
