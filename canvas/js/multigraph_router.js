// Architectural App-Tree layout and zero-spaghetti orthogonal + progressive-disclosure edge router.
//
// Core principles:
//   1. Classify every screen purely from graph semantics (Root, Pushed, System State, Local Modal/Alert,
//      Shared Global Modal with >= 3 callers).
//   2. Automatically pick the layout topology that matches the app's shape and maximizes widescreen readability:
//        - Root TabView apps: Top TabView bus -> Tabs -> Pushed/Local below -> Shared Modals zone.
//        - Wide Fan-Out apps (e.g. Reminders: 1 root -> 6 lists): Top-Down architectural tree with
//          shared trunk bus, System States bay beside Root, local modals directly under parents, and
//          high-fan-in Shared Sheets & Alerts cleanly grouped in a dedicated architectural zone.
//        - Deep Chain apps (e.g. SyncUps: List -> Detail -> Transcript / Recording): Horizontal primary
//          flow spine along Row 0 with each screen's local sheets/alerts hanging directly beneath it in Row 1.
//   3. Zero spaghetti at rest: primary tree edges, local modal buses, and system state links draw cleanly
//      with zero crossings; high-fan-in shared-modal edges and secondary cross-links route as smooth curves
//      tagged `tier: "secondary"` so they illuminate instantaneously on hover/focus or in "All edges" mode.

export function adaptTriggerFrameToDevice(framePt, deviceProfile) {
  if (!framePt) return null;
  const baseW = 402;
  const baseH = 874;
  const logicalW = deviceProfile?.logicalWidthPt || baseW;
  const logicalH = deviceProfile?.logicalHeightPt || baseH;
  if (Math.abs(logicalW - baseW) < 1 && Math.abs(logicalH - baseH) < 1) {
    return { ...framePt };
  }
  const sx = logicalW / baseW;
  const sy = logicalH / baseH;
  const x = Math.max(0, Math.min(logicalW - 12, framePt.x * sx));
  const width = Math.max(12, Math.min(logicalW - x, framePt.width * sx));
  let y;
  const height = Math.max(12, framePt.height * Math.min(1, sy + 0.08));

  if (framePt.y >= baseH - 110) {
    y = logicalH - (baseH - framePt.y);
  } else if (framePt.y <= 118) {
    const baseTop = 62;
    const targetTop = deviceProfile?.safeAreaInsetsPt?.top || 50;
    y = Math.max(4, framePt.y + (targetTop - baseTop));
  } else {
    y = framePt.y * sy;
  }
  y = Math.max(0, Math.min(logicalH - height, y));
  return { x, y, width, height };
}

export function selectCanonicalStates(states) {
  if (!states || states.length <= 1) return states || [];
  const seenKeys = new Set();
  const canonical = [];
  for (const st of states) {
    const rawTitle = (st.displayTitle || st.stateId || "Default").trim().toLowerCase();
    const normTitle = rawTitle.replace(/\s+/g, " ");
    const key = `${normTitle}|${st.callerScreenSiteId || ""}`;
    if (!seenKeys.has(key)) {
      seenKeys.add(key);
      canonical.push(st);
    }
  }
  return canonical;
}

export function isAlertScreen(site, edges = []) {
  if (!site) return false;
  if (site.screenSiteId && site.screenSiteId.includes(".alert.")) return true;
  if (/\bAlert$/i.test(site.displayTitle || "")) return true;
  if (site.presentationKind === "modal_sheet" && edges.length > 0) {
    const incoming = edges.filter((e) => e.targetScreenSiteId === site.screenSiteId);
    if (
      incoming.length > 0 &&
      incoming.every((e) => e.transitionKind === "NAVIGATION_TRANSITION_KIND_POPOVER")
    ) {
      return true;
    }
  }
  return false;
}

export function formatCleanScreenTitle(site, isAlert = false) {
  let title = (site?.displayTitle || site?.swiftTypeName || site?.screenSiteId || "Screen").trim();
  if (site?.presentationKind === "modal_sheet") {
    title = title.replace(/^Open\s+/i, "");
  }
  if (isAlert) {
    title = title.replace(/\s+Alert$/i, "");
  }
  return title || site?.displayTitle || "Screen";
}

export function formatCleanEdgeLabel(rawLabel) {
  if (!rawLabel) return "Open";
  let cleaned = String(rawLabel)
    .replace(/^[⋯↓←→•\s]+/, "")
    .replace(/\s+/g, " ")
    .trim();

  if (cleaned.includes(",")) {
    const parts = cleaned
      .split(",")
      .map((p) => p.trim())
      .filter(Boolean);
    if (parts.length >= 2) {
      if (
        /^[\d½⅓⅔¼¾⅛.,/\s]+(tbsp|tsp|g|kg|ml|l|oz|lb|cups?|packs?|cloves?|cans?|tins?|bunch|pinch|handful|slices?|pieces?)?$/i.test(
          parts[0]
        )
      ) {
        cleaned = /^\d+$/.test(parts[0]) ? `${parts[0]} ${parts[1]}` : parts[1];
      } else {
        cleaned = parts[0];
      }
    }
  }

  cleaned = cleaned.replace(/\s*[·|]\s*.*$/, "").trim();
  if (!cleaned) return "Open";
  cleaned = cleaned.charAt(0).toUpperCase() + cleaned.slice(1);
  if (cleaned.length > 24) {
    cleaned = `${cleaned.slice(0, 23).trimEnd()}…`;
  }
  return cleaned;
}

export function buildRoundedOrthogonalPath(points, cornerRadius = 18) {
  if (!points || points.length === 0) return "";
  const simplified = [points[0]];
  for (let i = 1; i < points.length; i++) {
    const prev = simplified[simplified.length - 1];
    const cur = points[i];
    if (Math.hypot(cur.x - prev.x, cur.y - prev.y) < 0.75) continue;
    if (simplified.length >= 2) {
      const prev2 = simplified[simplified.length - 2];
      const cross =
        (prev.x - prev2.x) * (cur.y - prev.y) - (prev.y - prev2.y) * (cur.x - prev.x);
      if (Math.abs(cross) < 1.0) {
        simplified[simplified.length - 1] = cur;
        continue;
      }
    }
    simplified.push(cur);
  }

  if (simplified.length === 1) {
    return `M ${simplified[0].x.toFixed(1)} ${simplified[0].y.toFixed(1)}`;
  }
  if (simplified.length === 2) {
    return `M ${simplified[0].x.toFixed(1)} ${simplified[0].y.toFixed(1)} L ${simplified[1].x.toFixed(1)} ${simplified[1].y.toFixed(1)}`;
  }

  let d = `M ${simplified[0].x.toFixed(1)} ${simplified[0].y.toFixed(1)}`;
  for (let i = 1; i < simplified.length - 1; i++) {
    const p0 = simplified[i - 1];
    const p1 = simplified[i];
    const p2 = simplified[i + 1];

    const dx1 = p1.x - p0.x;
    const dy1 = p1.y - p0.y;
    const len1 = Math.hypot(dx1, dy1);

    const dx2 = p2.x - p1.x;
    const dy2 = p2.y - p1.y;
    const len2 = Math.hypot(dx2, dy2);

    const r = Math.min(cornerRadius, len1 * 0.45, len2 * 0.45);
    if (r < 1.5) {
      d += ` L ${p1.x.toFixed(1)} ${p1.y.toFixed(1)}`;
      continue;
    }

    const startX = p1.x - (dx1 / len1) * r;
    const startY = p1.y - (dy1 / len1) * r;
    const endX = p1.x + (dx2 / len2) * r;
    const endY = p1.y + (dy2 / len2) * r;

    d += ` L ${startX.toFixed(1)} ${startY.toFixed(1)} Q ${p1.x.toFixed(1)} ${p1.y.toFixed(1)}, ${endX.toFixed(1)} ${endY.toFixed(1)}`;
  }
  const last = simplified[simplified.length - 1];
  d += ` L ${last.x.toFixed(1)} ${last.y.toFixed(1)}`;
  return d;
}

