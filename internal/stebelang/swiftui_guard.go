package stebelang

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

var (
	swiftUIImportPattern    = regexp.MustCompile(`(?m)(?:^|[;\s])(?:(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|internal|package|fileprivate|private)\s+)*)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(?:` + "`" + `SwiftUI(?:Core)?` + "`" + `(?:$|[\s;.])|SwiftUI(?:Core)?\b)`)
	swiftUIAttributePattern = regexp.MustCompile(`(?:^|[^A-Za-z0-9_])@(State|Binding|Environment|ViewBuilder|StateObject|ObservedObject|EnvironmentObject|FocusState|AppStorage|SceneStorage)\b`)
	atMainPattern           = regexp.MustCompile(`(?:^|[^A-Za-z0-9_])@main\b`)
	swiftTestImportPattern  = regexp.MustCompile(`(?m)(?:^|[;\s])(?:(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|internal|package|fileprivate|private)\s+)*)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(?:` + "`" + `(?:XCTest|Testing)` + "`" + `(?:$|[\s;.])|(?:XCTest|Testing)\b)`)
)

var bannedSwiftUIProtocols = map[string]bool{
	"View":            true,
	"ViewModifier":    true,
	"Shape":           true,
	"InsettableShape": true,
}

type swiftUIEscapeViolation struct {
	file    string
	line    int
	message string
}

// ValidateHandWrittenSwift enforces the hard UI/backend boundary for .stebe projects:
// hand-written .swift files directly inside sourceDir (excluding subdirectories like Tests/)
// must stay pure domain/store Swift (Foundation, Observation, SwiftData, SQLite, EventKit, etc.)
// and cannot import SwiftUI, conform to View/ViewModifier/Shape, or use SwiftUI view attributes.
func ValidateHandWrittenSwift(sourceDir string) error {
	entries, err := os.ReadDir(sourceDir)
	if err != nil {
		return err
	}
	var violations []swiftUIEscapeViolation
	for _, entry := range entries {
		name := entry.Name()
		if entry.IsDir() || filepath.Ext(name) != ".swift" {
			continue
		}
		raw, err := os.ReadFile(filepath.Join(sourceDir, name))
		if err != nil {
			return err
		}
		violations = append(violations, scanHandWrittenSwiftFile(name, string(raw))...)
	}
	if len(violations) == 0 {
		return nil
	}
	sort.Slice(violations, func(i, j int) bool {
		if violations[i].file != violations[j].file {
			return violations[i].file < violations[j].file
		}
		if violations[i].line != violations[j].line {
			return violations[i].line < violations[j].line
		}
		return violations[i].message < violations[j].message
	})
	lines := make([]string, 0, len(violations))
	for _, v := range violations {
		lines = append(lines, fmt.Sprintf("%s:%d: error[E_SWIFTUI_ESCAPE]: %s", v.file, v.line, v.message))
	}
	return errors.New(strings.Join(lines, "\n"))
}

func scanHandWrittenSwiftFile(fileName, content string) []swiftUIEscapeViolation {
	cleaned := stripSwiftCommentsAndStrings(content)
	var violations []swiftUIEscapeViolation

	for _, loc := range swiftUIImportPattern.FindAllStringIndex(cleaned, -1) {
		importOffset := strings.Index(cleaned[loc[0]:loc[1]], "import")
		offset := loc[0]
		if importOffset >= 0 {
			offset += importOffset
		}
		violations = append(violations, swiftUIEscapeViolation{
			file:    fileName,
			line:    lineNumberAt(cleaned, offset),
			message: "hand-written Swift file imports SwiftUI; move UI code into .stebe modules and keep hand-written Swift limited to Foundation/Observation domain stores",
		})
	}

	violations = append(violations, scanSwiftUIConformances(fileName, cleaned)...)

	for _, sub := range swiftUIAttributePattern.FindAllStringSubmatchIndex(cleaned, -1) {
		attrName := cleaned[sub[2]:sub[3]]
		// sub[2]-1 points directly at '@'
		violations = append(violations, swiftUIEscapeViolation{
			file:    fileName,
			line:    lineNumberAt(cleaned, sub[2]-1),
			message: fmt.Sprintf("hand-written Swift file uses SwiftUI attribute '@%s'; move UI state and view builders into .stebe modules", attrName),
		})
	}

	return violations
}

