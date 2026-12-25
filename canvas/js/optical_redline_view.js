// Optical & Alignment Redline parser, canvas rail SVG overlay generator, and Redline Studio tab renderer.
// Consumes `layout.txt` and `layout.png` in BOTH live `stebe serve` (`/artifacts/...`)
// and static multi-app demo mode (`./apps/<id>/...`) with zero console 404s.

import { normalizeBasePath } from "./protobuf_bundle_decoder.js";
import { formatCleanScreenTitle, isAlertScreen } from "./multigraph_router.js";

const redlineCache = new Map();

export function parseOpticalRedlineReport(rawText) {
  const text = String(rawText || "");
  const lines = text.split(/\r?\n/);
  const screens = [];
  let current = null;
  let totalScreens = 0;
  let skippedCount = 0;
  let errorCount = 0;
  let warningCount = 0;
  let outputFile = "layout.png";

  for (const rawLine of lines) {
    const line = rawLine.trimEnd();
    if (!line.trim()) continue;

    if (line.startsWith("SCREEN ")) {
      const m = line.match(/^SCREEN\s+(.+?):\s+rails=\[(.*?)\]\s+findings=(\d+)/);
      if (m) {
        const header = m[1].trim();
        const railsStr = m[2].trim();
        const findingsDeclared = Number(m[3]) || 0;
        const parsedHeader = parseScreenAuditHeader(header);
        const rails = parseRailsList(railsStr);
        current = {
          rawHeader: header,
          siteId: parsedHeader.siteId,
          stateId: parsedHeader.stateId,
          deviceLabel: parsedHeader.deviceLabel,
          deviceProfileId: parsedHeader.deviceProfileId,
          appearance: parsedHeader.appearance,
          dynamicTypeLabel: parsedHeader.dynamicTypeLabel,
          dynamicTypeSize: parsedHeader.dynamicTypeSize,
          rails,
          findingsDeclared,
          findings: [],
        };
        screens.push(current);
      }
      continue;
    }

    const findMatch = line.match(/^\s+\[(ERROR|WARN)\]\s+([A-Z0-9_]+):\s+(.+?)(?:\s+->\s+(.+))?$/);
    if (findMatch && current) {
      current.findings.push({
        severity: findMatch[1] === "ERROR" ? "error" : "warn",
        code: findMatch[2],
        detail: findMatch[3].trim(),
        fix: (findMatch[4] || "").trim(),
      });
      continue;
    }

    const doneMatch = line.match(
      /^OPTICAL REDLINE COMPLETE:\s+(\d+)\s+screens(?:\s+\((\d+)\s+variants[^)]*\))?,\s+(\d+)\s+errors,\s+(\d+)\s+warnings(?:\s+->\s+(.+))?/
    );
    if (doneMatch) {
      totalScreens = Number(doneMatch[1]) || screens.length;
      skippedCount = Number(doneMatch[2]) || 0;
      errorCount = Number(doneMatch[3]) || 0;
      warningCount = Number(doneMatch[4]) || 0;
      if (doneMatch[5]) outputFile = doneMatch[5].trim();
    }
  }

  if (totalScreens === 0 && screens.length > 0) {
    totalScreens = screens.length;
    for (const s of screens) {
      for (const f of s.findings) {
        if (f.severity === "error") errorCount += 1;
        else warningCount += 1;
      }
    }
  }

  return {
    screens,
    totalScreens,
    skippedCount,
    errorCount,
    warningCount,
    outputFile,
    rawText: text.trim(),
  };
}

