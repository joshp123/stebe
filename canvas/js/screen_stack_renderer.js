// Renders iPhone hardware bezels, Shadow-DOM HTML/SVG fragments, compact canonical state steppers,
// Root TabView architectural buses, orthogonal connectors, and smallest-on-top per-device hit-boxes.

import { decodeRenderedScreenElementBoxes } from "./protobuf_bundle_decoder.js";
import { adaptTriggerFrameToDevice, buildRoundedOrthogonalPath } from "./multigraph_router.js";

export class ScreenStackRenderer {
  constructor({
    screensLayer,
    edgesSvgLayer,
    edgeLabelsLayer,
    swimlanesLayer,
    tooltipElement,
    onSelectState,
    onInspectScreen,
    onTriggerEdge,
  }) {
    this.screensLayer = screensLayer;
    this.edgesSvgLayer = edgesSvgLayer;
    this.edgeLabelsLayer = edgeLabelsLayer;
    this.swimlanesLayer = swimlanesLayer;
    this.tooltipElement = tooltipElement;

    this.onSelectState = onSelectState;
    this.onInspectScreen = onInspectScreen;
    this.onTriggerEdge = onTriggerEdge;

    this.fragmentHtmlCache = new Map();
    this.elementBoxesCache = new Map();
    this.phoneDomCache = new Map();
  }

  clearCachesForNewBuild() {
    if (this.fragmentHtmlCache.size > 500) {
      this.fragmentHtmlCache.clear();
    }
    if (this.elementBoxesCache.size > 500) {
      this.elementBoxesCache.clear();
    }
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
      (r) =>
        r.deviceProfileId === deviceProfileId &&
        (r.dynamicTypeSize || "default") === dynamicTypeSize
    );
    if (hit) return hit;

    hit = scenarioRefs.find((r) => r.deviceProfileId === deviceProfileId);
    if (hit) return hit;

