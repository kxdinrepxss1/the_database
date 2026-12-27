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
  "Do not invent missing details. Distinguish parallels or variations only when visual evidence supports it. " +
  "Return an empty string for unknown fields. Confidence must be high, medium, or low.";

// Whatever a model sends back, the browser gets exactly these string fields.
export function normaliseCard(raw) {
  const card = {};
  const src = raw && typeof raw === "object" ? raw : {};
  for (const f of CARD_FIELDS) card[f] = typeof src[f] === "string" ? src[f].trim().slice(0, 200) : src[f] == null ? "" : String(src[f]).slice(0, 200);
  card.confidence = CONFIDENCE.includes(String(src.confidence).toLowerCase()) ? String(src.confidence).toLowerCase() : "low";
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
        { type: "input_text", text: SCAN_PROMPT },
        { type: "input_image", image_url: front, detail: "high" },
      ];
      if (back) content.push({ type: "input_image", image_url: back, detail: "high" });
      const properties = Object.fromEntries(CARD_FIELDS.map((f) => [f, { type: "string" }]));
      properties.confidence = { type: "string", enum: CONFIDENCE };
      const res = await fetch("https://api.openai.com/v1/responses", {
        method: "POST",
        headers: { authorization: "Bearer " + env.OPENAI_API_KEY, "content-type": "application/json" },
        body: JSON.stringify({
          model: env.OPENAI_VISION_MODEL || "gpt-4.1-mini",
          input: [{ role: "user", content }],
          text: { format: { type: "json_schema", name: "sports_card", strict: true, schema: {
            type: "object", additionalProperties: false, properties, required: [...CARD_FIELDS, "confidence"],
          } } },
          max_output_tokens: 500,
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
  const model = env.GEMINI_VISION_MODEL || "gemini-2.5-flash";
  return {
    name: "gemini",
    async identify(front, back) {
      const parts = [{ text: SCAN_PROMPT }];
      for (const url of [front, back]) {
        if (!url) continue;
        const img = parseDataUrl(url);
        if (!img) return fail("A photo could not be read. Try taking it again.", 400);
        parts.push({ inline_data: { mime_type: img.mime, data: img.data } });
      }
      const properties = Object.fromEntries(CARD_FIELDS.map((f) => [f, { type: "STRING" }]));
      properties.confidence = { type: "STRING", enum: CONFIDENCE, format: "enum" };
      const generationConfig = {
        temperature: 0,
        responseMimeType: "application/json",
        responseSchema: { type: "OBJECT", properties, required: [...CARD_FIELDS, "confidence"] },
        maxOutputTokens: 2048,
      };
      // 2.5 models "think" by default, and the thinking counts against the
      // output budget. Reading a card needs none of it, and it only adds time.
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
