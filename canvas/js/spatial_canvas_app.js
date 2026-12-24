// Main controller for Stebe's decoupled read-only spatial viewer.
// Consumes ONLY the compiled Protobuf + HTML bundle (`/artifacts/*.pb` + `/artifacts/renders/*.fragment.html`),
// supports isolated flow subgraphs, stacked screen states, interactive click-through, live device /
// light-dark / Dynamic Type / scenario switching, component blast-radius illumination, and SSE auto-sync.

import { fetchCompiledProtobufBundle } from "./protobuf_bundle_decoder.js";
import { ViewportPanZoomEngine } from "./viewport_pan_zoom_engine.js";
import { computeAppTreeLayout } from "./multigraph_router.js";
import { ScreenStackRenderer } from "./screen_stack_renderer.js";

class StebeSpatialViewerApp {
  constructor() {
    this.graph = null;
    this.scenarioManifest = null;
    this.currentLayout = null;

    // UI State
    this.activeTab = "map";
    this.activeFlowId = "all";
    this.showUnmounted = false;
    this.activeDeviceProfileId = "iphone-17-pro";
    this.activeAppearance = "light";
    this.activeDynamicType = "default";
    this.activeScenarioId = "";
    this.interactiveMode = true;

    this.activeStateBySite = new Map();
    this.inspectedSiteId = null;
    this.highlightedEdgeId = null;
    this.illuminatedComponentName = null;
    this.navigationHistory = [];

    this.cacheElements();
    this.initEngines();
    this.bindControls();
  }

  cacheElements() {
    this.appNameEl = document.getElementById("toolbarAppName");
    this.syncPillEl = document.getElementById("syncStatusPill");
    this.syncTextEl = document.getElementById("syncStatusText");
    this.sharedCountEl = document.getElementById("sharedComponentsCount");
    this.flowBarEl = document.getElementById("flowFocusBar");

    this.deviceSwitcherEl = document.getElementById("deviceSwitcher");
    this.appearanceSwitcherEl = document.getElementById("appearanceSwitcher");
    this.dynamicTypeSwitcherEl = document.getElementById("dynamicTypeSwitcher");

    this.scenarioBtnEl = document.getElementById("scenarioTriggerButton");
    this.scenarioLabelEl = document.getElementById("scenarioTriggerLabel");
    this.scenarioMenuEl = document.getElementById("scenarioPopoverMenu");

    this.interactiveBtnEl = document.getElementById("interactiveToggleButton");
    this.fitBtnEl = document.getElementById("fitAllButton");
    this.deskThemeBtnEl = document.getElementById("deskThemeToggle");

    this.bannerEl = document.getElementById("illuminationBanner");
    this.bannerTextEl = document.getElementById("illuminationBannerText");
    this.bannerBackBtnEl = document.getElementById("illuminationBackButton");
    this.bannerClearBtnEl = document.getElementById("illuminationClearButton");

    this.stageEl = document.getElementById("canvasViewportStage");
    this.worldEl = document.getElementById("canvasWorldLayer");
    this.swimlanesEl = document.getElementById("swimlanesLayer");
    this.edgesSvgEl = document.getElementById("multigraphEdgesLayer");
    this.screensEl = document.getElementById("screensLayer");
    this.edgeLabelsEl = document.getElementById("edgeLabelsLayer");

    this.zoomPillEl = document.getElementById("zoomReadoutPill");
    this.summaryPillEl = document.getElementById("canvasSummaryPill");
    this.inspectorEl = document.getElementById("screenInspectorDrawer");
    this.componentsViewEl = document.getElementById("componentsGalleryView");
    this.tooltipEl = document.getElementById("studioToastTooltip");
  }

  initEngines() {
    document.body.classList.toggle("is-interactive-mode", this.interactiveMode);

    this.viewport = new ViewportPanZoomEngine(this.stageEl, this.worldEl, ({ scale }) => {
      if (this.zoomPillEl) {
        this.zoomPillEl.textContent = `${Math.round(scale * 100)}%`;
      }
    });

    this.renderer = new ScreenStackRenderer({
      screensLayer: this.screensEl,
      edgesSvgLayer: this.edgesSvgEl,
      edgeLabelsLayer: this.edgeLabelsEl,
      swimlanesLayer: this.swimlanesEl,
      tooltipElement: this.tooltipEl,
      onSelectState: (siteId, stateId) => {
        this.activeStateBySite.set(siteId, stateId);
        this.refreshCanvas(false);
        if (this.inspectedSiteId === siteId) this.renderInspector();
      },
      onInspectScreen: (siteId) => {
        this.inspectedSiteId = siteId;
        this.renderInspector();
      },
      onTriggerEdge: (edge) => this.executeTransitionClickThrough(edge),
    });
  }