    return scenarioRefs[0];
  }

  async fetchFragmentHtml(buildId, fragmentHtmlPath) {
    const cacheKey = `${buildId}|${fragmentHtmlPath}`;
    if (this.fragmentHtmlCache.has(cacheKey)) {
      return this.fragmentHtmlCache.get(cacheKey);
    }
    const res = await fetch(`/artifacts/${fragmentHtmlPath}?b=${encodeURIComponent(buildId)}`, {
      cache: "no-store",
    });
    if (!res.ok) {
      throw new Error(`HTTP ${res.status} fetching ${fragmentHtmlPath}`);
    }
    const rawHtml = await res.text();
    const dirPrefix = fragmentHtmlPath.includes("/")
      ? `/artifacts/${fragmentHtmlPath.slice(0, fragmentHtmlPath.lastIndexOf("/") + 1)}`
      : "/artifacts/renders/";
    const rewrittenHtml = rawHtml
      .replace(/(src|href)="assets\//g, `$1="${dirPrefix}assets/`)
      .replace(/url\((['"]?)assets\//g, `url($1${dirPrefix}assets/`);
    this.fragmentHtmlCache.set(cacheKey, rewrittenHtml);
    return rewrittenHtml;
  }

  async fetchElementBoxes(buildId, elementBoxesPbPath) {
    if (!elementBoxesPbPath) return null;
    const cacheKey = `${buildId}|${elementBoxesPbPath}`;
    if (this.elementBoxesCache.has(cacheKey)) {
      return this.elementBoxesCache.get(cacheKey);
    }
    const res = await fetch(`/artifacts/${elementBoxesPbPath}?b=${encodeURIComponent(buildId)}`, {
      cache: "no-store",
    });
    if (!res.ok) return null;
    const buf = await res.arrayBuffer();
    const decoded = decodeRenderedScreenElementBoxes(buf);
    this.elementBoxesCache.set(cacheKey, decoded);
    return decoded;
  }

  renderScene({
    graph,
    layout,
    deviceProfile,
    appearance,
    dynamicTypeSize,
    scenarioId,
    activeStateBySite,
    highlightedEdgeId,
    illuminatedSiteIds,
    onHoverEdge,
  }) {
    this.renderSwimlanes(layout);
    this.renderEdgesAndPills(layout, highlightedEdgeId, onHoverEdge);
    this.renderScreenNodes({
      graph,
      layout,
      deviceProfile,
      appearance,
      dynamicTypeSize,
      scenarioId,
      activeStateBySite,
      illuminatedSiteIds,
    });
  }

  renderSwimlanes(layout) {
    this.swimlanesLayer.innerHTML = "";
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

  renderEdgesAndPills(layout, highlightedEdgeId, onHoverEdge) {
    const svgNs = "http://www.w3.org/2000/svg";
    const w = Math.max(2000, layout.bounds.maxX + 400);
    const h = Math.max(1600, layout.bounds.maxY + 400);
    this.edgesSvgLayer.setAttribute("width", String(w));
    this.edgesSvgLayer.setAttribute("height", String(h));
    this.edgesSvgLayer.innerHTML = "";
    this.edgeLabelsLayer.innerHTML = "";

    const defs = document.createElementNS(svgNs, "defs");
    defs.innerHTML = `
      <marker id="edgeArrowDefault" viewBox="0 0 10 10" refX="8.2" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
        <path d="M 1.5 2 L 8.2 5 L 1.5 8" fill="none" stroke="#68707d" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" />
      </marker>
      <marker id="edgeArrowActive" viewBox="0 0 10 10" refX="8.2" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
        <path d="M 1.5 2 L 8.2 5 L 1.5 8" fill="none" stroke="#1d63dc" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" />
      </marker>
      <marker id="spineTickArrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="5.5" markerHeight="5.5" orient="auto-start-reverse">
        <path d="M 2 2.2 L 8 5 L 2 7.8" fill="none" stroke="#8b93a1" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" />
      </marker>
    `;
    this.edgesSvgLayer.appendChild(defs);

    // Draw Root TabView tree bus if present
    if (layout.tabSpine && layout.tabSpine.tabCentersX.length >= 2) {
      const sp = layout.tabSpine;
      const xs = sp.tabCentersX;
      const stem = document.createElementNS(svgNs, "path");
      stem.setAttribute("class", "tabview-spine-path");
      stem.setAttribute("d", `M ${sp.rootX.toFixed(1)} ${(sp.rootY + 15).toFixed(1)} L ${sp.rootX.toFixed(1)} ${sp.busY.toFixed(1)}`);
      this.edgesSvgLayer.appendChild(stem);

      for (const tx of xs) {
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
        branch.setAttribute("d", buildRoundedOrthogonalPath(pts, 14));
        branch.setAttribute("marker-end", "url(#spineTickArrow)");
        this.edgesSvgLayer.appendChild(branch);
      }
    }

    for (const item of layout.edges) {
      const isHighlighted =
        item.edge.edgeId === highlightedEdgeId ||
        item.groupedEdges.some((g) => g.edgeId === highlightedEdgeId);

      const path = document.createElementNS(svgNs, "path");
      let cls = "edge-curve-path";
      if (item.isReturn) cls += " is-return-edge";
      if (item.isUnverified) cls += " is-unverified-edge";
      if (isHighlighted) cls += " is-highlighted";
      path.setAttribute("class", cls);
      path.setAttribute("d", item.pathD);
      path.setAttribute("data-edge-id", item.edge.edgeId);
      path.setAttribute("marker-end", isHighlighted ? "url(#edgeArrowActive)" : "url(#edgeArrowDefault)");
      this.edgesSvgLayer.appendChild(path);

      if (!item.isReturn) {
        const dot = document.createElementNS(svgNs, "circle");
        dot.setAttribute("class", isHighlighted ? "edge-origin-dot is-highlighted" : "edge-origin-dot");
        dot.setAttribute("cx", item.x1.toFixed(1));
        dot.setAttribute("cy", item.y1.toFixed(1));
        dot.setAttribute("r", "3.5");
        this.edgesSvgLayer.appendChild(dot);
      }

      if (item.showPill) {
        const pill = document.createElement("button");
        pill.type = "button";
        pill.className = isHighlighted ? "edge-label-pill is-highlighted" : "edge-label-pill";
        pill.style.left = `${item.labelX.toFixed(1)}px`;
        pill.style.top = `${item.labelY.toFixed(1)}px`;

        const labelSpan = document.createElement("span");
        labelSpan.textContent = item.cleanLabel || item.edge.humanLabel || "Open";
        pill.appendChild(labelSpan);

        if (item.extraCount > 0) {
          const extra = document.createElement("span");
          extra.className = "edge-delta-tag";
          extra.textContent = `+${item.extraCount}`;
          pill.appendChild(extra);
        }

        pill.addEventListener("mouseenter", () => onHoverEdge && onHoverEdge(item.edge.edgeId));
        pill.addEventListener("mouseleave", () => onHoverEdge && onHoverEdge(null));
        pill.addEventListener("click", (ev) => {
          ev.stopPropagation();
          this.onTriggerEdge(item.edge);
        });
        this.edgeLabelsLayer.appendChild(pill);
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
    illuminatedSiteIds,
  }) {
    const activeDomKeys = new Set();
    const existingNodesByKey = new Map();
    for (const child of Array.from(this.screensLayer.children)) {
      if (child.dataset.nodeKey) {
        existingNodesByKey.set(child.dataset.nodeKey, child);
      }
    }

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
          <div class="screen-phones-row"></div>
        `;
        this.screensLayer.appendChild(container);
      }

      container.style.left = `${node.x}px`;
      container.style.top = `${node.y}px`;
      container.style.width = `${node.width}px`;

      if (illuminatedSiteIds && illuminatedSiteIds.size > 0) {
        const hit = illuminatedSiteIds.has(siteId);
        container.classList.toggle("is-illuminated", hit);
        container.classList.toggle("is-dimmed-by-filter", !hit);
      } else {
        container.classList.remove("is-illuminated", "is-dimmed-by-filter");
      }

      const activeStateId =
        node.focusedStateId || activeStateBySite.get(siteId) || node.states[0]?.stateId || "default";

      const headerEl = container.querySelector(".screen-node-header");
      this.populateScreenHeader(headerEl, site, node, activeStateId);

      const rowEl = container.querySelector(".screen-phones-row");

      if (site.presentationKind === "static_unreached") {
        rowEl.innerHTML = "";
        rowEl.appendChild(this.buildUnmountedWireframeCard(site, logicalW + 24, Math.min(420, logicalH)));
        continue;
      }

      const activeSt = node.states.find((s) => s.stateId === activeStateId) || node.states[0];
      if (!activeSt) continue;

      const slotId = "primary";
      const domKey = `${nodeKey}::${slotId}`;
      for (const child of Array.from(rowEl.children)) {
        if (child.dataset.slotId !== slotId) {
          rowEl.removeChild(child);
        }
      }
      let phoneItem = Array.from(rowEl.children).find((el) => el.dataset.slotId === slotId);
      if (!phoneItem) {
        phoneItem = this.phoneDomCache.get(domKey);
        if (!phoneItem) {
          phoneItem = this.createPhoneSlotElement(slotId);
          this.phoneDomCache.set(domKey, phoneItem);
        }
        rowEl.appendChild(phoneItem);
      }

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

      const shadowHost = phoneItem.querySelector(".fragment-shadow-host");
      if (!shadowHost.shadowRoot) {
        shadowHost.attachShadow({ mode: "open" });
      }

      const fragRef = this.resolveFragmentRef(graph, {
        screenSiteId: siteId,
        stateId: activeSt.stateId,
        scenarioId,
        deviceProfileId: deviceProfile.profileId,
        appearance,
        dynamicTypeSize,
      });

      if (fragRef && fragRef.fragmentHtmlPath) {
        const targetKey = `${graph.buildId}|${fragRef.fragmentHtmlPath}`;
        if (shadowHost.dataset.mountedKey !== targetKey) {
          shadowHost.dataset.wantedKey = targetKey;
          this.fetchFragmentHtml(graph.buildId, fragRef.fragmentHtmlPath)
            .then((html) => {
              if (shadowHost.dataset.wantedKey !== targetKey) return;
              requestAnimationFrame(() => {
                if (shadowHost.dataset.wantedKey !== targetKey) return;
                shadowHost.shadowRoot.innerHTML = html;
                shadowHost.dataset.mountedKey = targetKey;
              });
            })
            .catch(() => {});
        }
      }

      const hotspotsEl = phoneItem.querySelector(".hotspots-overlay-layer");
      this.populateHotspotsOverlay(hotspotsEl, graph, site, activeSt.stateId, scenarioId, deviceProfile, fragRef);
    }

    for (const [nKey, el] of existingNodesByKey.entries()) {
      if (!activeDomKeys.has(nKey)) {
        this.screensLayer.removeChild(el);
      }
    }
  }

  populateScreenHeader(headerEl, site, node, activeStateId) {
    headerEl.innerHTML = "";

    const topRow = document.createElement("div");
    topRow.className = "screen-header-top-row";

    const titleGroup = document.createElement("div");
    titleGroup.className = "screen-title-group";
    titleGroup.title = `Inspect ${site.swiftTypeName}`;
    titleGroup.addEventListener("click", (ev) => {
      ev.stopPropagation();
      this.onInspectScreen(site.screenSiteId);
    });

    const titleSpan = document.createElement("span");
    titleSpan.className = "screen-title-text";
    const baseTitle = site.displayTitle || site.swiftTypeName;
    const stateSubtitle = node.isStateNode ? node.states[0]?.displayTitle : "";
    titleSpan.textContent =
      stateSubtitle && stateSubtitle.toLowerCase() !== baseTitle.toLowerCase()
        ? `${baseTitle} · ${shortenModeTitle(stateSubtitle)}`
        : baseTitle;
    titleGroup.appendChild(titleSpan);

    if (site.presentationKind === "modal_sheet" && !/\bsheet$/i.test(baseTitle)) {
      const sheetBadge = document.createElement("span");
      sheetBadge.className = "screen-kind-badge";
      sheetBadge.textContent = "Sheet";
      titleGroup.appendChild(sheetBadge);
    } else if (site.presentationKind === "pushed_detail") {
      const pushBadge = document.createElement("span");
      pushBadge.className = "screen-kind-badge";
      pushBadge.textContent = "Detail";
      titleGroup.appendChild(pushBadge);
    }

    topRow.appendChild(titleGroup);

    // Compact single-pill canonical mode stepper (only when screen has >= 2 distinct modes)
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
      labelBtn.title = "Step through distinct rendered states";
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
      topRow.appendChild(stepper);
    }

    headerEl.appendChild(topRow);
  }

  createPhoneSlotElement(slotId) {
    const el = document.createElement("div");
    el.className = "phone-column-item";
    el.dataset.slotId = slotId;
    el.innerHTML = `
      <div class="device-bezel-frame">
        <div class="device-cutout-island" hidden></div>
        <div class="device-cutout-notch" hidden></div>
        <div class="device-viewport-mask">
          <div class="fragment-shadow-host"></div>
          <div class="hotspots-overlay-layer"></div>
        </div>
      </div>
    `;
    return el;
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

    const visibleOutgoing = allOutgoing.filter(
      (e) => e.triggerFramePt && e.triggerFramePt.width >= 10 && e.triggerFramePt.height >= 10 && !e.requiresScroll
    );

    const mountHotspots = (boxesMsg) => {
      hotspotsEl.innerHTML = "";

      const resolved = visibleOutgoing.map((edge) => {
        let frame = adaptTriggerFrameToDevice(edge.triggerFramePt, deviceProfile);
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
            if (Math.abs(matchedBox.framePt.y - frame.y) < 120) {
              frame = {
                x: Math.max(0, matchedBox.framePt.x - padX),
                y: Math.max(0, matchedBox.framePt.y - padY),
                width: matchedBox.framePt.width + padX * 2,
                height: matchedBox.framePt.height + padY * 2,
              };
            }
          }
        }
        const area = (frame?.width || 0) * (frame?.height || 0);
        return { edge, frame, area };
      });

      // Smallest hit-boxes mount last (highest z-order) so nested controls inside cards remain clickable.
      resolved.sort((a, b) => b.area - a.area);

      for (const { edge, frame } of resolved) {
        if (!frame) continue;
        const btn = document.createElement("button");
        btn.type = "button";
        btn.className = "screen-hotspot-target";
        btn.style.left = `${frame.x.toFixed(1)}px`;
        btn.style.top = `${frame.y.toFixed(1)}px`;
        btn.style.width = `${frame.width.toFixed(1)}px`;
        btn.style.height = `${frame.height.toFixed(1)}px`;

        const dstSite = siteById.get(edge.targetScreenSiteId);
        const dstState = dstSite?.stackedStates?.find((s) => s.stateId === edge.targetStateId);
        const dstName =
          edge.targetScreenSiteId === site.screenSiteId
            ? `State → ${dstState?.displayTitle || edge.targetStateId}`
            : `Go to ${dstSite?.displayTitle || edge.targetScreenSiteId}${dstState?.displayTitle ? ` (${dstState.displayTitle})` : ""}`;
        const tipText = `${edge.humanLabel}: ${dstName}`;

        btn.setAttribute("aria-label", tipText);
        btn.addEventListener("mouseenter", (ev) => this.showTooltip(tipText, ev.clientX, ev.clientY));
        btn.addEventListener("mousemove", (ev) => this.moveTooltip(ev.clientX, ev.clientY));
        btn.addEventListener("mouseleave", () => this.hideTooltip());
        btn.addEventListener("click", (ev) => {
          ev.stopPropagation();
          this.hideTooltip();
          this.onTriggerEdge(edge);
        });
        hotspotsEl.appendChild(btn);
      }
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
