# Non-Official Assumptions

This document is an appendix to [methodology.md](methodology.md). It catalogs methodological assumptions derived from non-official sources — i.e., choices and data inputs that are **not** directly from HTS JSON, Federal Register text, or statutory language. Each entry notes the assumption, its source, and where it is implemented.

> **See also [statutory_deviations.md](statutory_deviations.md)** — the
> scannable registry of every implemented and proposed deviation from pure
> statutory interpretation (value-basis conversions, utilization/claim
> shares, applicability scoping, timing conventions), with calibration
> status. New shares/knobs must be logged there.

---

## 1. Tariff Stacking: Mutual Exclusion vs. Additive

**Assumption:** Section 232 and IEEPA reciprocal tariffs are mutually exclusive — 232 takes precedence, and IEEPA reciprocal applies only to the non-metal portion of derivative 232 products. The non-metal share is now computed per metal type rather than from the aggregate `metal_share`: steel chapters (72/73) use `1 - steel_share`, aluminum chapters (76) and derivatives use `1 - aluminum_share`, and copper headings use `1 - copper_share`. This matches Tariff-ETRs' per-type scaling.

**TPC feedback (March 2026):** TPC confirmed they largely agree with mutual exclusion between 232 and IEEPA. Two exceptions: (1) copper products can stack 232 + CA/MX IEEPA (fentanyl), and (2) 232 derivatives face IEEPA on the non-metal portion (which our methodology already handles). The previously attributed ~25pp gap on ~25,800 products needs re-investigation — it may be driven by duty-free treatment differences or other factors rather than a fundamental stacking disagreement.

**Source:** Tariff-ETRs legal interpretation, confirmed by TPC correspondence. The `tpc_additive` stacking mode is retained for sensitivity analysis.

**Evidence:** Running `tests/test_tpc_comparison.R --tpc-stacking` (additive mode) is a sensitivity analysis toggle, not a TPC-matching switch. Enhanced 232 sub-category diagnostics in `src/diagnostics.R` decompose the gap by product type (pure metal, copper, derivative, auto, other).

**Post-annex update (April 2026):** The annex restructuring proclamation applies Section 232 to the full customs value of all annex-classified products, eliminating the metal-content-based mutual exclusion for derivatives. For post-annex revisions (effective >= 2026-04-06), `nonmetal_share` is forced to 0 for all products with a populated `s232_annex`, meaning IEEPA/S122/fentanyl contribute zero on 232 products. Pre-annex stacking behavior is unchanged. This aligns with SGEPT's approach (dropping content shares to 100% at the transition) and is supported by the AFS Law analysis of the proclamation text.

**Implementation:** `src/core/helpers.R:apply_stacking_rules()`, `stacking_method` parameter (default `'mutual_exclusion'`). Post-annex override keyed on `s232_annex` column presence.

---

## 2. Metal Content Shares for 232 Derivatives

**Assumption:** For pre-annex revisions (before 2026-04-06), the tariff on derivative 232 products applies only to the metal content portion of customs value. For post-annex revisions, the proclamation applies 232 to full customs value and metal content shares are no longer used for rate scaling or stacking (see Assumption 1 post-annex update). The metal content configuration remains relevant for pre-annex revisions and for the Annex IV de minimis weight threshold. Three methods are available:

| Method | Share | Source |
|--------|-------|--------|
| Flat | 50% for all derivatives | Matches TPC methodology |
| CBO | 75% (high aluminum), 25% (low aluminum), 90% (copper) | CBO budget analysis files |
| BEA (default) | HS10-level per-type shares from BEA Detail I-O table | `resources/metal_content_shares_bea_hs10.csv` |

The BEA method returns per-type columns (`steel_share`, `aluminum_share`, `copper_share`, `other_metal_share`) in addition to the aggregate `metal_share`. Derivative 232 rates are scaled by `aluminum_share` specifically — the derivative tariff applies only to the aluminum content, not steel or copper fractions that may be present. Stacking uses the same per-type share to compute `nonmetal_share` (see Assumption 1). The flat and CBO methods do not have per-type breakdowns; they omit per-type columns entirely, causing `apply_stacking_rules()` to use the aggregate `metal_share` fallback path for nonmetal computation.

Products in primary chapters (72, 73, 76) are forced to `metal_share = 1.0` regardless of derivative flag, since the blanket 232 rate applies to the full customs value of base metal products. Products that overlap between heading programs (e.g., auto parts that are also aluminum derivatives) use the heading rate at full product value and have their `metal_share` reset to 1.0 to prevent IEEPA from filling a phantom non-metal portion.

**Source:** Flat 50% reverse-engineered from TPC. CBO buckets from Congressional Budget Office tariff analysis (`resources/cbo/`). BEA shares computed from BEA Detail I-O table, matching Tariff-ETRs `bea_granularity: 'detail'`. No official HTS or Federal Register guidance specifies metal content calculation methodology.

**Implementation:** `config/policy_params.yaml` (`metal_content` block, `method: 'bea'`), `resources/metal_content_shares_bea_hs10.csv`, `src/core/helpers.R:load_metal_content()`. Per-type scaling in `src/pipeline/06_calculate_rates.R:apply_232_derivatives()`. Per-type nonmetal_share in `src/core/helpers.R:apply_stacking_rules()` and `compute_net_authority_contributions()`.

---

## 3. USMCA Utilization Shares

**Assumption:** USMCA preference utilization is measured at the product-country level using USITC DataWeb Special Program Indicator (SPI) codes "S" and "S+". Year-specific shares are available for 2024 and 2025; default is 2025, configurable via `usmca_shares.year` in `policy_params.yaml`. Tariff rates are scaled by `(1 - usmca_share)` for Canadian and Mexican products. Applied to IEEPA reciprocal, IEEPA fentanyl, Section 122, and Section 232 auto/MHD programs.

For Section 232 auto/MHD products, the USMCA share is further scaled by `us_auto_content_share` (0.40) to reflect that USMCA-eligible vehicles contain ~60% non-originating content under rules of origin. This means only 40% of a qualifying vehicle's value receives the USMCA exemption from 232 tariffs. This scaling matches Tariff-ETRs methodology and applies only to the 232 USMCA exemption — IEEPA/fentanyl/S122 exemptions use the full product-level USMCA share.

**Source:** USITC DataWeb API (`datawebws.usitc.gov`), querying imports for consumption by HTS10 × country with SPI program filter (S/S+). DataWeb captures ALL USMCA-claimed trade regardless of duty treatment, unlike Census API's RP=18 field which misses USMCA claims on already-duty-free products (~50% undercount). Validated against Brookings/USITC aggregate shares (CA: 38.4% vs 35.5%, MX: 49.9% vs 49.5%). The `us_auto_content_share` parameter matches Tariff-ETRs' `us_auto_content_share` in `other_params.yaml`.