function buildSmoothCurvePath(x1, y1, x2, y2, orientation = "vertical", bow = 0) {
  const dx = x2 - x1;
  const dy = y2 - y1;
  if (orientation === "vertical") {
    const ctrl = Math.max(64, Math.min(240, Math.abs(dy) * 0.45));
    const c1x = x1 + bow;
    const c1y = y1 + (dy >= 0 ? ctrl : -ctrl);
    const c2x = x2 + bow;
    const c2y = y2 - (dy >= 0 ? ctrl : -ctrl);
    const midX = 0.125 * x1 + 0.375 * c1x + 0.375 * c2x + 0.125 * x2;
    const midY = 0.125 * y1 + 0.375 * c1y + 0.375 * c2y + 0.125 * y2;
    return {
      pathD: `M ${x1.toFixed(1)} ${y1.toFixed(1)} C ${c1x.toFixed(1)} ${c1y.toFixed(1)}, ${c2x.toFixed(1)} ${c2y.toFixed(1)}, ${x2.toFixed(1)} ${y2.toFixed(1)}`,
      labelX: midX,
      labelY: midY,
    };
  }
  const ctrl = Math.max(64, Math.min(220, Math.abs(dx) * 0.45));
  const c1x = x1 + (dx >= 0 ? ctrl : -ctrl);
  const c1y = y1 + bow;
  const c2x = x2 - (dx >= 0 ? ctrl : -ctrl);
  const c2y = y2 + bow;
  const midX = 0.125 * x1 + 0.375 * c1x + 0.375 * c2x + 0.125 * x2;
  const midY = 0.125 * y1 + 0.375 * c1y + 0.375 * c2y + 0.125 * y2;
  return {
    pathD: `M ${x1.toFixed(1)} ${y1.toFixed(1)} C ${c1x.toFixed(1)} ${c1y.toFixed(1)}, ${c2x.toFixed(1)} ${c2y.toFixed(1)}, ${x2.toFixed(1)} ${y2.toFixed(1)}`,
    labelX: midX,
    labelY: midY,
  };
}

function deduplicateScreenPairs(edges, activeStateBySite) {
  const groupsByPair = new Map();
  for (const e of edges) {
    if (e.sourceScreenSiteId === e.targetScreenSiteId) continue;
    if (e.transitionKind === "NAVIGATION_TRANSITION_KIND_DISMISS") continue;
    if (e.isCycleBackEdge) continue;
    const pairKey = `${e.sourceScreenSiteId}->${e.targetScreenSiteId}`;
    if (!groupsByPair.has(pairKey)) {
      groupsByPair.set(pairKey, []);
    }
    groupsByPair.get(pairKey).push(e);
  }

  const chosen = [];
  for (const [, group] of groupsByPair.entries()) {
    const srcSid = group[0].sourceScreenSiteId;
    const activeSrcState = activeStateBySite.get(srcSid);
    const fromActive = activeSrcState ? group.filter((e) => e.sourceStateId === activeSrcState) : [];
    const pool = fromActive.length > 0 ? fromActive : group;
    const verified = pool.filter((e) => e.verificationSource !== "static_ast_only");
    const candidates = verified.length > 0 ? verified : pool;
    const concise = candidates.find((e) => {
      const raw = (e.humanLabel || "").trim();
      return raw.length >= 2 && raw.length <= 28 && !/^\d+([.,]\d+)?\s*(g|kg|ml|tbsp|tsp)$/i.test(raw);
    });
    const primary = concise || candidates[0];
    const distinctLabels = new Set(group.map((g) => formatCleanEdgeLabel(g.humanLabel)));
    chosen.push({
      primary,
      group,
      extraTriggerCount: Math.max(0, distinctLabels.size - 1),
    });
  }
  return chosen;
}

function makeNode({
  site,
  nodeKey,
  x,
  y,
  phoneW,
  phoneH,
  headerH,
  states,
  canonicalStates,
  role,
  isAlert,
  sharedCallerCount = 0,
  isStateNode = false,
  focusedStateId = null,
  column = 0,
  tier = 0,
}) {
  return {
    nodeKey: nodeKey || site.screenSiteId,
    screenSiteId: site.screenSiteId,
    focusedStateId,
    site,
    role,
    isAlert,
    sharedCallerCount,
    cleanTitle: formatCleanScreenTitle(site, isAlert),
    column,
    tier,
    x,
    y,
    width: phoneW,
    height: headerH + phoneH,
    bezelX: x,
    bezelY: y + headerH,
    phoneW,
    phoneH,
    states: states || [],
    canonicalStates: canonicalStates || [],
    isStateNode,
  };
}

function createZoneFrame(id, title, subtitle, nodes, variant = "shared") {
  if (!nodes || nodes.length === 0) return null;
  let minX = Infinity,
    minY = Infinity,
    maxX = -Infinity,
    maxY = -Infinity;
  for (const n of nodes) {
    minX = Math.min(minX, n.x);
    minY = Math.min(minY, n.y);
    maxX = Math.max(maxX, n.x + n.width);
    maxY = Math.max(maxY, n.y + n.height);
  }
  const padX = 36;
  const padTop = 64;
  const padBottom = 34;
  return {
    id,
    title,
    subtitle,
    variant,
    x: minX - padX,
    y: minY - padTop,
    width: maxX - minX + padX * 2,
    height: maxY - minY + padTop + padBottom,
  };
}

function routeOrthogonalTrunkEdges(parentNode, childEdges, tier, busYOverride = null) {
  const results = [];
  if (childEdges.length === 0) return results;

  const sorted = [...childEdges].sort((a, b) => a.dstNode.x - b.dstNode.x);
  const srcCenterX = parentNode.bezelX + parentNode.phoneW * 0.5;
  const srcBottomY = parentNode.bezelY + parentNode.phoneH;
  const minDstTopY = Math.min(...sorted.map((c) => c.dstNode.y - 10));
  const busY = busYOverride !== null ? busYOverride : srcBottomY + (minDstTopY - srcBottomY) * 0.44;

  for (const item of sorted) {
    const dstCenterX = item.dstNode.bezelX + item.dstNode.phoneW * 0.5;
    const dstTopY = item.dstNode.y - 10;
    const isStraight = Math.abs(srcCenterX - dstCenterX) < 3;
    const waypoints = isStraight
      ? [
          { x: srcCenterX, y: srcBottomY },
          { x: dstCenterX, y: dstTopY },
        ]
      : [
          { x: srcCenterX, y: srcBottomY },
          { x: srcCenterX, y: busY },
          { x: dstCenterX, y: busY },
          { x: dstCenterX, y: dstTopY },
        ];

    results.push({
      edge: item.primary,
      groupedEdges: item.group,
      cleanLabel: formatCleanEdgeLabel(item.primary.humanLabel),
      extraCount: item.extraTriggerCount,
      tier,
      isReturn: false,
      isUnverified: item.primary.verificationSource === "static_ast_only",
      x1: srcCenterX,
      y1: srcBottomY,
      x2: dstCenterX,
      y2: dstTopY,
      pathD: buildRoundedOrthogonalPath(waypoints, 18),
      labelX: dstCenterX,
      labelY: isStraight ? srcBottomY + (dstTopY - srcBottomY) * 0.52 : busY + (dstTopY - busY) * 0.52,
      showPill: item.primary.verificationSource !== "static_ast_only",
    });
  }
  return results;
}

function routeSecondaryCurveEdge(item, srcNode, dstNode, pairIndex = 0, pairTotal = 1) {
  const srcCx = srcNode.bezelX + srcNode.phoneW * 0.5;
  const srcCy = srcNode.bezelY + srcNode.phoneH * 0.5;
  const dstCx = dstNode.bezelX + dstNode.phoneW * 0.5;
  const dstCy = dstNode.bezelY + dstNode.phoneH * 0.5;

  const spread = (pairIndex - (pairTotal - 1) * 0.5) * 34;

  let x1, y1, x2, y2, orientation;
  if (Math.abs(dstCy - srcCy) > Math.abs(dstCx - srcCx) * 0.45) {
    orientation = "vertical";
    const goingDown = dstCy >= srcCy;
    x1 = srcCx + spread * 0.6;
    y1 = goingDown ? srcNode.bezelY + srcNode.phoneH : srcNode.y - 8;
    x2 = dstCx + spread;
    y2 = goingDown ? dstNode.y - 10 : dstNode.bezelY + dstNode.phoneH + 6;
  } else {
    orientation = "horizontal";
    const goingRight = dstCx >= srcCx;
    x1 = goingRight ? srcNode.bezelX + srcNode.phoneW : srcNode.bezelX;
    y1 = srcCy + spread;
    x2 = goingRight ? dstNode.bezelX - 8 : dstNode.bezelX + dstNode.phoneW + 8;
    y2 = dstCy + spread;
  }

  const curve = buildSmoothCurvePath(x1, y1, x2, y2, orientation, spread * 0.45);
  return {
    edge: item.primary,
    groupedEdges: item.group,
    cleanLabel: formatCleanEdgeLabel(item.primary.humanLabel),
    extraCount: item.extraTriggerCount,
    tier: "secondary",
    isReturn: false,
    isUnverified: item.primary.verificationSource === "static_ast_only",
    x1,
    y1,
    x2,
    y2,
    pathD: curve.pathD,
    labelX: curve.labelX,
    labelY: curve.labelY,
    showPill: item.primary.verificationSource !== "static_ast_only",
  };
}

