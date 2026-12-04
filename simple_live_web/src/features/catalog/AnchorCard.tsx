import { useRef } from "react";
import { App as AntApp, Button, Tooltip } from "antd";
import { Flame, Heart } from "lucide-react";
import type { Anchor, Room } from "../../services/libraryData";
import { Picture } from "../../components/Picture";
import { formatHeat } from "../../components/formatHeat";

export function AnchorCard({
  anchor,
  followed,
  onFollow,
  onOpen,
}: {
  anchor: Anchor;
  followed: boolean;
  onFollow: (room: Room) => void;
  onOpen: (room: Room) => void;
}) {
  const { modal } = AntApp.useApp();
  const card = useRef<HTMLElement>(null);
  const followAction = useRef({ followed, onFollow });
  followAction.current = { followed, onFollow };
  const room: Room & { face: string } = {
    roomId: anchor.roomId,
    siteId: anchor.siteId,
    title: anchor.userName,
    userName: anchor.userName,
    cover: anchor.avatar,
    face: anchor.avatar,
    online: anchor.online,
  };
  const showHeat = Number.isFinite(anchor.online) && anchor.online > 0;
  return (
    <article className="anchor-card" ref={card}>
      <button
        type="button"
        className="anchor-card-open"
        disabled={!anchor.liveStatus}
        aria-label={
          anchor.liveStatus
            ? `进入 ${anchor.userName} 的直播间`
            : `${anchor.userName} 未开播`
        }
        onClick={() => onOpen(room)}
      >
        <Picture src={anchor.avatar} className="anchor-card-avatar" />
        <div className="anchor-card-info">
          <div className="anchor-card-heading">
            <strong title={anchor.userName}>{anchor.userName}</strong>
            {showHeat && (
              <span
                className="anchor-card-heat"
                title={`热度 ${anchor.online.toLocaleString("zh-CN")}`}
              >
                <Flame size={15} aria-hidden="true" />
                {formatHeat(anchor.online)}
              </span>
            )}
          </div>
          <span className={anchor.liveStatus ? "anchor-card-live" : "muted"}>
            {anchor.liveStatus ? "直播中" : "未开播"}
          </span>
        </div>
      </button>
      <Tooltip title={followed ? "取消关注" : "添加关注"}>
        <Button
          type="text"
          className={`live-card-action ${followed ? "followed" : ""}`}
          aria-label={`${followed ? "取消关注" : "关注"} ${anchor.userName}`}
          aria-pressed={followed}
          icon={<Heart size={18} fill={followed ? "currentColor" : "none"} />}
          onClick={() => {
            if (!followed) {
              onFollow(room);
              return;
            }
            modal.confirm({
              title: `取消关注 ${anchor.userName}？`,
              onOk: () => {
                if (card.current && followAction.current.followed)
                  followAction.current.onFollow(room);
              },
            });
          }}
        />
      </Tooltip>
    </article>
  );
}
