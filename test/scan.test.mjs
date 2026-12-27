// Exercises /api/scan-card against a mocked Supabase + OpenAI.
import worker from "../worker/index.js";

const SUPA = "https://example.supabase.co";
const env = {
  SUPABASE_URL: SUPA,
  SUPABASE_PUBLISHABLE_KEY: "sb_publishable_test",
  OPENAI_API_KEY: "sk-test",
};

const PNG = "data:image/jpeg;base64,AAAA";
let calls, lastGemini, geminiStatus = 200, geminiCard = null;

function mockFetch({ scanCount = 0, tableMissing = false, logFails = false, openaiCard = null }) {
  calls = [];
  globalThis.fetch = async (url, opts = {}) => {
    const u = String(url);
    calls.push((opts.method || "GET") + " " + u.replace(SUPA, ""));
    if (u.includes("/auth/v1/user"))
      return new Response(JSON.stringify({ id: "user-abc", email: "a@b.c" }), { status: 200 });
    if (u.includes("/rest/v1/scan_events?")) {
      if (tableMissing) return new Response('{"message":"relation does not exist"}', { status: 404 });
      return new Response("[]", { status: 200, headers: { "content-range": `0-0/${scanCount}` } });
    }
    if (u.includes("/rest/v1/scan_events"))
      return new Response("", { status: logFails ? 401 : 201 });
    if (u.includes("generativelanguage.googleapis.com")) {
      lastGemini = { url: u, headers: opts.headers, body: JSON.parse(opts.body) };
      if (geminiStatus !== 200) return new Response(JSON.stringify({ error: { message: "quota" } }), { status: geminiStatus });
      return new Response(JSON.stringify({ candidates: [{ content: { parts: [
        { text: "thinking...", thought: true },
        { text: JSON.stringify(geminiCard || { player: "Victor Wembanyama", year: "2023", set: "Prizm", number: "136", parallel: "Silver", sport: "Basketball", team: "Spurs", grade: "Raw", serial_number: "", confidence: "HIGH" }) },
      ] } }] }), { status: 200 });
    }
    if (u.includes("api.openai.com"))
      return new Response(JSON.stringify({
        output: [{ content: [{ type: "output_text", text: JSON.stringify(openaiCard || { player: "Aaron Judge", year: "2024", set: "Topps Chrome", number: "#50", parallel: "Base", sport: "Baseball", team: "New York Yankees", grade: "Raw", serial_number: "", confidence: "high" }) }] }],
      }), { status: 200 });
    throw new Error("unexpected fetch: " + u);
  };
}

const scan = (extraEnv = {}) => worker.fetch(new Request("https://x/api/scan-card", {
  method: "POST",
  headers: { authorization: "Bearer token-xyz", "content-type": "application/json" },
  body: JSON.stringify(extraEnv.__body || { front: PNG }),
}), { ...env, ...extraEnv });

let failed = false;
const check = (name, got, want) => {
  const ok = got === want;
  if (!ok) failed = true;
  console.log(`${ok ? "ok  " : "FAIL"} ${name}: got ${got}, want ${want}`);
};

// 1. Under the limit -> succeeds and returns the card.
mockFetch({ scanCount: 3 });
let res = await scan();
check("under limit", res.status, 200);
const body = await res.json();
check("returns identified player", body.card && body.card.player, "Aaron Judge");
check("logged the scan before calling OpenAI",
  calls.indexOf("POST /rest/v1/scan_events") < calls.findIndex(c => c.includes("openai")), true);

// 2. At the limit -> 429, and OpenAI is never called.
mockFetch({ scanCount: 25 });
res = await scan();
check("at default limit of 25", res.status, 429);
check("no OpenAI call when rate limited", calls.some(c => c.includes("openai")), false);
check("no scan logged when rate limited", calls.includes("POST /rest/v1/scan_events"), false);

// 3. Over the limit.
mockFetch({ scanCount: 99 });
check("over limit", (await scan()).status, 429);

// 4. Configurable limit.
mockFetch({ scanCount: 5 });
check("custom SCAN_DAILY_LIMIT=5 blocks at 5", (await scan({ SCAN_DAILY_LIMIT: "5" })).status, 429);
mockFetch({ scanCount: 4 });
check("custom SCAN_DAILY_LIMIT=5 allows at 4", (await scan({ SCAN_DAILY_LIMIT: "5" })).status, 200);

// 5. scan_events table not created yet -> fail closed, no OpenAI spend.
mockFetch({ tableMissing: true });
res = await scan();
check("missing table fails closed", res.status, 503);
check("no OpenAI call when table missing", calls.some(c => c.includes("openai")), false);

// 6. Logging the scan fails -> refuse rather than spend unmetered.
mockFetch({ logFails: true });
res = await scan();
check("unloggable scan refused", res.status, 503);
check("no OpenAI call when logging fails", calls.some(c => c.includes("openai")), false);

// 7. The 24h window is passed to Supabase.
mockFetch({ scanCount: 0 });
await scan();
const countCall = calls.find(c => c.includes("scan_events?select=id"));
check("count query filters by user", countCall.includes("user_id=eq.user-abc"), true);
check("count query filters by created_at", countCall.includes("created_at=gte."), true);