export function computeAppTreeLayout({
  graph,
  activeFlowId,
  activeScenarioId,
  showUnmounted,
  deviceProfile,
  activeStateBySite,
  availableStatesForSite,
}) {
  const bezelPad = 12;
  const phoneW = (deviceProfile?.logicalWidthPt || 402) + bezelPad * 2;
  const phoneH = (deviceProfile?.logicalHeightPt || 874) + bezelPad * 2;
  const headerH = 54;
  const nodeH = headerH + phoneH;

  const siteById = new Map();
  for (const s of graph.screenSites || []) {
    siteById.set(s.screenSiteId, s);
  }

  const regionRankBySite = new Map();
  let rankCursor = 0;
  for (const reg of graph.regions || []) {
    for (const rsid of reg.rootScreenSiteIds || []) {
      if (!regionRankBySite.has(rsid)) {
        regionRankBySite.set(rsid, rankCursor++);
      }
    }
  }

  let activeFlow = null;
  if (activeFlowId && activeFlowId !== "all") {
    activeFlow = (graph.namedFlows || []).find((f) => f.flowId === activeFlowId) || null;
  }

  const statesBySite = new Map();
  const canonicalStatesBySite = new Map();
  const availableStateSetBySite = new Map();
  for (const s of graph.screenSites || []) {
    const avail = availableStatesForSite(s);
    statesBySite.set(s.screenSiteId, avail);
    canonicalStatesBySite.set(s.screenSiteId, selectCanonicalStates(avail));
    availableStateSetBySite.set(s.screenSiteId, new Set(avail.map((st) => st.stateId)));
  }

  const includedSiteIds = [];
  const includedSet = new Set();

  if (activeFlow) {
    for (const sid of activeFlow.orderedScreenSiteIds || []) {
      const s = siteById.get(sid);
      if (!s || includedSet.has(sid)) continue;
      if ((statesBySite.get(sid) || []).length === 0) continue;
      includedSet.add(sid);
      includedSiteIds.push(sid);
    }
  } else {
    for (const s of graph.screenSites || []) {
      if (s.presentationKind === "static_unreached" && !showUnmounted) continue;
      if (s.presentationKind !== "static_unreached" && (statesBySite.get(s.screenSiteId) || []).length === 0) {
        continue;
      }
      if (!includedSet.has(s.screenSiteId)) {
        includedSet.add(s.screenSiteId);
        includedSiteIds.push(s.screenSiteId);
      }
    }
  }

  const flowEdgeSet = activeFlow ? new Set(activeFlow.edgeIds || []) : null;
  const scenarioEdges = (graph.transitionEdges || []).filter((e) => {
    if (e.scenarioId && activeScenarioId && e.scenarioId !== activeScenarioId) return false;
    if (!includedSet.has(e.sourceScreenSiteId) || !includedSet.has(e.targetScreenSiteId)) return false;
    if (e.verificationSource === "verified_tab_bar") return false;
    if (flowEdgeSet && flowEdgeSet.size > 0 && !flowEdgeSet.has(e.edgeId)) return false;
    const srcStates = availableStateSetBySite.get(e.sourceScreenSiteId);
    const dstStates = availableStateSetBySite.get(e.targetScreenSiteId);
    if (!srcStates?.has(e.sourceStateId) || !dstStates?.has(e.targetStateId)) return false;
    return true;
  });

  const rootTabSites = includedSiteIds
    .filter((sid) => siteById.get(sid)?.presentationKind === "root_tab")
    .sort((a, b) => (regionRankBySite.get(a) ?? 999) - (regionRankBySite.get(b) ?? 999));

  const mountedSiteIds = includedSiteIds.filter(
    (sid) => siteById.get(sid)?.presentationKind !== "static_unreached"
  );

  // Single-screen apps fan out up to 4 canonical states
  if (mountedSiteIds.length === 1) {
    const loneSid = mountedSiteIds[0];
    const canonical = canonicalStatesBySite.get(loneSid) || [];
    if (canonical.length >= 2) {
      return computeSingleScreenCanonicalStrip({
        site: siteById.get(loneSid),
        canonicalStates: canonical.slice(0, 4),
        scenarioEdges,
        phoneW,
        phoneH,
        headerH,
      });
    }
  }

  const pairItems = deduplicateScreenPairs(scenarioEdges, activeStateBySite);

  // TabView multi-tab architecture
  if (!activeFlow && rootTabSites.length >= 2) {
    return computeTabHierarchyTree({
      graph,
      includedSiteIds,
      rootTabSites,
      siteById,
      statesBySite,
      canonicalStatesBySite,
      pairItems,
      scenarioEdges,
      phoneW,
      phoneH,
      headerH,
      nodeH,
    });
  }

  // Classify screens into architectural roles
  const unmountedIds = includedSiteIds.filter(
    (sid) => siteById.get(sid)?.presentationKind === "static_unreached"
  );

  const primaryRootIds = [];
  if (activeFlow?.entryScreenSiteId && mountedSiteIds.includes(activeFlow.entryScreenSiteId)) {
    primaryRootIds.push(activeFlow.entryScreenSiteId);
  } else {
    for (const reg of graph.regions || []) {
      for (const rsid of reg.rootScreenSiteIds || []) {
        if (mountedSiteIds.includes(rsid) && !primaryRootIds.includes(rsid)) {
          primaryRootIds.push(rsid);
        }
      }
    }
    if (primaryRootIds.length === 0) {
      const firstRoot = mountedSiteIds.find(
        (sid) =>
          siteById.get(sid)?.presentationKind === "root_screen" ||
          siteById.get(sid)?.presentationKind === "root_tab"
      );
      if (firstRoot) primaryRootIds.push(firstRoot);
      else if (mountedSiteIds.length > 0) primaryRootIds.push(mountedSiteIds[0]);
    }
  }
  const primaryRootSet = new Set(primaryRootIds);

  // Identify System States (non-entry root screens only reachable via REPLACE)
  const systemStateIds = [];
  const systemStateSet = new Set();
  for (const sid of mountedSiteIds) {
    if (primaryRootSet.has(sid)) continue;
    const site = siteById.get(sid);
    if (site?.presentationKind !== "root_screen") continue;
    const incoming = pairItems.filter((it) => it.primary.targetScreenSiteId === sid);
    const hasNavPush = incoming.some(
      (it) =>
        it.primary.transitionKind === "NAVIGATION_TRANSITION_KIND_PUSH" ||
        it.primary.transitionKind === "NAVIGATION_TRANSITION_KIND_SHEET"
    );
    if (!hasNavPush) {
      systemStateSet.add(sid);
      systemStateIds.push(sid);
    }
  }

  // Identify Modal / Alert screens vs Primary Navigation screens
  const modalIds = [];
  const modalSet = new Set();
  const primaryNavIds = [];
  const primaryNavSet = new Set();

  for (const sid of mountedSiteIds) {
    if (systemStateSet.has(sid)) continue;
    const site = siteById.get(sid);
    if (site?.presentationKind === "modal_sheet" && !primaryRootSet.has(sid)) {
      modalSet.add(sid);
      modalIds.push(sid);
    } else {
      primaryNavSet.add(sid);
      primaryNavIds.push(sid);
    }
  }

  // Compute primary navigation BFS depths
  const depthByPrimary = new Map();
  const primaryParentBySite = new Map();
  const bfsQueue = [];
  for (const rid of primaryRootIds) {
    depthByPrimary.set(rid, 0);
    bfsQueue.push(rid);
  }
  while (bfsQueue.length > 0) {
    const cur = bfsQueue.shift();
    const d = depthByPrimary.get(cur) || 0;
    for (const item of pairItems) {
      if (item.primary.sourceScreenSiteId !== cur) continue;
      const dst = item.primary.targetScreenSiteId;
      if (!primaryNavSet.has(dst) || depthByPrimary.has(dst)) continue;
      depthByPrimary.set(dst, d + 1);
      primaryParentBySite.set(dst, cur);
      bfsQueue.push(dst);
    }
  }
  for (const sid of primaryNavIds) {
    if (!depthByPrimary.has(sid)) {
      depthByPrimary.set(sid, 1);
      if (primaryRootIds[0]) primaryParentBySite.set(sid, primaryRootIds[0]);
    }
  }

  // Split modals into Shared Global Modals (fan-in >= 3 distinct primary callers) vs Local Modals
  const sharedModalIds = [];
  const sharedModalSet = new Set();
  const localModalOwnerBySite = new Map();
  const callerCountByModal = new Map();

  for (const mid of modalIds) {
    const primaryCallers = [];
    for (const item of pairItems) {
      if (item.primary.targetScreenSiteId !== mid) continue;
      const src = item.primary.sourceScreenSiteId;
      if (primaryNavSet.has(src) && !primaryCallers.includes(src)) {
        primaryCallers.push(src);
      }
    }
    const allCallers = [];
    for (const item of pairItems) {
      if (item.primary.targetScreenSiteId !== mid) continue;
      const src = item.primary.sourceScreenSiteId;
      if (!allCallers.includes(src)) allCallers.push(src);
    }
    callerCountByModal.set(mid, primaryCallers.length || allCallers.length);

    if (primaryCallers.length >= 3) {
      sharedModalSet.add(mid);
      sharedModalIds.push(mid);
    } else {
      // Assign local modal to its deepest primary caller so it hangs directly under its closest context
      const sortedCallers = [...primaryCallers].sort(
        (a, b) => (depthByPrimary.get(b) ?? -1) - (depthByPrimary.get(a) ?? -1)
      );
      localModalOwnerBySite.set(mid, sortedCallers[0] || allCallers[0] || primaryRootIds[0]);
    }
  }

  // Measure primary navigation tree shape (depth vs max breadth per level)
  const primaryByDepth = new Map();
  let maxDepth = 0;
  let maxBreadth = 0;
  for (const sid of primaryNavIds) {
    const d = depthByPrimary.get(sid) || 0;
    maxDepth = Math.max(maxDepth, d);
    if (!primaryByDepth.has(d)) primaryByDepth.set(d, []);
    primaryByDepth.get(d).push(sid);
    maxBreadth = Math.max(maxBreadth, primaryByDepth.get(d).length);
  }

  const commonCtx = {
    siteById,
    statesBySite,
    canonicalStatesBySite,
    pairItems,
    scenarioEdges,
    primaryRootIds,
    primaryNavIds,
    primaryNavSet,
    depthByPrimary,
    primaryParentBySite,
    primaryByDepth,
    systemStateIds,
    systemStateSet,
    sharedModalIds,
    sharedModalSet,
    localModalOwnerBySite,
    callerCountByModal,
    unmountedIds,
    phoneW,
    phoneH,
    headerH,
    nodeH,
  };

  // Auto-select the cleanest widescreen architectural orientation:
  //   - Deep narrow chain (depth >= 2 & breadth <= 3, e.g. SyncUps): Horizontal Primary Spine + Hanging Modals
  //   - Wide fan-out tree (breadth >= 4 or depth <= 1, e.g. Reminders): Top-Down Architectural Tree
  if (maxDepth >= 2 && maxBreadth <= 3) {
    return computeHorizontalSpineLayout(commonCtx);
  }
  return computeTopDownArchitecturalTree(commonCtx);
}