function parseScreenAuditHeader(header) {
  let titlePart = header;
  let metaPart = "";
  const bracketMatch = header.match(/^(.*?)\s*\[([^\]]+)\]\s*$/);
  if (bracketMatch) {
    titlePart = bracketMatch[1].trim();
    metaPart = bracketMatch[2].trim();
  }

  let siteId = titlePart;
  let stateId = "";
  const dotIdx = titlePart.indexOf(" · ");
  if (dotIdx >= 0) {
    siteId = titlePart.slice(0, dotIdx).trim();
    stateId = titlePart.slice(dotIdx + 3).trim();
  }

  let deviceLabel = "17 Pro";
  let deviceProfileId = "iphone-17-pro";
  let appearance = "";
  let dynamicTypeLabel = "100%";
  let dynamicTypeSize = "default";

  if (metaPart) {
    const parts = metaPart.split("·").map((p) => p.trim()).filter(Boolean);
    for (const p of parts) {
      const lower = p.toLowerCase();
      if (lower === "light" || lower === "dark") {
        appearance = lower;
      } else if (lower === "100%") {
        dynamicTypeLabel = "100%";
        dynamicTypeSize = "default";
      } else if (lower === "ax1" || lower === "accessibility_large") {
        dynamicTypeLabel = "AX1";
        dynamicTypeSize = "accessibility_large";
      } else if (lower === "17 pro" || lower === "iphone-17-pro") {
        deviceLabel = "17 Pro";
        deviceProfileId = "iphone-17-pro";
      } else if (lower === "12 mini" || lower === "iphone-12-mini") {
        deviceLabel = "12 mini";
        deviceProfileId = "iphone-12-mini";
      } else if (lower === "13 mini" || lower === "iphone-13-mini") {
        deviceLabel = "13 mini";
        deviceProfileId = "iphone-13-mini";
      } else {
        deviceLabel = p;
        deviceProfileId = p;
      }
    }
  }

  return {
    siteId,
    stateId,
    deviceLabel,
    deviceProfileId,
    appearance,
    dynamicTypeLabel,
    dynamicTypeSize,
  };
}

function parseRailsList(railsStr) {
  if (!railsStr) return [];
  const rails = [];
  const re = /(\d+(?:\.\d+)?)pt\((\d+)\)/g;
  let m;
  while ((m = re.exec(railsStr)) !== null) {
    rails.push({ x: Number(m[1]), count: Number(m[2]) });
  }
  return rails;
}

export async function fetchOpticalRedlineData(basePath, buildId, isStaticMode, graph) {
  const cleanBase = normalizeBasePath(basePath);
  const contactSheetRel = graph?.allScreensContactSheetPath || "";
  if (!contactSheetRel) {
    return {
      available: false,
      report: null,
      contactSheetUrl: "",
      reportUrl: "",
    };
  }

  const cacheKey = `${cleanBase}|${buildId || ""}`;
  if (isStaticMode && redlineCache.has(cacheKey)) {
    return redlineCache.get(cacheKey);
  }

  const suffix = !isStaticMode && buildId ? `?b=${encodeURIComponent(buildId)}` : "";
  const sheetRelClean = String(contactSheetRel).replace(/^\/+/, "");
  const contactSheetUrl = `${cleanBase}/${sheetRelClean}${suffix}`;
  const reportRel = sheetRelClean.endsWith(".png")
    ? sheetRelClean.replace(/\.png$/, ".txt")
    : "layout.txt";
  const reportUrl = `${cleanBase}/${reportRel}${suffix}`;

  try {
    const res = await fetch(reportUrl, { cache: isStaticMode ? "default" : "no-store" });
    if (!res.ok) {
      return { available: false, report: null, contactSheetUrl, reportUrl };
    }
    const ct = (res.headers.get("content-type") || "").toLowerCase();
    if (ct.includes("text/html")) {
      return { available: false, report: null, contactSheetUrl, reportUrl };
    }
    const rawText = await res.text();
    const report = parseOpticalRedlineReport(rawText);
    const result = {
      available: report.screens.length > 0 || Boolean(contactSheetUrl),
      report,
      contactSheetUrl,
      reportUrl,
    };
    if (isStaticMode) {
      redlineCache.set(cacheKey, result);
    }
    return result;
  } catch {
    return { available: false, report: null, contactSheetUrl, reportUrl };
  }
}

