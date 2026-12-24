// 120fps infinite pan & zoom-to-cursor viewport engine with semantic zoom tiers.

export class ViewportPanZoomEngine {
  constructor(stageElement, worldElement, onTransformChange) {
    this.stageElement = stageElement;
    this.worldElement = worldElement;
    this.onTransformChange = onTransformChange;

    this.panX = 80;
    this.panY = 96;
    this.scale = 0.72;
    this.minScale = 0.08;
    this.maxScale = 4.0;

    this.isDragging = false;
    this.isSpaceHeld = false;
    this.dragStartX = 0;
    this.dragStartY = 0;
    this.dragOriginPanX = 0;
    this.dragOriginPanY = 0;
    this.activePointers = new Map();
    this.lastPinchDistance = null;

    this.animationFrameId = null;
    this.animationState = null;

    this.bindEvents();
    this.applyTransformImmediate();
  }

  bindEvents() {
    this.stageElement.addEventListener("wheel", (event) => this.handleWheel(event), { passive: false });
    this.stageElement.addEventListener("pointerdown", (event) => this.handlePointerDown(event));
    window.addEventListener("pointermove", (event) => this.handlePointerMove(event));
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

    const rect = this.stageElement.getBoundingClientRect();
    const cursorX = event.clientX - rect.left;
    const cursorY = event.clientY - rect.top;

    // Pinch-to-zoom on macOS trackpads arrives with ctrlKey=true; Cmd+wheel also zooms.
    if (event.ctrlKey || event.metaKey) {
      const zoomFactor = Math.exp(-event.deltaY * 0.0065);
      this.zoomAroundScreenPoint(cursorX, cursorY, this.scale * zoomFactor);
    } else {
      // Smooth two-finger trackpad pan.
      this.panX -= event.deltaX;
      this.panY -= event.deltaY;
      this.scheduleRender();
    }
  }

  handlePointerDown(event) {
    if (event.pointerType === "touch") {
      this.activePointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
      if (this.activePointers.size === 2) {
        this.isDragging = false;
        this.stageElement.classList.remove("is-panning");
        const pts = Array.from(this.activePointers.values());
        this.lastPinchDistance = Math.hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y);
        return;
      }
    }
    if (event.button !== 0 && event.button !== 1) return;
    if (this.stageElement.classList.contains("is-comment-mode") && !this.isSpaceHeld && event.button !== 1) {
      return;
    }
    const clickedInteractive = event.target.closest(
      "button, a, input, textarea, select, .edge-label-pill, .screen-hotspot-target, .unverified-hotspot-badge"
    );
    if (clickedInteractive && !this.isSpaceHeld && event.button !== 1) {
      return;
    }

