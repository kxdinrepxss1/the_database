// Card recognition, behind one small interface so the model can be swapped.
//
//   const scanner = scanProvider(env);      // null when none is configured
//   const { card } = await scanner.identify(front, back);
//   // or { error, status } when the provider failed
//
// Which one runs:
//   * SCAN_PROVIDER = "gemini" or "openai" in wrangler.toml picks one outright;
//   * otherwise whichever key is set, and OpenAI when both are (the original
//     behaviour, so nothing changes for a setup that never heard of Gemini).
//
// Every provider is asked the same question and must return the same fields,
// so the review form never needs to know which model filled it in.

export const CARD_FIELDS = ["player", "year", "set", "number", "parallel", "sport", "team", "grade", "serial_number"];
const CONFIDENCE = ["high", "medium", "low"];

export const SCAN_PROMPT =
  "Identify this sports trading card from the supplied photos. Read only visible evidence. " +
  "Do not invent missing details. Return an empty string for unknown fields. " +
  "If the card is in a grading slab, read the grading label first: it states the year, set, card number, parallel and grade exactly. " +
  "The card number is usually printed small on the back, often in a top or bottom corner. " +
  "Year: use only a year printed on the card (the copyright line on the back, or the slab label) or a set name that includes the year. " +
  "Never work the year out from the player's career, rookie status, team or uniform. " +
  "If no year is printed in the photos (common when only the front is shown), return an empty year. " +
  "A serial number is stamped like 23/99; put it in serial_number. " +
  "Parallels: name the parallel only from visual evidence (color, pattern, foil, refractor shine). " +
  "Set parallel_confidence to high only when the card is serial-numbered, the parallel is named on the card or slab label, or it is unmistakable; " +
  "otherwise medium or low, and list up to three other parallels it could plausibly be in parallel_alternatives (use Base for the non-parallel card). " +
  "Confidence (overall) must be high, medium, or low.";

// Whatever a model sends back, the browser gets exactly these fields: strings,
// two confidences, and up to three alternative parallels (never the guessed
// one repeated).
// The model's own knowledge stops before the newest sets, so it is told the
// date: otherwise it tends to pull a recent card back into an older year.
export function scanPrompt(now = new Date()) {
  return SCAN_PROMPT + " Today's date is " + now.toISOString().slice(0, 10) + "; cards from this year and last year exist.";
}

export function normaliseCard(raw) {
  const card = {};
  const src = raw && typeof raw === "object" ? raw : {};
  for (const f of CARD_FIELDS) card[f] = typeof src[f] === "string" ? src[f].trim().slice(0, 200) : src[f] == null ? "" : String(src[f]).slice(0, 200);
  const conf = (v) => (CONFIDENCE.includes(String(v).toLowerCase()) ? String(v).toLowerCase() : "low");
  card.confidence = conf(src.confidence);
  card.parallel_confidence = conf(src.parallel_confidence);
  const guess = card.parallel.toLowerCase();
  card.parallel_alternatives = [...new Set((Array.isArray(src.parallel_alternatives) ? src.parallel_alternatives : [])
    .map((a) => String(a || "").trim().slice(0, 60)).filter((a) => a && a.toLowerCase() !== guess))].slice(0, 3);
  return card;
}

const fail = (error, status) => ({ error, status });

function parseDataUrl(url) {
  const m = /^data:(image\/[a-z0-9.+-]+);base64,([A-Za-z0-9+/=]+)$/i.exec(String(url || ""));
  return m ? { mime: m[1].toLowerCase(), data: m[2] } : null;
}