export function findRedlineEntryForScreen(
  report,
  { siteId, stateId = "", deviceProfileId = "iphone-17-pro", appearance = "light", dynamicTypeSize = "default" }
) {
  if (!report || !report.screens?.length || !siteId) return null;
  const candidates = report.screens.filter((s) => s.siteId === siteId);
  if (candidates.length === 0) return null;

  const matchesState = (s) => !stateId || !s.stateId || s.stateId === stateId;
  const matchesDevice = (s) => !deviceProfileId || !s.deviceProfileId || s.deviceProfileId === deviceProfileId;
  const matchesApp = (s) => !appearance || !s.appearance || s.appearance === appearance;
  const matchesDyn = (s) => !dynamicTypeSize || !s.dynamicTypeSize || s.dynamicTypeSize === dynamicTypeSize;

  return (
    candidates.find((s) => matchesState(s) && matchesDevice(s) && matchesApp(s) && matchesDyn(s)) ||
    candidates.find((s) => matchesDevice(s) && matchesApp(s) && matchesDyn(s)) ||
    candidates.find((s) => matchesApp(s)) ||
    candidates[0]
  );
}

// Builds crisp cyan dashed vertical alignment rails (+ optional inline pt ruler badges) over an iPhone screen.
export function buildRailsOverlaySvgMarkup(
  rails = [],
  logicalW = 402,
  logicalH = 874,
  { showInlineTicks = true } = {}
) {
  if (!rails || rails.length === 0) return "";
  const lines = [];
  const ticks = [];

  const sorted = [...rails].sort((a, b) => a.x - b.x);
  let prevTickX = -999;
  let tickRow = 0;

  for (const rail of sorted) {
    const rx = Math.max(1, Math.min(logicalW - 1, rail.x));
    const inIslandBand = rx > logicalW * 0.31 && rx < logicalW * 0.69;
    const yStart = inIslandBand ? 54 : 16;
    const yEnd = logicalH - 14;

    lines.push(
      `<line x1="${rx.toFixed(1)}" y1="${yStart}" x2="${rx.toFixed(1)}" y2="${yEnd}" class="optical-rail-line" />`
    );

    if (showInlineTicks) {
      if (rx - prevTickX < 40) {
        tickRow = (tickRow + 1) % 2;
      } else {
        tickRow = 0;
      }
      prevTickX = rx;

      const label = `${Math.round(rail.x)}pt`;
      const pillW = label.length * 7.2 + 10;
      const pillH = 18;
      const pillX = Math.max(6, Math.min(logicalW - pillW - 6, rx - pillW * 0.5));
      // Sit in the top safe-area band (y=24) outside the Dynamic Island, or y=52 directly under it
      const baseY = inIslandBand ? 52 : 24;
      const pillY = baseY + tickRow * (pillH + 3);

      ticks.push(
        `<g class="optical-rail-tick-group">
          <rect x="${pillX.toFixed(1)}" y="${pillY.toFixed(1)}" width="${pillW.toFixed(1)}" height="${pillH}" rx="4" class="optical-rail-tick-bg" />
          <text x="${(pillX + pillW * 0.5).toFixed(1)}" y="${(pillY + pillH * 0.72).toFixed(1)}" text-anchor="middle" class="optical-rail-tick-text">${label}</text>
        </g>`
      );
    }
  }

  return `
    <svg class="optical-rails-svg" viewBox="0 0 ${logicalW} ${logicalH}" preserveAspectRatio="none" aria-hidden="true">
      ${lines.join("")}
      ${ticks.join("")}
    </svg>
  `;
}