**Year selection:** Two years are available. 2024 (CA: 38%, MX: 50%) represents pre-tariff steady-state utilization. 2025 (CA: 67%, MX: 68%) reflects tariff-induced behavioral changes — firms rushed to claim USMCA preferences to avoid new tariffs, nearly doubling utilization rates. Default is 2025.

**Why non-official:** SPI coding is administrative, not statutory. Product-level utilization is an empirical estimate, not a legal determination. The auto content share (0.40) is an economic estimate of US/USMCA-origin content in qualifying vehicles, not a statutory rate. Falls back to binary HTS `special` field eligibility (S/S+) when shares are unavailable.

**Implementation:** `tools/download_usmca_dataweb.R` (optional, requires USITC DataWeb account and API token in `.env`). Year-specific files: `resources/usmca_product_shares_2024.csv` (40,088 pairs) and `resources/usmca_product_shares_2025.csv` (40,258 pairs). Year selected via `usmca_shares.year` in `config/policy_params.yaml` (default: 2025). Applied in `src/pipeline/06_calculate_rates.R` steps 2 (fentanyl), 4 (232 auto/MHD), and 7 (IEEPA/S122). Auto content share configured in `config/policy_params.yaml` under `auto_rebate.us_auto_content_share`.

### No USMCA exemption from the annex metals duties

U.S. note 16(b) collects the metals duties of headings 9903.82.02–.26 "in addition to any special rate of duty", so USMCA goods of Canada and Mexico pay the Annex I-A, I-B and III duties in full; USMCA only removes the column-1 duty. Annex III duties top the column-1 duty up to 15%, so for USMCA goods the metals duty is larger by the column-1 duty saved. The exceptions are Annex I-C (next section), autos, trucks and their parts (separate programs), vehicle parts of heading 8708 (below), and limited quantities of steel and aluminum authorized by Commerce (9903.82.18/.19, not modeled).

