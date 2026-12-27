// Comps, behind one interface so the source can change without the pages
// noticing.
//
//   const result = await getComps(card, env);
//   // { provider, basis: "asking" | "sold", query, n, median, low, high,
//   //   confidence: "high" | "medium" | "low", samples: [...], checkSoldUrl }
//
// COMPS_PROVIDERS (wrangler.toml) lists providers in order; the first one that
// answers is used. Only "ebay_active" exists today: eBay's current Buy It Now
// listings through the Browse API. Those are ASKING prices, and every result
// says so in `basis`, so nothing downstream can mistake them for sales.

import { buildQuery, summarise, words, PARALLEL_WORDS } from "./match.js";

// eBay app tokens last two hours. Workers keep module state between requests
// on the same isolate, so most lookups reuse one instead of asking again.
// Lookups that start together share one token request instead of each asking.
let tokenCache = { value: "", expires: 0 };
let tokenInFlight = null;

function ebayToken(env) {
  if (tokenCache.value && tokenCache.expires > Date.now() + 60000) return Promise.resolve(tokenCache.value);
  if (!tokenInFlight) tokenInFlight = fetchToken(env).finally(() => { tokenInFlight = null; });
  return tokenInFlight;
}

async function fetchToken(env) {
  const res = await fetch("https://api.ebay.com/identity/v1/oauth2/token", {
    method: "POST",
    headers: {
      authorization: "Basic " + btoa(env.EBAY_CLIENT_ID + ":" + env.EBAY_CLIENT_SECRET),
      "content-type": "application/x-www-form-urlencoded",
    },
    body: "grant_type=client_credentials&scope=" + encodeURIComponent("https://api.ebay.com/oauth/api_scope"),
  });
  let data = {};
  try { data = await res.json(); } catch (e) {}
  if (!res.ok || !data.access_token) {
    const err = new Error(res.status === 401 ? "eBay rejected the app keys. Check EBAY_CLIENT_ID and EBAY_CLIENT_SECRET." : "Could not reach eBay.");
    err.status = res.status === 401 ? 503 : 502;
    throw err;
  }
  tokenCache = { value: data.access_token, expires: Date.now() + (Number(data.expires_in) || 7200) * 1000 };
  return tokenCache.value;
}

export function resetTokenCache() { tokenCache = { value: "", expires: 0 }; tokenInFlight = null; }

const ebayActive = {
  name: "ebay_active",
  configured: (env) => !!(env.EBAY_CLIENT_ID && env.EBAY_CLIENT_SECRET),
  async lookup(card, env, query) {
    const token = await ebayToken(env);
    const url = "https://api.ebay.com/buy/browse/v1/item_summary/search?" + new URLSearchParams({
      q: query,
      category_ids: "261328", // Sports Trading Card Singles
      limit: "100",
      filter: "buyingOptions:{FIXED_PRICE},priceCurrency:USD",
    });
    const res = await fetch(url, { headers: { authorization: "Bearer " + token, "x-ebay-c-marketplace-id": "EBAY_US" } });
    let data = {};
    try { data = await res.json(); } catch (e) {}
    if (res.status === 401) resetTokenCache();
    if (!res.ok) {
      const err = new Error(res.status === 429 ? "eBay's daily lookup limit was reached. Try again later." : "eBay search failed.");
      err.status = res.status === 429 ? 429 : 502;
      throw err;
    }
    return summarise(data.itemSummaries || [], card, query);
  },
};

const PROVIDERS = { ebay_active: ebayActive };

export function compsProviders(env) {
  const order = String(env.COMPS_PROVIDERS || "ebay_active").split(",").map((s) => s.trim()).filter(Boolean);
  return order.map((n) => PROVIDERS[n]).filter((p) => p && p.configured(env));
}

// A typed search ("2023 prizm wemby 136") has no fields to match on. People
// type nicknames ("wemby") that titles don't contain, so names and set words
// are left to eBay's search; what must match is what can be checked exactly:
// the year, the card number, a print run (/99), a grade, and any parallel
// words that were typed. Without parallel words it is a base card, and the
// typed words themselves never count as a reason to drop a listing.
export function cardFromText(text) {
  const w = words(text);
  const year = w.find((x) => /^(19|20)\d{2}$/.test(x)) || "";
  const serial = w.find((x) => /^\/\d{1,4}$/.test(x)) || "";
  const graded = /\b(psa|bgs|sgc|cgc)\s*(10|[1-9](\.5)?)\b/i.exec(String(text));
  const gradeNum = graded ? graded[2] : "";
  const number = w.find((x) => x !== year && x !== gradeNum && /^\d{1,4}[a-z]?$/.test(x)) || "";
  const parallel = w.filter((x) => PARALLEL_WORDS.includes(x)).join(" ");
  return { year, number, serial_number: serial, grade: graded ? graded[0] : "", player: "", set: "", parallel, typedWords: w };
}

export async function getComps(card, env, { query } = {}) {
  const providers = compsProviders(env);
  if (!providers.length) {
    const err = new Error("Comps are not set up yet. Add EBAY_CLIENT_ID and EBAY_CLIENT_SECRET as Cloudflare secrets.");
    err.status = 503;
    throw err;
  }
  const q = query || buildQuery(card);
  let lastError;
  for (const p of providers) {
    try { return { provider: p.name, ...(await p.lookup(card, env, q)) }; }
    catch (e) { lastError = e; }
  }
  throw lastError;
}