// Renders the complete first-class Redline Studio tab (Screens | Contact Sheet | Raw Report).
export function renderRedlineStudioView({
  container,
  redlineData,
  graph,
  appearance,
  deviceProfile,
  dynamicTypeSize,
  scenarioId,
  artifactUrlFn,
  resolveFragmentRefFn,
  activeSubView = "screens",
  onChangeSubView,
  onJumpToScreen,
  onToggleRailsOnTree,
  showRailsOnTree = false,
}) {
  if (!container) return;

  if (!redlineData || !redlineData.available || !redlineData.report) {
    container.innerHTML = `
      <div class="redline-view-container">
        <div class="redline-empty-state">
          <h2>Optical Alignment Redline unavailable</h2>
          <p>This build does not include <code>layout.png</code> / <code>layout.txt</code>. Run <code>stebe build</code> without <code>--skip-visual-proof</code> to audit vertical rails and optical invariants.</p>
        </div>
      </div>
    `;
    return;
  }

  const report = redlineData.report;
  const allEdges = graph?.transitionEdges || [];
  const siteById = new Map((graph?.screenSites || []).map((s) => [s.screenSiteId, s]));
  const logicalW = deviceProfile?.logicalWidthPt || 402;
  const logicalH = deviceProfile?.logicalHeightPt || 874;

  // Filter screen cards to active appearance when multiple appearances exist
  const availableApps = new Set(report.screens.map((s) => s.appearance).filter(Boolean));
  const filteredScreens =
    availableApps.size > 1 && availableApps.has(appearance)
      ? report.screens.filter((s) => s.appearance === appearance)
      : report.screens;

  const totalRails = filteredScreens.reduce((sum, s) => sum + s.rails.length, 0);
  const isClean = report.errorCount === 0 && report.warningCount === 0;
  const statusClass = report.errorCount > 0 ? "is-error" : report.warningCount > 0 ? "is-warn" : "is-clean";
  const statusText = isClean
    ? `CLEAN · 0 errors · 0 warnings`
    : `${report.errorCount} err · ${report.warningCount} warn`;

  container.innerHTML = `
    <div class="redline-view-container">
      <div class="redline-header-bar">
        <div class="redline-header-copy">
          <div class="redline-title-row">
            <h1>Optical Alignment Redline</h1>
            <span class="redline-status-pill ${statusClass}">${escapeHtml(statusText)}</span>
          </div>
          <p>Automated post-render audit of vertical alignment rails, sibling leading-edge drift, icon-to-first-line optical centering, divider rails, bar collisions, and tap targets.</p>
        </div>

        <div class="redline-header-actions">
          <div class="pill-switcher redline-subview-switcher" role="tablist" aria-label="Redline view mode">
            <button class="pill-option ${activeSubView === "screens" ? "is-active" : ""}" data-redline-subview="screens" type="button">
              Screens (${filteredScreens.length})
            </button>
            <button class="pill-option ${activeSubView === "sheet" ? "is-active" : ""}" data-redline-subview="sheet" type="button">
              Contact Sheet
            </button>
            <button class="pill-option ${activeSubView === "report" ? "is-active" : ""}" data-redline-subview="report" type="button">
              layout.txt
            </button>
          </div>

          <button class="redline-tree-rails-btn ${showRailsOnTree ? "is-active" : ""}" id="redlineToggleTreeRailsBtn" type="button">
            <span class="rails-icon-bars" aria-hidden="true"><span></span><span></span></span>
            <span>${showRailsOnTree ? "Rails on Tree: On" : "Show Rails on Tree"}</span>
          </button>
        </div>
      </div>

      <div class="redline-kpi-strip">
        <div class="redline-kpi-card">
          <span class="redline-kpi-label">Audited Renders</span>
          <span class="redline-kpi-value">${report.totalScreens}</span>
        </div>
        <div class="redline-kpi-card">
          <span class="redline-kpi-label">Dominant Rails (${appearance === "dark" ? "Dark" : "Light"})</span>
          <span class="redline-kpi-value is-cyan">${totalRails}</span>
        </div>
        <div class="redline-kpi-card">
          <span class="redline-kpi-label">Optical Errors</span>
          <span class="redline-kpi-value ${report.errorCount === 0 ? "is-clean" : "is-error"}">${report.errorCount}</span>
        </div>
        <div class="redline-kpi-card">
          <span class="redline-kpi-label">Warnings</span>
          <span class="redline-kpi-value ${report.warningCount === 0 ? "is-clean" : "is-warn"}">${report.warningCount}</span>
        </div>
      </div>

      <div class="redline-body-slot" id="redlineBodySlot"></div>
    </div>
  `;

  container.querySelectorAll("[data-redline-subview]").forEach((btn) => {
    btn.addEventListener("click", () => {
      onChangeSubView && onChangeSubView(btn.dataset.redlineSubview);
    });
  });

  const treeRailsBtn = container.querySelector("#redlineToggleTreeRailsBtn");
  if (treeRailsBtn) {
    treeRailsBtn.addEventListener("click", () => {
      onToggleRailsOnTree && onToggleRailsOnTree();
    });
  }

  const slot = container.querySelector("#redlineBodySlot");
  if (activeSubView === "sheet") {
    renderContactSheetSubView(slot, redlineData);
  } else if (activeSubView === "report") {
    renderRawReportSubView(slot, report);
  } else {
    renderScreenCardsSubView({
      slot,
      entries: filteredScreens,
      graph,
      siteById,
      allEdges,
      logicalW,
      logicalH,
      appearance,
      deviceProfile,
      dynamicTypeSize,
      scenarioId,
      artifactUrlFn,
      resolveFragmentRefFn,
      onJumpToScreen,
    });
  }
}

