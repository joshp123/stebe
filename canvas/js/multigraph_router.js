// Architectural App-Tree layout and obstacle-free orthogonal connector router.
//
// Design invariants:
//   1. One SwiftUI screen struct = one clean iPhone card on the tree (no duplicate micro-state phone towers).
//   2. Root TabView apps display a top TabView root bus feeding Tier 0 tabs, with presented sheets and
//      pushed detail screens aligned beneath their caller tabs by barycenter.
//   3. Navigation-stack apps and focused flows lay out left-to-right as a balanced layered DAG with
//      parents vertically centered against their children.
//   4. All connectors route orthogonally with smooth rounded 90-degree corners through dedicated
//      interval-colored gutter tracks so lines never cross through or behind phone frames.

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

export function formatCleanEdgeLabel(rawLabel) {
  if (!rawLabel) return "Open";
  let cleaned = String(rawLabel)
    .replace(/^[⋯↓←→•\s]+/, "")
    .replace(/\s+/g, " ")
    .trim();

  // Collapse multi-field accessibility dumps (leading quantities or comma-joined card subtitles)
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

export function buildRoundedOrthogonalPath(points, cornerRadius = 16) {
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

function assignNonOverlappingTracks(intervals, pad = 28) {
  // Each item has { min, max }. Returns track index (0..K-1) and totalTracks K.
  const indexed = intervals.map((iv, idx) => ({
    idx,
    min: Math.min(iv.min, iv.max) - pad,
    max: Math.max(iv.min, iv.max) + pad,
  }));
  indexed.sort((a, b) => a.min - b.min || a.max - b.max);

  const trackEnds = [];
  const assigned = new Array(intervals.length).fill(0);

  for (const item of indexed) {
    let placedTrack = -1;
    for (let t = 0; t < trackEnds.length; t++) {
      if (item.min >= trackEnds[t]) {
        placedTrack = t;
        trackEnds[t] = item.max;
        break;
      }
    }
    if (placedTrack === -1) {
      placedTrack = trackEnds.length;
      trackEnds.push(item.max);
    }
    assigned[item.idx] = placedTrack;
  }

  return {
    tracks: assigned,
    totalTracks: Math.max(1, trackEnds.length),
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
  const headerH = 44;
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

  // Single-screen apps (only 1 mounted screen struct with multiple distinct modes) fan out up to 4 canonical modes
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
        nodeH,
      });
    }
  }

  if (!activeFlow && rootTabSites.length >= 2) {
    return computeTabHierarchyTree({
      graph,
      includedSiteIds,
      rootTabSites,
      siteById,
      statesBySite,
      canonicalStatesBySite,
      scenarioEdges,
      activeStateBySite,
      phoneW,
      phoneH,
      headerH,
      nodeH,
    });
  }

  return computeLayeredScreenFlowTree({
    activeFlow,
    includedSiteIds,
    rootTabSites,
    regionRankBySite,
    siteById,
    statesBySite,
    canonicalStatesBySite,
    scenarioEdges,
    activeStateBySite,
    phoneW,
    phoneH,
    headerH,
    nodeH,
  });
}

// Picks one clean representative edge per (sourceScreenSiteId -> targetScreenSiteId) pair,
// preferring transitions originating from the source screen's currently active state.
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
      return raw.length >= 3 && raw.length <= 28 && !/^\d+([.,]\d+)?\s*(g|kg|ml|tbsp|tsp)$/i.test(raw);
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

