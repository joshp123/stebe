// 60fps GPU-composited infinite pan & zoom-to-cursor viewport engine.
// Zero per-frame layout reads, zero CSS custom property thrashing, cached zoom tiers.

export class ViewportPanZoomEngine {
  constructor(stageElement, worldElement, onTransformChange) {
    this.stageElement = stageElement;
    this.worldElement = worldElement;
    this.onTransformChange = onTransformChange;

    this.panX = 80;
    this.panY = 80;
    this.scale = 0.5;
    this.minScale = 0.08;
    this.maxScale = 3.5;

    this.stageRect = stageElement.getBoundingClientRect();
    this.isDragging = false;
    this.isSpaceHeld = false;
    this.dragStartX = 0;
    this.dragStartY = 0;
    this.dragOriginPanX = 0;
    this.dragOriginPanY = 0;
    this.dragMovedDistance = 0;
    this.lastDragEndedAt = 0;
    this.activePointers = new Map();
    this.lastPinchDistance = null;
    this.lastPinchMidX = null;
    this.lastPinchMidY = null;

    this.animationFrameId = null;
    this.animationState = null;
    this.lastZoomTier = null;
    this.lastReportedZoomPct = -1;

    this.bindEvents();
    this.applyTransformImmediate(true);
  }

  bindEvents() {
    if (typeof ResizeObserver !== "undefined") {
      const ro = new ResizeObserver(() => {
        this.stageRect = this.stageElement.getBoundingClientRect();
      });
      ro.observe(this.stageElement);
    }
    window.addEventListener("resize", () => {
      this.stageRect = this.stageElement.getBoundingClientRect();
    });

    this.stageElement.addEventListener("wheel", (event) => this.handleWheel(event), { passive: false });
    this.stageElement.addEventListener("pointerdown", (event) => this.handlePointerDown(event));
    window.addEventListener("pointermove", (event) => this.handlePointerMove(event), { passive: true });
    window.addEventListener("pointerup", (event) => this.handlePointerUp(event));
    window.addEventListener("pointercancel", (event) => this.handlePointerUp(event));
    window.addEventListener("keydown", (event) => {
      if (event.code === "Space" && !isEditableElement(event.target)) {
        this.isSpaceHeld = true;
      }
    });
    window.addEventListener("keyup", (event) => {
      if (event.code === "Space") {
        this.isSpaceHeld = false;
      }
    });
  }

  handleWheel(event) {
    event.preventDefault();
    this.cancelAnimation();

    const cursorX = event.clientX - this.stageRect.left;
    const cursorY = event.clientY - this.stageRect.top;

    // Normalize line/page wheel deltas (mice vs trackpads)
    let dx = event.deltaX;
    let dy = event.deltaY;
    if (event.deltaMode === 1) {
      dx *= 16;
      dy *= 16;
    } else if (event.deltaMode === 2) {
      dx *= this.stageRect.width || 800;
      dy *= this.stageRect.height || 600;
    }

    if (event.ctrlKey || event.metaKey) {
      const clampedDy = Math.max(-120, Math.min(120, dy));
      const zoomFactor = Math.exp(-clampedDy * 0.0065);
      this.zoomAroundScreenPoint(cursorX, cursorY, this.scale * zoomFactor);
    } else {
      this.panX -= dx;
      this.panY -= dy;
      this.scheduleRender();
    }
  }

  handlePointerDown(event) {
    if (event.pointerType === "touch") {
      this.activePointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
      if (this.activePointers.size === 2) {
        this.cancelAnimation();
        this.isDragging = false;
        this.stageElement.classList.remove("is-panning");
        const pts = Array.from(this.activePointers.values());
        this.lastPinchDistance = Math.hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y);
        this.lastPinchMidX = (pts[0].x + pts[1].x) * 0.5 - this.stageRect.left;
        this.lastPinchMidY = (pts[0].y + pts[1].y) * 0.5 - this.stageRect.top;
        this.lastDragEndedAt = performance.now();
        return;
      }
      if (this.activePointers.size > 2) {
        return;
      }
    }
    if (event.button !== 0 && event.button !== 1) return;
    const clickedInteractive = event.target.closest(
      "button, a, input, textarea, select, .edge-label-pill, .screen-hotspot-target, .unverified-hotspot-badge, .canvas-minimap-card, .canvas-bottom-controls"
    );
    if (clickedInteractive && !this.isSpaceHeld && event.button !== 1) {
      return;
    }

