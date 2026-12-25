package stebelang

import (
	"fmt"
	"os"

	"google.golang.org/protobuf/encoding/protowire"
)

// CompiledApplicationGraph mirrors `stebe.lang.v1.CompiledApplicationGraph` from `lang/proto/stebe_lang_graph.proto`.
type CompiledApplicationGraph struct {
	AppName           string
	ActiveVariant     string
	Modules           []CompiledModule
	Components        []CompiledComponent
	Flows             []CompiledFlow
	Roles             []CompiledRole
	Worlds            []CompiledWorld
	Journeys          []CompiledJourney
	ProtoMessages     []CompiledProtoMessage
	Samples           []CompiledSampleData
	Appearance        string
	RootFlow          string
	Tabs              []CompiledTab
	StoryboardScreens []CompiledStoryboardScreen
}

type CompiledModule struct {
	Name      string
	FilePath  string
	LineCount uint64
	Imports   []string
	Exports   []string
}

type CompiledComponent struct {
	QualifiedName    string
	ModuleName       string
	Exported         bool
	RequiredSlots    []string
	UsedRoles        []string
	CalledComponents []string
	VariantNames     []string
	Line             uint64
	WiredControls    []CompiledWiredControl
}

type CompiledFlow struct {
	QualifiedName  string
	ModuleName     string
	Exported       bool
	InitialState   string
	States         []string
	Transitions    []CompiledTransition
	UsedComponents []string
	UsedRoles      []string
	Line           uint64
	WiredControls  []CompiledWiredControl
	StateDecls     []CompiledStateDecl
	AlertDecls     []CompiledAlertDecl
	SheetDecls     []CompiledSheetActionDecl
}

type CompiledStateDecl struct {
	Name           string
	IsRoute        bool
	ParamType      string
	SampleExpr     string
	Line           uint64
	UsedComponents []string
	UsedRoles      []string
}

type CompiledAlertDecl struct {
	Name        string
	IsDialog    bool
	ParamType   string
	SampleExpr  string
	TitleExpr   string
	MessageExpr string
	FromStates  []string
	Line        uint64
}

type CompiledSheetActionDecl struct {
	ActionName string
	SheetName  string
	ParamType  string
	SampleExpr string
	FromStates []string
	IsEvent    bool
	Line       uint64
}

type CompiledTab struct {
	Name              string
	TitleExpr         string
	IconExpr          string
	FlowQualifiedName string
}

type CompiledStoryboardScreen struct {
	ScreenSiteID        string
	FlowQualifiedName   string
	FlowName            string
	Name                string
	PresentationKind    string
	DisplayTitle        string
	TargetComponent     string
	CallerScreenSiteIDs []string
	Line                uint64
	HasStoryboardJob    bool
}

type CompiledWiredControl struct {
	FromState   string
	ControlKind string
	LabelExpr   string
	ActionName  string
	ActionArg   string
	TargetKind  string
	TargetName  string
	Line        uint64
}

type CompiledTransition struct {
	ActionName  string
	Kind        string
	FromStates  []string
	TargetState string
	OutcomeCase string
	Line        uint64
}

type CompiledRole struct {
	QualifiedName string
	TypeToken     string
	TypeRank      uint64
	PointSize     uint64
	ColorToken    string
	FillToken     string
	MinHitPt      uint64
}

type CompiledWorld struct {
	Name        string
	FixtureExpr string
}

type CompiledJourney struct {
	Name      string
	StartTab  string
	WorldName string
	Steps     []string
}

type CompiledProtoMessage struct {
	ProtoFile   string
	PackageName string
	MessageName string
	FieldNames  []string
}

type CompiledSampleData struct {
	SampleName  string
	MessageName string
	RelPath     string
	EntityType  string
	EntityIDs   []string
}

