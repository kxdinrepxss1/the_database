// Comps: the matching rules against realistic eBay titles, then /api/comps
// against a fake eBay and a fake Supabase.
import { rejectReason, buildQuery, cardKey, summarise, withoutOutliers, parseGrade, checkSoldUrl } from "../worker/comps/match.js";
import { cardFromText, resetTokenCache } from "../worker/comps/index.js";
import worker from "../worker/index.js";

let failed = false;
function check(name, got, want) {
  const ok = JSON.stringify(got) === JSON.stringify(want);
  console.log(`${ok ? "ok  " : "FAIL"} ${name}${ok ? "" : `: got ${JSON.stringify(got)}, want ${JSON.stringify(want)}`}`);
  if (!ok) failed = true;
}

// ---- Matching ---------------------------------------------------------------
const wemby = { player: "Victor Wembanyama", year: "2023", set: "Panini Prizm", number: "#136", parallel: "Base", grade: "Raw", team: "Spurs" };
const keep = (title, card = wemby) => rejectReason(title, card);

check("the same card matches", keep("2023 Panini Prizm Victor Wembanyama #136 Rookie RC Spurs"), "");
check("a lot is not a comp", keep("2023 Panini Prizm Victor Wembanyama #136 RC Lot of 3"), "not a single card");
check("a different year is not", keep("2024 Panini Prizm Victor Wembanyama #136"), "different year");
check("a different number is not", keep("2023 Panini Prizm Victor Wembanyama #13 RC"), "different card number");
check("a number inside another number does not count", keep("2023 Panini Prizm Victor Wembanyama #1360"), "different card number");
check("a different set is not", keep("2023 Panini Select Victor Wembanyama #136"), "different set");
check("a Silver parallel is not a comp for base", keep("2023 Panini Prizm Victor Wembanyama #136 Silver Prizm RC"), "a parallel (silver)");
check("nor a numbered one", keep("2023 Panini Prizm Victor Wembanyama #136 Blue /199"), "numbered parallel");
check("the set's own name is not taken for a parallel", keep("2023 Panini Prizm Victor Wembanyama #136 RC Rookie"), "");
check("a graded copy is not a comp for raw", keep("2023 Panini Prizm Victor Wembanyama #136 PSA 10 GEM MINT"), "graded");

const silver = { ...wemby, parallel: "Silver" };
check("for a Silver card, a Silver listing matches", keep("2023 Panini Prizm Victor Wembanyama #136 Silver Prizm RC", silver), "");
check("and a base listing does not", keep("2023 Panini Prizm Victor Wembanyama #136 RC", silver), "different parallel");
// From a live lookup: a plain Refractor was being priced with Green Refractors.
const harperRef = { player: "Bryce Harper", year: "2012", set: "Bowman Chrome", number: "214", parallel: "Refractor", grade: "Raw" };
check("a plain Refractor matches a plain Refractor", keep("2012 Bowman Chrome Bryce Harper #214 Refractor RC", harperRef), "");
check("but not a Green Refractor", keep("2012 Bowman Chrome - Bryce Harper #214 Green Refractor (RC)", harperRef), "a different parallel (green)");
check("and a Green Refractor card still matches Green Refractors",
  keep("2012 Bowman Chrome Green Refractor Bryce Harper #214 RC", { ...harperRef, parallel: "Green Refractor" }), "");
check("an unnumbered parallel is not priced off a numbered one", keep("2012 Bowman Chrome Bryce Harper #214 Refractor /500", harperRef), "numbered parallel");
check("a GMA slab is not a raw card", keep("2012 Bowman Chrome Bryce Harper #214 Refractor GMA 8.5 NM-MT+ ROOKIE", harperRef), "graded");
const greenWave = { ...wemby, parallel: "Green Wave" };
check("every word of a parallel must be there", keep("2023 Panini Prizm Victor Wembanyama #136 Green Prizm", greenWave), "different parallel");

