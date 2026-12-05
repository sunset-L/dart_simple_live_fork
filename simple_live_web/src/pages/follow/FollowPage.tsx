import { useEffect, useState } from "react";
import { Plus, RefreshCw, Trash2 } from "lucide-react";
import { Button, Popconfirm, Segmented, Tooltip } from "antd";
import { Empty } from "../../features/catalog/Catalog";
import {
  type Follow,
  type History,
  type Library,
} from "../../services/libraryData";
import { useFollowStatus } from "../../features/follow/useFollowStatus";
import { LiveCard } from "../../components/LiveCard";
import { loadLibrary, refreshLibrary } from "../../stores/libraryStorage";
import {
  scrollLoadTriggerStyle,
  useScrollLoadMore,
} from "../../hooks/useScrollLoadMore";

export function FollowPage({
  data,
  filter,
  setFilter,
  onFollow,
  onRemoveHistory,
  onClearHistory,
  onAdd,
  notify,
  active,
  refreshKey = 0,
}: {
  data: Library;
  filter: string;
  setFilter: (value: string) => void;
  onFollow: (item: Follow | History) => void;
  onRemoveHistory: (id: string) => void;
  onClearHistory: () => void;
  onAdd: () => void;
  notify: (message: string) => void;
  active: boolean;
  refreshKey?: number;
}) {
  const history = [...data.histories].sort(
    (left, right) => Date.parse(right.updateTime) - Date.parse(left.updateTime),
  );
  const [historyVisibleCount, setHistoryVisibleCount] = useState(20);
  const [refreshingHistory, setRefreshingHistory] = useState(false);
  useEffect(() => setHistoryVisibleCount(20), [data.histories.length]);
  const visibleHistory = history.slice(0, historyVisibleCount);
  const followStatus = useFollowStatus(
    data.follows,
    active && filter !== "history",
    false,
    false,
    refreshKey,
  );
  const historyStatus = useFollowStatus(
    visibleHistory,
    active && filter === "history",
    true,
  );
  const { loading, refresh } =
    filter === "history" ? historyStatus : followStatus;
  const liveCount = data.follows.filter(
    (item) => followStatus.statuses[item.id]?.status === true,
  ).length;
  const visible = data.follows.filter((item) =>
    filter === "live"
      ? followStatus.statuses[item.id]?.status === true
      : filter === "offline"
        ? followStatus.statuses[item.id]?.status === false
        : true,
  );
  const followGroups =
    filter === "all"
      ? [
          {
            key: "live",
            items: visible.filter(
              (item) => followStatus.statuses[item.id]?.status === true,
            ),
          },
          {
            key: "offline",
            items: visible.filter(
              (item) => followStatus.statuses[item.id]?.status === false,
            ),
          },
          {
            key: "unknown",
            items: visible.filter((item) => {
              const status = followStatus.statuses[item.id]?.status;
              return status !== true && status !== false;
            }),
          },
        ]
      : [{ key: filter, items: visible }];
  const isHistory = filter === "history";
  const historyLoadMoreRef = useScrollLoadMore({
    hasMore: isHistory && historyVisibleCount < history.length,
    loading: historyStatus.loading,
    onLoad: () =>
      setHistoryVisibleCount((value) =>
        Math.min(value + 20, history.length),
      ),
  });
  const refreshLabel = isHistory
    ? "刷新历史记录与开播状态"
    : "刷新开播状态";
  const refreshItems = () => {
    const report = ({ total, failed }: { total: number; failed: number }) =>
      notify(
        failed === 0
          ? "刷新成功"
          : failed === total
            ? "刷新失败，请稍后重试"
            : `刷新完成，${failed} 位主播查询失败，请稍后重试`,
      );
    if (!isHistory) {
      refresh(report);
      return;
    }
    setRefreshingHistory(true);
    void refreshLibrary()
      .then(() => {
        const library = loadLibrary();
        if (library.error) {
          notify(library.error);
          return;
        }
        refresh(report);
      })
      .finally(() => setRefreshingHistory(false));
  };
  return (
    <div className="follow-content">
      <div className="content-heading">
        <div>
          <h1>{isHistory ? "历史记录" : "我的关注"}</h1>
          <span className="muted">
            {isHistory
              ? `${data.histories.length} 条记录`
              : `${data.follows.length} 位主播 · ${liveCount} 位直播中`}
          </span>
        </div>
        <div className="actions compact">
          <Tooltip title={refreshLabel}>
            <Button
              aria-label={refreshLabel}
              disabled={
                loading ||
                refreshingHistory ||
                (!isHistory && !data.follows.length)
              }
              icon={
                <RefreshCw
                  size={18}
                  className={loading || refreshingHistory ? "spin" : ""}
                />
              }
              onClick={refreshItems}
            />
          </Tooltip>
          {isHistory ? (
            history.length > 0 && (
              <Popconfirm title="清空全部历史记录？" onConfirm={onClearHistory}>
                <Button danger icon={<Trash2 size={17} />}>
                  清空
                </Button>
              </Popconfirm>
            )
          ) : (
            <Button type="primary" icon={<Plus size={17} />} onClick={onAdd}>
              添加关注
            </Button>
          )}
        </div>
      </div>
      <div className="filter-bar">
        <Segmented
          aria-label="关注列表筛选"
          value={filter}
          onChange={setFilter}
          options={[
            { value: "all", label: "全部" },
            { value: "live", label: "直播中" },
            { value: "offline", label: "未开播" },
            { value: "history", label: "历史记录" },
          ]}
        />
      </div>
      {isHistory ? (
        history.length ? (
          <div className="live-card-grid">
            {visibleHistory.map((item: History) => {
              const followed = data.follows.some((user) => user.id === item.id);
              const state = historyStatus.statuses[item.id];
              return (
                <LiveCard
                  key={item.id}
                  {...item}
                  face={state?.face || item.face}
                  cover={state?.cover}
                  title={state?.title}
                  online={state?.online}
                  status={state?.status}
                  statusError={state?.error}
                  time={item.updateTime}
                  followed={followed}
                  onFollow={() => onFollow(item)}
                  onRemove={() => onRemoveHistory(item.id)}
                />
              );
            })}
          </div>
        ) : (
          <Empty title="暂无历史记录" />
        )
      ) : visible.length ? (
        <div className="follow-card-groups">
          {followGroups
            .filter((group) => group.items.length > 0)
            .map((group) => (
              <div className="live-card-grid" key={group.key}>
                {group.items.map((item) => {
                  const state = followStatus.statuses[item.id];
                  return (
                    <LiveCard
                      key={item.id}
                      {...item}
                      face={state?.face || item.face}
                      cover={state?.cover}
                      title={state?.title}
                      online={state?.online}
                      status={state?.status}
                      statusError={state?.error}
                      followed={true}
                      onFollow={() => onFollow(item)}
                    />
                  );
                })}
              </div>
            ))}
        </div>
      ) : loading && data.follows.length && filter !== "all" ? (
        <div className="loading" role="status">
          正在查询开播状态
        </div>
      ) : (
        <Empty
          title={data.follows.length ? "没有符合条件的关注" : "暂无关注"}
        />
      )}
      {isHistory && historyVisibleCount < history.length && (
        <div
          ref={historyLoadMoreRef}
          className="pagination"
          style={scrollLoadTriggerStyle}
          aria-live="polite"
        >
          {historyStatus.loading && <span>正在加载</span>}
        </div>
      )}
    </div>
  );
}
