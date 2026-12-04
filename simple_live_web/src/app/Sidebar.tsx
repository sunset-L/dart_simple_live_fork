import {
  ChevronLeft,
  ChevronRight,
  Cloud,
  Compass,
  Grid2X2,
  Heart,
  User,
} from "lucide-react";
import { version } from "../../package.json";
import type { Page } from "./routes";
import { updatePreferences, usePreferences } from "../stores/preferencesStorage";

const navigation = [
  { id: "home", label: "首页", icon: Compass },
  { id: "follow", label: "关注", icon: Heart },
  { id: "category", label: "分类", icon: Grid2X2 },
  { id: "mine", label: "我的", icon: User },
] as const;

export function Sidebar({
  activePage,
  onNavigate,
  onRefreshFollows,
}: {
  activePage: Page;
  onNavigate: (page: Page) => void;
  onRefreshFollows: () => void;
}) {
  const { data } = usePreferences();
  const collapsed = data.sidebarCollapsed;
  function toggle() {
    updatePreferences({ sidebarCollapsed: !collapsed });
  }
  return (
    <aside className={`sidebar ${collapsed ? "is-collapsed" : ""}`}>
      <div className="sidebar-header">
        <div className="brand">
          <img src="/assets/logo.png" alt="Simple Live" />
          <strong>Simple Live</strong>
          <span>WEB {version}</span>
        </div>
      </div>
      <button
        className="sidebar-toggle"
        title={collapsed ? "展开导航" : "收起导航"}
        aria-label={collapsed ? "展开导航" : "收起导航"}
        aria-expanded={!collapsed}
        aria-controls="main-navigation"
        onClick={toggle}
      >
        {collapsed ? <ChevronRight size={17} /> : <ChevronLeft size={17} />}
      </button>
      <nav id="main-navigation" aria-label="主导航">
        {navigation.map((item) => {
          const Icon = item.icon;
          return (
            <button
              key={item.id}
              title={item.label}
              aria-label={item.label}
              aria-current={activePage === item.id ? "page" : undefined}
              className={[
                item.id === "mine" ? "nav-mine" : "",
                activePage === item.id ? "active" : "",
              ].filter(Boolean).join(" ")}
              onClick={() => onNavigate(item.id)}
              onDoubleClick={item.id === "follow" ? onRefreshFollows : undefined}
            >
              <Icon size={20} />
              <span className="nav-label">{item.label}</span>
            </button>
          );
        })}
      </nav>
      <div className="sidebar-foot">
        <button
          title="数据同步"
          aria-label="数据同步"
          aria-current={activePage === "sync" ? "page" : undefined}
          className={activePage === "sync" ? "active" : ""}
          onClick={() => onNavigate("sync")}
        >
          <Cloud size={20} />
          <span className="nav-label">数据同步</span>
        </button>
        <button
          className={`profile-mini ${activePage === "mine" ? "active" : ""}`}
          title="我的"
          aria-label="我的"
          aria-current={activePage === "mine" ? "page" : undefined}
          onClick={() => onNavigate("mine")}
        >
          <User size={20} />
          <span className="nav-label">我的</span>
          <ChevronRight className="nav-label" size={16} />
        </button>
      </div>
    </aside>
  );
}
