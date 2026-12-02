import { useEffect, useState } from "react";
import type Artplayer from "artplayer";
export function PlaybackInfo({
  player,
  status,
}: {
  player: Artplayer | null;
  status: string;
}) {
  const [metrics, setMetrics] = useState({
    resolution: "--",
    frames: "--",
    dropped: "--",
    frameRate: "--",
    dropRate: "--",
    buffered: "--",
  });
  useEffect(() => {
    const video = player?.video;
    if (!video) return;
    let lastRead = 0;
    let sample:
      | { at: number; total: number; dropped: number; source: string }
      | undefined;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const readNow = () => {
      clearTimeout(timer);
      timer = undefined;
      const now = performance.now();
      lastRead = now;
      const quality = video.getVideoPlaybackQuality?.();
      let frameRate = "--";
      let dropRate = "--";
      if (
        quality &&
        !document.hidden &&
        !video.paused &&
        !video.ended &&
        !video.seeking &&
        !video.error &&
        video.readyState >= HTMLMediaElement.HAVE_FUTURE_DATA
      ) {
        const nextSample = {
          at: now,
          total: quality.totalVideoFrames,
          dropped: quality.droppedVideoFrames,
          source: video.currentSrc,
        };
        if (sample && sample.source === nextSample.source) {
          const elapsed = (now - sample.at) / 1000;
          const total = nextSample.total - sample.total;
          const dropped = nextSample.dropped - sample.dropped;
          if (elapsed > 0 && total >= 0 && dropped >= 0 && dropped <= total) {
            frameRate = `${((total - dropped) / elapsed).toFixed(1)} fps`;
            if (total > 0) dropRate = `${((dropped / total) * 100).toFixed(1)}%`;
          }
        }
        sample = nextSample;
      } else sample = undefined;
      const buffered = video.buffered;
      const next = {
        resolution: `${video.videoWidth} × ${video.videoHeight}`,
        frames: quality ? `${quality.totalVideoFrames}` : "--",
        dropped: quality ? `${quality.droppedVideoFrames}` : "--",
        frameRate,
        dropRate,
        buffered: buffered.length
          ? `${Math.max(0, buffered.end(buffered.length - 1) - video.currentTime).toFixed(1)} 秒`
          : "0 秒",
      };
      setMetrics((previous) =>
        previous.resolution === next.resolution &&
        previous.frames === next.frames &&
        previous.dropped === next.dropped &&
        previous.frameRate === next.frameRate &&
        previous.dropRate === next.dropRate &&
        previous.buffered === next.buffered
          ? previous
          : next,
      );
    };
    const read = () => {
      const delay = 900 - (performance.now() - lastRead);
      if (delay <= 0) readNow();
      else if (timer === undefined) timer = setTimeout(readNow, delay);
    };
    const reset = () => {
      sample = undefined;
      readNow();
    };
    readNow();
    const events = ["durationchange", "timeupdate", "progress"] as const;
    const resetEvents = [
      "emptied",
      "loadstart",
      "loadedmetadata",
      "playing",
      "waiting",
      "pause",
      "seeking",
      "seeked",
      "ended",
      "error",
    ] as const;
    for (const event of events) video.addEventListener(event, read);
    for (const event of resetEvents) video.addEventListener(event, reset);
    document.addEventListener("visibilitychange", reset);
    const observer = new ResizeObserver(read);
    observer.observe(video);
    return () => {
      clearTimeout(timer);
      for (const event of events) video.removeEventListener(event, read);
      for (const event of resetEvents) video.removeEventListener(event, reset);
      document.removeEventListener("visibilitychange", reset);
      observer.disconnect();
    };
  }, [player]);
  return (
    <dl className="playback-info">
      <dt>状态</dt>
      <dd>{status}</dd>
      <dt>分辨率</dt>
      <dd>{metrics.resolution}</dd>
      <dt title="总帧包含浏览器已呈现和丢弃的帧，并非单独的解码帧数。">
        累计总帧
      </dt>
      <dd>{metrics.frames}</dd>
      <dt>累计丢帧</dt>
      <dd>{metrics.dropped}</dd>
      <dt title="相邻采样间的呈现帧增量除以实际经过时间。">近期呈现帧率</dt>
      <dd>{metrics.frameRate}</dd>
      <dt title="相邻采样间的丢帧增量占总帧增量的比例，无法单独判断硬件解码或合成原因。">
        近期丢帧率
      </dt>
      <dd>{metrics.dropRate}</dd>
      <dt>前向缓冲</dt>
      <dd>{metrics.buffered}</dd>
    </dl>
  );
}
