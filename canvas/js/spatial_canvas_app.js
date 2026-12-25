// Main controller for Stebe's spatial storyboard viewer.
// Seamlessly powers BOTH:
//   - Live local `stebe serve` (single app at `/artifacts/` + SSE live rebuild sync)
//   - Public static multi-app demo (`./apps.json` manifest, zero backend required, shareable URLs).

import {
  discoverDemoAppsManifest,
  fetchCompiledProtobufBundle,
} from "./protobuf_bundle_decoder.js";
import { ViewportPanZoomEngine } from "./viewport_pan_zoom_engine.js";
import { computeAppTreeLayout, formatCleanScreenTitle, isAlertScreen } from "./multigraph_router.js";
import { ScreenStackRenderer } from "./screen_stack_renderer.js";
import {
  fetchOpticalRedlineData,
  findRedlineEntryForScreen,
  renderRedlineStudioView,
} from "./optical_redline_view.js";

class StebeSpatialViewerApp {
  constructor() {
    this.appsManifest = null;
    this.activeAppEntry = null;
    this.isStaticDemoMode = false;
    this.bundleCache = new Map();

    this.graph = null;
    this.scenarioManifest = null;
    this.currentLayout = null;
    this.redlineData = null;

    // UI State
    this.activeTab = "map";
    this.activeRedlineSubView = "screens";
    this.activeFlowId = "all";
    this.showUnmounted = false;
    this.activeDeviceProfileId = "iphone-17-pro";
    this.activeAppearance = "light";
    this.activeDynamicType = "default";
    this.activeScenarioId = "";
    this.interactiveMode = true;
    this.showAllEdges = false;
    this.showRails = false;

    this.activeStateBySite = new Map();
    this.hoveredSiteId = null;
    this.focusedSiteId = null;
    this.highlightedEdgeId = null;
    this.illuminatedComponentName = null;
    this.navigationHistory = [];
    this.eventSource = null;

    this.cacheElements();
    this.initEngines();
    this.bindControls();
  }

  cacheElements() {
    this.topbarEl = document.querySelector(".studio-topbar");
    this.appNameEl = document.getElementById("toolbarAppName");
    this.appSwitcherEl = document.getElementById("appSwitcher");
    this.syncPillEl = document.getElementById("syncStatusPill");
    this.syncTextEl = document.getElementById("syncStatusText");
    this.sharedCountEl = document.getElementById("sharedComponentsCount");
    this.redlineTabDotEl = document.getElementById("redlineTabDot");
    this.flowBarEl = document.getElementById("flowFocusBar");

    this.deviceSwitcherEl = document.getElementById("deviceSwitcher");
    this.appearanceSwitcherEl = document.getElementById("appearanceSwitcher");
    this.dynamicTypeSwitcherEl = document.getElementById("dynamicTypeSwitcher");

    this.scenarioAnchorEl = document.getElementById("scenarioSwitcherAnchor");
    this.scenarioBtnEl = document.getElementById("scenarioTriggerButton");
    this.scenarioLabelEl = document.getElementById("scenarioTriggerLabel");
    this.scenarioMenuEl = document.getElementById("scenarioPopoverMenu");

    this.interactiveBtnEl = document.getElementById("interactiveToggleButton");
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

    this.minimapCardEl = document.getElementById("canvasMinimapCard");
    this.minimapCanvasEl = document.getElementById("canvasMinimapCanvas");
    this.minimapViewportBoxEl = document.getElementById("minimapViewportBox");

    this.railsModeBtnEl = document.getElementById("railsModeToggle");
    this.railsModeLabelEl = document.getElementById("railsModeLabel");
    this.edgesModeBtnEl = document.getElementById("edgesModeToggle");
    this.edgesModeLabelEl = document.getElementById("edgesModeLabel");
    this.zoomOutBtnEl = document.getElementById("zoomOutButton");
    this.zoomInBtnEl = document.getElementById("zoomInButton");
    this.zoomPillEl = document.getElementById("zoomReadoutPill");
    this.fitBtnEl = document.getElementById("fitAllButton");
    this.summaryPillEl = document.getElementById("canvasSummaryPill");
    this.inspectorEl = document.getElementById("screenInspectorDrawer");
    this.redlineViewEl = document.getElementById("redlineAuditView");
    this.componentsViewEl = document.getElementById("componentsGalleryView");
    this.tooltipEl = document.getElementById("studioToastTooltip");
  }

  initEngines() {
    document.body.classList.toggle("is-interactive-mode", this.interactiveMode);

    this.viewport = new ViewportPanZoomEngine(this.stageEl, this.worldEl, (state) => {
      if (state.zoomChanged && this.zoomPillEl) {
        this.zoomPillEl.textContent = `${state.zoomPct}%`;
      }
      if (this.currentLayout && this.renderer) {
        this.renderer.updateMinimapViewport(
          this.viewport.getVisibleWorldRect(),
          state.scale,
          this.currentLayout.bounds,
          state.zoomChanged
        );
      }
    });

    this.renderer = new ScreenStackRenderer({
      screensLayer: this.screensEl,
      edgesSvgLayer: this.edgesSvgEl,
      edgeLabelsLayer: this.edgeLabelsEl,
      swimlanesLayer: this.swimlanesEl,
      minimapCard: this.minimapCardEl,
      minimapCanvas: this.minimapCanvasEl,
      minimapViewportBox: this.minimapViewportBoxEl,
      tooltipElement: this.tooltipEl,
      onSelectState: (siteId, stateId) => {
        this.activeStateBySite.set(siteId, stateId);
        this.refreshCanvas(false);
        if (this.focusedSiteId === siteId) this.renderInspector();
      },
      onHoverScreen: (siteId) => {
        if (this.hoveredSiteId === siteId) return;
        this.hoveredSiteId = siteId;
        this.applyFocusVisuals();
      },
      onFocusScreen: (siteId) => {
        if (this.focusedSiteId === siteId) {
          this.clearFocus();
        } else {
          this.setFocusedScreen(siteId, false);
        }
      },
      onDoubleClickScreen: (siteId) => {
        this.setFocusedScreen(siteId, true);
      },
      onTriggerEdge: (edge) => this.executeTransitionClickThrough(edge),
      onMinimapNavigate: (worldX, worldY) => {
        this.viewport.centerOnWorldPoint(worldX, worldY, false);
      },
      shouldIgnoreClick: () => this.viewport.wasRecentDrag(),
    });

    this.syncTopbarHeightVar();
    if (typeof ResizeObserver !== "undefined" && this.topbarEl) {
      const topRo = new ResizeObserver(() => this.syncTopbarHeightVar());
      topRo.observe(this.topbarEl);
    }
  }

