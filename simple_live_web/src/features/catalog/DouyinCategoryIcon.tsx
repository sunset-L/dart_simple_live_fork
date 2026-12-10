import { useState } from "react";
import { Grid2X2 } from "lucide-react";
import { Picture } from "../../components/Picture";
import type { Category } from "../../services/libraryData";
import { safeImage } from "../../services/media";

// 与手机端分类页共用同一组斗鱼和哔哩哔哩的分类图标。
const douyinCategoryIcons = new Map([
  ["聊天", "https://i0.hdslb.com/bfs/vc/a95b25ebec1e009870c2e3dd823e8cae50fa5223.png@100w.png"],
  ["音乐", "https://i0.hdslb.com/bfs/vc/72b93ddafdf63c9f0b626ad546847a3c03c92b6f.png@100w.png"],
  ["游戏", "https://sta-op.douyucdn.cn/dycatr/e8d2f2deca2025ec12874d6d6792489a.png"],
  ["二次元", "https://sta-op.douyucdn.cn/dycatr/346f48f437946cd2ef2a00bb0314e6f3.jpg"],
  ["舞蹈", "https://i0.hdslb.com/bfs/vc/5837fa9608fab6c1465ec29c5abecab44f7bc376.png@100w.png"],
  ["文化", "https://i0.hdslb.com/bfs/live/daca5556d70a19771884818ef47525d701105712.png@100w.png"],
  ["生活", "https://i0.hdslb.com/bfs/live/fd7a23073b7ff9c7260c2fa8bf50e3738ecdc60a.png@100w.png"],
  ["运动", "https://message.biliimg.com/bfs/im/3ac39fd658fa60aa3153be392ed18cb0f7758953.png@100w.png"],
  ["三角洲行动", "https://sta-op.douyucdn.cn/dycatr/dea05a0997c94c6698f319f29da955da.png"],
  ["王者荣耀", "https://sta-op.douyucdn.cn/dycatr/0d96d63ee9550728acd899d66eee3625.png"],
  ["和平精英", "https://sta-op.douyucdn.cn/dycatr/8560eb4cba9e734a0d7408f6a9b9efb8.png"],
  ["英雄联盟", "https://sta-op.douyucdn.cn/dycatr/1de1ea5215b513cf4f5b3c326f5f9657.png"],
  ["无畏契约", "https://sta-op.douyucdn.cn/dycatr/1ce37f9b81ca774c9b627528e371daac.png"],
  ["QQ飞车端游", "https://cs-op.douyucdn.cn/dycatr/game_cate/301b7135d0eb2ee5c5bc97fd8f2ae635.jpg"],
  ["火影忍者手游", "https://i0.hdslb.com/bfs/vc/f2f30d97710a2f017efe8a0ad9a8b55aac82ca1f.png@100w.png"],
  ["金铲铲之战", "https://sta-op.douyucdn.cn/dycatr/4594694d441d5723db9b2365c136b0d8.png"],
]);

export function DouyinCategoryIcon({ name, pic }: Pick<Category, "name" | "pic">) {
  const apiIcon = safeImage(pic?.trim());
  const mappedIcon = douyinCategoryIcons.get(name.trim());
  const sources: string[] = [];
  if (apiIcon !== "/assets/logo.png") sources.push(apiIcon);
  if (mappedIcon && mappedIcon !== apiIcon) sources.push(mappedIcon);
  return <CategoryIconImage key={JSON.stringify(sources)} sources={sources} />;
}

function CategoryIconImage({ sources }: { sources: string[] }) {
  const [sourceIndex, setSourceIndex] = useState(0);
  const src = sources[sourceIndex];
  if (src) {
    return (
      <Picture
        key={src}
        src={src}
        onError={() => setSourceIndex(sourceIndex + 1)}
      />
    );
  }
  return (
    <Grid2X2
      className="category-card-icon-placeholder"
      size={35}
      aria-hidden="true"
    />
  );
}
