package stebelang

import (
	"testing"

	"github.com/joshp123/stebe/gen/go/stebev1"
	"google.golang.org/protobuf/encoding/protowire"
)

func pbAppendString(b []byte, num protowire.Number, v string) []byte {
	if v == "" {
		return b
	}
	b = protowire.AppendTag(b, num, protowire.BytesType)
	return protowire.AppendString(b, v)
}

func pbAppendUint64(b []byte, num protowire.Number, v uint64) []byte {
	if v == 0 {
		return b
	}
	b = protowire.AppendTag(b, num, protowire.VarintType)
	return protowire.AppendVarint(b, v)
}

func pbAppendBool(b []byte, num protowire.Number, v bool) []byte {
	if !v {
		return b
	}
	b = protowire.AppendTag(b, num, protowire.VarintType)
	return protowire.AppendVarint(b, 1)
}

func pbAppendMsg(b []byte, num protowire.Number, sub []byte) []byte {
	b = protowire.AppendTag(b, num, protowire.BytesType)
	return protowire.AppendBytes(b, sub)
}

func encodeTestCompiledGraphBytes() []byte {
	var root []byte
	root = pbAppendString(root, 1, "SyncUps")
	root = pbAppendString(root, 2, "default")

	// Module
	var mod []byte
	mod = pbAppendString(mod, 1, "SyncUpsFlow")
	mod = pbAppendString(mod, 2, "SyncUpsFlow.stebe")
	mod = pbAppendUint64(mod, 3, 142)
	root = pbAppendMsg(root, 3, mod)

	var sheetMod []byte
	sheetMod = pbAppendString(sheetMod, 1, "SyncUpFormSheet")
	sheetMod = pbAppendString(sheetMod, 2, "SyncUpFormSheet.stebe")
	sheetMod = pbAppendUint64(sheetMod, 3, 60)
	root = pbAppendMsg(root, 3, sheetMod)

	// Components
	var formComp []byte
	formComp = pbAppendString(formComp, 1, "SyncUpFormSheet.SyncUpFormSheet")
	formComp = pbAppendString(formComp, 2, "SyncUpFormSheet")
	formComp = pbAppendBool(formComp, 3, true)
	formComp = pbAppendUint64(formComp, 8, 5)
	root = pbAppendMsg(root, 4, formComp)

	var cardComp []byte
	cardComp = pbAppendString(cardComp, 1, "SyncUpCard.SyncUpThemeCard")
	cardComp = pbAppendString(cardComp, 2, "SyncUpCard")
	cardComp = pbAppendBool(cardComp, 3, true)
	cardComp = pbAppendUint64(cardComp, 8, 12)
	root = pbAppendMsg(root, 4, cardComp)

	// Flow
	var flow []byte
	flow = pbAppendString(flow, 1, "SyncUpsFlow.SyncUpsMainFlow")
	flow = pbAppendString(flow, 2, "SyncUpsFlow")
	flow = pbAppendBool(flow, 3, true)
	flow = pbAppendString(flow, 4, "list")
	for _, st := range []string{"list", "loadingSyncUps", "listLoadError", "detail", "recording"} {
		flow = pbAppendString(flow, 5, st)
	}

	addTrans := func(action, kind string, from []string, target, outcome string, line uint64) {
		var tr []byte
		tr = pbAppendString(tr, 1, action)
		tr = pbAppendString(tr, 2, kind)
		for _, f := range from {
			tr = pbAppendString(tr, 3, f)
		}
		tr = pbAppendString(tr, 4, target)
		tr = pbAppendString(tr, 5, outcome)
		tr = pbAppendUint64(tr, 6, line)
		flow = pbAppendMsg(flow, 6, tr)
	}
	addTrans("openDetail", "push", []string{"list"}, "detail", "", 55)
	addTrans("startMeeting", "push", []string{"detail"}, "recording", "", 64)
	addTrans("openNewSyncUp", "sheet", []string{"list", "listLoadError"}, "SyncUpFormSheet", "", 56)
	addTrans("openEditSyncUp", "sheet", []string{"list", "detail"}, "SyncUpFormSheet", "", 59)
	addTrans("requestDelete", "alert", []string{"detail"}, "deleteConfirm", "", 63)
	addTrans("showSpeechDenied", "event_alert", []string{"detail"}, "speechDenied", "", 65)
	addTrans("reloadSyncUps", "request", []string{"list", "listLoadError"}, "listLoadError", "failed", 51)

	flow = pbAppendString(flow, 7, "SyncUpCard.SyncUpThemeCard")
	flow = pbAppendString(flow, 8, "DesignSystem.rowLabel")
	flow = pbAppendUint64(flow, 9, 14)

	var wc []byte
	wc = pbAppendString(wc, 1, "detail")
	wc = pbAppendString(wc, 2, "Button")
	wc = pbAppendString(wc, 3, "SyncCopy.deleteLabel")
	wc = pbAppendString(wc, 4, "requestDelete")
	wc = pbAppendString(wc, 6, "alert")
	wc = pbAppendString(wc, 7, "deleteConfirm")
	wc = pbAppendUint64(wc, 8, 121)
	flow = pbAppendMsg(flow, 10, wc)

	root = pbAppendMsg(root, 5, flow)

	// Role
	var role []byte
	role = pbAppendString(role, 1, "DesignSystem.rowLabel")
	role = pbAppendString(role, 2, "body")
	role = pbAppendUint64(role, 4, 17)
	root = pbAppendMsg(root, 6, role)

	// Worlds
	var w1 []byte
	w1 = pbAppendString(w1, 1, "defaultWorld")
	w1 = pbAppendString(w1, 2, "SyncUpsStore.sampleStore")
	root = pbAppendMsg(root, 7, w1)

	return root
}