function renderScreenCardsSubView({
  slot,
  entries,
  graph,
  siteById,
  allEdges,
  logicalW,
  logicalH,
  appearance,
  deviceProfile,
  dynamicTypeSize,
  scenarioId,
  artifactUrlFn,
  resolveFragmentRefFn,
  onJumpToScreen,
}) {
  const grid = document.createElement("div");
  grid.className = "redline-screens-grid";

  for (const entry of entries) {
    const site = siteById.get(entry.siteId);
    const alert = site ? isAlertScreen(site, allEdges) : entry.siteId.includes(".alert.");
    const cleanTitle = site
      ? formatCleanScreenTitle(site, alert)
      : entry.siteId.split(".").pop() || entry.siteId;

    const fragRef = resolveFragmentRefFn
      ? resolveFragmentRefFn(graph, {
          screenSiteId: entry.siteId,
          stateId: entry.stateId || site?.stackedStates?.[0]?.stateId || "preview",
          scenarioId,
          deviceProfileId: entry.deviceProfileId || deviceProfile?.profileId || "iphone-17-pro",
          appearance: entry.appearance || appearance,
          dynamicTypeSize: entry.dynamicTypeSize || dynamicTypeSize || "default",
        })
      : null;

    const imgUrl = fragRef?.referencePngPath ? artifactUrlFn(fragRef.referencePngPath, graph?.buildId) : "";
    const errs = entry.findings.filter((f) => f.severity === "error").length;
    const warns = entry.findings.filter((f) => f.severity === "warn").length;
    const badgeClass = errs > 0 ? "is-error" : warns > 0 ? "is-warn" : "is-clean";
    const badgeLabel =
      errs === 0 && warns === 0
        ? `CLEAN · ${entry.rails.length} ${entry.rails.length === 1 ? "rail" : "rails"}`
        : `${errs} err, ${warns} warn · ${entry.rails.length} rails`;

    // Build above-phone horizontal rail ruler ticks matching optical_redline.swift
    const topRulerTicks = entry.rails
      .slice(0, 6)
      .map((r) => {
        const pct = Math.max(3, Math.min(97, (r.x / logicalW) * 100));
        return `<span class="redline-ruler-tick" style="left:${pct.toFixed(2)}%">${Math.round(r.x)}</span>`;
      })
      .join("");

    const card = document.createElement("article");
    card.className = "redline-screen-card";
    card.innerHTML = `
      <div class="redline-card-header">
        <div class="redline-card-titles">
          <div class="redline-card-title">${escapeHtml(cleanTitle)}</div>
          <div class="redline-card-site">${escapeHtml(entry.siteId)}</div>
        </div>
        <button class="redline-jump-btn" type="button" title="Jump to this screen on App Tree with Rails enabled">Tree ↗</button>
      </div>

      <div class="redline-phone-stage">
        <div class="redline-ruler-bar" aria-hidden="true">${topRulerTicks}</div>
        <div class="redline-phone-frame" data-appearance="${escapeHtml(entry.appearance || appearance)}" style="aspect-ratio:${logicalW} / ${logicalH}">
          ${
            imgUrl
              ? `<img class="redline-phone-img" src="${escapeHtml(imgUrl)}" alt="${escapeHtml(cleanTitle)} optical redline" loading="lazy" decoding="async" />`
              : `<div class="redline-phone-missing">No PNG render</div>`
          }
          <div class="redline-phone-rails-overlay">
            ${buildRailsOverlaySvgMarkup(entry.rails, logicalW, logicalH, { showInlineTicks: false })}
          </div>
        </div>
      </div>

      <div class="redline-card-footer">
        <span class="redline-card-badge ${badgeClass}">${escapeHtml(badgeLabel)}</span>
        <div class="redline-rail-chips">
          ${
            entry.rails.length > 0
              ? entry.rails
                  .map(
                    (r) =>
                      `<span class="redline-rail-chip" title="${r.count} elements aligned on ${r.x}pt leading rail">${Math.round(r.x)}pt <em>×${r.count}</em></span>`
                  )
                  .join("")
              : `<span class="redline-rail-empty">Single-focus / spinner state</span>`
          }
        </div>
        ${
          entry.findings.length > 0
            ? `<div class="redline-findings-list">
                ${entry.findings
                  .map(
                    (f) => `
                  <div class="redline-finding-item is-${f.severity}">
                    <strong>[${f.severity.toUpperCase()}] ${escapeHtml(f.code)}</strong>: ${escapeHtml(f.detail)}
                    ${f.fix ? `<div class="redline-finding-fix">Fix: ${escapeHtml(f.fix)}</div>` : ""}
                  </div>
                `
                  )
                  .join("")}
              </div>`
            : ""
        }
      </div>
    `;

    card.querySelector(".redline-jump-btn").addEventListener("click", () => {
      onJumpToScreen && onJumpToScreen(entry.siteId);
    });
    card.querySelector(".redline-phone-frame").addEventListener("click", () => {
      onJumpToScreen && onJumpToScreen(entry.siteId);
    });

    grid.appendChild(card);
  }

  slot.innerHTML = "";
  slot.appendChild(grid);
}