From 2026-04-28 (commit `35542ea`) until this correction the tracker exempted USMCA goods in Annex I-A, I-B and III outside chapters 72/73/76, understating the duty by about $6.8B a year, or 0.22 pp on the overall ETR (2024 trade, 2026-12-04 rates; copper $1.2B), from 2026-04-06 on. Buses (8702.10) were caught by the same step, although their own program has no USMCA exemption. On those lines, collections for July–October 2026 were 32% for copper (50% statutory) and 11% for the rest (21% statutory). A likely reason for the remaining gap is that other note-16 routes, such as the 10% rate for US-origin metal and the 15%-of-weight test, are still set to zero (issue #13).

**Vehicle parts.** Some heading 8708 parts are in the metals annex but on neither the auto-parts list (U.S. note 33(g)) nor the truck-parts list (note 38(i)). When the importer certifies them for U.S. vehicle production or repair, they fall under headings 9903.94.07 / 9903.74.09 instead (25%), and under 9903.94.06 / 9903.74.10, with no Section 232 duty, if they qualify for USMCA (notes 33(h)(i) and (p), 38(j) and (k)). Notes 33(f)(1) and 38(h)(1) take entries of vehicle parts out of the metals headings; they do not name 9903.94.06, so applying them to the USMCA goods is our reading. **Assumption:** every USMCA entry of these parts is certified, so `rate_232` is scaled by (1 − USMCA share). Evidence: Canada and Mexico shipped $7.3B a year of them (August–October 2026, annualized) and paid 4.5%; the assumption gives 4.6%, no relief 25.4%. Parts outside heading 8708 (chapters 84, 85 and others) can use the same route but are not covered, because the customs code does not show whether a good is a vehicle part. Set in `section_232_annexes.usmca_vehicle_part_prefixes`.

### June 2026 Annex I-C USMCA steel treatment

Proclamation 11032 / Annex IV (U.S. note 16(j), headings 9903.82.20/.21) creates a Canada/Mexico USMCA content rule for Annex I-C derivative steel articles: the 25% duty applies only to the *non-U.S.* content (U.S. content up to 40% of value is exempt; U.S. content above 40% is dutiable), and the total effective duty is floored at 15%. The tracker uses the product-level USMCA utilization share as a proxy for the exempt U.S.-content fraction and computes `effective_232 = max(0.25 * (1 - usmca_share), 0.15)`. This single expression is exact, not an approximation of the cap: because `0.25 * (1 - 0.40) = 0.15` equals the floor, the 40% exempt cap and the 15% minimum coincide at the breakpoint, so the floor alone reproduces the capped schedule for every share. It does not estimate importer-level U.S.-parts value directly. The 40% U.S.-content exempt cap is recorded under `section_232_annexes.annexes.annex_1c.usmca_steel.us_content_exempt_cap` as legal-text structure (not an economic content assumption). The U.S.-metal 10% route (clause 2(c)) is encoded with an 85% threshold but defaults to `aggregate_share: 0.0` because certification/content facts are not observed in HTS10 x origin data.

---

## 4. Section 232 Derivative Product List

**Assumption:** ~568 metal-containing articles outside primary chapters are covered as Section 232 derivatives (HTS8 prefixes). This includes:
- **Aluminum derivatives** (~211 entries): articles outside chapter 76, covered by 9903.85.04/.07/.08 (US Note 19 subdivisions j/k/r/s). Original ~129 entries reverse-engineered from US Note 19.
- **Steel derivatives** (~357 entries): articles outside chapters 72-73, covered by 9903.81.89-93 (US Note 16 subdivisions m/n/t/u). Added via the Section 232 Inclusions Process (FR 2025-15819, effective August 18, 2025).

Products in both types (e.g., dairy in steel cans with aluminum lids, HTS 0402.99.68) get two rows in the CSV; the rate calculator applies the higher effective rate and tags the dominant type for stacking.

**Source:** Original aluminum list from Tariff-ETRs project (US Note 19 PDF). Steel derivatives and additional aluminum derivatives from Federal Register notice 2025-15819 (Vol. 90, No. 158, August 19, 2025). Source PDF: `docs/federal-register/2025-15819.pdf`.

**Why non-official:** The product lists are maintained externally because HTS JSON does not provide US Note 16/19 subdivision text. The `derivative_type` column (steel/aluminum) determines which per-type metal share is used for scaling. Should be re-derived directly from the Chapter 99 PDF when `scrape_us_notes.R` is extended with Note 16/19 parsers.

**Implementation:** `resources/s232_derivative_products.csv` (568 HTS8 prefix entries with `hts_prefix`, `ch99_code`, `derivative_type`), loaded by `src/core/helpers.R:load_232_derivative_products()`. Per-type scaling in `src/pipeline/06_calculate_rates.R:apply_232_derivatives()` uses `steel_share` for steel derivatives and `aluminum_share` for aluminum derivatives. Prefixes are HTS8 (not HTS10) to ensure stability across HTS revision suffix changes.

---

## 4a. Section 232 Auto Parts Product List *(now official)*

**Assumption:** 130 HTS codes define automobile parts subject to Section 232 tariffs under headings 9903.94.05 (dutiable) and 9903.94.06 (USMCA-content exempt).

**Source:** CBP "Automobile Parts HTS List" (Attachment 2), published May 1, 2025 via GovDelivery. References U.S. Note 33 to subchapter III of Chapter 99, subdivisions (g) and (h). PDF: `data/cbp/Attachment 2_Auto Parts HTS List.pdf`.

**Why this section remains:** While both product lists are now verified against official sources, the files are still maintained externally because the HTS JSON API does not provide US Notes text (zero product-level footnotes reference 9903.94.05). The MHD parts list (`s232_mhd_parts.txt`, 182 codes) was verified against live HTSUS US Note 34, subdivision (i), heading 9903.74.08 — exact match confirmed.

**Implementation:** `resources/s232_auto_parts.txt`, loaded via `prefixes_file` in `config/policy_params.yaml` (`section_232_headings.auto_parts`).

---

## 4b. Annex-Era Russia 200% Exporter-Country Rule

**Assumption / limitation:** For post-annex revisions (effective >= 2026-04-06), the tracker models the April 2, 2026 proclamation's Russia aluminum carry-forward rule only for the direct exporter-country case. If `country == '4621'` (Russia) and the product is an aluminum article or aluminum derivative classified into Annex I-A, Annex I-B, or Annex III, `rate_232` is floored at 200% via a post-annex override.

The broader clause (8) rule is not fully modeled: the proclamation also covers non-Russia exporters when any primary aluminum was smelted in Russia or the article was cast in Russia. The current repo does not contain shipment-level smelt/cast provenance data, so that branch remains outside current data capacity.

**Source:** White House proclamation of April 2, 2026, clause (8). The legal rule is official; the exporter-only implementation boundary is a data-capacity limitation.

**Implementation:** `config/policy_params.yaml` (`section_232_annexes.country_surcharges`) and `src/pipeline/06_calculate_rates.R` (post-annex `pmax()` override after annex tiering and UK deal rates). Regression coverage in `tests/run_tests_daily_series.R` and `tests/test_rate_calculation.R`.

---

## 5. Fentanyl Carve-Out Product Lists

**Assumption:** 308 HTS8 products receive lower fentanyl tariff rates under three carve-out categories:

- MX potash (9903.01.05): +10% vs +25% general
- CA potash (9903.01.15): +10% vs +35% general
- CA energy/minerals (9903.01.13): +10% vs +35% general

**Source:** Tariff-ETRs project, reverse-engineered from US Note 2 subdivisions in Chapter 99 PDF. Not parseable from HTS JSON.

**Implementation:** `resources/fentanyl_carveout_products.csv`, loaded by `src/core/helpers.R:load_fentanyl_carveouts()`.

---

## 4c. Section 232 Annex Product Lists (April 2026 Annexes I-A / I-B / II / III)

**Assumption:** annex-era §232 scope is the union of two generated layers in `resources/s232_annex_products.csv`: the proclamation's own annex tables (`source = proclamation`, `scripts/parse_annex_products.R` reading the code column of `docs/s232/annexes_layout.txt`) and HTSUS U.S. Note 16(c) (`source = us_note_16`, `tools/scrape_us_notes.R --annex`), plus the Proclamation 11032 (June 2026) Annex I-C / III / IV rows. Longest prefix wins at classification (`classify_s232_annex()`); only listed codes are in scope, never whole chapters or whole headings unless the annex lists the bare heading (the I-A primary steel and aluminum headings 7206–7229, 7304–7306, 7601–7609 are the only ones).

**Correction 2026-11-08:** the proclamation layer had been built by scanning whole lines for HTS-shaped tokens, which swept in headings and subheadings named inside product *descriptions* (bare `8471` from "parts ... of the machines of heading 8471" charged every computer line 25% from 2026-04-06; `8516.50`; `8430.41/.49`) and truncated ten-digit statistical codes to six digits (whole subheadings such as 8481.90, 8503.00, 9403.99 at 25% where only named lines are listed). 73 prefixes were removed; none is in Note 16(c). See `docs/s232/annex_parser.md`, "The `proclamation` layer is generated too". The eval side had read the 8471 symptom as an unmodeled exemption route (about 0.7 pp of monthly imports from April 2026); it is a scope error, so no route calibration is involved.

**Implementation:** `resources/s232_annex_products.csv`; `src/model/data_loaders.R:load_annex_products()` / `classify_s232_annex()`; `src/model/authority_adapter.R` (annex facts on the spec).

## 6. IEEPA Product Exemptions (Annex A)

**Assumption:** IEEPA reciprocal tariff exemptions cover products from five sources:

1. **Annex A / US Note 2 subdivision (v)(iii)**: ~2,172 HTS8 codes expanded to ~4,106 HTS10 (including ITA prefix entries for headings 8471, 8473.30, 8486, 8523, 8524, 8541, 8542)
2. **Chapter 98 statutory exemption**: US Note 2 subdivision (v)(i) explicitly exempts Chapter 98 articles from IEEPA reciprocal, except 9802.00.40/.50/.60/.80. Adds ~101 HTS10 codes.
3. **Country-specific carve-outs**: Merged from Tariff-ETRs `ieepa_reciprocal.yaml` product_rates (rate=0).
4. **Chapter 97 (Berman Amendment)**: Artworks, collectors' pieces, antiques — exempt via 19 USC 2505 ("informational materials"). TPC confirms these have their own Ch99 code.
5. **Chapter 49 (Berman Amendment)**: Printed matter — also exempt as "informational materials" under 19 USC 2505.

**Source:** Executive orders (official policy), but the product list is maintained as an external resource file because the HTS JSON API does not provide US Notes text. List history: initial 1,087 codes → +1,085 from ETRs merge (March 2026) → +1,993 from HTS8→HTS10 expansion + 101 Ch98 + 59 ITA prefix expansion (March 9, 2026) → ch97 + ch49 Berman Amendment expansion (March 20, 2026).

**Why non-official:** While the exemptions themselves are statutory (defined in US Notes), the compiled product list requires manual extraction from Chapter 99 PDF text since the HTS JSON API does not provide US Notes subdivisions. The HTS8→HTS10 expansion uses the HTS JSON product hierarchy to enumerate all statistical suffixes.

**Implementation:** `resources/ieepa_exempt_products.csv`, applied in `src/pipeline/06_calculate_rates.R`. Expansion script: `tools/expand_ieepa_exempt.R`.

---

## 7. Floor Country Product Exemptions

**Assumption:** ~1,697 products are exempt from the 15% tariff floor for EU, Japan, South Korea, and Switzerland/Liechtenstein. Categories: PTAAP, civil aircraft, non-patented pharmaceuticals, particular articles.

**Source:** Scraped from Chapter 99 PDF via `tools/scrape_us_notes.R --floor-exemptions`. Defined in US Note 2 subdivisions (v)(xx)-(xxiv) and Note 3, which are not machine-readable via HTS API.

**Implementation:** `resources/floor_exempt_products.csv`, loaded by `src/core/helpers.R:load_floor_exempt_products()`.

---

## 8. Section 301 Product Lists and Rate Aggregation

**Assumption:** ~12,200 product entries (covering ~11,000 unique HTS8 codes) are subject to Section 301 tariffs on China. Rate aggregation takes MAX across all active Ch99 entries per HTS-8 code. For the 8 products that appear on both Trump-era and Biden-era lists, Biden rates are always ≥ the corresponding Trump rate, so MAX achieves the correct supersession. This matches Tariff-ETRs, which partitions products into exclusive rate buckets (one rate per HS-10 × country).

**Source:** Two non-HTS-JSON sources:
1. USITC "China Tariffs" reference document (~10,400 codes)
2. Chapter 99 PDF US Notes 20/31, scraped via `tools/scrape_us_notes.R`

**Scope note:** `9903.89.xx` is not used in the China Section 301 blanket-product logic. Heading `9903.89.01` is the Nicaragua duty (U.S. note 29), modeled separately (`section_301_nicaragua`). The other provisions belong to the separate large civil aircraft dispute with the EU/UK and are assumed suspended from 2021 onward for the current series horizon. If the repo is extended backward to cover the live aircraft-dispute period, those lines should be modeled as a separate Section 301 branch rather than as China-list exclusions.

**Implementation:** `resources/s301_product_lists.csv`, `config/policy_params.yaml` (SECTION_301_RATES), `src/pipeline/06_calculate_rates.R`.

---

## 9. IEEPA Rate Type Classification

**Assumption:** IEEPA Ch99 entries are classified into three rate types by parsing the HTS `general` field text:

| Type | Pattern | Example |
|------|---------|---------|
| Surcharge | "+X%" or "plus X%" | "The duty ... + 25%" |
| Floor | "X%" (no "+") | "25%" (replaces base rate) |
| Passthrough | "The duty provided..." or "Free" | No additional tariff |

Within a phase, priority is floor > surcharge > highest rate. Across phases (Phase 2 + country_eo), rates sum.

**Source:** Reverse-engineered from HTS JSON text conventions. Rate type distinctions and priority rules are not official HTS terminology — they are implementation choices for handling different Ch99 encoding patterns.

**Implementation:** `src/pipeline/05_parse_policy_params.R:extract_ieepa_rates()`.

---

## 10. IEEPA Phase Classification

**Assumption:** Ch99 code ranges map to policy phases:

| Range | Phase | Policy Event |
|-------|-------|-------------|
| 9903.01.25 | Universal baseline | 10% for all non-exempt countries |
| 9903.01.43-75 | Phase 1 (Liberation Day) | Apr 9, 2025 |
| 9903.01.76-89 | Country-specific EOs | Stack with Phase 2 |
| 9903.02.02-91 | Phase 2 (Swiss framework) | Aug 7, 2025 |

Phase classification determines stacking behavior — country_eo rates stack additively with Phase 2 (e.g., Brazil +40% country_eo + 10% Phase 2 = 50%).

**Source:** Reverse-engineered from Ch99 code ranges and Federal Register executive order numbering. Range boundaries (especially the .91 extension for Swiss framework) are implementation assumptions.

**Implementation:** `src/pipeline/05_parse_policy_params.R`, `config/policy_params.yaml` (authority ranges).

---

## 11. Swiss/Liechtenstein Framework Override

**Assumption:** The Swiss framework (EO 14346) converts surcharge rates to floor rates for Switzerland and Liechtenstein. The override is date-bounded: effective Nov 14, 2025, expiring March 31, 2026 unless `finalized: true` is set.

**Source:** Federal Register (90 FR 59281) and Executive Order 14346. The conditional expiry logic and finalization flag are implementation assumptions for handling a potentially lapsing agreement — not encoded in HTS JSON.

**Implementation:** `config/policy_params.yaml` (`swiss_framework` block),
`src/model/authority_adapter.R`, `src/pipeline/06_calculate_rates.R`, and
`src/model/timeline.R`. Snapshots retain the underlying reciprocal rate, floor,
and framework dates. A `bnd_2026-04-01` snapshot owns the first post-expiry day;
daily reports and point queries read that snapshot without editing its rates.

---

## 12. Section 122 / Section 232 Mutual Exclusion on Metal Products

**Assumption:** Section 122 follows the same mutual-exclusion treatment as IEEPA reciprocal with respect to Section 232. On products with `rate_232 > 0`, the Section 122 rate is scaled by `nonmetal_share`, which is computed per metal type (see Assumption 1):

| Product type | Active type share | nonmetal_share | Section 122 effective contribution |
|-------------|-------------------|----------------|-------------------------------------|
| Pure 232 steel (ch72/73) | steel_share = 1.0 | 0.0 | Zero |
| Pure 232 aluminum (ch76) | aluminum_share = 1.0 | 0.0 | Zero |
| Derivative 232 (aluminum articles) | aluminum_share = x | 1 - x | rate_s122 * (1 - aluminum_share) |
| Non-232 | n/a | n/a | Full rate_s122 |

**Rationale:** Section 232 already covers metal products at rates well above Section 122's 15% statutory maximum. Applying Section 122 to the metal portion would double-count the tariff on products already subject to 232.

**Source:** Tariff-ETRs stacking logic, which applies the same per-type nonmetal scaling to all non-232 blanket authorities. No explicit Federal Register guidance specifies the interaction between Section 122 and Section 232 on overlapping products.

**Post-annex update (April 2026):** For annex-classified products, `nonmetal_share` is forced to 0 (see Assumption 1 post-annex update), so Section 122 contributes zero on all post-annex 232 products — not just primary chapters. The derivative row in the table above effectively becomes `nonmetal_share = 0` post-annex.

**Implementation:** `src/core/helpers.R:apply_stacking_rules()` — the `case_when` branches for `rate_232 > 0` multiply `rate_s122` by `nonmetal_share`, which is computed from the active 232 program's type-specific share (0 for pure-metal products, `1 - aluminum_share` for derivatives). Post-annex, the `s232_annex` override forces `nonmetal_share = 0` for all annex-classified products.

---

## 13. IEEPA Duty-Free Product Treatment

**Assumption:** Our default (`'all'`) applies IEEPA reciprocal tariffs to all products regardless of MFN base rate, which is the legally strict interpretation (EO text does not carve out duty-free products). Setting `ieepa_duty_free_treatment: 'nonzero_base_only'` excludes 0% MFN products as a sensitivity analysis.

**TPC feedback (March 2026):** TPC does **not** use a blanket duty-free exclusion. Instead, specific product categories are exempt for specific legal reasons:
- **Berman Amendment** (19 USC 2505): Ch49 (printed matter) and Ch97 (artworks/antiques) — "informational materials"
- **Annex II**: Electronics (ITA products in Ch84/85)
- **Country-specific generic pharma shares**: Partial exemption based on generic drug import shares
- **Ch98 statutory**: Special classification provisions

The `nonzero_base_only` toggle partially overlaps with these product-specific exemptions but is not equivalent. It remains useful as a sensitivity analysis variant but should not be characterized as "matching TPC methodology."

**Impact:** ~26K product-country pairs at rev_32 (14,930 in floor countries + 11,288 in non-floor). Top affected chapters: 61-62 (apparel, ~7K), 84-85 (ITA machinery/electronics, ~1.7K), 98 (special provisions, ~3.5K), 97 (artworks), 29-30 (pharma), 49 (printed matter).

**Implementation:** `config/policy_params.yaml` (`ieepa_duty_free_treatment`), applied in `src/pipeline/06_calculate_rates.R` step 2. Berman Amendment products (ch49, ch97) added to IEEPA exempt list via `tools/expand_ieepa_exempt.R` Fixes 4-5.

---

## 14. IEEPA Floor Deduction Against Effective (Post-FTA) Base Rate

**Assumption:** For floor countries (EU-27, Japan, South Korea, Switzerland, Liechtenstein), the IEEPA floor deduction is computed against the effective base rate (after MFN/FTA preference utilization), not the statutory MFN rate. This means FTA preferences widen the floor gap: a product with 5% statutory MFN and 90% KORUS exemption yields `max(0, 0.15 - 0.005) = 14.5%`, not `max(0, 0.15 - 0.05) = 10%`.

**Rationale:** The floor rate represents the intended minimum total tariff level. Measuring against the effective base (what the importer actually pays in MFN duty) ensures the total rate reaches the floor. Measuring against statutory MFN would undercount the additional tariff needed for FTA-preference-utilizing imports.

**Impact:** South Korea (+3.2pp mean IEEPA increase, from 79.5% KORUS preference utilization), Japan (+0.32pp, 14.9% FTA utilization), EU countries (+0.01 to +0.22pp). Aligns with Tariff-ETRs methodology.

**Source:** Tariff-ETRs order-of-operations confirmed via comparison analysis. No explicit Federal Register guidance on whether floor deduction should use statutory or effective base rate.

**Implementation:** `src/pipeline/06_calculate_rates.R` step 6d — after MFN exemption shares are applied to `base_rate` (step 6c), rows with `ieepa_type == 'floor'` and `rate_ieepa_recip > 0` are recomputed as `pmax(0, floor_rate - base_rate)`. The `ieepa_type` flag is preserved from Step 2 to distinguish genuine floor rows from surcharge rows for the same countries (e.g., Swiss/Liechtenstein outside the framework window).

---

## 15. IEEPA Exempt Products: ITA Prefix Expansion

**Assumption:** The tracker includes ~125 more IEEPA-exempt HTS8 codes than Tariff-ETRs, primarily in Ch84/85 (computers, semiconductors, integrated circuits) derived from US Note 2 subdivision (v)(iii) ITA product prefixes. These products are exempt from IEEPA reciprocal tariffs in the tracker but subject to the full surcharge in ETRs.

**Impact:** Primarily affects Taiwan (-6.9pp vs ETRs at Jan 1, 2026) and Malaysia (-5.9pp) — both are major electronics/semiconductor exporters. The gap vanishes after IEEPA invalidation (Feb 24).

**Source:** `tools/expand_ieepa_exempt.R` Fix 3 (ITA prefix expansion) based on the legal text of US Note 2 subdivision (v)(iii). The tracker's interpretation is broader; Tariff-ETRs uses a narrower product list.

**Implementation:** `resources/ieepa_exempt_products.csv` (4,325 HTS10 codes), expanded from the base Annex A list via `tools/expand_ieepa_exempt.R`.

## 16. Section 232 Semiconductor Qualifying Share and End-Use Exemptions

**Assumption:** Note 39(b) scopes "semiconductor articles" via three HTS headings (8471.50, 8471.80, 8473.30) **combined with** a per-article TPP/DRAM bandwidth technical gate that can't be expressed in HTS codes — the legal scope targets Nvidia H200 and AMD MI325X class accelerators only, which likely represent a small fraction of imports under those 10 HTS10 codes. Note 39(d) further exempts imports for US data centers, R&D, startups, consumer electronics, civil industrial, and public sector end uses (9903.79.03–.09) — end-use declarations that can't be scoped by HTS code either.

The tracker uses two uncalibrated parameters to approximate these:

- **`qualifying_share`** (`resources/semi_qualifying_shares.csv`, per-HTS10): fraction of each HTS10's imports that meet Note 39(b)'s TPP/DRAM gate. Default **1.0** (uncalibrated upper bound — assumes every import under the 10 scoped HTS10s qualifies).
- **`end_use_exemption_share`** (`config/policy_params.yaml` `section_232_headings.semiconductors`): blended fraction of qualifying imports routed through 9903.79.03–.09 end-use carve-outs (no duty). Default **0.0** (uncalibrated upper bound — assumes no end-use exemption).

**Impact:** The defaults are upper-bound placeholders. Realistically, 8471.80.4000 (units for physical incorporation into ADP — discrete GPU / AI accelerator cards) is the primary source of qualifying imports; most other HTS10s under 8471.50 and 8473.30 are unlikely to meet the TPP gate. End-use exemptions likely carve out a substantial share of the remainder. Expect the calibrated aggregate ETR contribution to be notably smaller than the uncalibrated upper bound.

**Source:** CBP CSMS #67400472 (January 2026 guidance), White House proclamation of January 14, 2026. Calibration deferred pending better CBP/CBP trade-press data on advanced-IC import shares.

**Implementation:** `src/pipeline/06_calculate_rates.R` heading loop (gate), post-stacking override (ensures semi rate persists through derivative and annex pipelines). `resources/s232_semi_products.csv`, `resources/semi_qualifying_shares.csv`.

## 17. Section 301 USTR Exclusion Headings: Full-Line Zeroing (Phase-1 Upper Bound)

**Assumption:** Chapter 99 headings like 9903.88.69 ("The duty provided in the applicable subheading" — no rate of their own) EXCLUDE the referencing product from §301 duties while their stated window is in force. The tracker zeroes the full HTS10 line's `rate_301` for products referencing an in-window exclusion heading (`coverage_share = 1.0`). USTR exclusions are product-**description**-scoped and typically cover only a slice of an HTS10 line, so full-line zeroing is the **upper bound on the correction** — the truth lies between the pre-fix treatment (full §301 charged mid-exclusion, the bug this fixes) and this. Phase 2 replaces `coverage_share` with IMDB-realized exclusion claim shares (entries filed under 9903.88.69 etc. vs total entries on the same HTS10×month — same pattern as the Annex II 9903.01.32 claim-share channel).

Validity windows are read **per revision from each archive's own heading text** (`effective_date_offset` / `expiry_date_offset`): USTR extends windows over time (9903.88.69's stated expiry moved 2025-05-31 → 2025-08-31 → 2025-11-29 → 2026-11-09 across 2025 revisions), so the published-text window of each revision is the legally correct one for that snapshot. If an extension was granted retroactively after a lapse, the lapse is modeled as published — same retro-window limitation class as the EU/Korea framework items (todo.md).

