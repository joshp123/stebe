// Package server serves the decoupled read-only Stebe spatial viewer:
//   - Binary Protobuf bundle + HTML/SVG fragments under `/artifacts/` (knowing zero Swift in the browser)
//   - JSON mirror inspection routes (`/api/graph`, `/api/scenarios`)
//   - Automatic Swift source-tree watcher + external `.pb` watcher streaming live SSE updates (`/api/events`).
package server

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"

	stebeassets "github.com/joshp123/stebe"
	"github.com/joshp123/stebe/gen/go/stebev1"
	"github.com/joshp123/stebe/internal/analyzer"
	"github.com/joshp123/stebe/internal/builder"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
)

// SpatialCanvasServerConfig configures the decoupled Stebe spatial viewer HTTP server.
type SpatialCanvasServerConfig struct {
	AppDirectory       string
	OutputDirectory    string
	CanvasDirectory    string
	SkipRender         bool
	SkipVisualProof    bool
	ExporterScriptPath string
	DisableAutoWatch   bool
}

// SpatialCanvasHTTPServer serves the decoupled web viewer, binary Protobuf artifacts, and live-sync SSE stream.
type SpatialCanvasHTTPServer struct {
	config          SpatialCanvasServerConfig
	mu              sync.RWMutex
	lastBuildID     string
	lastSourceHash  string
	lastGraphModNs  int64
	lastStatusModNs int64
	lastBuildError  string
	isBuilding      bool
	sseClients      map[chan string]struct{}
	sseMu           sync.Mutex
	mux             *http.ServeMux
	cancelWatchFunc context.CancelFunc
}

// NewSpatialCanvasHTTPServer initializes the server, runs an initial build if needed, and starts live watching.
func NewSpatialCanvasHTTPServer(cfg SpatialCanvasServerConfig) (*SpatialCanvasHTTPServer, error) {
	absAppDir, _, _, err := analyzer.InspectTargetInputPath(cfg.AppDirectory)
	if err != nil {
		return nil, fmt.Errorf("resolve app directory: %w", err)
	}
	absOutDir, err := builder.ResolveDefaultOutputDirectory(absAppDir, cfg.OutputDirectory)
	if err != nil {
		return nil, fmt.Errorf("resolve output directory: %w", err)
	}
	cfg.AppDirectory = absAppDir
	cfg.OutputDirectory = absOutDir

	if cfg.CanvasDirectory == "" {
		cfg.CanvasDirectory = locateCanvasDirectory(absAppDir)
	}

	srv := &SpatialCanvasHTTPServer{
		config:     cfg,
		sseClients: make(map[chan string]struct{}),
		mux:        http.NewServeMux(),
	}

	graphPbPath := filepath.Join(absOutDir, "application_screen_graph.pb")
	needInitialBuild := false
	currentHash, _ := analyzer.ComputeSourceTreeHash(absAppDir)
	if raw, readErr := os.ReadFile(graphPbPath); readErr != nil {
		needInitialBuild = true
	} else {
		var existing stebev1.ApplicationScreenGraph
		if uErr := proto.Unmarshal(raw, &existing); uErr != nil || (currentHash != "" && existing.SourceTreeHash != currentHash) {
			needInitialBuild = true
		} else {
			srv.lastBuildID = existing.BuildId
			srv.lastSourceHash = existing.SourceTreeHash
			if st, sErr := os.Stat(graphPbPath); sErr == nil {
				srv.lastGraphModNs = st.ModTime().UnixNano()
			}
		}
	}

	if needInitialBuild {
		if _, buildErr := srv.runBuildInternal(); buildErr != nil {
			return nil, fmt.Errorf("initial stebe build failed: %w", buildErr)
		}
	}

	srv.registerRoutes()

	if !cfg.DisableAutoWatch {
		ctx, cancel := context.WithCancel(context.Background())
		srv.cancelWatchFunc = cancel
		go srv.watchSwiftSourcesAndArtifactsLoop(ctx)
	}

	return srv, nil
}