// ---------------------------------------------------------------------------
// 1. TOP-DOWN ARCHITECTURAL TREE (Wide Fan-Out apps like Apple Reminders)
// ---------------------------------------------------------------------------
function computeTopDownArchitecturalTree(ctx) {
  const {
    siteById,
    statesBySite,
    canonicalStatesBySite,
    pairItems,
    scenarioEdges,
    primaryRootIds,
    primaryByDepth,
    systemStateIds,
    sharedModalIds,
    localModalOwnerBySite,
    callerCountByModal,
    unmountedIds,
    phoneW,
    phoneH,
    headerH,
    nodeH,
  } = ctx;

  const nodeMap = new Map();
  const zones = [];
  const columnHeaders = [];
  const routedEdges = [];
  const handledPairs = new Set();

  const horizGap = 76;
  const tierVertGap = 176;
  const startX = 96;
  const row0Y = 96;

  const depths = Array.from(primaryByDepth.keys()).sort((a, b) => a - b);
  const maxPrimaryDepth = depths.length ? depths[depths.length - 1] : 0;

  // Compute widest primary row to anchor horizontal centering cleanly
  let widestRowWidth = phoneW;
  for (const d of depths) {
    const list = primaryByDepth.get(d) || [];
    const w = list.length * phoneW + Math.max(0, list.length - 1) * horizGap;
    widestRowWidth = Math.max(widestRowWidth, w);
  }
  const canvasCenterX = startX + widestRowWidth * 0.5;

  // Place primary tiers 0..maxPrimaryDepth centered horizontally
  for (const d of depths) {
    const list = primaryByDepth.get(d) || [];
    const rowW = list.length * phoneW + Math.max(0, list.length - 1) * horizGap;
    let cursorX = canvasCenterX - rowW * 0.5;
    const rowY = row0Y + d * (nodeH + tierVertGap);

    for (let i = 0; i < list.length; i++) {
      const sid = list[i];
      const site = siteById.get(sid);
      const alert = isAlertScreen(site, scenarioEdges);
      nodeMap.set(
        sid,
        makeNode({
          site,
          x: cursorX,
          y: rowY,
          phoneW,
          phoneH,
          headerH,
          states: statesBySite.get(sid),
          canonicalStates: canonicalStatesBySite.get(sid),
          role: d === 0 ? "root" : "primary",
          isAlert: alert,
          column: i,
          tier: d,
        })
      );
      cursorX += phoneW + horizGap;
    }
  }

  // Place root-owned local modals (e.g. Add List) cleanly to the LEFT of Root in Row 0
  const primaryRootId = primaryRootIds[0];
  const rootNode = primaryRootId ? nodeMap.get(primaryRootId) : null;
  const rootLocalModals = [];
  const deeperLocalModals = [];
  for (const [mid, owner] of localModalOwnerBySite.entries()) {
    if (owner === primaryRootId && maxPrimaryDepth >= 1) {
      rootLocalModals.push(mid);
    } else {
      deeperLocalModals.push({ mid, owner });
    }
  }

  if (rootNode && rootLocalModals.length > 0) {
    let leftCursorX = rootNode.x - 168 - phoneW;
    for (const mid of rootLocalModals) {
      const site = siteById.get(mid);
      const alert = isAlertScreen(site, scenarioEdges);
      const mNode = makeNode({
        site,
        x: leftCursorX,
        y: rootNode.y,
        phoneW,
        phoneH,
        headerH,
        states: statesBySite.get(mid),
        canonicalStates: canonicalStatesBySite.get(mid),
        role: "local_modal",
        isAlert: alert,
        tier: 0,
      });
      nodeMap.set(mid, mNode);

      const pair = pairItems.find(
        (it) => it.primary.sourceScreenSiteId === primaryRootId && it.primary.targetScreenSiteId === mid
      );
      if (pair) {
        handledPairs.add(`${primaryRootId}->${mid}`);
        const x1 = rootNode.bezelX;
        const y1 = rootNode.bezelY + phoneH * 0.48;
        const x2 = mNode.bezelX + phoneW + 10;
        const y2 = mNode.bezelY + phoneH * 0.48;
        routedEdges.push({
          edge: pair.primary,
          groupedEdges: pair.group,
          cleanLabel: formatCleanEdgeLabel(pair.primary.humanLabel),
          extraCount: pair.extraTriggerCount,
          tier: "local_modal",
          isReturn: false,
          isUnverified: pair.primary.verificationSource === "static_ast_only",
          x1,
          y1,
          x2,
          y2,
          pathD: buildRoundedOrthogonalPath([{ x: x1, y: y1 }, { x: x2, y: y2 }], 16),
          labelX: (x1 + x2) * 0.5,
          labelY: y1,
          showPill: pair.primary.verificationSource !== "static_ast_only",
        });
      }
      leftCursorX -= phoneW + 64;
    }
  }

  // Place System States (Loading / Load Error) in a calm dashed bay to the RIGHT of Root in Row 0
  if (rootNode && systemStateIds.length > 0) {
    const sysGap = 56;
    let sysX = rootNode.x + phoneW + 176;
    const sysNodes = [];
    for (const sid of systemStateIds) {
      const site = siteById.get(sid);
      const sNode = makeNode({
        site,
        x: sysX,
        y: rootNode.y,
        phoneW,
        phoneH,
        headerH,
        states: statesBySite.get(sid),
        canonicalStates: canonicalStatesBySite.get(sid),
        role: "system_state",
        isAlert: false,
        tier: 0,
      });
      nodeMap.set(sid, sNode);
      sysNodes.push(sNode);
      sysX += phoneW + sysGap;
    }

    const sysZone = createZoneFrame("zone-system", "System States", "Loading & recovery", sysNodes, "system");
    if (sysZone) zones.push(sysZone);

    // One clean subtle dashed connector from Root to the first system state
    const firstSys = sysNodes[0];
    const sysEdge =
      pairItems.find(
        (it) => it.primary.sourceScreenSiteId === primaryRootId && ctx.systemStateSet.has(it.primary.targetScreenSiteId)
      ) ||
      pairItems.find(
        (it) => ctx.systemStateSet.has(it.primary.sourceScreenSiteId) && it.primary.targetScreenSiteId === primaryRootId
      );
    if (sysEdge && firstSys) {
      handledPairs.add(`${sysEdge.primary.sourceScreenSiteId}->${sysEdge.primary.targetScreenSiteId}`);
      const x1 = rootNode.bezelX + phoneW;
      const y1 = rootNode.bezelY + phoneH * 0.48;
      const x2 = (sysZone ? sysZone.x : firstSys.bezelX) - 10;
      const y2 = firstSys.bezelY + phoneH * 0.48;
      routedEdges.push({
        edge: sysEdge.primary,
        groupedEdges: sysEdge.group,
        cleanLabel: "System States",
        extraCount: 0,
        tier: "system",
        isReturn: true,
        isUnverified: false,
        x1,
        y1,
        x2,
        y2,
        pathD: buildRoundedOrthogonalPath([{ x: x1, y: y1 }, { x: x2, y: y2 }], 14),
        labelX: (x1 + x2) * 0.5,
        labelY: y1,
        showPill: false,
      });
    }
  }

  // Route primary navigation tree edges via crisp orthogonal Trunk Buses (parent -> children)
  const primaryChildrenByParent = new Map();
  for (const [childSid, parentSid] of ctx.primaryParentBySite.entries()) {
    const pair = pairItems.find(
      (it) => it.primary.sourceScreenSiteId === parentSid && it.primary.targetScreenSiteId === childSid
    );
    if (!pair) continue;
    const dstNode = nodeMap.get(childSid);
    if (!dstNode) continue;
    if (!primaryChildrenByParent.has(parentSid)) primaryChildrenByParent.set(parentSid, []);
    primaryChildrenByParent.get(parentSid).push({ ...pair, dstNode });
    handledPairs.add(`${parentSid}->${childSid}`);
  }
  for (const [parentSid, children] of primaryChildrenByParent.entries()) {
    const parentNode = nodeMap.get(parentSid);
    if (!parentNode) continue;
    routedEdges.push(...routeOrthogonalTrunkEdges(parentNode, children, "primary"));
  }

  // Row (maxPrimaryDepth + 1): Local Modals directly under their owners + Shared Sheets & Alerts zone
  const modalRowY = row0Y + (maxPrimaryDepth + 1) * (nodeH + tierVertGap);
  const placedLocalInModalRow = [];

  // Group deeper local modals by owner so multiple modals under one parent fan cleanly
  const localByOwner = new Map();
  for (const { mid, owner } of deeperLocalModals) {
    if (!localByOwner.has(owner)) localByOwner.set(owner, []);
    localByOwner.get(owner).push(mid);
  }
  const sortedOwners = Array.from(localByOwner.keys()).sort(
    (a, b) => (nodeMap.get(a)?.x ?? 0) - (nodeMap.get(b)?.x ?? 0)
  );

  let lastLocalRight = -Infinity;
  for (const ownerSid of sortedOwners) {
    const ownerNode = nodeMap.get(ownerSid);
    if (!ownerNode) continue;
    const mids = localByOwner.get(ownerSid);
    const localGap = 56;
    const groupW = mids.length * phoneW + (mids.length - 1) * localGap;
    let mx = Math.max(lastLocalRight + 76, ownerNode.x + phoneW * 0.5 - groupW * 0.5);
    const trunkItems = [];

    for (const mid of mids) {
      const site = siteById.get(mid);
      const alert = isAlertScreen(site, scenarioEdges);
      const mNode = makeNode({
        site,
        x: mx,
        y: modalRowY,
        phoneW,
        phoneH,
        headerH,
        states: statesBySite.get(mid),
        canonicalStates: canonicalStatesBySite.get(mid),
        role: "local_modal",
        isAlert: alert,
        tier: maxPrimaryDepth + 1,
      });
      nodeMap.set(mid, mNode);
      placedLocalInModalRow.push(mNode);
      lastLocalRight = mx + phoneW;

      const pair = pairItems.find(
        (it) => it.primary.sourceScreenSiteId === ownerSid && it.primary.targetScreenSiteId === mid
      );
      if (pair) {
        handledPairs.add(`${ownerSid}->${mid}`);
        trunkItems.push({ ...pair, dstNode: mNode });
      }
      mx += phoneW + localGap;
    }
    if (trunkItems.length > 0) {
      routedEdges.push(...routeOrthogonalTrunkEdges(ownerNode, trunkItems, "local_modal"));
    }
  }

  // Place Shared Sheets & Alerts zone cleanly:
  // Prefer fitting in the SAME modal row alongside local modals if there is clean contiguous room;
  // otherwise center cleanly in the row below.
  let bottomRowY = modalRowY;
  if (sharedModalIds.length > 0) {
    const sharedGap = 64;
    const sharedW = sharedModalIds.length * phoneW + (sharedModalIds.length - 1) * sharedGap;
    const zoneMargin = 140;

    let sharedStartX = canvasCenterX - sharedW * 0.5;
    let sharedY = modalRowY;

    if (placedLocalInModalRow.length > 0) {
      const minLocalX = Math.min(...placedLocalInModalRow.map((n) => n.x));
      const maxLocalRight = Math.max(...placedLocalInModalRow.map((n) => n.x + n.width));
      const primaryLeft = Math.min(...Array.from(nodeMap.values()).filter((n) => n.tier === maxPrimaryDepth).map((n) => n.x));
      const primaryRight = Math.max(...Array.from(nodeMap.values()).filter((n) => n.tier === maxPrimaryDepth).map((n) => n.x + n.width));

      if (minLocalX - primaryLeft >= sharedW + zoneMargin) {
        // Fits cleanly on the left side of the modal row (e.g. Reminders: 3 shared modals on left, Confirm Clear under Completed!)
        sharedStartX = primaryLeft + (minLocalX - zoneMargin - primaryLeft - sharedW) * 0.5;
        sharedStartX = Math.max(primaryLeft, sharedStartX);
        sharedY = modalRowY;
      } else if (primaryRight - maxLocalRight >= sharedW + zoneMargin) {
        sharedStartX = maxLocalRight + zoneMargin;
        sharedY = modalRowY;
      } else {
        // Place centered on its own calm row beneath
        sharedStartX = canvasCenterX - sharedW * 0.5;
        sharedY = modalRowY + nodeH + tierVertGap + 24;
        bottomRowY = sharedY;
      }
    }

    const sharedNodes = [];
    let sx = sharedStartX;
    for (const sid of sharedModalIds) {
      const site = siteById.get(sid);
      const alert = isAlertScreen(site, scenarioEdges);
      const sNode = makeNode({
        site,
        x: sx,
        y: sharedY,
        phoneW,
        phoneH,
        headerH,
        states: statesBySite.get(sid),
        canonicalStates: canonicalStatesBySite.get(sid),
        role: "shared_modal",
        isAlert: alert,
        sharedCallerCount: callerCountByModal.get(sid) || 0,
        tier: maxPrimaryDepth + 1,
      });
      nodeMap.set(sid, sNode);
      sharedNodes.push(sNode);
      sx += phoneW + sharedGap;
    }

    const sharedZone = createZoneFrame(
      "zone-shared-modals",
      "Shared Sheets & Alerts",
      "Reachable from multiple screens",
      sharedNodes,
      "shared"
    );
    if (sharedZone) zones.push(sharedZone);
  }

  // Optional unmounted screens row at bottom
  if (unmountedIds.length > 0) {
    const unmountedY = bottomRowY + nodeH + tierVertGap;
    let ux = startX;
    for (const sid of unmountedIds) {
      const site = siteById.get(sid);
      nodeMap.set(
        sid,
        makeNode({
          site,
          x: ux,
          y: unmountedY,
          phoneW,
          phoneH: 420,
          headerH,
          states: [],
          canonicalStates: [],
          role: "unmounted",
          isAlert: false,
          tier: maxPrimaryDepth + 2,
        })
      );
      ux += phoneW + 76;
    }
    columnHeaders.push({ x: startX, y: unmountedY - 34, title: "Declared in Source · Unmounted" });
  }

  // Route ALL remaining real edges (shared modal fan-ins & cross-links) as smooth progressive-disclosure curves
  appendSecondaryEdges(pairItems, handledPairs, nodeMap, routedEdges);

  return finalizeLayoutResult(nodeMap, nodeMap, routedEdges, columnHeaders, null, zones);
}