const psa10 = { ...wemby, grade: "PSA 10" };
check("a PSA 10 matches a PSA 10", keep("2023 Panini Prizm Victor Wembanyama #136 PSA 10 Gem Mint", psa10), "");
check("not a PSA 9", keep("2023 Panini Prizm Victor Wembanyama #136 PSA 9 Mint", psa10), "different grade");
check("not a BGS", keep("2023 Panini Prizm Victor Wembanyama #136 BGS 9.5", psa10), "different grader");
check("not a raw card", keep("2023 Panini Prizm Victor Wembanyama #136 RC", psa10), "different grader");

const numbered = { ...wemby, parallel: "Gold", serial_number: "07/10" };
check("a print run must match", keep("2023 Panini Prizm Victor Wembanyama #136 Gold /10", numbered), "");
check("not another print run", keep("2023 Panini Prizm Victor Wembanyama #136 Gold Vinyl /5", numbered), "different print run");

const shough = { player: "Tyler Shough", year: "2025", set: "Panini Donruss", number: "PJA-TSH", parallel: "Phenom Jersey Auto", grade: "Raw" };
check("a lettered card number matches", keep("2025 Donruss Panini Tyler Shough Phenom Jersey Auto PJA-TSH Saints", shough), "");
check("a player with a suffix is matched by last name",
  keep("2024 Topps Chrome Ken Griffey #1", { player: "Ken Griffey Jr.", year: "2024", set: "Topps Chrome", number: "1", grade: "Raw" }), "");

check("grades are read", [parseGrade("PSA 10"), parseGrade("BGS 9/10"), parseGrade("Raw")],
  [{ grader: "psa", grade: "10" }, { grader: "bgs", grade: "9" }, null]);
check("the search is short and specific", buildQuery({ ...silver, grade: "PSA 10" }), "2023 Panini Prizm Victor Wembanyama #136 Silver PSA 10");
check("a base search leaves the parallel out", buildQuery(wemby), "2023 Panini Prizm Victor Wembanyama #136");
check("base and Silver are cached separately", cardKey(wemby) === cardKey(silver), false);
check("but the same card asked twice is one key", cardKey(wemby) === cardKey({ ...wemby, number: "136" }), true);
check("the sold link opens eBay's sold results",
  checkSoldUrl("2023 Prizm #136").includes("LH_Sold=1&LH_Complete=1"), true);

// ---- Typed searches ----------------------------------------------------------
const typed = cardFromText("2023 prizm wemby 136");
check("a typed search keeps the year and number", [typed.year, typed.number], ["2023", "136"]);
check("a nickname does not have to be in the title", rejectReason("2023 Panini Prizm Victor Wembanyama #136 RC", typed), "");
check("but the number does", rejectReason("2023 Panini Prizm Victor Wembanyama #13 RC", typed), "different card number");
check("typed without a color, a parallel is left out", rejectReason("2023 Panini Prizm Victor Wembanyama #136 Silver", typed), "a parallel (silver)");
const typedSilver = cardFromText("2023 prizm wemby 136 silver psa 10");
check("typed with a color and grade, both are required",
  [rejectReason("2023 Panini Prizm Victor Wembanyama #136 Silver PSA 10", typedSilver), rejectReason("2023 Panini Prizm Victor Wembanyama #136 PSA 10", typedSilver)],
  ["", "different parallel"]);
check("a typed grade number is not taken for the card number", typedSilver.number, "136");