func TestDecodeAndTranslateCompiledGraphContract(t *testing.T) {
	raw := encodeTestCompiledGraphBytes()
	cg, err := DecodeCompiledGraph(raw)
	if err != nil {
		t.Fatalf("DecodeCompiledGraph failed: %v", err)
	}
	if cg.AppName != "SyncUps" || len(cg.Flows) != 1 || len(cg.Worlds) != 1 {
		t.Fatalf("unexpected decoded graph: app=%q flows=%d worlds=%d", cg.AppName, len(cg.Flows), len(cg.Worlds))
	}

	graph, scenarios := BuildScreenGraphFromCompiled(cg, "/tmp/syncups", "deadbeef1234", "b-test-1", 1700000000000, false)
	if graph.AppDisplayName != "SyncUps" {
		t.Fatalf("AppDisplayName = %q, want SyncUps", graph.AppDisplayName)
	}
	if scenarios.DefaultScenarioId != "defaultWorld" || len(scenarios.Scenarios) != 1 {
		t.Fatalf("unexpected scenario manifest: default=%q count=%d", scenarios.DefaultScenarioId, len(scenarios.Scenarios))
	}
	if len(graph.Regions) != 1 || graph.Regions[0].RegionId != "SyncUpsMainFlow" {
		t.Fatalf("unexpected regions: %+v", graph.Regions)
	}
	if len(graph.NamedFlows) != 1 || graph.NamedFlows[0].FlowId != "SyncUpsMainFlow" {
		t.Fatalf("unexpected named flows: %+v", graph.NamedFlows)
	}

	siteMap := map[string]*stebev1.ScreenSiteDefinition{}
	for _, s := range graph.ScreenSites {
		siteMap[s.ScreenSiteId] = s
	}

	wantSites := map[string]string{
		"SyncUpsMainFlow.list":                 "root_screen",
		"SyncUpsMainFlow.loadingSyncUps":       "root_screen",
		"SyncUpsMainFlow.listLoadError":        "root_screen",
		"SyncUpsMainFlow.detail":               "pushed_detail",
		"SyncUpsMainFlow.recording":            "pushed_detail",
		"SyncUpsMainFlow.sheet.openNewSyncUp":  "modal_sheet",
		"SyncUpsMainFlow.sheet.openEditSyncUp": "modal_sheet",
		"SyncUpsMainFlow.alert.deleteConfirm":  "modal_sheet",
		"SyncUpsMainFlow.alert.speechDenied":   "modal_sheet",
	}
	for id, wantKind := range wantSites {
		site, ok := siteMap[id]
		if !ok {
			t.Fatalf("missing expected screenSiteId %q in graph", id)
		}
		if site.PresentationKind != wantKind {
			t.Fatalf("site %q presentation_kind = %q, want %q", id, site.PresentationKind, wantKind)
		}
		if len(site.StackedStates) != 1 || site.StackedStates[0].StateId != "defaultWorld" {
			t.Fatalf("site %q stacked states = %+v, want [defaultWorld]", id, site.StackedStates)
		}
	}

	// Verify SyncUpFormSheet is marked shared across openNewSyncUp and openEditSyncUp sheets.
	foundSharedForm := false
	for _, c := range graph.ReusableComponents {
		if c.ComponentName == "SyncUpFormSheet" {
			foundSharedForm = c.IsSharedAcrossScreens && len(c.UsedInScreenSiteIds) == 2
		}
	}
	if !foundSharedForm {
		t.Fatalf("expected SyncUpFormSheet to be tracked as shared across 2 sheet sites: %+v", graph.ReusableComponents)
	}

	// Verify TransitionEdges wire detail -> alert.deleteConfirm with cleaned wired-control label "Delete".
	foundDeleteEdge := false
	for _, e := range graph.TransitionEdges {
		if e.SourceScreenSiteId == "SyncUpsMainFlow.detail" &&
			e.TargetScreenSiteId == "SyncUpsMainFlow.alert.deleteConfirm" &&
			e.SourceStateId == "defaultWorld" &&
			e.TargetStateId == "defaultWorld" {
			foundDeleteEdge = true
			if e.HumanLabel != "Delete" {
				t.Fatalf("delete edge HumanLabel = %q, want Delete", e.HumanLabel)
			}
		}
	}
	if !foundDeleteEdge {
		t.Fatalf("missing transition edge detail -> alert.deleteConfirm")
	}

	// Verify ReconcileGraphWithRenderedArtifacts binds TriggerFramePt from rendered element boxes.
	refs := []*stebev1.RenderedScreenFragmentRef{
		{
			ScreenSiteId:       "SyncUpsMainFlow.detail",
			StateId:            "defaultWorld",
			DeviceProfileId:    "iphone-17-pro",
			Appearance:         "light",
			DynamicTypeSize:    "default",
			ScenarioId:         "defaultWorld",
			ReferencePngPath:   "renders/SyncUpsMainFlow.detail__defaultWorld.reference.png",
			ElementBoxesPbPath: "renders/SyncUpsMainFlow.detail__defaultWorld.element_boxes.pb",
		},
	}
	boxes := map[string]*stebev1.RenderedScreenElementBoxes{
		"SyncUpsMainFlow.detail|defaultWorld": {
			ScreenSiteId: "SyncUpsMainFlow.detail",
			StateId:      "defaultWorld",
			Elements: []*stebev1.RenderedElementBox{
				{
					NodeId:        "delete-btn",
					RenderedText:  "Delete",
					IsInteractive: true,
					FramePt:       &stebev1.RectPoints{X: 20, Y: 620, Width: 362, Height: 48},
				},
			},
		},
	}
	ReconcileGraphWithRenderedArtifacts(graph, scenarios, refs, boxes)

	var matchedTrigger *stebev1.RectPoints
	for _, e := range graph.TransitionEdges {
		if e.SourceScreenSiteId == "SyncUpsMainFlow.detail" && e.TargetScreenSiteId == "SyncUpsMainFlow.alert.deleteConfirm" {
			matchedTrigger = e.TriggerFramePt
		}
	}
	if matchedTrigger == nil || matchedTrigger.Y != 620 || matchedTrigger.Height != 48 {
		t.Fatalf("expected delete edge TriggerFramePt to bind from element boxes, got %+v", matchedTrigger)
	}
}
