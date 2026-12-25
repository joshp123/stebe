// Zero-dependency binary Protobuf wire decoder for `stebe.v1.ApplicationScreenGraph`,
// `stebe.v1.SampleDataScenarioManifest`, and `stebe.v1.RenderedScreenElementBoxes`.
// The spatial web viewer consumes ONLY the compiled `.pb` + `.fragment.html` bundle
// served under `/artifacts/`, knowing zero Swift and zero Go.

const textDecoder = new TextDecoder("utf-8");

const TRANSITION_KIND_NAMES = {
  0: "NAVIGATION_TRANSITION_KIND_UNSPECIFIED",
  1: "NAVIGATION_TRANSITION_KIND_PUSH",
  2: "NAVIGATION_TRANSITION_KIND_REPLACE",
  3: "NAVIGATION_TRANSITION_KIND_SHEET",
  4: "NAVIGATION_TRANSITION_KIND_POPOVER",
  5: "NAVIGATION_TRANSITION_KIND_DISMISS",
  6: "NAVIGATION_TRANSITION_KIND_TAB_SWITCH",
  7: "NAVIGATION_TRANSITION_KIND_WITHIN_SCREEN_STATE_CHANGE",
};

const COVERAGE_STATUS_NAMES = {
  0: "GRAPH_COVERAGE_STATUS_UNSPECIFIED",
  1: "GRAPH_COVERAGE_STATUS_DECLARED_IN_SOURCE_CODE",
  2: "GRAPH_COVERAGE_STATUS_EXHAUSTIVELY_CHECKED",
  3: "GRAPH_COVERAGE_STATUS_PARTIALLY_CHECKED_WITHIN_LIMIT",
  4: "GRAPH_COVERAGE_STATUS_UNVERIFIED",
};

class ProtoWireReader {
  constructor(bytes, start = 0, end = bytes.length) {
    this.bytes = bytes;
    this.view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    this.pos = start;
    this.end = end;
  }

  hasMore() {
    return this.pos < this.end;
  }

  readVarint() {
    let result = 0;
    let shift = 0;
    while (this.pos < this.end) {
      const b = this.bytes[this.pos++];
      result += (b & 0x7f) * Math.pow(2, shift);
      if ((b & 0x80) === 0) {
        return result;
      }
      shift += 7;
    }
    return result;
  }

  readTag() {
    const tag = this.readVarint();
    return { fieldNumber: tag >>> 3, wireType: tag & 0x07 };
  }

  readBool() {
    return this.readVarint() !== 0;
  }

  readDouble() {
    const val = this.view.getFloat64(this.pos, true);
    this.pos += 8;
    return val;
  }

  readBytesRange() {
    const len = this.readVarint();
    const start = this.pos;
    const end = Math.min(this.end, start + len);
    this.pos = end;
    return { start, end };
  }

  readString() {
    const { start, end } = this.readBytesRange();
    return textDecoder.decode(this.bytes.subarray(start, end));
  }

  readSubReader() {
    const { start, end } = this.readBytesRange();
    return new ProtoWireReader(this.bytes, start, end);
  }

  skipField(wireType) {
    switch (wireType) {
      case 0:
        this.readVarint();
        break;
      case 1:
        this.pos += 8;
        break;
      case 2: {
        const len = this.readVarint();
        this.pos += len;
        break;
      }
      case 5:
        this.pos += 4;
        break;
      default:
        throw new Error(`Unsupported Protobuf wireType ${wireType}`);
    }
  }
}

