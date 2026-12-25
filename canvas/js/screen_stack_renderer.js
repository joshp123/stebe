// High-performance incremental renderer for Stebe's spatial storyboard viewer.
// Key performance & craft design:
//   - Native PNG screens mount plain `<img>` directly inside the bezel (zero Shadow DOM overhead).
//   - Opposite appearance (Light/Dark) preloads quietly in idle time so switching is < 5ms.
//   - Screen hover, focus, and edge tracing update ONLY CSS classes on indexed DOM/SVG maps (< 0.5ms).
//   - Tiny `<canvas>` minimap draws once per layout and updates viewport rect via GPU transform.

import { decodeRenderedScreenElementBoxes, normalizeBasePath } from "./protobuf_bundle_decoder.js";
import { adaptTriggerFrameToDevice, buildRoundedOrthogonalPath } from "./multigraph_router.js";
import { buildRailsOverlaySvgMarkup, findRedlineEntryForScreen } from "./optical_redline_view.js";

export class ScreenStackRenderer {
  constructor({
    screensLayer,
    edgesSvgLayer,
    edgeLabelsLayer,
    swimlanesLayer,
    minimapCard,
    minimapCanvas,
    minimapViewportBox,
    tooltipElement,
    onSelectState,
    onHoverScreen,
    onFocusScreen,
    onDoubleClickScreen,
    onTriggerEdge,
    onMinimapNavigate,
    shouldIgnoreClick,
  }) {
    this.screensLayer = screensLayer;
    this.edgesSvgLayer = edgesSvgLayer;
    this.edgeLabelsLayer = edgeLabelsLayer;
    this.swimlanesLayer = swimlanesLayer;
    this.minimapCard = minimapCard;
    this.minimapCanvas = minimapCanvas;
    this.minimapViewportBox = minimapViewportBox;
    this.tooltipElement = tooltipElement;

    this.onSelectState = onSelectState;
    this.onHoverScreen = onHoverScreen;
    this.onFocusScreen = onFocusScreen;
    this.onDoubleClickScreen = onDoubleClickScreen;
    this.onTriggerEdge = onTriggerEdge;
    this.onMinimapNavigate = onMinimapNavigate;
    this.shouldIgnoreClick = shouldIgnoreClick;

    this.basePath = "/artifacts";
    this.isStaticMode = false;
    this.redlineReport = null;
    this.showRails = false;
    this.currentAppearance = "light";

    this.fragmentHtmlCache = new Map();
    this.elementBoxesCache = new Map();
    this.preloadedImageUrls = new Set();

    // Indexed maps for O(1) hover/focus updates without rebuilding DOM/SVG
    this.nodeElBySite = new Map();
    this.edgeItemById = new Map();
    this.edgePathById = new Map();
    this.edgeDotById = new Map();
    this.edgePillById = new Map();
    this.edgesTouchingSite = new Map();
    this.currentLayout = null;
    this.currentGraph = null;
    this.currentDeviceProfile = null;
    this.currentScenarioId = "";
    this.currentDynamicType = "default";
    this.currentActiveStateBySite = new Map();

    // Minimap projection state
    this.minimapTransform = null;
    this.bindMinimapPointerEvents();
  }

  setArtifactSource(basePath, isStaticMode = false) {
    this.basePath = normalizeBasePath(basePath);
    this.isStaticMode = isStaticMode;
  }

  setRedlineReport(report) {
    this.redlineReport = report || null;
    this.refreshRailsOverlays();
  }

  setShowRails(enabled) {
    this.showRails = Boolean(enabled);
    this.refreshRailsOverlays();
  }

  clearCachesForNewBuild() {
    if (this.fragmentHtmlCache.size > 400) this.fragmentHtmlCache.clear();
    if (this.elementBoxesCache.size > 400) this.elementBoxesCache.clear();
    if (this.preloadedImageUrls.size > 400) this.preloadedImageUrls.clear();
  }

  artifactUrl(relPath, buildId) {
    const cleanRel = String(relPath || "").replace(/^\/+/, "");
    const suffix = !this.isStaticMode && buildId ? `?b=${encodeURIComponent(buildId)}` : "";
    return `${this.basePath}/${cleanRel}${suffix}`;
  }

  resolveFragmentRef(graph, { screenSiteId, stateId, scenarioId, deviceProfileId, appearance, dynamicTypeSize }) {
    const refs = graph.renderedFragments || [];
    const scenarioRefs = scenarioId
      ? refs.filter((r) => r.scenarioId === scenarioId && r.screenSiteId === screenSiteId && r.stateId === stateId)
      : refs.filter((r) => r.screenSiteId === screenSiteId && r.stateId === stateId);

    if (scenarioRefs.length === 0) return null;

    let hit = scenarioRefs.find(
      (r) =>
        r.deviceProfileId === deviceProfileId &&
        r.appearance === appearance &&
        (r.dynamicTypeSize || "default") === dynamicTypeSize
    );
    if (hit) return hit;

    hit = scenarioRefs.find(
      (r) => r.deviceProfileId === deviceProfileId && (r.dynamicTypeSize || "default") === dynamicTypeSize
    );
    if (hit) return hit;

    hit = scenarioRefs.find((r) => r.deviceProfileId === deviceProfileId);
    if (hit) return hit;

    return scenarioRefs[0];
  }