function computeTabHierarchyTree({
  graph,
  includedSiteIds,
  rootTabSites,
  siteById,
  statesBySite,
  canonicalStatesBySite,
  scenarioEdges,
  activeStateBySite,
  phoneW,
  phoneH,
  headerH,
  nodeH,
}) {
  const nodeLayoutBySite = new Map();
  const columnHeaders = [];

  const horizGap = 108;
  const tierVertGap = 212;
  const startX = 96;
  const row0Y = 152;

  let cursorX = startX;
  for (const sid of rootTabSites) {
    nodeLayoutBySite.set(sid, {
      nodeKey: sid,
      screenSiteId: sid,
      site: siteById.get(sid),
      column: 0,
      tier: 0,
      x: cursorX,
      y: row0Y,
      width: phoneW,
      height: nodeH,
      bezelX: cursorX,
      bezelY: row0Y + headerH,
      phoneW,
      phoneH,
      states: statesBySite.get(sid) || [],
      canonicalStates: canonicalStatesBySite.get(sid) || [],
      isStateNode: false,
    });
    cursorX += phoneW + horizGap;
  }

  // Root TabView architectural spine connecting all Tier 0 tabs cleanly from a single root
  const firstTab = nodeLayoutBySite.get(rootTabSites[0]);
  const lastTab = nodeLayoutBySite.get(rootTabSites[rootTabSites.length - 1]);
  const rootSpineCenterX = (firstTab.x + lastTab.x + phoneW) * 0.5;
  const tabSpine = {
    rootLabel: `${graph.appDisplayName || "App"} · TabView`,
    rootX: rootSpineCenterX,
    rootY: 48,
    busY: 96,
    dropBottomY: row0Y - 12,
    tabCentersX: rootTabSites.map((sid) => nodeLayoutBySite.get(sid).x + phoneW * 0.5),
  };

  const pairItems = deduplicateScreenPairs(scenarioEdges, activeStateBySite);

  // BFS structural tier assignment from Root Tabs (Tier 0 -> Tier 1 -> Tier 2...)
  const tierBySite = new Map(rootTabSites.map((sid) => [sid, 0]));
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
        bfs.push(dst);
      }
    }
  }

  const nonRootMounted = includedSiteIds.filter((sid) => {
    const s = siteById.get(sid);
    return s && s.presentationKind !== "root_tab" && s.presentationKind !== "static_unreached";
  });

  for (const sid of nonRootMounted) {
    if (!tierBySite.has(sid)) {
      tierBySite.set(sid, 1);
    }
  }

  const maxMountedTier = Math.max(0, ...Array.from(tierBySite.values()));
  const sitesByTier = Array.from({ length: maxMountedTier + 1 }, () => []);
  for (const sid of nonRootMounted) {
    sitesByTier[tierBySite.get(sid) || 1].push(sid);
  }

  // Place each child tier aligned beneath the barycenter of its callers in higher tiers
  for (let t = 1; t <= maxMountedTier; t++) {
    const tierSites = sitesByTier[t];
    if (tierSites.length === 0) continue;
    const rowY = row0Y + t * (nodeH + tierVertGap);

    const specs = tierSites.map((sid, idx) => {
      const callerCenters = [];
      for (const item of pairItems) {
        if (item.primary.targetScreenSiteId === sid && nodeLayoutBySite.has(item.primary.sourceScreenSiteId)) {
          const callerNode = nodeLayoutBySite.get(item.primary.sourceScreenSiteId);
          if (callerNode.tier < t) {
            callerCenters.push(callerNode.x + callerNode.width * 0.5);
          }
        }
      }
      const idealCenterX =
        callerCenters.length > 0
          ? callerCenters.reduce((a, b) => a + b, 0) / callerCenters.length
          : startX + idx * (phoneW + 148) + phoneW * 0.5;
      return { sid, idealCenterX };
    });

    specs.sort((a, b) => a.idealCenterX - b.idealCenterX);

    const minChildGap = 140;
    const placedXs = [];
    for (let i = 0; i < specs.length; i++) {
      const desiredX = specs[i].idealCenterX - phoneW * 0.5;
      const minX = i === 0 ? startX : placedXs[i - 1] + phoneW + minChildGap;
      placedXs.push(Math.max(minX, desiredX));
    }

    specs.forEach((spec, i) => {
      nodeLayoutBySite.set(spec.sid, {
        nodeKey: spec.sid,
        screenSiteId: spec.sid,
        site: siteById.get(spec.sid),
        column: t,
        tier: t,
        x: placedXs[i],
        y: rowY,
        width: phoneW,
        height: nodeH,
        bezelX: placedXs[i],
        bezelY: rowY + headerH,
        phoneW,
        phoneH,
        states: statesBySite.get(spec.sid) || [],
        canonicalStates: canonicalStatesBySite.get(spec.sid) || [],
        isStateNode: false,
      });
    });
  }

  // Optional bottom row for unmounted static source screens when toggled on
  const unmountedSites = includedSiteIds.filter(
    (sid) => siteById.get(sid)?.presentationKind === "static_unreached"
  );
  if (unmountedSites.length > 0) {
    const unmountedY = row0Y + (maxMountedTier + 1) * (nodeH + tierVertGap);
    let ux = startX;
    for (const sid of unmountedSites) {
      nodeLayoutBySite.set(sid, {
        nodeKey: sid,
        screenSiteId: sid,
        site: siteById.get(sid),
        column: maxMountedTier + 1,
        tier: maxMountedTier + 1,
        x: ux,
        y: unmountedY,
        width: phoneW,
        height: headerH + 420,
        bezelX: ux,
        bezelY: unmountedY + headerH,
        phoneW,
        phoneH: 420,
        states: [],
        canonicalStates: [],
        isStateNode: false,
      });
      ux += phoneW + 84;
    }
    columnHeaders.push({ x: startX, y: unmountedY - 30, title: "Declared in Source · Unmounted" });
  }

  // Filter structural tree edges for "All flows":
  //   - Tier 0 -> Tier 0 cross-tab shortcuts are omitted (Root TabView spine already joins Tier 0 tabs)
  //   - Upward return edges are omitted (keep DAG strictly downward/forward)
  const downwardItems = [];
  const sameTierItems = [];

  for (const item of pairItems) {
    const srcNode = nodeLayoutBySite.get(item.primary.sourceScreenSiteId);
    const dstNode = nodeLayoutBySite.get(item.primary.targetScreenSiteId);
    if (!srcNode || !dstNode) continue;
    if (srcNode.tier === 0 && dstNode.tier === 0) continue;
    if (dstNode.tier > srcNode.tier) {
      downwardItems.push({ ...item, srcNode, dstNode });
    } else if (dstNode.tier === srcNode.tier && srcNode.tier >= 1) {
      sameTierItems.push({ ...item, srcNode, dstNode });
    }
  }

  // Sort outgoing ports per source & incoming ports per target by opposite node's X so ports never cross
  const outDownBySrc = new Map();
  const inDownByDst = new Map();
  for (const dItem of downwardItems) {
    const sId = dItem.srcNode.screenSiteId;
    const tId = dItem.dstNode.screenSiteId;
    if (!outDownBySrc.has(sId)) outDownBySrc.set(sId, []);
    if (!inDownByDst.has(tId)) inDownByDst.set(tId, []);
    outDownBySrc.get(sId).push(dItem);
    inDownByDst.get(tId).push(dItem);
  }
  for (const list of outDownBySrc.values()) {
    list.sort((a, b) => a.dstNode.x - b.dstNode.x);
  }
  for (const list of inDownByDst.values()) {
    list.sort((a, b) => a.srcNode.x - b.srcNode.x);
  }

  const routedEdges = [];

  // Group downward edges by source tier so each inter-tier gutter assigns non-overlapping horizontal tracks
  const downByGutter = new Map();
  for (const dItem of downwardItems) {
    const gKey = dItem.srcNode.tier;
    if (!downByGutter.has(gKey)) downByGutter.set(gKey, []);
    downByGutter.get(gKey).push(dItem);
  }

  for (const [gutterTier, items] of downByGutter.entries()) {
    const coords = items.map((dItem) => {
      const outList = outDownBySrc.get(dItem.srcNode.screenSiteId);
      const outIdx = outList.indexOf(dItem);
      const outOffset = (outIdx - (outList.length - 1) * 0.5) * 32;

      const inList = inDownByDst.get(dItem.dstNode.screenSiteId);
      const inIdx = inList.indexOf(dItem);
      const inOffset = (inIdx - (inList.length - 1) * 0.5) * 44;

      const x1 = dItem.srcNode.bezelX + phoneW * 0.5 + outOffset;
      const y1 = dItem.srcNode.bezelY + dItem.srcNode.phoneH;
      const x2 = dItem.dstNode.bezelX + phoneW * 0.5 + inOffset;
      const y2 = dItem.dstNode.y - 8;
      return { x1, y1, x2, y2 };
    });

    const { tracks, totalTracks } = assignNonOverlappingTracks(
      coords.map((c) => ({ min: c.x1, max: c.x2 })),
      12
    );

    const gutterTop = row0Y + gutterTier * (nodeH + tierVertGap) + nodeH;
    const gutterBottom = gutterTop + tierVertGap - 8;
    const gutterMid = (gutterTop + gutterBottom) * 0.5;

    items.forEach((dItem, idx) => {
      const { x1, y1, x2, y2 } = coords[idx];
      const trackOffset = (tracks[idx] - (totalTracks - 1) * 0.5) * 30;
      const trackY = Math.max(gutterTop + 36, Math.min(gutterBottom - 36, gutterMid + trackOffset));

      // If skipping an intermediate tier, route around any intermediate phone blocking x2
      let waypoints;
      if (dItem.dstNode.tier > dItem.srcNode.tier + 1) {
        const midObstacles = Array.from(nodeLayoutBySite.values()).filter(
          (n) => n.tier > dItem.srcNode.tier && n.tier < dItem.dstNode.tier
        );
        const blocked = midObstacles.find((n) => x2 >= n.x - 28 && x2 <= n.x + n.width + 28);
        if (blocked) {
          const bypassX =
            Math.abs(x2 - (blocked.x - 56)) < Math.abs(x2 - (blocked.x + blocked.width + 56))
              ? blocked.x - 56
              : blocked.x + blocked.width + 56;
          const preTargetY = y2 - 48;
          waypoints = [
            { x: x1, y: y1 },
            { x: x1, y: trackY },
            { x: bypassX, y: trackY },
            { x: bypassX, y: preTargetY },
            { x: x2, y: preTargetY },
            { x: x2, y: y2 },
          ];
        }
      }

      if (!waypoints) {
        waypoints =
          Math.abs(x1 - x2) < 2
            ? [
                { x: x1, y: y1 },
                { x: x2, y: y2 },
              ]
            : [
                { x: x1, y: y1 },
                { x: x1, y: trackY },
                { x: x2, y: trackY },
                { x: x2, y: y2 },
              ];
      }

      const labelX = Math.abs(x1 - x2) < 36 ? (x1 + x2) * 0.5 : (x1 + x2) * 0.5;
      const labelY = Math.abs(x1 - x2) < 36 ? (y1 + y2) * 0.5 : trackY;

      routedEdges.push({
        edge: dItem.primary,
        groupedEdges: dItem.group,
        cleanLabel: formatCleanEdgeLabel(dItem.primary.humanLabel),
        extraCount: dItem.extraTriggerCount,
        isReturn: false,
        isUnverified: dItem.primary.verificationSource === "static_ast_only",
        x1,
        y1,
        x2,
        y2,
        pathD: buildRoundedOrthogonalPath(waypoints, 16),
        labelX,
        labelY,
        showPill: dItem.primary.verificationSource !== "static_ast_only",
      });
    });
  }

  // Route same-tier forward edges (e.g. Recipe Sheet -> Thing Sheet) without crossing intermediate phones
  let underTierOffset = 0;
  for (const sItem of sameTierItems) {
    const { srcNode, dstNode } = sItem;
    const minX = Math.min(srcNode.x + srcNode.width, dstNode.x + dstNode.width);
    const maxX = Math.max(srcNode.x, dstNode.x);
    const obstacleBetween = Array.from(nodeLayoutBySite.values()).some(
      (n) =>
        n.tier === srcNode.tier &&
        n.screenSiteId !== srcNode.screenSiteId &&
        n.screenSiteId !== dstNode.screenSiteId &&
        n.x + n.width > Math.min(srcNode.x, dstNode.x) + phoneW * 0.5 &&
        n.x < Math.max(srcNode.x, dstNode.x)
    );

    let x1, y1, x2, y2, waypoints, labelX, labelY;
    if (!obstacleBetween) {
      const goingRight = dstNode.x >= srcNode.x;
      x1 = goingRight ? srcNode.bezelX + phoneW : srcNode.bezelX;
      y1 = srcNode.bezelY + phoneH * 0.48;
      x2 = goingRight ? dstNode.bezelX : dstNode.bezelX + phoneW;
      y2 = dstNode.bezelY + phoneH * 0.48;
      waypoints = [
        { x: x1, y: y1 },
        { x: x2, y: y2 },
      ];
      labelX = (x1 + x2) * 0.5;
      labelY = y1;
    } else {
      x1 = srcNode.bezelX + phoneW * 0.5;
      y1 = srcNode.bezelY + phoneH;
      x2 = dstNode.bezelX + phoneW * 0.5;
      y2 = dstNode.bezelY + phoneH;
      const underY = srcNode.bezelY + phoneH + 56 + underTierOffset * 32;
      underTierOffset++;
      waypoints = [
        { x: x1, y: y1 },
        { x: x1, y: underY },
        { x: x2, y: underY },
        { x: x2, y: y2 },
      ];
      labelX = (x1 + x2) * 0.5;
      labelY = underY;
    }

    routedEdges.push({
      edge: sItem.primary,
      groupedEdges: sItem.group,
      cleanLabel: formatCleanEdgeLabel(sItem.primary.humanLabel),
      extraCount: sItem.extraTriggerCount,
      isReturn: false,
      isUnverified: sItem.primary.verificationSource === "static_ast_only",
      x1,
      y1,
      x2,
      y2,
      pathD: buildRoundedOrthogonalPath(waypoints, 16),
      labelX,
      labelY,
      showPill: sItem.primary.verificationSource !== "static_ast_only",
    });
  }

  return finalizeLayoutResult(nodeLayoutBySite, nodeLayoutBySite, routedEdges, columnHeaders, tabSpine);
}