  syncTopbarHeightVar() {
    if (!this.topbarEl) return;
    const h = Math.ceil(this.topbarEl.getBoundingClientRect().height);
    if (h > 0) {
      document.documentElement.style.setProperty("--topbar-h", `${h}px`);
    }
  }

  isCompactViewport() {
    return window.innerWidth < 768;
  }

  getFitPaddingOptions() {
    const isCompact = this.isCompactViewport();
    let paddingTop = isCompact ? 20 : 34;
    if (this.flowBarEl && !this.flowBarEl.hidden) {
      const dockRect = this.flowBarEl.getBoundingClientRect();
      const stageRect = this.stageEl.getBoundingClientRect();
      const dockBottomInStage = Math.max(0, dockRect.bottom - stageRect.top);
      paddingTop = Math.max(paddingTop, dockBottomInStage + (isCompact ? 16 : 26));
    }
    return {
      paddingTop,
      paddingSides: isCompact ? 14 : 36,
      paddingBottom: isCompact ? 68 : 58,
    };
  }

  fitVisibleGraph(animate = true, allowSmartPortrait = false) {
    if (!this.currentLayout) return;
    const opts = this.getFitPaddingOptions();
    if (allowSmartPortrait && this.isCompactViewport() && window.innerHeight > window.innerWidth) {
      const rootNode =
        this.currentLayout.nodes.find((n) => n.role === "root") || this.currentLayout.nodes[0];
      const topWorldY = this.currentLayout.tabSpine
        ? Math.min(rootNode?.y ?? 0, this.currentLayout.tabSpine.rootY - 22)
        : (rootNode?.y ?? 0) - 18;
      this.viewport.fitSmartPortrait(rootNode, this.currentLayout.bounds, animate, {
        ...opts,
        topWorldY,
      });
      return;
    }
    this.viewport.fitBounds(this.currentLayout.bounds, animate, opts);
  }

