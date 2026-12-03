// Everview key server: a Cloudflare Worker.
//
// The Mac app never holds API keys. It asks this server, which adds the secret keys and talks to
// Unsplash (photo search) and Google Gemini (turning a description into search ideas).
// Secrets (set in the Cloudflare dashboard, never in this file):
//   UNSPLASH_ACCESS_KEY, GEMINI_API_KEY        optional: GEMINI_MODEL (default gemini-flash-latest)
//
// Endpoints used by the app:
//   GET  /search?query=…&page=1&per_page=15   → Unsplash search results (JSON, unchanged)
//   POST /expand  {"description": "…", "avoiding": ["…"]}  → {"queries": ["…", …]}
//   GET  /track?id=<photo id>                 → tells Unsplash a photo was used (their API rule)

const UNSPLASH = "https://api.unsplash.com";
const CACHE_SECONDS = 3600; // identical searches within an hour don't use up the Unsplash quota

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    try {
      if (!allowRequest(request)) return json({ error: "Too many requests, slow down." }, 429);

      if (url.pathname === "/search" && request.method === "GET") return await search(url, env, ctx);
      if (url.pathname === "/expand" && request.method === "POST") return await expand(request, env, ctx);
      if (url.pathname === "/track" && request.method === "GET") return await track(url, env, ctx);
      if (url.pathname === "/" && request.method === "GET") return json({ ok: true, service: "everview" });
      return json({ error: "Not found" }, 404);
    } catch (error) {
      console.error(error);
      return json({ error: "Server error" }, 500);
    }
  },
};

// ---------- /search ----------

async function search(url, env, ctx) {
  const query = (url.searchParams.get("query") || "").trim();
  const page = clampInt(url.searchParams.get("page"), 1, 50, 1);
  const perPage = clampInt(url.searchParams.get("per_page"), 1, 30, 15);
  if (!query || query.length > 100) return json({ error: "query must be 1–100 characters" }, 400);
  if (!env.UNSPLASH_ACCESS_KEY) return json({ error: "Server is missing UNSPLASH_ACCESS_KEY" }, 500);

  const upstream = new URL(UNSPLASH + "/search/photos");
  upstream.search = new URLSearchParams({
    query: query.toLowerCase(),
    page: String(page),
    per_page: String(perPage),
    orientation: "landscape",
    content_filter: "high",
  }).toString();

  // Cache by the normalised Unsplash URL (the key is a header, so it's not part of the cache key).
  const cache = caches.default;
  const cacheKey = new Request(upstream.toString());
  const cached = await cache.match(cacheKey);
  if (cached) return cached;

  const response = await fetch(upstream, {
    headers: { Authorization: "Client-ID " + env.UNSPLASH_ACCESS_KEY, "Accept-Version": "v1" },
  });
  const body = await response.text();
  const result = new Response(body, {
    status: response.status,
    headers: {
      "Content-Type": "application/json",
      "Cache-Control": response.ok ? `public, max-age=${CACHE_SECONDS}` : "no-store",
    },
  });
  if (response.ok) ctx.waitUntil(cache.put(cacheKey, result.clone()));
  return result;
}

// ---------- /expand ----------

