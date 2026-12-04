export const accountSites = ["bilibili", "douyu", "douyin"] as const;
export type AccountSite = (typeof accountSites)[number];
export interface DouyinCookie {
  name: string;
  value: string;
  domain?: string | null;
  path?: string | null;
  expiresDate?: number | null;
  isHttpOnly?: boolean | null;
  isSecure?: boolean | null;
  isSessionOnly?: boolean | null;
  sameSite?: string | null;
  [key: string]: unknown;
}
export interface DouyinAccount {
  version: 1;
  cookie: string;
  authorization: {
    version?: 1;
    updatedAt?: number | null;
    savedAt?: number | null;
    browser?: string | null;
    userAgent?: string | null;
    cookies?: Record<string, DouyinCookie[]> | null;
    [key: string]: unknown;
  };
  streamAuthEnabled: boolean;
  searchAuthEnabled: boolean;
  danmakuAuthEnabled: boolean;
}
export interface AccountCredentials {
  bilibili?: string;
  douyu?: string;
  douyin?: string | DouyinAccount;
}
export function hasAccountData(value: AccountCredentials[AccountSite]): boolean {
  if (typeof value === "string") return !!value.trim();
  return !!value && (!!value.cookie.trim() ||
    Object.values(value.authorization.cookies ?? {}).some((cookies) =>
      cookies.some((cookie) => !!cookie.name && !!cookie.value)));
}
export interface DouyinLoginSession {
  sessionId: string;
  expiresAt: number;
  startRevision: string;
}
export type DouyinAuthorizationUse = "stream" | "search" | "danmaku";
export interface DouyinAuthorizationSummary {
  hasAuthorization: boolean;
  cookieCount: number;
  streamAuthEnabled: boolean;
  searchAuthEnabled: boolean;
  danmakuAuthEnabled: boolean;
  issues: Record<DouyinAuthorizationUse, string | null>;
  browserLoginSupported: boolean;
}
export interface AccountItem {
  site: AccountSite | "huya";
  configured: boolean;
  state: "empty" | "default" | "saved" | "valid" | "invalid" | "unknown";
  name?: string;
  message?: string;
}
export interface AccountSummary {
  revision: string;
  items: AccountItem[];
  douyin: DouyinAuthorizationSummary;
}
export interface QrSession {
  sessionId: string;
  url: string;
  expiresAt: number;
}
export interface QrResult {
  state: "waiting" | "scanned" | "expired" | "success";
  accounts?: AccountSummary;
}