**Not exclusions:** 9903.88.21–.28 (US note 20(z)–(gg)) look identical in the rate column but are PERMANENT CONDITIONAL derived-rate carve-outs (apply only when the entry's duty rate derives from another subheading on a §301 list). They are registered with `coverage_share = 0` — never full-line zeroed — pending Phase-2 calibration.

**Impact:** Bounded: China-only, ~170 HTS10 lines in rev_9 (dominated by 9903.88.69, the note 20(vvv) round, in force Jun 15 2024 → Nov 9 2026). Direction pre-fix was always overstatement of statutory rates (positive η contribution on affected lines).

**Source:** Heading text in each HTS revision's Chapter 99 (parsed); USTR exclusion FR notices. Found 2026-06-09 via the dropped-pairs instrumentation in `calculate_rates_fast()`.

**Implementation:** `resources/s301_exclusion_headings.csv` (registry; regenerate via `scripts/build_s301_exclusion_headings.R`), step 6a-excl in `src/pipeline/06_calculate_rates.R`, `extract_expiry_date_offset()` + NA-rate expiry gate in `filter_active_ch99()` (`src/model/rate_schema.R`), expiry boundary scan in `src/model/timeline.R`. Config-gated via `section_301_exclusions:` in `config/policy_params.yaml` (`section_301_exclusions: ~` in a scenario overlay disables).

## 18. Section 232 Annex Conditioned Routes: Aggregate-Share Knobs (Dormant Baseline)

**Assumption:** The April 2026 annex regime (U.S. note 16, rewritten by Annex IV of the proclamation) conditions several reduced-rate or exempt routes on facts not observable in Census trade data — metal origin, metal weight share, end use, and UK metal provenance. The tracker models each as an expected-value share applied to the scoped products, all **dormant (0 / legacy) in the baseline**; the `sgept_exemptions` scenario (`config/scenarios/sgept_exemptions/`) carries SGEPT's estimates for comparison, and any of them can be promoted to baseline by copying values into `config/policy_params.yaml`.

| Route | Legal basis | Modeling | Baseline | SGEPT |
|---|---|---|---|---|
| UK 95% qualifying content | Note 16(d), 9903.82.04 (+25%)/.05 (+15%) | Adapter blends `q*uk_rate + (1-q)*annex_rate` (`uk_content_qualifying_share`) | 1.0 (unconditional reduced rate — legacy behavior) | 0.30 |
| US-origin metal ≥85% | Note 16(e), 9903.82.06–.08/.15/.23/.24 — **10% target-total** ("sum of the column 1 duty rate and the additional rate will total 10 percent") | `floor_post_mfn(0.10)` route blended by `us_origin_metal.aggregate_share` across annex 1a/1b/3 (approximation: legally derivative (c)-groups only). The annex_1c block reuses the same config entry. | 0.0 | ~0.01 |
| De minimis metal weight <15% | Note 16(c) intro — headings apply only where metal ≥15% of article weight (outside ch72/73/74/76) | `rate_232 *= (1 - share)` on annex 1b/3 excluding primary chapters | 0.0 | ~0.02 |
| Motorcycle parts | Note 16(g), 9903.82.13 (end-use: US motorcycle manufacturing) | `rate_232 *= (1 - share)` on annex_1b within ch84/85/87 | 0.0 | ~0.001 |
| Zero metal content | Note 16(a), 9903.82.01 | `rate_232 *= (1 - share)` (pre-existing, §17 of the scaffold commit) | 0.0 | n/a |
| Russia clause (8) third-country content | Surcharge applies to articles of ANY country with Russian-smelted/cast primary aluminum | `surcharge * third_country_content_share` pmax'd onto non-listed countries on the same product set | 0.0 (**also the realistic value**: post-2023 supply chains avoid Russian metal; CBP smelt-and-cast certifications) | n/a |

**Ordering note:** the share exemptions run before the country overrides, so the UK replace-mode deal takes precedence on UK rows; at these magnitudes (~1–2%) the interaction is negligible.

**Not modeled** (quantity- or authorization-based, no observable allocation): note 16(h)/(i) limited-quantity CA/MX steel/aluminum (9903.82.18/.19, Commerce authorizations under PP 10984 cl. 13); note 16(k) annex_1c parts end-use routes (9903.82.23–.26); the pre-annex 9903.81.92 US-melted steel-derivative exemption (2025 window). See todo.md §232 for status.

**Source:** Annex IV of the April 2, 2026 proclamation (note 16 text, `docs/s232/annexes_text.txt` + chapter99 notes); SGEPT shares from `docs/s232/s232_metals_update_note.pdf`.

**Implementation:** `src/model/authority_adapter.R` (UK blend, third-country surcharge), `src/pipeline/06_calculate_rates.R` step 5c exemption block, `config/policy_params.yaml::section_232_annexes`, `config/scenarios/sgept_exemptions/`. Validated: with all knobs at baseline values, the rev_9 snapshot is byte-identical to the pre-change build.

## 19. Base MFN Rate Type: Specific/Compound Duty Exposure Flag (no AVE conversion)

**Scope decision (user, 2026-06-10):** the tracker does **NOT** convert specific or compound duties to ad-valorem equivalents (AVE). Doing so would require unit-price data the tracker does not carry and would inject unauditable estimates. Instead we **flag** the exposed cells so consumers can see which base MFN rates are effectively treated as 0.

**Assumption:** `parse_rate()` returns `NA` for any rate that is not a clean percentage or "Free" (specific duties like `$1.50/doz`, compound duties like `$1.035/kg + 17%`); downstream `coalesce(base_rate, 0)` then treats these as a 0% base. `classify_rate_type()` (`src/core/helpers.R`) labels every line with a `base_rate_type` bucket carried on the product panel:

| bucket | example | numeric `base_rate` |
|---|---|---|
| `ad_valorem` | `6.8%`, `0.25` | the parsed fraction |
| `free` | `Free` | 0 |
| `specific_or_compound` | `$1.50/doz`, `2.4¢/kg`, `$1.035/kg + 17%` | NA → 0 (**understated**) |
| `other` | `2.6% on the movement + 3.5% on the battery`, legal-text duties | NA → 0 |

**Inheritance / known bug interaction:** `base_rate_type` rides a **parallel `type_stack`** in `04_parse_products.R` that resets on ANY legal line (mirroring `special_stack` in `extract_usmca_eligibility()`), NOT the `rate_stack` used for the numeric `base_rate`. `rate_stack` only pushes when a rate parses, so a specific/compound parent never pushes and a statistical suffix can inherit a **stale numeric rate from a prior sibling subtree** (the parity-gated stale-sibling bug, todo.md). The two stacks disagree exactly at those cells: `base_rate_type == 'specific_or_compound'` while `base_rate` is a non-NA inherited number. `parse_products()` logs the count ("Stale-sibling suspects"); on rev_9 it is ~1,100 pairs. The flag **surfaces** this without changing any rate number — fixing the numeric inheritance is a separate parity-gated task.

**Surfaces:** `pct_pairs_specific_or_compound` (unweighted) in `compute_revision_quality()`; `base_rate_type` in `data/processed/products_raw.csv`; `mfn_rate_type` in the `export_statutory_rates()` CSV. A stale product cache lacking the column fails loud via `read_products_cache()` (regenerate with `scripts/refresh_product_caches.R`).

**Zero rate-number change:** adding the flag leaves `base_rate` and all computed rates byte-identical (verified on rev_9). Value-weighted exposure share is deferred to `src/diagnostics.R` (next cluster build).

**Implementation:** `classify_rate_type()` / `read_products_cache()` in `src/core/helpers.R`; `type_stack` in `src/pipeline/04_parse_products.R`; `build_rate_grid()` in `src/model/rate_schema.R`; `compute_revision_quality()` in `src/io/quality_report.R`; `export_statutory_rates()` in `tools/generate_etrs_config.R`.

## 20. Column 2 Base Rates for Non-NTR Origins (GN 3(b))

**The defect this fixes (2026-07-29):** until this section existed the pipeline
read only the `general` field of the HTS JSON, so **every** origin was priced at
column 1 general. HTSUS **General Note 3(b)** makes goods of countries denied
normal-trade-relations treatment dutiable at the rates in **column 2**, and four
origins qualify for the whole 2025–2026 window. All four were carrying column-1
base rates — a genuine understatement of their statutory duty, not a modeling
convention.

**Selection (the country side is exogenous, by necessity).** GN 3(b) names the
countries in prose; nothing in the HTS JSON marks a line or an origin as
column-2, and no Census field carries NTR status. So the rate side is parsed and
the country side is configured:

| Census code | Origin | Column 2 from | Authority |
|---|---|---|---|
| `2390` | Cuba | always (whole modeled window) | GN 3(b); non-NTR since 1962 |
| `5790` | North Korea | always (whole modeled window) | GN 3(b); non-NTR since 1951 |
| `4621` | Russia | 2022-04-09 | PL 117-110 (Suspending Normal Trade Relations with Russia and Belarus Act) |
| `4622` | Belarus | 2022-04-09 | PL 117-110 |

Codes verified against `resources/census_codes.csv`. Config lives in
`config/policy_params.yaml::column_2_countries` as
`{country, name, effective_date}` with `effective_date: null` meaning "always";
the gate is `is.na(effective_date) | revision effective_date >= effective_date`.
The two 2022 dates are before the current series start, so those origins are
column-2 throughout it — the dates are recorded correctly anyway so the pre-2025
backfill (`docs/internal/pre2025_expansion_scoping_2026-07-28.md`, decision 7)
gets the column-1 → column-2 switch at the right revision with no code change.
**No other origin is denied NTR treatment as of 2026-07**; adding an entry is a
rate change across that origin's entire product set and requires a cited Act of
Congress or GN 3(b) amendment.

**Rate side.** `parse_products()` reads the JSON `other` field into `col2_rate` /
`col2_rate_raw` / `col2_rate_type` using the same `parse_rate()` /
`classify_rate_type()` pair as the general rate. Column-2 inheritance for
statistical suffixes rides a **single** stack that pushes on any legal column-2
line, so — unlike `base_rate` — it does **not** reproduce the stale-sibling
inheritance bug described in §19: a specific/compound column-2 parent correctly
shadows a shallower numeric instead of letting a suffix inherit a stale sibling
rate.

**Coverage of the `other` field (checked, not assumed).** On 2026 rev_9, 23,525 of
23,568 product lines carry a column-2 rate after inheritance; 39 carry neither a
column-1 nor a column-2 rate, and exactly **4** carry a column-1 rate with no
column-2 rate. All four are chapter-98 special provisions — `9801.00.10` /
`9801.00.11.00` (American goods returned, `Free` in both columns) and
`9822.05.10` / `9822.06.05` (FTA-specific subchapters a non-NTR origin cannot
use). A missing column-2 rate therefore defaults to `0` / `free` via
`default_base_cols()`, which is correct on all four lines rather than merely
tolerable. No line has a column-2 rate *below* its column-1 rate.

**Where it applies.** `apply_column_2_rates()` (step **1c** of
`06_calculate_rates.R`) sets `base_rate` ← `col2_rate` (NA → 0) and
`base_rate_type` ← `col2_rate_type` for active column-2 origins, and stamps
`base_rate_source` on **every** row (`col1_general` / `col2_other`).
`statutory_base_rate` follows automatically — step 6c snapshots it from
`base_rate`. `base_rate_source` is the provenance flag that keeps the panel
self-documenting: without it a `statutory_base_rate` of 0.35 on a Russian line
is indistinguishable from a column-1 rate. It is carried as an extra panel
column, the same way `base_rate_type` is (§19), rather than as a `RATE_SCHEMA`
member — the smallest footprint that still answers "which column produced this?".

**Ordering (deliberate).** Step 1c runs *before every authority layer*, not just
before 6c. Column 2 IS the ordinary customs duty for these origins, so every
downstream expression reading `base_rate` must read the column-2 value. This
matters only for **MFN-inclusive floor** layers, computed as
`pmax(floor − base_rate, 0)`: solved against a ~2% column-1 base the total would
overshoot the statutory floor, whereas against the true ~35% column-2 base the
floor correctly contributes 0 and the total lands *on* the floor. **Flat** layers
are arithmetically independent of `base_rate` and are therefore untouched by
construction — including Russia's 200% aluminum surcharge (Proc. 10522, retained
by the April-2026 proclamation), `annex_1a`'s 50%, §122, §301, and Russia's flat
12.5% forced-labor §301 tier.

