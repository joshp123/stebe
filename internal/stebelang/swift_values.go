package stebelang

import (
	"bytes"
	"fmt"
	"math"
	"strings"
	"unicode"

	pb "google.golang.org/protobuf/reflect/protoreflect"
)

// Emit lightweight Swift value projections. The descriptor and wire samples
// remain available to clients using their own Protobuf runtime.
func projectSchema(out *bytes.Buffer, file pb.FileDescriptor, types map[string]pb.MessageDescriptor) (schemaIndex, error) {
	idx := schemaIndex{file.Path(), string(file.Package()), []string{}, []enumDeclIndex{}, []messageIndex{}}
	if file.Syntax() != pb.Proto3 {
		return idx, fmt.Errorf("Swift projections currently support proto3")
	}
	for i := 0; i < file.Enums().Len(); i++ {
		e := file.Enums().Get(i)
		idx.Enums = append(idx.Enums, string(e.Name()))
		cases := make([]string, 0, e.Values().Len())
		fmt.Fprintf(out, "public enum %s: String, CaseIterable, Identifiable, Sendable, Codable {\n", e.Name())
		for j := 0; j < e.Values().Len(); j++ {
			v := e.Values().Get(j)
			c := enumCase(e, v)
			cases = append(cases, strings.Trim(c, "`"))
			fmt.Fprintf(out, "    case %s = %q\n", c, v.Name())
		}
		out.WriteString("    public var id: Self { self }\n}\n\n")
		idx.EnumDecls = append(idx.EnumDecls, enumDeclIndex{Name: string(e.Name()), Cases: cases})
	}
	for i := 0; i < file.Messages().Len(); i++ {
		m := file.Messages().Get(i)
		name := string(m.Name())
		if types[name] != nil {
			return idx, fmt.Errorf("ambiguous Swift message name %s", name)
		}
		if m.Messages().Len() > 0 || m.Enums().Len() > 0 {
			return idx, fmt.Errorf("%s: nested types and maps are unsupported in Swift projections", name)
		}
		types[name] = m
		entry := messageIndex{name, []string{}}
		fmt.Fprintf(out, "public struct %s: Sendable, Hashable, Codable", name)
		if m.Fields().ByName("id") != nil {
			out.WriteString(", Identifiable")
		}
		out.WriteString(" {\n")
		for j := 0; j < m.Fields().Len(); j++ {
			f := m.Fields().Get(j)
			if o := f.ContainingOneof(); o != nil && !o.IsSynthetic() {
				return idx, fmt.Errorf("%s: oneof is unsupported in Swift projections", o.FullName())
			}
			typ := swiftFieldType(f)
			if typ == "" {
				return idx, fmt.Errorf("unsupported field %s", f.FullName())
			}
			entry.Fields = append(entry.Fields, string(f.Name()))
			fmt.Fprintf(out, "    public var %s: %s\n", swiftMember(f.Name()), typ)
		}
		out.WriteString("}\n\n")
		idx.Messages = append(idx.Messages, entry)
	}
	return idx, nil
}

func swiftFieldType(f pb.FieldDescriptor) string {
	var t string
	switch f.Kind() {
	case pb.StringKind:
		t = "String"
	case pb.BytesKind:
		t = "Data"
	case pb.BoolKind:
		t = "Bool"
	case pb.Int32Kind, pb.Sint32Kind, pb.Sfixed32Kind:
		t = "Int32"
	case pb.Int64Kind, pb.Sint64Kind, pb.Sfixed64Kind:
		t = "Int64"
	case pb.Uint32Kind, pb.Fixed32Kind:
		t = "UInt32"
	case pb.Uint64Kind, pb.Fixed64Kind:
		t = "UInt64"
	case pb.FloatKind:
		t = "Float"
	case pb.DoubleKind:
		t = "Double"
	case pb.EnumKind:
		t = string(f.Enum().Name())
	case pb.MessageKind:
		t = string(f.Message().Name())
	default:
		return ""
	}
	if f.IsList() {
		return "[" + t + "]"
	}
	if f.HasPresence() {
		return t + "?"
	}
	return t
}

func swiftMember(n pb.Name) string {
	var s strings.Builder
	upper := false
	for _, r := range n {
		if r == '_' {
			upper = true
			continue
		}
		if upper {
			r = unicode.ToUpper(r)
			upper = false
		}
		s.WriteRune(r)
	}
	switch s.String() {
	case "class", "import", "enum", "struct", "let", "var", "case", "default", "switch", "protocol", "repeat", "in", "as", "return", "func", "for", "self", "true", "false", "nil", "extension", "init", "operator", "is", "private", "public", "do", "where", "guard", "throw":
		return "`" + s.String() + "`"
	}
	return s.String()
}

