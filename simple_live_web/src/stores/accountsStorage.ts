import { useEffect, useSyncExternalStore } from "react";
import { get, post } from "../services/apiClient";
import type {
  AccountCredentials,
  AccountSite,
  AccountSummary,
  BrowserLoginSession,
  DouyinAuthorizationUse,
  QrResult,
  QrSession,
} from "../types/accounts";

const listeners = new Set<() => void>();
let cached = { data: null as AccountSummary | null, error: "" };
let generation = 0;
let accountQueue: Promise<void> = Promise.resolve();
let refreshing: Promise<AccountSummary> | undefined;

// 读取与写入共用队列：后发请求失败不能丢弃先前成功写入的 revision。
// 调用方提供的预期版本保持不变，不能在排队期间偷偷改用最新版本。
function orderedAccount<T>(action: () => Promise<T>): Promise<T> {
  const result = accountQueue.then(action);
  accountQueue = result.then(() => {}, () => {});
  return result;
}
export function acceptAccounts(data: AccountSummary) {
  generation++;
  cached = { data, error: "" };
  listeners.forEach((listener) => listener());
}
export function refreshAccounts(): Promise<AccountSummary> {
  if (refreshing) return refreshing;
  const request = orderedAccount(async () => {
    const started = generation;
    try {
      const data = await get<AccountSummary>("accounts");
      if (started === generation) acceptAccounts(data);
      return cached.data ?? data;
    } catch (error) {
      if (started === generation) {
        cached = { ...cached, error: error instanceof Error ? error.message : "账号读取失败" };
        listeners.forEach((listener) => listener());
      }
      throw error;
    }
  }).finally(() => {
    if (refreshing === request) refreshing = undefined;
  });
  refreshing = request;
  return request;
}
function subscribe(listener: () => void) {
  listeners.add(listener);
  return () => { listeners.delete(listener); };
}
export function useAccounts(enabled = true) {
  const result = useSyncExternalStore(subscribe, () => cached);
  useEffect(() => {
    if (!enabled) return;
    const refresh = () => void refreshAccounts().catch(() => {});
    refresh();
    window.addEventListener("focus", refresh);
    return () => window.removeEventListener("focus", refresh);
  }, [enabled]);
  return result;
}
export async function updateAccount(
  action: "save" | "clear" | "check",
  site: AccountSite,
  revision: string,
  credential?: string,
) {
  await mutateAccounts({ action, site, revision, credential });
}
export async function restoreAccounts(data: AccountCredentials, revision: string) {
  await mutateAccounts({ action: "restore", data, revision });
}
function mutateAccounts(body: unknown, beforeWrite?: () => void) {
  // 已排队的写操作之后必须允许重新读取，不能复用写入之前的刷新。
  refreshing = undefined;
  return orderedAccount(async () => {
    beforeWrite?.();
    const started = ++generation;
    const data = await post<AccountSummary>("accounts", body);
    if (started === generation) acceptAccounts(data);
  });
}
export function validateAccounts(data: AccountCredentials) {
  return post("accounts", { action: "validate", data });
}
export async function exportAccounts(sites: AccountSite[], revision: string) {
  return (await post<{ data: AccountCredentials }>("accounts", {
    action: "export", sites, revision,
  })).data;
}
const abortedLogin = () => new DOMException("登录操作已取消", "AbortError");
export const qrLogin = {
  generate: async (revision: string, signal: AbortSignal) => {
    if (signal.aborted) throw abortedLogin();
    // 保留启动响应，才能取消在路由卸载后才创建完成的服务端会话。
    const session = await post<QrSession>("accounts", { action: "qr-generate", revision });
    if (signal.aborted) {
      await qrLogin.cancel(session.sessionId).catch(() => {});
      throw abortedLogin();
    }
    return session;
  },
  poll: (sessionId: string, signal: AbortSignal) =>
    post<QrResult>("accounts", { action: "qr-poll", sessionId }, signal),
  cancel: (sessionId: string) =>
    post("accounts", { action: "qr-cancel", sessionId }),
};

// 在组件卸载后也要保留启动响应，才能注销对应会话并安全地重新打开。
function createBrowserLogin(site: "douyin" | "kuaishou") {
  let browserQueue: Promise<void> = Promise.resolve();
  let browserOwner: {
    session: BrowserLoginSession;
    signal?: AbortSignal;
    onAbort: () => void;
  } | undefined;
  function orderedBrowser<T>(action: () => Promise<T>): Promise<T> {
    const result = browserQueue.then(action);
    browserQueue = result.then(() => {}, () => {});
    return result;
  }
  function releaseBrowser(sessionId: string) {
    if (browserOwner?.session.sessionId !== sessionId) return;
    browserOwner.signal?.removeEventListener("abort", browserOwner.onAbort);
    browserOwner = undefined;
  }
  async function cancelBrowser(sessionId: string) {
    if (browserOwner && browserOwner.session.sessionId !== sessionId) return;
    await post("accounts", { action: `${site}-login-cancel`, sessionId });
    releaseBrowser(sessionId);
  }
  const cancel = (sessionId: string) => orderedBrowser(() => cancelBrowser(sessionId));
  return {
    start: (revision: string, signal?: AbortSignal) => orderedBrowser(async () => {
      if (signal?.aborted) throw abortedLogin();
      if (browserOwner) {
        if (!browserOwner.signal?.aborted) throw new Error("已有网页登录会话，请先取消后再重新打开");
        await cancelBrowser(browserOwner.session.sessionId);
      }
      if (signal?.aborted) throw abortedLogin();
      const result = await post<Omit<BrowserLoginSession, "startRevision">>("accounts", {
        action: `${site}-login-start`, revision,
      });
      const session: BrowserLoginSession = { ...result, startRevision: revision };
      const onAbort = () => { void cancel(session.sessionId).catch(() => {}); };
      browserOwner = { session, signal, onAbort };
      if (signal?.aborted) {
        await cancelBrowser(session.sessionId);
        throw abortedLogin();
      }
      signal?.addEventListener("abort", onAbort, { once: true });
      return session;
    }),
    finish: (sessionId: string, revision: string) => orderedBrowser(async () => {
      const owner = browserOwner;
      if (!owner || owner.session.sessionId !== sessionId || owner.signal?.aborted)
        throw new Error("网页登录会话已结束，请重新打开登录窗口");
      if (owner.session.startRevision !== revision)
        throw new Error("账号版本已变化，请取消并重新登录");
      await mutateAccounts({ action: `${site}-login-finish`, sessionId, revision }, () => {
        // 排队期间也可能关闭弹窗，写入前检查当前会话。
        if (browserOwner !== owner || owner.signal?.aborted) throw abortedLogin();
      });
      releaseBrowser(sessionId);
    }),
    cancel,
  };
}
export const douyinLogin = {
  ...createBrowserLogin("douyin"),
  saveCookie: (credential: string, revision: string) =>
    mutateAccounts({ action: "douyin-cookie", credential, revision }),
  authorize: (use: DouyinAuthorizationUse, enabled: boolean, revision: string) =>
    mutateAccounts({ action: "douyin-authorize", use, enabled, revision }),
};
export const kuaishouLogin = {
  ...createBrowserLogin("kuaishou"),
  saveCookie: (credential: string, kww: string, revision: string, signal: AbortSignal) =>
    mutateAccounts({ action: "kuaishou-cookie", credential, kww, revision }, () => {
      if (signal.aborted) throw abortedLogin();
    }),
};
