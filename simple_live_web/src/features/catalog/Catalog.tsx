import { useEffect, useState, type ReactNode } from "react";
import { Button, Segmented, Spin, Switch, Tabs, Tooltip } from "antd";
import { ArrowLeft, Cloud, Compass, RefreshCw } from "lucide-react";
import { api } from "../../services/libraryData";
import {
  platforms,
  type Anchor,
  type Category,
  type CategoryGroup,
  type Follow,
  type Room,
} from "../../services/libraryData";
import { AnchorCard } from "./AnchorCard";
import { DouyinCategoryIcon } from "./DouyinCategoryIcon";
import { LiveCard } from "../../components/LiveCard";
import { Picture } from "../../components/Picture";
import {
  updatePreferences,
  usePreferences,
} from "../../stores/preferencesStorage";
import {
  scrollLoadTriggerStyle,
  useScrollLoadMore,
} from "../../hooks/useScrollLoadMore";
export { Picture } from "../../components/Picture";
export function Empty({
  title,
  message,
  retry,
}: {
  title: string;
  message?: string;
  retry?: () => void;
}) {
  return (
    <div className="empty">
      <div className="empty-icon">
        {retry ? <Cloud size={28} /> : <Compass size={28} />}
      </div>
      <h2>{title}</h2>
      {message && <p>{message}</p>}
      {retry && (
        <Button type="primary" onClick={retry} icon={<RefreshCw size={16} />}>
          重试
        </Button>
      )}
    </div>
  );
}
function Platforms({
  site,
  onChange,
  onRefresh,
  extraActions,
}: {
  site: string;
  onChange: (site: string) => void;
  onRefresh?: () => void;
  extraActions?: ReactNode;
}) {
  return (
    <Tabs
      className="platform-tabs"
      classNames={{ item: "platform-tab" }}
      styles={{ item: { userSelect: "none" } }}
      aria-label="直播平台"
      activeKey={site}
      onChange={onChange}
      onDoubleClick={(event) => {
        if (
          event.target instanceof Element &&
          event.target.closest(".platform-tab")
        ) {
          window.scrollTo({ top: 0, behavior: "instant" });
          onRefresh?.();
        }
      }}
      tabBarExtraContent={
        onRefresh || extraActions ? (
          <div className="platform-tab-actions">
            {extraActions}
            {onRefresh && (
              <Tooltip title="刷新">
                <Button
                  type="text"
                  aria-label="刷新"
                  onClick={onRefresh}
                  icon={<RefreshCw size={18} />}
                />
              </Tooltip>
            )}
          </div>
        ) : undefined
      }
      items={platforms.map((item) => ({
        key: item.id,
        label: (
          <span className="platform-tab-label">
            <img src={`/assets/${item.logo}`} alt="" />
            {item.name}
          </span>
        ),
      }))}
    />
  );
}
interface Props {
  site: string;
  onSite: (site: string) => void;
  follows: Follow[];
  onFollow: (room: Room) => void;
  search: string;
  searchRevision: number;
  categories?: boolean;
  onOpenPlayback: (room: Room) => void;
}