function renderContactSheetSubView(slot, redlineData) {
  let zoom = 1;
  slot.innerHTML = `
    <div class="redline-sheet-shell">
      <div class="redline-sheet-toolbar">
        <div class="redline-sheet-meta">
          <strong>layout.png</strong>
          <span>Compiler-generated optical redline contact sheet (all Light &amp; Dark variants)</span>
        </div>
        <div class="redline-sheet-controls">
          <div class="hud-zoom-group" role="group" aria-label="Contact sheet zoom">
            <button class="hud-zoom-btn" id="sheetZoomOut" type="button" aria-label="Zoom out">−</button>
            <button class="hud-zoom-readout" id="sheetZoomReadout" type="button" title="Fit width">Fit</button>
            <button class="hud-zoom-btn" id="sheetZoomIn" type="button" aria-label="Zoom in">+</button>
            <button class="hud-fit-btn" id="sheetZoomActual" type="button">100%</button>
          </div>
          <a class="toolbar-action-pill redline-open-link" href="${escapeHtml(redlineData.contactSheetUrl)}" target="_blank" rel="noopener">Open PNG ↗</a>
        </div>
      </div>
      <div class="redline-sheet-viewport" id="redlineSheetViewport">
        <img class="redline-sheet-img" id="redlineSheetImg" src="${escapeHtml(redlineData.contactSheetUrl)}" alt="Optical alignment redline contact sheet (layout.png)" decoding="async" />
      </div>
    </div>
  `;

  const img = slot.querySelector("#redlineSheetImg");
  const readout = slot.querySelector("#sheetZoomReadout");
  let fitMode = true;

  const applySheetZoom = () => {
    if (fitMode) {
      img.style.width = "100%";
      img.style.maxWidth = "100%";
      readout.textContent = "Fit";
    } else {
      const natW = img.naturalWidth || 1480;
      img.style.maxWidth = "none";
      img.style.width = `${Math.round(natW * zoom)}px`;
      readout.textContent = `${Math.round(zoom * 100)}%`;
    }
  };

  slot.querySelector("#sheetZoomOut").addEventListener("click", () => {
    if (fitMode) {
      const vpW = slot.querySelector("#redlineSheetViewport").clientWidth - 24;
      const natW = img.naturalWidth || 1480;
      zoom = Math.max(0.25, Math.min(1, vpW / natW));
      fitMode = false;
    }
    zoom = Math.max(0.25, zoom * 0.8);
    applySheetZoom();
  });

  slot.querySelector("#sheetZoomIn").addEventListener("click", () => {
    if (fitMode) {
      const vpW = slot.querySelector("#redlineSheetViewport").clientWidth - 24;
      const natW = img.naturalWidth || 1480;
      zoom = Math.max(0.25, Math.min(1, vpW / natW));
      fitMode = false;
    }
    zoom = Math.min(2.2, zoom * 1.25);
    applySheetZoom();
  });

  readout.addEventListener("click", () => {
    fitMode = true;
    applySheetZoom();
  });

  slot.querySelector("#sheetZoomActual").addEventListener("click", () => {
    fitMode = false;
    zoom = 1;
    applySheetZoom();
  });
}