  async fetchFragmentHtml(buildId, fragmentHtmlPath) {
    const cacheKey = `${this.basePath}|${buildId}|${fragmentHtmlPath}`;
    if (this.fragmentHtmlCache.has(cacheKey)) {
      return this.fragmentHtmlCache.get(cacheKey);
    }
    const url = this.artifactUrl(fragmentHtmlPath, buildId);
    const res = await fetch(url, { cache: this.isStaticMode ? "default" : "force-cache" });
    if (!res.ok) throw new Error(`HTTP ${res.status} fetching ${fragmentHtmlPath}`);
    const rawHtml = await res.text();
    const dirPrefix = fragmentHtmlPath.includes("/")
      ? `${this.basePath}/${fragmentHtmlPath.slice(0, fragmentHtmlPath.lastIndexOf("/") + 1)}`
      : `${this.basePath}/renders/`;
    const rewrittenHtml = rawHtml
      .replace(/(src|href)="assets\//g, `$1="${dirPrefix}assets/`)
      .replace(/url\((['"]?)assets\//g, `url($1${dirPrefix}assets/`);
    this.fragmentHtmlCache.set(cacheKey, rewrittenHtml);
    return rewrittenHtml;
  }

  async fetchElementBoxes(buildId, elementBoxesPbPath) {
    if (!elementBoxesPbPath) return null;
    const cacheKey = `${this.basePath}|${buildId}|${elementBoxesPbPath}`;
    if (this.elementBoxesCache.has(cacheKey)) {
      return this.elementBoxesCache.get(cacheKey);
    }
    const url = this.artifactUrl(elementBoxesPbPath, buildId);
    const res = await fetch(url, { cache: this.isStaticMode ? "default" : "force-cache" }).catch(() => null);
    if (res && res.ok) {
      const ct = (res.headers.get("content-type") || "").toLowerCase();
      if (!ct.includes("text/html")) {
        const buf = await res.arrayBuffer();
        const decoded = decodeRenderedScreenElementBoxes(buf);
        this.elementBoxesCache.set(cacheKey, decoded);
        return decoded;
      }
    }
    // Fallback to JSON element boxes if static host omits .pb
    const jsonPath = elementBoxesPbPath.replace(/\.pb$/, ".json");
    if (jsonPath !== elementBoxesPbPath) {
      const jRes = await fetch(this.artifactUrl(jsonPath, buildId)).catch(() => null);
      if (jRes && jRes.ok) {
        const parsed = await jRes.json();
        this.elementBoxesCache.set(cacheKey, parsed);
        return parsed;
      }
    }
    return null;
  }

  renderScene({
    graph,
    layout,
    deviceProfile,
    appearance,
    dynamicTypeSize,
    scenarioId,
    activeStateBySite,
    focusState,
    onHoverEdge,
  }) {
    this.currentGraph = graph;
    this.currentLayout = layout;
    this.currentDeviceProfile = deviceProfile;
    this.currentAppearance = appearance;
    this.currentScenarioId = scenarioId;
    this.currentDynamicType = dynamicTypeSize;
    this.currentActiveStateBySite = activeStateBySite;

    this.renderSwimlanesAndZones(layout);
    this.renderEdgesAndPills(layout, onHoverEdge);
    this.renderScreenNodes({
      graph,
      layout,
      deviceProfile,
      appearance,
      dynamicTypeSize,
      scenarioId,
      activeStateBySite,
    });
    this.refreshRailsOverlays();
    this.updateFocusVisuals(focusState);
    this.renderMinimap(layout);
    this.scheduleAlternateAppearancePreload(graph, layout, deviceProfile, appearance, dynamicTypeSize, scenarioId, activeStateBySite);
  }

  // Ultra-fast (< 5ms) appearance swap without touching layout, SVG edges, or hotspots.
  updateAppearanceInPlace(appearance) {
    if (!this.currentGraph || !this.currentLayout || !this.currentDeviceProfile) return;
    this.currentAppearance = appearance;
    const graph = this.currentGraph;
    const logicalW = this.currentDeviceProfile.logicalWidthPt || 402;
    const logicalH = this.currentDeviceProfile.logicalHeightPt || 874;

    for (const node of this.currentLayout.nodes) {
      const site = node.site;
      if (site.presentationKind === "static_unreached") continue;
      const container = this.nodeElBySite.get(node.nodeKey || node.screenSiteId);
      if (!container) continue;

      const activeStateId =
        node.focusedStateId || this.currentActiveStateBySite.get(node.screenSiteId) || node.states[0]?.stateId || "default";
      const activeSt = node.states.find((s) => s.stateId === activeStateId) || node.states[0];
      if (!activeSt) continue;

      const maskEl = container.querySelector(".device-viewport-mask");
      if (maskEl) maskEl.dataset.appearance = appearance;

      const fragRef = this.resolveFragmentRef(graph, {
        screenSiteId: node.screenSiteId,
        stateId: activeSt.stateId,
        scenarioId: this.currentScenarioId,
        deviceProfileId: this.currentDeviceProfile.profileId,
        appearance,
        dynamicTypeSize: this.currentDynamicType,
      });

      this.mountScreenSurface(container, graph, site, fragRef, logicalW, logicalH);
    }
    if (this.showRails) {
      this.refreshRailsOverlays();
    }
  }

  refreshRailsOverlays() {
    if (!this.currentLayout || !this.currentDeviceProfile) return;
    const logicalW = this.currentDeviceProfile.logicalWidthPt || 402;
    const logicalH = this.currentDeviceProfile.logicalHeightPt || 874;

    for (const node of this.currentLayout.nodes) {
      const container = this.nodeElBySite.get(node.nodeKey || node.screenSiteId);
      if (!container) continue;
      const railsLayer = container.querySelector(".optical-rails-layer");
      const railFooter = container.querySelector(".screen-rail-footer");
      if (!railsLayer) continue;

      if (!this.showRails || !this.redlineReport || node.site.presentationKind === "static_unreached") {
        railsLayer.hidden = true;
        if (railFooter) railFooter.hidden = true;
        continue;
      }

      const activeStateId =
        node.focusedStateId || this.currentActiveStateBySite.get(node.screenSiteId) || node.states[0]?.stateId || "";
      const entry = findRedlineEntryForScreen(this.redlineReport, {
        siteId: node.screenSiteId,
        stateId: activeStateId,
        deviceProfileId: this.currentDeviceProfile.profileId,
        appearance: this.currentAppearance,
        dynamicTypeSize: this.currentDynamicType,
      });

      if (!entry) {
        railsLayer.hidden = true;
        if (railFooter) railFooter.hidden = true;
        continue;
      }

      const key = `${entry.rawHeader}|${logicalW}|${logicalH}`;
      if (railsLayer.dataset.railsKey !== key) {
        railsLayer.dataset.railsKey = key;
        railsLayer.innerHTML = buildRailsOverlaySvgMarkup(entry.rails, logicalW, logicalH, {
          showInlineTicks: true,
        });
      }
      railsLayer.hidden = false;

      if (railFooter) {
        const errs = entry.findings.filter((f) => f.severity === "error").length;
        const warns = entry.findings.filter((f) => f.severity === "warn").length;
        railFooter.className = `screen-rail-footer ${errs > 0 ? "is-error" : warns > 0 ? "is-warn" : "is-clean"}`;
        railFooter.textContent =
          errs === 0 && warns === 0
            ? `CLEAN · ${entry.rails.length} ${entry.rails.length === 1 ? "rail" : "rails"}`
            : `${errs} err · ${warns} warn · ${entry.rails.length} rails`;
        railFooter.hidden = false;
      }
    }
  }

  scheduleAlternateAppearancePreload(graph, layout, deviceProfile, currentAppearance, dynamicTypeSize, scenarioId, activeStateBySite) {
    const altAppearance = currentAppearance === "dark" ? "light" : "dark";
    const hasAlt = (graph.renderedFragments || []).some((r) => r.appearance === altAppearance);
    if (!hasAlt) return;

    const doPreload = () => {
      if (this.currentGraph !== graph) return;
      for (const node of layout.nodes) {
        if (node.site.presentationKind === "static_unreached") continue;
        const activeStateId =
          node.focusedStateId || activeStateBySite.get(node.screenSiteId) || node.states[0]?.stateId || "default";
        const fragRef = this.resolveFragmentRef(graph, {
          screenSiteId: node.screenSiteId,
          stateId: activeStateId,
          scenarioId,
          deviceProfileId: deviceProfile.profileId,
          appearance: altAppearance,
          dynamicTypeSize,
        });
        if (!fragRef?.referencePngPath) continue;
        const url = this.artifactUrl(fragRef.referencePngPath, graph.buildId);
        if (this.preloadedImageUrls.has(url)) continue;
        this.preloadedImageUrls.add(url);
        const img = new Image();
        img.decoding = "async";
        img.src = url;
      }
    };

    if (typeof requestIdleCallback !== "undefined") {
      requestIdleCallback(doPreload, { timeout: 1200 });
    } else {
      setTimeout(doPreload, 350);
    }
  }

  renderSwimlanesAndZones(layout) {
    this.swimlanesLayer.innerHTML = "";

    for (const zone of layout.zones || []) {
      const box = document.createElement("div");
      box.className = `canvas-zone-frame is-zone-${zone.variant || "shared"}`;
      box.style.left = `${zone.x.toFixed(1)}px`;
      box.style.top = `${zone.y.toFixed(1)}px`;
      box.style.width = `${zone.width.toFixed(1)}px`;
      box.style.height = `${zone.height.toFixed(1)}px`;
      box.innerHTML = `
        <div class="canvas-zone-header">
          <span class="canvas-zone-title">${escapeHtml(zone.title)}</span>
          ${zone.subtitle ? `<span class="canvas-zone-subtitle">${escapeHtml(zone.subtitle)}</span>` : ""}
        </div>
      `;
      this.swimlanesLayer.appendChild(box);
    }

    for (const col of layout.columnHeaders || []) {
      const el = document.createElement("div");
      el.className = "column-stage-label";
      el.style.left = `${col.x}px`;
      el.style.top = `${col.y}px`;
      el.textContent = col.title;
      this.swimlanesLayer.appendChild(el);
    }

    if (layout.tabSpine) {
      const badge = document.createElement("div");
      badge.className = "root-tabview-badge";
      badge.style.left = `${layout.tabSpine.rootX.toFixed(1)}px`;
      badge.style.top = `${layout.tabSpine.rootY.toFixed(1)}px`;
      badge.textContent = layout.tabSpine.rootLabel;
      this.swimlanesLayer.appendChild(badge);
    }
  }

  renderEdgesAndPills(layout, onHoverEdge) {
    const svgNs = "http://www.w3.org/2000/svg";
    const w = Math.max(1200, Math.ceil(layout.bounds.maxX + 160));
    const h = Math.max(900, Math.ceil(layout.bounds.maxY + 160));
    this.edgesSvgLayer.setAttribute("width", String(w));
    this.edgesSvgLayer.setAttribute("height", String(h));
    this.edgesSvgLayer.innerHTML = "";
    this.edgeLabelsLayer.innerHTML = "";

    this.edgeItemById.clear();
    this.edgePathById.clear();
    this.edgeDotById.clear();
    this.edgePillById.clear();
    this.edgesTouchingSite.clear();

    const defs = document.createElementNS(svgNs, "defs");
    defs.innerHTML = `
      <marker id="edgeArrowDefault" viewBox="0 0 10 10" refX="8.2" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse">
        <path d="M 1.5 2 L 8.2 5 L 1.5 8" fill="none" stroke="context-stroke" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round" />
      </marker>
      <marker id="edgeArrowActive" viewBox="0 0 10 10" refX="8.2" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
        <path d="M 1.5 2 L 8.2 5 L 1.5 8" fill="none" stroke="context-stroke" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" />
      </marker>
    `;
    this.edgesSvgLayer.appendChild(defs);

    // Draw Root TabView tree bus if present
    if (layout.tabSpine && layout.tabSpine.tabCentersX.length >= 2) {
      const sp = layout.tabSpine;
      const stem = document.createElementNS(svgNs, "path");
      stem.setAttribute("class", "tabview-spine-path");
      stem.setAttribute(
        "d",
        `M ${sp.rootX.toFixed(1)} ${(sp.rootY + 18).toFixed(1)} L ${sp.rootX.toFixed(1)} ${sp.busY.toFixed(1)}`
      );
      this.edgesSvgLayer.appendChild(stem);

      for (const tx of sp.tabCentersX) {
        const branch = document.createElementNS(svgNs, "path");
        branch.setAttribute("class", "tabview-spine-path");
        const pts =
          Math.abs(tx - sp.rootX) < 2
            ? [
                { x: sp.rootX, y: sp.busY },
                { x: tx, y: sp.dropBottomY },
              ]
            : [
                { x: sp.rootX, y: sp.busY },
                { x: tx, y: sp.busY },
                { x: tx, y: sp.dropBottomY },
              ];
        branch.setAttribute("d", buildRoundedOrthogonalPath(pts, 16));
        branch.setAttribute("marker-end", "url(#edgeArrowDefault)");
        this.edgesSvgLayer.appendChild(branch);
      }
    }

    // Separate SVG layers: secondary curves behind, primary/local orthogonal paths on top
    const secondaryGroup = document.createElementNS(svgNs, "g");
    secondaryGroup.setAttribute("class", "edges-group-secondary");
    const primaryGroup = document.createElementNS(svgNs, "g");
    primaryGroup.setAttribute("class", "edges-group-primary");
    this.edgesSvgLayer.appendChild(secondaryGroup);
    this.edgesSvgLayer.appendChild(primaryGroup);

    const pillsFrag = document.createDocumentFragment();

    for (const item of layout.edges) {
      const edgeId = item.edge.edgeId;
      const srcId = item.edge.sourceScreenSiteId;
      const dstId = item.edge.targetScreenSiteId;
      this.edgeItemById.set(edgeId, item);

      if (!this.edgesTouchingSite.has(srcId)) this.edgesTouchingSite.set(srcId, []);
      if (!this.edgesTouchingSite.has(dstId)) this.edgesTouchingSite.set(dstId, []);
      this.edgesTouchingSite.get(srcId).push(item);
      if (dstId !== srcId) this.edgesTouchingSite.get(dstId).push(item);

      const targetGroup = item.tier === "secondary" ? secondaryGroup : primaryGroup;

      const path = document.createElementNS(svgNs, "path");
      let cls = `edge-curve-path is-tier-${item.tier || "primary"}`;
      if (item.isReturn) cls += " is-return-edge";
      if (item.isUnverified) cls += " is-unverified-edge";
      path.setAttribute("class", cls);
      path.setAttribute("d", item.pathD);
      path.setAttribute("data-edge-id", edgeId);
      path.setAttribute("marker-end", "url(#edgeArrowDefault)");
      targetGroup.appendChild(path);
      this.edgePathById.set(edgeId, path);

      if (!item.isReturn) {
        const dot = document.createElementNS(svgNs, "circle");
        dot.setAttribute("class", `edge-origin-dot is-tier-${item.tier || "primary"}`);
        dot.setAttribute("cx", item.x1.toFixed(1));
        dot.setAttribute("cy", item.y1.toFixed(1));
        dot.setAttribute("r", "4");
        targetGroup.appendChild(dot);
        this.edgeDotById.set(edgeId, dot);
      }

      if (item.showPill) {
        const pill = document.createElement("button");
        pill.type = "button";
        pill.className = `edge-label-pill is-tier-${item.tier || "primary"}`;
        pill.style.left = `${item.labelX.toFixed(1)}px`;
        pill.style.top = `${item.labelY.toFixed(1)}px`;
        pill.dataset.edgeId = edgeId;

        const labelSpan = document.createElement("span");
        labelSpan.textContent = item.cleanLabel || item.edge.humanLabel || "Open";
        pill.appendChild(labelSpan);

        if (item.extraCount > 0) {
          const extra = document.createElement("span");
          extra.className = "edge-delta-tag";
          extra.textContent = `+${item.extraCount}`;
          pill.appendChild(extra);
        }

        pill.addEventListener("mouseenter", () => onHoverEdge && onHoverEdge(edgeId));
        pill.addEventListener("mouseleave", () => onHoverEdge && onHoverEdge(null));
        pill.addEventListener("click", (ev) => {
          ev.stopPropagation();
          this.onTriggerEdge(item.edge);
        });
        pillsFrag.appendChild(pill);
        this.edgePillById.set(edgeId, pill);
      }
    }

    this.edgeLabelsLayer.appendChild(pillsFrag);
  }

  // O(nodes + edges) pure CSS class toggle — ZERO layout, ZERO SVG rebuild!
  updateFocusVisuals({
    hoveredSiteId = null,
    focusedSiteId = null,
    highlightedEdgeId = null,
    illuminatedSiteIds = null,
    showAllEdges = false,
  } = {}) {
    if (!this.currentLayout) return;

    this.edgesSvgLayer.classList.toggle("is-all-edges-mode", showAllEdges);
    this.edgeLabelsLayer.classList.toggle("is-all-edges-mode", showAllEdges);

    // 1. Component blast-radius illumination takes priority when active
    if (illuminatedSiteIds && illuminatedSiteIds.size > 0) {
      for (const node of this.currentLayout.nodes) {
        const el = this.nodeElBySite.get(node.nodeKey || node.screenSiteId);
        if (!el) continue;
        const hit = illuminatedSiteIds.has(node.screenSiteId);
        el.classList.toggle("is-illuminated", hit);
        el.classList.toggle("is-focused-screen", false);
        el.classList.toggle("is-neighbor-screen", false);
        el.classList.toggle("is-dimmed-by-filter", !hit);
      }
      for (const item of this.currentLayout.edges) {
        const id = item.edge.edgeId;
        this.edgePathById.get(id)?.classList.remove("is-highlighted", "is-traced", "is-dimmed-edge");
        this.edgeDotById.get(id)?.classList.remove("is-highlighted", "is-traced", "is-dimmed-edge");
        this.edgePillById.get(id)?.classList.remove("is-highlighted", "is-traced", "is-dimmed-edge");
      }
      return;
    }

    const activeSiteId = focusedSiteId || hoveredSiteId;
    const tracedEdgeIds = new Set();
    const neighborSiteIds = new Set();

    if (activeSiteId) {
      neighborSiteIds.add(activeSiteId);
      const touching = this.edgesTouchingSite.get(activeSiteId) || [];
      for (const item of touching) {
        tracedEdgeIds.add(item.edge.edgeId);
        neighborSiteIds.add(item.edge.sourceScreenSiteId);
        neighborSiteIds.add(item.edge.targetScreenSiteId);
      }
    }

    if (highlightedEdgeId) {
      const hItem = this.edgeItemById.get(highlightedEdgeId);
      if (hItem) {
        tracedEdgeIds.add(hItem.edge.edgeId);
        neighborSiteIds.add(hItem.edge.sourceScreenSiteId);
        neighborSiteIds.add(hItem.edge.targetScreenSiteId);
      }
    }

    const hasTrace = Boolean(activeSiteId || highlightedEdgeId);

    for (const node of this.currentLayout.nodes) {
      const el = this.nodeElBySite.get(node.nodeKey || node.screenSiteId);
      if (!el) continue;
      el.classList.remove("is-illuminated");
      const isFocused = node.screenSiteId === activeSiteId;
      const isNeighbor = neighborSiteIds.has(node.screenSiteId);
      el.classList.toggle("is-focused-screen", isFocused);
      el.classList.toggle("is-neighbor-screen", hasTrace && isNeighbor && !isFocused);
      el.classList.toggle("is-dimmed-by-filter", hasTrace && !isNeighbor);
    }

    for (const item of this.currentLayout.edges) {
      const id = item.edge.edgeId;
      const isHighlighted =
        id === highlightedEdgeId || item.groupedEdges.some((g) => g.edgeId === highlightedEdgeId);
      const isTraced = tracedEdgeIds.has(id);
      const isDimmed = hasTrace && !isTraced;

      const path = this.edgePathById.get(id);
      if (path) {
        path.classList.toggle("is-highlighted", isHighlighted);
        path.classList.toggle("is-traced", isTraced);
        path.classList.toggle("is-dimmed-edge", isDimmed);
        path.setAttribute("marker-end", isHighlighted || isTraced ? "url(#edgeArrowActive)" : "url(#edgeArrowDefault)");
      }
      const dot = this.edgeDotById.get(id);
      if (dot) {
        dot.classList.toggle("is-highlighted", isHighlighted);
        dot.classList.toggle("is-traced", isTraced);
        dot.classList.toggle("is-dimmed-edge", isDimmed);
      }
      const pill = this.edgePillById.get(id);
      if (pill) {
        pill.classList.toggle("is-highlighted", isHighlighted);
        pill.classList.toggle("is-traced", isTraced);
        pill.classList.toggle("is-dimmed-edge", isDimmed);
      }
    }
  }

  renderScreenNodes({
    graph,
    layout,
    deviceProfile,
    appearance,
    dynamicTypeSize,
    scenarioId,
    activeStateBySite,
  }) {
    const activeDomKeys = new Set();
    const existingNodesByKey = new Map();
    for (const child of Array.from(this.screensLayer.children)) {
      if (child.dataset.nodeKey) {
        existingNodesByKey.set(child.dataset.nodeKey, child);
      }
    }

    this.nodeElBySite.clear();

    const logicalW = deviceProfile?.logicalWidthPt || 402;
    const logicalH = deviceProfile?.logicalHeightPt || 874;
    const cornerR = deviceProfile?.cornerRadiusPt || 55;
    const cutoutKind = deviceProfile?.topCutoutKind || "dynamic_island";

    for (const node of layout.nodes) {
      const site = node.site;
      const siteId = node.screenSiteId;
      const nodeKey = node.nodeKey || siteId;
      activeDomKeys.add(nodeKey);

      let container = existingNodesByKey.get(nodeKey);
      if (!container) {
        container = document.createElement("article");
        container.className = "screen-site-node";
        container.dataset.nodeKey = nodeKey;
        container.dataset.siteId = siteId;
        container.innerHTML = `
          <div class="screen-node-header"></div>
          <div class="screen-phones-row">
            <div class="phone-column-item" data-slot-id="primary">
              <div class="device-bezel-frame">
                <div class="device-cutout-island" hidden></div>
                <div class="device-cutout-notch" hidden></div>
                <div class="device-viewport-mask">
                  <img class="native-screen-img" alt="" draggable="false" decoding="async" hidden />
                  <div class="fragment-shadow-host" hidden></div>
                  <div class="optical-rails-layer" hidden></div>
                  <div class="hotspots-overlay-layer"></div>
                </div>
                <div class="screen-rail-footer" hidden></div>
              </div>
            </div>
          </div>
        `;
        container.addEventListener("pointerenter", (ev) => {
          if (ev.pointerType === "touch") return;
          this.onHoverScreen && this.onHoverScreen(siteId);
        });
        container.addEventListener("pointerleave", (ev) => {
          if (ev.pointerType === "touch") return;
          this.onHoverScreen && this.onHoverScreen(null);
        });
        container.addEventListener("click", (ev) => {
          if (ev.target.closest("button")) return;
          if (this.shouldIgnoreClick && this.shouldIgnoreClick()) return;
          ev.stopPropagation();
          this.onFocusScreen && this.onFocusScreen(siteId);
        });
        container.addEventListener("dblclick", (ev) => {
          if (ev.target.closest("button")) return;
          ev.stopPropagation();
          this.onDoubleClickScreen && this.onDoubleClickScreen(siteId);
        });
        this.screensLayer.appendChild(container);
      }

      container.dataset.role = node.role || "primary";
      container.style.left = `${node.x}px`;
      container.style.top = `${node.y}px`;
      container.style.width = `${node.width}px`;
      this.nodeElBySite.set(nodeKey, container);

      const activeStateId =
        node.focusedStateId || activeStateBySite.get(siteId) || node.states[0]?.stateId || "default";

      const headerEl = container.querySelector(".screen-node-header");
      this.populateScreenHeader(headerEl, site, node, activeStateId);

      const rowEl = container.querySelector(".screen-phones-row");

      if (site.presentationKind === "static_unreached") {
        let unmountedCard = rowEl.querySelector(".unmounted-screen-card");
        const phoneSlot = rowEl.querySelector(".phone-column-item");
        if (phoneSlot) phoneSlot.hidden = true;
        if (!unmountedCard) {
          unmountedCard = this.buildUnmountedWireframeCard(site, logicalW + 24, Math.min(420, logicalH));
          rowEl.appendChild(unmountedCard);
        }
        continue;
      }

      const unmountedCard = rowEl.querySelector(".unmounted-screen-card");
      if (unmountedCard) unmountedCard.remove();
      const phoneItem = rowEl.querySelector(".phone-column-item");
      if (phoneItem) phoneItem.hidden = false;

      const activeSt = node.states.find((s) => s.stateId === activeStateId) || node.states[0];
      if (!activeSt) continue;

      const bezelEl = phoneItem.querySelector(".device-bezel-frame");
      bezelEl.style.width = `${logicalW + 24}px`;
      bezelEl.style.height = `${logicalH + 24}px`;
      bezelEl.style.borderRadius = `${cornerR + 10}px`;

      const maskEl = phoneItem.querySelector(".device-viewport-mask");
      maskEl.style.width = `${logicalW}px`;
      maskEl.style.height = `${logicalH}px`;
      maskEl.style.borderRadius = `${cornerR}px`;
      maskEl.dataset.appearance = appearance;

      const islandEl = phoneItem.querySelector(".device-cutout-island");
      const notchEl = phoneItem.querySelector(".device-cutout-notch");
      islandEl.hidden = cutoutKind !== "dynamic_island";
      notchEl.hidden = cutoutKind !== "notch";

      const fragRef = this.resolveFragmentRef(graph, {
        screenSiteId: siteId,
        stateId: activeSt.stateId,
        scenarioId,
        deviceProfileId: deviceProfile.profileId,
        appearance,
        dynamicTypeSize,
      });

      this.mountScreenSurface(container, graph, site, fragRef, logicalW, logicalH);

      const hotspotsEl = phoneItem.querySelector(".hotspots-overlay-layer");
      const hotspotKey = `${this.basePath}|${graph.buildId}|${siteId}|${activeSt.stateId}|${scenarioId}|${deviceProfile.profileId}`;
      if (hotspotsEl.dataset.mountedHotspotKey !== hotspotKey) {
        hotspotsEl.dataset.mountedHotspotKey = hotspotKey;
        this.populateHotspotsOverlay(hotspotsEl, graph, site, activeSt.stateId, scenarioId, deviceProfile, fragRef);
      }
    }

    for (const [nKey, el] of existingNodesByKey.entries()) {
      if (!activeDomKeys.has(nKey)) {
        this.screensLayer.removeChild(el);
      }
    }
  }

  mountScreenSurface(container, graph, site, fragRef, logicalW, logicalH) {
    const imgEl = container.querySelector(".native-screen-img");
    const shadowHost = container.querySelector(".fragment-shadow-host");
    if (!fragRef) return;

    if (fragRef.fragmentHtmlPath) {
      imgEl.hidden = true;
      shadowHost.hidden = false;
      if (!shadowHost.shadowRoot) {
        shadowHost.attachShadow({ mode: "open" });
      }
      const targetKey = `${this.basePath}|${graph.buildId}|${fragRef.fragmentHtmlPath}`;
      if (shadowHost.dataset.mountedKey !== targetKey) {
        shadowHost.dataset.wantedKey = targetKey;
        this.fetchFragmentHtml(graph.buildId, fragRef.fragmentHtmlPath)
          .then((html) => {
            if (shadowHost.dataset.wantedKey !== targetKey) return;
            shadowHost.shadowRoot.innerHTML = html;
            shadowHost.dataset.mountedKey = targetKey;
          })
          .catch(() => {});
      }
    } else if (fragRef.referencePngPath) {
      shadowHost.hidden = true;
      imgEl.hidden = false;
      const targetUrl = this.artifactUrl(fragRef.referencePngPath, graph.buildId);
      if (imgEl.dataset.mountedUrl !== targetUrl) {
        imgEl.dataset.mountedUrl = targetUrl;
        imgEl.alt = site.displayTitle || site.screenSiteId || "Rendered iOS screen";
        imgEl.width = logicalW;
        imgEl.height = logicalH;
        imgEl.src = targetUrl;
      }
    }
  }

  populateScreenHeader(headerEl, site, node, activeStateId) {
    const headerSig = `${node.cleanTitle}|${node.role}|${node.isAlert}|${node.sharedCallerCount}|${activeStateId}|${(node.canonicalStates || []).length}`;
    if (headerEl.dataset.headerSig === headerSig) return;
    headerEl.dataset.headerSig = headerSig;
    headerEl.innerHTML = "";

    const topRow = document.createElement("div");
    topRow.className = "screen-header-top-row";

    const titleGroup = document.createElement("div");
    titleGroup.className = "screen-title-group";
    titleGroup.title = `Click to focus & inspect ${site.swiftTypeName}`;

    const titleSpan = document.createElement("span");
    titleSpan.className = "screen-title-text";
    const baseTitle = node.cleanTitle || site.displayTitle || site.swiftTypeName;
    const stateSubtitle = node.isStateNode ? node.states[0]?.displayTitle : "";
    titleSpan.textContent =
      stateSubtitle && stateSubtitle.toLowerCase() !== baseTitle.toLowerCase()
        ? `${baseTitle} · ${shortenModeTitle(stateSubtitle)}`
        : baseTitle;
    titleGroup.appendChild(titleSpan);

    const badgesWrap = document.createElement("div");
    badgesWrap.className = "screen-header-badges";

    if (node.isAlert) {
      const b = document.createElement("span");
      b.className = "screen-kind-badge is-alert";
      b.textContent = "Alert";
      badgesWrap.appendChild(b);
    } else if (site.presentationKind === "modal_sheet") {
      const b = document.createElement("span");
      b.className = "screen-kind-badge is-sheet";
      b.textContent = "Sheet";
      badgesWrap.appendChild(b);
    } else if (node.role === "system_state") {
      const b = document.createElement("span");
      b.className = "screen-kind-badge is-system";
      b.textContent = "State";
      badgesWrap.appendChild(b);
    } else if (node.role === "root") {
      const b = document.createElement("span");
      b.className = "screen-kind-badge is-root";
      b.textContent = "Root";
      badgesWrap.appendChild(b);
    }

    if (node.sharedCallerCount >= 3) {
      const cb = document.createElement("span");
      cb.className = "screen-kind-badge is-shared";
      cb.textContent = `${node.sharedCallerCount} callers`;
      cb.title = `Reachable from ${node.sharedCallerCount} screens — hover or click to trace all callers`;
      badgesWrap.appendChild(cb);
    }

    topRow.appendChild(titleGroup);

    const rightWrap = document.createElement("div");
    rightWrap.className = "screen-header-right";
    if (badgesWrap.childNodes.length > 0) {
      rightWrap.appendChild(badgesWrap);
    }

    const canonical = node.canonicalStates || [];
    if (!node.isStateNode && canonical.length > 1 && site.presentationKind !== "static_unreached") {
      const activeObj = node.states.find((s) => s.stateId === activeStateId) || canonical[0];
      let canonIdx = canonical.findIndex((c) => c.stateId === activeStateId);
      if (canonIdx < 0 && activeObj) {
        const activeTitle = (activeObj.displayTitle || "").trim().toLowerCase();
        canonIdx = canonical.findIndex((c) => (c.displayTitle || "").trim().toLowerCase() === activeTitle);
      }
      if (canonIdx < 0) canonIdx = 0;

      const stepper = document.createElement("div");
      stepper.className = "state-stepper-pill";

      const prevBtn = document.createElement("button");
      prevBtn.type = "button";
      prevBtn.className = "state-stepper-arrow";
      prevBtn.textContent = "‹";
      prevBtn.setAttribute("aria-label", "Previous screen state");
      prevBtn.addEventListener("click", (ev) => {
        ev.stopPropagation();
        const nextIdx = (canonIdx - 1 + canonical.length) % canonical.length;
        this.onSelectState(site.screenSiteId, canonical[nextIdx].stateId);
      });

      const labelBtn = document.createElement("button");
      labelBtn.type = "button";
      labelBtn.className = "state-stepper-label";
      const curLabel = shortenModeTitle(activeObj?.displayTitle || canonical[canonIdx]?.displayTitle || "State");
      labelBtn.textContent = `${curLabel} · ${canonIdx + 1}/${canonical.length}`;
      labelBtn.addEventListener("click", (ev) => {
        ev.stopPropagation();
        const nextIdx = (canonIdx + 1) % canonical.length;
        this.onSelectState(site.screenSiteId, canonical[nextIdx].stateId);
      });

      const nextBtn = document.createElement("button");
      nextBtn.type = "button";
      nextBtn.className = "state-stepper-arrow";
      nextBtn.textContent = "›";
      nextBtn.setAttribute("aria-label", "Next screen state");
      nextBtn.addEventListener("click", (ev) => {
        ev.stopPropagation();
        const nextIdx = (canonIdx + 1) % canonical.length;
        this.onSelectState(site.screenSiteId, canonical[nextIdx].stateId);
      });

      stepper.appendChild(prevBtn);
      stepper.appendChild(labelBtn);
      stepper.appendChild(nextBtn);
      rightWrap.appendChild(stepper);
    }

    topRow.appendChild(rightWrap);
    headerEl.appendChild(topRow);
  }

  populateHotspotsOverlay(hotspotsEl, graph, site, stateId, scenarioId, deviceProfile, fragRef) {
    hotspotsEl.innerHTML = "";
    const siteById = new Map((graph.screenSites || []).map((s) => [s.screenSiteId, s]));

    const allOutgoing = (graph.transitionEdges || []).filter(
      (e) =>
        (!e.scenarioId || !scenarioId || e.scenarioId === scenarioId) &&
        e.sourceScreenSiteId === site.screenSiteId &&
        e.sourceStateId === stateId &&
        e.verificationSource !== "static_ast_only"
    );

    const mountHotspots = (boxesMsg) => {
      hotspotsEl.innerHTML = "";

      const candidates = allOutgoing.filter((e) => !e.requiresScroll);
      const resolved = [];
      for (const edge of candidates) {
        const hasStaticFrame =
          edge.triggerFramePt && edge.triggerFramePt.width >= 10 && edge.triggerFramePt.height >= 10;
        let frame = hasStaticFrame ? adaptTriggerFrameToDevice(edge.triggerFramePt, deviceProfile) : null;

        if (boxesMsg && boxesMsg.elements?.length && edge.humanLabel && edge.verificationSource !== "verified_tab_bar") {
          const wanted = edge.humanLabel.trim().toLowerCase();
          const matchedBox = boxesMsg.elements.find(
            (b) =>
              b.framePt &&
              b.framePt.width >= 14 &&
              b.framePt.height >= 14 &&
              b.renderedText &&
              b.renderedText.trim().toLowerCase() === wanted
          );
          if (matchedBox && matchedBox.framePt) {
            const padX = matchedBox.framePt.width < 40 ? 8 : 4;
            const padY = matchedBox.framePt.height < 34 ? 8 : 4;
            if (!frame || Math.abs(matchedBox.framePt.y - frame.y) < 120) {
              frame = {
                x: Math.max(0, matchedBox.framePt.x - padX),
                y: Math.max(0, matchedBox.framePt.y - padY),
                width: matchedBox.framePt.width + padX * 2,
                height: matchedBox.framePt.height + padY * 2,
              };
            }
          }
        }
        if (!frame || frame.width < 10 || frame.height < 10) continue;
        resolved.push({ edge, frame, area: frame.width * frame.height });
      }

      resolved.sort((a, b) => b.area - a.area);
      const frag = document.createDocumentFragment();

      for (const { edge, frame } of resolved) {
        const btn = document.createElement("button");
        btn.type = "button";
        btn.className = "screen-hotspot-target";
        btn.style.left = `${frame.x.toFixed(1)}px`;
        btn.style.top = `${frame.y.toFixed(1)}px`;
        btn.style.width = `${frame.width.toFixed(1)}px`;
        btn.style.height = `${frame.height.toFixed(1)}px`;

        const dstSite = siteById.get(edge.targetScreenSiteId);
        const dstName =
          edge.targetScreenSiteId === site.screenSiteId
            ? `State → ${edge.targetStateId}`
            : `Go to ${dstSite?.displayTitle || edge.targetScreenSiteId}`;
        const tipText = `${edge.humanLabel} → ${dstName}`;

        btn.setAttribute("aria-label", tipText);
        btn.addEventListener("mouseenter", (ev) => this.showTooltip(tipText, ev.clientX, ev.clientY));
        btn.addEventListener("mousemove", (ev) => this.moveTooltip(ev.clientX, ev.clientY));
        btn.addEventListener("mouseleave", () => this.hideTooltip());
        btn.addEventListener("click", (ev) => {
          ev.stopPropagation();
          this.hideTooltip();
          this.onTriggerEdge(edge);
        });
        frag.appendChild(btn);
      }
      hotspotsEl.appendChild(frag);
    };

    mountHotspots(null);
    if (fragRef?.elementBoxesPbPath) {
      this.fetchElementBoxes(graph.buildId, fragRef.elementBoxesPbPath)
        .then((boxes) => {
          if (boxes) mountHotspots(boxes);
        })
        .catch(() => {});
    }
  }

  // Lightweight 0.2ms Minimap canvas (drawn once per layout; viewport rect updated via GPU transform)
  renderMinimap(layout) {
    if (!this.minimapCanvas || !layout) return;
    const ctx = this.minimapCanvas.getContext("2d");
    const cw = this.minimapCanvas.width;
    const ch = this.minimapCanvas.height;
    ctx.clearRect(0, 0, cw, ch);

    const b = layout.bounds;
    if (!b || b.width <= 0 || b.height <= 0) return;

    const pad = 14;
    const scale = Math.min((cw - pad * 2) / b.width, (ch - pad * 2) / b.height);
    const offsetX = (cw - b.width * scale) * 0.5 - b.minX * scale;
    const offsetY = (ch - b.height * scale) * 0.5 - b.minY * scale;

    this.minimapTransform = { scale, offsetX, offsetY, cssWidth: cw / 2, cssHeight: ch / 2 };

    const isDark = document.body.classList.contains("studio-desk-dark");

    // Draw zone frames subtly
    for (const zone of layout.zones || []) {
      ctx.fillStyle = isDark ? "rgba(255,255,255,0.05)" : "rgba(20,22,26,0.045)";
      ctx.strokeStyle = isDark ? "rgba(255,255,255,0.14)" : "rgba(20,22,26,0.12)";
      ctx.lineWidth = 1;
      const zx = zone.x * scale + offsetX;
      const zy = zone.y * scale + offsetY;
      const zw = zone.width * scale;
      const zh = zone.height * scale;
      ctx.beginPath();
      ctx.roundRect(zx, zy, zw, zh, 6);
      ctx.fill();
      ctx.stroke();
    }

    // Draw screen silhouettes
    for (const node of layout.nodes) {
      const nx = node.bezelX * scale + offsetX;
      const ny = node.bezelY * scale + offsetY;
      const nw = Math.max(4, node.phoneW * scale);
      const nh = Math.max(8, node.phoneH * scale);

      if (node.role === "root") {
        ctx.fillStyle = isDark ? "#5b9bff" : "#1d63dc";
      } else if (node.role === "shared_modal") {
        ctx.fillStyle = isDark ? "rgba(129, 140, 248, 0.72)" : "rgba(79, 70, 229, 0.58)";
      } else if (node.isAlert) {
        ctx.fillStyle = isDark ? "rgba(251, 191, 36, 0.65)" : "rgba(217, 119, 6, 0.55)";
      } else if (node.role === "system_state") {
        ctx.fillStyle = isDark ? "rgba(148, 163, 184, 0.4)" : "rgba(100, 116, 139, 0.35)";
      } else {
        ctx.fillStyle = isDark ? "rgba(226, 232, 240, 0.65)" : "rgba(30, 41, 59, 0.42)";
      }
      ctx.beginPath();
      ctx.roundRect(nx, ny, nw, nh, 3);
      ctx.fill();
    }
  }

  updateMinimapViewport(visibleWorldRect, currentScale, layoutBounds, zoomChanged = true) {
    if (!this.minimapViewportBox || !this.minimapCard || !this.minimapTransform) return;
    const { scale, offsetX, offsetY } = this.minimapTransform;
    const cssScale = scale * 0.5;
    const cssOffX = offsetX * 0.5;
    const cssOffY = offsetY * 0.5;

    const rawX = visibleWorldRect.x * cssScale + cssOffX;
    const rawY = visibleWorldRect.y * cssScale + cssOffY;
    const rawW = Math.max(12, visibleWorldRect.width * cssScale);
    const rawH = Math.max(10, visibleWorldRect.height * cssScale);

    const x = Math.max(0, Math.min(160 - 12, rawX));
    const y = Math.max(0, Math.min(100 - 10, rawY));
    const w = Math.max(12, Math.min(160 - x, rawW - Math.max(0, -rawX)));
    const h = Math.max(10, Math.min(100 - y, rawH - Math.max(0, -rawY)));

    this.minimapViewportBox.style.transform = `translate3d(${x.toFixed(1)}px, ${y.toFixed(1)}px, 0)`;
    if (zoomChanged) {
      this.minimapViewportBox.style.width = `${w.toFixed(1)}px`;
      this.minimapViewportBox.style.height = `${h.toFixed(1)}px`;
    }

    const coversAll =
      layoutBounds &&
      visibleWorldRect.width >= layoutBounds.width * 0.94 &&
      visibleWorldRect.height >= layoutBounds.height * 0.94;
    this.minimapCard.classList.toggle("is-idle-overview", Boolean(coversAll));
  }

  bindMinimapPointerEvents() {
    if (!this.minimapCard) return;
    let dragging = false;
    const jumpToClient = (clientX, clientY) => {
      if (!this.minimapTransform || !this.onMinimapNavigate) return;
      const rect = this.minimapCard.getBoundingClientRect();
      const px = (clientX - rect.left) * 2;
      const py = (clientY - rect.top) * 2;
      const worldX = (px - this.minimapTransform.offsetX) / this.minimapTransform.scale;
      const worldY = (py - this.minimapTransform.offsetY) / this.minimapTransform.scale;
      this.onMinimapNavigate(worldX, worldY);
    };

    this.minimapCard.addEventListener("pointerdown", (ev) => {
      ev.stopPropagation();
      dragging = true;
      this.minimapCard.setPointerCapture(ev.pointerId);
      jumpToClient(ev.clientX, ev.clientY);
    });
    this.minimapCard.addEventListener("pointermove", (ev) => {
      if (!dragging) return;
      jumpToClient(ev.clientX, ev.clientY);
    });
    const endDrag = () => {
      dragging = false;
    };
    this.minimapCard.addEventListener("pointerup", endDrag);
    this.minimapCard.addEventListener("pointercancel", endDrag);
  }

  buildUnmountedWireframeCard(site, width, height) {
    const card = document.createElement("div");
    card.className = "unmounted-screen-card";
    card.style.width = `${width}px`;
    card.style.minHeight = `${height}px`;

    const loc = site.sourceLocation
      ? `${site.sourceLocation.relativeFilePath}:${site.sourceLocation.startLine}`
      : "Swift source";
    const callers = (site.callerScreenSiteIds || []).join(", ") || "No runtime caller reached";
    const reason = site.unverifiedSites?.[0]?.reason || "Declared in Swift source but not mounted in active scenarios.";

    card.innerHTML = `
      <div>
        <span class="unmounted-card-badge">Declared in Source · Unmounted</span>
        <div class="unmounted-card-title" style="margin-top:12px">${escapeHtml(site.displayTitle)}</div>
        <div class="unmounted-card-meta" style="margin-top:4px;font-family:ui-monospace,Menlo,monospace">${escapeHtml(site.swiftTypeName)} · ${escapeHtml(loc)}</div>
      </div>
      <div class="unmounted-card-meta">
        <div><strong>Static callers:</strong> ${escapeHtml(callers)}</div>
        <div style="margin-top:8px">${escapeHtml(reason)}</div>
      </div>
      <div class="unmounted-card-meta">
        <strong>Reusable components (${(site.usedComponentNames || []).length}):</strong>
        ${escapeHtml((site.usedComponentNames || []).slice(0, 8).join(", ") || "None")}
      </div>
    `;
    return card;
  }

  showTooltip(text, clientX, clientY) {
    if (!this.tooltipElement) return;
    this.tooltipElement.textContent = text;
    this.tooltipElement.hidden = false;
    this.moveTooltip(clientX, clientY);
  }

  moveTooltip(clientX, clientY) {
    if (!this.tooltipElement || this.tooltipElement.hidden) return;
    this.tooltipElement.style.left = `${Math.min(window.innerWidth - 320, clientX + 14)}px`;
    this.tooltipElement.style.top = `${Math.min(window.innerHeight - 64, clientY + 14)}px`;
  }

  hideTooltip() {
    if (this.tooltipElement) {
      this.tooltipElement.hidden = true;
    }
  }
}

function shortenModeTitle(label) {
  if (!label) return "Default";
  const cleaned = String(label).replace(/^From\s+/i, "").trim();
  return cleaned.length > 16 ? `${cleaned.slice(0, 15).trimEnd()}…` : cleaned;
}

function escapeHtml(str) {
  return String(str || "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}