// Close stops background source watching.
func (s *SpatialCanvasHTTPServer) Close() {
	if s.cancelWatchFunc != nil {
		s.cancelWatchFunc()
	}
}

// Handler returns the http.Handler for serving or httptest usage.
func (s *SpatialCanvasHTTPServer) Handler() http.Handler {
	return s.mux
}

func (s *SpatialCanvasHTTPServer) registerRoutes() {
	s.mux.HandleFunc("GET /api/graph", s.handleGetProtoArtifact("application_screen_graph.pb", func() proto.Message {
		return &stebev1.ApplicationScreenGraph{}
	}))
	s.mux.HandleFunc("GET /api/scenarios", s.handleGetProtoArtifact("sample_data_scenarios.pb", func() proto.Message {
		return &stebev1.SampleDataScenarioManifest{}
	}))
	s.mux.HandleFunc("POST /api/rebuild", s.handleRebuild)
	s.mux.HandleFunc("GET /api/events", s.handleServerSentEvents)
	s.mux.HandleFunc("GET /apps.json", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]any{"apps": []any{}})
	})

	artifactFS := http.StripPrefix("/artifacts/", http.FileServer(http.Dir(s.config.OutputDirectory)))
	s.mux.Handle("GET /artifacts/", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("b") != "" {
			w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
		} else {
			w.Header().Set("Cache-Control", "no-store")
		}
		if filepath.Ext(r.URL.Path) == ".pb" {
			w.Header().Set("Content-Type", "application/x-protobuf")
		}
		artifactFS.ServeHTTP(w, r)
	}))

	if s.config.CanvasDirectory != "" {
		canvasFS := http.FileServer(http.Dir(s.config.CanvasDirectory))
		s.mux.Handle("/", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Cache-Control", "no-store")
			canvasFS.ServeHTTP(w, r)
		}))
	} else if embeddedCanvas, err := stebeassets.CanvasFS(); err == nil {
		canvasFS := http.FileServer(http.FS(embeddedCanvas))
		s.mux.Handle("/", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Cache-Control", "no-store")
			canvasFS.ServeHTTP(w, r)
		}))
	}
}

func (s *SpatialCanvasHTTPServer) handleGetProtoArtifact(pbFileName string, factory func() proto.Message) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		s.mu.RLock()
		pbPath := filepath.Join(s.config.OutputDirectory, pbFileName)
		rawBytes, err := os.ReadFile(pbPath)
		s.mu.RUnlock()
		if err != nil {
			writeJSONError(w, http.StatusNotFound, fmt.Sprintf("artifact %s not found: %v", pbFileName, err))
			return
		}
		msg := factory()
		if err := proto.Unmarshal(rawBytes, msg); err != nil {
			writeJSONError(w, http.StatusInternalServerError, fmt.Sprintf("decode %s: %v", pbFileName, err))
			return
		}
		writeProtoJSON(w, http.StatusOK, msg)
	}
}

func (s *SpatialCanvasHTTPServer) handleRebuild(w http.ResponseWriter, r *http.Request) {
	s.broadcastEvent("build_started", map[string]any{"reason": "manual_rebuild"})
	result, err := s.runBuildInternal()
	if err != nil {
		s.broadcastEvent("build_failed", map[string]any{"error": err.Error()})
		writeJSONError(w, http.StatusInternalServerError, err.Error())
		return
	}
	s.broadcastEvent("build_updated", map[string]any{
		"buildId":       result.BuildID,
		"builtAtUnixMs": result.Graph.BuiltAtUnixMs,
	})
	writeJSON(w, http.StatusOK, map[string]any{
		"status":  "rebuilt",
		"buildId": result.BuildID,
	})
}

