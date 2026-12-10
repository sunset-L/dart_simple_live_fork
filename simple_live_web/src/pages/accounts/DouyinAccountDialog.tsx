import { useEffect, useRef, useState } from "react";
import { App as AntApp, Alert, Button, Input, Modal, Space, Switch, Tabs, Tooltip } from "antd";
import { douyinLogin, refreshAccounts, updateAccount } from "../../stores/accountsStorage";
import type { BrowserLoginSession, DouyinAuthorizationSummary, DouyinAuthorizationUse } from "../../types/accounts";

interface Props {
  open: boolean;
  onClose: () => void;
  revision: string;
  authorization: DouyinAuthorizationSummary;
}
interface Operation {
  signal: AbortSignal;
  current: () => boolean;
}
const purposes: { use: DouyinAuthorizationUse; label: string; key: "streamAuthEnabled" | "searchAuthEnabled" | "danmakuAuthEnabled" }[] = [
  { use: "stream", label: "取流授权", key: "streamAuthEnabled" },
  { use: "search", label: "搜索授权", key: "searchAuthEnabled" },
  { use: "danmaku", label: "弹幕授权", key: "danmakuAuthEnabled" },
];

export function DouyinAccountDialog({ open, onClose, revision, authorization }: Props) {
  const { message } = AntApp.useApp();
  const [method, setMethod] = useState("browser");
  const [credential, setCredential] = useState("");
  const [busy, setBusy] = useState("");
  const [session, setSession] = useState<BrowserLoginSession | null>(null);
  const [expired, setExpired] = useState(false);
  const [restartRequired, setRestartRequired] = useState(false);
  const lifecycle = useRef<AbortController | null>(null);
  const locked = useRef<symbol | null>(null);

  useEffect(() => {
    const controller = new AbortController();
    lifecycle.current = open ? controller : null;
    locked.current = null;
    setBusy("");
    setSession(null);
    setRestartRequired(false);
    setCredential("");
    setMethod("browser");
    return () => {
      // 每次打开有独立身份，旧 finally 不能解锁或清空新一次操作。
      // abort 同时撤销尚未返回的 start 和已经取得的会话所有权。
      controller.abort();
      if (lifecycle.current === controller) {
        lifecycle.current = null;
        locked.current = null;
      }
    };
  }, [open]);
  useEffect(() => {
    if (!open || !session) { setExpired(false); return; }
    let timer: ReturnType<typeof setTimeout> | undefined;
    const check = () => {
      clearTimeout(timer);
      const remaining = session.expiresAt - Date.now();
      setExpired(remaining <= 0);
      if (remaining > 0) timer = setTimeout(check, remaining);
    };
    check();
    window.addEventListener("focus", check);
    document.addEventListener("visibilitychange", check);
    return () => {
      clearTimeout(timer);
      window.removeEventListener("focus", check);
      document.removeEventListener("visibilitychange", check);
    };
  }, [open, session]);

  async function run(key: string, action: (operation: Operation) => Promise<unknown>) {
    const controller = lifecycle.current;
    if (!controller || controller.signal.aborted || locked.current) return;
    const token = Symbol(key);
    locked.current = token;
    const current = () => lifecycle.current === controller &&
      !controller.signal.aborted && locked.current === token;
    setBusy(key);
    try { await action({ signal: controller.signal, current }); }
    catch (error) {
      if (current()) {
        void message.error(error instanceof Error ? error.message : "抖音账号操作失败");
        void refreshAccounts().catch(() => {});
      }
    } finally {
      if (current()) {
        locked.current = null;
        setBusy("");
      }
    }
  }
  async function beginLogin(operation: Operation, startRevision: string) {
    const pending = await douyinLogin.start(startRevision, operation.signal);
    if (operation.current()) {
      setSession(pending);
      setRestartRequired(false);
    }
  }
  const changed = !!session && (restartRequired || session.startRevision !== revision);
  return <Modal open={open} title="抖音直播账号" onCancel={onClose}
    maskClosable={!busy} footer={[
      <Button key="close" onClick={onClose}>关闭</Button>,
    ]}>
    <Space orientation="vertical" size="middle" style={{ width: "100%" }}>
      <Alert type="info" showIcon title={authorization.hasAuthorization ? "已保存登录 Cookie" : "未保存有效登录凭证 · 游客模式"}
        description={`当前有 ${authorization.cookieCount} 个有效 Cookie。登录凭证仅保存在本机，取流、搜索、弹幕分别按下方开关授权。`} />
      <Tabs activeKey={method} onChange={setMethod} items={[
        { key: "browser", label: "网页登录", disabled: !!busy },
        { key: "cookie", label: "完整 Cookie", disabled: !!busy || !!session },
        { key: "ttwid", label: "访客 ttwid", disabled: !!busy || !!session },
      ]} />
      {method === "browser" ? <Space orientation="vertical" style={{ width: "100%" }}>
        <p className="muted">打开运行本地服务的电脑上的独立抖音官方登录窗口，完成登录后回来点击“保存授权”。只在你点击按钮后打开窗口。</p>
        {!authorization.browserLoginSupported && <Alert type="warning" showIcon
          title="当前环境未检测到可用的 Edge 或 Chrome"
          description="可粘贴完整 Cookie，或从 App 通过局域网、ZIP、WebDAV 同步登录授权。" />}
        {changed && <Alert type="warning" showIcon title="账号数据已变化，请取消并重新登录"
          description="网页登录期间账号或授权用途已被其他操作更新。为避免覆盖新数据，本次会话不能保存。" />}
        <Space wrap>
          {!session && <Button type="primary" loading={busy === "start"}
            disabled={!!busy || !authorization.browserLoginSupported}
            onClick={() => void run("start", (operation) => beginLogin(operation, revision))}>打开抖音登录窗口</Button>}
          {session && <>
            <Button type="primary" loading={busy === "finish"} disabled={!!busy || expired || changed}
              onClick={() => void run("finish", async (operation) => {
                // 必须提交启动时的版本，不能在冲突后自动用新版本重试。
                try {
                  await douyinLogin.finish(session.sessionId, session.startRevision);
                } catch (error) {
                  if (operation.current() && error instanceof Error &&
                    error.message.includes("数据已在其他页面更新")) {
                    setRestartRequired(true);
                    throw new Error("账号或授权用途已变化，请取消并重新登录");
                  }
                  throw error;
                }
                if (!operation.current()) return;
                setSession(null);
                void message.success("网页登录授权已保存，请按需启用下方授权开关");
              })}>我已登录，保存授权</Button>
            <Button loading={busy === "cancel"} disabled={!!busy}
              onClick={() => void run("cancel", async (operation) => {
                await douyinLogin.cancel(session.sessionId);
                if (!operation.current()) return;
                setSession(null);
                if (changed || expired) {
                  const latest = await refreshAccounts();
                  if (operation.current()) await beginLogin(operation, latest.revision);
                }
              })}>{changed || expired ? "取消并重新登录" : "取消登录"}</Button>
          </>}
        </Space>
        {session && <span className="muted">{expired ? "登录窗口已过期，请重新登录" : "请在登录窗口完成扫码或手机登录，再保存授权。登录窗口将在超时后关闭。"}</span>}
      </Space> : <Space orientation="vertical" style={{ width: "100%" }}>
        <p className="muted">{method === "cookie"
          ? "粘贴你自己的完整 Cookie 请求头。仅有 ttwid 无法启用登录授权，需包含 sessionid、sessionid_ss 或 sid_tt。"
          : "手动 ttwid 仅覆盖访客取流凭证，保留现有网页登录授权及用途开关。"}</p>
        <Input.Password autoComplete="off" maxLength={50000} value={credential}
          disabled={!!busy} placeholder={method === "cookie" ? "sessionid=...; ttwid=...; ..." : "ttwid 或 ttwid=..."}
          aria-label={method === "cookie" ? "抖音完整 Cookie" : "访客 ttwid"}
          onChange={(event) => setCredential(event.target.value)} />
        <Button type="primary" loading={busy === "save"} disabled={!!busy || !credential.trim()}
          onClick={() => void run("save", async (operation) => {
            if (method === "cookie") await douyinLogin.saveCookie(credential, revision);
            else await updateAccount("save", "douyin", revision, credential);
            if (!operation.current()) return;
            setCredential("");
            void message.success(method === "cookie" ? "Cookie 已保存，请按需启用下方授权开关" : "访客 ttwid 已保存");
          })}>保存{method === "cookie" ? "完整 Cookie" : " ttwid"}</Button>
      </Space>}
      <div className="setting-section">
        <h3>授权用途</h3>
        {purposes.map((purpose) => <div className="setting-row" key={purpose.use}>
          <span>
            <strong>{purpose.label}</strong>
            {authorization.issues[purpose.use] && <div className="muted">{authorization.issues[purpose.use]}</div>}
          </span>
          <Tooltip title={authorization.issues[purpose.use] ?? undefined}>
            <Switch checked={authorization[purpose.key]} aria-label={purpose.label}
              loading={busy === purpose.use}
              disabled={!!busy || (!authorization[purpose.key] && !!authorization.issues[purpose.use])}
              onChange={(enabled) => void run(purpose.use, () => douyinLogin.authorize(purpose.use, enabled, revision))} />
          </Tooltip>
        </div>)}
      </div>
    </Space>
  </Modal>;
}
