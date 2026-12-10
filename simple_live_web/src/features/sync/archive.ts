import { strFromU8, strToU8, unzipSync, zipSync } from "fflate";
import type { Library, Selection, Archive } from "../../types/library";
import { accountSites, hasAccountData, type AccountCredentials, type DouyinAccount, type KuaishouAccount } from "../../types/accounts";
import {
  emptyLibrary,
  record,
  unique,
  validate,
} from "../../stores/libraryStorage";
const filenames = {
  follows: "SimpleLive_follows.json",
  histories: "SimpleLive_histories.json",
  blocked: "SimpleLive_blocked_word.json",
};
const accountFiles = {
  bilibili: { name: "SimpleLive_bilibili_account.json", field: "cookie" },
  douyu: { name: "SimpleLive_douyu_account.json", field: "auth" },
  douyin: { name: "SimpleLive_douyin_account.json", field: "cookie" },
  kuaishou: { name: "SimpleLive_kuaishou_account.json", field: "cookie" },
} as const;
const legacySettingsFilename = "SimpleLive_Settings.json";

const limit = 20 * 1024 * 1024;

export function readArchive(bytes: Uint8Array): Archive {
  if (bytes.byteLength > limit) throw new Error("备份不能超过 20 MB");
  let size = 0,
    count = 0;
  const files = unzipSync(bytes, {
    filter: (file) => {
      size += file.originalSize;
      if (
        ++count > 100 ||
        size > limit ||
        file.name.includes("..") ||
        file.name.includes("\\")
      ) {
        throw new Error("备份解压大小或文件路径不合法");
      }
      return true;
    },
  });
  if (![
    ...Object.values(filenames),
    ...Object.values(accountFiles).map((file) => file.name),
    legacySettingsFilename,
  ].some((name) => files[name]))
    throw new Error("这不是 Simple Live 备份");
  return files;
}

export function hasLibraryData(files: Archive, selection: Selection) {
  return (Object.keys(filenames) as (keyof typeof filenames)[]).some((key) =>
    selection[key] && !!files[filenames[key]],
  );
}

function douyinAccount(input: unknown): DouyinAccount {
  const data = record(input);
  if (data.version !== 1 || typeof data.cookie !== "string" ||
    data.cookie.length > 50000 || /[\r\n\x00]/.test(data.cookie) ||
    [data.streamAuthEnabled, data.searchAuthEnabled, data.danmakuAuthEnabled]
      .some((value) => typeof value !== "boolean")) throw new Error();
  const authorization = record(data.authorization);
  if (authorization.version != null && authorization.version !== 1) throw new Error();
  for (const key of ["updatedAt", "savedAt"]) {
    const value = authorization[key];
    if (value != null && (typeof value !== "number" || !Number.isFinite(value))) throw new Error("备份中的抖音授权时间无效");
  }
  for (const key of ["browser", "userAgent"]) {
    if (authorization[key] != null && typeof authorization[key] !== "string") throw new Error();
  }
  for (const group of Object.values(record(authorization.cookies ?? {}))) {
    if (!Array.isArray(group)) throw new Error();
    for (const inputCookie of group) {
      const cookie = record(inputCookie);
      if (typeof cookie.name !== "string" || !cookie.name ||
        /[\s=;,\x00-\x1f\x7f]/.test(cookie.name) ||
        typeof cookie.value !== "string" || /[;\r\n\x00]/.test(cookie.value) ||
        (cookie.expiresDate != null &&
          (typeof cookie.expiresDate !== "number" || !Number.isFinite(cookie.expiresDate)))) throw new Error();
      for (const key of ["domain", "path", "sameSite"]) {
        if (cookie[key] != null && typeof cookie[key] !== "string") throw new Error();
      }
      for (const key of ["isHttpOnly", "isSecure", "isSessionOnly"]) {
        if (cookie[key] != null && typeof cookie[key] !== "boolean") throw new Error();
      }
    }
  }
  if (new TextEncoder().encode(JSON.stringify(data)).byteLength > 256 * 1024) throw new Error();
  // 原样保留域、路径、HttpOnly、过期时间和授权元数据，不压成 Cookie 字符串。
  return data as unknown as DouyinAccount;
}

function kuaishouAccount(input: unknown): KuaishouAccount {
  const { cookie, kww, cookieExpiresAt } = record(input);
  if (typeof cookie !== "string" || cookie.length > 16384 || /[^\x20-\x7e]/.test(cookie) ||
    typeof kww !== "string" || kww.length > 4096 || /[^\x20-\x7e]/.test(kww) ||
    typeof cookieExpiresAt !== "number" || !Number.isSafeInteger(cookieExpiresAt) ||
    cookieExpiresAt < 0 || cookieExpiresAt > 8640000000000000) throw new Error();
  return { cookie, kww, cookieExpiresAt };
}