func (s *SpatialCanvasHTTPServer) handleServerSentEvents(w http.ResponseWriter, r *http.Request) {
	flusher, ok := w.(http.Flusher)
	if !ok {
		writeJSONError(w, http.StatusInternalServerError, "streaming unsupported")
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")

	ch := make(chan string, 16)
	s.sseMu.Lock()
	s.sseClients[ch] = struct{}{}
	s.sseMu.Unlock()

	defer func() {
		s.sseMu.Lock()
		delete(s.sseClients, ch)
		s.sseMu.Unlock()
		close(ch)
	}()

	s.mu.RLock()
	buildID := s.lastBuildID
	building := s.isBuilding
	buildErr := s.lastBuildError
	s.mu.RUnlock()

	initPayload, _ := json.Marshal(map[string]any{
		"buildId":    buildID,
		"rebuilding": building,
		"buildError": buildErr,
	})
	fmt.Fprintf(w, "event: connected\ndata: %s\n\n", string(initPayload))
	flusher.Flush()

	ticker := time.NewTicker(20 * time.Second)
	defer ticker.Stop()

	for {
		select {
		case <-r.Context().Done():
			return
		case msg := <-ch:
			fmt.Fprint(w, msg)
			flusher.Flush()
		case <-ticker.C:
			fmt.Fprint(w, ": keepalive\n\n")
			flusher.Flush()
		}
	}
}

func (s *SpatialCanvasHTTPServer) watchSwiftSourcesAndArtifactsLoop(ctx context.Context) {
	ticker := time.NewTicker(800 * time.Millisecond)
	defer ticker.Stop()

	graphPbPath := filepath.Join(s.config.OutputDirectory, "application_screen_graph.pb")
	statusJSONPath := filepath.Join(s.config.OutputDirectory, "build_status.json")

	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			// 0. Check if an external `stebe build` or `stebe xcode-phase` wrote a failed `build_status.json`.
			if stInfo, sErr := os.Stat(statusJSONPath); sErr == nil {
				stMod := stInfo.ModTime().UnixNano()
				s.mu.RLock()
				knownStMod := s.lastStatusModNs
				building := s.isBuilding
				s.mu.RUnlock()
				if !building && stMod != knownStMod {
					if rawSt, rErr := os.ReadFile(statusJSONPath); rErr == nil {
						var parsed builder.ExternalBuildStatusFile
						if json.Unmarshal(rawSt, &parsed) == nil {
							s.mu.Lock()
							s.lastStatusModNs = stMod
							if parsed.Status == "failed" {
								s.lastBuildError = parsed.ErrorMessage
								if parsed.SourceTreeHash != "" {
									s.lastSourceHash = parsed.SourceTreeHash
								}
								s.mu.Unlock()
								s.broadcastEvent("build_failed", map[string]any{"error": parsed.ErrorMessage})
							} else if parsed.Status == "ok" {
								s.lastBuildError = ""
								s.mu.Unlock()
							} else {
								s.mu.Unlock()
							}
						}
					}
				}
			}

			// 1. Check if an external `stebe build` CLI invocation atomically swapped `application_screen_graph.pb`.
			if st, err := os.Stat(graphPbPath); err == nil {
				modNs := st.ModTime().UnixNano()
				s.mu.RLock()
				knownMod := s.lastGraphModNs
				building := s.isBuilding
				s.mu.RUnlock()
				if !building && modNs != knownMod {
					if raw, rErr := os.ReadFile(graphPbPath); rErr == nil {
						var g stebev1.ApplicationScreenGraph
						if proto.Unmarshal(raw, &g) == nil && g.BuildId != "" {
							s.mu.Lock()
							changed := (g.BuildId != s.lastBuildID) || (s.lastBuildError != "")
							s.lastBuildID = g.BuildId
							s.lastSourceHash = g.SourceTreeHash
							s.lastGraphModNs = modNs
							s.lastBuildError = ""
							s.mu.Unlock()
							if changed {
								s.broadcastEvent("build_updated", map[string]any{
									"buildId":       g.BuildId,
									"builtAtUnixMs": g.BuiltAtUnixMs,
								})
							}
						}
					}
				}
			}

			// 2. Check if any Swift source file or target config changed on disk.
			hash, hErr := analyzer.ComputeSourceTreeHash(s.config.AppDirectory)
			if hErr != nil || hash == "" {
				continue
			}
			s.mu.RLock()
			prevHash := s.lastSourceHash
			building := s.isBuilding
			s.mu.RUnlock()

			if !building && hash != prevHash {
				// Debounce brief editor save bursts.
				time.Sleep(300 * time.Millisecond)
				settledHash, sErr := analyzer.ComputeSourceTreeHash(s.config.AppDirectory)
				if sErr == nil && settledHash != "" {
					hash = settledHash
				}
				s.broadcastEvent("build_started", map[string]any{
					"reason":     "swift_source_changed",
					"sourceHash": hash,
				})
				res, bErr := s.runBuildInternal()
				if bErr != nil {
					log.Printf("stebe watcher rebuild failed: %v", bErr)
					s.mu.Lock()
					s.lastSourceHash = hash // Avoid infinite failure spin until next edit.
					s.lastBuildError = bErr.Error()
					s.mu.Unlock()
					s.broadcastEvent("build_failed", map[string]any{"error": bErr.Error()})
					continue
				}
				s.broadcastEvent("build_updated", map[string]any{
					"buildId":       res.BuildID,
					"builtAtUnixMs": res.Graph.BuiltAtUnixMs,
				})
			}
		}
	}
}