func enumCase(e pb.EnumDescriptor, v pb.EnumValueDescriptor) string {
	var prefix strings.Builder
	for i, r := range e.Name() {
		if i > 0 && unicode.IsUpper(r) {
			prefix.WriteByte('_')
		}
		prefix.WriteRune(unicode.ToUpper(r))
	}
	return swiftMember(pb.Name(strings.ToLower(strings.TrimPrefix(string(v.Name()), prefix.String()+"_"))))
}

func (s *sampleIndex) writeMessage(out *bytes.Buffer, m pb.Message, depth int) error {
	d := m.Descriptor()
	var entityID string
	if idField := d.Fields().ByName("id"); idField != nil && idField.Kind() == pb.StringKind {
		entityID = m.Get(idField).String()
	}
	fmt.Fprintf(out, "%s(", d.Name())
	indent := strings.Repeat("    ", depth)
	for i := 0; i < d.Fields().Len(); i++ {
		f := d.Fields().Get(i)
		if !f.IsList() && f.Kind() == pb.StringKind && strings.HasSuffix(string(f.Name()), "_id") {
			if target := m.Get(f).String(); target != "" {
				s.Refs = append(s.Refs, entityRefIndex{
					EntityType: string(d.Name()),
					EntityID:   entityID,
					FieldName:  string(f.Name()),
					TargetID:   target,
				})
			}
		}
		if i > 0 {
			out.WriteByte(',')
		}
		fmt.Fprintf(out, "\n%s    %s: ", indent, swiftMember(f.Name()))
		if f.IsList() {
			l := m.Get(f).List()
			seen := map[string]bool{}
			var ids []string
			out.WriteByte('[')
			for j := 0; j < l.Len(); j++ {
				v := l.Get(j)
				if f.Message() != nil {
					if id := f.Message().Fields().ByName("id"); id != nil {
						key := v.Message().Get(id).String()
						if key == "" || seen[key] {
							return fmt.Errorf("%s entry %d has a missing or duplicate id %q", f.FullName(), j+1, key)
						}
						seen[key] = true
						ids = append(ids, key)
					}
				}
				if j > 0 {
					out.WriteString(", ")
				}
				if err := s.writeValue(out, f, v, depth+1); err != nil {
					return err
				}
			}
			if len(ids) > 0 {
				s.Summaries = append(s.Summaries, entitySummary{string(f.Message().Name()), ids})
			}
			out.WriteByte(']')
		} else if f.HasPresence() && !m.Has(f) {
			out.WriteString("nil")
		} else if err := s.writeValue(out, f, m.Get(f), depth+1); err != nil {
			return err
		}
	}
	fmt.Fprintf(out, "\n%s)", indent)
	return nil
}

func (s *sampleIndex) writeValue(out *bytes.Buffer, f pb.FieldDescriptor, v pb.Value, depth int) error {
	switch f.Kind() {
	case pb.MessageKind:
		return s.writeMessage(out, v.Message(), depth)
	case pb.EnumKind:
		ev := f.Enum().Values().ByNumber(v.Enum())
		if ev == nil {
			return fmt.Errorf("%s: unknown enum value %d", f.FullName(), v.Enum())
		}
		fmt.Fprintf(out, ".%s", enumCase(f.Enum(), ev))
	case pb.StringKind:
		out.WriteByte('"')
		for _, r := range v.String() {
			switch {
			case r == '"' || r == '\\':
				out.WriteByte('\\')
				out.WriteRune(r)
			case unicode.IsControl(r):
				fmt.Fprintf(out, "\\u{%x}", r)
			default:
				out.WriteRune(r)
			}
		}
		out.WriteByte('"')
	case pb.BytesKind:
		out.WriteString("Data([")
		for _, b := range v.Bytes() {
			fmt.Fprintf(out, "%d,", b)
		}
		out.WriteString("])")
	case pb.FloatKind, pb.DoubleKind:
		x := v.Float()
		switch {
		case math.IsNaN(x):
			out.WriteString(".nan")
		case math.IsInf(x, 1):
			out.WriteString(".infinity")
		case math.IsInf(x, -1):
			out.WriteString("-.infinity")
		default:
			fmt.Fprint(out, x)
		}
	default:
		fmt.Fprint(out, v.Interface())
	}
	return nil
}
