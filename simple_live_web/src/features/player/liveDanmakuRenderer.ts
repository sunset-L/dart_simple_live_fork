import type Artplayer from "artplayer";
import type { DanmakuMessage } from "../../types/playback";
import type { PlayerSettings } from "../../stores/playerSettings";
import { normalizeDanmakuColor } from "../danmaku/color";
import { appendMessage, parseMessage, type MessagePart } from "../danmaku/emotes";

const lineHeight = 1.125;
const countScale = 1.28;
const countPulseMs = 280;

interface Box {
  width: number;
  height: number;
}

interface MessageBox extends Box {
  lastLineWidth: number;
}

interface DanmakuBox extends Box {
  verticalGap: number;
  countRight: number;
  contentRight: number;
}

interface QueuedDanmaku {
  message: DanmakuMessage;
  progress: number;
  parts?: MessagePart[];
  repeat?: { key: string; expiresAt: number; count: number; pulse: boolean };
  active?: ActiveDanmaku;
}

interface ActiveDanmaku extends DanmakuBox {
  queued: QueuedDanmaku;
  element: HTMLDivElement;
  animation?: Animation;
  countElement?: HTMLSpanElement;
  countAnimation?: Animation;
  countStartsAt?: number;
  top: number;
  startX: number;
  startedAt: number;
  speed: number;
  endsAt: number;
}

export interface LiveDanmakuRenderer {
  configure: (settings: PlayerSettings) => void;
  emit: (messages: readonly DanmakuMessage[]) => void;
  destroy: () => void;
}