func (s *SpatialCanvasHTTPServer) broadcastEvent(eventName string, data map[string]any) {
	raw, _ := json.Marshal(data)
	payload := fmt.Sprintf("event: %s\ndata: %s\n\n", eventName, string(raw))
	s.sseMu.Lock()
	defer s.sseMu.Unlock()
	for ch := range s.sseClients {
		select {
		case ch <- payload:
		default:
		}
	}
}

func (s *SpatialCanvasHTTPServer) runBuildInternal() (*builder.BuildApplicationResult, error) {
	s.mu.Lock()
	s.isBuilding = true
	s.mu.Unlock()

	defer func() {
		s.mu.Lock()
		s.isBuilding = false
		s.mu.Unlock()
	}()

	res, err := builder.BuildApplicationArtifacts(builder.BuildApplicationOptions{
		AppDirectory:       s.config.AppDirectory,
		OutputDirectory:    s.config.OutputDirectory,
		SkipRender:         s.config.SkipRender,
		SkipVisualProof:    s.config.SkipVisualProof,
		ExporterScriptPath: s.config.ExporterScriptPath,
	})
	if err != nil {
		s.mu.Lock()
		s.lastBuildError = err.Error()
		s.mu.Unlock()
		return nil, err
	}

	graphPbPath := filepath.Join(s.config.OutputDirectory, "application_screen_graph.pb")
	var modNs int64
	if st, sErr := os.Stat(graphPbPath); sErr == nil {
		modNs = st.ModTime().UnixNano()
	}

	s.mu.Lock()
	s.lastBuildID = res.BuildID
	s.lastSourceHash = res.Graph.SourceTreeHash
	s.lastGraphModNs = modNs
	s.lastBuildError = ""
	s.mu.Unlock()

	return res, nil
}

func locateCanvasDirectory(absAppDir string) string {
	var candidates []string
	if cwd, err := os.Getwd(); err == nil {
		dir := cwd
		for i := 0; i < 6; i++ {
			candidates = append(candidates, filepath.Join(dir, "canvas"))
			parent := filepath.Dir(dir)
			if parent == dir {
				break
			}
			dir = parent
		}
	}
	dir := absAppDir
	for i := 0; i < 6; i++ {
		candidates = append(candidates, filepath.Join(dir, "canvas"))
		parent := filepath.Dir(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	for _, c := range candidates {
		if info, err := os.Stat(filepath.Join(c, "index.html")); err == nil && !info.IsDir() {
			return c
		}
	}
	return ""
}

func writeProtoJSON(w http.ResponseWriter, status int, msg proto.Message) {
	raw, err := protojson.MarshalOptions{EmitUnpopulated: false}.Marshal(msg)
	if err != nil {
		writeJSONError(w, http.StatusInternalServerError, err.Error())
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_, _ = w.Write(raw)
}

func writeJSON(w http.ResponseWriter, status int, payload any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(payload)
}

func writeJSONError(w http.ResponseWriter, status int, message string) {
	writeJSON(w, status, map[string]string{"error": message})
}
