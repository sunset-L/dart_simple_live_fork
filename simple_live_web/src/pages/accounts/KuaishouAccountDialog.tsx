import { useEffect, useRef, useState } from "react";
import { App as AntApp, Alert, Button, Input, Modal, Space, Tabs } from "antd";
import { kuaishouLogin, refreshAccounts } from "../../stores/accountsStorage";
import type { BrowserLoginSession, KuaishouAuthorizationSummary } from "../../types/accounts";

interface Props {
  onClose: () => void;
  revision: string;
  authorization: KuaishouAuthorizationSummary;
}

export function KuaishouAccountDialog({ onClose, revision, authorization }: Props) {
  const { message } = AntApp.useApp();
  const [method, setMethod] = useState("browser");
  const [credential, setCredential] = useState("");
  const [kww, setKww] = useState("");
  const [session, setSession] = useState<BrowserLoginSession | null>(null);
  const [expired, setExpired] = useState(false);
  const [busy, setBusy] = useState("");
  const lifecycle = useRef<AbortController | null>(null);
  const locked = useRef(false);
  useEffect(() => {
    const controller = new AbortController();
    lifecycle.current = controller;
    return () => {
      controller.abort();
      lifecycle.current = null;
      locked.current = false;
    };
  }, []);
  useEffect(() => {
    setExpired(false);
    if (!session) return;
    const timer = window.setTimeout(() => setExpired(true), Math.max(0, session.expiresAt - Date.now()));
    return () => window.clearTimeout(timer);
  }, [session]);

  async function run(key: string, action: (signal: AbortSignal) => Promise<void>) {
    const signal = lifecycle.current?.signal;
    if (!signal || signal.aborted || locked.current) return;
    locked.current = true;
    setBusy(key);
    try {
      await action(signal);
    } catch (error) {
      if (!signal.aborted) {
        void message.error(error instanceof Error ? error.message : "快手账号操作失败");
        void refreshAccounts().catch(() => {});
      }
    } finally {
      if (!signal.aborted) {
        locked.current = false;
        setBusy("");
      }
    }
  }

  const changed = !!session && session.startRevision !== revision;
  const expiresAt = authorization.cookieExpiresAt;
  return (
    <Modal open title="快手直播账号" onCancel={onClose} maskClosable={!busy}
      footer={<Button onClick={onClose}>关闭</Button>}>
      <Space orientation="vertical" size="middle" style={{ width: "100%" }}>
        <Alert type={authorization.hasAuthorization ? "success" : "info"} showIcon
          title={authorization.hasAuthorization ? "已保存登录授权" : authorization.issue || "请登录快手"}
          description={expiresAt > 0
            ? `凭据到期时间 ${new Date(expiresAt).toLocaleString("zh-CN")}`
            : "搜索与弹幕需要登录，游客可以浏览和观看直播。"} />
        <Tabs activeKey={method} onChange={(value) => {
          setCredential("");
          setKww("");
          setMethod(value);
        }} items={[
          { key: "browser", label: "网页登录", disabled: !!busy },
          { key: "cookie", label: "完整 Cookie", disabled: !!busy || !!session },
        ]} />
        {method === "browser" ? (
          <Space orientation="vertical" style={{ width: "100%" }}>
            <p className="muted">在运行 Web 服务的电脑上打开快手官方登录窗口，完成登录后回来保存授权。</p>
            {!authorization.browserLoginSupported && <Alert type="warning" showIcon
              title="未检测到可用的 Edge 或 Chrome"
              description="可以手动粘贴 Cookie，或从手机端同步账号。" />}
            {changed && <Alert type="warning" showIcon title="账号数据已更新，请取消并重新登录" />}
            {expired && <Alert type="warning" showIcon title="登录窗口已过期，请取消并重新打开" />}
            <Space wrap>
              <Button type="primary" loading={busy === "start" || busy === "finish"}
                disabled={!!busy || !authorization.browserLoginSupported || expired || changed}
                onClick={() => void run(session ? "finish" : "start", async (signal) => {
                  if (!session) {
                    const pending = await kuaishouLogin.start(revision, signal);
                    if (!signal.aborted) setSession(pending);
                    return;
                  }
                  if (Date.now() >= session.expiresAt) {
                    setExpired(true);
                    return;
                  }
                  await kuaishouLogin.finish(session.sessionId, session.startRevision);
                  if (signal.aborted) return;
                  setSession(null);
                  void message.success("快手登录授权已保存");
                })}>{session ? "我已登录，保存授权" : "打开快手登录窗口"}</Button>
              {session && <Button loading={busy === "cancel"} disabled={!!busy}
                onClick={() => void run("cancel", async (signal) => {
                  await kuaishouLogin.cancel(session.sessionId);
                  if (!signal.aborted) setSession(null);
                })}>取消登录</Button>}
            </Space>
          </Space>
        ) : (
          <Space orientation="vertical" style={{ width: "100%" }}>
            <p className="muted">粘贴你在快手登录后的完整 Cookie 请求头。可以另外填写 Kww 弹幕凭据。</p>
            <Input.Password value={credential} maxLength={16384} autoComplete="off" visibilityToggle={false}
              disabled={!!busy} aria-label="快手完整 Cookie" placeholder="完整 Cookie"
              onChange={(event) => setCredential(event.target.value)} />
            <Input.Password value={kww} maxLength={4096} autoComplete="off" visibilityToggle={false}
              disabled={!!busy} aria-label="快手 Kww（选填）" placeholder="Kww（选填）"
              onChange={(event) => setKww(event.target.value)} />
            <Button type="primary" loading={busy === "save"} disabled={!!busy || !credential.trim()}
              onClick={() => void run("save", async (signal) => {
                await kuaishouLogin.saveCookie(credential, kww, revision, signal);
                if (signal.aborted) return;
                setCredential("");
                setKww("");
                void message.success("快手登录授权已保存");
              })}>保存登录授权</Button>
          </Space>
        )}
      </Space>
    </Modal>
  );
}