**No preference programs (interaction with U2).** Column-2 rows are excluded from
the HS2 × country `mfn_exemption_shares` scaling
(`zero_exemption_share_for_column_2()`, consumed in step 6c). Losing NTR
treatment means losing every preference program, and the share is estimated off
Census calculated duty for *NTR* trade — applying it would shave a column-2 rate
using other countries' preference behaviour. A side effect worth naming: this
leaves `base_rate == statutory_base_rate` on these rows, which is exactly what
makes the 6d–6f post-MFN floor recomputations (all gated on
`base_rate < statutory_base_rate`) no-ops for them. USMCA (step 7) cannot
collide: an overlap between `column_2_countries` and the CA/MX codes fails loud.

**S2 interaction — v1 UNDERSTATES column-2 levels.** Column 2 is far more
specific-duty-heavy than column 1: on 2026 rev_9, ~22% of lines carrying a
column-2 rate are `specific_or_compound` versus ~7% for column 1. Under the S2
no-AVE convention (§19) those cells are numerically **0** while keeping an honest
`base_rate_type`, so the four origins' measured base levels are a **lower bound**
until ad-valorem equivalents exist. Where both columns parse cleanly the wedge is
large — mean column 1 4.4% vs mean column 2 36.5% on rev_9, and column 2 is never
*below* column 1 on any line — so the direction of the fix is unambiguous even
though the level is conservative. AVEs from IMDB unit values are **Phase 4** of
the pre-2025 expansion plan; that is the prerequisite for column-2 magnitudes to
be fully meaningful.