async function expand(request, env, ctx) {
  let input;
  try {
    input = await request.json();
  } catch {
    return json({ error: "Body must be JSON" }, 400);
  }
  const description = String(input.description || "").trim();
  const avoiding = Array.isArray(input.avoiding)
    ? input.avoiding.slice(0, 20).map((q) => String(q).slice(0, 100))
    : [];
  if (!description || description.length > 200) return json({ error: "description must be 1–200 characters" }, 400);
  if (!env.GEMINI_API_KEY) return json({ error: "Server is missing GEMINI_API_KEY" }, 500);

  // Same description → same search ideas for an hour.
  const cache = caches.default;
  const cacheKey = new Request(
    "https://cache.everview.internal/expand?" +
      new URLSearchParams({ d: description.toLowerCase(), a: avoiding.join("|").toLowerCase() })
  );
  const cached = await cache.match(cacheKey);
  if (cached) return cached;

  // Google's models are sometimes overloaded (HTTP 503) or rate limited (429). When that happens,
  // fall back to the lighter Flash-Lite model, which is usually available.
  const models = [env.GEMINI_MODEL || "gemini-flash-latest", "gemini-flash-lite-latest"];
  let response = null;
  for (const model of [...new Set(models)]) {
    response = await fetch(
      `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(model)}:generateContent`,
      {
        method: "POST",
        headers: { "Content-Type": "application/json", "x-goog-api-key": env.GEMINI_API_KEY },
        body: JSON.stringify({
          contents: [{ role: "user", parts: [{ text: prompt(description, avoiding) }] }],
          generationConfig: { responseMimeType: "application/json", temperature: 1.0 },
        }),
      }
    );
    if (response.ok) break;
    console.error("Gemini error", model, response.status, await response.text());
    if (![429, 500, 503].includes(response.status)) break; // a real error (e.g. bad key): don't retry
  }
  if (!response || !response.ok) {
    return json({ error: "Gemini request failed", status: response ? response.status : 0 }, 502);
  }
  const data = await response.json();
  const text = (data.candidates?.[0]?.content?.parts || []).map((p) => p.text || "").join("");
  const result = json({ queries: parseQueries(text) }, 200, `public, max-age=${CACHE_SECONDS}`);
  ctx.waitUntil(cache.put(cacheKey, result.clone()));
  return result;
}

// Kept in sync with GeminiQueryExpander.prompt in the app.
function prompt(description, avoiding) {
  let text =
    "You pick desktop wallpaper photos from a stock photo site such as Unsplash.\n" +
    "Turn the user's description into 6 short search queries (2-5 words each).\n" +
    "Keep the subject and mood of the description, but vary the scenes, angles, seasons and times of day " +
    "so the wallpapers don't all look the same. Use plain words a photo site search understands.\n" +
    "Return only a JSON array of strings.\n\n" +
    `Description: "${description}"`;
  if (avoiding.length) text += `\nDo not repeat these queries: ${avoiding.join("; ")}`;
  return text;
}

function parseQueries(text) {
  let cleaned = text.trim().replace(/^```(?:json)?/, "").replace(/```$/, "").trim();
  let raw = [];
  try {
    const parsed = JSON.parse(cleaned);
    raw = Array.isArray(parsed) ? parsed : parsed.queries || Object.values(parsed)[0] || [];
  } catch {
    raw = [];
  }
  const seen = new Set();
  const result = [];
  for (const q of raw) {
    const trimmed = String(q).trim().slice(0, 80);
    if (!trimmed || seen.has(trimmed.toLowerCase())) continue;
    seen.add(trimmed.toLowerCase());
    result.push(trimmed);
    if (result.length === 8) break;
  }
  return result;
}

// ---------- /track ----------

async function track(url, env, ctx) {
  const id = url.searchParams.get("id") || "";
  if (!/^[A-Za-z0-9_-]{1,40}$/.test(id)) return json({ error: "Invalid id" }, 400);
  if (!env.UNSPLASH_ACCESS_KEY) return json({ error: "Server is missing UNSPLASH_ACCESS_KEY" }, 500);
  ctx.waitUntil(
    fetch(`${UNSPLASH}/photos/${id}/download`, {
      headers: { Authorization: "Client-ID " + env.UNSPLASH_ACCESS_KEY, "Accept-Version": "v1" },
    })
  );
  return new Response(null, { status: 204 });
}

// ---------- helpers ----------

// A simple per-visitor limit (per server instance): 120 requests a minute is far more than the app needs.
const hits = new Map();
function allowRequest(request) {
  const ip = request.headers.get("CF-Connecting-IP") || "unknown";
  const now = Date.now();
  const entry = hits.get(ip);
  if (!entry || now > entry.reset) {
    hits.set(ip, { count: 1, reset: now + 60_000 });
    if (hits.size > 10_000) hits.clear();
    return true;
  }
  entry.count += 1;
  return entry.count <= 120;
}

function clampInt(value, min, max, fallback) {
  const n = parseInt(value, 10);
  return Number.isFinite(n) ? Math.min(max, Math.max(min, n)) : fallback;
}

function json(body, status = 200, cacheControl = "no-store") {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": cacheControl },
  });
}
