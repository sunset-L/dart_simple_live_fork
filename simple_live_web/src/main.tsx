import React from "react";
import { createRoot } from "react-dom/client";
import { App } from "./app/App";
import { playbackUrl, readPlaybackPath } from "./app/routes";
import { AppearanceProvider } from "./app/AppearanceProvider";
import { initializeLibrary } from "./stores/libraryStorage";
import { initializePreferences } from "./stores/preferencesStorage";
import "./styles/app.css";

const legacyRoom = readPlaybackPath(location.pathname, "playback");
if (legacyRoom)
  history.replaceState(
    history.state,
    "",
    `${playbackUrl(legacyRoom.site, legacyRoom.roomId)}${location.search}${location.hash}`,
  );

const root = createRoot(document.getElementById("root")!);
const app = (
  <React.StrictMode>
    <AppearanceProvider>
      <App />
    </AppearanceProvider>
  </React.StrictMode>
);
if (location.pathname.startsWith("/live/")) {
  root.render(app);
  void initializeLibrary();
  void initializePreferences();
} else {
  root.render(
    <div className="loading" role="status">
      正在读取本地数据
    </div>,
  );
  void Promise.all([initializeLibrary(), initializePreferences()]).then(() =>
    root.render(app),
  );
}