func scanSwiftUIConformances(fileName, cleaned string) []swiftUIEscapeViolation {
	var violations []swiftUIEscapeViolation
	keywords := []string{"struct", "class", "enum", "actor", "extension", "protocol"}

	n := len(cleaned)
	for i := 0; i < n; {
		if !isIdentStart(cleaned[i]) {
			i++
			continue
		}
		start := i
		for i < n && isIdentPart(cleaned[i]) {
			i++
		}
		word := cleaned[start:i]
		isDeclKeyword := false
		for _, kw := range keywords {
			if word == kw {
				isDeclKeyword = true
				break
			}
		}
		if !isDeclKeyword {
			continue
		}
		// Ignore member accesses or escaped identifiers like `.struct` or `` `struct` ``.
		if start > 0 && (cleaned[start-1] == '.' || cleaned[start-1] == '`') {
			continue
		}

		pos := skipSpacesAndNewlines(cleaned, i)
		if pos >= n || !isIdentStart(cleaned[pos]) {
			continue
		}
		nameStart := pos
		for pos < n && (isIdentPart(cleaned[pos]) || cleaned[pos] == '.') {
			pos++
		}
		typeName := cleaned[nameStart:pos]

		pos = skipSpacesAndNewlines(cleaned, pos)
		if pos < n && cleaned[pos] == '<' {
			pos = skipBalanced(cleaned, pos, '<', '>')
			if pos < 0 {
				continue
			}
			pos = skipSpacesAndNewlines(cleaned, pos)
		}
		if pos >= n || cleaned[pos] != ':' {
			continue
		}
		pos++ // consume ':'

		inheritStart := pos
		depthAngle := 0
		depthParen := 0
		clauseEnd := -1
		for pos < n {
			ch := cleaned[pos]
			switch ch {
			case '<':
				depthAngle++
				pos++
			case '>':
				if depthAngle > 0 {
					depthAngle--
				}
				pos++
			case '(':
				depthParen++
				pos++
			case ')':
				if depthParen > 0 {
					depthParen--
				}
				pos++
			case '{':
				if depthAngle == 0 && depthParen == 0 {
					clauseEnd = pos
					pos = n
				} else {
					pos++
				}
			case ';', '}':
				if depthAngle == 0 && depthParen == 0 {
					pos = n
				} else {
					pos++
				}
			default:
				if depthAngle == 0 && depthParen == 0 && strings.HasPrefix(cleaned[pos:], "where") {
					beforeOK := pos == inheritStart || !isIdentPart(cleaned[pos-1])
					afterIdx := pos + len("where")
					afterOK := afterIdx == n || !isIdentPart(cleaned[afterIdx])
					if beforeOK && afterOK {
						// Verify a '{' follows the where clause before stopping.
						if brace := strings.IndexByte(cleaned[afterIdx:], '{'); brace >= 0 {
							clauseEnd = pos
						}
						pos = n
						continue
					}
				}
				pos++
			}
		}
		if clauseEnd < 0 {
			continue
		}

		for _, item := range splitTopLevelConformances(cleaned, inheritStart, clauseEnd) {
			protoName, protoOffset := extractProtocolName(cleaned, item.start, item.end)
			if bannedSwiftUIProtocols[protoName] {
				violations = append(violations, swiftUIEscapeViolation{
					file:    fileName,
					line:    lineNumberAt(cleaned, protoOffset),
					message: fmt.Sprintf("hand-written Swift file declares SwiftUI %s conformance on '%s'; define views, modifiers, and shapes in .stebe instead", protoName, typeName),
				})
			}
		}
	}
	return violations
}

type textRange struct {
	start int
	end   int
}

func splitTopLevelConformances(s string, start, end int) []textRange {
	var parts []textRange
	depthAngle := 0
	segStart := start
	for i := start; i < end; i++ {
		switch s[i] {
		case '<':
			depthAngle++
		case '>':
			if depthAngle > 0 {
				depthAngle--
			}
		case ',', '&':
			if depthAngle == 0 {
				parts = append(parts, textRange{start: segStart, end: i})
				segStart = i + 1
			}
		}
	}
	parts = append(parts, textRange{start: segStart, end: end})
	return parts
}

func extractProtocolName(s string, start, end int) (string, int) {
	// Trim leading/trailing whitespace and grouping parentheses while keeping exact offset.
	for start < end && (isSpace(s[start]) || s[start] == '(') {
		start++
	}
	for end > start && (isSpace(s[end-1]) || s[end-1] == ')') {
		end--
	}
	if start >= end {
		return "", start
	}
	// Strip leading attributes or qualifiers like `@retroactive`, `any`, `some`, `~`.
	for start < end {
		if s[start] == '@' {
			start++
			for start < end && isIdentPart(s[start]) {
				start++
			}
			for start < end && (isSpace(s[start]) || s[start] == '(') {
				start++
			}
			continue
		}
		if s[start] == '~' {
			start++
			for start < end && isSpace(s[start]) {
				start++
			}
			continue
		}
		trimmed := s[start:end]
		if strings.HasPrefix(trimmed, "any ") || strings.HasPrefix(trimmed, "any\t") || strings.HasPrefix(trimmed, "any\n") {
			start += 3
			for start < end && (isSpace(s[start]) || s[start] == '(') {
				start++
			}
			continue
		}
		if strings.HasPrefix(trimmed, "some ") || strings.HasPrefix(trimmed, "some\t") || strings.HasPrefix(trimmed, "some\n") {
			start += 4
			for start < end && (isSpace(s[start]) || s[start] == '(') {
				start++
			}
			continue
		}
		break
	}

	raw := s[start:end]
	if idx := strings.IndexByte(raw, '<'); idx >= 0 {
		raw = strings.TrimSpace(raw[:idx])
	}
	raw = strings.ReplaceAll(raw, "`", "")
	raw = strings.TrimPrefix(raw, "SwiftUI.")
	raw = strings.TrimPrefix(raw, "SwiftUICore.")
	return raw, start
}

