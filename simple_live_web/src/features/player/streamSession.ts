import type { Source } from "../../types/playback";
import { attachStream } from "./engine";
import { createAutoplay } from "./autoplay";

interface Events {
  sources: () => Source[];
  state: (text: string) => void;
  confirmed: (source: Source) => void;
  failure: (text: string) => void;
  autoplayBlocked: (blocked: boolean) => void;
  // Optional per-line URL refresh (Huya): fetch a fresh signed URL on fault
  // instead of rotating the connection or switching lines immediately.
  renewLine?: (failed: Source) => Promise<Source | null>;
}

// Each load owns its engine and generation. Late events cannot replace a newer stream.
export function createStreamSession(video: HTMLVideoElement, events: Events) {
  let dispose: (() => void) | undefined;
  let stopped = false,
    generation = 0;
  let active: Source | null = null,
    previous: Source | null = null;
  let proxy = false,
    settled = false,
    faulting = false,
    firstFrame = false,
    idlePaused = false;
  let lastProgress = performance.now(),
    position = -1,
    stableSince = 0;
  let healthTimer: ReturnType<typeof setTimeout> | undefined;
  const attempted = new Set<Source>();
  const renewed = new Set<string>();
  let renewing = false;
  const autoplay = createAutoplay(
    video,
    events.autoplayBlocked,
    () => !stopped && Boolean(active) && !faulting && !idlePaused,
  );

  function clearHealthTimer() {
    clearTimeout(healthTimer);
    healthTimer = undefined;
  }

  function scheduleHealthCheck() {
    clearHealthTimer();
    if (!active || faulting || idlePaused || video.paused) return;
    const check = () => {
      healthTimer = undefined;
      if (!active || faulting || idlePaused || video.paused) return;
      const remaining = 25000 - (performance.now() - lastProgress);
      if (remaining <= 0) fail();
      else healthTimer = setTimeout(check, remaining);
    };
    healthTimer = setTimeout(
      check,
      Math.max(1, 25000 - (performance.now() - lastProgress)),
    );
  }

  async function start(source: Source, useProxy: boolean) {
    const version = ++generation;
    autoplay.beginLoad();
    clearHealthTimer();
    faulting = true;
    dispose?.();
    dispose = undefined;
    video.removeAttribute("src");
    video.load();
    active = source;
    attempted.add(source);
    proxy = useProxy;
    settled = firstFrame = faulting = false;
    lastProgress = performance.now();
    position = -1;
    stableSince = 0;
    events.state(idlePaused ? "已暂停" : "缓冲中");
    try {
      const cleanup = await attachStream(
        video,
        source,
        useProxy,
        () => {
          if (version === generation) fail();
        },
        () => !stopped && version === generation,
      );
      if (stopped || version !== generation) {
        cleanup();
        return;
      }
      dispose = cleanup;
      // Renewing a signed URL must not resume playback after an idle pause.
      if (idlePaused) {
        settled = true;
        return;
      }
      await autoplay.play(
        () => !stopped && !idlePaused && version === generation,
      );
    } catch (error) {
      if (stopped || version !== generation) return;
      if (error instanceof DOMException && error.name === "NotAllowedError") {
        settled = true;
        events.state("点击播放");
      } else if (!(
        error instanceof DOMException && error.name === "AbortError"
      )) {
        fail();
      }
    }
  }
  const lineKey = (source: Source) => {
    try {
      const uri = new URL(source.url, location.href);
      return `${uri.host}${uri.pathname}`;
    } catch {
      return source.url;
    }
  };
  function fail() {
    if (stopped || !active || faulting || renewing || idlePaused) return;
    if (stableSince > 0 && performance.now() - stableSince >= 30000) {
      attempted.clear();
      renewed.clear();
      stableSince = 0;
    }
    faulting = true;
    clearHealthTimer();
    if (events.renewLine && !renewed.has(lineKey(active))) {
      renewed.add(lineKey(active));
      renewing = true;
      const version = generation;
      void events
        .renewLine(active)
        .then((fresh) => {
          renewing = false;
          if (stopped || version !== generation || idlePaused) return;
          if (fresh) {
            void start(fresh, !fresh.direct);
            return;
          }
          faulting = false;
          fail();
        })
        .catch(() => {
          renewing = false;
          if (stopped || version !== generation || idlePaused) return;
          faulting = false;
          fail();
        });
      return;
    }
    if (!proxy) {
      void start(active, true);
      return;
    }
    const next = events.sources().find((source) => !attempted.has(source));
    if (next) {
      void start(next, !next.direct);
      return;
    }
    if (previous && !attempted.has(previous)) {
      void start(previous, !previous.direct);
      return;
    }
    settled = true;
    events.state("播放失败");
    events.failure("播放失败，已尝试可用线路，请刷新取流或切换清晰度");
  }
  const playing = () => {
    if (!active || faulting) return;
    firstFrame = settled = true;
    if (!stableSince) stableSince = performance.now();
    lastProgress = performance.now();
    position = video.currentTime;
    scheduleHealthCheck();
    events.confirmed(active);
    events.state(proxy ? "播放中 · 代理" : "播放中 · 直连");
  };
  const error = () => {
    if (video.error) fail();
  };
  const play = () => {
    idlePaused = false;
    scheduleHealthCheck();
  };
  const progress = () => {
    if (video.currentTime === position) return;
    position = video.currentTime;
    lastProgress = performance.now();
  };
  const pause = () => {
    autoplay.paused();
    clearHealthTimer();
    if (settled) events.state("已暂停");
  };
  const waiting = () => {
    if (firstFrame) events.state("缓冲中");
  };
  video.addEventListener("play", play);
  video.addEventListener("playing", playing);
  video.addEventListener("timeupdate", progress);
  video.addEventListener("error", error);
  video.addEventListener("pause", pause);
  video.addEventListener("waiting", waiting);
  return {
    enableSound: autoplay.enableSound,
    cancelStartupAssistance: autoplay.cancelStartupAssistance,
    pauseForIdle() {
      idlePaused = true;
      autoplay.cancelStartupAssistance();
      clearHealthTimer();
      video.pause();
      events.state("已暂停");
    },
    load(source: Source) {
      if (source === active) return;
      if (firstFrame && active) previous = active;
      attempted.clear();
      renewed.clear();
      void start(source, !source.direct);
    },
    stop() {
      generation++;
      faulting = true;
      clearHealthTimer();
      idlePaused = false;
      renewing = false;
      renewed.clear();
      autoplay.reset();
      active = previous = null;
      dispose?.();
      dispose = undefined;
      video.removeAttribute("src");
      video.load();
      video.pause();
    },
    destroy() {
      stopped = true;
      generation++;
      autoplay.destroy();
      clearHealthTimer();
      dispose?.();
      video.removeAttribute("src");
      video.load();
      video.removeEventListener("play", play);
      video.removeEventListener("playing", playing);
      video.removeEventListener("timeupdate", progress);
      video.removeEventListener("error", error);
      video.removeEventListener("pause", pause);
      video.removeEventListener("waiting", waiting);
    },
  };
}
