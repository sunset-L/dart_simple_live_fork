import { useEffect, useRef, useState } from "react";
import {
  App as AntApp,
  Button,
  ConfigProvider,
  Input,
  Select,
  Segmented,
  Switch,
  Tabs,
} from "antd";
import {
  Cloud,
  Download,
  Upload,
  FolderArchive,
  Monitor,
  Link,
  Check,
  LoaderCircle,
} from "lucide-react";
import {
  api,
  download,
  fromBase64,
  makeArchive,
  readArchive,
  restore,
  toBase64,
  type Library,
  type Selection,
} from "../../services/libraryData";
import { hasLibraryData, readAccounts } from "./archive";
import {
  exportAccounts,
  refreshAccounts,
  restoreAccounts,
  useAccounts,
  validateAccounts,
} from "../../stores/accountsStorage";
import { accountSites, hasAccountData, type AccountSite } from "../../types/accounts";
import type { Archive } from "../../types/library";
import { platforms } from "../../app/platforms";
import { updatePreferences, usePreferences } from "../../stores/preferencesStorage";

interface Props {
  active: boolean;
  data: Library;
  commit: (data: Library, expected: Library) => Promise<void>;
  notify: (message: string) => void;
}
interface Remote {
  missing?: boolean;
  data?: string;
  etag?: string;
}
interface LanReceiver {
  status: boolean;
  port: number;
  addresses: string[];
  expiresAt: number;
}
interface OutgoingAccounts {
  sites: AccountSite[];
  revision: string;
}
export function Sync({ active, data, commit, notify }: Props) {
  const { modal } = AntApp.useApp();
  const accounts = useAccounts(active);
  const { data: preferences, error: preferencesError } = usePreferences();
  const { url, username, password } = preferences.webdav;
  const [tab, setTab] = useState("webdav");
  const [selection, setSelection] = useState<Selection>({
    follows: true,
    histories: true,
    blocked: true,
    bilibili: true,
    douyu: true,
    douyin: true,
    kuaishou: false,
  });
  const [replace, setReplace] = useState(false);
  const [address, setAddress] = useState("");
  const [busy, setBusy] = useState("");
  const [status, setStatus] = useState("");
  const [failed, setFailed] = useState(false);
  const [lastSync, setLastSync] = useState("");
  const [receiver, setReceiver] = useState<LanReceiver | null>(null);
  const [receiverAddress, setReceiverAddress] = useState("");
  const file = useRef<HTMLInputElement>(null);
  const locked = useRef(false);
  const chosen = Object.values(selection).some(Boolean);
  const selectedAccounts = accountSites.filter((site) => selection[site]);

  useEffect(() => {
    if (!active || tab !== "device") return;
    let mounted = true;
    void api<LanReceiver>("device", {
      kind: "lan-receiver",
      action: "status",
    }).then((current) => {
      if (!mounted) return;
      if (!current.status || current.expiresAt <= Date.now()) {
        setReceiver(null);
        return;
      }
      setReceiver(current);
      setReceiverAddress((selected) =>
        current.addresses.includes(selected)
          ? selected
          : current.addresses[0] ?? "",
      );
    }).catch(() => {
      if (mounted) setReceiver(null);
    });
    return () => { mounted = false; };
  }, [active, tab]);

  useEffect(() => {
    if (!receiver) return;
    const expiresAt = receiver.expiresAt;
    let expiryTimer: number | undefined;
    function checkExpiry() {
      window.clearTimeout(expiryTimer);
      const remaining = expiresAt - Date.now();
      if (remaining > 0) {
        expiryTimer = window.setTimeout(checkExpiry, remaining);
        return;
      }
      setReceiver(null);
      setReceiverAddress("");
      setStatus((current) =>
        current === "局域网接收已开启" ? "局域网接收已到期关闭" : current,
      );
    }
    function handleVisibilityChange() {
      if (document.visibilityState === "visible") checkExpiry();
    }
    checkExpiry();
    document.addEventListener("visibilitychange", handleVisibilityChange);
    window.addEventListener("pageshow", checkExpiry);
    return () => {
      window.clearTimeout(expiryTimer);
      document.removeEventListener("visibilitychange", handleVisibilityChange);
      window.removeEventListener("pageshow", checkExpiry);
    };
  }, [receiver]);

  async function run(label: string, action: () => Promise<void>) {
    if (locked.current) return;
    locked.current = true;
    setBusy(label);
    setStatus("");
    setFailed(false);
    try {
      await action();
    } catch (error) {
      setFailed(true);
      setStatus(error instanceof Error ? error.message : "同步失败");
    } finally {
      locked.current = false;
      setBusy("");
    }
  }
  function complete(message: string) {
    setStatus(message);
    setLastSync(new Date().toLocaleString("zh-CN"));
    notify(message);
  }
  async function confirmRestore() {
    return (
      !replace ||
      (await modal.confirm({
        title: "覆盖本地所选数据？",
        content: "空列表也会覆盖原有数据，此操作不可撤销。",
        okButtonProps: { danger: true },
      }))
    );
  }
  async function confirmAccounts(outbound: boolean) {
    return modal.confirm({
      title: outbound ? "同步账号凭据？" : "恢复账号凭据？",
      content: outbound
        ? "账号凭据包含登录授权，将以明文写入备份或传输至设备。请仅使用可信的存储和设备，勿分享备份文件。"
        : "凭据会替换所选平台的登录授权。覆盖时，备份中为空的哔哩哔哩、斗鱼和抖音账号会被清除。",
      okButtonProps: { danger: true },
    });
  }
  async function controlReceiver(action: "start" | "stop") {
    if (action === "start" && !(await modal.confirm({
      title: "开启局域网接收？",
      content:
        "接收服务会在本机局域网开放 3 分钟，期间同一局域网内的设备均可向此网页写入数据。传输使用 HTTP 明文（包括你选择的账号凭据），请仅在可信网络中开启；可随时关闭。",
      okText: "开启接收",
      cancelText: "取消",
    }))) return;
    const next = await api<LanReceiver>("device", {
      kind: "lan-receiver",
      action,
    });
    if (action === "stop") {
      setReceiver(null);
      setReceiverAddress("");
      setStatus("局域网接收已关闭");
      return;
    }
    if (
      !next.status ||
      !Array.isArray(next.addresses) ||
      next.addresses.length === 0
    ) {
      throw new Error("未能获取局域网地址，请检查网络后重试");
    }
    setReceiver(next);
    if (next.status) {
      setReceiverAddress(next.addresses[0] ?? "");
      setStatus("局域网接收已开启");
    } else {
      setReceiverAddress("");
      setStatus("局域网接收已关闭");
    }
  }
  async function outgoingAccounts(): Promise<OutgoingAccounts> {
    if (!selectedAccounts.length) return { sites: [], revision: "" };
    const snapshot = await refreshAccounts();
    const sites = selectedAccounts.filter((site) =>
      snapshot.items.some((account) => account.site === site && account.configured));
    if (sites.includes("kuaishou") && snapshot.kuaishou.issue)
      throw new Error(snapshot.kuaishou.issue);
    return { sites, revision: snapshot.revision };
  }
  async function createArchive(base: Archive, outgoing: OutgoingAccounts) {
    const selected = { ...selection };
    for (const site of accountSites) selected[site] = outgoing.sites.includes(site);
    const credentials = outgoing.sites.length ? await exportAccounts(outgoing.sites, outgoing.revision) : {};
    return makeArchive(data, selected, base, credentials);
  }
  function requireOutgoing(sites: AccountSite[]) {
    if (!selection.follows && !selection.histories && !selection.blocked && !sites.length)
      throw new Error("所选账号均未配置，没有可同步的数据");
  }
  async function applyArchive(files: Archive) {
    const hasLibrary = hasLibraryData(files, selection);
    const incoming = readAccounts(files, selection);
    const patch = { ...incoming };
    if (!replace) {
      for (const site of accountSites) {
        if (!hasAccountData(patch[site])) delete patch[site];
      }
    }
    const hasAccounts = Object.keys(patch).length > 0;
    if (!hasLibrary && !hasAccounts) throw new Error("备份中没有可恢复的所选数据，未修改本地数据");
    const next = hasLibrary ? restore(data, files, selection, replace) : data;
    // 先校验两类数据。账号版本在确认前固定，确认期间发生修改应报冲突。
    if (Object.keys(incoming).length) await validateAccounts(incoming);
    const snapshot = hasAccounts ? await refreshAccounts() : null;
    if (!(await confirmRestore())) return false;
    if (hasAccounts && !(await confirmAccounts(false))) return false;
    if (hasLibrary) await commit(next, data);
    if (snapshot) {
      try { await restoreAccounts(patch, snapshot.revision); }
      catch {
        void refreshAccounts().catch(() => {});
        throw new Error(hasLibrary
          ? "列表数据已恢复，但账号恢复失败（可能已被其他页面或设备更新），无法自动回滚，请只选择账号重试"
          : "账号恢复失败（可能已被其他页面或设备更新），请刷新账号状态后重试");
      }
    }
    return true;
  }
  async function cloud(action: "check" | "download" | "upload") {
    const credentials = { url: url.trim(), username, password };
    if (!url.trim()) throw new Error("请填写 WebDAV 地址");
    if (
      url.trim().startsWith("http:") &&
      !(await modal.confirm({
        title: "继续使用 HTTP 连接？",
        content: "此 WebDAV 地址未启用 HTTPS，账号密码将以明文传输。",
      }))
    )
      return;
    if (action === "check") {
      await api("webdav", { ...credentials, action });
      setStatus("连接成功");
      return;
    }
    if (!chosen) throw new Error("请选择至少一项同步数据");
    const outgoing = action === "upload" ? await outgoingAccounts() : null;
    if (outgoing) requireOutgoing(outgoing.sites);
    if (
      action === "upload" &&
      !(await modal.confirm({
        title: "更新云端备份？",
        content: "将更新所选数据，其他文件保持不变。",
      }))
    )
      return;
    if (outgoing?.sites.length && !(await confirmAccounts(true))) return;
    const remote = await api<Remote>("webdav", {
      ...credentials,
      action: "download",
    });
    if (action === "download") {
      if (remote.missing || !remote.data)
        throw new Error("云端还没有 backup.zip 备份");
      if (await applyArchive(readArchive(fromBase64(remote.data))))
        complete("云端数据已恢复");
    } else {
      const base = remote.missing ? {} : readArchive(fromBase64(remote.data!));
      if (
        !remote.missing &&
        (!remote.etag || remote.etag.startsWith("W/")) &&
        !(await modal.confirm({
          title: "继续覆盖云端所选数据？",
          content:
            "服务器没有提供有效的版本标识，无法检测其他设备的并发修改。请确认其他设备没有正在同步。",
          okButtonProps: { danger: true },
        }))
      )
        return;
      await api("webdav", {
        ...credentials,
        action: "upload",
        data: toBase64(await createArchive(base, outgoing!)),
        etag: remote.etag,
        missing: remote.missing,
      });
      complete("数据已上传至云端");
    }
  }
  async function push() {
    if (!address.trim()) throw new Error("请填写设备 IP 地址");
    if (!chosen) throw new Error("请选择至少一项同步数据");
    const outgoing = await outgoingAccounts();
    requireOutgoing(outgoing.sites);
    if (
      !(await modal.confirm({
        title: `${replace ? "覆盖" : "合并"}设备 ${address} 上的所选数据？`,
        okButtonProps: { danger: replace },
      }))
    )
      return;
    if (outgoing.sites.length && !(await confirmAccounts(true))) return;
    const device = await api<{ supportsDouyinAccount?: boolean; supportsKuaishouAccount?: boolean }>("device", {
      address: address.trim(), kind: "info",
    });
    if (outgoing.sites.includes("douyin") && device.supportsDouyinAccount !== true)
      throw new Error("设备尚不支持抖音账号同步，请更新接收端，或取消勾选抖音账号");
    if (outgoing.sites.includes("kuaishou") && device.supportsKuaishouAccount !== true)
      throw new Error("设备尚不支持快手账号同步，请更新接收端，或取消勾选快手账号");
    if (outgoing.sites.length) {
      const current = await refreshAccounts();
      if (current.revision !== outgoing.revision)
        throw new Error("账号已被其他页面或设备更新，请重新推送");
    }
    const entries: [string, unknown, string][] = [
      ...(selection.follows
        ? ([
            ["follow", data.follows, "关注"],
          ] as [string, unknown, string][])
        : []),
      ...(selection.histories
        ? ([["history", data.histories, "历史记录"]] as [
            string,
            unknown,
            string,
          ][])
        : []),
      ...(selection.blocked
        ? ([["blocked_word", data.blocked, "屏蔽词"]] as [
            string,
            unknown,
            string,
          ][])
        : []),
      ...outgoing.sites.map((site): [string, unknown, string] => [
        `account/${site}`, undefined, `${platforms.find((item) => item.id === site)?.name}账号`,
      ]),
    ];
    const completed: string[] = [];
    const disabledAuthorizations = new Set<string>();
    for (const [kind, payload, label] of entries) {
      try {
        const result = await api<{ disabledAuthorizations?: string[] }>("device", {
          address: address.trim(),
          kind,
          data: payload,
          overlay: replace,
          revision: outgoing.revision,
        });
        completed.push(label);
        if (Array.isArray(result?.disabledAuthorizations)) {
          for (const use of result.disabledAuthorizations) {
            if (typeof use === "string" && use.trim())
              disabledAuthorizations.add(use.trim());
          }
        }
      } catch {
        throw new Error(
          `${label}传输失败。${completed.length ? `已传输：${completed.join("、")}；设备端无法回滚，请重新推送。` : "请检查设备地址和同步服务。"}`,
        );
      }
    }
    complete(disabledAuthorizations.size
      ? `已推送至局域网设备；账号已同步，但以下授权用途未启用：${[...disabledAuthorizations].join("、")}`
      : "已推送至局域网设备");
  }

  return (
    <div className="settings-content">
      <div className="section-heading">
        <div>
          <h2>数据同步</h2>
          <span className="muted">
            {lastSync ? `最近同步：${lastSync}` : "尚未同步"}
          </span>
        </div>
        <Cloud size={28} className="accent" />
      </div>
      <Tabs
        className="sync-tabs"
        aria-label="同步方式"
        activeKey={tab}
        onChange={setTab}
        items={[
          { key: "webdav", label: <span className="sync-tab-label"><Cloud size={18} />WebDAV</span>, disabled: !!busy },
          { key: "device", label: <span className="sync-tab-label"><Monitor size={18} />局域网</span>, disabled: !!busy },
          { key: "file", label: <span className="sync-tab-label"><FolderArchive size={18} />本地备份</span>, disabled: !!busy },
        ]}
      />
      <ConfigProvider componentDisabled={!!busy}>
        <fieldset disabled={!!busy} className="sync-fields">
          <section className="setting-section">
            <h3>同步内容</h3>
            {(
              [
                [
                  "follows",
                  "关注列表",
                  `${data.follows.length} 位主播`,
                ],
                ["histories", "历史记录", `${data.histories.length} 条记录`],
                ["blocked", "弹幕屏蔽词", `${data.blocked.length} 个屏蔽词`],
              ] as const
            ).map(([key, label, count]) => (
              <label className="setting-row" key={key}>
                <span>
                  {label}
                  <small>{count}</small>
                </span>
                <Switch
                  aria-label={label}
                  checked={selection[key]}
                  onChange={(checked) =>
                    setSelection((current) => ({ ...current, [key]: checked }))
                  }
                />
              </label>
            ))}
            {accountSites.map((site) => {
              const account = accounts.data?.items.find((item) => item.site === site);
              const label = `${platforms.find((item) => item.id === site)?.name}账号`;
              return (
                <label className="setting-row" key={site}>
                  <span>{label}<small>{accounts.error ? "读取失败" : !accounts.data ? "未读取" : account?.state === "invalid" ? "已失效" : account?.configured ? "已保存" : "未配置"}</small></span>
                  <Switch aria-label={label} checked={selection[site]}
                    onChange={(checked) => setSelection((current) => ({ ...current, [site]: checked }))} />
                </label>
              );
            })}
            <p className="muted">导出、上传和推送会跳过未配置的账号。导入时会跳过空的快手账号。其他空账号在覆盖导入时会清除本机授权。</p>
            <div className="setting-row">
              <span>恢复与推送方式</span>
              <Segmented
                value={replace ? "replace" : "merge"}
                onChange={(value) => setReplace(value === "replace")}
                options={[
                  { value: "merge", label: "合并" },
                  { value: "replace", label: "覆盖" },
                ]}
              />
            </div>
          </section>
          {tab === "webdav" && (
            <section className="setting-section">
              <h3>WebDAV 连接</h3>
              <label className="field">
                服务器地址
                <Input
                  type="url"
                  placeholder="https://dav.example.com/dav/"
                  autoComplete="url"
                  disabled={!!preferencesError}
                  maxLength={4096}
                  value={url}
                  onChange={(event) => updatePreferences({ webdav: { url: event.target.value } })}
                />
              </label>
              <div className="form-grid">
                <label className="field">
                  用户名
                  <Input
                    autoComplete="username"
                    disabled={!!preferencesError}
                    maxLength={2048}
                    value={username}
                    onChange={(event) => updatePreferences({ webdav: { username: event.target.value } })}
                  />
                </label>
                <label className="field">
                  密码
                  <Input.Password
                    autoComplete="off"
                    disabled={!!preferencesError}
                    maxLength={8192}
                    value={password}
                    onChange={(event) => updatePreferences({ webdav: { password: event.target.value } })}
                  />
                </label>
              </div>
              <div className="actions">
                <Button
                  icon={<Link size={16} />}
                  onClick={() => run("连接中", () => cloud("check"))}
                >
                  检查连接
                </Button>
                <Button
                  icon={<Download size={16} />}
                  disabled={!!busy || !chosen}
                  onClick={() => run("恢复中", () => cloud("download"))}
                >
                  恢复到本地
                </Button>
                <Button
                  type="primary"
                  icon={<Upload size={16} />}
                  disabled={!!busy || !chosen}
                  onClick={() => run("上传中", () => cloud("upload"))}
                >
                  上传到云端
                </Button>
              </div>
            </section>
          )}
          {tab === "device" && (
            <>
              <section className="setting-section">
                <h3>从 App 接收</h3>
                {receiver ? (
                  <>
                    {receiver.addresses.length > 1 && (
                      <label className="field">
                        选择与 App 同一局域网的地址
                        <Select
                          value={receiverAddress || undefined}
                          options={receiver.addresses.map((ip) => ({ value: ip, label: ip }))}
                          onChange={setReceiverAddress}
                          aria-label="选择接收地址"
                        />
                      </label>
                    )}
                    {receiverAddress ? (
                      <div className="lan-receiver-info">
                        <strong>接收服务已开启</strong>
                        <span>{receiverAddress}:{receiver.port}</span>
                        <span>有效至 {new Date(receiver.expiresAt).toLocaleTimeString("zh-CN")}</span>
                        <span>请在 App 局域网同步页输入以上 IP 和端口连接</span>
                      </div>
                    ) : (
                      <div className="alert error">未检测到局域网 IPv4 地址，请连接 Wi-Fi 或有线网络后重试。</div>
                    )}
                  </>
                ) : (
                  <p className="muted">开启后 3 分钟自动关闭。在 App 中输入此网页显示的 IP 和端口，即可将所选数据同步到这里。</p>
                )}
                <div className="actions">
                  <Button
                    danger={!!receiver}
                    type={receiver ? "default" : "primary"}
                    disabled={!!busy}
                    onClick={() => run(receiver ? "关闭中" : "开启中", () => controlReceiver(receiver ? "stop" : "start"))}
                  >
                    {receiver ? "关闭接收" : "开启接收"}
                  </Button>
                </div>
              </section>
              <section className="setting-section">
                <h3>推送到 App</h3>
                <label className="field">
                  App 设备 IP 地址
                  <Input
                    placeholder="192.168.1.100"
                    value={address}
                    onChange={(event) => setAddress(event.target.value)}
                  />
                </label>
                <div className="actions">
                  <Button
                    icon={<Link size={16} />}
                    onClick={() =>
                      run("连接中", async () => {
                        const info = await api<{
                          name: string;
                          type: string;
                          version: string;
                        }>("device", { address: address.trim(), kind: "info" });
                        setStatus(
                          `已连接 ${info.name} · ${info.type} · ${info.version}`,
                        );
                      })
                    }
                  >
                    检查连接
                  </Button>
                  <Button
                    type="primary"
                    icon={<Upload size={16} />}
                    disabled={!!busy || !chosen}
                    onClick={() => run("推送中", push)}
                  >
                    推送到设备
                  </Button>
                </div>
              </section>
            </>
          )}
          {tab === "file" && (
            <section className="setting-section">
              <h3>本地备份</h3>
              <div className="actions">
                <Button
                  disabled={!!busy || !chosen}
                  icon={<Download size={16} />}
                  onClick={() => file.current?.click()}
                >
                  导入 ZIP
                </Button>
                <Button
                  type="primary"
                  icon={<Upload size={16} />}
                  disabled={!!busy || !chosen}
                  onClick={() =>
                    run("导出中", async () => {
                      const outgoing = await outgoingAccounts();
                      requireOutgoing(outgoing.sites);
                      if (outgoing.sites.length && !(await confirmAccounts(true))) return;
                      download(
                        await createArchive({}, outgoing),
                        `SimpleLive_${new Date().toISOString().slice(0, 10)}.zip`,
                      );
                      setStatus("备份已导出");
                    })
                  }
                >
                  导出 ZIP
                </Button>
              </div>
              <input
                ref={file}
                hidden
                type="file"
                accept=".zip,application/zip"
                onChange={(event) => {
                  const selected = event.target.files?.[0];
                  event.target.value = "";
                  if (!selected) return;
                  void run("导入中", async () => {
                    if (selected.size > 20 * 1024 * 1024)
                      throw new Error("备份不能超过 20 MB");
                    if (await applyArchive(readArchive(
                      new Uint8Array(await selected.arrayBuffer()),
                    ))) complete("备份已导入");
                  });
                }}
              />
            </section>
          )}
        </fieldset>
      </ConfigProvider>
      {(busy || status) && (
        <div role="status" className={`sync-status ${failed ? "error" : ""}`}>
          {busy ? (
            <LoaderCircle className="spin" size={18} />
          ) : (
            !failed && <Check size={18} />
          )}
          {busy || status}
        </div>
      )}
    </div>
  );
}
