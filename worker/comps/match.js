// Turning a card into an eBay search, and eBay's results into comps.
//
// Everything here is a plain function with no network, so the rules that
// decide what counts as "the same card" can be tested against real-looking
// titles. A comp that is a different card is worse than no comp: it makes the
// buy price confidently wrong. So matching is strict, and when in doubt a
// listing is left out.

// Graders large and small: a slab from any of them is not a raw card.
const GRADERS = ["psa", "bgs", "sgc", "cgc", "beckett", "csg", "hga", "tag", "isa", "gma", "ksa", "pgi", "mnt", "ace", "rcg", "fcg", "bvg", "bccg", "pca", "graded", "slab", "slabbed"];

// Listings that are never one copy of one card.
const NOT_A_SINGLE = [
  "lot", "lots", "bundle", "pick", "choose", "break", "case", "box", "pack", "packs",
  "reprint", "rp", "custom", "proxy", "digital", "facsimile", "complete set", "set of",
  "you pick", "u pick", "pick your", "random", "mystery", "repack",
];

// Words that make a card a parallel. When the card is base, a listing with any
// of these in its title is a parallel of it, not a comp. Some (red, blue) are
// also team names; losing the occasional Red Sox listing is the cheaper
// mistake than pricing a base card off its Red parallel.
export const PARALLEL_WORDS = [
  "refractor", "silver", "gold", "green", "blue", "red", "orange", "purple", "pink",
  "black", "white", "yellow", "teal", "bronze", "wave", "mojo", "shimmer", "sapphire",
  "holo", "cracked", "ice", "xfractor", "x-fractor", "speckle", "disco", "camo", "tie",
  "lazer", "laser", "hyper", "pulsar", "neon", "scope", "velocity", "fast", "break",
  "parallel", "atomic", "snakeskin", "aqua", "ruby", "emerald", "ssp",
  "sp", "variation", "image", "auto", "autograph", "patch", "relic", "jersey",
];

const SET_STOP = new Set(["the", "and", "of", "series", "edition", "baseball", "football", "basketball", "hockey", "soccer", "cards", "card"]);

