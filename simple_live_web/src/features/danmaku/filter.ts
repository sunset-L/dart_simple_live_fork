import { RE2JS } from "re2js";

export function createFilter(words: string[]) {
  const patterns = words.map((word) => {
    if (!word.startsWith("/") || !word.endsWith("/") || word.length < 3)
      return word;
    try {
      return RE2JS.compile(word.slice(1, -1));
    } catch {
      return null;
    }
  });
  return (text: string) =>
    !patterns.some((pattern) =>
      typeof pattern === "string"
        ? text.includes(pattern)
        : pattern?.test(text),
    );
}