// DecodeCompiledGraphFile reads and decodes `<stagingDir>/app_graph.pb`.
func DecodeCompiledGraphFile(path string) (*CompiledApplicationGraph, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read %s: %w", path, err)
	}
	return DecodeCompiledGraph(raw)
}

func walkProtoFields(msgName string, b []byte, fn func(num protowire.Number, typ protowire.Type, rest []byte) (int, error)) error {
	for len(b) > 0 {
		num, typ, n := protowire.ConsumeTag(b)
		if n < 0 {
			return fmt.Errorf("decode %s tag: %w", msgName, protowire.ParseError(n))
		}
		b = b[n:]
		consumed, err := fn(num, typ, b)
		if err != nil {
			return err
		}
		if consumed == 0 {
			consumed = protowire.ConsumeFieldValue(num, typ, b)
			if consumed < 0 {
				return fmt.Errorf("skip %s field %d: %w", msgName, num, protowire.ParseError(consumed))
			}
		}
		b = b[consumed:]
	}
	return nil
}

func takeString(b []byte, dst *string) (int, error) {
	v, n := protowire.ConsumeString(b)
	if n < 0 {
		return 0, protowire.ParseError(n)
	}
	*dst = v
	return n, nil
}

func appendString(b []byte, dst *[]string) (int, error) {
	v, n := protowire.ConsumeString(b)
	if n < 0 {
		return 0, protowire.ParseError(n)
	}
	*dst = append(*dst, v)
	return n, nil
}

func takeUint64(b []byte, dst *uint64) (int, error) {
	v, n := protowire.ConsumeVarint(b)
	if n < 0 {
		return 0, protowire.ParseError(n)
	}
	*dst = v
	return n, nil
}

func takeBool(b []byte, dst *bool) (int, error) {
	v, n := protowire.ConsumeVarint(b)
	if n < 0 {
		return 0, protowire.ParseError(n)
	}
	*dst = v != 0
	return n, nil
}

func takeBytes(b []byte) ([]byte, int, error) {
	raw, n := protowire.ConsumeBytes(b)
	if n < 0 {
		return nil, 0, protowire.ParseError(n)
	}
	return raw, n, nil
}

// DecodeCompiledGraph decodes proto3 wire bytes for `stebe.lang.v1.CompiledApplicationGraph`.
func DecodeCompiledGraph(raw []byte) (*CompiledApplicationGraph, error) {
	var out CompiledApplicationGraph
	err := walkProtoFields("CompiledApplicationGraph", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.AppName)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.ActiveVariant)
		case num == 3 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			m, err := decodeCompiledModule(sub)
			if err != nil {
				return 0, err
			}
			out.Modules = append(out.Modules, m)
			return n, nil
		case num == 4 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			c, err := decodeCompiledComponent(sub)
			if err != nil {
				return 0, err
			}
			out.Components = append(out.Components, c)
			return n, nil
		case num == 5 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			f, err := decodeCompiledFlow(sub)
			if err != nil {
				return 0, err
			}
			out.Flows = append(out.Flows, f)
			return n, nil
		case num == 6 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			r, err := decodeCompiledRole(sub)
			if err != nil {
				return 0, err
			}
			out.Roles = append(out.Roles, r)
			return n, nil
		case num == 7 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			w, err := decodeCompiledWorld(sub)
			if err != nil {
				return 0, err
			}
			out.Worlds = append(out.Worlds, w)
			return n, nil
		case num == 8 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			j, err := decodeCompiledJourney(sub)
			if err != nil {
				return 0, err
			}
			out.Journeys = append(out.Journeys, j)
			return n, nil
		case num == 9 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			pm, err := decodeCompiledProtoMessage(sub)
			if err != nil {
				return 0, err
			}
			out.ProtoMessages = append(out.ProtoMessages, pm)
			return n, nil
		case num == 10 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			sd, err := decodeCompiledSampleData(sub)
			if err != nil {
				return 0, err
			}
			out.Samples = append(out.Samples, sd)
			return n, nil
		case num == 11 && typ == protowire.BytesType:
			return takeString(b, &out.Appearance)
		case num == 12 && typ == protowire.BytesType:
			return takeString(b, &out.RootFlow)
		case num == 13 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			t, err := decodeCompiledTab(sub)
			if err != nil {
				return 0, err
			}
			out.Tabs = append(out.Tabs, t)
			return n, nil
		case num == 14 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			sc, err := decodeCompiledStoryboardScreen(sub)
			if err != nil {
				return 0, err
			}
			out.StoryboardScreens = append(out.StoryboardScreens, sc)
			return n, nil
		}
		return 0, nil
	})
	if err != nil {
		return nil, err
	}
	return &out, nil
}

