import { memo } from "react";
import { parseMessage } from "./emotes";

export const MessageContent = memo(function MessageContent({
  siteId,
  text,
}: {
  siteId: string;
  text: string;
}) {
  return parseMessage(siteId, text).map((part, index) =>
    part.type === "text" ? part.text : (
      <img
        key={index}
        className="danmaku-emote"
        src={part.src}
        alt={part.text}
        title={part.text}
        draggable={false}
        decoding="async"
      />
    ),
  );
});