  bindControls() {
    // Workspace view tabs (App Tree | Components)
    document.querySelectorAll(".segmented-tab").forEach((btn) => {
      btn.addEventListener("click", () => this.setActiveTab(btn.dataset.tab));
    });

    // Multi-app switcher (for stebe-demo.jjpcodes.com)
    this.appSwitcherEl.addEventListener("click", (ev) => {
      const btn = ev.target.closest("[data-app-id]");
      if (!btn) return;
      const appId = btn.dataset.appId;
      if (this.activeAppEntry?.id === appId) return;
      this.selectDemoApp(appId, true);
    });

    // Click empty canvas background clears focus; double-click fits bounds
    this.stageEl.addEventListener("click", (ev) => {
      if (this.viewport.wasRecentDrag()) return;
      if (ev.target.closest(".screen-site-node, .edge-label-pill, .canvas-bottom-hud, .canvas-minimap-card")) return;
      if (this.focusedSiteId || this.highlightedEdgeId) {
        this.clearFocus();
      }
    });
    this.stageEl.addEventListener("dblclick", (ev) => {
      if (ev.target.closest(".screen-site-node, .edge-label-pill, .canvas-bottom-hud, .canvas-minimap-card")) return;
      if (this.currentLayout) this.fitVisibleGraph(true, false);
    });

    // Device profile switcher
    this.deviceSwitcherEl.addEventListener("click", (ev) => {
      const btn = ev.target.closest("[data-device]");
      if (!btn || btn.disabled) return;
      this.activeDeviceProfileId = btn.dataset.device;
      this.syncSegmentedButtons(this.deviceSwitcherEl, "device", this.activeDeviceProfileId);
      this.refreshCanvas(false);
    });

    // Light / Dark switcher (fast in-place image swap!)
    this.appearanceSwitcherEl.addEventListener("click", (ev) => {
      const btn = ev.target.closest("[data-appearance]");
      if (!btn || btn.disabled) return;
      const next = btn.dataset.appearance;
      if (next === this.activeAppearance) return;
      this.activeAppearance = next;
      this.syncSegmentedButtons(this.appearanceSwitcherEl, "appearance", this.activeAppearance);
      this.renderer.updateAppearanceInPlace(this.activeAppearance);
      if (this.activeTab === "redline") {
        this.renderRedlineView();
      }
      if (this.focusedSiteId) {
        this.renderInspector();
      }
      this.syncUrlParams();
    });

    // Dynamic Type switcher
    this.dynamicTypeSwitcherEl.addEventListener("click", (ev) => {
      const btn = ev.target.closest("[data-dyntype]");
      if (!btn || btn.disabled) return;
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

    // Alignment rails overlay toggle on App Tree HUD
    this.railsModeBtnEl.addEventListener("click", () => {
      this.setShowRails(!this.showRails);
    });

    // Clean tree vs All edges toggle
    this.edgesModeBtnEl.addEventListener("click", () => {
      this.showAllEdges = !this.showAllEdges;
      this.updateEdgesModeButton();
      this.applyFocusVisuals();
    });

    // Zoom & Fit buttons
    this.zoomOutBtnEl.addEventListener("click", () => this.viewport.zoomBy(0.78, true));
    this.zoomInBtnEl.addEventListener("click", () => this.viewport.zoomBy(1.28, true));
    this.zoomPillEl.addEventListener("click", () => {
      if (this.currentLayout) this.fitVisibleGraph(true, false);
    });
    this.fitBtnEl.addEventListener("click", () => {
      if (this.currentLayout) this.fitVisibleGraph(true, false);
    });

    // Drafting desk theme toggle
    this.deskThemeBtnEl.addEventListener("click", () => {
      const isDark = document.body.classList.toggle("studio-desk-dark");
      document.body.classList.toggle("studio-desk-light", !isDark);
      if (this.currentLayout) this.renderer.renderMinimap(this.currentLayout);
    });

    // Focus / navigation breadcrumb banner actions
    this.bannerBackBtnEl.addEventListener("click", () => {
      const prev = this.navigationHistory.pop();
      if (!prev) return;
      this.activeStateBySite.set(prev.siteId, prev.stateId);
      this.highlightedEdgeId = null;
      this.focusedSiteId = prev.siteId;
      this.updateBanner();
      this.applyFocusVisuals();
      this.renderInspector();
      const node = this.currentLayout?.nodeBySite.get(prev.siteId);
      if (node) {
        this.viewport.focusOnWorldRect(node, Math.max(0.65, Math.min(0.92, this.viewport.scale)));
      }
    });

    this.bannerClearBtnEl.addEventListener("click", () => this.clearFocus());

    // Keyboard shortcuts
    window.addEventListener("keydown", (ev) => {
      if (ev.target && (ev.target.tagName === "INPUT" || ev.target.tagName === "TEXTAREA")) return;
      if (ev.metaKey || ev.ctrlKey || ev.altKey) return;

      if (ev.key === "f" || ev.key === "F" || ev.key === "0") {
        if (this.currentLayout) this.fitVisibleGraph(true, false);
      } else if (ev.key === "=" || ev.key === "+") {
        this.viewport.zoomBy(1.25, true);
      } else if (ev.key === "-" || ev.key === "_") {
        this.viewport.zoomBy(0.8, true);
      } else if (ev.key === "i" || ev.key === "I") {
        this.interactiveBtnEl.click();
      } else if (ev.key === "r" || ev.key === "R") {
        if (!this.railsModeBtnEl.hidden) this.setShowRails(!this.showRails);
      } else if (ev.key === "e" || ev.key === "E") {
        if (!this.edgesModeBtnEl.hidden) this.edgesModeBtnEl.click();
      } else if (ev.key === "d" || ev.key === "D") {
        const nextApp = this.activeAppearance === "dark" ? "light" : "dark";
        const btn = this.appearanceSwitcherEl.querySelector(`[data-appearance="${nextApp}"]`);
        if (btn && !btn.disabled) btn.click();
      } else if (ev.key === "Escape") {
        this.clearFocus();
      } else if (this.appsManifest?.apps?.length > 1 && /^[1-9]$/.test(ev.key)) {
        const idx = Number(ev.key) - 1;
        const target = this.appsManifest.apps[idx];
        if (target && target.id !== this.activeAppEntry?.id) {
          this.selectDemoApp(target.id, true);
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
          this.updateEdgesModeButton();
          if (hadPrior && this.currentLayout && this.activeTab === "map") {
            this.fitVisibleGraph(false, true);
          }
        }
      });
      ro.observe(this.stageEl);
    }
  }

  getUrlParams() {
    const params = new URLSearchParams(window.location.search);
    return {
      app: params.get("app") || "",
      theme: params.get("theme") || "",
      screen: params.get("screen") || "",
      tab: params.get("tab") || "",
      rails: params.get("rails") === "1",
    };
  }

  syncUrlParams() {
    if (!this.isStaticDemoMode || !this.activeAppEntry) return;
    const url = new URL(window.location.href);
    url.searchParams.set("app", this.activeAppEntry.id);
    if (this.activeAppearance === "dark") {
      url.searchParams.set("theme", "dark");
    } else {
      url.searchParams.delete("theme");
    }
    if (this.focusedSiteId) {
      url.searchParams.set("screen", this.focusedSiteId);
    } else {
      url.searchParams.delete("screen");
    }
    if (this.activeTab && this.activeTab !== "map") {
      url.searchParams.set("tab", this.activeTab);
    } else {
      url.searchParams.delete("tab");
    }
    if (this.showRails) {
      url.searchParams.set("rails", "1");
    } else {
      url.searchParams.delete("rails");
    }
    window.history.replaceState(null, "", url.toString());
  }

  async start() {
    const urlParams = this.getUrlParams();
    if (urlParams.theme === "dark") {
      this.activeAppearance = "dark";
    }
    if (urlParams.rails) {
      this.showRails = true;
    }

    this.appsManifest = await discoverDemoAppsManifest();
    if (this.appsManifest && this.appsManifest.apps.length > 0) {
      this.isStaticDemoMode = true;
      document.body.classList.add("is-multi-app-mode");
      this.syncPillEl.hidden = true;
      this.renderAppSwitcher();

      const wantedId = urlParams.app || this.appsManifest.defaultAppId || this.appsManifest.apps[0].id;
      const entry =
        this.appsManifest.apps.find((a) => a.id === wantedId) || this.appsManifest.apps[0];
      await this.selectDemoApp(entry.id, false, urlParams.screen);
      if (urlParams.tab === "redline" || urlParams.tab === "components") {
        this.setActiveTab(urlParams.tab);
      }
      return;
    }

    // Live single-app mode (`stebe serve` or single-app static export)
    this.appSwitcherEl.hidden = true;
    this.renderer.setArtifactSource("/artifacts", false);
    await this.loadBundle("/artifacts", false, true, urlParams.screen);
    if (urlParams.tab === "redline" || urlParams.tab === "components") {
      this.setActiveTab(urlParams.tab);
    }
    this.connectLiveSyncEvents();
  }

  renderAppSwitcher() {
    const apps = this.appsManifest?.apps || [];
    if (apps.length <= 1) {
      this.appSwitcherEl.hidden = true;
      return;
    }
    this.appSwitcherEl.hidden = false;
    this.appNameEl.textContent = "Stebe";
    this.appSwitcherEl.innerHTML = "";
    for (const entry of apps) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "pill-option";
      btn.dataset.appId = entry.id;
      const fullName = entry.name || entry.id;
      if (/^Apple\s+/i.test(fullName)) {
        const rest = fullName.replace(/^Apple\s+/i, "");
        btn.innerHTML = `<span class="app-name-desktop-prefix">Apple </span>${escapeHtml(rest)}`;
      } else {
        btn.textContent = fullName;
      }
      if (entry.subtitle) btn.title = entry.subtitle;
      this.appSwitcherEl.appendChild(btn);
    }
  }

  async selectDemoApp(appId, updateUrl = true, initialFocusScreen = "") {
    const entry = this.appsManifest?.apps?.find((a) => a.id === appId);
    if (!entry) return;
    this.activeAppEntry = entry;
    this.syncSegmentedButtons(this.appSwitcherEl, "appId", entry.id);

    // Reset per-app view state cleanly
    this.activeFlowId = "all";
    this.showUnmounted = false;
    this.activeScenarioId = "";
    this.hoveredSiteId = null;
    this.focusedSiteId = null;
    this.highlightedEdgeId = null;
    this.illuminatedComponentName = null;
    this.navigationHistory = [];
    this.activeStateBySite.clear();
    this.setInspectorOpen(false);
    this.updateBanner();

    this.renderer.setArtifactSource(entry.basePath, true);
    await this.loadBundle(entry.basePath, true, true, initialFocusScreen);
    if (updateUrl) this.syncUrlParams();
  }

  async loadBundle(basePath, isStaticMode, fitOnLoad = false, initialFocusScreen = "") {
    try {
      let bundle = isStaticMode ? this.bundleCache.get(basePath) : null;
      if (!bundle) {
        bundle = await fetchCompiledProtobufBundle(basePath, isStaticMode);
        if (isStaticMode) this.bundleCache.set(basePath, bundle);
      }

      const { graph, scenarios } = bundle;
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

      this.reconcileAvailableVariants();
      this.reconcileActiveStatesForContext();
      this.renderTopbarMetadata();
      this.renderFlowPills();
      this.renderScenarioMenu();
      this.renderSharedComponentsView();
      this.syncTopbarHeightVar();
      this.refreshCanvas(fitOnLoad);

      // Load optical alignment redline report (layout.txt + layout.png) cleanly with zero 404s
      this.redlineData = await fetchOpticalRedlineData(basePath, graph.buildId, isStaticMode, graph);
      this.renderer.setRedlineReport(this.redlineData?.report || null);
      this.renderer.setShowRails(this.showRails);
      this.updateRedlineBadgesAndControls();
      if (this.activeTab === "redline") {
        this.renderRedlineView();
      }

      if (initialFocusScreen && this.currentLayout?.nodeBySite.has(initialFocusScreen)) {
        this.setFocusedScreen(initialFocusScreen, true);
      } else if (this.focusedSiteId) {
        this.renderInspector();
      }

      if (!isStaticMode) {
        this.syncPillEl.hidden = false;
        this.setSyncStatus("in_sync", "In sync");
      }
    } catch (err) {
      console.error("Failed loading bundle:", err);
      if (!isStaticMode) {
        this.syncPillEl.hidden = false;
        this.setSyncStatus("error", "Bundle error");
      }
    }
  }

  reconcileAvailableVariants() {
    const frags = this.graph?.renderedFragments || [];

    // 1. Device profiles: only show switcher when >= 2 rendered profiles exist
    const renderedDevices = new Set(frags.map((r) => r.deviceProfileId).filter(Boolean));
    const availableDevices = (this.graph?.deviceProfiles || []).filter(
      (d) => renderedDevices.size === 0 || renderedDevices.has(d.profileId)
    );
    if (availableDevices.length > 0 && !availableDevices.some((d) => d.profileId === this.activeDeviceProfileId)) {
      this.activeDeviceProfileId = availableDevices[0].profileId;
    }
    this.deviceSwitcherEl.hidden = availableDevices.length < 2;
    this.syncSegmentedButtons(this.deviceSwitcherEl, "device", this.activeDeviceProfileId);

    // 2. Appearances: check lock + actually rendered Light/Dark PNGs
    const lock = this.graph?.lockedAppearance || "";
    const renderedApps = new Set(frags.map((r) => r.appearance).filter(Boolean));
    const hasLight = lock ? lock === "light" : renderedApps.size === 0 || renderedApps.has("light");
    const hasDark = lock ? lock === "dark" : renderedApps.has("dark");

    if (this.activeAppearance === "dark" && !hasDark) this.activeAppearance = "light";
    if (this.activeAppearance === "light" && !hasLight && hasDark) this.activeAppearance = "dark";

    const lightBtn = this.appearanceSwitcherEl.querySelector('[data-appearance="light"]');
    const darkBtn = this.appearanceSwitcherEl.querySelector('[data-appearance="dark"]');
    if (lightBtn) {
      lightBtn.disabled = !hasLight;
      lightBtn.title = hasLight ? "Light mode (D)" : "Dark-only app";
    }
    if (darkBtn) {
      darkBtn.disabled = !hasDark;
      darkBtn.title = hasDark ? "Dark mode (D)" : "Only Light appearance rendered for this app";
    }
    this.syncSegmentedButtons(this.appearanceSwitcherEl, "appearance", this.activeAppearance);

    // 3. Dynamic Type: only show switcher when >= 2 rendered sizes exist
    const renderedTypes = new Set(frags.map((r) => r.dynamicTypeSize || "default"));
    this.dynamicTypeSwitcherEl.hidden = renderedTypes.size < 2;
    if (!renderedTypes.has(this.activeDynamicType)) {
      this.activeDynamicType = "default";
    }
    this.syncSegmentedButtons(this.dynamicTypeSwitcherEl, "dyntype", this.activeDynamicType);

    // 4. Scenarios: only show popover when >= 2 scenarios exist
    const scenList = this.scenarioManifest?.scenarios?.length
      ? this.scenarioManifest.scenarios
      : this.graph?.availableScenarioIds || [];
    this.scenarioAnchorEl.hidden = scenList.length < 2;
  }

  connectLiveSyncEvents() {
    if (this.isStaticDemoMode) return;
    if (this.eventSource) {
      this.eventSource.close();
      this.eventSource = null;
    }
    const es = new EventSource("/api/events");
    this.eventSource = es;

    es.addEventListener("connected", (ev) => {
      try {
        const data = JSON.parse(ev.data);
        if (data.rebuilding) {
          this.setSyncStatus("rebuilding", "Rebuilding…");
        } else if (data.buildError) {
          this.setSyncStatus("error", "Out of sync · Build failed", data.buildError);
        } else if (data.buildId && this.graph && data.buildId !== this.graph.buildId) {
          this.loadBundle("/artifacts", false, false);
        }
      } catch {}
    });
    es.addEventListener("build_started", () => {
      this.setSyncStatus("rebuilding", "Rebuilding…");
    });
    es.addEventListener("build_updated", () => {
      this.loadBundle("/artifacts", false, false);
    });
    es.addEventListener("build_failed", (ev) => {
      let detail = "";
      try {
        detail = JSON.parse(ev.data)?.error || "";
      } catch {}
      this.setSyncStatus("error", "Out of sync · Build failed", detail);
    });
    es.onerror = () => {
      // If hosted statically without SSE endpoint, close cleanly instead of spamming reconnect 404s.
      if (es.readyState === EventSource.CLOSED) {
        this.syncPillEl.hidden = true;
      } else {
        setTimeout(() => {
          if (this.eventSource === es && es.readyState !== EventSource.OPEN) {
            es.close();
            this.syncPillEl.hidden = true;
          }
        }, 2500);
      }
    };
  }

  setSyncStatus(state, label, errorDetail = "") {
    this.syncTextEl.textContent = label;
    this.syncPillEl.classList.toggle("is-rebuilding", state === "rebuilding");
    this.syncPillEl.classList.toggle("is-error", state === "error");
    this.syncPillEl.title = errorDetail
      ? `Build failed (bundle out of sync with Swift source):\n${errorDetail.slice(0, 500)}`
      : "Live Swift compiler sync status";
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
    const isRedline = tab === "redline";
    const isComponents = tab === "components";
    this.stageEl.hidden = !isMap;
    this.redlineViewEl.hidden = !isRedline;
    this.componentsViewEl.hidden = !isComponents;
    this.updateFlowDockVisibility();

    if (!isMap) {
      this.setInspectorOpen(false);
    } else if (this.focusedSiteId) {
      this.setInspectorOpen(true);
    }

    if (isRedline) {
      this.renderRedlineView();
    }
    this.syncUrlParams();
  }

  setShowRails(enabled) {
    this.showRails = Boolean(enabled);
    this.renderer.setShowRails(this.showRails);
    this.updateRedlineBadgesAndControls();
    if (this.activeTab === "redline") {
      this.renderRedlineView();
    }
    this.syncUrlParams();
  }

  updateRedlineBadgesAndControls() {
    const hasRedline = Boolean(this.redlineData?.available && this.redlineData?.report);
    this.railsModeBtnEl.hidden = !hasRedline;
    this.railsModeBtnEl.classList.toggle("is-active", this.showRails && hasRedline);
    if (this.railsModeLabelEl) {
      this.railsModeLabelEl.textContent = this.showRails ? "Rails: On" : "Rails";
    }

    if (this.redlineTabDotEl) {
      if (!hasRedline) {
        this.redlineTabDotEl.hidden = true;
      } else {
        const rep = this.redlineData.report;
        this.redlineTabDotEl.hidden = false;
        this.redlineTabDotEl.className = `redline-tab-dot ${
          rep.errorCount > 0 ? "is-error" : rep.warningCount > 0 ? "is-warn" : "is-clean"
        }`;
      }
    }
  }

  renderRedlineView() {
    renderRedlineStudioView({
      container: this.redlineViewEl,
      redlineData: this.redlineData,
      graph: this.graph,
      appearance: this.activeAppearance,
      deviceProfile: this.getActiveDeviceProfile(),
      dynamicTypeSize: this.activeDynamicType,
      scenarioId: this.activeScenarioId,
      artifactUrlFn: (relPath, buildId) => this.renderer.artifactUrl(relPath, buildId),
      resolveFragmentRefFn: (g, opts) => this.renderer.resolveFragmentRef(g, opts),
      activeSubView: this.activeRedlineSubView,
      showRailsOnTree: this.showRails,
      onChangeSubView: (sub) => {
        this.activeRedlineSubView = sub;
        this.renderRedlineView();
      },
      onToggleRailsOnTree: () => {
        this.setShowRails(!this.showRails);
        if (this.showRails) {
          this.setActiveTab("map");
        }
      },
      onJumpToScreen: (siteId) => {
        this.setShowRails(true);
        this.setActiveTab("map");
        if (this.activeFlowId !== "all" && !this.currentLayout?.nodeBySite.has(siteId)) {
          this.activeFlowId = "all";
          this.renderFlowPills();
          this.refreshCanvas(false);
        }
        requestAnimationFrame(() => {
          this.setFocusedScreen(siteId, true);
        });
      },
    });
  }

  renderTopbarMetadata() {
    if (!this.graph) return;
    const displayName = this.activeAppEntry?.name || this.graph.appDisplayName || "Application";
    document.title = `${displayName} · Stebe`;
    if (!this.isStaticDemoMode || (this.appsManifest?.apps?.length || 0) <= 1) {
      this.appNameEl.textContent = displayName;
    }

    const sharedComps = (this.graph.reusableComponents || []).filter(
      (c) => (c.usedInScreenSiteIds || []).length >= 2
    );
    this.sharedCountEl.textContent = String(sharedComps.length);

    const mountedCount = (this.graph.screenSites || []).filter(
      (s) => s.presentationKind !== "static_unreached"
    ).length;
    const edgeCount = (this.graph.transitionEdges || []).length;
    this.summaryPillEl.textContent = `${mountedCount} screens · ${edgeCount} transitions · Hover any screen to trace`;
  }

  updateFlowDockVisibility() {
    const flows = this.graph?.namedFlows || [];
    const unmountedCount = (this.graph?.screenSites || []).filter(
      (s) => s.presentationKind === "static_unreached"
    ).length;
    const shouldShow = this.activeTab === "map" && (flows.length > 1 || unmountedCount > 0);
    this.flowBarEl.hidden = !shouldShow;
  }

  renderFlowPills() {
    this.flowBarEl.innerHTML = "";
    if (!this.graph) return;
    this.updateFlowDockVisibility();
    if (this.flowBarEl.hidden) return;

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

    if ((this.graph.namedFlows || []).length > 1) {
      addPill("all", "All flows");
      for (const flow of this.graph.namedFlows || []) {
        addPill(flow.flowId, flow.displayTitle);
      }
    }

    const unmountedCount = (this.graph.screenSites || []).filter(
      (s) => s.presentationKind === "static_unreached"
    ).length;
    if (unmountedCount > 0 && this.activeFlowId === "all") {
      addPill(
        "__unmounted__",
        `Unmounted (${unmountedCount})`,
        this.showUnmounted ? "is-unmounted-toggle is-active" : "is-unmounted-toggle",
        () => {
          this.showUnmounted = !this.showUnmounted;
          this.renderFlowPills();
          this.refreshCanvas(true);
        }
      );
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

  updateEdgesModeButton() {
    const secCount = this.currentLayout?.secondaryEdgeCount || 0;
    this.edgesModeBtnEl.hidden = secCount === 0;
    this.edgesModeBtnEl.classList.toggle("is-active", this.showAllEdges);
    const isTouchOrCompact =
      this.isCompactViewport() || (window.matchMedia && window.matchMedia("(hover: none)").matches);
    if (isTouchOrCompact) {
      this.edgesModeLabelEl.textContent = this.showAllEdges
        ? `All links (${this.currentLayout?.edges?.length || 0})`
        : `Tree (+${secCount})`;
    } else {
      this.edgesModeLabelEl.textContent = this.showAllEdges
        ? `All edges (${this.currentLayout?.edges?.length || 0})`
        : `Clean tree (+${secCount} on hover)`;
    }
  }

  getFocusState() {
    let illuminatedSiteIds = null;
    if (this.illuminatedComponentName) {
      const comp = (this.graph?.reusableComponents || []).find(
        (c) => c.componentName === this.illuminatedComponentName
      );
      illuminatedSiteIds = new Set(comp?.usedInScreenSiteIds || []);
    }
    return {
      hoveredSiteId: this.hoveredSiteId,
      focusedSiteId: this.focusedSiteId,
      highlightedEdgeId: this.highlightedEdgeId,
      illuminatedSiteIds,
      showAllEdges: this.showAllEdges,
    };
  }

  applyFocusVisuals() {
    this.renderer.updateFocusVisuals(this.getFocusState());
  }

  setFocusedScreen(siteId, zoomToScreen = false) {
    this.illuminatedComponentName = null;
    this.focusedSiteId = siteId;
    this.applyFocusVisuals();
    this.updateBanner();
    this.renderInspector();
    this.syncUrlParams();

    if (zoomToScreen) {
      const node = this.currentLayout?.nodeBySite.get(siteId);
      if (node) {
        const targetScale = Math.max(0.68, Math.min(0.9, this.viewport.scale < 0.55 ? 0.78 : this.viewport.scale));
        this.viewport.focusOnWorldRect(node, targetScale);
      }
    }
  }

  setInspectorOpen(open) {
    this.inspectorEl.hidden = !open;
    document.body.classList.toggle("has-open-inspector", Boolean(open));
  }

  clearFocus() {
    this.focusedSiteId = null;
    this.hoveredSiteId = null;
    this.highlightedEdgeId = null;
    this.illuminatedComponentName = null;
    this.navigationHistory = [];
    this.setInspectorOpen(false);
    this.updateBanner();
    this.applyFocusVisuals();
    this.syncUrlParams();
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

    this.renderer.renderScene({
      graph: this.graph,
      layout: this.currentLayout,
      deviceProfile,
      appearance: this.activeAppearance,
      dynamicTypeSize: this.activeDynamicType,
      scenarioId: this.activeScenarioId,
      activeStateBySite: this.activeStateBySite,
      focusState: this.getFocusState(),
      onHoverEdge: (edgeId) => {
        if (this.highlightedEdgeId === edgeId) return;
        this.highlightedEdgeId = edgeId;
        this.applyFocusVisuals();
      },
    });

    this.updateEdgesModeButton();

    if (fitAfterLayout) {
      requestAnimationFrame(() => {
        this.fitVisibleGraph(false, true);
      });
    } else {
      this.renderer.updateMinimapViewport(
        this.viewport.getVisibleWorldRect(),
        this.viewport.scale,
        this.currentLayout.bounds
      );
    }
  }

  executeTransitionClickThrough(edge) {
    if (!edge || !this.graph) return;
    const prevSiteId = edge.sourceScreenSiteId;
    const prevStateId = this.activeStateBySite.get(prevSiteId) || edge.sourceStateId;
    const targetStateNodeKey = `${edge.targetScreenSiteId}::${edge.targetStateId}`;

    if (
      edge.targetScreenSiteId === edge.sourceScreenSiteId &&
      !this.currentLayout?.nodeByKey?.has(targetStateNodeKey)
    ) {
      this.activeStateBySite.set(edge.sourceScreenSiteId, edge.targetStateId);
      this.highlightedEdgeId = edge.edgeId;
      this.refreshCanvas(false);
      if (this.focusedSiteId === edge.sourceScreenSiteId) this.renderInspector();
      return;
    }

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
      this.refreshCanvas(false);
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
    this.focusedSiteId = edge.targetScreenSiteId;
    this.updateBanner();
    this.applyFocusVisuals();
    this.renderInspector();
    this.syncUrlParams();

    const targetNode =
      this.currentLayout?.nodeByKey?.get(targetStateNodeKey) ||
      this.currentLayout?.nodeBySite.get(edge.targetScreenSiteId);
    if (targetNode) {
      const targetZoom = Math.max(0.68, Math.min(0.92, this.viewport.scale < 0.55 ? 0.78 : this.viewport.scale));
      this.viewport.focusOnWorldRect(targetNode, targetZoom);
    }
  }

  illuminateSharedComponent(componentName) {
    this.illuminatedComponentName = componentName;
    this.focusedSiteId = null;
    this.setActiveTab("map");
    const comp = (this.graph?.reusableComponents || []).find((c) => c.componentName === componentName);
    const touchesUnmounted = (comp?.usedInScreenSiteIds || []).some((sid) => {
      const s = (this.graph?.screenSites || []).find((x) => x.screenSiteId === sid);
      return s?.presentationKind === "static_unreached";
    });
    if (this.activeFlowId !== "all") this.activeFlowId = "all";
    if (touchesUnmounted) this.showUnmounted = true;
    this.renderFlowPills();
    this.updateBanner();
    this.applyFocusVisuals();
    if (this.currentLayout) this.fitVisibleGraph(true, false);
  }

  updateBanner() {
    if (this.illuminatedComponentName) {
      const comp = (this.graph?.reusableComponents || []).find(
        (c) => c.componentName === this.illuminatedComponentName
      );
      const count = comp?.usedInScreenSiteIds?.length || 0;
      this.bannerTextEl.textContent = `${this.illuminatedComponentName} · reused across ${count} screens`;
      this.bannerBackBtnEl.hidden = true;
      this.bannerEl.hidden = false;
      return;
    }

    if (this.navigationHistory.length > 0) {
      const last = this.navigationHistory[this.navigationHistory.length - 1];
      const srcSite = (this.graph?.screenSites || []).find((s) => s.screenSiteId === last.siteId);
      this.bannerTextEl.textContent = `Stepped via “${last.label}” from ${formatCleanScreenTitle(srcSite)}`;
      this.bannerBackBtnEl.hidden = false;
      this.bannerEl.hidden = false;
      return;
    }

    if (this.focusedSiteId && this.currentLayout) {
      const node = this.currentLayout.nodeBySite.get(this.focusedSiteId);
      if (node) {
        const edges = this.currentLayout.edges || [];
        const incoming = edges.filter((e) => e.edge.targetScreenSiteId === this.focusedSiteId).length;
        const outgoing = edges.filter((e) => e.edge.sourceScreenSiteId === this.focusedSiteId).length;
        this.bannerTextEl.textContent = `Focused: ${node.cleanTitle} · ${incoming} in · ${outgoing} out`;
        this.bannerBackBtnEl.hidden = true;
        this.bannerEl.hidden = false;
        return;
      }
    }

    this.bannerEl.hidden = true;
  }

  renderInspector() {
    if (!this.graph || !this.focusedSiteId) {
      this.setInspectorOpen(false);
      return;
    }
    const site = (this.graph.screenSites || []).find((s) => s.screenSiteId === this.focusedSiteId);
    if (!site) {
      this.setInspectorOpen(false);
      return;
    }

    this.setInspectorOpen(true);
    const activeStateId = this.activeStateBySite.get(site.screenSiteId) || site.stackedStates?.[0]?.stateId;
    const activeState = (site.stackedStates || []).find((s) => s.stateId === activeStateId) || site.stackedStates?.[0];
    const loc = site.sourceLocation?.relativeFilePath
      ? `${site.sourceLocation.relativeFilePath}:${site.sourceLocation.startLine}`
      : "Stebe source";

    const siteById = new Map((this.graph.screenSites || []).map((s) => [s.screenSiteId, s]));
    const sharedCompSet = new Set(
      (this.graph.reusableComponents || [])
        .filter((c) => (c.usedInScreenSiteIds || []).length >= 2)
        .map((c) => c.componentName)
    );
    const screenSharedComps = (site.usedComponentNames || []).filter((n) => sharedCompSet.has(n));

    const allEdges = this.graph.transitionEdges || [];
    const outgoing = allEdges.filter(
      (e) =>
        (!e.scenarioId || e.scenarioId === this.activeScenarioId) &&
        e.sourceScreenSiteId === site.screenSiteId &&
        e.sourceStateId === activeStateId &&
        e.targetScreenSiteId !== site.screenSiteId
    );
    const incoming = allEdges.filter(
      (e) =>
        (!e.scenarioId || e.scenarioId === this.activeScenarioId) &&
        e.targetScreenSiteId === site.screenSiteId &&
        e.sourceScreenSiteId !== site.screenSiteId
    );

    const alert = isAlertScreen(site, allEdges);
    const kindLabel = alert
      ? "Alert"
      : site.presentationKind === "modal_sheet"
        ? "Sheet"
        : site.presentationKind === "pushed_detail"
          ? "Detail"
          : "Screen";
    const kindClass = alert ? "is-alert" : site.presentationKind === "modal_sheet" ? "is-sheet" : "";

    const redlineEntry = this.redlineData?.report
      ? findRedlineEntryForScreen(this.redlineData.report, {
          siteId: site.screenSiteId,
          stateId: activeStateId,
          deviceProfileId: this.activeDeviceProfileId,
          appearance: this.activeAppearance,
          dynamicTypeSize: this.activeDynamicType,
        })
      : null;

    this.inspectorEl.innerHTML = `
      <div class="inspector-header">
        <div>
          <h2 class="inspector-title">${escapeHtml(formatCleanScreenTitle(site, alert))}</h2>
          <div class="inspector-subtitle">${escapeHtml(site.swiftTypeName)} · ${escapeHtml(loc)}</div>
        </div>
        <button class="inspector-close-btn" id="closeInspectorBtn" type="button" aria-label="Close inspector">×</button>
      </div>

      <div class="inspector-chip-list">
        <span class="screen-kind-badge ${kindClass}">${escapeHtml(kindLabel)}</span>
        <span class="screen-kind-badge ${site.unverifiedSites?.length ? "is-unverified" : ""}">${escapeHtml(formatCoverageBadge(site.coverageStatus))}</span>
        <button class="inspector-chip" id="inspectorZoomBtn" type="button">Zoom to screen</button>
      </div>

      ${
        redlineEntry
          ? `
        <div class="inspector-section">
          <div class="inspector-section-title">Optical Alignment Rails (${redlineEntry.rails.length})</div>
          <div class="inspector-chip-list" style="margin-bottom:8px">
            <span class="redline-card-badge ${
              redlineEntry.findings.some((f) => f.severity === "error")
                ? "is-error"
                : redlineEntry.findings.length > 0
                  ? "is-warn"
                  : "is-clean"
            }">
              ${
                redlineEntry.findings.length === 0
                  ? `CLEAN · ${redlineEntry.rails.length} ${redlineEntry.rails.length === 1 ? "rail" : "rails"}`
                  : `${redlineEntry.findings.length} findings · ${redlineEntry.rails.length} rails`
              }
            </span>
            <button class="inspector-chip" id="inspectorToggleRailsBtn" type="button">${this.showRails ? "Hide Rails" : "Show Rails"}</button>
            <button class="inspector-chip" id="inspectorOpenRedlineBtn" type="button">Redline View ↗</button>
          </div>
          <div class="redline-rail-chips">
            ${
              redlineEntry.rails.length > 0
                ? redlineEntry.rails
                    .map((r) => `<span class="redline-rail-chip">${Math.round(r.x)}pt <em>×${r.count}</em></span>`)
                    .join("")
                : `<span class="redline-rail-empty">No multi-element vertical rails</span>`
            }
          </div>
        </div>
      `
          : ""
      }

      ${
        incoming.length > 0
          ? `
        <div class="inspector-section">
          <div class="inspector-section-title">Reachable From (${incoming.length})</div>
          <div class="inspector-chip-list" id="inspectorCallersList"></div>
        </div>
      `
          : ""
      }

      <div class="inspector-section">
        <div class="inspector-section-title">Outgoing Transitions (${outgoing.length})</div>
        <div id="inspectorTransitionsList">
          ${outgoing.length === 0 ? `<span style="color:var(--ink-tertiary);font-size:12px">Terminal screen (dismisses back to caller)</span>` : ""}
        </div>
      </div>

      <div class="inspector-section">
        <div class="inspector-section-title">Shared Components (${screenSharedComps.length})</div>
        <div class="inspector-chip-list" id="inspectorComponentsList">
          ${screenSharedComps.length === 0 ? `<span style="color:var(--ink-tertiary);font-size:12px">No cross-screen shared components</span>` : ""}
        </div>
      </div>

      ${
        (site.unverifiedSites || []).length > 0
          ? `
        <div class="inspector-section">
          <div class="inspector-section-title">Unverified Boundaries (${site.unverifiedSites.length})</div>
          ${site.unverifiedSites
            .map(
              (u) => `
            <div class="inspector-unverified-card">
              <div class="inspector-unverified-title">${escapeHtml(u.unverifiedKind)} · ${escapeHtml(u.controlLabel)}</div>
              <div>${escapeHtml(u.reason)}</div>
            </div>
          `
            )
            .join("")}
        </div>
      `
          : ""
      }
    `;

    this.inspectorEl.querySelector("#closeInspectorBtn").addEventListener("click", () => this.clearFocus());
    this.inspectorEl.querySelector("#inspectorZoomBtn").addEventListener("click", () => {
      const node = this.currentLayout?.nodeBySite.get(site.screenSiteId);
      if (node) this.viewport.focusOnWorldRect(node, 0.85);
    });
    const inspRailsBtn = this.inspectorEl.querySelector("#inspectorToggleRailsBtn");
    if (inspRailsBtn) {
      inspRailsBtn.addEventListener("click", () => {
        this.setShowRails(!this.showRails);
        this.renderInspector();
      });
    }
    const inspRedlineBtn = this.inspectorEl.querySelector("#inspectorOpenRedlineBtn");
    if (inspRedlineBtn) {
      inspRedlineBtn.addEventListener("click", () => {
        this.setActiveTab("redline");
      });
    }

    const callersEl = this.inspectorEl.querySelector("#inspectorCallersList");
    if (callersEl) {
      const seen = new Set();
      for (const e of incoming) {
        if (seen.has(e.sourceScreenSiteId)) continue;
        seen.add(e.sourceScreenSiteId);
        const callerSite = siteById.get(e.sourceScreenSiteId);
        const chip = document.createElement("button");
        chip.type = "button";
        chip.className = "inspector-chip";
        chip.textContent = formatCleanScreenTitle(callerSite, isAlertScreen(callerSite, allEdges));
        chip.addEventListener("click", () => this.setFocusedScreen(e.sourceScreenSiteId, true));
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
        const dstTitle = formatCleanScreenTitle(dst, isAlertScreen(dst, allEdges));
        row.innerHTML = `
          <span><strong>${escapeHtml(e.humanLabel)}</strong> → ${escapeHtml(dstTitle)}</span>
          ${e.modelDeltaSummary ? `<span class="edge-delta-tag">${escapeHtml(e.modelDeltaSummary)}</span>` : ""}
        `;
        row.addEventListener("click", () => this.executeTransitionClickThrough(e));
        transEl.appendChild(row);
      }
    }
  }

  renderSharedComponentsView() {
    if (!this.graph) return;
    const allEdges = this.graph.transitionEdges || [];
    const siteById = new Map((this.graph.screenSites || []).map((s) => [s.screenSiteId, s]));
    const shared = (this.graph.reusableComponents || [])
      .filter((c) => (c.usedInScreenSiteIds || []).length >= 2)
      .sort((a, b) => b.usedInScreenSiteIds.length - a.usedInScreenSiteIds.length);

    this.componentsViewEl.innerHTML = `
      <div class="components-view-container">
        <div class="components-view-header">
          <h1>Shared Components (${shared.length})</h1>
          <p>Components reused across two or more screens. Select any component to highlight its footprint on the App Tree.</p>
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

      const screenNames = (comp.usedInScreenSiteIds || []).map((id) => {
        const s = siteById.get(id);
        return formatCleanScreenTitle(s, isAlertScreen(s, allEdges));
      });

      card.innerHTML = `
        <div class="component-card-top">
          <div>
            <div class="component-card-name">${escapeHtml(comp.componentName)}</div>
            <div class="component-card-loc">${escapeHtml(loc)}</div>
          </div>
          <button class="component-highlight-btn" type="button">Show on tree</button>
        </div>
        <div style="font-size:12px;color:var(--ink-secondary)">
          Used in <strong>${comp.usedInScreenSiteIds.length} screens</strong>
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
      return "Compiled graph";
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