// "2023 Panini Prizm #136" -> ["2023","panini","prizm","136"]; keeps "/99".
export function words(text) {
  return String(text || "").toLowerCase().replace(/#/g, " ").replace(/[^a-z0-9/]+/g, " ").trim().split(/\s+/).filter(Boolean);
}

const isBase = (p) => !p || /^(base|none|standard|regular)$/i.test(String(p).trim());

// "PSA 10" -> {grader:"psa", grade:"10"}; "Raw"/"" -> null; "BGS 9/10" -> bgs 9.
export function parseGrade(grade) {
  const w = words(grade);
  const grader = w.find((x) => GRADERS.includes(x) && x !== "graded");
  if (!grader) return null;
  const num = (String(grade).match(/\b(10|[1-9](?:\.5)?)\b/) || [])[1] || "";
  return { grader, grade: num };
}

function numberWords(number) {
  const v = String(number || "").replace(/^#/, "").trim();
  if (!v || v === "—" || v === "-") return [];
  return words(v);
}

function serialOf(card) {
  const m = String(card.serial_number || card.serial || "").match(/\/\s*(\d{1,4})\b/);
  return m ? "/" + m[1] : "";
}

function lastName(player) {
  const w = words(player).filter((x) => !["jr", "sr", "ii", "iii", "iv"].includes(x));
  return w[w.length - 1] || "";
}

function setWords(card) {
  return words(card.set).filter((w) => w.length >= 3 && !SET_STOP.has(w) && !/^\d{4}$/.test(w));
}

// The search sent to eBay. Short on purpose: eBay's own matching is loose, and
// the strict filtering happens on the results.
export function buildQuery(card) {
  const g = parseGrade(card.grade);
  const parts = [
    String(card.year || "").trim(),
    String(card.set || "").trim(),
    String(card.player || "").trim(),
    numberWords(card.number).length ? "#" + String(card.number).replace(/^#/, "").trim() : "",
    isBase(card.parallel) ? "" : String(card.parallel).trim(),
    serialOf(card),
    g ? (g.grader.toUpperCase() + " " + g.grade).trim() : "",
  ];
  return parts.filter(Boolean).join(" ").replace(/\s+/g, " ").slice(0, 100);
}

// A stable key for caching: the same card asked twice in a day is one lookup.
export function cardKey(card) {
  const g = parseGrade(card.grade);
  return [
    words(card.year).join(""), setWords(card).join("-"), words(card.player).join("-"),
    numberWords(card.number).join("-"), isBase(card.parallel) ? "base" : words(card.parallel).join("-"),
    serialOf(card), g ? g.grader + g.grade : "raw",
  ].join("|");
}

// True when the phrase's words appear together, in order, in the title.
function hasPhrase(titleWords, phraseWords) {
  if (!phraseWords.length) return true;
  outer: for (let i = 0; i + phraseWords.length <= titleWords.length; i++) {
    for (let j = 0; j < phraseWords.length; j++) if (titleWords[i + j] !== phraseWords[j]) continue outer;
    return true;
  }
  return false;
}

// Why a listing is not a comp for this card, or "" when it is. The reason is
// returned rather than a bare yes/no so tests (and a future debug view) can see
// which rule did the work.
export function rejectReason(title, card) {
  const t = words(title);
  const text = " " + t.join(" ") + " ";
  if (NOT_A_SINGLE.some((w) => text.includes(" " + w + " "))) return "not a single card";
  const year = words(card.year)[0];
  if (year && !t.includes(year)) return "different year";
  const last = lastName(card.player);
  if (last && !t.includes(last)) return "different player";
  const num = numberWords(card.number);
  if (num.length && !hasPhrase(t, num)) return "different card number";
  const sw = setWords(card);
  if (sw.some((w) => !t.includes(w))) return "different set";
  const serial = serialOf(card);
  if (serial && !t.includes(serial)) return "different print run";
  // An unnumbered card is never priced off a numbered parallel of it.
  if (!serial && /\/\d{1,4}\b/.test(t.join(" "))) return "numbered parallel";
  // Words that belong to the card itself never count against a listing: its
  // set ("Prizm"), player and team, its own parallel, and anything typed into
  // a search. Any OTHER parallel word means another parallel: a plain
  // Refractor is not a Green Refractor, and base is not either.
  const pw = isBase(card.parallel) ? [] : words(card.parallel);
  if (pw.some((w) => !t.includes(w))) return "different parallel";
  const own = new Set([...sw, ...pw, ...words(card.player), ...words(card.team), ...(card.typedWords || [])]);
  const hit = PARALLEL_WORDS.find((w) => !own.has(w) && t.includes(w));
  if (hit) return (isBase(card.parallel) ? "a parallel (" : "a different parallel (") + hit + ")";
  const g = parseGrade(card.grade);
  const titleGrader = t.find((w) => GRADERS.includes(w));
  if (g) {
    if (titleGrader !== g.grader && !t.includes(g.grader)) return "different grader";
    if (g.grade && !t.includes(g.grade)) return "different grade";
  } else if (titleGrader) {
    return "graded";
  }
  return "";
}

const median = (xs) => {
  const s = [...xs].sort((a, b) => a - b), m = s.length >> 1;
  return s.length ? (s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2) : null;
};
const round = (v) => Math.round(v * 100) / 100;

// Drops prices far outside the rest (Tukey fences), lowest first. Needs four
// to judge; with fewer, all are kept (still sorted: callers read the ends).
export function withoutOutliers(prices) {
  const s = [...prices].sort((a, b) => a - b);
  if (s.length < 4) return s;
  const q = (p) => { const i = (s.length - 1) * p, lo = Math.floor(i), hi = Math.ceil(i); return s[lo] + (s[hi] - s[lo]) * (i - lo); };
  const q1 = q(0.25), q3 = q(0.75), iqr = q3 - q1;
  return s.filter((v) => v >= q1 - 1.5 * iqr && v <= q3 + 1.5 * iqr);
}

export function confidenceFor(n) {
  return n >= 8 ? "high" : n >= 3 ? "medium" : "low";
}

// eBay's sold search for the same words: a link, opened by the person in their
// own browser. The app never reads sold listings itself.
export function checkSoldUrl(query) {
  return "https://www.ebay.com/sch/261328/i.html?_nkw=" + encodeURIComponent(query) + "&LH_Sold=1&LH_Complete=1";
}

// From eBay's item summaries to the comps the app shows. Only what is needed is
// kept: never the seller, so no eBay user data is ever stored.
export function summarise(items, card, query) {
  const matched = [];
  const rejected = {};
  for (const it of items || []) {
    const why = rejectReason(it.title, card);
    if (why) { rejected[why] = (rejected[why] || 0) + 1; continue; }
    const price = Number(it.price && it.price.value);
    if (!(price > 0)) continue;
    const ship = Number(((it.shippingOptions || [])[0] || {}).shippingCost?.value) || 0;
    matched.push({ title: String(it.title).slice(0, 160), price: round(price), shipping: round(ship), total: round(price + ship), url: it.itemWebUrl || "" });
  }
  const kept = withoutOutliers(matched.map((m) => m.total));
  const lo = kept.length ? kept[0] : null, hi = kept.length ? kept[kept.length - 1] : null;
  const good = matched.filter((m) => lo !== null && m.total >= lo && m.total <= hi);
  const mid = median(good.map((m) => m.total));
  const samples = good.slice().sort((a, b) => Math.abs(a.total - mid) - Math.abs(b.total - mid)).slice(0, 5);
  return {
    basis: "asking",
    query,
    n: good.length,
    median: mid === null ? null : round(mid),
    low: lo === null ? null : round(lo),
    high: hi === null ? null : round(hi),
    confidence: confidenceFor(good.length),
    samples,
    dropped: { outliers: matched.length - good.length, ...rejected },
    checkSoldUrl: checkSoldUrl(query),
  };
}
