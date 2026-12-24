import {
  useCallback,
  useEffect,
  useRef,
  useState,
  type RefObject,
} from "react";
import { createPortal } from "react-dom";
import { theme } from "antd";
import Artplayer from "artplayer";
import { Timer, Volume2, X } from "lucide-react";
import {
  createLiveDanmakuRenderer,
  type LiveDanmakuRenderer,
} from "../liveDanmakuRenderer";
import type { DanmakuMessage, Source, Quality } from "../../../types/playback";
import type { PlayerSettings } from "../../../stores/playerSettings";
import { createStreamSession } from "../streamSession";
import { watchIdlePlayback, type IdlePlaybackNotice } from "../idlePause";
import { PlayerControls } from "./PlayerControls";

Artplayer.FULLSCREEN_WEB_IN_BODY = false;

interface Props {
  danmakuContainer: RefObject<HTMLDivElement | null>;
  source: Source | null;
  loading: boolean;
  refreshing: boolean;
  switching: boolean;
  settings: PlayerSettings;
  messages: DanmakuMessage[];
  status: string;
  qualities: Quality[];
  quality: Quality | null;
  sources: Source[];
  onQuality: (quality: Quality) => void;
  onLine: (source: Source) => void;
  onRefresh: () => void;
  onSettings: (settings: Partial<PlayerSettings>) => void;
  onState: (status: string) => void;
  onPausedChange: (paused: boolean) => void;
  onFailure: (message: string) => void;
  onConfirmed: (source: Source) => void;
  onRenewLine?: (failed: Source) => Promise<Source | null>;
}
export function PlayerSurface(props: Props) {
  const host = useRef<HTMLDivElement>(null);
  const player = useRef<Artplayer | null>(null);
  const [controlPlayer, setControlPlayer] = useState<Artplayer | null>(null);
  const [idleNotice, setIdleNotice] = useState<IdlePlaybackNotice>(null);
  const [autoplayBlocked, setAutoplayBlocked] = useState(false);
  const renderer = useRef<LiveDanmakuRenderer | null>(null);
  const latest = useRef(props);
  latest.current = props;
  const load = useRef<(source: Source) => void>(() => {});
  const stop = useRef<() => void>(() => {});
  const enableSound = useRef<() => void>(() => {});
  const seen = useRef(0);
  const { token } = theme.useToken();
  const refreshStream = useCallback(() => {
    const art = player.current;
    if (
      !art || art.isDestroy || latest.current.refreshing || latest.current.switching
    ) return;
    art.notice.show = "正在刷新取流";
    latest.current.onRefresh();
  }, []);
  useEffect(() => {
    if (!host.current) return;
    const art = new Artplayer({
      container: host.current,
      url: "",
      isLive: true,
      lang: "zh-cn",
      autoplay: false,
      muted: false,
      volume: 0.8,
      fullscreen: true,
      fullscreenWeb: true,
      pip: true,
      hotkey: false,
      setting: false,
      aspectRatio: true,
      gesture: false,
      fastForward: false,
      autoOrientation: false,
      playsInline: true,
      theme:
        getComputedStyle(host.current).getPropertyValue("--primary").trim() ||
        "#1677ff",
    });
    const layer = art.template.$danmuku;
    layer.classList.add("stage-danmaku");
    const positionDanmaku = () => {
      const container =
        art.fullscreen || art.fullscreenWeb
          ? art.template.$player
          : (latest.current.danmakuContainer.current ?? art.template.$player);
      if (layer.parentElement !== container) container.append(layer);
    };
    art.on("fullscreen", positionDanmaku);
    art.on("fullscreenWeb", positionDanmaku);
    positionDanmaku();
    player.current = art;
    setControlPlayer(art);
    art.loading.show = latest.current.loading;
    // Suppress the library's click-to-pause and double-click native fullscreen.
    art.proxy(
      art.video,
      "click",
      (event) => {
        event.stopImmediatePropagation();
        art.controls.show = true;
      },
      true,
    );
    art.proxy(
      art.video,
      "dblclick",
      (event) => {
        event.preventDefault();
        event.stopImmediatePropagation();
        if (!art.fullscreen) art.fullscreenWeb = !art.fullscreenWeb;
      },
      true,
    );
    renderer.current = createLiveDanmakuRenderer(
      art,
      layer,
      latest.current.settings,
    );
    const session = createStreamSession(art.video, {
      sources: () => latest.current.sources,
      state: (text) => latest.current.onState(text),
      confirmed: (source) => latest.current.onConfirmed(source),
      failure: (text) => latest.current.onFailure(text),
      autoplayBlocked: setAutoplayBlocked,
      renewLine: latest.current.onRenewLine
        ? (target) => latest.current.onRenewLine!(target)
        : undefined,
    });
    const stopIdleWatch = watchIdlePlayback(
      art.video,
      setIdleNotice,
      session.pauseForIdle,
    );
    const playbackEvents = ["play", "pause", "ended", "emptied"];
    const updatePaused = () => latest.current.onPausedChange(art.video.paused);
    for (const event of playbackEvents)
      art.video.addEventListener(event, updatePaused);
    updatePaused();
    load.current = session.load;
    stop.current = session.stop;
    enableSound.current = session.enableSound;
    const acceptsHotkey = (event: KeyboardEvent) => !(
      event.ctrlKey || event.metaKey || event.altKey ||
      /INPUT|TEXTAREA|SELECT|BUTTON|A/.test(
        (event.target as HTMLElement)?.tagName ?? "",
      ) || (event.target as HTMLElement)?.isContentEditable
    );
    const manualInput = (event: Event) => {
      if (!event.isTrusted) return;
      const target = event.target instanceof Element ? event.target : null;
      const control = target?.closest(
        ".art-control-playAndPause, .art-control-volume, .art-state",
      );
      const shortcut = event instanceof KeyboardEvent && acceptsHotkey(event) &&
        (event.code === "Space" || event.code === "KeyM");
      if ((control && art.template.$player.contains(control)) || shortcut)
        session.cancelStartupAssistance();
    };
    const manualEvents = [
      "pointerdown", "mousedown", "click", "wheel", "keydown", "touchend",
    ];
    // Register before startup's capture listeners, including ArtPlayer inputs
    // which stop propagation. Do not consume or alter the original operation.
    for (const event of manualEvents)
      window.addEventListener(event, manualInput, { capture: true, passive: true });
    const keys = (event: KeyboardEvent) => {
      if (!acceptsHotkey(event)) return;
      if (event.code === "Space") {
        event.preventDefault();
        art.toggle();
      }
      if (event.code === "KeyF" && !art.fullscreen)
        art.fullscreenWeb = !art.fullscreenWeb;
      if (event.code === "Escape" && art.fullscreenWeb)
        art.fullscreenWeb = false;
      if (event.code === "KeyM") art.muted = !art.muted;
      if (
        event.code === "KeyR" && !event.isComposing && !event.defaultPrevented
      ) {
        event.preventDefault();
        if (!event.repeat) refreshStream();
      }
    };
    document.addEventListener("keydown", keys);
    return () => {
      stopIdleWatch();
      for (const event of manualEvents)
        window.removeEventListener(event, manualInput, true);
      for (const event of playbackEvents)
        art.video.removeEventListener(event, updatePaused);
      latest.current.onPausedChange(true);
      session.destroy();
      if (art.fullscreenWeb) art.fullscreenWeb = false;
      document.removeEventListener("keydown", keys);
      renderer.current?.destroy();
      renderer.current = null;
      player.current = null;
      art.off("fullscreen", positionDanmaku);
      art.off("fullscreenWeb", positionDanmaku);
      art.destroy(false);
      layer.remove();
    };
  }, []);
  useEffect(() => {
    if (player.current && !player.current.isDestroy)
      player.current.theme = token.colorPrimary;
  }, [token.colorPrimary, controlPlayer]);
  useEffect(() => {
    if (props.source) load.current(props.source);
    else stop.current();
  }, [props.source]);
  useEffect(() => {
    if (!props.source && player.current)
      player.current.loading.show = props.loading;
  }, [props.loading, props.source]);
  useEffect(() => {
    renderer.current?.configure(props.settings);
  }, [props.settings]);
  useEffect(() => {
    const live = renderer.current;
    if (!live) return;
    const messages: DanmakuMessage[] = [];
    for (const message of props.messages) {
      if ((message.id ?? 0) <= seen.current) continue;
      seen.current = message.id ?? seen.current;
      if (
        props.settings.enabled &&
        !document.hidden &&
        !player.current?.video.paused
      ) messages.push(message);
    }
    if (messages.length) live.emit(messages);
  }, [props.messages, props.settings.enabled]);
  return (
    <>
      <div className="player-surface" ref={host} />
      {controlPlayer && autoplayBlocked &&
        createPortal(
          <button
            type="button"
            className="player-autoplay-notice"
            onClick={(event) => {
              event.stopPropagation();
              enableSound.current();
            }}
          >
            <Volume2 size={20} aria-hidden="true" />
            <span>操作鼠标或键盘尝试开声，点击此处开启声音</span>
          </button>,
          controlPlayer.template.$player,
        )}
      {controlPlayer && idleNotice !== null &&
        createPortal(
          <div
            className={`player-idle-notice${idleNotice.type === "paused" ? " is-paused" : ""}`}
            role={idleNotice.type === "paused" ? "status" : "timer"}
          >
            <Timer size={20} aria-hidden="true" />
            {idleNotice.type === "countdown" ? (
              <>
                <strong>{idleNotice.seconds}</strong>
                <span>秒后暂停直播</span>
              </>
            ) : (
              <>
                <span>长时间无操作已暂停</span>
                <button
                  type="button"
                  className="player-idle-notice-close"
                  aria-label="关闭暂停提示"
                  title="关闭暂停提示"
                  onClick={(event) => {
                    event.stopPropagation();
                    setIdleNotice(null);
                  }}
                >
                  <X size={18} aria-hidden="true" />
                </button>
              </>
            )}
          </div>,
          controlPlayer.template.$player,
        )}
      {controlPlayer && (
        <PlayerControls
          key={controlPlayer.id}
          player={controlPlayer}
          status={props.status}
          switching={props.switching}
          refreshing={props.refreshing}
          quality={props.quality}
          qualities={props.qualities}
          source={props.source}
          sources={props.sources}
          settings={props.settings}
          onRefresh={refreshStream}
          onQuality={props.onQuality}
          onLine={props.onLine}
          onSettings={props.onSettings}
        />
      )}
    </>
  );
}