// Live messages have no seekable history. Retain only queued and visible items,
// and let the compositor move them without a per-frame JS/layout loop.
export function createLiveDanmakuRenderer(
  art: Artplayer,
  layer: HTMLElement,
  initialSettings: PlayerSettings,
): LiveDanmakuRenderer {
  const fontFamily = 'SimHei, "Microsoft JhengHei", Arial, Helvetica, sans-serif';
  const video = art.video;
  const context = document.createElement("canvas").getContext("2d");
  const measurements = new Map<string, MessageBox>();
  const countMeasurements = new Map<string, { width: number; pulseWidth: number }>();
  const repeatGroups = new Map<string, QueuedDanmaku>();
  const active = new Set<ActiveDanmaku>();
  let pending: QueuedDanmaku[] = [];
  let pendingIndex = 0;
  let settings = initialSettings;
  let width = layer.clientWidth;
  let height = layer.clientHeight;
  let fontSize = settings.size;
  let running = false;
  let playing = !video.paused && !video.ended && video.readyState >= 3;
  let elapsed = 0;
  let resumedAt = 0;
  let destroyed = false;
  let frame: number | undefined;
  let timer: number | undefined;
  let nextRow = 0;
  let probe: HTMLDivElement | undefined;

  const clock = () => elapsed + (running ? performance.now() - resumedAt : 0);

  function cancelScheduled() {
    if (frame !== undefined) window.cancelAnimationFrame(frame);
    window.clearTimeout(timer);
    frame = timer = undefined;
  }

  function schedule(delay = 0) {
    if (
      destroyed || !running || pendingIndex >= pending.length || !width || !height
    ) return;
    if (frame !== undefined || timer !== undefined) return;
    if (delay > 0) {
      timer = window.setTimeout(() => {
        timer = undefined;
        schedule();
      }, Math.ceil(delay));
    } else frame = window.requestAnimationFrame(flush);
  }

  function updateTypography() {
    fontSize = Math.round(
      Math.min(Math.max(settings.size, 12), Math.max(height, 12)),
    );
    layer.style.fontFamily = fontFamily;
    layer.style.fontSize = `${fontSize}px`;
    layer.style.fontWeight = String(settings.weight * 100);
    layer.style.lineHeight = String(lineHeight);
    layer.style.opacity = "1";
    for (const item of active) item.element.style.opacity = String(settings.opacity);
    layer.style.visibility = settings.enabled ? "visible" : "hidden";
    layer.style.setProperty("--danmaku-stroke-width", `${settings.strokeWidth}px`);
    layer.style.setProperty(
      "--danmaku-vertical-gap", `${settings.verticalGap / 2}px`,
    );
    layer.style.setProperty(
      "--danmaku-horizontal-gap", `${settings.horizontalGap / 2}px`,
    );
    if (context)
      context.font = `${settings.weight * 100} ${fontSize}px ${fontFamily}`;
    measurements.clear();
    countMeasurements.clear();
  }

  function messageParts(queued: QueuedDanmaku) {
    const { message } = queued;
    return queued.parts ??= parseMessage(message.siteId, message.message);
  }

  function measurementProbe() {
    if (!probe) {
      probe = document.createElement("div");
      probe.style.visibility = "hidden";
      probe.style.willChange = "auto";
      layer.append(probe);
    }
    return probe;
  }

  function measureMessage(queued: QueuedDanmaku): MessageBox {
    const { message } = queued;
    const key = JSON.stringify([message.siteId, message.message]);
    const cached = measurements.get(key);
    if (cached) return cached;
    const text = message.message;
    const parts = messageParts(queued);
    const lines = text.split(/\r\n?|\n/);
    let textWidth = 0;
    let lastLineWidth = 0;
    if (context) {
      let lineWidth = 0;
      for (const part of parts) {
        // Overlay images occupy exactly one em before they finish loading.
        if (part.type === "emote") lineWidth += fontSize;
        else {
          const fragments = part.text.split(/\r\n?|\n/);
          for (let index = 0; index < fragments.length; index++) {
            if (index > 0) {
              textWidth = Math.max(textWidth, lineWidth);
              lineWidth = 0;
            }
            lineWidth += context.measureText(fragments[index]).width;
          }
        }
      }
      textWidth = Math.max(textWidth, lineWidth);
      lastLineWidth = lineWidth;
    } else {
      // Canvas may be unavailable in a restricted browser. This fallback is
      // measured once per distinct text, never from moving on-screen items.
      const temporary = measurementProbe();
      appendMessage(temporary, parts);
      const end = document.createElement("span");
      end.style.display = "inline-block";
      temporary.append(end);
      textWidth = temporary.clientWidth - settings.horizontalGap;
      lastLineWidth = end.offsetLeft - settings.horizontalGap / 2;
    }
    const result = {
      width: Math.ceil(textWidth),
      height: lines.length * fontSize * lineHeight,
      lastLineWidth: Math.ceil(lastLineWidth),
    };
    if (measurements.size >= 1024)
      measurements.delete(measurements.keys().next().value!);
    measurements.set(key, result);
    return result;
  }

  function measureCount(label: string) {
    const cached = countMeasurements.get(label);
    if (cached) return cached;
    let textWidth: number;
    if (context) textWidth = context.measureText(label).width;
    else {
      const temporary = measurementProbe();
      temporary.textContent = label;
      textWidth = temporary.clientWidth - settings.horizontalGap;
    }
    // Include the left margin of the inline count and room for its outline.
    const padding = fontSize * 0.2 + settings.strokeWidth;
    const measured = {
      width: Math.ceil(textWidth) + padding,
      pulseWidth: Math.ceil(textWidth * countScale) + padding,
    };
    if (countMeasurements.size >= 128) countMeasurements.clear();
    countMeasurements.set(label, measured);
    return measured;
  }

  function measure(queued: QueuedDanmaku): DanmakuBox {
    const body = measureMessage(queued);
    const repeat = queued.repeat;
    const canGrow = repeat && repeatGroups.get(repeat.key) === queued &&
      repeat.expiresAt > performance.now();
    const count = repeat && repeat.count > 1 ? measureCount(`×${repeat.count}`) : undefined;
    const reserve = Math.max(count?.pulseWidth ?? 0, canGrow ? measureCount("×888").pulseWidth : 0);
    const inset = settings.horizontalGap / 2;
    const verticalGap = Math.max(settings.verticalGap, reserve > 0
      ? (fontSize * lineHeight + 2 * settings.strokeWidth) * (countScale - 1)
      : 0,
    );
    return {
      width: Math.max(body.width, reserve > 0 ? body.lastLineWidth + reserve : 0) +
        settings.horizontalGap,
      height: body.height + verticalGap,
      verticalGap,
      countRight: count ? body.lastLineWidth + count.pulseWidth + inset : 0,
      contentRight: inset + Math.max(
        body.width + settings.strokeWidth / 2,
        count ? body.lastLineWidth + count.width : 0,
      ),
    };
  }

  function cancelMotion(item: ActiveDanmaku) {
    if (item.animation) {
      item.animation.onfinish = null;
      item.animation.cancel();
    }
  }

  function cancelCountAnimation(item: ActiveDanmaku) {
    if (item.countAnimation) {
      item.countAnimation.onfinish = null;
      item.countAnimation.cancel();
    }
    item.countAnimation = undefined;
    item.countStartsAt = undefined;
  }

  function forgetGroup(queued: QueuedDanmaku) {
    const repeat = queued.repeat;
    if (repeat && repeatGroups.get(repeat.key) === queued)
      repeatGroups.delete(repeat.key);
  }

  function positionX(item: ActiveDanmaku, time: number) {
    return item.startX - (time - item.startedAt) * item.speed;
  }

  function remove(item: ActiveDanmaku) {
    cancelMotion(item);
    cancelCountAnimation(item);
    item.element.remove();
    active.delete(item);
    item.queued.active = undefined;
    forgetGroup(item.queued);
  }

  function updateCount(item: ActiveDanmaku, time: number) {
    const repeat = item.queued.repeat;
    if (!repeat || repeat.count === 1) return;
    let badge = item.countElement;
    if (!badge) {
      badge = document.createElement("span");
      badge.className = "danmaku-repeat-count";
      item.countElement = badge;
      item.element.append(badge);
    }
    const label = `×${repeat.count}`;
    if (badge.textContent !== label) badge.textContent = label;
    if (!repeat.pulse) return;
    repeat.pulse = false;
    cancelCountAnimation(item);

    // Let the whole count enter the viewport before starting its pulse.
    const delay = Math.max(0, (positionX(item, time) + item.countRight - width) / item.speed);
    const animation = badge.animate(
      [
        { transform: "scale(1)", easing: "ease-out" },
        { transform: `scale(${countScale})`, offset: 0.3, easing: "ease-out" },
        { transform: "scale(1)" },
      ],
      { delay, duration: countPulseMs },
    );
    item.countAnimation = animation;
    item.countStartsAt = time + delay;
    animation.currentTime = Math.max(0, clock() - time);
    if (!running) animation.pause();
    animation.onfinish = () => {
      if (item.countAnimation !== animation) return;
      item.countAnimation = undefined;
      item.countStartsAt = undefined;
    };
  }

  function animate(item: ActiveDanmaku, x: number, time: number) {
    cancelMotion(item);
    item.startX = x;
    item.startedAt = time;
    item.speed = (width + item.width) / (settings.duration * 1000);
    const remaining = Math.max(0, (x + item.width) / item.speed);
    item.endsAt = time + remaining;
    item.element.style.top = `${item.top}px`;
    item.element.style.width = `${item.width - settings.horizontalGap}px`;
    item.element.style.height = `${item.height - item.verticalGap}px`;
    item.element.style.paddingBlock = item.verticalGap === settings.verticalGap
      ? "" : `${item.verticalGap / 2}px`;
    item.animation = item.element.animate(
      [
        { transform: `translate3d(${x}px, 0, 0)` },
        { transform: `translate3d(${-item.width}px, 0, 0)` },
      ],
      { duration: remaining, easing: "linear", fill: "forwards" },
    );
    item.animation.currentTime = Math.max(0, clock() - time);
    if (!running) item.animation.pause();
    item.animation.onfinish = () => {
      if (destroyed || !active.has(item)) return;
      remove(item);
      schedule();
    };
  }

  function topMargin() {
    return Math.min(
      settings.topMargin,
      Math.max(0, height * settings.area - fontSize * 1.2),
    );
  }

  function placement(
    box: Box,
    time: number,
    x = width,
    preferredTop?: number,
  ) {
    const top = topMargin();
    const maxTop = Math.max(top, height * settings.area - box.height);
    if (!settings.antiOverlap) {
      const rows = Math.max(1, Math.floor((maxTop - top) / box.height) + 1);
      return {
        top: preferredTop === undefined
          ? top + (nextRow++ % rows) * box.height
          : Math.min(maxTop, Math.max(top, preferredTop)),
        delay: 0,
      };
    }
    const tops = new Set([top]);
    for (const item of active) {
      const below = item.top + item.height;
      if (below >= top && below <= maxTop) tops.add(below);
    }
    const candidates = [...tops].sort((left, right) => left - right);
    if (preferredTop !== undefined) {
      const preferred = Math.min(maxTop, Math.max(top, preferredTop));
      candidates.unshift(preferred);
    }
    const speed = (width + box.width) / (settings.duration * 1000);
    let delay = Infinity;
    for (const candidate of candidates) {
      let wait = 0;
      for (const item of active) {
        if (
          candidate >= item.top + item.height ||
          candidate + box.height <= item.top
        ) continue;
        const left = positionX(item, time);
        const right = left + item.width;
        // Keep both the current boxes and their remaining paths disjoint.
        // The second case lets resized, partly visible text stay ahead.
        if (
          (x >= right && x / speed >= right / item.speed) ||
          (x + box.width <= left &&
            (x + box.width) / speed <= left / item.speed)
        ) continue;
        // A queued item is stationary. It can enter once the prior item has
        // enough headway, or once that item has completely left the screen.
        wait = Math.max(
          wait,
          Math.min(
            item.endsAt - time,
            Math.max((right - x) / item.speed, right / item.speed - x / speed),
          ) + 1,
        );
      }
      if (wait <= 0) return { top: candidate, delay: 0 };
      delay = Math.min(delay, wait);
    }
    return { top: undefined, delay };
  }

  function flush() {
    frame = undefined;
    if (!running || destroyed) return;
    const time = clock();
    for (const item of active) if (item.endsAt <= time) remove(item);
    const deadline = performance.now() + 4;
    while (pendingIndex < pending.length) {
      const queued = pending[pendingIndex];
      const box = measure(queued);
      const x = width - queued.progress * (width + box.width);
      const startedAt = clock();
      const position = placement(box, startedAt, x);
      if (position.top === undefined) {
        // Wait on the oldest message instead of rescanning blocked history
        // every frame. Later arrivals cannot starve an unprocessed tail.
        schedule(position.delay);
        return;
      }
      const element = document.createElement("div");
      appendMessage(element, messageParts(queued));
      element.style.color = normalizeDanmakuColor(queued.message.color);
      element.style.opacity = String(settings.opacity);
      layer.append(element);
      const item: ActiveDanmaku = {
        ...box,
        queued,
        element,
        top: position.top,
        startX: x,
        startedAt,
        speed: 0,
        endsAt: 0,
      };
      queued.active = item;
      active.add(item);
      animate(item, x, startedAt);
      updateCount(item, startedAt);
      pendingIndex++;
      if (pendingIndex === pending.length) {
        pending = [];
        pendingIndex = 0;
      } else if (pendingIndex >= 1024 && pendingIndex >= pending.length / 2) {
        pending = pending.slice(pendingIndex);
        pendingIndex = 0;
      }
      if (performance.now() >= deadline) break;
    }
    schedule();
  }

  function syncPlayback() {
    const shouldRun = playing && !document.hidden && settings.enabled;
    if (running === shouldRun) return;
    if (shouldRun) {
      resumedAt = performance.now();
      running = true;
      const time = clock();
      for (const item of active) {
        if (item.animation) {
          item.animation.currentTime = Math.max(0, time - item.startedAt);
          item.animation.play();
        }
        item.countAnimation?.play();
      }
      schedule();
    } else {
      elapsed = clock();
      running = false;
      cancelScheduled();
      for (const item of active) {
        item.animation?.pause();
        item.countAnimation?.pause();
      }
    }
  }

  function reflow(nextWidth = width, nextHeight = height) {
    const time = clock();
    const positions = [...active].map((item) => ({
      item,
      progress: Math.min(
        1,
        Math.max(
          0,
          (width - positionX(item, time)) / (width + item.width),
        ),
      ),
    }));
    for (const { item } of positions) cancelMotion(item);
    active.clear();
    width = nextWidth;
    height = nextHeight;
    updateTypography();
    cancelScheduled();
    const deferred: QueuedDanmaku[] = [];
    for (const { item, progress } of positions) {
      if (progress >= 1) {
        remove(item);
        continue;
      }
      const { queued } = item;
      if (item.countStartsAt !== undefined && item.countStartsAt > time) {
        if (queued.repeat) queued.repeat.pulse = true;
        cancelCountAnimation(item);
      }
      const box = measure(queued);
      const x = width - progress * (width + box.width);
      const position = placement(box, time, x, item.top);
      if (!width || !height || position.top === undefined) {
        cancelCountAnimation(item);
        item.element.remove();
        queued.active = undefined;
        queued.progress = progress;
        deferred.push(queued);
        continue;
      }
      Object.assign(item, box);
      item.top = position.top;
      item.element.style.opacity = String(settings.opacity);
      active.add(item);
      animate(item, x, time);
      updateCount(item, time);
    }
    // Preserve the traversed path for rows that no longer fit after resizing;
    // resume them in a safe lane without deleting or replaying their text.
    pending = deferred.concat(pending.slice(pendingIndex));
    pendingIndex = 0;
    schedule();
  }

  const onPlaying = () => {
    playing = true;
    syncPlayback();
  };
  const onPause = () => {
    playing = false;
    syncPlayback();
  };
  const onEnded = () => {
    onPause();
    repeatGroups.clear();
  };
  const onEmptied = () => {
    onEnded();
    pending = [];
    pendingIndex = 0;
    for (const item of active) remove(item);
    elapsed = 0;
  };
  art.on("video:playing", onPlaying);
  art.on("video:pause", onPause);
  art.on("video:waiting", onPause);
  art.on("video:ended", onEnded);
  art.on("video:emptied", onEmptied);
  document.addEventListener("visibilitychange", syncPlayback);
  const observer = new ResizeObserver(([entry]) => {
    if (destroyed || !entry) return;
    const nextWidth = Math.round(entry.contentRect.width);
    const nextHeight = Math.round(entry.contentRect.height);
    if (nextWidth !== width || nextHeight !== height) reflow(nextWidth, nextHeight);
  });
  observer.observe(layer);
  updateTypography();
  syncPlayback();

  return {
    configure(nextSettings) {
      if (destroyed) return;
      const layoutChanged = ([
        "size", "weight", "duration", "area", "topMargin", "verticalGap",
        "horizontalGap", "antiOverlap",
      ] as const).some((key) => settings[key] !== nextSettings[key]) ||
        (settings.strokeWidth !== nextSettings.strokeWidth &&
          [...active].some((item) => item.queued.repeat !== undefined));
      if (!nextSettings.enabled || settings.mergeDuplicates !== nextSettings.mergeDuplicates ||
        settings.mergeWindowSeconds !== nextSettings.mergeWindowSeconds) {
        repeatGroups.clear();
      }
      settings = nextSettings;
      if (layoutChanged) reflow();
      else updateTypography();
      syncPlayback();
      schedule();
    },
    emit(messages) {
      if (destroyed || !settings.enabled || document.hidden) return;
      const windowMs = settings.mergeDuplicates && !video.ended
        ? settings.mergeWindowSeconds * 1000 : 0;
      const receivedAt = windowMs > 0 ? performance.now() : 0;
      const time = clock();
      if (windowMs > 0) {
        // Expiration order matches insertion order until the settings change.
        for (const [key, queued] of repeatGroups) {
          if (queued.repeat && queued.repeat.expiresAt > receivedAt) break;
          repeatGroups.delete(key);
        }
      }
      let updated: Set<ActiveDanmaku> | undefined;
      for (const message of messages) {
        if (!message.message.trim()) continue;
        const queued: QueuedDanmaku = { message, progress: 0 };
        if (windowMs > 0) {
          const key = JSON.stringify(messageParts(queued).map((part) =>
            part.type === "emote" ? ["emote", part.src] : ["text", part.text],
          ));
          const existing = repeatGroups.get(key);
          if (existing?.repeat) {
            const item = existing.active;
            if (!item || positionX(item, time) + item.contentRight > 0) {
              existing.repeat.count++;
              existing.repeat.pulse = true;
              if (item) (updated ??= new Set()).add(item);
              continue;
            }
            forgetGroup(existing);
          }
          queued.repeat = { key, expiresAt: receivedAt + windowMs, count: 1, pulse: false };
          repeatGroups.set(key, queued);
        }
        pending.push(queued);
      }
      if (updated) {
        let needsReflow = false;
        for (const item of updated) {
          const box = measure(item.queued);
          item.countRight = box.countRight;
          item.contentRight = box.contentRight;
          needsReflow ||= box.width > item.width || box.height > item.height;
        }
        if (needsReflow) reflow();
        else for (const item of updated) updateCount(item, time);
      }
      schedule();
    },
    destroy() {
      destroyed = true;
      cancelScheduled();
      observer.disconnect();
      art.off("video:playing", onPlaying);
      art.off("video:pause", onPause);
      art.off("video:waiting", onPause);
      art.off("video:ended", onEnded);
      art.off("video:emptied", onEmptied);
      document.removeEventListener("visibilitychange", syncPlayback);
      pending = [];
      pendingIndex = 0;
      for (const item of active) remove(item);
      repeatGroups.clear();
      measurements.clear();
      countMeasurements.clear();
      probe?.remove();
    },
  };
}
