// The max-buy formula. Every number here was worked out by hand first.
import { maxBuy } from "../worker/pricing.js";

let failed = false;
function check(name, got, want) {
  const ok = JSON.stringify(got) === JSON.stringify(want);
  console.log(`${ok ? "ok  " : "FAIL"} ${name}${ok ? "" : `: got ${JSON.stringify(got)}, want ${JSON.stringify(want)}`}`);
  if (!ok) failed = true;
}

const base = { fee_pct: 0.136, fee_fixed: 0.40, ship_cost_raw: 0.70, ship_cost_graded: 5.00, supplies_cost: 0, target_margin: 0.40, margin_basis: "sale" };

// $3.00: fees 0.408 + 0.40 = 0.808, net 3 - 0.808 - 0.70 = 1.492,
// limit 1.492 - 0.40 x 3 = 0.292, rounded down to 0.29.
check("$3 raw card, 40% margin on sale", maxBuy(3, base, false),
  { sale: 3, fees: 0.81, ship: 0.7, net: 1.49, maxBuy: 0.29, profitAtMax: 1.2 });

// Graded uses the graded shipping cost. $60: fees 8.16 + 0.40 = 8.56,
// net 60 - 8.56 - 5 = 46.44, limit 46.44 - 24 = 22.44.
check("graded card uses graded shipping", maxBuy(60, base, true).maxBuy, 22.44);

// Margin on cost: limit = net / (1 + margin) = 46.44 / 1.4 = 33.171..., so 33.17.
check("margin on cost divides by 1 + margin", maxBuy(60, { ...base, margin_basis: "cost" }, true).maxBuy, 33.17);

// A card that cannot make the margin is worth nothing to this seller, not a
// negative number. $1: net 1 - 0.536 - 0.70 = -0.236.
check("unprofitable card gives a max buy of zero", maxBuy(1, base, false).maxBuy, 0);

check("supplies come out of net", maxBuy(3, { ...base, supplies_cost: 0.10 }, false).maxBuy, 0.19);

// Without a fee rate or a margin the answer would be a guess.
check("missing fee rate gives no answer", maxBuy(3, { ...base, fee_pct: null }, false), null);
check("missing margin gives no answer", maxBuy(3, { ...base, target_margin: "" }, false), null);
check("no settings at all gives no answer", maxBuy(3, null, false), null);
check("no price gives no answer", maxBuy(0, base, false), null);

// Blank money fields count as zero rather than breaking the sum.
check("blank costs count as zero", maxBuy(10, { fee_pct: 0.1, target_margin: 0.5 }, false).maxBuy, 4);

// Floating point must not round a cent up past the line: 0.1 + 0.2 style
// error would otherwise turn an exact 2.30 into 2.29 or 2.31.
check("exact cents survive floating point", maxBuy(10, { fee_pct: 0.2, target_margin: 0.47 }, false).maxBuy, 3.3);

// The page runs this function from its source text, so it must not lean on
// anything outside itself.
const rebuilt = new Function(`return (${maxBuy.toString()})`)();
check("works when rebuilt from its own source", rebuilt(3, base, false).maxBuy, 0.29);

if (failed) process.exit(1);