  bindControls() {
    // Workspace view tabs (App Tree | Shared Components)
    document.querySelectorAll(".segmented-tab").forEach((btn) => {
      btn.addEventListener("click", () => {
        this.setActiveTab(btn.dataset.tab);
      });
    });

    // Device profile switcher
    this.deviceSwitcherEl.addEventListener("click", (ev) => {
      const btn = ev.target.closest("[data-device]");
      if (!btn) return;
      this.activeDeviceProfileId = btn.dataset.device;
      this.syncSegmentedButtons(this.deviceSwitcherEl, "device", this.activeDeviceProfileId);
      this.refreshCanvas(false);
    });

    // Light / Dark switcher (respects root App `.preferredColorScheme` locks)
    this.appearanceSwitcherEl.addEventListener("click", (ev) => {
      const btn = ev.target.closest("[data-appearance]");
      if (!btn || btn.disabled) return;
      this.activeAppearance = btn.dataset.appearance;
      this.syncSegmentedButtons(this.appearanceSwitcherEl, "appearance", this.activeAppearance);
      this.refreshCanvas(false);
    });

    // Dynamic Type (100% / AX1) switcher
    this.dynamicTypeSwitcherEl.addEventListener("click", (ev) => {
      const btn = ev.target.closest("[data-dyntype]");
      if (!btn) return;
      this.activeDynamicType = btn.dataset.dyntype;
      this.syncSegmentedButtons(this.dynamicTypeSwitcherEl, "dyntype", this.activeDynamicType);
      this.refreshCanvas(false);
    });

    // Scenario popover
    this.scenarioBtnEl.addEventListener("click", (ev) => {
      ev.stopPropagation();
      this.scenarioMenuEl.hidden = !this.scenarioMenuEl.hidden;
    });
    document.addEventListener("click", () => {
      this.scenarioMenuEl.hidden = true;
    });

    // Interactive click-through toggle
    this.interactiveBtnEl.addEventListener("click", () => {
      this.interactiveMode = !this.interactiveMode;
      this.interactiveBtnEl.classList.toggle("is-active", this.interactiveMode);
      document.body.classList.toggle("is-interactive-mode", this.interactiveMode);
    });

    // Fit button
    this.fitBtnEl.addEventListener("click", () => {
      if (this.currentLayout) {
        this.viewport.fitBounds(this.currentLayout.bounds, true);
      }
    });

    // Drafting desk theme toggle
    this.deskThemeBtnEl.addEventListener("click", () => {
      const isDark = document.body.classList.toggle("studio-desk-dark");
      document.body.classList.toggle("studio-desk-light", !isDark);
    });

    // Illumination / navigation breadcrumb banner actions
    this.bannerBackBtnEl.addEventListener("click", () => {
      const prev = this.navigationHistory.pop();
      if (!prev) return;
      this.activeStateBySite.set(prev.siteId, prev.stateId);
      this.highlightedEdgeId = null;
      this.updateBanner();
      this.refreshCanvas(false);
      const node = this.currentLayout?.nodeBySite.get(prev.siteId);
      if (node) {
        this.viewport.focusOnWorldRect(node, Math.max(0.75, Math.min(1.0, this.viewport.scale)));
      }
    });

    this.bannerClearBtnEl.addEventListener("click", () => {
      this.illuminatedComponentName = null;
      this.navigationHistory = [];
      this.highlightedEdgeId = null;
      this.updateBanner();
      this.refreshCanvas(false);
    });

    // Keyboard shortcuts (F = Fit, I = Interactive, Esc = close inspector / clear filter)
    window.addEventListener("keydown", (ev) => {
      if (ev.target && (ev.target.tagName === "INPUT" || ev.target.tagName === "TEXTAREA")) return;
      if (ev.key === "f" || ev.key === "F") {
        if (this.currentLayout) this.viewport.fitBounds(this.currentLayout.bounds, true);
      } else if (ev.key === "i" || ev.key === "I") {
        this.interactiveBtnEl.click();
      } else if (ev.key === "Escape") {
        if (this.inspectedSiteId) {
          this.inspectedSiteId = null;
          this.inspectorEl.hidden = true;
        } else if (this.illuminatedComponentName || this.navigationHistory.length > 0) {
          this.bannerClearBtnEl.click();
        }
      }
    });

    if (typeof ResizeObserver !== "undefined") {
      let lastStageW = 0;
      let lastStageH = 0;
      const ro = new ResizeObserver((entries) => {
        const cr = entries[0]?.contentRect;
        if (!cr || cr.width <= 0 || cr.height <= 0) return;
        if (Math.abs(cr.width - lastStageW) > 4 || Math.abs(cr.height - lastStageH) > 4) {
          const hadPrior = lastStageW > 0;
          lastStageW = cr.width;
          lastStageH = cr.height;
          if (hadPrior && this.currentLayout && this.activeTab === "map") {
            this.viewport.fitBounds(this.currentLayout.bounds, false);
          }
        }
      });
      ro.observe(this.stageEl);
    }
  }

