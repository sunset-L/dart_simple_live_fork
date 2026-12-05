import { useCallback, useEffect, useState } from "react";
import {
  initializeLibrary,
  loadLibrary,
  refreshLibrary,
  saveLibrary,
  watchLibrary,
} from "./libraryStorage";
import type { Library } from "../types/library";
export function useLibrary() {
  const [data, setData] = useState(() => loadLibrary().data);
  useEffect(() => {
    const reload = () => setData(loadLibrary().data);
    const stop = watchLibrary(reload);
    reload();
    void refreshLibrary();
    return stop;
  }, []);
  const update = useCallback(async (transform: (data: Library) => Library) => {
    await initializeLibrary();
    for (let attempt = 0; attempt < 3; attempt++) {
      const current = loadLibrary();
      if (current.error) throw new Error(current.error);
      try {
        await saveLibrary(transform(current.data));
        return;
      } catch (error) {
        if (
          !(error instanceof Error) ||
          !error.message.startsWith("数据已在其他页面更新") ||
          attempt === 2
        )
          throw error;
      }
    }
  }, []);
  return { data, update };
}