    this.cancelAnimation();
    this.isDragging = true;
    this.dragMovedDistance = 0;
    this.dragStartX = event.clientX;
    this.dragStartY = event.clientY;
    this.dragOriginPanX = this.panX;
    this.dragOriginPanY = this.panY;
    this.stageElement.classList.add("is-panning");
  }

  handlePointerMove(event) {
    if (this.activePointers.has(event.pointerId)) {
      this.activePointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
      if (this.activePointers.size === 2) {
        const pts = Array.from(this.activePointers.values());
        const dist = Math.hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y);
        const midX = (pts[0].x + pts[1].x) * 0.5 - this.stageRect.left;
        const midY = (pts[0].y + pts[1].y) * 0.5 - this.stageRect.top;
        if (this.lastPinchMidX !== null && this.lastPinchMidY !== null) {
          this.panX += midX - this.lastPinchMidX;
          this.panY += midY - this.lastPinchMidY;
        }
        if (this.lastPinchDistance && this.lastPinchDistance > 8 && dist > 8) {
          this.zoomAroundScreenPoint(midX, midY, this.scale * (dist / this.lastPinchDistance));
        } else {
          this.scheduleRender();
        }
        this.lastPinchDistance = dist;
        this.lastPinchMidX = midX;
        this.lastPinchMidY = midY;
        this.lastDragEndedAt = performance.now();
        return;
      }
    }
    if (!this.isDragging) return;
    const dx = event.clientX - this.dragStartX;
    const dy = event.clientY - this.dragStartY;
    this.dragMovedDistance = Math.max(this.dragMovedDistance, Math.hypot(dx, dy));
    this.panX = this.dragOriginPanX + dx;
    this.panY = this.dragOriginPanY + dy;
    this.scheduleRender();
  }

  handlePointerUp(event) {
    if (event && this.activePointers.has(event.pointerId)) {
      this.activePointers.delete(event.pointerId);
      if (this.activePointers.size < 2) {
        this.lastPinchDistance = null;
        this.lastPinchMidX = null;
        this.lastPinchMidY = null;
      }
      // Seamless handoff from 2-finger pinch back to 1-finger pan
      if (this.activePointers.size === 1) {
        const remaining = Array.from(this.activePointers.values())[0];
        this.isDragging = true;
        this.dragStartX = remaining.x;
        this.dragStartY = remaining.y;
        this.dragOriginPanX = this.panX;
        this.dragOriginPanY = this.panY;
        this.dragMovedDistance = 12;
        this.lastDragEndedAt = performance.now();
        return;
      }
    }
    if (!this.isDragging) return;
    if (this.dragMovedDistance > 6) {
      this.lastDragEndedAt = performance.now();
    }
    this.isDragging = false;
    this.stageElement.classList.remove("is-panning");
  }

  wasRecentDrag(thresholdMs = 260) {
    return performance.now() - this.lastDragEndedAt < thresholdMs;
  }

  zoomAroundScreenPoint(screenX, screenY, nextScale) {
    const clamped = Math.min(this.maxScale, Math.max(this.minScale, nextScale));
    if (Math.abs(clamped - this.scale) < 0.0001) return;
    const worldX = (screenX - this.panX) / this.scale;
    const worldY = (screenY - this.panY) / this.scale;
    this.scale = clamped;
    this.panX = screenX - worldX * this.scale;
    this.panY = screenY - worldY * this.scale;
    this.scheduleRender();
  }

  zoomBy(factor, animate = true) {
    const rect = this.stageRect.width > 0 ? this.stageRect : this.stageElement.getBoundingClientRect();
    const cx = rect.width * 0.5;
    const cy = rect.height * 0.5;
    const nextScale = Math.min(this.maxScale, Math.max(this.minScale, this.scale * factor));
    const worldX = (cx - this.panX) / this.scale;
    const worldY = (cy - this.panY) / this.scale;
    const targetPanX = cx - worldX * nextScale;
    const targetPanY = cy - worldY * nextScale;
    if (animate) {
      this.animateTo(targetPanX, targetPanY, nextScale, 160);
    } else {
      this.scale = nextScale;
      this.panX = targetPanX;
      this.panY = targetPanY;
      this.applyTransformImmediate(true);
    }
  }

  centerOnWorldPoint(worldX, worldY, animate = false) {
    const rect = this.stageRect.width > 0 ? this.stageRect : this.stageElement.getBoundingClientRect();
    const targetPanX = rect.width * 0.5 - worldX * this.scale;
    const targetPanY = rect.height * 0.5 - worldY * this.scale;
    if (animate) {
      this.animateTo(targetPanX, targetPanY, this.scale, 180);
    } else {
      this.cancelAnimation();
      this.panX = targetPanX;
      this.panY = targetPanY;
      this.scheduleRender();
    }
  }

  fitBounds(bounds, animate = true, options = {}) {
    if (!bounds || bounds.width <= 0 || bounds.height <= 0) return;
    this.stageRect = this.stageElement.getBoundingClientRect();
    const rect = this.stageRect;
    if (rect.width <= 0 || rect.height <= 0) return;

    const isCompact = rect.width < 768;
    const paddingTop =
      typeof options.paddingTop === "number" ? options.paddingTop : isCompact ? 26 : 34;
    const paddingSides =
      typeof options.paddingSides === "number" ? options.paddingSides : isCompact ? 14 : 36;
    const paddingBottom =
      typeof options.paddingBottom === "number" ? options.paddingBottom : isCompact ? 70 : 58;
    const maxScale = typeof options.maxScale === "number" ? options.maxScale : 0.95;

    const availW = Math.max(120, rect.width - paddingSides * 2);
    const availH = Math.max(120, rect.height - paddingTop - paddingBottom);

    const targetScale = Math.min(
      maxScale,
      Math.max(this.minScale, Math.min(availW / bounds.width, availH / bounds.height))
    );
    const targetPanX = paddingSides + (availW - bounds.width * targetScale) * 0.5 - bounds.minX * targetScale;
    const targetPanY = paddingTop + (availH - bounds.height * targetScale) * 0.5 - bounds.minY * targetScale;

    if (!animate) {
      this.cancelAnimation();
      this.scale = targetScale;
      this.panX = targetPanX;
      this.panY = targetPanY;
      this.applyTransformImmediate(true);
      return;
    }

    this.animateTo(targetPanX, targetPanY, targetScale, 240);
  }

  // On narrow portrait viewports, frame the primary/root region at a readable zoom (~36-46%)
  // instead of crushing wide horizontal trees down to an unreadable 8% strip.
  fitSmartPortrait(heroAnchor, fullBounds, animate = false, options = {}) {
    if (!fullBounds || fullBounds.width <= 0 || fullBounds.height <= 0) return;
    this.stageRect = this.stageElement.getBoundingClientRect();
    const rect = this.stageRect;
    if (rect.width <= 0 || rect.height <= 0) return;

    const isPortraitCompact = rect.width < 768 && rect.height > rect.width;
    if (!isPortraitCompact || !heroAnchor) {
      this.fitBounds(fullBounds, animate, options);
      return;
    }

    const paddingTop = typeof options.paddingTop === "number" ? options.paddingTop : 26;
    const paddingSides = typeof options.paddingSides === "number" ? options.paddingSides : 16;
    const paddingBottom = typeof options.paddingBottom === "number" ? options.paddingBottom : 74;
    const availW = Math.max(120, rect.width - paddingSides * 2);
    const availH = Math.max(120, rect.height - paddingTop - paddingBottom);

    const fullFitScale = Math.min(availW / fullBounds.width, availH / fullBounds.height);
    if (fullFitScale >= 0.3) {
      this.fitBounds(fullBounds, animate, options);
      return;
    }

    const phoneW = heroAnchor.phoneW || heroAnchor.width || 426;
    // Target ~2.05 phone widths across the portrait viewport (e.g. ~41% on 393px iPhone)
    const targetScale = Math.min(0.46, Math.max(0.36, availW / (phoneW * 2.1)));
    const anchorCenterX = heroAnchor.x + heroAnchor.width * 0.5;
    // Bias slightly right if root is on the far-left edge so the next sibling/child peeks in cleanly
    const isNearLeftEdge = heroAnchor.x - fullBounds.minX < phoneW * 0.65;
    const targetPanX = isNearLeftEdge
      ? paddingSides + 12 - heroAnchor.x * targetScale
      : rect.width * 0.5 - anchorCenterX * targetScale;

    const topOriginY = typeof options.topWorldY === "number" ? options.topWorldY : heroAnchor.y - 16;
    const targetPanY = paddingTop + 12 - topOriginY * targetScale;

    if (!animate) {
      this.cancelAnimation();
      this.scale = targetScale;
      this.panX = targetPanX;
      this.panY = targetPanY;
      this.applyTransformImmediate(true);
      return;
    }
    this.animateTo(targetPanX, targetPanY, targetScale, 240);
  }

  focusOnWorldRect(worldRect, preferredScale = 0.85) {
    this.stageRect = this.stageElement.getBoundingClientRect();
    const rect = this.stageRect;
    const targetScale = Math.min(this.maxScale, Math.max(this.minScale, preferredScale));
    const centerX = worldRect.x + worldRect.width * 0.5;
    const centerY = worldRect.y + worldRect.height * 0.5;
    const targetPanX = rect.width * 0.5 - centerX * targetScale;
    const targetPanY = rect.height * 0.5 - centerY * targetScale;
    this.animateTo(targetPanX, targetPanY, targetScale, 240);
  }

  getVisibleWorldRect() {
    const rect = this.stageRect;
    return {
      x: -this.panX / this.scale,
      y: -this.panY / this.scale,
      width: rect.width / this.scale,
      height: rect.height / this.scale,
    };
  }

  animateTo(targetPanX, targetPanY, targetScale, durationMs) {
    this.cancelAnimation();
    const startPanX = this.panX;
    const startPanY = this.panY;
    const startScale = this.scale;
    const startTime = performance.now();

    const step = (now) => {
      const t = Math.min(1, (now - startTime) / durationMs);
      const eased = 1 - Math.pow(1 - t, 3);
      this.panX = startPanX + (targetPanX - startPanX) * eased;
      this.panY = startPanY + (targetPanY - startPanY) * eased;
      this.scale = startScale + (targetScale - startScale) * eased;
      this.applyTransformImmediate(false);
      if (t < 1) {
        this.animationState = requestAnimationFrame(step);
      } else {
        this.animationState = null;
        this.applyTransformImmediate(true);
      }
    };
    this.animationState = requestAnimationFrame(step);
  }

  cancelAnimation() {
    if (this.animationState !== null) {
      cancelAnimationFrame(this.animationState);
      this.animationState = null;
    }
  }

  scheduleRender() {
    if (this.animationFrameId !== null) return;
    this.animationFrameId = requestAnimationFrame(() => {
      this.animationFrameId = null;
      this.applyTransformImmediate(false);
    });
  }

  applyTransformImmediate(forceNotify = false) {
    this.worldElement.style.transform = `translate3d(${this.panX.toFixed(1)}px, ${this.panY.toFixed(1)}px, 0) scale(${this.scale.toFixed(4)})`;

    const nextTier =
      this.scale < 0.34 ? "zoom-tier-overview" : this.scale <= 0.78 ? "zoom-tier-flow" : "zoom-tier-inspect";
    if (nextTier !== this.lastZoomTier) {
      if (this.lastZoomTier) this.stageElement.classList.remove(this.lastZoomTier);
      this.stageElement.classList.add(nextTier);
      this.lastZoomTier = nextTier;
    }

    if (this.onTransformChange) {
      const roundedPct = Math.round(this.scale * 100);
      const zoomChanged = forceNotify || roundedPct !== this.lastReportedZoomPct;
      this.lastReportedZoomPct = roundedPct;
      this.onTransformChange({
        panX: this.panX,
        panY: this.panY,
        scale: this.scale,
        zoomPct: roundedPct,
        zoomChanged,
        viewportWidth: this.stageRect.width,
        viewportHeight: this.stageRect.height,
      });
    }
  }
}

function isEditableElement(target) {
  if (!target) return false;
  const tag = target.tagName;
  return tag === "INPUT" || tag === "TEXTAREA" || target.isContentEditable;
}