  async start() {
    await this.loadBundle(true);
    this.connectLiveSyncEvents();
  }

  async loadBundle(fitOnLoad = false) {
    try {
      const { graph, scenarios } = await fetchCompiledProtobufBundle();
      const prevBuildId = this.graph?.buildId;
      this.graph = graph;
      this.scenarioManifest = scenarios;

      if (prevBuildId && prevBuildId !== graph.buildId) {
        this.renderer.clearCachesForNewBuild();
      }

      if (!this.activeScenarioId || !this.hasScenario(this.activeScenarioId)) {
        this.activeScenarioId =
          scenarios.defaultScenarioId ||
          scenarios.scenarios?.[0]?.scenarioId ||
          graph.availableScenarioIds?.[0] ||
          "default";
      }

      // Ensure device profile exists in bundle
      if (
        graph.deviceProfiles?.length > 0 &&
        !graph.deviceProfiles.some((p) => p.profileId === this.activeDeviceProfileId)
      ) {
        this.activeDeviceProfileId = graph.deviceProfiles[0].profileId;
      }

      // Honour root `@main App` `.preferredColorScheme` lock when declared on root WindowGroup
      this.applyLockedAppearanceConstraint();

      this.reconcileActiveStatesForContext();
      this.renderTopbarMetadata();
      this.renderFlowPills();
      this.renderScenarioMenu();
      this.renderSharedComponentsView();
      this.refreshCanvas(fitOnLoad);
      if (this.inspectedSiteId) {
        this.renderInspector();
      }
      this.setSyncStatus("in_sync", "In sync");
    } catch (err) {
      console.error("Failed loading Protobuf bundle:", err);
      this.setSyncStatus("error", "Bundle error");
    }
  }

  connectLiveSyncEvents() {
    const es = new EventSource("/api/events");
    es.addEventListener("connected", (ev) => {
      try {
        const data = JSON.parse(ev.data);
        if (data.rebuilding) {
          this.setSyncStatus("rebuilding", "Rebuilding…");
        } else if (data.buildError) {
          this.setSyncStatus("error", "Out of sync · Build failed", data.buildError);
        } else if (data.buildId && this.graph && data.buildId !== this.graph.buildId) {
          this.loadBundle(false);
        }
      } catch {}
    });
    es.addEventListener("build_started", () => {
      this.setSyncStatus("rebuilding", "Rebuilding…");
    });
    es.addEventListener("build_updated", () => {
      this.loadBundle(false);
    });
    es.addEventListener("build_failed", (ev) => {
      let detail = "";
      try {
        detail = JSON.parse(ev.data)?.error || "";
      } catch {}
      this.setSyncStatus("error", "Out of sync · Build failed", detail);
    });
  }

  setSyncStatus(state, label, errorDetail = "") {
    this.syncTextEl.textContent = label;
    this.syncPillEl.classList.toggle("is-rebuilding", state === "rebuilding");
    this.syncPillEl.classList.toggle("is-error", state === "error");
    this.syncPillEl.title = errorDetail
      ? `Build failed (bundle out of sync with Swift source):\n${errorDetail.slice(0, 500)}`
      : "Live Swift compiler sync status";
  }

  applyLockedAppearanceConstraint() {
    const lock = this.graph?.lockedAppearance || "";
    const btns = this.appearanceSwitcherEl.querySelectorAll("[data-appearance]");
    if (lock === "light" || lock === "dark") {
      this.activeAppearance = lock;
      btns.forEach((b) => {
        const allowed = b.dataset.appearance === lock;
        b.disabled = !allowed;
        b.title = allowed
          ? `Active (${lock} mode)`
          : `App forces .preferredColorScheme(.${lock}) at root WindowGroup`;
      });
      this.syncSegmentedButtons(this.appearanceSwitcherEl, "appearance", this.activeAppearance);
    } else {
      btns.forEach((b) => {
        b.disabled = false;
        b.title = "";
      });
    }
  }

  hasScenario(id) {
    return (
      this.scenarioManifest?.scenarios?.some((s) => s.scenarioId === id) ||
      this.graph?.availableScenarioIds?.includes(id)
    );
  }

  getActiveDeviceProfile() {
    return (
      this.graph?.deviceProfiles?.find((d) => d.profileId === this.activeDeviceProfileId) ||
      this.graph?.deviceProfiles?.[0] || {
        profileId: "iphone-17-pro",
        displayName: "iPhone 17 Pro",
        logicalWidthPt: 402,
        logicalHeightPt: 874,
        pixelScale: 3,
        cornerRadiusPt: 55,
        topCutoutKind: "dynamic_island",
      }
    );
  }