export function readAccounts(files: Archive, selection: Selection): AccountCredentials {
  const result: AccountCredentials = {};
  for (const site of accountSites) {
    if (!selection[site]) continue;
    const file = accountFiles[site];
    const legacy = site === "kuaishou" && !files[file.name];
    const contents = files[legacy ? legacySettingsFilename : file.name];
    if (!contents) continue;
    try {
      const data = record(record(JSON.parse(strFromU8(contents))).data);
      if (site === "kuaishou") {
        const account = kuaishouAccount(legacy ? {
          cookie: data.KuaishouCookie ?? "",
          kww: data.KuaishouKww ?? "",
          cookieExpiresAt: data.KuaishouCookieExpiresAt ?? 0,
        } : data);
        if (account.cookie.trim()) result.kuaishou = account;
      } else if (site === "douyin" && (data.version !== undefined || "authorization" in data ||
        ["streamAuthEnabled", "searchAuthEnabled", "danmakuAuthEnabled"].some((key) => key in data))) {
        result.douyin = douyinAccount(data);
      } else {
        const value = data[file.field];
        if (typeof value !== "string" || value.length > 50000 || /[\r\n\x00]/.test(value)) throw new Error();
        result[site] = value;
      }
    } catch {
      // JSON parser messages can contain fragments of private credentials.
      throw new Error("备份中的账号数据格式无效，未修改本地数据");
    }
  }
  return result;
}

export function restore(
  current: Library,
  files: Archive,
  selection: Selection,
  replace: boolean,
): Library {
  const incoming: Record<string, unknown> = { ...emptyLibrary() };
  const keys = Object.keys(filenames) as (keyof typeof filenames)[];
  let matched = false;
  for (const key of keys) {
    const selected = selection[key];
    if (selected && files[filenames[key]]) {
      incoming[key] = record(JSON.parse(strFromU8(files[filenames[key]]))).data;
      matched = true;
    }
  }
  if (!matched) throw new Error("备份中没有所选类型的数据，未修改本地数据");
  const parsed = validate(incoming);
  const result = structuredClone(current);
  if (selection.follows && files[filenames.follows]) {
    result.follows = replace
      ? parsed.follows
      : unique([...current.follows, ...parsed.follows]);
  }
  if (selection.histories && files[filenames.histories]) {
    const histories = replace ? [] : current.histories;
    result.histories = unique(
      [...histories, ...parsed.histories].sort(
        (a, b) => Date.parse(a.updateTime) - Date.parse(b.updateTime),
      ),
    );
  }
  if (selection.blocked && files[filenames.blocked]) {
    result.blocked = replace
      ? parsed.blocked
      : [...new Set([...current.blocked, ...parsed.blocked])];
  }
  return validate(result);
}

export function makeArchive(
  data: Library,
  selection: Selection,
  base: Archive = {},
  accounts: AccountCredentials = {},
): Uint8Array {
  const files = { ...base };
  // 旧版备份中的标签文件不再回传，其余未选文件保持不变。
  delete files["SimpleLive_Tags.json"];
  for (const key of Object.keys(filenames) as (keyof typeof filenames)[]) {
    if (selection[key]) {
      files[filenames[key]] = strToU8(JSON.stringify({ data: data[key] }));
    }
  }
  for (const site of accountSites) {
    if (!selection[site]) continue;
    const value = accounts[site];
    if (value === undefined || ((site === "bilibili" || site === "douyu") && typeof value !== "string"))
      throw new Error("账号数据未读取，备份已取消");
    // 默认勾选空账号不能清除云端已有凭据，也不生成空账号备份文件。
    if (!hasAccountData(value)) continue;
    const file = accountFiles[site];
    let account: DouyinAccount | KuaishouAccount | Record<string, string>;
    try {
      if (site === "kuaishou") account = kuaishouAccount(value);
      else if (typeof value !== "string") account = douyinAccount(value);
      else account = { [file.field]: value };
    } catch {
      throw new Error("账号快照格式无效，备份已取消，请刷新账号后重试");
    }
    files[file.name] = strToU8(JSON.stringify({ data: account }));
  }
  if (!Object.keys(files).length) throw new Error("所选账号均未配置，没有可导出的数据");
  const size = Object.values(files).reduce(
    (sum, value) => sum + value.byteLength,
    0,
  );
  if (size > limit) throw new Error("备份不能超过 20 MB");
  return zipSync(files);
}

export function toBase64(bytes: Uint8Array): string {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 8192)
    binary += String.fromCharCode(...bytes.subarray(i, i + 8192));
  return btoa(binary);
}

export function fromBase64(value: string): Uint8Array {
  return Uint8Array.from(atob(value), (char) => char.charCodeAt(0));
}

export function download(data: Uint8Array | string, filename: string) {
  const url = URL.createObjectURL(
    new Blob([typeof data === "string" ? data : new Uint8Array(data)], {
      type: "application/octet-stream",
    }),
  );
  const anchor = document.createElement("a");
  anchor.href = url;
  anchor.download = filename;
  anchor.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