function renderRawReportSubView(slot, report) {
  const formattedLines = report.rawText
    .split(/\r?\n/)
    .map((line) => {
      const escaped = escapeHtml(line);
      if (line.startsWith("OPTICAL REDLINE COMPLETE:")) {
        return `<span class="rl-line rl-summary">${escaped}</span>`;
      }
      if (/^\s+\[ERROR\]/.test(line)) {
        return `<span class="rl-line rl-error">${escaped}</span>`;
      }
      if (/^\s+\[WARN\]/.test(line)) {
        return `<span class="rl-line rl-warn">${escaped}</span>`;
      }
      const highlighted = escaped
        .replace(/(rails=\[[^\]]*\])/g, '<span class="rl-rails">$1</span>')
        .replace(/(findings=0)\b/g, '<span class="rl-clean">$1</span>')
        .replace(/(findings=[1-9]\d*)\b/g, '<span class="rl-error">$1</span>');
      return `<span class="rl-line">${highlighted}</span>`;
    })
    .join("\n");

  slot.innerHTML = `
    <div class="redline-report-shell">
      <div class="redline-sheet-toolbar">
        <div class="redline-sheet-meta">
          <strong>layout.txt</strong>
          <span>Dense plain-text optical report read by coding agents after every build</span>
        </div>
        <button class="toolbar-action-pill" id="copyRedlineReportBtn" type="button">Copy report</button>
      </div>
      <pre class="redline-report-pre">${formattedLines}</pre>
    </div>
  `;

  const copyBtn = slot.querySelector("#copyRedlineReportBtn");
  copyBtn.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(report.rawText);
      copyBtn.textContent = "Copied";
      setTimeout(() => {
        copyBtn.textContent = "Copy report";
      }, 1500);
    } catch {}
  });
}

function escapeHtml(str) {
  return String(str || "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}