  availableStatesForSite(site) {
    if (!site) return [];
    const allStates = site.stackedStates || [];
    if (site.presentationKind === "static_unreached" || !this.graph?.renderedFragments?.length) {
      return allStates;
    }
    // Strict scenario isolation: ONLY return states actually rendered in `this.activeScenarioId`!
    return allStates.filter((st) =>
      this.graph.renderedFragments.some(
        (r) =>
          r.screenSiteId === site.screenSiteId &&
          r.stateId === st.stateId &&
          r.scenarioId === this.activeScenarioId
      )
    );
  }

  reconcileActiveStatesForContext() {
    if (!this.graph) return;
    const activeFlow =
      this.activeFlowId !== "all"
        ? (this.graph.namedFlows || []).find((f) => f.flowId === this.activeFlowId)
        : null;
    const flowSiteSet = activeFlow ? new Set(activeFlow.orderedScreenSiteIds || []) : null;

    for (const site of this.graph.screenSites || []) {
      const avail = this.availableStatesForSite(site);
      if (avail.length === 0) continue;

      // When focusing an isolated flow, default shared sheets to the stacked state matching that flow's entry screen first!
      if (flowSiteSet && site.presentationKind === "modal_sheet") {
        const entryMatched =
          activeFlow?.entryScreenSiteId &&
          avail.find((st) => st.callerScreenSiteId === activeFlow.entryScreenSiteId);
        const callerMatched =
          entryMatched ||
          avail.find((st) => st.callerScreenSiteId && flowSiteSet.has(st.callerScreenSiteId));
        if (callerMatched) {
          this.activeStateBySite.set(site.screenSiteId, callerMatched.stateId);
          continue;
        }
      }

      const cur = this.activeStateBySite.get(site.screenSiteId);
      if (!cur || !avail.some((st) => st.stateId === cur)) {
        const def = avail.find((st) => st.isDefaultState) || avail[0];
        this.activeStateBySite.set(site.screenSiteId, def.stateId);
      }
    }
  }

  setActiveTab(tab) {
    this.activeTab = tab;
    document.body.dataset.activeTab = tab;
    document.querySelectorAll(".segmented-tab").forEach((b) => {
      const active = b.dataset.tab === tab;
      b.classList.toggle("is-active", active);
      b.setAttribute("aria-selected", String(active));
    });

    const isMap = tab === "map";
    this.stageEl.hidden = !isMap;
    this.flowBarEl.hidden = !isMap;
    this.componentsViewEl.hidden = isMap;
    if (!isMap) {
      this.inspectorEl.hidden = true;
    } else if (this.inspectedSiteId) {
      this.inspectorEl.hidden = false;
    }
  }

  renderTopbarMetadata() {
    if (!this.graph) return;
    document.title = `${this.graph.appDisplayName} · Stebe`;
    this.appNameEl.textContent = this.graph.appDisplayName || "Application";

    const sharedComps = (this.graph.reusableComponents || []).filter(
      (c) => (c.usedInScreenSiteIds || []).length >= 2
    );
    this.sharedCountEl.textContent = String(sharedComps.length);

    const mountedCount = (this.graph.screenSites || []).filter(
      (s) => s.presentationKind !== "static_unreached"
    ).length;
    const unvCount = (this.graph.unverifiedSites || []).length;
    const branchInfo =
      this.graph.totalViewBranchCount > 0
        ? ` · ${this.graph.executedViewBranchCount}/${this.graph.totalViewBranchCount} AST branches`
        : "";
    this.summaryPillEl.textContent = `${mountedCount} mounted screens · ${(this.graph.transitionEdges || []).length} transitions${branchInfo} · ${unvCount} unverified boundaries`;
  }

  renderFlowPills() {
    this.flowBarEl.innerHTML = "";
    if (!this.graph) return;

    const addPill = (id, label, extraClass = "", onClick = null) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `flow-pill-btn ${extraClass}`.trim();
      if (!onClick && this.activeFlowId === id) {
        btn.classList.add("is-active");
      }
      btn.textContent = label;
      btn.addEventListener(
        "click",
        onClick ||
          (() => {
            this.activeFlowId = id;
            this.reconcileActiveStatesForContext();
            this.renderFlowPills();
            this.refreshCanvas(true);
          })
      );
      this.flowBarEl.appendChild(btn);
      return btn;
    };

    addPill("all", "All flows");
    for (const flow of this.graph.namedFlows || []) {
      addPill(flow.flowId, flow.displayTitle);
    }