// ---------------------------------------------------------------------------
// 2. HORIZONTAL PRIMARY SPINE + HANGING MODALS (Deep Chain apps like SyncUps)
// ---------------------------------------------------------------------------
function computeHorizontalSpineLayout(ctx) {
  const {
    siteById,
    statesBySite,
    canonicalStatesBySite,
    pairItems,
    scenarioEdges,
    primaryRootIds,
    primaryNavIds,
    depthByPrimary,
    primaryParentBySite,
    systemStateIds,
    sharedModalIds,
    localModalOwnerBySite,
    callerCountByModal,
    unmountedIds,
    phoneW,
    phoneH,
    headerH,
    nodeH,
  } = ctx;

  const nodeMap = new Map();
  const zones = [];
  const columnHeaders = [];
  const routedEdges = [];
  const handledPairs = new Set();

  const modalGap = 52;
  const clusterGap = 104;
  const primaryGap = 216;
  const rowGap = 188;
  const startX = 96;
  const row0Y = 112;
  const row1Y = row0Y + nodeH + rowGap;

  // Group local modals by primary owner
  const localByOwner = new Map();
  for (const [mid, owner] of localModalOwnerBySite.entries()) {
    if (!localByOwner.has(owner)) localByOwner.set(owner, []);
    localByOwner.get(owner).push(mid);
  }

  // Order primary screens along Row 0 in clean DFS reading order (leaves before deep branches so parent->leaf is short)
  const childrenByPrimary = new Map();
  for (const [child, parent] of primaryParentBySite.entries()) {
    if (!childrenByPrimary.has(parent)) childrenByPrimary.set(parent, []);
    childrenByPrimary.get(parent).push(child);
  }
  const subtreeWeight = (sid) => {
    const kids = childrenByPrimary.get(sid) || [];
    const mods = (localByOwner.get(sid) || []).length;
    return 1 + mods + kids.reduce((acc, k) => acc + subtreeWeight(k), 0);
  };
  for (const kids of childrenByPrimary.values()) {
    kids.sort((a, b) => subtreeWeight(a) - subtreeWeight(b));
  }

  const orderedPrimary = [];
  const visitedPrimary = new Set();
  const dfsVisit = (sid) => {
    if (visitedPrimary.has(sid)) return;
    visitedPrimary.add(sid);
    orderedPrimary.push(sid);
    for (const k of childrenByPrimary.get(sid) || []) {
      dfsVisit(k);
    }
  };
  for (const rid of primaryRootIds) dfsVisit(rid);
  for (const sid of primaryNavIds) dfsVisit(sid);

  const primaryRootId = primaryRootIds[0];

  // Lay out each primary screen's Row 1 hanging cluster and align the primary screen cleanly above it
  let row1CursorX = startX;
  let lastRow0Right = startX - primaryGap;
  const sysNodes = [];

  for (let i = 0; i < orderedPrimary.length; i++) {
    const sid = orderedPrimary[i];
    const site = siteById.get(sid);
    const localModals = localByOwner.get(sid) || [];
    const hasSysStates = sid === primaryRootId && systemStateIds.length > 0;

    // Sort local modals: Sheets first, then Alerts
    const sortedModals = [...localModals].sort((a, b) => {
      const aAlert = isAlertScreen(siteById.get(a), scenarioEdges) ? 1 : 0;
      const bAlert = isAlertScreen(siteById.get(b), scenarioEdges) ? 1 : 0;
      return aAlert - bAlert;
    });

    const bottomItems = [];
    if (hasSysStates) {
      for (const sysId of systemStateIds) {
        bottomItems.push({ sid: sysId, kind: "system" });
      }
    }
    for (const mid of sortedModals) {
      bottomItems.push({ sid: mid, kind: "modal" });
    }

    let primaryX;
    if (bottomItems.length === 0) {
      // Leaf primary screen with no modals beneath (e.g. Transcript): tuck cleanly right next to previous Row 0 node
      primaryX = lastRow0Right + primaryGap;
    } else {
      // Place bottom items in Row 1 starting at row1CursorX (leaving room if Row 0 already advanced past it)
      const sysExtraGap = hasSysStates && sortedModals.length > 0 ? 52 : 0;
      const blockW =
        bottomItems.length * phoneW + (bottomItems.length - 1) * modalGap + sysExtraGap;
      const blockStart = Math.max(row1CursorX, lastRow0Right + primaryGap - blockW * 0.5 + phoneW * 0.5);

      let bx = blockStart;
      let modalMinX = Infinity;
      let modalMaxX = -Infinity;
      for (let b = 0; b < bottomItems.length; b++) {
        const item = bottomItems[b];
        if (b > 0 && bottomItems[b - 1].kind === "system" && item.kind === "modal") {
          bx += sysExtraGap;
        }
        const bSite = siteById.get(item.sid);
        const alert = item.kind === "modal" && isAlertScreen(bSite, scenarioEdges);
        const bNode = makeNode({
          site: bSite,
          x: bx,
          y: row1Y,
          phoneW,
          phoneH,
          headerH,
          states: statesBySite.get(item.sid),
          canonicalStates: canonicalStatesBySite.get(item.sid),
          role: item.kind === "system" ? "system_state" : "local_modal",
          isAlert: alert,
          tier: 1,
        });
        nodeMap.set(item.sid, bNode);
        if (item.kind === "system") {
          sysNodes.push(bNode);
        } else {
          modalMinX = Math.min(modalMinX, bx);
          modalMaxX = Math.max(modalMaxX, bx + phoneW);
        }
        bx += phoneW + modalGap;
      }
      row1CursorX = bx - modalGap + clusterGap;

      // Center primary screen over its modal cluster (or whole block if system states are included)
      const anchorCenter =
        Number.isFinite(modalMinX) && !hasSysStates
          ? (modalMinX + modalMaxX) * 0.5
          : blockStart + blockW * 0.5;
      primaryX = Math.max(lastRow0Right + primaryGap, anchorCenter - phoneW * 0.5);
    }

    const pNode = makeNode({
      site,
      x: primaryX,
      y: row0Y,
      phoneW,
      phoneH,
      headerH,
      states: statesBySite.get(sid),
      canonicalStates: canonicalStatesBySite.get(sid),
      role: depthByPrimary.get(sid) === 0 ? "root" : "primary",
      isAlert: false,
      column: i,
      tier: 0,
    });
    nodeMap.set(sid, pNode);
    lastRow0Right = primaryX + phoneW;

    // Route vertical trunk bus from this primary node straight down to its local modals
    if (sortedModals.length > 0) {
      const trunkItems = [];
      for (const mid of sortedModals) {
        const pair = pairItems.find(
          (it) => it.primary.sourceScreenSiteId === sid && it.primary.targetScreenSiteId === mid
        );
        if (pair && nodeMap.has(mid)) {
          handledPairs.add(`${sid}->${mid}`);
          trunkItems.push({ ...pair, dstNode: nodeMap.get(mid) });
        }
      }
      if (trunkItems.length > 0) {
        routedEdges.push(...routeOrthogonalTrunkEdges(pNode, trunkItems, "local_modal"));
      }
    }

    // Connect Root to System States zone with one clean subtle dashed drop
    if (hasSysStates && sysNodes.length > 0) {
      const sysZone = createZoneFrame("zone-system", "System States", "Loading & recovery", sysNodes, "system");
      if (sysZone) zones.push(sysZone);

      const sysEdge =
        pairItems.find(
          (it) => it.primary.sourceScreenSiteId === sid && ctx.systemStateSet.has(it.primary.targetScreenSiteId)
        ) ||
        pairItems.find(
          (it) => ctx.systemStateSet.has(it.primary.sourceScreenSiteId) && it.primary.targetScreenSiteId === sid
        );
      if (sysEdge) {
        handledPairs.add(`${sysEdge.primary.sourceScreenSiteId}->${sysEdge.primary.targetScreenSiteId}`);
        const x1 = pNode.bezelX + phoneW * 0.25;
        const y1 = pNode.bezelY + phoneH;
        const targetX = sysZone ? sysZone.x + sysZone.width * 0.5 : sysNodes[0].bezelX + phoneW * 0.5;
        const targetY = (sysZone ? sysZone.y : sysNodes[0].y) - 10;
        const busY = y1 + (targetY - y1) * 0.45;
        routedEdges.push({
          edge: sysEdge.primary,
          groupedEdges: sysEdge.group,
          cleanLabel: "System States",
          extraCount: 0,
          tier: "system",
          isReturn: true,
          isUnverified: false,
          x1,
          y1,
          x2: targetX,
          y2: targetY,
          pathD: buildRoundedOrthogonalPath(
            [
              { x: x1, y: y1 },
              { x: x1, y: busY },
              { x: targetX, y: busY },
              { x: targetX, y: targetY },
            ],
            16
          ),
          labelX: (x1 + targetX) * 0.5,
          labelY: busY,
          showPill: false,
        });
      }
    }
  }

  // Route Row 0 Primary Navigation Edges (adjacent straight arrows, or clean overhead arch if skipping a leaf)
  let archIdx = 0;
  for (const [childSid, parentSid] of primaryParentBySite.entries()) {
    const srcNode = nodeMap.get(parentSid);
    const dstNode = nodeMap.get(childSid);
    if (!srcNode || !dstNode) continue;
    const pair = pairItems.find(
      (it) => it.primary.sourceScreenSiteId === parentSid && it.primary.targetScreenSiteId === childSid
    );
    if (!pair) continue;
    handledPairs.add(`${parentSid}->${childSid}`);

    const minX = Math.min(srcNode.x, dstNode.x);
    const maxX = Math.max(srcNode.x, dstNode.x);
    const obstacleBetween = orderedPrimary.some((otherSid) => {
      if (otherSid === parentSid || otherSid === childSid) return false;
      const o = nodeMap.get(otherSid);
      return o && o.x > minX + 10 && o.x < maxX - 10;
    });

    if (!obstacleBetween) {
      const goingRight = dstNode.x >= srcNode.x;
      const x1 = goingRight ? srcNode.bezelX + phoneW : srcNode.bezelX;
      const y1 = srcNode.bezelY + phoneH * 0.44;
      const x2 = goingRight ? dstNode.bezelX - 10 : dstNode.bezelX + phoneW + 10;
      const y2 = dstNode.bezelY + phoneH * 0.44;
      routedEdges.push({
        edge: pair.primary,
        groupedEdges: pair.group,
        cleanLabel: formatCleanEdgeLabel(pair.primary.humanLabel),
        extraCount: pair.extraTriggerCount,
        tier: "primary",
        isReturn: false,
        isUnverified: pair.primary.verificationSource === "static_ast_only",
        x1,
        y1,
        x2,
        y2,
        pathD: buildRoundedOrthogonalPath([{ x: x1, y: y1 }, { x: x2, y: y2 }], 16),
        labelX: (x1 + x2) * 0.5,
        labelY: y1,
        showPill: pair.primary.verificationSource !== "static_ast_only",
      });
    } else {
      const x1 = srcNode.bezelX + phoneW * 0.5;
      const y1 = srcNode.y - 6;
      const x2 = dstNode.bezelX + phoneW * 0.5;
      const y2 = dstNode.y - 10;
      const archY = row0Y - 64 - archIdx * 42;
      archIdx++;
      routedEdges.push({
        edge: pair.primary,
        groupedEdges: pair.group,
        cleanLabel: formatCleanEdgeLabel(pair.primary.humanLabel),
        extraCount: pair.extraTriggerCount,
        tier: "primary",
        isReturn: false,
        isUnverified: pair.primary.verificationSource === "static_ast_only",
        x1,
        y1,
        x2,
        y2,
        pathD: buildRoundedOrthogonalPath(
          [
            { x: x1, y: y1 },
            { x: x1, y: archY },
            { x: x2, y: archY },
            { x: x2, y: y2 },
          ],
          18
        ),
        labelX: (x1 + x2) * 0.5,
        labelY: archY,
        showPill: pair.primary.verificationSource !== "static_ast_only",
      });
    }
  }

  // Optional Shared Modals zone in Row 2 if any exist
  let bottomY = row1Y;
  if (sharedModalIds.length > 0) {
    const sharedY = row1Y + nodeH + rowGap;
    bottomY = sharedY;
    const sharedGap = 64;
    const sharedW = sharedModalIds.length * phoneW + (sharedModalIds.length - 1) * sharedGap;
    const totalW = Math.max(lastRow0Right, row1CursorX - clusterGap) - startX;
    let sx = startX + Math.max(0, (totalW - sharedW) * 0.5);
    const sharedNodes = [];
    for (const sid of sharedModalIds) {
      const site = siteById.get(sid);
      const alert = isAlertScreen(site, scenarioEdges);
      const sNode = makeNode({
        site,
        x: sx,
        y: sharedY,
        phoneW,
        phoneH,
        headerH,
        states: statesBySite.get(sid),
        canonicalStates: canonicalStatesBySite.get(sid),
        role: "shared_modal",
        isAlert: alert,
        sharedCallerCount: callerCountByModal.get(sid) || 0,
        tier: 2,
      });
      nodeMap.set(sid, sNode);
      sharedNodes.push(sNode);
      sx += phoneW + sharedGap;
    }
    const sharedZone = createZoneFrame(
      "zone-shared-modals",
      "Shared Sheets & Alerts",
      "Reachable from multiple screens",
      sharedNodes,
      "shared"
    );
    if (sharedZone) zones.push(sharedZone);
  }

  if (unmountedIds.length > 0) {
    const unmountedY = bottomY + nodeH + rowGap;
    let ux = startX;
    for (const sid of unmountedIds) {
      const site = siteById.get(sid);
      nodeMap.set(
        sid,
        makeNode({
          site,
          x: ux,
          y: unmountedY,
          phoneW,
          phoneH: 420,
          headerH,
          states: [],
          canonicalStates: [],
          role: "unmounted",
          isAlert: false,
          tier: 3,
        })
      );
      ux += phoneW + 76;
    }
    columnHeaders.push({ x: startX, y: unmountedY - 34, title: "Declared in Source · Unmounted" });
  }

  // Route ALL remaining secondary edges (e.g. List -> Edit Sync Up, Load Error -> New Sync Up)
  appendSecondaryEdges(pairItems, handledPairs, nodeMap, routedEdges);

  return finalizeLayoutResult(nodeMap, nodeMap, routedEdges, columnHeaders, null, zones);
}