**Trade-weight caveat:** all four origins are small and shrinking shares of US
imports (Russia and Belarus under sanctions, Cuba and North Korea under embargo),
so the headline import-weighted ETR moves very little. The correction matters for
per-origin statutory rates, not for the aggregate.

**Surfaces:** `base_rate_source` on every panel row; `col2_rate` /
`col2_rate_raw` / `col2_rate_type` in `data/processed/products_raw.csv`; parse
counts and the mean repointed `base_rate` in the build log. A pre-col2 product
cache fails loud via `read_products_cache()` (regenerate with
`scripts/refresh_product_caches.R`).

**Implementation:** `parse_products()` col2 stack in
`src/pipeline/04_parse_products.R`; `column_2_countries` in
`config/policy_params.yaml` resolved to `params$COLUMN_2_COUNTRIES` in
`src/model/policy_params.R`; `apply_column_2_rates()` and
`zero_exemption_share_for_column_2()` in `src/pipeline/06_calculate_rates.R`;
`default_base_cols()` / `build_rate_grid()` in `src/model/rate_schema.R`.
Registered as **S11** in `docs/statutory_deviations.md`.

### 20a. GN 3(b) origins are exempt from the IEEPA reciprocal tariff (9903.01.29)

**A second defect on the same country set, found while implementing §20 and
fixed with it (2026-07-29).** HTS heading **9903.01.29** reads "Articles the
product of any country identified in general note 3(b)" with an empty `general`
field and `other` = "The duty provided in the applicable subheading" — i.e. **no
additional reciprocal duty**. The reciprocal program excluded the non-NTR origins
from the outset: they were already at column 2 and under sanctions, so the
reciprocal schedule never reached them.

