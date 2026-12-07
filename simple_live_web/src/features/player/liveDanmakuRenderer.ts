import type Artplayer from "artplayer";
import type { DanmakuMessage } from "../../types/playback";
import type { PlayerSettings } from "../../stores/playerSettings";
import { normalizeDanmakuColor } from "../danmaku/color";
import { appendMessage, parseMessage } from "../danmaku/emotes";

interface Box {
  width: number;
  height: number;
}

interface QueuedDanmaku {
  message: DanmakuMessage;
  progress: number;
}

interface ActiveDanmaku extends Box {
  message: DanmakuMessage;
  element: HTMLDivElement;
  animation?: Animation;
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
  const measurements = new Map<string, Box>();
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
    layer.style.lineHeight = "1.125";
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
  }

  function measure(message: DanmakuMessage): Box {
    const key = JSON.stringify([message.siteId, message.message]);
    const cached = measurements.get(key);
    if (cached) return cached;
    const text = message.message;
    const parts = parseMessage(message.siteId, text);
    const lines = text.split(/\r\n?|\n/);
    let textWidth = 0;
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
    } else {
      // Canvas may be unavailable in a restricted browser. This fallback is
      // measured once per distinct text, never from moving on-screen items.
      if (!probe) {
        probe = document.createElement("div");
        probe.style.visibility = "hidden";
        probe.style.willChange = "auto";
        layer.append(probe);
      }
      appendMessage(probe, parts);
      textWidth = probe.clientWidth - settings.horizontalGap;
    }
    const result = {
      width: Math.ceil(textWidth) + settings.horizontalGap,
      height: lines.length * fontSize * 1.125 + settings.verticalGap,
    };
    if (measurements.size >= 1024)
      measurements.delete(measurements.keys().next().value!);
    measurements.set(key, result);
    return result;
  }

  function remove(item: ActiveDanmaku) {
    if (item.animation) {
      item.animation.onfinish = null;
      item.animation.cancel();
    }
    item.element.remove();
    active.delete(item);
  }

  function animate(item: ActiveDanmaku, x: number, time: number) {
    if (item.animation) {
      item.animation.onfinish = null;
      item.animation.cancel();
    }
    item.startX = x;
    item.startedAt = time;
    item.speed = (width + item.width) / (settings.duration * 1000);
    const remaining = Math.max(0, (x + item.width) / item.speed);
    item.endsAt = time + remaining;
    item.element.style.top = `${item.top}px`;
    item.element.style.width = `${item.width - settings.horizontalGap}px`;
    item.element.style.height = `${item.height - settings.verticalGap}px`;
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
        const left = item.startX - (time - item.startedAt) * item.speed;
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
      const box = measure(queued.message);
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
      appendMessage(
        element, parseMessage(queued.message.siteId, queued.message.message),
      );
      element.style.color = normalizeDanmakuColor(queued.message.color);
      element.style.opacity = String(settings.opacity);
      layer.append(element);
      const item: ActiveDanmaku = {
        ...box,
        message: queued.message,
        element,
        top: position.top,
        startX: x,
        startedAt,
        speed: 0,
        endsAt: 0,
      };
      active.add(item);
      animate(item, x, startedAt);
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
        if (!item.animation) continue;
        item.animation.currentTime = Math.max(0, time - item.startedAt);
        item.animation.play();
      }
      schedule();
    } else {
      elapsed = clock();
      running = false;
      cancelScheduled();
      for (const item of active) item.animation?.pause();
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
          (width - item.startX + (time - item.startedAt) * item.speed) /
            (width + item.width),
        ),
      ),
    }));
    for (const { item } of positions) {
      if (item.animation) {
        item.animation.onfinish = null;
        item.animation.cancel();
      }
    }
    active.clear();
    width = nextWidth;
    height = nextHeight;
    updateTypography();
    cancelScheduled();
    const deferred: QueuedDanmaku[] = [];
    for (const { item, progress } of positions) {
      if (progress >= 1) {
        item.element.remove();
        continue;
      }
      const box = measure(item.message);
      const x = width - progress * (width + box.width);
      const position = placement(box, time, x, item.top);
      if (!width || !height || position.top === undefined) {
        item.element.remove();
        deferred.push({ message: item.message, progress });
        continue;
      }
      item.width = box.width;
      item.height = box.height;
      item.top = position.top;
      item.element.style.opacity = String(settings.opacity);
      active.add(item);
      animate(item, x, time);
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
  const onEmptied = () => {
    onPause();
    pending = [];
    pendingIndex = 0;
    for (const item of active) remove(item);
    elapsed = 0;
  };
  art.on("video:playing", onPlaying);
  art.on("video:pause", onPause);
  art.on("video:waiting", onPause);
  art.on("video:ended", onPause);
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
      ] as const).some((key) => settings[key] !== nextSettings[key]);
      settings = nextSettings;
      if (layoutChanged) reflow();
      else updateTypography();
      syncPlayback();
      schedule();
    },
    emit(messages) {
      if (destroyed || !settings.enabled || document.hidden) return;
      for (const message of messages)
        if (message.message.trim()) pending.push({ message, progress: 0 });
      schedule();
    },
    destroy() {
      destroyed = true;
      cancelScheduled();
      observer.disconnect();
      art.off("video:playing", onPlaying);
      art.off("video:pause", onPause);
      art.off("video:waiting", onPause);
      art.off("video:ended", onPause);
      art.off("video:emptied", onEmptied);
      document.removeEventListener("visibilitychange", syncPlayback);
      pending = [];
      pendingIndex = 0;
      for (const item of active) remove(item);
      measurements.clear();
      probe?.remove();
    },
  };
}