// ---------------------------------------------------------------------------
// 3. TABVIEW HIERARCHY TREE (Multi-Tab apps)
// ---------------------------------------------------------------------------
function computeTabHierarchyTree({
  graph,
  includedSiteIds,
  rootTabSites,
  siteById,
  statesBySite,
  canonicalStatesBySite,
  pairItems,
  scenarioEdges,
  phoneW,
  phoneH,
  headerH,
  nodeH,
}) {
  const nodeMap = new Map();
  const columnHeaders = [];
  const zones = [];
  const routedEdges = [];
  const handledPairs = new Set();

  const horizGap = 96;
  const tierVertGap = 192;
  const startX = 96;
  const row0Y = 212;

  let cursorX = startX;
  for (let i = 0; i < rootTabSites.length; i++) {
    const sid = rootTabSites[i];
    const site = siteById.get(sid);
    nodeMap.set(
      sid,
      makeNode({
        site,
        x: cursorX,
        y: row0Y,
        phoneW,
        phoneH,
        headerH,
        states: statesBySite.get(sid),
        canonicalStates: canonicalStatesBySite.get(sid),
        role: "root",
        isAlert: false,
        column: i,
        tier: 0,
      })
    );
    cursorX += phoneW + horizGap;
  }

  const firstTab = nodeMap.get(rootTabSites[0]);
  const lastTab = nodeMap.get(rootTabSites[rootTabSites.length - 1]);
  const rootSpineCenterX = (firstTab.x + lastTab.x + phoneW) * 0.5;
  const tabSpine = {
    rootLabel: `${graph.appDisplayName || "App"} · TabView`,
    rootX: rootSpineCenterX,
    rootY: 108,
    busY: 156,
    dropBottomY: row0Y - 12,
    tabCentersX: rootTabSites.map((sid) => nodeMap.get(sid).x + phoneW * 0.5),
  };

  const tierBySite = new Map(rootTabSites.map((sid) => [sid, 0]));
  const parentBySite = new Map();
  const bfs = [...rootTabSites];
  while (bfs.length > 0) {
    const cur = bfs.shift();
    const curTier = tierBySite.get(cur) || 0;
    for (const item of pairItems) {
      if (item.primary.sourceScreenSiteId !== cur) continue;
      const dst = item.primary.targetScreenSiteId;
      if (siteById.get(dst)?.presentationKind === "static_unreached") continue;
      if (!tierBySite.has(dst)) {
        tierBySite.set(dst, curTier + 1);
        parentBySite.set(dst, cur);
        bfs.push(dst);
      }
    }
  }

  const nonRootMounted = includedSiteIds.filter((sid) => {
    const s = siteById.get(sid);
    return s && s.presentationKind !== "root_tab" && s.presentationKind !== "static_unreached";
  });
  for (const sid of nonRootMounted) {
    if (!tierBySite.has(sid)) tierBySite.set(sid, 1);
  }

  const maxMountedTier = Math.max(0, ...Array.from(tierBySite.values()));
  const sitesByTier = Array.from({ length: maxMountedTier + 1 }, () => []);
  for (const sid of nonRootMounted) {
    sitesByTier[tierBySite.get(sid) || 1].push(sid);
  }

  for (let t = 1; t <= maxMountedTier; t++) {
    const tierSites = sitesByTier[t];
    if (tierSites.length === 0) continue;
    const rowY = row0Y + t * (nodeH + tierVertGap);

    const specs = tierSites.map((sid, idx) => {
      const callerCenters = [];
      for (const item of pairItems) {
        if (item.primary.targetScreenSiteId === sid && nodeMap.has(item.primary.sourceScreenSiteId)) {
          const callerNode = nodeMap.get(item.primary.sourceScreenSiteId);
          if (callerNode.tier < t) {
            callerCenters.push(callerNode.x + callerNode.width * 0.5);
          }
        }
      }
      const idealCenterX =
        callerCenters.length > 0
          ? callerCenters.reduce((a, b) => a + b, 0) / callerCenters.length
          : startX + idx * (phoneW + 120) + phoneW * 0.5;
      return { sid, idealCenterX };
    });

    specs.sort((a, b) => a.idealCenterX - b.idealCenterX);
    const placedXs = [];
    for (let i = 0; i < specs.length; i++) {
      const desiredX = specs[i].idealCenterX - phoneW * 0.5;
      const minX = i === 0 ? startX : placedXs[i - 1] + phoneW + 108;
      placedXs.push(Math.max(minX, desiredX));
    }

    specs.forEach((spec, i) => {
      const site = siteById.get(spec.sid);
      const alert = isAlertScreen(site, scenarioEdges);
      const callers = new Set(
        pairItems.filter((it) => it.primary.targetScreenSiteId === spec.sid).map((it) => it.primary.sourceScreenSiteId)
      );
      nodeMap.set(
        spec.sid,
        makeNode({
          site,
          x: placedXs[i],
          y: rowY,
          phoneW,
          phoneH,
          headerH,
          states: statesBySite.get(spec.sid),
          canonicalStates: canonicalStatesBySite.get(spec.sid),
          role: callers.size >= 3 ? "shared_modal" : site?.presentationKind === "modal_sheet" ? "local_modal" : "primary",
          isAlert: alert,
          sharedCallerCount: callers.size >= 3 ? callers.size : 0,
          column: i,
          tier: t,
        })
      );
    });
  }

  // Primary downward tree edges grouped by parent
  const childrenByParent = new Map();
  for (const [childSid, parentSid] of parentBySite.entries()) {
    const pair = pairItems.find(
      (it) => it.primary.sourceScreenSiteId === parentSid && it.primary.targetScreenSiteId === childSid
    );
    if (!pair || !nodeMap.has(childSid)) continue;
    handledPairs.add(`${parentSid}->${childSid}`);
    if (!childrenByParent.has(parentSid)) childrenByParent.set(parentSid, []);
    childrenByParent.get(parentSid).push({ ...pair, dstNode: nodeMap.get(childSid) });
  }
  for (const [parentSid, children] of childrenByParent.entries()) {
    const pNode = nodeMap.get(parentSid);
    if (!pNode) continue;
    routedEdges.push(...routeOrthogonalTrunkEdges(pNode, children, "primary"));
  }

  // Optional unmounted row
  const unmountedSites = includedSiteIds.filter(
    (sid) => siteById.get(sid)?.presentationKind === "static_unreached"
  );
  if (unmountedSites.length > 0) {
    const unmountedY = row0Y + (maxMountedTier + 1) * (nodeH + tierVertGap);
    let ux = startX;
    for (const sid of unmountedSites) {
      nodeMap.set(
        sid,
        makeNode({
          site: siteById.get(sid),
          x: ux,
          y: unmountedY,
          phoneW,
          phoneH: 420,
          headerH,
          states: [],
          canonicalStates: [],
          role: "unmounted",
          isAlert: false,
          tier: maxMountedTier + 1,
        })
      );
      ux += phoneW + 76;
    }
    columnHeaders.push({ x: startX, y: unmountedY - 34, title: "Declared in Source · Unmounted" });
  }

  // Remaining non-tab-switch edges as secondary hover-illuminated curves
  const nonTabItems = pairItems.filter((it) => {
    const s = nodeMap.get(it.primary.sourceScreenSiteId);
    const d = nodeMap.get(it.primary.targetScreenSiteId);
    return !(s && d && s.tier === 0 && d.tier === 0);
  });
  appendSecondaryEdges(nonTabItems, handledPairs, nodeMap, routedEdges);

  return finalizeLayoutResult(nodeMap, nodeMap, routedEdges, columnHeaders, tabSpine, zones);
}