// ---- Turning listings into comps -------------------------------------------
check("outliers are dropped", withoutOutliers([2, 2.5, 3, 3, 3.5, 4, 40]), [2, 2.5, 3, 3, 3.5, 4]);
check("fewer than four prices are all kept, in order", withoutOutliers([1, 50, 2]), [1, 2, 50]);
const item = (title, price, ship = 0, url = "https://www.ebay.com/itm/1") => ({ title, price: { value: String(price), currency: "USD" }, shippingOptions: [{ shippingCost: { value: String(ship) } }], itemWebUrl: url, seller: { username: "someone", feedbackPercentage: "99.9" } });
const items = [
  item("2023 Panini Prizm Victor Wembanyama #136 RC", 9.99, 1.36),
  item("2023 Panini Prizm Victor Wembanyama #136 Rookie", 12, 0),
  item("2023 Panini Prizm Victor Wembanyama #136 RC Spurs", 10, 1),
  item("2023 Panini Prizm Victor Wembanyama #136 RC", 11.5, 0),
  item("2023 Panini Prizm Victor Wembanyama #136 RC MINT!!!", 150, 0),
  item("2023 Panini Prizm Victor Wembanyama #136 Silver", 40, 0),
  item("2023 Panini Prizm Victor Wembanyama #136 PSA 10", 90, 0),
  item("2023 Panini Prizm Wembanyama #136 lot of 5", 45, 0),
];
const c = summarise(items, wemby, "q");
check("only the real comps are counted, with the outlier dropped", c.n, 4);
check("prices include shipping", [c.low, c.high], [11, 12]);
check("the median is of totals", c.median, 11.43);
check("they are labelled as asking prices", c.basis, "asking");
check("four comps is medium confidence", c.confidence, "medium");
check("the listings behind the number are kept, closest first", c.samples.length, 4);
check("no seller is ever kept", JSON.stringify(c).includes("someone"), false);
check("what was dropped is counted by reason", [c.dropped.outliers, c.dropped["a parallel (silver)"], c.dropped.graded, c.dropped["not a single card"]], [1, 1, 1, 1]);
const few = summarise(items.slice(0, 2), wemby, "q");
check("fewer than three good matches is low confidence", few.confidence, "low");
check("no matches at all gives no price", summarise([], wemby, "q").median, null);

// ---- /api/comps --------------------------------------------------------------
const SUPA = "https://example.supabase.co";
const env = { SUPABASE_URL: SUPA, SUPABASE_PUBLISHABLE_KEY: "pk", EBAY_CLIENT_ID: "id", EBAY_CLIENT_SECRET: "secret" };
let calls, snapshots, used, tokenCalls;
function fake({ ebayStatus = 200, cached = null, tokenStatus = 200 } = {}) {
  calls = []; snapshots = []; tokenCalls = 0;
  globalThis.fetch = async (url, opts = {}) => {
    const u = String(url);
    calls.push((opts.method || "GET") + " " + u);
    if (u.includes("/auth/v1/user")) return new Response(JSON.stringify({ id: "user-1" }), { status: 200 });
    if (u.includes("/identity/v1/oauth2/token")) {
      tokenCalls++;
      return new Response(JSON.stringify(tokenStatus === 200 ? { access_token: "tok", expires_in: 7200 } : { error: "invalid_client" }), { status: tokenStatus });
    }
    if (u.includes("/buy/browse/v1/item_summary/search")) {
      if (ebayStatus !== 200) return new Response("{}", { status: ebayStatus });
      const q = new URL(u).searchParams.get("q");
      const silverWanted = q.includes("Silver");
      return new Response(JSON.stringify({ itemSummaries: silverWanted
        ? [item("2023 Panini Prizm Victor Wembanyama #136 Silver Prizm", 30), item("2023 Panini Prizm Victor Wembanyama #136 Silver", 34), item("2023 Panini Prizm Victor Wembanyama #136 Silver RC", 32)]
        : items }), { status: 200 });
    }
    if (u.includes("/rest/v1/comps_snapshots") && (opts.method || "GET") === "POST") {
      snapshots.push(JSON.parse(opts.body));
      return new Response("", { status: 201 });
    }
    if (u.includes("/rest/v1/comps_snapshots?select=id")) return new Response("[]", { status: 200, headers: { "content-range": `0-0/${used}` } });
    if (u.includes("/rest/v1/comps_snapshots?select=*")) return new Response(JSON.stringify(cached && u.includes(encodeURIComponent(cached.card_key)) ? [cached] : []), { status: 200 });
    throw new Error("unexpected fetch " + u);
  };
}
const ask = (body, extraEnv = {}, headers = { authorization: "Bearer t" }) => worker.fetch(new Request("https://x/api/comps", {
  method: "POST", headers: { "content-type": "application/json", ...headers }, body: JSON.stringify(body),
}), { ...env, ...extraEnv });