export function Catalog({
  site,
  onSite,
  follows,
  onFollow,
  search,
  searchRevision,
  categories = false,
  onOpenPlayback,
}: Props) {
  const { data } = usePreferences();
  const [category, setCategory] = useState<Category | null>(null);
  const [refresh, setRefresh] = useState(0);
  const [searchMode, setSearchMode] = useState<"room" | "anchor">("room");
  const [groups, setGroups] = useState<CategoryGroup[]>([]);
  const [groupsLoading, setGroupsLoading] = useState(false);
  const [groupsError, setGroupsError] = useState("");
  const showCategories = categories && !category && !search;
  const effectiveCategory = category;
  useEffect(() => {
    if (!showCategories) return;
    const controller = new AbortController();
    setGroupsLoading(true);
    setGroupsError("");
    setGroups([]);
    api<CategoryGroup[]>(
      `categories?${new URLSearchParams({ site })}`,
      undefined,
      controller.signal,
    )
      .then((value) => {
        if (!controller.signal.aborted) setGroups(value);
      })
      .catch((error) => {
        if (!controller.signal.aborted) setGroupsError(error.message);
      })
      .finally(() => {
        if (!controller.signal.aborted) setGroupsLoading(false);
      });
    return () => controller.abort();
  }, [site, showCategories, refresh]);
  const title = search
    ? `搜索：${search}`
    : (effectiveCategory?.name ?? (categories ? "全部分类" : "热门直播"));
  const params = new URLSearchParams({ site });
  if (search) {
    params.set("q", search);
    params.set("mode", searchMode);
  } else if (effectiveCategory) {
    params.set("category", effectiveCategory.id);
    params.set("parent", effectiveCategory.parentId);
  }
  const endpoint = `${search ? "search" : "rooms"}?${params}`;
  return (
    <div className="catalog-content">
      <Platforms
        site={site}
        onChange={(next) => {
          setCategory(null);
          onSite(next);
        }}
        onRefresh={() => setRefresh((value) => value + 1)}
        extraActions={
          site === "douyu" && (!search || searchMode === "room") && (
            <>
              <label className="muted" htmlFor="douyu-replay-filter">
                过滤轮播
              </label>
              <Switch
                id="douyu-replay-filter"
                aria-label="过滤轮播"
                size="small"
                checked={data.hideDouyuReplay}
                onChange={(hideDouyuReplay) =>
                  updatePreferences({ hideDouyuReplay })
                }
              />
            </>
          )
        }
      />
      <div className="content-heading">
        <div className="heading-with-back">
          {category && (
            <Tooltip title="返回分类">
              <Button
                type="text"
                aria-label="返回分类"
                onClick={() => setCategory(null)}
                icon={<ArrowLeft size={20} />}
              />
            </Tooltip>
          )}
          <h1>{title}</h1>
        </div>
        {search && (
          <Segmented
            aria-label="搜索类型"
            value={searchMode}
            options={[
              { label: "房间", value: "room" },
              { label: "主播", value: "anchor" },
            ]}
            onChange={(value) => setSearchMode(value as "room" | "anchor")}
          />
        )}
      </div>
      {showCategories ? (
        groupsLoading ? (
          <Loading />
        ) : groupsError ? (
          <Empty
            title="分类加载失败"
            message={groupsError}
            retry={() => setRefresh((value) => value + 1)}
          />
        ) : groups.length ? (
          <div className="category-groups">
            {groups.map((group) => (
              <section key={group.id}>
                <h2>{group.name}</h2>
                <div className="category-grid">
                  {group.children.map((item) => (
                    <button
                      key={item.id}
                      className="category-card"
                      onClick={() => setCategory(item)}
                    >
                      {site === "douyin" ? (
                        <DouyinCategoryIcon name={item.name} pic={item.pic} />
                      ) : (
                        <Picture src={item.pic} />
                      )}
                      <span>{item.name}</span>
                    </button>
                  ))}
                </div>
              </section>
            ))}
          </div>
        ) : (
          <Empty title="暂无分类" />
        )
      ) : (
        <Results
          key={`${endpoint}:${refresh}:${searchRevision}`}
          endpoint={endpoint}
          searching={Boolean(search)}
          anchorSearch={Boolean(search) && searchMode === "anchor"}
          onRefresh={() => setRefresh((value) => value + 1)}
          hideDouyuReplay={site === "douyu" && data.hideDouyuReplay}
          follows={follows}
          onFollow={onFollow}
          onOpenPlayback={onOpenPlayback}
        />
      )}
    </div>
  );
}
function Loading() {
  return (
    <div className="loading" role="status">
      <Spin />
      <span>正在加载</span>
    </div>
  );
}
function Results({
  endpoint,
  searching,
  anchorSearch,
  onRefresh,
  hideDouyuReplay,
  follows,
  onFollow,
  onOpenPlayback,
}: {
  endpoint: string;
  searching: boolean;
  anchorSearch: boolean;
  onRefresh: () => void;
  hideDouyuReplay: boolean;
  follows: Follow[];
  onFollow: (room: Room) => void;
  onOpenPlayback: (room: Room) => void;
}) {
  const [rooms, setRooms] = useState<(Room | Anchor)[]>([]);
  const [session] = useState(createSearchSession);
  const [page, setPage] = useState(1);
  const [hasMore, setHasMore] = useState(false);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [retry, setRetry] = useState(0);
  const loadMoreRef = useScrollLoadMore({
    hasMore: hasMore && !error,
    loading,
    onLoad: () => setPage((value) => value + 1),
  });
  useEffect(() => {
    const controller = new AbortController();
    setLoading(true);
    setError("");
    const params = new URLSearchParams({ page: String(page) });
    if (searching) params.set("session", session);
    api<{ items: (Room | Anchor)[]; hasMore: boolean }>(
      `${endpoint}&${params}`,
      undefined,
      controller.signal,
    )
      .then((result) => {
        if (controller.signal.aborted) return;
        setRooms((previous) => [
          ...new Map(
            [...previous, ...result.items].map((room) => [
              `${room.siteId}_${room.roomId}`,
              room,
            ]),
          ).values(),
        ]);
        setHasMore(result.hasMore);
      })
      .catch((error) => {
        if (!controller.signal.aborted) setError(error.message);
      })
      .finally(() => {
        if (!controller.signal.aborted) setLoading(false);
      });
    return () => controller.abort();
  }, [endpoint, page, retry, searching, session]);
  // Keep the raw pages so toggling the filter restores loaded replay rooms.
  // Pagination follows the upstream hasMore even when a whole page is hidden.
  const visibleRooms = hideDouyuReplay
    ? rooms.filter(
        (room) => room.siteId !== "douyu" || !("isRecord" in room && room.isRecord),
      )
    : rooms;
  if (loading && !rooms.length) return <Loading />;
  return (
    <>
      <div className={anchorSearch ? "anchor-card-grid" : "live-card-grid"}>
        {visibleRooms.map((room) => {
          const followed = follows.find(
            (user) => user.id === `${room.siteId}_${room.roomId}`,
          );
          if ("avatar" in room) {
            return (
              <AnchorCard
                key={`${room.siteId}_${room.roomId}`}
                anchor={room}
                followed={Boolean(followed)}
                onFollow={onFollow}
                onOpen={onOpenPlayback}
              />
            );
          }
          return (
            <LiveCard
              key={`${room.siteId}_${room.roomId}`}
              {...room}
              face={followed?.face}
              followed={Boolean(followed)}
              status={true}
              showPlatform={false}
              onFollow={() => onFollow(room)}
              onOpen={() => onOpenPlayback(room)}
            />
          );
        })}
      </div>
      {error && (
        <Empty
          title={searching ? "搜索加载失败" : "直播列表加载失败"}
          message={error}
          retry={searching ? onRefresh : () => setRetry((value) => value + 1)}
        />
      )}
      {!error && !loading && !hasMore && !visibleRooms.length && (
        <Empty title={anchorSearch ? "没有找到主播" : "没有找到直播间"} />
      )}
      {hasMore && !error && (
        <div
          ref={loadMoreRef}
          className="pagination"
          style={scrollLoadTriggerStyle}
          aria-live="polite"
        >
          {loading && (
            <>
              <Spin size="small" />
              <span>正在加载</span>
            </>
          )}
        </div>
      )}
    </>
  );
}

function createSearchSession(): string {
  // getRandomValues also works when opening the server over LAN HTTP.
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}