function decodeSourceCodeLocation(r) {
  const out = { relativeFilePath: "", startLine: 0, startColumn: 0, endLine: 0, endColumn: 0 };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.relativeFilePath = r.readString(); break;
      case 2: out.startLine = r.readVarint(); break;
      case 3: out.startColumn = r.readVarint(); break;
      case 4: out.endLine = r.readVarint(); break;
      case 5: out.endColumn = r.readVarint(); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeRectPoints(r) {
  const out = { x: 0, y: 0, width: 0, height: 0 };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.x = r.readDouble(); break;
      case 2: out.y = r.readDouble(); break;
      case 3: out.width = r.readDouble(); break;
      case 4: out.height = r.readDouble(); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeEdgeInsetsPoints(r) {
  const out = { top: 0, leading: 0, bottom: 0, trailing: 0 };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.top = r.readDouble(); break;
      case 2: out.leading = r.readDouble(); break;
      case 3: out.bottom = r.readDouble(); break;
      case 4: out.trailing = r.readDouble(); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeDeviceHardwareProfile(r) {
  const out = {
    profileId: "",
    displayName: "",
    logicalWidthPt: 402,
    logicalHeightPt: 874,
    pixelScale: 3,
    cornerRadiusPt: 55,
    safeAreaInsetsPt: { top: 62, leading: 0, bottom: 34, trailing: 0 },
    topCutoutKind: "dynamic_island",
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.profileId = r.readString(); break;
      case 2: out.displayName = r.readString(); break;
      case 3: out.logicalWidthPt = r.readDouble(); break;
      case 4: out.logicalHeightPt = r.readDouble(); break;
      case 5: out.pixelScale = r.readDouble(); break;
      case 6: out.cornerRadiusPt = r.readDouble(); break;
      case 7: out.safeAreaInsetsPt = decodeEdgeInsetsPoints(r.readSubReader()); break;
      case 8: out.topCutoutKind = r.readString(); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeDynamicTypePreset(r) {
  const out = { presetId: "", displayName: "" };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.presetId = r.readString(); break;
      case 2: out.displayName = r.readString(); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeApplicationRegion(r) {
  const out = { regionId: "", displayTitle: "", regionKind: "", rootScreenSiteIds: [] };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.regionId = r.readString(); break;
      case 2: out.displayTitle = r.readString(); break;
      case 3: out.regionKind = r.readString(); break;
      case 4: out.rootScreenSiteIds.push(r.readString()); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeUnverifiedSite(r) {
  const out = {
    unverifiedId: "",
    screenSiteId: "",
    stateId: "",
    unverifiedKind: "",
    controlLabel: "",
    reason: "",
    sourceLocation: null,
    framePt: null,
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.unverifiedId = r.readString(); break;
      case 2: out.screenSiteId = r.readString(); break;
      case 3: out.stateId = r.readString(); break;
      case 4: out.unverifiedKind = r.readString(); break;
      case 5: out.controlLabel = r.readString(); break;
      case 6: out.reason = r.readString(); break;
      case 7: out.sourceLocation = decodeSourceCodeLocation(r.readSubReader()); break;
      case 8: out.framePt = decodeRectPoints(r.readSubReader()); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeStackedScreenState(r) {
  const out = {
    stateId: "",
    displayTitle: "",
    stateGroup: "",
    isDefaultState: false,
    callerScreenSiteId: "",
    scenarioId: "",
    modelStateSummary: "",
    behaviouralHash: "",
    visualGroupKey: "",
    hasSameVisualDifferentNextAction: false,
    distinctNextActionDescriptions: [],
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.stateId = r.readString(); break;
      case 2: out.displayTitle = r.readString(); break;
      case 3: out.stateGroup = r.readString(); break;
      case 4: out.isDefaultState = r.readBool(); break;
      case 5: out.callerScreenSiteId = r.readString(); break;
      case 6: out.scenarioId = r.readString(); break;
      case 7: out.modelStateSummary = r.readString(); break;
      case 8: out.behaviouralHash = r.readString(); break;
      case 9: out.visualGroupKey = r.readString(); break;
      case 10: out.hasSameVisualDifferentNextAction = r.readBool(); break;
      case 11: out.distinctNextActionDescriptions.push(r.readString()); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeScreenSiteDefinition(r) {
  const out = {
    screenSiteId: "",
    displayTitle: "",
    regionId: "",
    swiftTypeName: "",
    presentationKind: "",
    sourceLocation: null,
    callerScreenSiteIds: [],
    participatingFlowIds: [],
    stackedStates: [],
    usedComponentNames: [],
    usedCopySymbols: [],
    usedDesignTokenNames: [],
    coverageStatus: COVERAGE_STATUS_NAMES[0],
    unverifiedSites: [],
    unresolvedSymbolReferences: [],
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.screenSiteId = r.readString(); break;
      case 2: out.displayTitle = r.readString(); break;
      case 3: out.regionId = r.readString(); break;
      case 4: out.swiftTypeName = r.readString(); break;
      case 5: out.presentationKind = r.readString(); break;
      case 6: out.sourceLocation = decodeSourceCodeLocation(r.readSubReader()); break;
      case 7: out.callerScreenSiteIds.push(r.readString()); break;
      case 8: out.participatingFlowIds.push(r.readString()); break;
      case 9: out.stackedStates.push(decodeStackedScreenState(r.readSubReader())); break;
      case 10: out.usedComponentNames.push(r.readString()); break;
      case 11: out.usedCopySymbols.push(r.readString()); break;
      case 12: out.usedDesignTokenNames.push(r.readString()); break;
      case 13: out.coverageStatus = COVERAGE_STATUS_NAMES[r.readVarint()] || COVERAGE_STATUS_NAMES[0]; break;
      case 14: out.unverifiedSites.push(decodeUnverifiedSite(r.readSubReader())); break;
      case 15: out.unresolvedSymbolReferences.push(r.readString()); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeNavigationTransitionEdge(r) {
  const out = {
    edgeId: "",
    sourceScreenSiteId: "",
    sourceStateId: "",
    triggerNodeId: "",
    triggerFramePt: null,
    targetScreenSiteId: "",
    targetStateId: "",
    actionName: "",
    humanLabel: "",
    transitionKind: TRANSITION_KIND_NAMES[0],
    modelDeltaSummary: "",
    requiresScroll: false,
    isCycleBackEdge: false,
    flowIds: [],
    coverageStatus: COVERAGE_STATUS_NAMES[0],
    verificationSource: "",
    foldedHomogeneousItemCount: 0,
    scenarioId: "",
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.edgeId = r.readString(); break;
      case 2: out.sourceScreenSiteId = r.readString(); break;
      case 3: out.sourceStateId = r.readString(); break;
      case 4: out.triggerNodeId = r.readString(); break;
      case 5: out.triggerFramePt = decodeRectPoints(r.readSubReader()); break;
      case 6: out.targetScreenSiteId = r.readString(); break;
      case 7: out.targetStateId = r.readString(); break;
      case 8: out.actionName = r.readString(); break;
      case 9: out.humanLabel = r.readString(); break;
      case 10: out.transitionKind = TRANSITION_KIND_NAMES[r.readVarint()] || TRANSITION_KIND_NAMES[0]; break;
      case 11: out.modelDeltaSummary = r.readString(); break;
      case 12: out.requiresScroll = r.readBool(); break;
      case 13: out.isCycleBackEdge = r.readBool(); break;
      case 14: out.flowIds.push(r.readString()); break;
      case 15: out.coverageStatus = COVERAGE_STATUS_NAMES[r.readVarint()] || COVERAGE_STATUS_NAMES[0]; break;
      case 16: out.verificationSource = r.readString(); break;
      case 17: out.foldedHomogeneousItemCount = r.readVarint(); break;
      case 18: out.scenarioId = r.readString(); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeViewBranchCoverageRecord(r) {
  const out = {
    branchId: "",
    enclosingViewType: "",
    branchKind: "",
    conditionSummary: "",
    executedAtRuntime: false,
    sourceLocation: null,
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.branchId = r.readString(); break;
      case 2: out.enclosingViewType = r.readString(); break;
      case 3: out.branchKind = r.readString(); break;
      case 4: out.conditionSummary = r.readString(); break;
      case 5: out.executedAtRuntime = r.readBool(); break;
      case 6: out.sourceLocation = decodeSourceCodeLocation(r.readSubReader()); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeRenderedElementBox(r) {
  const out = {
    nodeId: "",
    parentNodeId: "",
    framePt: null,
    swiftComponentName: "",
    renderedText: "",
    fontSizePt: 0,
    isInteractive: false,
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.nodeId = r.readString(); break;
      case 2: out.parentNodeId = r.readString(); break;
      case 3: out.framePt = decodeRectPoints(r.readSubReader()); break;
      case 4: out.swiftComponentName = r.readString(); break;
      case 8: out.renderedText = r.readString(); break;
      case 12: out.fontSizePt = r.readDouble(); break;
      case 13: out.isInteractive = r.readBool(); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

export function decodeRenderedScreenElementBoxes(arrayBuffer) {
  const r = new ProtoWireReader(new Uint8Array(arrayBuffer));
  const out = {
    screenSiteId: "",
    stateId: "",
    deviceProfileId: "",
    appearance: "",
    dynamicTypeSize: "",
    scenarioId: "",
    logicalWidthPt: 402,
    logicalHeightPt: 874,
    elements: [],
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.screenSiteId = r.readString(); break;
      case 2: out.stateId = r.readString(); break;
      case 3: out.deviceProfileId = r.readString(); break;
      case 4: out.appearance = r.readString(); break;
      case 5: out.dynamicTypeSize = r.readString(); break;
      case 6: out.scenarioId = r.readString(); break;
      case 7: out.logicalWidthPt = r.readDouble(); break;
      case 8: out.logicalHeightPt = r.readDouble(); break;
      case 9: out.elements.push(decodeRenderedElementBox(r.readSubReader())); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeNamedUserFlow(r) {
  const out = {
    flowId: "",
    displayTitle: "",
    entryScreenSiteId: "",
    orderedScreenSiteIds: [],
    edgeIds: [],
    coverageStatus: COVERAGE_STATUS_NAMES[0],
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.flowId = r.readString(); break;
      case 2: out.displayTitle = r.readString(); break;
      case 3: out.entryScreenSiteId = r.readString(); break;
      case 4: out.orderedScreenSiteIds.push(r.readString()); break;
      case 5: out.edgeIds.push(r.readString()); break;
      case 6: out.coverageStatus = COVERAGE_STATUS_NAMES[r.readVarint()] || COVERAGE_STATUS_NAMES[0]; break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeReusableComponentUsage(r) {
  const out = {
    componentName: "",
    definitionLocation: null,
    isSharedAcrossScreens: false,
    usedInScreenSiteIds: [],
    usedInFlowIds: [],
    childComponentNames: [],
    usedCopySymbols: [],
    usedDesignTokenNames: [],
    unresolvedSymbolReferences: [],
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.componentName = r.readString(); break;
      case 2: out.definitionLocation = decodeSourceCodeLocation(r.readSubReader()); break;
      case 3: out.isSharedAcrossScreens = r.readBool(); break;
      case 4: out.usedInScreenSiteIds.push(r.readString()); break;
      case 5: out.usedInFlowIds.push(r.readString()); break;
      case 6: out.childComponentNames.push(r.readString()); break;
      case 7: out.usedCopySymbols.push(r.readString()); break;
      case 8: out.usedDesignTokenNames.push(r.readString()); break;
      case 9: out.unresolvedSymbolReferences.push(r.readString()); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeCopySymbolUsage(r) {
  const out = {
    copySymbol: "",
    previewText: "",
    definitionLocation: null,
    usedInComponentNames: [],
    usedInScreenSiteIds: [],
    usedInFlowIds: [],
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.copySymbol = r.readString(); break;
      case 2: out.previewText = r.readString(); break;
      case 3: out.definitionLocation = decodeSourceCodeLocation(r.readSubReader()); break;
      case 4: out.usedInComponentNames.push(r.readString()); break;
      case 5: out.usedInScreenSiteIds.push(r.readString()); break;
      case 6: out.usedInFlowIds.push(r.readString()); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeDesignTokenDeclaration(r) {
  const out = {
    tokenAxis: "",
    tokenName: "",
    sourceLocation: null,
    usedInComponentNames: [],
    usedInScreenSiteIds: [],
    usedInFlowIds: [],
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.tokenAxis = r.readString(); break;
      case 2: out.tokenName = r.readString(); break;
      case 3: out.sourceLocation = decodeSourceCodeLocation(r.readSubReader()); break;
      case 4: out.usedInComponentNames.push(r.readString()); break;
      case 5: out.usedInScreenSiteIds.push(r.readString()); break;
      case 6: out.usedInFlowIds.push(r.readString()); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeRenderedFragmentRef(r) {
  const out = {
    screenSiteId: "",
    stateId: "",
    deviceProfileId: "",
    appearance: "",
    dynamicTypeSize: "",
    scenarioId: "",
    fragmentHtmlPath: "",
    elementBoxesPbPath: "",
    browserPngPath: "",
    referencePngPath: "",
    contentHash: "",
    contentDiffPct: 0,
  };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.screenSiteId = r.readString(); break;
      case 2: out.stateId = r.readString(); break;
      case 3: out.deviceProfileId = r.readString(); break;
      case 4: out.appearance = r.readString(); break;
      case 5: out.dynamicTypeSize = r.readString(); break;
      case 6: out.scenarioId = r.readString(); break;
      case 7: out.fragmentHtmlPath = r.readString(); break;
      case 8: out.elementBoxesPbPath = r.readString(); break;
      case 9: out.browserPngPath = r.readString(); break;
      case 10: out.referencePngPath = r.readString(); break;
      case 11: out.contentHash = r.readString(); break;
      case 12: out.contentDiffPct = r.readDouble(); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

export function decodeApplicationScreenGraph(arrayBuffer) {
  const r = new ProtoWireReader(new Uint8Array(arrayBuffer));
  const out = {
    schemaVersion: 0,
    appIdentifier: "",
    appDisplayName: "",
    buildId: "",
    sourceTreeHash: "",
    builtAtUnixMs: 0,
    renderBackend: "",
    overallCoverageStatus: COVERAGE_STATUS_NAMES[0],
    allScreensContactSheetPath: "",
    deviceProfiles: [],
    dynamicTypePresets: [],
    regions: [],
    screenSites: [],
    transitionEdges: [],
    namedFlows: [],
    reusableComponents: [],
    copySymbols: [],
    designTokens: [],
    availableScenarioIds: [],
    renderedFragments: [],
    unverifiedSites: [],
    lockedAppearance: "",
    totalViewBranchCount: 0,
    executedViewBranchCount: 0,
    viewBranches: [],
  };

  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.schemaVersion = r.readVarint(); break;
      case 2: out.appIdentifier = r.readString(); break;
      case 3: out.appDisplayName = r.readString(); break;
      case 4: out.buildId = r.readString(); break;
      case 5: out.sourceTreeHash = r.readString(); break;
      case 6: out.builtAtUnixMs = r.readVarint(); break;
      case 7: out.renderBackend = r.readString(); break;
      case 8: out.overallCoverageStatus = COVERAGE_STATUS_NAMES[r.readVarint()] || COVERAGE_STATUS_NAMES[0]; break;
      case 9: out.allScreensContactSheetPath = r.readString(); break;
      case 10: out.deviceProfiles.push(decodeDeviceHardwareProfile(r.readSubReader())); break;
      case 11: out.dynamicTypePresets.push(decodeDynamicTypePreset(r.readSubReader())); break;
      case 12: out.regions.push(decodeApplicationRegion(r.readSubReader())); break;
      case 13: out.screenSites.push(decodeScreenSiteDefinition(r.readSubReader())); break;
      case 14: out.transitionEdges.push(decodeNavigationTransitionEdge(r.readSubReader())); break;
      case 15: out.namedFlows.push(decodeNamedUserFlow(r.readSubReader())); break;
      case 16: out.reusableComponents.push(decodeReusableComponentUsage(r.readSubReader())); break;
      case 17: out.copySymbols.push(decodeCopySymbolUsage(r.readSubReader())); break;
      case 18: out.designTokens.push(decodeDesignTokenDeclaration(r.readSubReader())); break;
      case 19: out.availableScenarioIds.push(r.readString()); break;
      case 20: out.renderedFragments.push(decodeRenderedFragmentRef(r.readSubReader())); break;
      case 21: out.unverifiedSites.push(decodeUnverifiedSite(r.readSubReader())); break;
      case 22: out.lockedAppearance = r.readString(); break;
      case 23: out.totalViewBranchCount = r.readVarint(); break;
      case 24: out.executedViewBranchCount = r.readVarint(); break;
      case 25: out.viewBranches.push(decodeViewBranchCoverageRecord(r.readSubReader())); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function decodeScenarioSummary(r) {
  const out = { scenarioId: "", displayTitle: "", description: "", pinnedClockIso8601: "" };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.scenarioId = r.readString(); break;
      case 2: out.displayTitle = r.readString(); break;
      case 3: out.description = r.readString(); break;
      case 4: out.pinnedClockIso8601 = r.readString(); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

export function decodeSampleDataScenarioManifest(arrayBuffer) {
  const r = new ProtoWireReader(new Uint8Array(arrayBuffer));
  const out = { schemaVersion: 0, defaultScenarioId: "", scenarios: [] };
  while (r.hasMore()) {
    const { fieldNumber, wireType } = r.readTag();
    switch (fieldNumber) {
      case 1: out.schemaVersion = r.readVarint(); break;
      case 2: out.defaultScenarioId = r.readString(); break;
      case 3: out.scenarios.push(decodeScenarioSummary(r.readSubReader())); break;
      default: r.skipField(wireType);
    }
  }
  return out;
}

function isHtmlFallbackResponse(res) {
  const ct = (res.headers.get("content-type") || "").toLowerCase();
  return ct.includes("text/html");
}

export async function discoverDemoAppsManifest() {
  try {
    const res = await fetch("./apps.json", { cache: "no-cache" });
    if (!res.ok || isHtmlFallbackResponse(res)) return null;
    const data = await res.json();
    if (!data || !Array.isArray(data.apps) || data.apps.length === 0) return null;
    return data;
  } catch {
    return null;
  }
}

export function normalizeBasePath(basePath) {
  if (!basePath) return "./artifacts";
  return String(basePath).replace(/\/+$/, "");
}

function normalizeJsonGraph(raw) {
  return {
    schemaVersion: raw.schemaVersion || 0,
    appIdentifier: raw.appIdentifier || "",
    appDisplayName: raw.appDisplayName || "",
    buildId: raw.buildId || "static",
    sourceTreeHash: raw.sourceTreeHash || "",
    builtAtUnixMs: raw.builtAtUnixMs || 0,
    renderBackend: raw.renderBackend || "",
    overallCoverageStatus: raw.overallCoverageStatus || COVERAGE_STATUS_NAMES[0],
    allScreensContactSheetPath: raw.allScreensContactSheetPath || "",
    deviceProfiles: raw.deviceProfiles || [],
    dynamicTypePresets: raw.dynamicTypePresets || [],
    regions: raw.regions || [],
    screenSites: raw.screenSites || [],
    transitionEdges: raw.transitionEdges || [],
    namedFlows: raw.namedFlows || [],
    reusableComponents: raw.reusableComponents || [],
    copySymbols: raw.copySymbols || [],
    designTokens: raw.designTokens || [],
    availableScenarioIds: raw.availableScenarioIds || [],
    renderedFragments: raw.renderedFragments || [],
    unverifiedSites: raw.unverifiedSites || [],
    lockedAppearance: raw.lockedAppearance || "",
    totalViewBranchCount: raw.totalViewBranchCount || 0,
    executedViewBranchCount: raw.executedViewBranchCount || 0,
    viewBranches: raw.viewBranches || [],
  };
}

export async function fetchCompiledProtobufBundle(basePath = "/artifacts", isStaticMode = false) {
  const root = normalizeBasePath(basePath);
  const query = isStaticMode ? "" : `?t=${Date.now()}`;
  const fetchOpts = isStaticMode ? { cache: "default" } : { cache: "no-store" };

  let graph = null;
  const pbRes = await fetch(`${root}/application_screen_graph.pb${query}`, fetchOpts).catch(() => null);
  if (pbRes && pbRes.ok && !isHtmlFallbackResponse(pbRes)) {
    const graphBuf = await pbRes.arrayBuffer();
    graph = decodeApplicationScreenGraph(graphBuf);
  } else {
    const jsonRes = await fetch(`${root}/application_screen_graph.json${query}`, fetchOpts);
    if (!jsonRes.ok || isHtmlFallbackResponse(jsonRes)) {
      throw new Error(`Failed to fetch application screen graph from ${root} (${jsonRes.status})`);
    }
    graph = normalizeJsonGraph(await jsonRes.json());
  }

  let scenarios = { schemaVersion: 2, defaultScenarioId: "default", scenarios: [] };
  const scenPbRes = await fetch(`${root}/sample_data_scenarios.pb${query}`, fetchOpts).catch(() => null);
  if (scenPbRes && scenPbRes.ok && !isHtmlFallbackResponse(scenPbRes)) {
    const scenBuf = await scenPbRes.arrayBuffer();
    scenarios = decodeSampleDataScenarioManifest(scenBuf);
  } else {
    const scenJsonRes = await fetch(`${root}/sample_data_scenarios.json${query}`, fetchOpts).catch(() => null);
    if (scenJsonRes && scenJsonRes.ok && !isHtmlFallbackResponse(scenJsonRes)) {
      const parsed = await scenJsonRes.json();
      scenarios = {
        schemaVersion: parsed.schemaVersion || 2,
        defaultScenarioId: parsed.defaultScenarioId || parsed.scenarios?.[0]?.scenarioId || "default",
        scenarios: parsed.scenarios || [],
      };
    }
  }
  return { graph, scenarios };
}
