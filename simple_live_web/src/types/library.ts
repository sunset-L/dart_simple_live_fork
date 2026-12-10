export interface Follow {
  id: string;
  roomId: string;
  siteId: string;
  userName: string;
  face: string;
  addTime: string;
}

export interface History extends Omit<Follow, "addTime"> {
  updateTime: string;
}

export interface Library {
  follows: Follow[];
  histories: History[];
  blocked: string[];
}

export interface Room {
  roomId: string;
  siteId: string;
  title: string;
  cover: string;
  userName: string;
  online: number;
  isRecord?: boolean;
}

export interface Anchor {
  roomId: string;
  siteId: string;
  userName: string;
  avatar: string;
  liveStatus: boolean;
  online: number;
}

export interface Category {
  id: string;
  parentId: string;
  name: string;
  pic: string | null;
}

export interface CategoryGroup {
  id: string;
  name: string;
  children: Category[];
}

export type Selection = {
  follows: boolean;
  histories: boolean;
  blocked: boolean;
  bilibili: boolean;
  douyu: boolean;
  douyin: boolean;
  kuaishou: boolean;
};

export type Archive = Record<string, Uint8Array>;