    const unmountedCount = (this.graph.screenSites || []).filter(
      (s) => s.presentationKind === "static_unreached"
    ).length;
    if (unmountedCount > 0 && this.activeFlowId === "all") {
      const btn = addPill(
        "__unmounted__",
        `Unmounted (${unmountedCount})`,
        this.showUnmounted ? "is-unmounted-toggle is-active" : "is-unmounted-toggle",
        () => {
          this.showUnmounted = !this.showUnmounted;
          this.renderFlowPills();
          this.refreshCanvas(true);
        }
      );
      btn.title = "Show Swift screen structs declared in source that were not mounted at runtime";
    }
  }

  renderScenarioMenu() {
    this.scenarioMenuEl.innerHTML = "";
    const list = this.scenarioManifest?.scenarios?.length
      ? this.scenarioManifest.scenarios
      : (this.graph?.availableScenarioIds || ["default"]).map((id) => ({
          scenarioId: id,
          displayTitle: id,
          description: "",
        }));

    const active = list.find((s) => s.scenarioId === this.activeScenarioId) || list[0];
    this.scenarioLabelEl.textContent = active ? active.displayTitle : "Scenario";

    for (const sc of list) {
      const item = document.createElement("button");
      item.type = "button";
      item.className =
        sc.scenarioId === this.activeScenarioId
          ? "scenario-menu-item is-selected"
          : "scenario-menu-item";
      item.innerHTML = `
        <span class="scenario-item-title">${escapeHtml(sc.displayTitle || sc.scenarioId)}</span>
        ${sc.description ? `<span class="scenario-item-desc">${escapeHtml(sc.description)}</span>` : ""}
      `;
      item.addEventListener("click", (ev) => {
        ev.stopPropagation();
        this.activeScenarioId = sc.scenarioId;
        this.scenarioMenuEl.hidden = true;
        this.reconcileActiveStatesForContext();
        this.renderScenarioMenu();
        this.refreshCanvas(true);
      });
      this.scenarioMenuEl.appendChild(item);
    }
  }

  refreshCanvas(fitAfterLayout = false) {
    if (!this.graph) return;
    const deviceProfile = this.getActiveDeviceProfile();

    this.currentLayout = computeAppTreeLayout({
      graph: this.graph,
      activeFlowId: this.activeFlowId,
      activeScenarioId: this.activeScenarioId,
      showUnmounted: this.showUnmounted,
      deviceProfile,
      activeStateBySite: this.activeStateBySite,
      availableStatesForSite: (site) => this.availableStatesForSite(site),
    });

    let illuminatedSiteIds = null;
    if (this.illuminatedComponentName) {
      const comp = (this.graph.reusableComponents || []).find(
        (c) => c.componentName === this.illuminatedComponentName
      );
      illuminatedSiteIds = new Set(comp?.usedInScreenSiteIds || []);
    }

    this.renderer.renderScene({
      graph: this.graph,
      layout: this.currentLayout,
      deviceProfile,
      appearance: this.activeAppearance,
      dynamicTypeSize: this.activeDynamicType,
      scenarioId: this.activeScenarioId,
      activeStateBySite: this.activeStateBySite,
      highlightedEdgeId: this.highlightedEdgeId,
      illuminatedSiteIds,
      onHoverEdge: (edgeId) => {
        this.highlightedEdgeId = edgeId;
        this.edgesSvgEl.querySelectorAll(".edge-curve-path").forEach((p) => {
          p.classList.toggle("is-highlighted", p.dataset.edgeId === edgeId);
        });
      },
    });

    if (fitAfterLayout) {
      requestAnimationFrame(() => {
        this.viewport.fitBounds(this.currentLayout.bounds, false);
      });
    }
  }

  executeTransitionClickThrough(edge) {
    if (!edge || !this.graph) return;
    const prevSiteId = edge.sourceScreenSiteId;
    const prevStateId = this.activeStateBySite.get(prevSiteId) || edge.sourceStateId;
    const targetStateNodeKey = `${edge.targetScreenSiteId}::${edge.targetStateId}`;

    // 1. Within-screen state flip when laid out as a single stacked node
    if (
      edge.targetScreenSiteId === edge.sourceScreenSiteId &&
      !this.currentLayout?.nodeByKey?.has(targetStateNodeKey)
    ) {
      this.activeStateBySite.set(edge.sourceScreenSiteId, edge.targetStateId);
      this.highlightedEdgeId = edge.edgeId;
      this.refreshCanvas(false);
      if (this.inspectedSiteId === edge.sourceScreenSiteId) this.renderInspector();
      return;
    }

    // 2. State-node or cross-screen transition
    if (
      this.currentLayout &&
      !this.currentLayout.nodeByKey?.has(targetStateNodeKey) &&
      !this.currentLayout.nodeBySite.has(edge.targetScreenSiteId)
    ) {
      const targetSite = (this.graph.screenSites || []).find(
        (s) => s.screenSiteId === edge.targetScreenSiteId
      );
      if (targetSite?.presentationKind === "static_unreached") {
        this.showUnmounted = true;
      }
      this.activeFlowId = "all";
      this.renderFlowPills();
    }

    if (edge.transitionKind !== "NAVIGATION_TRANSITION_KIND_DISMISS") {
      this.navigationHistory.push({
        siteId: prevSiteId,
        stateId: prevStateId,
        label: edge.humanLabel,
      });
    } else if (this.navigationHistory.length > 0) {
      this.navigationHistory.pop();
    }

    if (edge.targetStateId) {
      this.activeStateBySite.set(edge.targetScreenSiteId, edge.targetStateId);
    }
    this.highlightedEdgeId = edge.edgeId;
    this.updateBanner();
    this.refreshCanvas(false);

    const targetNode =
      this.currentLayout?.nodeByKey?.get(targetStateNodeKey) ||
      this.currentLayout?.nodeBySite.get(edge.targetScreenSiteId);
    if (targetNode) {
      const targetZoom = Math.max(0.72, Math.min(0.95, this.viewport.scale));
      this.viewport.focusOnWorldRect(targetNode, targetZoom);
    }
  }

  illuminateSharedComponent(componentName) {
    this.illuminatedComponentName = componentName;
    this.setActiveTab("map");
    const comp = (this.graph?.reusableComponents || []).find((c) => c.componentName === componentName);
    const touchesUnmounted = (comp?.usedInScreenSiteIds || []).some((sid) => {
      const s = (this.graph?.screenSites || []).find((x) => x.screenSiteId === sid);
      return s?.presentationKind === "static_unreached";
    });
    if (this.activeFlowId !== "all") {
      this.activeFlowId = "all";
    }
    if (touchesUnmounted) {
      this.showUnmounted = true;
    }
    this.renderFlowPills();
    this.updateBanner();
    this.refreshCanvas(true);
  }

  updateBanner() {
    if (this.illuminatedComponentName) {
      const comp = (this.graph?.reusableComponents || []).find(
        (c) => c.componentName === this.illuminatedComponentName
      );
      const count = comp?.usedInScreenSiteIds?.length || 0;
      const flowCount = comp?.usedInFlowIds?.length || 0;
      this.bannerTextEl.textContent = `Highlighting ${this.illuminatedComponentName} — reused across ${count} screens and ${flowCount} flows`;
      this.bannerBackBtnEl.hidden = true;
      this.bannerEl.hidden = false;
      return;
    }

    if (this.navigationHistory.length > 0) {
      const last = this.navigationHistory[this.navigationHistory.length - 1];
      const srcSite = (this.graph?.screenSites || []).find((s) => s.screenSiteId === last.siteId);
      this.bannerTextEl.textContent = `Stepped via “${last.label}” from ${srcSite?.displayTitle || last.siteId}`;
      this.bannerBackBtnEl.hidden = false;
      this.bannerEl.hidden = false;
      return;
    }

    this.bannerEl.hidden = true;
  }

  renderInspector() {
    if (!this.graph || !this.inspectedSiteId) {
      this.inspectorEl.hidden = true;
      return;
    }
    const site = (this.graph.screenSites || []).find((s) => s.screenSiteId === this.inspectedSiteId);
    if (!site) {
      this.inspectorEl.hidden = true;
      return;
    }

    this.inspectorEl.hidden = false;
    const activeStateId = this.activeStateBySite.get(site.screenSiteId) || site.stackedStates?.[0]?.stateId;
    const activeState = (site.stackedStates || []).find((s) => s.stateId === activeStateId) || site.stackedStates?.[0];
    const loc = site.sourceLocation?.relativeFilePath
      ? `${site.sourceLocation.relativeFilePath}:${site.sourceLocation.startLine}`
      : "Swift source";

    const siteById = new Map((this.graph.screenSites || []).map((s) => [s.screenSiteId, s]));
    const sharedCompSet = new Set(
      (this.graph.reusableComponents || [])
        .filter((c) => (c.usedInScreenSiteIds || []).length >= 2)
        .map((c) => c.componentName)
    );
    const screenSharedComps = (site.usedComponentNames || []).filter((n) => sharedCompSet.has(n));

    const outgoing = (this.graph.transitionEdges || []).filter(
      (e) =>
        (!e.scenarioId || e.scenarioId === this.activeScenarioId) &&
        e.sourceScreenSiteId === site.screenSiteId &&
        e.sourceStateId === activeStateId
    );

    const viewSetOnScreen = new Set([site.swiftTypeName, ...(site.usedComponentNames || [])]);
    const screenBranches = (this.graph.viewBranches || []).filter((b) =>
      viewSetOnScreen.has(b.enclosingViewType)
    );
    const hitBranches = screenBranches.filter((b) => b.executedAtRuntime).length;
    const unhitBranches = screenBranches.filter((b) => !b.executedAtRuntime);

    this.inspectorEl.innerHTML = `
      <div class="inspector-header">
        <div>
          <h2 class="inspector-title">${escapeHtml(site.displayTitle)}</h2>
          <div class="inspector-subtitle">${escapeHtml(site.swiftTypeName)} · ${escapeHtml(loc)}</div>
        </div>
        <button class="inspector-close-btn" id="closeInspectorBtn" type="button" aria-label="Close inspector">×</button>
      </div>

      <div class="inspector-chip-list">
        <span class="screen-kind-badge">${escapeHtml(site.presentationKind)}</span>
        <span class="screen-kind-badge ${site.unverifiedSites?.length ? "is-unverified" : ""}">${escapeHtml(formatCoverageBadge(site.coverageStatus))}</span>
      </div>

      ${
        activeState
          ? `
        <div class="inspector-section">
          <div class="inspector-section-title">Active State</div>
          <div style="font-weight:600;font-size:13px">${escapeHtml(activeState.displayTitle || activeState.stateId)}</div>
          ${
            activeState.modelStateSummary
              ? `<div style="margin-top:4px;font-family:ui-monospace,Menlo,monospace;font-size:11px;color:var(--ink-secondary)">${escapeHtml(activeState.modelStateSummary)}</div>`
              : ""
          }
        </div>
      `
          : ""
      }

      ${
        (site.callerScreenSiteIds || []).length > 0
          ? `
        <div class="inspector-section">
          <div class="inspector-section-title">Callers (${site.callerScreenSiteIds.length})</div>
          <div class="inspector-chip-list" id="inspectorCallersList"></div>
        </div>
      `
          : ""
      }

      ${
        (site.unverifiedSites || []).length > 0
          ? `
        <div class="inspector-section">
          <div class="inspector-section-title">Explicit Unverified Boundaries (${site.unverifiedSites.length})</div>
          ${site.unverifiedSites
            .map(
              (u) => `
            <div class="inspector-unverified-card">
              <div class="inspector-unverified-title">${escapeHtml(u.unverifiedKind)} · ${escapeHtml(u.controlLabel)}</div>
              <div>${escapeHtml(u.reason)}</div>
              ${
                u.sourceLocation?.relativeFilePath
                  ? `<div style="margin-top:3px;font-family:ui-monospace,Menlo,monospace;font-size:10.5px;opacity:0.8">${escapeHtml(u.sourceLocation.relativeFilePath)}:${u.sourceLocation.startLine}</div>`
                  : ""
              }
            </div>
          `
            )
            .join("")}
        </div>
      `
          : ""
      }

      <div class="inspector-section">
        <div class="inspector-section-title">Shared Components on Screen (${screenSharedComps.length})</div>
        <div class="inspector-chip-list" id="inspectorComponentsList">
          ${screenSharedComps.length === 0 ? `<span style="color:var(--ink-tertiary);font-size:12px">No cross-screen shared components</span>` : ""}
        </div>
      </div>

      <div class="inspector-section">
        <div class="inspector-section-title">Transitions from State (${outgoing.length})</div>
        <div id="inspectorTransitionsList">
          ${outgoing.length === 0 ? `<span style="color:var(--ink-tertiary);font-size:12px">No outgoing transitions</span>` : ""}
        </div>
      </div>

      ${
        screenBranches.length > 0
          ? `
        <div class="inspector-section">
          <div class="inspector-section-title">AST View Branches (${hitBranches}/${screenBranches.length} executed)</div>
          ${
            unhitBranches.length === 0
              ? `<span style="color:var(--green);font-size:12px;font-weight:550">All ${screenBranches.length} conditional View branches executed</span>`
              : unhitBranches
                  .slice(0, 8)
                  .map(
                    (b) => `
              <div class="inspector-unverified-card" style="margin-top:6px">
                <div class="inspector-unverified-title">Unhit ${escapeHtml(b.branchKind)} · ${escapeHtml(b.enclosingViewType)}</div>
                <div>${escapeHtml(b.conditionSummary)}</div>
                ${
                  b.sourceLocation?.relativeFilePath
                    ? `<div style="margin-top:3px;font-family:ui-monospace,Menlo,monospace;font-size:10.5px;opacity:0.8">${escapeHtml(b.sourceLocation.relativeFilePath)}:${b.sourceLocation.startLine}</div>`
                    : ""
                }
              </div>
            `
                  )
                  .join("")
          }
        </div>
      `
          : ""
      }
    `;

    this.inspectorEl.querySelector("#closeInspectorBtn").addEventListener("click", () => {
      this.inspectedSiteId = null;
      this.inspectorEl.hidden = true;
    });

    const callersEl = this.inspectorEl.querySelector("#inspectorCallersList");
    if (callersEl) {
      for (const cid of site.callerScreenSiteIds) {
        const callerSite = siteById.get(cid);
        const chip = document.createElement("button");
        chip.type = "button";
        chip.className = "inspector-chip";
        chip.textContent = callerSite?.displayTitle || cid;
        chip.addEventListener("click", () => {
          this.inspectedSiteId = cid;
          this.renderInspector();
          const node = this.currentLayout?.nodeBySite.get(cid);
          if (node) this.viewport.focusOnWorldRect(node, 0.85);
        });
        callersEl.appendChild(chip);
      }
    }

    const compsEl = this.inspectorEl.querySelector("#inspectorComponentsList");
    if (compsEl) {
      for (const compName of screenSharedComps) {
        const chip = document.createElement("button");
        chip.type = "button";
        chip.className = "inspector-chip";
        chip.textContent = compName;
        chip.title = "Highlight all screens reusing this component";
        chip.addEventListener("click", () => this.illuminateSharedComponent(compName));
        compsEl.appendChild(chip);
      }
    }

    const transEl = this.inspectorEl.querySelector("#inspectorTransitionsList");
    if (transEl) {
      for (const e of outgoing) {
        const dst = siteById.get(e.targetScreenSiteId);
        const row = document.createElement("button");
        row.type = "button";
        row.className = "inspector-edge-row";
        const targetLabel =
          e.targetScreenSiteId === site.screenSiteId
            ? `#${e.targetStateId}`
            : `${dst?.displayTitle || e.targetScreenSiteId}`;
        row.innerHTML = `
          <span><strong>${escapeHtml(e.humanLabel)}</strong> → ${escapeHtml(targetLabel)}</span>
          ${e.modelDeltaSummary ? `<span class="edge-delta-tag">${escapeHtml(e.modelDeltaSummary)}</span>` : ""}
        `;
        row.addEventListener("click", () => this.executeTransitionClickThrough(e));
        transEl.appendChild(row);
      }
    }
  }

  renderSharedComponentsView() {
    if (!this.graph) return;
    const siteById = new Map((this.graph.screenSites || []).map((s) => [s.screenSiteId, s]));
    const shared = (this.graph.reusableComponents || [])
      .filter((c) => (c.usedInScreenSiteIds || []).length >= 2)
      .sort((a, b) => b.usedInScreenSiteIds.length - a.usedInScreenSiteIds.length);

    this.componentsViewEl.innerHTML = `
      <div class="components-view-container">
        <div class="components-view-header">
          <h1>Shared SwiftUI Components (${shared.length})</h1>
          <p>Components reused across two or more screens. Select any component to illuminate its blast radius on the App Tree.</p>
        </div>
        <div class="components-grid" id="sharedComponentsGrid"></div>
      </div>
    `;

    const grid = this.componentsViewEl.querySelector("#sharedComponentsGrid");
    for (const comp of shared) {
      const loc = comp.definitionLocation?.relativeFilePath
        ? `${comp.definitionLocation.relativeFilePath}:${comp.definitionLocation.startLine}`
        : "";
      const card = document.createElement("div");
      card.className = "component-usage-card";

      const screenNames = (comp.usedInScreenSiteIds || []).map(
        (id) => siteById.get(id)?.displayTitle || id
      );

      card.innerHTML = `
        <div class="component-card-top">
          <div>
            <div class="component-card-name">${escapeHtml(comp.componentName)}</div>
            <div class="component-card-loc">${escapeHtml(loc)}</div>
          </div>
          <button class="component-highlight-btn" type="button">Show on tree</button>
        </div>
        <div style="font-size:12px;color:var(--ink-secondary)">
          Used in <strong>${comp.usedInScreenSiteIds.length} screens</strong> · <strong>${(comp.usedInFlowIds || []).length} flows</strong>
        </div>
        <div class="inspector-chip-list">
          ${screenNames.map((n) => `<span class="screen-kind-badge">${escapeHtml(n)}</span>`).join("")}
        </div>
      `;

      card.querySelector(".component-highlight-btn").addEventListener("click", () => {
        this.illuminateSharedComponent(comp.componentName);
      });
      grid.appendChild(card);
    }
  }

  syncSegmentedButtons(container, dataKey, activeVal) {
    container.querySelectorAll("button").forEach((b) => {
      b.classList.toggle("is-active", b.dataset[dataKey] === activeVal);
    });
  }
}

function formatCoverageBadge(cov) {
  switch (cov) {
    case "GRAPH_COVERAGE_STATUS_EXHAUSTIVELY_CHECKED":
      return "Verified";
    case "GRAPH_COVERAGE_STATUS_PARTIALLY_CHECKED_WITHIN_LIMIT":
      return "Depth-bounded";
    case "GRAPH_COVERAGE_STATUS_UNVERIFIED":
      return "Has unverified controls";
    default:
      return "Static source";
  }
}

function escapeHtml(str) {
  return String(str || "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

const app = new StebeSpatialViewerApp();
app.start();