    this.cancelAnimation();
    this.isDragging = true;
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
        if (this.lastPinchDistance && this.lastPinchDistance > 8 && dist > 8) {
          const rect = this.stageElement.getBoundingClientRect();
          const midX = (pts[0].x + pts[1].x) * 0.5 - rect.left;
          const midY = (pts[0].y + pts[1].y) * 0.5 - rect.top;
          this.zoomAroundScreenPoint(midX, midY, this.scale * (dist / this.lastPinchDistance));
        }
        this.lastPinchDistance = dist;
        return;
      }
    }
    if (!this.isDragging) return;
    const dx = event.clientX - this.dragStartX;
    const dy = event.clientY - this.dragStartY;
    this.panX = this.dragOriginPanX + dx;
    this.panY = this.dragOriginPanY + dy;
    this.scheduleRender();
  }

  handlePointerUp(event) {
    if (event && this.activePointers.has(event.pointerId)) {
      this.activePointers.delete(event.pointerId);
      if (this.activePointers.size < 2) {
        this.lastPinchDistance = null;
      }
    }
    if (!this.isDragging) return;
    this.isDragging = false;
    this.stageElement.classList.remove("is-panning");
  }

  zoomAroundScreenPoint(screenX, screenY, nextScale) {
    const clamped = Math.min(this.maxScale, Math.max(this.minScale, nextScale));
    const worldX = (screenX - this.panX) / this.scale;
    const worldY = (screenY - this.panY) / this.scale;
    this.scale = clamped;
    this.panX = screenX - worldX * this.scale;
    this.panY = screenY - worldY * this.scale;
    this.scheduleRender();
  }

  fitBounds(bounds, animate = true) {
    if (!bounds || bounds.width <= 0 || bounds.height <= 0) return;
    const rect = this.stageElement.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) return;

    const isCompact = rect.width < 600;
    const paddingTop = isCompact ? 56 : 66;
    const paddingSides = isCompact ? 14 : 36;
    const paddingBottom = isCompact ? 24 : 48;
    const availW = Math.max(120, rect.width - paddingSides * 2);
    const availH = Math.max(120, rect.height - paddingTop - paddingBottom);

    const targetScale = Math.min(
      1.0,
      Math.max(this.minScale, Math.min(availW / bounds.width, availH / bounds.height))
    );
    const targetPanX = paddingSides + (availW - bounds.width * targetScale) / 2 - bounds.minX * targetScale;
    const targetPanY = paddingTop + (availH - bounds.height * targetScale) / 2 - bounds.minY * targetScale;

    if (!animate) {
      this.scale = targetScale;
      this.panX = targetPanX;
      this.panY = targetPanY;
      this.applyTransformImmediate();
      return;
    }

    this.animateTo(targetPanX, targetPanY, targetScale, 240);
  }

  focusOnWorldRect(worldRect, preferredScale = 0.92) {
    const rect = this.stageElement.getBoundingClientRect();
    const targetScale = Math.min(this.maxScale, Math.max(this.minScale, preferredScale));
    const centerX = worldRect.x + worldRect.width / 2;
    const centerY = worldRect.y + worldRect.height / 2;
    const targetPanX = rect.width / 2 - centerX * targetScale;
    const targetPanY = rect.height / 2 - centerY * targetScale + 24;
    this.animateTo(targetPanX, targetPanY, targetScale, 260);
  }

  animateTo(targetPanX, targetPanY, targetScale, durationMs) {
    this.cancelAnimation();
    const startPanX = this.panX;
    const startPanY = this.panY;
    const startScale = this.scale;
    const startTime = performance.now();

    const step = (now) => {
      const t = Math.min(1, (now - startTime) / durationMs);
      // Critically damped ease-out cubic
      const eased = 1 - Math.pow(1 - t, 3);
      this.panX = startPanX + (targetPanX - startPanX) * eased;
      this.panY = startPanY + (targetPanY - startPanY) * eased;
      this.scale = startScale + (targetScale - startScale) * eased;
      this.applyTransformImmediate();
      if (t < 1) {
        this.animationState = requestAnimationFrame(step);
      } else {
        this.animationState = null;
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
      this.applyTransformImmediate();
    });
  }

  applyTransformImmediate() {
    this.worldElement.style.transform = `translate3d(${this.panX.toFixed(2)}px, ${this.panY.toFixed(2)}px, 0) scale(${this.scale.toFixed(4)})`;
    const counterScale = Math.min(1.22, Math.max(0.96, Math.pow(1 / Math.max(0.32, this.scale), 0.34)));
    this.worldElement.style.setProperty("--hud-counter-scale", counterScale.toFixed(3));

    // Update semantic zoom tier classes: <25% overview | 25-85% flow | >85% pixel inspection.
    this.stageElement.classList.remove("zoom-tier-overview", "zoom-tier-flow", "zoom-tier-inspect");
    if (this.scale < 0.25) {
      this.stageElement.classList.add("zoom-tier-overview");
    } else if (this.scale <= 0.85) {
      this.stageElement.classList.add("zoom-tier-flow");
    } else {
      this.stageElement.classList.add("zoom-tier-inspect");
    }

    if (this.onTransformChange) {
      this.onTransformChange({ panX: this.panX, panY: this.panY, scale: this.scale });
    }
  }
}

function isEditableElement(target) {
  if (!target) return false;
  const tag = target.tagName;
  return tag === "INPUT" || tag === "TEXTAREA" || target.isContentEditable;
}