function openai(env) {
  return {
    name: "openai",
    async identify(front, back) {
      const content = [
        { type: "input_text", text: scanPrompt() },
        { type: "input_image", image_url: front, detail: "high" },
      ];
      if (back) content.push({ type: "input_image", image_url: back, detail: "high" });
      const properties = Object.fromEntries(CARD_FIELDS.map((f) => [f, { type: "string" }]));
      properties.confidence = { type: "string", enum: CONFIDENCE };
      properties.parallel_confidence = { type: "string", enum: CONFIDENCE };
      properties.parallel_alternatives = { type: "array", items: { type: "string" } };
      const res = await fetch("https://api.openai.com/v1/responses", {
        method: "POST",
        headers: { authorization: "Bearer " + env.OPENAI_API_KEY, "content-type": "application/json" },
        body: JSON.stringify({
          model: env.OPENAI_VISION_MODEL || "gpt-4.1-mini",
          input: [{ role: "user", content }],
          text: { format: { type: "json_schema", name: "sports_card", strict: true, schema: {
            type: "object", additionalProperties: false, properties, required: [...CARD_FIELDS, "confidence", "parallel_confidence", "parallel_alternatives"],
          } } },
          max_output_tokens: 700,
        }),
      });
      let data;
      try { data = JSON.parse(await res.text()); } catch (e) { return fail("The recognition service returned an unreadable response.", 502); }
      if (!res.ok) return fail((data.error && data.error.message) || "Card recognition failed.", res.status);
      const out = (data.output || []).flatMap((item) => item.content || []).find((item) => item.type === "output_text");
      if (!out || !out.text) return fail("No card details were returned. Try clearer front and back photos.", 422);
      try { return { card: normaliseCard(JSON.parse(out.text)) }; }
      catch (e) { return fail("The suggested card details could not be read.", 502); }
    },
  };
}

function gemini(env) {
  const model = env.GEMINI_VISION_MODEL || "gemini-3.5-flash-lite";
  return {
    name: "gemini",
    async identify(front, back) {
      const parts = [{ text: scanPrompt() }];
      for (const url of [front, back]) {
        if (!url) continue;
        const img = parseDataUrl(url);
        if (!img) return fail("A photo could not be read. Try taking it again.", 400);
        parts.push({ inline_data: { mime_type: img.mime, data: img.data } });
      }
      const properties = Object.fromEntries(CARD_FIELDS.map((f) => [f, { type: "STRING" }]));
      properties.confidence = { type: "STRING", enum: CONFIDENCE, format: "enum" };
      properties.parallel_confidence = { type: "STRING", enum: CONFIDENCE, format: "enum" };
      properties.parallel_alternatives = { type: "ARRAY", items: { type: "STRING" } };
      const generationConfig = {
        temperature: 0,
        responseMimeType: "application/json",
        responseSchema: { type: "OBJECT", properties, required: [...CARD_FIELDS, "confidence", "parallel_confidence"] },
        maxOutputTokens: 2048,
      };
      // 2.5 models "think" by default, and the thinking counts against the
      // output budget. Reading a card needs none of it, and it only adds time.
      // 3.5 Flash-Lite already defaults to minimal thinking, so it needs no setting.
      if (/^gemini-2\.5-flash/.test(model)) generationConfig.thinkingConfig = { thinkingBudget: 0 };
      const res = await fetch(
        "https://generativelanguage.googleapis.com/v1beta/models/" + encodeURIComponent(model) + ":generateContent",
        {
          method: "POST",
          headers: { "x-goog-api-key": env.GEMINI_API_KEY, "content-type": "application/json" },
          body: JSON.stringify({ contents: [{ role: "user", parts }], generationConfig }),
        },
      );
      let data;
      try { data = JSON.parse(await res.text()); } catch (e) { return fail("The recognition service returned an unreadable response.", 502); }
      if (res.status === 429) return fail("The free scanner is busy or has reached its limit for now. Wait a minute and try again, or add the card manually.", 429);
      if (!res.ok) return fail((data.error && data.error.message) || "Card recognition failed.", res.status);
      const candidate = (data.candidates || [])[0];
      const text = candidate && candidate.content && (candidate.content.parts || [])
        .filter((p) => typeof p.text === "string" && !p.thought).map((p) => p.text).join("");
      if (!text) return fail("No card details were returned. Try clearer front and back photos.", 422);
      try { return { card: normaliseCard(JSON.parse(text)) }; }
      catch (e) { return fail("The suggested card details could not be read.", 502); }
    },
  };
}

export function scanProvider(env) {
  const choice = String(env.SCAN_PROVIDER || "").trim().toLowerCase();
  if (choice === "gemini") return env.GEMINI_API_KEY ? gemini(env) : null;
  if (choice === "openai") return env.OPENAI_API_KEY ? openai(env) : null;
  if (env.OPENAI_API_KEY) return openai(env);
  if (env.GEMINI_API_KEY) return gemini(env);
  return null;
}