// ---------------------------------------------------------------------------
// 4. SINGLE-SCREEN CANONICAL STRIP
// ---------------------------------------------------------------------------
function computeSingleScreenCanonicalStrip({
  site,
  canonicalStates,
  scenarioEdges,
  phoneW,
  phoneH,
  headerH,
}) {
  const nodeMap = new Map();
  const primaryBySite = new Map();
  const colGap = 156;
  let cursorX = 96;
  const y = 104;

  canonicalStates.forEach((st, idx) => {
    const key = `${site.screenSiteId}::${st.stateId}`;
    const node = makeNode({
      site,
      nodeKey: key,
      x: cursorX,
      y,
      phoneW,
      phoneH,
      headerH,
      states: [st],
      canonicalStates: [st],
      role: idx === 0 ? "root" : "primary",
      isAlert: false,
      isStateNode: true,
      focusedStateId: st.stateId,
      column: idx,
      tier: 0,
    });
    nodeMap.set(key, node);
    if (idx === 0) primaryBySite.set(site.screenSiteId, node);
    cursorX += phoneW + colGap;
  });

  const routedEdges = [];
  for (let i = 0; i < canonicalStates.length - 1; i++) {
    const a = canonicalStates[i];
    const b = canonicalStates[i + 1];
    const nodeA = nodeMap.get(`${site.screenSiteId}::${a.stateId}`);
    const nodeB = nodeMap.get(`${site.screenSiteId}::${b.stateId}`);
    const match =
      scenarioEdges.find((e) => e.sourceStateId === a.stateId && e.targetStateId === b.stateId) ||
      scenarioEdges.find((e) => e.sourceStateId === a.stateId);
    if (!match) continue;
    const x1 = nodeA.bezelX + phoneW;
    const y1 = nodeA.bezelY + phoneH * 0.46;
    const x2 = nodeB.bezelX - 10;
    const y2 = nodeB.bezelY + phoneH * 0.46;
    routedEdges.push({
      edge: match,
      groupedEdges: [match],
      cleanLabel: formatCleanEdgeLabel(match.humanLabel),
      extraCount: 0,
      tier: "primary",
      isReturn: false,
      isUnverified: false,
      x1,
      y1,
      x2,
      y2,
      pathD: buildRoundedOrthogonalPath([{ x: x1, y: y1 }, { x: x2, y: y2 }], 16),
      labelX: (x1 + x2) * 0.5,
      labelY: y1,
      showPill: true,
    });
  }

  return finalizeLayoutResult(nodeMap, primaryBySite, routedEdges, [], null, []);
}