The tracker charged them anyway. Measured on the 2025-09-01 panel of vintage
`2026-07-29-09`, all four origins carried a mean `rate_ieepa_recip` of **8.86%**
(max 10%, the universal baseline) across 20,241 pairs each — roughly **half**
their reported total rate. Nothing in `src/`, `config/`, or
`resources/ieepa_exempt_products.csv` referenced 9903.01.29 or GN 3(b) before
this change.

**Why the same config block resolves it.** The heading defines its scope by
*reference* to general note 3(b) — prose the JSON does not carry, which is the
exact gap `column_2_countries` exists to fill. One config block, two consumers:
step 1c prices column 2, step 2b withholds the reciprocal duty. They cannot
disagree about who is non-NTR.

**Scope, deliberately narrow.** Only `rate_ieepa_recip` is cleared. IEEPA
*fentanyl* is CA/MX/CN-only and never reaches these origins. **§122** has no
GN 3(b) carve-out in any revision scanned (2025 rev_32, 2026 rev_12), so it
continues to apply to them. No date gate beyond the origins' own effective dates
is needed: before the reciprocal program exists, and after the SCOTUS
invalidation, `rate_ieepa_recip` is already 0 on every row.

**Known follow-up — §232 heading 9903.82.12 (NOT fixed here).** From the 2026
annex regime, "derivative aluminum and steel articles the product of any country
identified in general note 3(b) … as provided for in subdivisions (c)(ix)–(x) of
U.S. note 16" carries **+25%**, not the 50% tier those lines otherwise draw.
Modeling it requires country-aware annex tier assignment plus the
9903.82.17 / 9903.85.68 exceptions, which is more than a base-rate PR should
carry. Tracked as the next GN 3(b) item; until then these origins' derivative
steel/aluminum rate may be **overstated** (Russia's ch76 lines are unaffected in
practice because the 200% aluminum surcharge, Proc. 10522, `pmax`es over any
tier). Direction is therefore opposite to §20's understatement.

**Implementation:** `apply_gn3b_ieepa_exemption()` in
`src/pipeline/06_calculate_rates.R`, called as step 2b immediately after the
IEEPA reciprocal step.
