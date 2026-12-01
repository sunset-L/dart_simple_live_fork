import { useEffect, useRef } from "react";

/** Keep an active player awake, even when its danmaku connection is unavailable. */
export function usePlaybackActivity(active: boolean, onRestart: () => void) {
  const instance = useRef<string | null>(null);
  const enteredAt = useRef(Date.now());
  const restart = useRef(onRestart);
  useEffect(() => {
    restart.current = onRestart;
  }, [onRestart]);

  useEffect(() => {
    if (!active) return;
    let stopped = false;
    let retry = 0;
    let socket: WebSocket | null = null;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const connect = () => {
      if (stopped) return;
      socket = new WebSocket(
        `${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/ws/activity`,
      );
      socket.onmessage = (event) => {
        if (stopped) return;
        try {
          const value: unknown = JSON.parse(event.data);
          if (
            typeof value !== "object" ||
            value === null ||
            !("instance" in value) ||
            typeof value.instance !== "string"
          )
            return;
          retry = 0;
          const changed = instance.current === null
            ? Date.now() - enteredAt.current >= 60000
            : instance.current !== value.instance;
          instance.current = value.instance;
          // Sleep clears backend proxy tokens; refresh sources on the next play.
          if (changed) restart.current();
        } catch {
          // An invalid lease reply must not interrupt playback.
        }
      };
      socket.onclose = () => {
        if (!stopped)
          timer = setTimeout(connect, Math.min(1000 * 2 ** retry++, 30000));
      };
    };
    connect();
    return () => {
      stopped = true;
      clearTimeout(timer);
      socket?.close();
    };
  }, [active]);
}