function appendSecondaryEdges(pairItems, handledPairs, nodeMap, routedEdges) {
  const secondaryByDst = new Map();
  for (const item of pairItems) {
    const srcId = item.primary.sourceScreenSiteId;
    const dstId = item.primary.targetScreenSiteId;
    if (handledPairs.has(`${srcId}->${dstId}`)) continue;
    const srcNode = nodeMap.get(srcId);
    const dstNode = nodeMap.get(dstId);
    if (!srcNode || !dstNode) continue;
    // Skip reverse REPLACE cycle edges back from system states when root->system is already drawn
    if (srcNode.role === "system_state" && dstNode.role === "root") continue;
    if (!secondaryByDst.has(dstId)) secondaryByDst.set(dstId, []);
    secondaryByDst.get(dstId).push({ item, srcNode, dstNode });
  }

  for (const [, list] of secondaryByDst.entries()) {
    list.sort((a, b) => a.srcNode.x - b.srcNode.x || a.srcNode.y - b.srcNode.y);
    list.forEach((entry, idx) => {
      routedEdges.push(routeSecondaryCurveEdge(entry.item, entry.srcNode, entry.dstNode, idx, list.length));
    });
  }
}

function finalizeLayoutResult(nodeMap, nodeBySiteMap, routedEdges, columnHeaders, tabSpine, zones = []) {
  // De-collide primary / local visible pills only (secondary pills only show for a single focused screen)
  const visiblePills = routedEdges.filter((r) => r.showPill && r.tier !== "secondary");
  visiblePills.sort((a, b) => a.labelY - b.labelY || a.labelX - b.labelX);
  for (let i = 0; i < visiblePills.length; i++) {
    for (let j = 0; j < i; j++) {
      if (Math.abs(visiblePills[i].labelX - visiblePills[j].labelX) < 168) {
        if (Math.abs(visiblePills[i].labelY - visiblePills[j].labelY) < 36) {
          visiblePills[i].labelY = visiblePills[j].labelY + 36;
        }
      }
    }
  }

  let minX = Infinity,
    minY = Infinity,
    maxX = -Infinity,
    maxY = -Infinity;
  for (const node of nodeMap.values()) {
    minX = Math.min(minX, node.x - 40);
    minY = Math.min(minY, node.y - 44);
    maxX = Math.max(maxX, node.x + node.width + 40);
    maxY = Math.max(maxY, node.y + node.height + 44);
  }
  for (const zone of zones) {
    minX = Math.min(minX, zone.x - 24);
    minY = Math.min(minY, zone.y - 24);
    maxX = Math.max(maxX, zone.x + zone.width + 24);
    maxY = Math.max(maxY, zone.y + zone.height + 24);
  }
  if (tabSpine) {
    minY = Math.min(minY, tabSpine.rootY - 28);
  }
  for (const pill of visiblePills) {
    minX = Math.min(minX, pill.labelX - 96);
    maxX = Math.max(maxX, pill.labelX + 96);
    minY = Math.min(minY, pill.labelY - 30);
    maxY = Math.max(maxY, pill.labelY + 30);
  }
  if (!Number.isFinite(minX)) {
    minX = 0;
    minY = 0;
    maxX = 800;
    maxY = 600;
  }

  const secondaryEdgeCount = routedEdges.filter((e) => e.tier === "secondary").length;

  return {
    nodes: Array.from(nodeMap.values()),
    nodeByKey: nodeMap,
    nodeBySite: nodeBySiteMap,
    edges: routedEdges,
    secondaryEdgeCount,
    zones,
    columnHeaders,
    tabSpine,
    bounds: {
      minX,
      minY,
      maxX,
      maxY,
      width: maxX - minX,
      height: maxY - minY,
    },
  };
}
