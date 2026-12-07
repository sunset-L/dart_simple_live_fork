import douyin from "./douyin.json";

interface EmotePack {
  baseUrl: string;
  images: Readonly<Record<string, string>>;
}

// Keep platform vocabularies separate: identical names can have different art.
// Add future packs here and store their images in assets/emotes/<siteId>/.
const packs: Readonly<Record<string, EmotePack | undefined>> = {
  douyin: { baseUrl: "/assets/emotes/douyin/", images: douyin },
  bilibili: undefined,
  douyu: undefined,
  huya: undefined,
};

export type MessagePart =
  | { type: "text"; text: string }
  | { type: "emote"; text: string; src: string };

export function parseMessage(siteId: string, text: string): MessagePart[] {
  const pack = Object.hasOwn(packs, siteId) ? packs[siteId] : undefined;
  if (!pack) return [{ type: "text", text }];
  const parts: MessagePart[] = [];
  let start = 0;
  for (const match of text.matchAll(/\[[^\[\]\r\n]+\]/g)) {
    const token = match[0];
    if (!Object.hasOwn(pack.images, token)) continue;
    if (match.index > start)
      parts.push({ type: "text", text: text.slice(start, match.index) });
    parts.push({ type: "emote", text: token, src: pack.baseUrl + pack.images[token] });
    start = match.index + token.length;
  }
  if (start < text.length) parts.push({ type: "text", text: text.slice(start) });
  return parts;
}

// DOM rendering and React chat rendering share the parser and image dimensions.
// Never interpret incoming message content as HTML.
export function appendMessage(element: HTMLElement, parts: readonly MessagePart[]) {
  const fragment = document.createDocumentFragment();
  for (const part of parts) {
    if (part.type === "text") fragment.append(document.createTextNode(part.text));
    else {
      const image = document.createElement("img");
      image.className = "danmaku-emote";
      image.src = part.src;
      image.alt = image.title = part.text;
      image.draggable = false;
      image.decoding = "async";
      fragment.append(image);
    }
  }
  element.replaceChildren(fragment);
}