// stripSwiftCommentsAndStrings replaces Swift line comments, nested block comments,
// and single/multiline (regular and raw) string literals with spaces while preserving
// every '\n' byte so 1-based line numbers remain exact.
func stripSwiftCommentsAndStrings(src string) string {
	n := len(src)
	out := make([]byte, n)
	for i := 0; i < n; {
		// Line comment: // ...
		if i+1 < n && src[i] == '/' && src[i+1] == '/' {
			out[i] = ' '
			out[i+1] = ' '
			i += 2
			for i < n && src[i] != '\n' {
				out[i] = ' '
				i++
			}
			continue
		}
		// Nested block comment: /* ... */
		if i+1 < n && src[i] == '/' && src[i+1] == '*' {
			depth := 1
			out[i] = ' '
			out[i+1] = ' '
			i += 2
			for i < n && depth > 0 {
				if i+1 < n && src[i] == '/' && src[i+1] == '*' {
					depth++
					out[i] = ' '
					out[i+1] = ' '
					i += 2
				} else if i+1 < n && src[i] == '*' && src[i+1] == '/' {
					depth--
					out[i] = ' '
					out[i+1] = ' '
					i += 2
				} else if src[i] == '\n' {
					out[i] = '\n'
					i++
				} else {
					out[i] = ' '
					i++
				}
			}
			continue
		}
		// Raw or regular string literal: #*"..."#* or #*"""..."""#*
		if src[i] == '#' || src[i] == '"' {
			hashes := 0
			j := i
			for j < n && src[j] == '#' {
				hashes++
				j++
			}
			if j < n && src[j] == '"' {
				isMultiline := j+2 < n && src[j+1] == '"' && src[j+2] == '"'
				quoteLen := 1
				if isMultiline {
					quoteLen = 3
				}
				for k := i; k < j+quoteLen; k++ {
					out[k] = ' '
				}
				i = j + quoteLen
				for i < n {
					if src[i] == '\n' {
						out[i] = '\n'
						i++
						if !isMultiline {
							break
						}
						continue
					}
					if src[i] == '\\' && hasNHashes(src, i+1, hashes) {
						escEnd := i + 1 + hashes
						if escEnd < n && src[escEnd] != '\n' {
							escEnd++
						}
						for k := i; k < escEnd && k < n; k++ {
							out[k] = ' '
						}
						i = escEnd
						continue
					}
					if isMultiline {
						if i+2 < n && src[i] == '"' && src[i+1] == '"' && src[i+2] == '"' && hasNHashes(src, i+3, hashes) {
							end := i + 3 + hashes
							for k := i; k < end; k++ {
								out[k] = ' '
							}
							i = end
							break
						}
					} else {
						if src[i] == '"' && hasNHashes(src, i+1, hashes) {
							end := i + 1 + hashes
							for k := i; k < end; k++ {
								out[k] = ' '
							}
							i = end
							break
						}
					}
					out[i] = ' '
					i++
				}
				continue
			}
		}
		out[i] = src[i]
		i++
	}
	return string(out)
}

func hasNHashes(s string, start, count int) bool {
	if start+count > len(s) {
		return false
	}
	for k := 0; k < count; k++ {
		if s[start+k] != '#' {
			return false
		}
	}
	return true
}

func lineNumberAt(s string, offset int) int {
	if offset > len(s) {
		offset = len(s)
	}
	return 1 + strings.Count(s[:offset], "\n")
}

func skipSpacesAndNewlines(s string, i int) int {
	for i < len(s) && isSpace(s[i]) {
		i++
	}
	return i
}

func skipBalanced(s string, i int, openCh, closeCh byte) int {
	depth := 0
	for i < len(s) {
		if s[i] == openCh {
			depth++
		} else if s[i] == closeCh {
			depth--
			if depth == 0 {
				return i + 1
			}
		}
		i++
	}
	return -1
}

func isSpace(b byte) bool {
	return b == ' ' || b == '\t' || b == '\n' || b == '\r'
}

func isIdentStart(b byte) bool {
	return (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || b == '_'
}

func isIdentPart(b byte) bool {
	return isIdentStart(b) || (b >= '0' && b <= '9')
}