// ---- Gemini, and choosing a provider ----------------------------------------
const GEM = { OPENAI_API_KEY: undefined, GEMINI_API_KEY: "gem-test" };
const BACK = "data:image/png;base64,BBBB";

mockFetch({});
res = await scan({ ...GEM, __body: { front: PNG, back: BACK } });
check("gemini alone is used when it is the only key", res.status, 200);
let gbody = await res.json();
check("gemini's card comes back", gbody.card && gbody.card.player, "Victor Wembanyama");
check("its thinking text is not mistaken for the answer", gbody.card && gbody.card.set, "Prizm");
check("confidence is normalised to lower case", gbody.card && gbody.card.confidence, "high");
check("no OpenAI call", calls.some((c) => c.includes("openai")), false);
check("the key goes in a header, not the address", lastGemini.headers["x-goog-api-key"], "gem-test");
check("and not in the URL", lastGemini.url.includes("gem-test"), false);
check("the default model is gemini-3.5-flash-lite", lastGemini.url.includes("/models/gemini-3.5-flash-lite:generateContent"), true);
check("the default model is not sent the 2.5-only thinking setting", "thinkingConfig" in lastGemini.body.generationConfig, false);
const gparts = lastGemini.body.contents[0].parts;
check("front and back are both sent", gparts.filter((p) => p.inline_data).length, 2);
check("as raw base64 with their type", gparts[1].inline_data.mime_type + " " + gparts[1].inline_data.data, "image/jpeg AAAA");
check("a JSON answer is required", lastGemini.body.generationConfig.responseMimeType, "application/json");
check("the scan was logged before calling Gemini",
  calls.indexOf("POST /rest/v1/scan_events") < calls.findIndex((c) => c.includes("generativelanguage")), true);

const gprompt = lastGemini.body.contents[0].parts[0].text;
check("the scanner is told not to guess the year", /Never work the year out/.test(gprompt), true);
check("and to leave it empty when it is not printed", /return an empty year/.test(gprompt), true);
check("and is told today's date", gprompt.includes("Today's date is " + new Date().toISOString().slice(0, 10)), true);

mockFetch({});
await scan({ ...GEM, GEMINI_VISION_MODEL: "gemini-3.5-flash" });
check("the model can be changed", lastGemini.url.includes("/models/gemini-3.5-flash:"), true);

mockFetch({});
await scan({ ...GEM, GEMINI_VISION_MODEL: "gemini-2.5-flash" });
check("thinking is still switched off if 2.5 Flash is chosen", lastGemini.body.generationConfig.thinkingConfig.thinkingBudget, 0);

mockFetch({});
res = await scan({ GEMINI_API_KEY: "gem-test", SCAN_PROVIDER: "gemini" });
check("SCAN_PROVIDER=gemini wins when both keys are set", calls.some((c) => c.includes("generativelanguage")), true);
check("and OpenAI is not called", calls.some((c) => c.includes("openai")), false);

mockFetch({});
res = await scan({ GEMINI_API_KEY: "gem-test" });
check("with both keys and no choice, OpenAI stays the default", calls.some((c) => c.includes("openai")), true);

mockFetch({});
res = await scan({ OPENAI_API_KEY: undefined, SCAN_PROVIDER: "gemini" });
check("choosing gemini without its key is reported as not set up", res.status, 503);
check("and says which key to add", (await res.json()).error.includes("GEMINI_API_KEY"), true);

geminiStatus = 429; mockFetch({});
res = await scan(GEM);
check("a used-up free tier is a 429", res.status, 429);
check("with a plain explanation", (await res.json()).error.includes("free scanner"), true);
geminiStatus = 200;

geminiCard = { player: "  Someone  ", year: 2024, confidence: "certain" }; mockFetch({});
res = await scan(GEM);
gbody = await res.json();
check("missing fields come back as empty strings", gbody.card.team, "");
check("numbers come back as text", gbody.card.year, "2024");
check("an unknown confidence counts as low", gbody.card.confidence, "low");
check("text is trimmed", gbody.card.player, "Someone");
check("a missing parallel confidence counts as low", gbody.card.parallel_confidence, "low");
check("and no alternatives is an empty list", JSON.stringify(gbody.card.parallel_alternatives), "[]");
geminiCard = { player: "X", parallel: "Green", parallel_confidence: "Medium", parallel_alternatives: ["Green Wave", "green", "Teal", "Base", "Silver"] }; mockFetch({});
gbody = await (await scan(GEM)).json();
check("alternatives drop the guess itself and stop at three", JSON.stringify(gbody.card.parallel_alternatives), JSON.stringify(["Green Wave", "Teal", "Base"]));
check("parallel confidence is read", gbody.card.parallel_confidence, "medium");
check("the parallel's doubt is asked about", lastGemini.body.generationConfig.responseSchema.properties.parallel_alternatives.type, "ARRAY");
geminiCard = null;

mockFetch({});
res = await scan({ ...GEM, __body: { front: "data:image/jpeg;base64,not base64!" } });
check("an unreadable photo is refused before calling Gemini", calls.some((c) => c.includes("generativelanguage")), false);
console.log(failed ? "\nFAILED" : "\nAll scan-limit checks passed");
process.exit(failed ? 1 : 0);

