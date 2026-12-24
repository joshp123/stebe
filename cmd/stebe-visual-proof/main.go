// CLI entry point for Stebe's built-in visual image proof emitter (HTML -> Chrome PNG, Catalyst-vs-HTML
// pixel diff, all-screens contact sheet, and optional 3-way Simulator | Catalyst | HTML parity sheet).

package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/joshp123/stebe/internal/visualproof"
)

type multiFlag []string

func (m *multiFlag) String() string { return strings.Join(*m, ",") }
func (m *multiFlag) Set(v string) error {
	*m = append(*m, v)
	return nil
}

func main() {
	var rendersDir string
	var maxWorkers int
	var simRefs multiFlag

	flag.StringVar(&rendersDir, "renders-dir", "", "Directory containing render_manifest.json and .fragment.html files")
	flag.IntVar(&maxWorkers, "workers", 4, "Maximum parallel headless Chrome renderers")
	flag.Var(&simRefs, "sim-ref", "Optional Simulator reference in format Label=FragmentPrefix=AbsolutePngPath (repeatable)")
	flag.Parse()

	if rendersDir == "" {
		fmt.Fprintln(os.Stderr, "usage: stebe-visual-proof --renders-dir <dir> [--sim-ref Label=Prefix=Path ...]")
		os.Exit(2)
	}

	var specs []visualproof.SimulatorReferenceSpec
	for _, raw := range simRefs {
		parts := strings.SplitN(raw, "=", 3)
		if len(parts) != 3 {
			fmt.Fprintf(os.Stderr, "invalid --sim-ref %q (expected Label=Prefix=Path)\n", raw)
			os.Exit(2)
		}
		specs = append(specs, visualproof.SimulatorReferenceSpec{
			Label:          parts[0],
			FragmentPrefix: parts[1],
			SimulatorPng:   parts[2],
		})
	}

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()

	report, err := visualproof.GenerateVisualProofs(ctx, visualproof.Options{
		RendersDir:          rendersDir,
		MaxWorkers:          maxWorkers,
		SimulatorReferences: specs,
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "stebe-visual-proof failed: %v\n", err)
		os.Exit(1)
	}

	fmt.Printf("stebe-visual-proof: rendered %d HTML screen(s) in Chrome (avg content MAE %.2f%%, max %.2f%%)\n",
		report.ScreenCount, report.AverageContentDiffPct, report.MaxContentDiffPct)
	fmt.Printf("  all_screens_contact_sheet: %s/%s\n", rendersDir, report.AllScreensContactSheet)
	if report.ParityContactSheet != "" {
		fmt.Printf("  parity_contact_sheet:      %s/%s\n", rendersDir, report.ParityContactSheet)
	}
	for _, s := range report.Screens {
		if s.ErrorMessage != "" {
			fmt.Printf("  ERR  %s#%s (%s): %s\n", s.ScreenSiteID, s.StateID, s.ScenarioID, s.ErrorMessage)
		} else {
			fmt.Printf("  OK   %-32s %-14s %-19s %4dKB  diff=%5.2f%% (px=%5.2f%%)  missing=%d\n",
				s.ScreenSiteID+"#"+s.StateID, s.DeviceProfileID+"/"+s.Appearance, s.ScenarioID,
				s.HtmlByteCount/1024, s.ContentAreaMeanAbsDiffPct, s.ContentAreaChangedPixelPct, len(s.MissingExpectedTexts))
		}
	}
}
