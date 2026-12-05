// Build-time helpers for app/PageData.elm and app/Route/SPLAT_.elm. Each
// elm-pages worker parses the big JSON files once and hands Elm one slice per
// page, so a document page never decodes the 7 MB texts.json in Elm, and an
// explorer page never decodes the list of every explorer page.
import { readFileSync } from "node:fs";

const cache = new Map<string, any>();

function load(file: string): any {
  if (!cache.has(file)) {
    cache.set(file, JSON.parse(readFileSync(file, "utf8")));
  }
  return cache.get(file);
}

export async function docText(id: string): Promise<string> {
  const texts = load("public/data/texts.json");
  return typeof texts[id] === "string" ? texts[id] : "";
}

export async function contexts(key: string): Promise<Record<string, string[]>> {
  return load("public/data/contexts.json")[key] || {};
}

// gen/views.json (scripts/page_index.py): { "<splat joined by />": meta }
export async function viewPaths(): Promise<string[][]> {
  return Object.keys(load("gen/views.json")).map((k) => k.split("/"));
}

export async function viewMeta(key: string): Promise<object | null> {
  return load("gen/views.json")[key] || null;
}
