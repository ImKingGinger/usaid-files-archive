// Build-time helpers for app/PageData.elm. Each elm-pages worker parses the
// big JSON files once and hands Elm one slice per page, so a document page
// never decodes the 7 MB texts.json in Elm.
import { readFileSync } from "node:fs";

const cache = new Map<string, any>();

function load(name: string): any {
  if (!cache.has(name)) {
    cache.set(name, JSON.parse(readFileSync(`public/data/${name}`, "utf8")));
  }
  return cache.get(name);
}

export async function docText(id: string): Promise<string> {
  const texts = load("texts.json");
  return typeof texts[id] === "string" ? texts[id] : "";
}

export async function contexts(key: string): Promise<Record<string, string[]>> {
  return load("contexts.json")[key] || {};
}