function computeLayeredScreenFlowTree({
  activeFlow,
  includedSiteIds,
  rootTabSites,
  regionRankBySite,
  siteById,
  statesBySite,
  canonicalStatesBySite,
  scenarioEdges,
  activeStateBySite,
  phoneW,
  phoneH,
  headerH,
  nodeH,
}) {
  const pairItems = deduplicateScreenPairs(scenarioEdges, activeStateBySite);

  const mountedIds = includedSiteIds.filter(
    (sid) => siteById.get(sid)?.presentationKind !== "static_unreached"
  );
  const unmountedIds = includedSiteIds.filter(
    (sid) => siteById.get(sid)?.presentationKind === "static_unreached"
  );

  // Determine entry screen(s)
  const entryIds = [];
  if (activeFlow && activeFlow.entryScreenSiteId && mountedIds.includes(activeFlow.entryScreenSiteId)) {
    entryIds.push(activeFlow.entryScreenSiteId);
  } else {
    const incomingCount = new Map(mountedIds.map((id) => [id, 0]));
    for (const item of pairItems) {
      if (incomingCount.has(item.primary.targetScreenSiteId)) {
        incomingCount.set(
          item.primary.targetScreenSiteId,
          (incomingCount.get(item.primary.targetScreenSiteId) || 0) + 1
        );
      }
    }
    for (const sid of mountedIds) {
      const kind = siteById.get(sid)?.presentationKind;
      if ((kind === "root_screen" || kind === "root_tab") && (incomingCount.get(sid) || 0) === 0) {
        entryIds.push(sid);
      }
    }
    if (entryIds.length === 0) {
      for (const sid of mountedIds) {
        const kind = siteById.get(sid)?.presentationKind;
        if (kind === "root_screen" || kind === "root_tab") {
          entryIds.push(sid);
          break;
        }
      }
    }
    if (entryIds.length === 0 && mountedIds.length > 0) {
      entryIds.push(mountedIds[0]);
    }
  }

  entryIds.sort((a, b) => (regionRankBySite.get(a) ?? 999) - (regionRankBySite.get(b) ?? 999));

  // BFS column assignment over distinct screens
  const colBySite = new Map();
  const queue = [];
  for (const eid of entryIds) {
    colBySite.set(eid, 0);
    queue.push(eid);
  }

  while (queue.length > 0) {
    const cur = queue.shift();
    const d = colBySite.get(cur) || 0;
    for (const item of pairItems) {
      if (item.primary.sourceScreenSiteId !== cur) continue;
      const dst = item.primary.targetScreenSiteId;
      if (!mountedIds.includes(dst)) continue;
      if (!colBySite.has(dst)) {
        colBySite.set(dst, d + 1);
        queue.push(dst);
      }
    }
  }

  let maxMountedCol = Math.max(0, ...Array.from(colBySite.values()));
  for (const sid of mountedIds) {
    if (!colBySite.has(sid)) {
      const isRoot =
        siteById.get(sid)?.presentationKind === "root_screen" ||
        siteById.get(sid)?.presentationKind === "root_tab";
      colBySite.set(sid, isRoot ? 0 : Math.min(maxMountedCol + 1, 1));
    }
  }
  maxMountedCol = Math.max(0, ...Array.from(colBySite.values()));

  const sitesByCol = Array.from({ length: maxMountedCol + 1 }, () => []);
  for (const sid of mountedIds) {
    sitesByCol[colBySite.get(sid) || 0].push(sid);
  }

  const colGap = 228;
  const rowGap = 96;
  const startX = 96;
  const baseTopY = 104;

  // Order each column by parent barycenter index so branches stay untangled
  const orderIndexBySite = new Map();
  sitesByCol[0].forEach((sid, idx) => orderIndexBySite.set(sid, idx));
  for (let c = 1; c <= maxMountedCol; c++) {
    sitesByCol[c].sort((a, b) => {
      const parentsA = pairItems
        .filter((it) => it.primary.targetScreenSiteId === a && (colBySite.get(it.primary.sourceScreenSiteId) ?? 99) < c)
        .map((it) => orderIndexBySite.get(it.primary.sourceScreenSiteId) ?? 0);
      const parentsB = pairItems
        .filter((it) => it.primary.targetScreenSiteId === b && (colBySite.get(it.primary.sourceScreenSiteId) ?? 99) < c)
        .map((it) => orderIndexBySite.get(it.primary.sourceScreenSiteId) ?? 0);
      const avgA = parentsA.length ? parentsA.reduce((x, y) => x + y, 0) / parentsA.length : 99;
      const avgB = parentsB.length ? parentsB.reduce((x, y) => x + y, 0) / parentsB.length : 99;
      return avgA - avgB;
    });
    sitesByCol[c].forEach((sid, idx) => orderIndexBySite.set(sid, idx));
  }

  // Compute tallest column height so shorter columns center vertically for balanced tree symmetry
  const colHeights = sitesByCol.map((list) =>
    list.length > 0 ? list.length * nodeH + (list.length - 1) * rowGap : 0
  );
  const maxColHeight = Math.max(nodeH, ...colHeights);

  const nodeLayoutBySite = new Map();
  const columnHeaders = [];

  let cursorX = startX;
  for (let c = 0; c <= maxMountedCol; c++) {
    const colList = sitesByCol[c];
    if (colList.length === 0) continue;
    const colH = colHeights[c];
    let y = baseTopY + (maxColHeight - colH) * 0.5;

    for (const sid of colList) {
      nodeLayoutBySite.set(sid, {
        nodeKey: sid,
        screenSiteId: sid,
        site: siteById.get(sid),
        column: c,
        tier: 0,
        x: cursorX,
        y,
        width: phoneW,
        height: nodeH,
        bezelX: cursorX,
        bezelY: y + headerH,
        phoneW,
        phoneH,
        states: statesBySite.get(sid) || [],
        canonicalStates: canonicalStatesBySite.get(sid) || [],
        isStateNode: false,
      });
      y += nodeH + rowGap;
    }
    cursorX += phoneW + colGap;
  }

  if (unmountedIds.length > 0) {
    let uy = baseTopY;
    for (const sid of unmountedIds) {
      nodeLayoutBySite.set(sid, {
        nodeKey: sid,
        screenSiteId: sid,
        site: siteById.get(sid),
        column: maxMountedCol + 1,
        tier: 1,
        x: cursorX,
        y: uy,
        width: phoneW,
        height: headerH + 420,
        bezelX: cursorX,
        bezelY: uy + headerH,
        phoneW,
        phoneH: 420,
        states: [],
        canonicalStates: [],
        isStateNode: false,
      });
      uy += headerH + 420 + 64;
    }
    columnHeaders.push({ x: cursorX, y: baseTopY - 30, title: "Unmounted" });
  }

  // Forward DAG edges only (dstCol > srcCol, or same-column downward when unavoidable)
  const forwardItems = [];
  for (const item of pairItems) {
    const srcNode = nodeLayoutBySite.get(item.primary.sourceScreenSiteId);
    const dstNode = nodeLayoutBySite.get(item.primary.targetScreenSiteId);
    if (!srcNode || !dstNode) continue;
    if (dstNode.column < srcNode.column) continue;
    if (dstNode.column === srcNode.column && dstNode.y <= srcNode.y) continue;
    forwardItems.push({ ...item, srcNode, dstNode });
  }

  const outBySrc = new Map();
  const inByDst = new Map();
  for (const fItem of forwardItems) {
    const sId = fItem.srcNode.screenSiteId;
    const tId = fItem.dstNode.screenSiteId;
    if (!outBySrc.has(sId)) outBySrc.set(sId, []);
    if (!inByDst.has(tId)) inByDst.set(tId, []);
    outBySrc.get(sId).push(fItem);
    inByDst.get(tId).push(fItem);
  }
  for (const list of outBySrc.values()) {
    list.sort((a, b) => a.dstNode.y - b.dstNode.y);
  }
  for (const list of inByDst.values()) {
    list.sort((a, b) => a.srcNode.y - b.srcNode.y);
  }

  // Group adjacent-column edges by column gutter for non-overlapping vertical tracks
  const byColGutter = new Map();
  const longSpanItems = [];
  const sameColItems = [];

  for (const fItem of forwardItems) {
    if (fItem.dstNode.column === fItem.srcNode.column + 1) {
      const c = fItem.srcNode.column;
      if (!byColGutter.has(c)) byColGutter.set(c, []);
      byColGutter.get(c).push(fItem);
    } else if (fItem.dstNode.column > fItem.srcNode.column + 1) {
      longSpanItems.push(fItem);
    } else {
      sameColItems.push(fItem);
    }
  }

  const routedEdges = [];

  for (const [, items] of byColGutter.entries()) {
    const coords = items.map((fItem) => {
      const outList = outBySrc.get(fItem.srcNode.screenSiteId);
      const outIdx = outList.indexOf(fItem);
      const outOffset = (outIdx - (outList.length - 1) * 0.5) * 40;

      const inList = inByDst.get(fItem.dstNode.screenSiteId);
      const inIdx = inList.indexOf(fItem);
      const inOffset = (inIdx - (inList.length - 1) * 0.5) * 40;

      const x1 = fItem.srcNode.bezelX + phoneW;
      const y1 = fItem.srcNode.bezelY + phoneH * 0.46 + outOffset;
      const x2 = fItem.dstNode.bezelX;
      const y2 = fItem.dstNode.bezelY + phoneH * 0.46 + inOffset;
      return { x1, y1, x2, y2 };
    });

    const { tracks, totalTracks } = assignNonOverlappingTracks(
      coords.map((c) => ({ min: c.y1, max: c.y2 })),
      12
    );

    items.forEach((fItem, idx) => {
      const { x1, y1, x2, y2 } = coords[idx];
      const gutterCenter = (x1 + x2) * 0.5;
      const trackOffset = (tracks[idx] - (totalTracks - 1) * 0.5) * 28;
      const midX = Math.max(x1 + 40, Math.min(x2 - 40, gutterCenter + trackOffset));

      const waypoints =
        Math.abs(y1 - y2) < 2
          ? [
              { x: x1, y: y1 },
              { x: x2, y: y2 },
            ]
          : [
              { x: x1, y: y1 },
              { x: midX, y: y1 },
              { x: midX, y: y2 },
              { x: x2, y: y2 },
            ];

      routedEdges.push({
        edge: fItem.primary,
        groupedEdges: fItem.group,
        cleanLabel: formatCleanEdgeLabel(fItem.primary.humanLabel),
        extraCount: fItem.extraTriggerCount,
        isReturn: false,
        isUnverified: fItem.primary.verificationSource === "static_ast_only",
        x1,
        y1,
        x2,
        y2,
        pathD: buildRoundedOrthogonalPath(waypoints, 16),
        labelX: midX,
        labelY: (y1 + y2) * 0.5,
        showPill: fItem.primary.verificationSource !== "static_ast_only",
      });
    });
  }

  // Multi-column edges route around intermediate columns so they never cross behind phones
  let bypassIdx = 0;
  for (const fItem of longSpanItems) {
    const x1 = fItem.srcNode.bezelX + phoneW;
    const y1 = fItem.srcNode.bezelY + phoneH * 0.36;
    const x2 = fItem.dstNode.bezelX;
    const y2 = fItem.dstNode.bezelY + phoneH * 0.36;

    const midNodes = Array.from(nodeLayoutBySite.values()).filter(
      (n) => n.column > fItem.srcNode.column && n.column < fItem.dstNode.column
    );
    const minMidY = Math.min(...midNodes.map((n) => n.y));
    const bypassY = (Number.isFinite(minMidY) ? minMidY : baseTopY) - 52 - bypassIdx * 30;
    bypassIdx++;

    const exitX = x1 + 64;
    const entryX = x2 - 64;
    const waypoints = [
      { x: x1, y: y1 },
      { x: exitX, y: y1 },
      { x: exitX, y: bypassY },
      { x: entryX, y: bypassY },
      { x: entryX, y: y2 },
      { x: x2, y: y2 },
    ];

    routedEdges.push({
      edge: fItem.primary,
      groupedEdges: fItem.group,
      cleanLabel: formatCleanEdgeLabel(fItem.primary.humanLabel),
      extraCount: fItem.extraTriggerCount,
      isReturn: false,
      isUnverified: fItem.primary.verificationSource === "static_ast_only",
      x1,
      y1,
      x2,
      y2,
      pathD: buildRoundedOrthogonalPath(waypoints, 16),
      labelX: (exitX + entryX) * 0.5,
      labelY: bypassY,
      showPill: fItem.primary.verificationSource !== "static_ast_only",
    });
  }

  for (const fItem of sameColItems) {
    const x1 = fItem.srcNode.bezelX + phoneW * 0.5;
    const y1 = fItem.srcNode.bezelY + phoneH;
    const x2 = fItem.dstNode.bezelX + phoneW * 0.5;
    const y2 = fItem.dstNode.y - 8;
    routedEdges.push({
      edge: fItem.primary,
      groupedEdges: fItem.group,
      cleanLabel: formatCleanEdgeLabel(fItem.primary.humanLabel),
      extraCount: fItem.extraTriggerCount,
      isReturn: false,
      isUnverified: fItem.primary.verificationSource === "static_ast_only",
      x1,
      y1,
      x2,
      y2,
      pathD: buildRoundedOrthogonalPath([{ x: x1, y: y1 }, { x: x2, y: y2 }], 16),
      labelX: x1,
      labelY: (y1 + y2) * 0.5,
      showPill: fItem.primary.verificationSource !== "static_ast_only",
    });
  }

  return finalizeLayoutResult(nodeLayoutBySite, nodeLayoutBySite, routedEdges, columnHeaders, null);
}

