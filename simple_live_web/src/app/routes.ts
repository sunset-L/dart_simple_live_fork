export type Page =
  "home" | "follow" | "category" | "mine" | "sync" | "history" | "blocked" | "accounts";
export function playbackUrl(site: string, roomId: string) {
  return `/live/${encodeURIComponent(site)}/${encodeURIComponent(roomId)}`;
}
export interface ParsedLiveLink {
  site: "bilibili" | "douyu" | "huya" | "douyin" | "kuaishou";
  roomId: string;
}
const roomIdPattern = /^[A-Za-z0-9_-]{1,100}$/;
const kuaishouRoomIdPattern = /^[A-Za-z0-9_-]{1,128}$/;
export function readPlaybackPath(
  pathname: string,
  route = "live",
): ParsedLiveLink | null {
  const segments = pathname.split("/");
  if (segments.length !== 4 || segments[0] || segments[1] !== route) return null;
  const site = segments[2];
  if (!["bilibili", "douyu", "huya", "douyin", "kuaishou"].includes(site))
    return null;
  let roomId: string;
  try {
    roomId = decodeURIComponent(segments[3]);
  } catch {
    return null;
  }
  if (
    !(site === "kuaishou" ? kuaishouRoomIdPattern : roomIdPattern).test(roomId) &&
    !(site === "douyin" && /^douyin-user:[A-Za-z0-9_-]{1,100}$/.test(roomId))
  ) return null;
  return { site: site as ParsedLiveLink["site"], roomId };
}
function hostIs(host: string, domain: string) {
  return host === domain || host.endsWith(`.${domain}`);
}
export function parseLiveLink(value: string): ParsedLiveLink | null {
  let url: URL;
  try {
    url = new URL(value.trim());
  } catch {
    return null;
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") return null;
  const host = url.hostname.toLowerCase();
  const first = url.pathname.split("/").filter(Boolean)[0] ?? "";
  if (hostIs(host, "bilibili.com") && roomIdPattern.test(first))
    return { site: "bilibili", roomId: first };
  if (hostIs(host, "douyu.com")) {
    const roomId = url.pathname.startsWith("/topic/")
      ? url.searchParams.get("rid") ?? ""
      : first;
    if (roomIdPattern.test(roomId)) return { site: "douyu", roomId };
  }
  if (hostIs(host, "huya.com") && roomIdPattern.test(first))
    return { site: "huya", roomId: first };
  if (host === "live.douyin.com" && roomIdPattern.test(first))
    return { site: "douyin", roomId: first };
  if (host === "webcast.amemv.com") {
    const reflow = url.pathname.match(/\/reflow\/([0-9]+)/);
    if (reflow) return { site: "douyin", roomId: reflow[1] };
  }
  if (!url.username && !url.password && !url.port) {
    const roomId = host === "live.kuaishou.com"
      ? url.pathname.match(/^\/u\/([A-Za-z0-9_-]{1,128})\/?$/)?.[1]
      : hostIs(host, "m.chenzhongtech.com")
        ? url.pathname.match(/^\/fw\/live\/([A-Za-z0-9_-]{1,128})\/?$/)?.[1]
        : undefined;
    if (roomId) return { site: "kuaishou", roomId };
  }
  return null;
}
export function isShortLiveLink(value: string) {
  try {
    const url = new URL(value.trim());
    return (
      (url.hostname === "b23.tv" || url.hostname === "v.douyin.com" ||
        (url.hostname === "v.kuaishou.com" && !url.username && !url.password && !url.port)) &&
      (url.protocol === "http:" || url.protocol === "https:")
    );
  } catch {
    return false;
  }
}
const playbackTabs = new Map<string, Window>();
export function openPlayback(
  site: string,
  roomId: string,
  targetWindow?: Window | null,
) {
  const key = `${site}-${roomId}`;
  for (const [name, tab] of playbackTabs) {
    if (tab.closed) playbackTabs.delete(name);
  }
  const existing = playbackTabs.get(key);
  if (existing && !existing.closed) {
    existing.focus();
    return;
  }
  const tab =
    targetWindow && !targetWindow.closed
      ? targetWindow
      : window.open(
          playbackUrl(site, roomId),
          `simple-live-${site}-${roomId}`,
        );
  if (tab) {
    if (targetWindow === tab) tab.location.replace(playbackUrl(site, roomId));
    // Live pages are same-origin. Keep the opener's real click activation
    // available for the first audible play, and avoid a second navigation.
    playbackTabs.set(key, tab);
    tab.focus();
  }
}