func decodeCompiledModule(raw []byte) (CompiledModule, error) {
	var out CompiledModule
	err := walkProtoFields("CompiledModule", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.Name)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.FilePath)
		case num == 3 && typ == protowire.VarintType:
			return takeUint64(b, &out.LineCount)
		case num == 4 && typ == protowire.BytesType:
			return appendString(b, &out.Imports)
		case num == 5 && typ == protowire.BytesType:
			return appendString(b, &out.Exports)
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledComponent(raw []byte) (CompiledComponent, error) {
	var out CompiledComponent
	err := walkProtoFields("CompiledComponent", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.QualifiedName)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.ModuleName)
		case num == 3 && typ == protowire.VarintType:
			return takeBool(b, &out.Exported)
		case num == 4 && typ == protowire.BytesType:
			return appendString(b, &out.RequiredSlots)
		case num == 5 && typ == protowire.BytesType:
			return appendString(b, &out.UsedRoles)
		case num == 6 && typ == protowire.BytesType:
			return appendString(b, &out.CalledComponents)
		case num == 7 && typ == protowire.BytesType:
			return appendString(b, &out.VariantNames)
		case num == 8 && typ == protowire.VarintType:
			return takeUint64(b, &out.Line)
		case num == 9 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			wc, err := decodeCompiledWiredControl(sub)
			if err != nil {
				return 0, err
			}
			out.WiredControls = append(out.WiredControls, wc)
			return n, nil
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledFlow(raw []byte) (CompiledFlow, error) {
	var out CompiledFlow
	err := walkProtoFields("CompiledFlow", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.QualifiedName)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.ModuleName)
		case num == 3 && typ == protowire.VarintType:
			return takeBool(b, &out.Exported)
		case num == 4 && typ == protowire.BytesType:
			return takeString(b, &out.InitialState)
		case num == 5 && typ == protowire.BytesType:
			return appendString(b, &out.States)
		case num == 6 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			tr, err := decodeCompiledTransition(sub)
			if err != nil {
				return 0, err
			}
			out.Transitions = append(out.Transitions, tr)
			return n, nil
		case num == 7 && typ == protowire.BytesType:
			return appendString(b, &out.UsedComponents)
		case num == 8 && typ == protowire.BytesType:
			return appendString(b, &out.UsedRoles)
		case num == 9 && typ == protowire.VarintType:
			return takeUint64(b, &out.Line)
		case num == 10 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			wc, err := decodeCompiledWiredControl(sub)
			if err != nil {
				return 0, err
			}
			out.WiredControls = append(out.WiredControls, wc)
			return n, nil
		case num == 11 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			sd, err := decodeCompiledStateDecl(sub)
			if err != nil {
				return 0, err
			}
			out.StateDecls = append(out.StateDecls, sd)
			return n, nil
		case num == 12 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			ad, err := decodeCompiledAlertDecl(sub)
			if err != nil {
				return 0, err
			}
			out.AlertDecls = append(out.AlertDecls, ad)
			return n, nil
		case num == 13 && typ == protowire.BytesType:
			sub, n, err := takeBytes(b)
			if err != nil {
				return 0, err
			}
			sh, err := decodeCompiledSheetActionDecl(sub)
			if err != nil {
				return 0, err
			}
			out.SheetDecls = append(out.SheetDecls, sh)
			return n, nil
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledStateDecl(raw []byte) (CompiledStateDecl, error) {
	var out CompiledStateDecl
	err := walkProtoFields("CompiledStateDecl", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.Name)
		case num == 2 && typ == protowire.VarintType:
			return takeBool(b, &out.IsRoute)
		case num == 3 && typ == protowire.BytesType:
			return takeString(b, &out.ParamType)
		case num == 4 && typ == protowire.BytesType:
			return takeString(b, &out.SampleExpr)
		case num == 5 && typ == protowire.VarintType:
			return takeUint64(b, &out.Line)
		case num == 6 && typ == protowire.BytesType:
			return appendString(b, &out.UsedComponents)
		case num == 7 && typ == protowire.BytesType:
			return appendString(b, &out.UsedRoles)
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledAlertDecl(raw []byte) (CompiledAlertDecl, error) {
	var out CompiledAlertDecl
	err := walkProtoFields("CompiledAlertDecl", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.Name)
		case num == 2 && typ == protowire.VarintType:
			return takeBool(b, &out.IsDialog)
		case num == 3 && typ == protowire.BytesType:
			return takeString(b, &out.ParamType)
		case num == 4 && typ == protowire.BytesType:
			return takeString(b, &out.SampleExpr)
		case num == 5 && typ == protowire.BytesType:
			return takeString(b, &out.TitleExpr)
		case num == 6 && typ == protowire.BytesType:
			return takeString(b, &out.MessageExpr)
		case num == 7 && typ == protowire.BytesType:
			return appendString(b, &out.FromStates)
		case num == 8 && typ == protowire.VarintType:
			return takeUint64(b, &out.Line)
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledSheetActionDecl(raw []byte) (CompiledSheetActionDecl, error) {
	var out CompiledSheetActionDecl
	err := walkProtoFields("CompiledSheetActionDecl", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.ActionName)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.SheetName)
		case num == 3 && typ == protowire.BytesType:
			return takeString(b, &out.ParamType)
		case num == 4 && typ == protowire.BytesType:
			return takeString(b, &out.SampleExpr)
		case num == 5 && typ == protowire.BytesType:
			return appendString(b, &out.FromStates)
		case num == 6 && typ == protowire.VarintType:
			return takeBool(b, &out.IsEvent)
		case num == 7 && typ == protowire.VarintType:
			return takeUint64(b, &out.Line)
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledTab(raw []byte) (CompiledTab, error) {
	var out CompiledTab
	err := walkProtoFields("CompiledTab", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.Name)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.TitleExpr)
		case num == 3 && typ == protowire.BytesType:
			return takeString(b, &out.IconExpr)
		case num == 4 && typ == protowire.BytesType:
			return takeString(b, &out.FlowQualifiedName)
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledStoryboardScreen(raw []byte) (CompiledStoryboardScreen, error) {
	var out CompiledStoryboardScreen
	err := walkProtoFields("CompiledStoryboardScreen", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.ScreenSiteID)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.FlowQualifiedName)
		case num == 3 && typ == protowire.BytesType:
			return takeString(b, &out.FlowName)
		case num == 4 && typ == protowire.BytesType:
			return takeString(b, &out.Name)
		case num == 5 && typ == protowire.BytesType:
			return takeString(b, &out.PresentationKind)
		case num == 6 && typ == protowire.BytesType:
			return takeString(b, &out.DisplayTitle)
		case num == 7 && typ == protowire.BytesType:
			return takeString(b, &out.TargetComponent)
		case num == 8 && typ == protowire.BytesType:
			return appendString(b, &out.CallerScreenSiteIDs)
		case num == 9 && typ == protowire.VarintType:
			return takeUint64(b, &out.Line)
		case num == 10 && typ == protowire.VarintType:
			return takeBool(b, &out.HasStoryboardJob)
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledWiredControl(raw []byte) (CompiledWiredControl, error) {
	var out CompiledWiredControl
	err := walkProtoFields("CompiledWiredControl", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.FromState)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.ControlKind)
		case num == 3 && typ == protowire.BytesType:
			return takeString(b, &out.LabelExpr)
		case num == 4 && typ == protowire.BytesType:
			return takeString(b, &out.ActionName)
		case num == 5 && typ == protowire.BytesType:
			return takeString(b, &out.ActionArg)
		case num == 6 && typ == protowire.BytesType:
			return takeString(b, &out.TargetKind)
		case num == 7 && typ == protowire.BytesType:
			return takeString(b, &out.TargetName)
		case num == 8 && typ == protowire.VarintType:
			return takeUint64(b, &out.Line)
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledTransition(raw []byte) (CompiledTransition, error) {
	var out CompiledTransition
	err := walkProtoFields("CompiledTransition", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.ActionName)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.Kind)
		case num == 3 && typ == protowire.BytesType:
			return appendString(b, &out.FromStates)
		case num == 4 && typ == protowire.BytesType:
			return takeString(b, &out.TargetState)
		case num == 5 && typ == protowire.BytesType:
			return takeString(b, &out.OutcomeCase)
		case num == 6 && typ == protowire.VarintType:
			return takeUint64(b, &out.Line)
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledRole(raw []byte) (CompiledRole, error) {
	var out CompiledRole
	err := walkProtoFields("CompiledRole", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.QualifiedName)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.TypeToken)
		case num == 3 && typ == protowire.VarintType:
			return takeUint64(b, &out.TypeRank)
		case num == 4 && typ == protowire.VarintType:
			return takeUint64(b, &out.PointSize)
		case num == 5 && typ == protowire.BytesType:
			return takeString(b, &out.ColorToken)
		case num == 6 && typ == protowire.BytesType:
			return takeString(b, &out.FillToken)
		case num == 7 && typ == protowire.VarintType:
			return takeUint64(b, &out.MinHitPt)
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledWorld(raw []byte) (CompiledWorld, error) {
	var out CompiledWorld
	err := walkProtoFields("CompiledWorld", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.Name)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.FixtureExpr)
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledJourney(raw []byte) (CompiledJourney, error) {
	var out CompiledJourney
	err := walkProtoFields("CompiledJourney", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.Name)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.StartTab)
		case num == 3 && typ == protowire.BytesType:
			return takeString(b, &out.WorldName)
		case num == 4 && typ == protowire.BytesType:
			return appendString(b, &out.Steps)
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledProtoMessage(raw []byte) (CompiledProtoMessage, error) {
	var out CompiledProtoMessage
	err := walkProtoFields("CompiledProtoMessage", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.ProtoFile)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.PackageName)
		case num == 3 && typ == protowire.BytesType:
			return takeString(b, &out.MessageName)
		case num == 4 && typ == protowire.BytesType:
			return appendString(b, &out.FieldNames)
		}
		return 0, nil
	})
	return out, err
}

func decodeCompiledSampleData(raw []byte) (CompiledSampleData, error) {
	var out CompiledSampleData
	err := walkProtoFields("CompiledSampleData", raw, func(num protowire.Number, typ protowire.Type, b []byte) (int, error) {
		switch {
		case num == 1 && typ == protowire.BytesType:
			return takeString(b, &out.SampleName)
		case num == 2 && typ == protowire.BytesType:
			return takeString(b, &out.MessageName)
		case num == 3 && typ == protowire.BytesType:
			return takeString(b, &out.RelPath)
		case num == 4 && typ == protowire.BytesType:
			return takeString(b, &out.EntityType)
		case num == 5 && typ == protowire.BytesType:
			return appendString(b, &out.EntityIDs)
		}
		return 0, nil
	})
	return out, err
}