used = 0; resetTokenCache(); fake();
let res = await ask({ card: wemby, readings: ["Silver"] });
check("a card lookup succeeds", res.status, 200);
let body = await res.json();
check("one result per reading, the card's own first", body.results.map((r) => r.reading), ["Base", "Silver"]);
check("each priced on its own listings", body.results.map((r) => r.median), [11.43, 32]);
check("eBay is searched in the trading-card category, Buy It Now only",
  calls.filter((c) => c.includes("item_summary/search")).every((c) => c.includes("category_ids=261328") && decodeURIComponent(c).includes("buyingOptions:{FIXED_PRICE}")), true);
check("one token serves both searches", tokenCalls, 1);
check("both results are saved for the day", snapshots.map((s) => s.card_key), [cardKey(wemby), cardKey(silver)]);
check("saved for this collector", snapshots.every((s) => s.user_id === "user-1"), true);
check("saved without any seller", JSON.stringify(snapshots).includes("someone"), false);
check("and the result says it was fresh", body.results[0].cached, false);

fake({ cached: { card_key: cardKey(wemby), provider: "ebay_active", basis: "asking", query: "2023 Panini Prizm Victor Wembanyama #136", n: 6, median: "10.50", low: "9", high: "12", samples: [], fetched_at: "2026-12-27T00:00:00Z" } });
res = await ask({ card: wemby });
body = await res.json();
check("a card looked up today comes from the cache", body.results[0].cached, true);
check("with its numbers", [body.results[0].median, body.results[0].confidence], [10.5, "medium"]);
check("and no eBay call", calls.some((c) => c.includes("ebay.com")), false);

fake();
res = await ask({ query: "2023 prizm wemby 136" });
body = await res.json();
check("a typed search works", [res.status, body.results[0].n], [200, 4]);
check("and searches eBay for exactly what was typed", decodeURIComponent(calls.find((c) => c.includes("item_summary")).replace(/\+/g, " ")).includes("q=2023 prizm wemby 136"), true);

used = 300; fake();
res = await ask({ card: { ...wemby, number: "137" } });
check("the daily limit is enforced", res.status, 429);
check("before eBay is called", calls.some((c) => c.includes("ebay.com")), false);
used = 0;

fake();
res = await ask({ card: wemby }, {}, {});
check("signed out is refused", res.status, 401);
check("without calling eBay", calls.some((c) => c.includes("ebay.com")), false);

res = await ask({ card: wemby }, { EBAY_CLIENT_ID: "", EBAY_CLIENT_SECRET: "" });
check("without eBay keys it says what to add", [res.status, (await res.json()).error.includes("EBAY_CLIENT_ID")], [503, true]);

resetTokenCache(); fake({ tokenStatus: 401 });
res = await ask({ card: { ...wemby, number: "138" } });
check("rejected eBay keys are reported plainly", [res.status, (await res.json()).error.includes("rejected the app keys")], [503, true]);

resetTokenCache(); fake({ ebayStatus: 429 });
res = await ask({ card: { ...wemby, number: "139" } });
check("eBay's own limit is reported plainly", [res.status, (await res.json()).error.includes("daily lookup limit")], [429, true]);

fake();
res = await ask({ card: {} });
check("an empty card is refused", res.status, 400);

console.log(failed ? "\nFAILED" : "\nAll comps checks passed");
process.exit(failed ? 1 : 0);