function computeSingleScreenCanonicalStrip({
  site,
  canonicalStates,
  scenarioEdges,
  phoneW,
  phoneH,
  headerH,
  nodeH,
}) {
  const nodeMap = new Map();
  const primaryBySite = new Map();
  const colGap = 180;
  let cursorX = 96;
  const y = 104;

  canonicalStates.forEach((st, idx) => {
    const key = `${site.screenSiteId}::${st.stateId}`;
    const node = {
      nodeKey: key,
      screenSiteId: site.screenSiteId,
      focusedStateId: st.stateId,
      site,
      column: idx,
      tier: 0,
      x: cursorX,
      y,
      width: phoneW,
      height: nodeH,
      bezelX: cursorX,
      bezelY: y + headerH,
      phoneW,
      phoneH,
      states: [st],
      canonicalStates: [st],
      isStateNode: true,
    };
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
    const x2 = nodeB.bezelX;
    const y2 = nodeB.bezelY + phoneH * 0.46;
    routedEdges.push({
      edge: match,
      groupedEdges: [match],
      cleanLabel: formatCleanEdgeLabel(match.humanLabel),
      extraCount: 0,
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

  return finalizeLayoutResult(nodeMap, primaryBySite, routedEdges, [], null);
}

function finalizeLayoutResult(nodeMap, nodeBySiteMap, routedEdges, columnHeaders, tabSpine) {
  const visiblePills = routedEdges.filter((r) => r.showPill);
  visiblePills.sort((a, b) => a.labelY - b.labelY || a.labelX - b.labelX);
  for (let i = 0; i < visiblePills.length; i++) {
    for (let j = 0; j < i; j++) {
      if (Math.abs(visiblePills[i].labelX - visiblePills[j].labelX) < 168) {
        if (Math.abs(visiblePills[i].labelY - visiblePills[j].labelY) < 34) {
          visiblePills[i].labelY = visiblePills[j].labelY + 34;
        }
      }
    }
  }

  let minX = Infinity,
    minY = Infinity,
    maxX = -Infinity,
    maxY = -Infinity;
  for (const node of nodeMap.values()) {
    minX = Math.min(minX, node.x - 44);
    minY = Math.min(minY, node.y - 40);
    maxX = Math.max(maxX, node.x + node.width + 44);
    maxY = Math.max(maxY, node.y + node.height + 44);
  }
  if (tabSpine) {
    minY = Math.min(minY, tabSpine.rootY - 28);
  }
  for (const pill of visiblePills) {
    minX = Math.min(minX, pill.labelX - 96);
    maxX = Math.max(maxX, pill.labelX + 96);
    minY = Math.min(minY, pill.labelY - 28);
    maxY = Math.max(maxY, pill.labelY + 28);
  }
  if (!Number.isFinite(minX)) {
    minX = 0;
    minY = 0;
    maxX = 800;
    maxY = 600;
  }

  return {
    nodes: Array.from(nodeMap.values()),
    nodeByKey: nodeMap,
    nodeBySite: nodeBySiteMap,
    edges: routedEdges,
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
