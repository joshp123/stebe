// Package stebelang drives the Blood front end and the native tools it depends on.
package stebelang

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"google.golang.org/protobuf/encoding/prototext"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/reflect/protodesc"
	"google.golang.org/protobuf/reflect/protoreflect"
	"google.golang.org/protobuf/types/descriptorpb"
	"google.golang.org/protobuf/types/dynamicpb"
)

// The private driver/Blood boundary carries resolved names. Neither the app
// nor the viewer consumes this index. The app contract stays a descriptor set.
type dependencies struct {
	Schemas []string
	Samples []struct {
		Name, Message, Path string
		Exported            bool
	}
}
type contractIndex struct {
	Schemas []schemaIndex `json:"schemas"`
	Samples []sampleIndex `json:"samples"`
}
type enumDeclIndex struct {
	Name  string   `json:"name"`
	Cases []string `json:"cases"`
}
type schemaIndex struct {
	Path      string          `json:"rel_path"`
	Package   string          `json:"package_name"`
	Enums     []string        `json:"enums"`
	EnumDecls []enumDeclIndex `json:"enum_decls"`
	Messages  []messageIndex  `json:"messages"`
}
type messageIndex struct {
	Name   string   `json:"name"`
	Fields []string `json:"fields"`
}
type entityRefIndex struct {
	EntityType string `json:"entity_type"`
	EntityID   string `json:"entity_id"`
	FieldName  string `json:"field_name"`
	TargetID   string `json:"target_id"`
}
type sampleIndex struct {
	Name      string           `json:"name"`
	Message   string           `json:"message"`
	Path      string           `json:"path"`
	Summaries []entitySummary  `json:"summaries"`
	Refs      []entityRefIndex `json:"refs"`
}
type entitySummary struct {
	Type string   `json:"entity_type"`
	IDs  []string `json:"entity_ids"`
}

func resolveContracts(source, work, output string, deps dependencies) error {
	if len(deps.Schemas) == 0 && len(deps.Samples) == 0 {
		return nil
	}
	if len(deps.Schemas) == 0 {
		return fmt.Errorf("a sample needs an imported .proto schema")
	}
	for _, path := range deps.Schemas {
		if !filepath.IsLocal(path) || strings.HasPrefix(path, "-") || strings.HasPrefix(path, "@") || filepath.Clean(path) != path || filepath.Ext(path) != ".proto" {
			return fmt.Errorf("invalid schema import %q", path)
		}
	}
	slices.Sort(deps.Schemas)
	out := filepath.Join(output, "proto")
	if err := os.MkdirAll(out, 0755); err != nil {
		return err
	}
	descriptors := filepath.Join(out, "app.protoset")
	args := []string{"--proto_path=.", "--include_imports", "--descriptor_set_out=" + descriptors}
	compiler := exec.Command(tool("PROTOC", "protoc"), append(args, slices.Compact(deps.Schemas)...)...)
	compiler.Dir = source
	if log, err := compiler.CombinedOutput(); err != nil {
		return fmt.Errorf("compile app schemas: %w\n%s", err, log)
	}
	raw, err := os.ReadFile(descriptors)
	if err != nil {
		return err
	}
	var set descriptorpb.FileDescriptorSet
	if err := proto.Unmarshal(raw, &set); err != nil {
		return err
	}
	files, err := protodesc.NewFiles(&set)
	if err != nil {
		return err
	}
	idx := contractIndex{Schemas: []schemaIndex{}, Samples: []sampleIndex{}}
	types := make(map[string]protoreflect.MessageDescriptor)
	var swift bytes.Buffer
	swift.WriteString("// Generated from app.protoset and checked sample messages.\nimport Foundation\n\n")
	for _, file := range set.File {
		fd, err := files.FindFileByPath(file.GetName())
		if err != nil {
			return err
		}
		schema, err := projectSchema(&swift, fd, types)
		if err != nil {
			return fmt.Errorf("%s: %w", fd.Path(), err)
		}
		idx.Schemas = append(idx.Schemas, schema)
		if err := copySource(source, out, fd.Path()); err != nil {
			return err
		}
	}
	seen := map[string]bool{}
	for _, s := range deps.Samples {
		if seen[s.Name] {
			return fmt.Errorf("duplicate sample name %s", s.Name)
		}
		seen[s.Name] = true
		if !filepath.IsLocal(s.Path) || filepath.Ext(s.Path) != ".textproto" {
			return fmt.Errorf("invalid sample path %q", s.Path)
		}
		md := types[s.Message]
		if md == nil {
			return fmt.Errorf("%s: unknown message %s", s.Path, s.Message)
		}
		data, err := os.ReadFile(filepath.Join(source, s.Path))
		if err != nil {
			return err
		}
		msg := dynamicpb.NewMessage(md)
		if err := prototext.Unmarshal(data, msg); err != nil {
			return fmt.Errorf("%s: %w", s.Path, err)
		}
		sample := sampleIndex{s.Name, s.Message, s.Path, []entitySummary{}, []entityRefIndex{}}
		visibility := "internal"
		if s.Exported {
			visibility = "public"
		}
		fmt.Fprintf(&swift, "%s enum StebeSample_%s {\n    public static let value = ", visibility, s.Name)
		if err := sample.writeMessage(&swift, msg, 1); err != nil {
			return fmt.Errorf("%s: %w", s.Path, err)
		}
		swift.WriteString("\n}\n\n")
		encoded, err := proto.MarshalOptions{Deterministic: true}.Marshal(msg)
		if err != nil {
			return err
		}
		if err := os.WriteFile(filepath.Join(out, s.Name+".pb"), encoded, 0644); err != nil {
			return err
		}
		idx.Samples = append(idx.Samples, sample)
	}
	handoff, err := json.Marshal(idx)
	if err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(work, ".stebe-contracts"), handoff, 0600); err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(output, "swift", "StebeAppData.swift"), swift.Bytes(), 0644)
}
