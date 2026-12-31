# Methodology

This document is the canonical description of the tariff regime, the repo's modeling choices, the production outputs, the benchmark comparisons, and the main open questions.

## Scope

The tracker constructs statutory U.S. tariff rates at the `HTS-10 x country` level by processing USITC HTS revisions. The current repo covers 44 revisions from January 1, 2025 through July 1, 2026, and extends the final interval through December 31, 2026 using the configured series horizon.

The production series is built from:

- HTS JSON archives
- committed repo resources
- documented policy parameters in `config/policy_params.yaml`
- optional product-share and weighting inputs that are not benchmark outputs

TPC and Tariff-ETRs are used for validation and comparison only.

## Tariff-regime history

### Pre-2025 baseline

At the start of 2025, the modeled baseline already included:

- statutory MFN base rates
- Section 232 tariffs on steel and aluminum
- Section 301 tariffs on China, including pre-2025 Biden-era accelerations
- Section 201 safeguard duties

### 2025-2026 sequence modeled by the repo

- January 2025: China and Hong Kong fentanyl tariffs begin.
- February 2025: Canada and Mexico fentanyl tariffs begin.
- March 2025: Section 232 autos and derivative expansions arrive; legacy 232 country exemptions end.
- April 2025: Phase 1 reciprocal tariffs and the China escalation sequence appear in HTS revisions.
- April 2025: The Geneva de-escalation sequence returns China to the universal baseline and suspends the China-specific reciprocal entry.
- May to July 2025: 232 steel and aluminum rates increase; auto parts and copper programs expand; Canada's fentanyl rate increases.
- August to November 2025: Phase 2 reciprocal rates, negotiated floor structures, and 301 crane provisions are added.
- January 2026: Swiss and Liechtenstein floor treatment and 2026-era 301 accelerations enter the schedule.
- February 2026: IEEPA is invalidated, and Section 122 becomes the post-IEEPA blanket authority.

The revision-by-revision chronology lives in [revision_changelog.md](revision_changelog.md).

## Production outputs

### Core production dataset

The canonical output is the interval-encoded timeseries in `data/timeseries/rate_timeseries.rds`.

Each row is a product-country observation with:

- component rates by authority
- total additional duty
- total rate
- the HTS revision in force
- `valid_from` and `valid_until`

Daily outputs are derived from this interval representation rather than stored as a full product-country-day panel by default.

### Derived outputs

- Daily aggregate series by overall, country, and authority
- Filtered daily product-country extracts on demand
- Weighted ETR outputs when local import weights are configured
- Sensitivity variants and diagnostic outputs

## Revision discovery and dating

New HTS revisions are discovered automatically via the USITC REST API (`hts.usitc.gov/reststop/releaseList`). The scraper (`src/pipeline/01_scrape_revision_dates.R`) also checks whether the Chapter 99 PDF has changed by comparing SHA-256 hashes, which can detect amendments that have not yet been published as a separate API release.

**Important:** The API returns *publication dates* (when USITC posted the revision), not *policy effective dates* (when the tariff took effect). These regularly differ by weeks. When the scraper adds a new revision, it uses the publication date as a placeholder and marks the `policy_event` column with `[REVIEW]`. The pipeline treats this date as the policy date for timeseries intervals until manually corrected. The correct policy effective date should be set in `config/revision_dates.csv` before running a production build.

## HTS product concordance

Product codes can change between HTS revisions — codes are renamed, split, merged, or dropped. The concordance builder (`tools/build_hts_concordance.R`) tracks these changes by comparing consecutive revision JSONs using Jaccard word-overlap similarity within same 4-digit headings (inspired by Pierce & Schott 2012). The output is `resources/hts_concordance.csv`.

The concordance is used in `compare_etrs.R` to remap Census import codes (which reflect the 2024 HTS edition) to match snapshot codes from later revisions. Without this remapping, products that were renumbered between the import data vintage and the snapshot revision would drop out of the import-weighted ETR numerator, artificially depressing the ETR for countries concentrated in affected products.

## Operational model

### Step 1: parse revision inputs

For each HTS revision, the pipeline parses:

- Chapter 99 entries and additional-duty rates
- product lines and footnote references
- special program fields
- IEEPA country-rate entries
- Section 232 program entries
- USMCA eligibility signals

### Step 2: construct product-country rates

The main rate builder combines several linking mechanisms:

1. Footnote references for product-specific Chapter 99 provisions.
2. Blanket chapter or heading coverage for authorities like Section 232.
3. Product lists maintained outside the JSON when US Notes are not machine-readable.
4. Country-wide blanket programs such as IEEPA reciprocal, fentanyl, and Section 122.

### Step 3: adjust base rates and exemptions

The repo tracks both:

- `statutory_base_rate`
- `base_rate`, after MFN exemption-share adjustment

Canada and Mexico are handled separately through product-level USMCA utilization shares rather than the general MFN exemption-share adjustment.

**Which schedule column the base rate comes from.** Almost every origin is priced at **column 1 general** — the normal-trade-relations (MFN) rate in the HTS JSON `general` field. Four origins are instead priced at **column 2** (the JSON `other` field), because HTSUS General Note 3(b) denies them NTR treatment: Cuba and North Korea throughout, Russia and Belarus since PL 117-110 (2022-04-09, i.e. for the whole 2025–2026 series). The panel column `base_rate_source` records which column produced each row (`col1_general` / `col2_other`), and column-2 rows are excluded from the MFN exemption-share adjustment because losing NTR treatment means losing every preference program. Column-2 rates are much more specific-duty-heavy than column 1, so under the no-AVE convention these four origins' levels are understated; see `docs/assumptions.md` §20 and `docs/statutory_deviations.md` S11.

### Step 4: apply authority-specific logic

The production code tracks these authorities:

- Section 232
- Section 301
- IEEPA reciprocal
- IEEPA fentanyl
- Section 122
- Section 301 Brazil (effective 2026-07-22)
- Section 338 (Canada, effective 2026-08-22)
- Section 201 (solar, to 2026-02-06; quartz surface products, from 2026-08-15)
- other residual Chapter 99 provisions

### Step 5: stack component rates into totals

The default production rule is `mutual_exclusion`, implemented in `helpers.R::apply_stacking_rules()`.

In words:

- Section 232 takes precedence over IEEPA reciprocal on the metal-covered portion.
- For derivative 232 products, IEEPA reciprocal and Section 122 apply only to the non-metal portion. The non-metal share is computed per metal type: steel chapters (72/73) use `1 - steel_share`, aluminum chapters (76) and derivatives use `1 - aluminum_share`, and copper headings use `1 - copper_share`. This ensures IEEPA fills only the portion not claimed by the active 232 program's specific metal type, rather than the aggregate metal content.
- Fentanyl on 232 products: for China, fentanyl stacks in full (not scaled by metal share); for other countries (CA/MX), fentanyl is scaled by the non-metal share, following the same content-based split as IEEPA reciprocal.
- Section 301 contributes only for China (the builder assigns `rate_301` exclusively to China-origin products). Non-China 301 is excluded from stacking to match the decomposition. If non-China Section 301 tariffs emerge in the future, they should use a dedicated authority column.
- Section 338 (`rate_s338`) is additive: U.S. note 51(a) imposes it on top of every other duty, so it is never scaled by the non-metal share. Its Section 232 interaction is a full per-article *exclusion* applied when the rate is constructed (see the Section 338 section below), not a stacking-time displacement — by the time stacking runs, `rate_s338` is already zero on every 232-scope row.
- Section 301 Brazil (`rate_s301br`) is additive on the same design: U.S. note 50(a) imposes it in addition to every other chapter-99 duty, and its Section 232 interaction is the same construction-time full per-article exclusion (note 50(a)(vi); see the Section 301 Brazil section below).
- Section 201 and other provisions contribute at their full rates.

**Post-annex (effective 2026-04-06):** The Section 232 annex restructuring proclamation applies 232 tariffs to the full customs value of imported products, eliminating the metal-content-based split for derivatives. For products with an annex classification (`s232_annex` != NA), `nonmetal_share` is forced to 0. IEEPA reciprocal, fentanyl, and Section 122 contribute zero on post-annex 232 products. Annex II products (removed from 232 scope, `rate_232 = 0`) are excluded from this override and receive full IEEPA/S122. Pre-annex stacking behavior is completely unchanged.

An alternative `tpc_additive` mode exists for diagnostic comparison only.

## Key modeling choices

### Section 232

Section 232 is modeled through a mix of:

- blanket chapter coverage
- heading or prefix coverage
- explicit product lists for derivatives, copper, auto parts, and MHD products

For annex-era revisions (effective >= 2026-04-06), the repo also applies config-driven post-annex country overrides after annex tiering. At present this is used to preserve the 200% exporter-country rule for Russian aluminum under Annex I-A, I-B, and III. The wider proclamation branch for non-Russia exporters with Russian smelt/cast provenance is not modeled because the tracker does not currently ingest shipment-level aluminum provenance fields.

Derivative products use a configurable metal-share estimate. The default is the BEA-based HS10 metal-share file, which provides per-type breakdowns (`steel_share`, `aluminum_share`, `copper_share`, `other_metal_share`). Aluminum derivatives are scaled by `aluminum_share` specifically — the derivative tariff applies only to the aluminum content, not steel or copper fractions that may be present. Products that overlap between heading programs (e.g., auto parts that are also aluminum derivatives) use the heading rate at full product value rather than being metal-scaled.

### Section 301

Section 301 coverage is driven by `resources/s301_product_lists.csv` plus rate mappings in `policy_params.yaml`.

For products that map to multiple active 301 Ch99 entries, the current production rule is:

- take the maximum active 301 rate for the product's HTS8 code

This treats overlapping generations as supersession rather than additive stacking.

### IEEPA reciprocal and floor treatment

IEEPA reciprocal rates are parsed from HTS Chapter 99 entries and classified into surcharge, floor, or passthrough behavior.

The repo currently defaults to:

- applying reciprocal tariffs to all products, including duty-free products

This is configurable through `ieepa_duty_free_treatment`. Benchmark comparisons show that changing to `nonzero_base_only` improves TPC agreement for some floor-country cases.

For floor countries (EU-27, Japan, South Korea, Switzerland, Liechtenstein), the IEEPA reciprocal rate is computed as `max(0, floor_rate - base_rate)`. The floor deduction is computed against the effective (post-MFN-exemption) base rate, not the statutory MFN rate. This means FTA preferences (e.g., KORUS for South Korea) widen the floor gap — if the statutory MFN is 5% but KORUS reduces the effective base to 0.5%, the IEEPA floor component is `max(0, 0.15 - 0.005) = 14.5%`, not `max(0, 0.15 - 0.05) = 10%`. This aligns with the Tariff-ETRs methodology and reflects the policy intent that the floor rate represents the intended total tariff level.

The recomputation is implemented as Step 6d in `06_calculate_rates.R`, after MFN exemption shares are applied in Step 6c. Step 6d uses the `ieepa_type` flag (preserved from Step 2) to identify rows that were originally computed as floor-type deductions. This ensures that surcharge rows for floor countries — such as Switzerland and Liechtenstein outside their framework window — are not incorrectly converted into floor deductions.

### IEEPA exempt products and ITA prefix expansion

The repo identifies ~4,325 HTS10 products as exempt from IEEPA reciprocal tariffs, based on US Note 2 subdivision (v)(iii) (Annex A), Chapter 98 statutory exemptions, and country-specific carve-outs. The expansion pipeline (`tools/expand_ieepa_exempt.R`) includes ITA (Information Technology Agreement) prefix entries for headings such as 8471, 8473.30, 8486, 8523, 8524, 8541, and 8542, adding ~125 more HTS8 codes than the Tariff-ETRs project lists.

This difference primarily affects Taiwan and Malaysia in weighted ETR comparisons (−6.9pp and −5.9pp respectively versus Tariff-ETRs at January 1, 2026), because both are major electronics and semiconductor exporters concentrated in Chapters 84–85. The gap vanishes after IEEPA invalidation (February 24, 2026) since these products are no longer subject to IEEPA reciprocal tariffs under either methodology.

The tracker's broader interpretation follows the legal text of the subdivision, which defines exempt products by ITA heading prefixes rather than enumerating individual HTS10 codes. This is a known methodological difference, not a data error on either side. See [assumptions.md, Assumption 15](assumptions.md) for details.

### USMCA utilization

The production model uses product-level USMCA utilization shares from the USITC DataWeb API (SPI programs S/S+). Share files are committed in `resources/` and can be refreshed from the API with `--refresh-usmca` during a build (see [build.md](build.md)). This is a core modeling input, not a Tariff-ETRs benchmark input.

**Baseline method: H2 2025 average.** The 2025 USMCA data shows a structural break in utilization around mid-year as firms sharply increased claiming in response to new tariffs (trade-weighted share rising from ~0.40-0.50 in H1 to ~0.85-0.88 in H2). The baseline uses the average of July-December 2025, reflecting post-tariff steady-state utilization. This is time-invariant across revisions, avoids monthly noise, and represents the regime firms are actually operating under.

Five modes are available in `config/policy_params.yaml` (`usmca_shares.mode`):

| Mode | Description | Use case |
|------|-------------|----------|
| `h2_average` | Average of months 7-12 (default) | Baseline: post-tariff steady-state utilization |
| `hybrid_rolling` | Q1 avg + 3-month rolling from April | Alternative: smoothed time-varying behavioral shift |
| `monthly` | Raw per-month shares | Alternative: unsmoothed timing sensitivity |
| `annual` | Single-year average | Alternative: blends pre- and post-tariff regimes |
| `fixed_month` | One month's shares for all revisions | Alternative: specific month (e.g., Dec 2025) |


### Section 122

Section 122 is treated as a temporary post-IEEPA blanket authority with a configurable expiry date and `finalized` flag.

Section 122 follows the same mutual-exclusion rule as IEEPA reciprocal with respect to Section 232. On products with `rate_232 > 0`, the Section 122 rate is scaled by `nonmetal_share` (= `1 - metal_share`). For pure 232 products (`metal_share = 1.0`), Section 122 contributes zero because Section 232 already covers them at higher rates (50% steel/aluminum vs. 15% maximum under Section 122). For derivative 232 products, Section 122 applies only to the non-metal portion. For non-232 products, Section 122 stacks at its full rate.

USMCA-eligible imports are exempt from Section 122 tariffs, parallel to the IEEPA USMCA exception. The exemption is applied via product-level USMCA utilization shares (same mechanism as IEEPA/fentanyl). This is reflected in the ETRs export config as `s122_usmca_exception = 1`.

The repo enforces Section 122 timing in three places:

- build-time per-revision rate construction
- daily aggregate splitting and zeroing
- point-in-time and filtered daily queries

### Section 338 (Canada)

Three Section 338 (Tariff Act of 1930, 19 U.S.C. §1338) proclamations signed 2026-07-20 (PP 11046 alcohol, PP 11047 dairy, PP 11048 motor vehicles), effective 2026-08-22, impose an additional 50% ad-valorem duty on products of Canada over three positive HTS-8 lists, via new chapter-99 headings under U.S. note 51: alcohol → 9903.03.12 (63 codes), dairy → 9903.03.13 (52 codes), and "motor vehicles" → 9903.03.14 (439 codes). Despite the third proclamation's title, actual vehicles are Section 232-covered and therefore excluded — that list is miscellaneous consumer goods (personal-care products, plywood, apparel, consumer electronics, furniture, art). Sources are archived in `data/s338/`; the lists are extracted by `scripts/build_s338_annex.R` into `resources/s338_products.csv`.

The effective date is 2026-08-22, not the 2026-08-19 stated in the three original proclamations. Proclamation 11056 (signed 2026-08-18, 91 FR 54789) is titled "Temporary Suspension" and its recitals describe "suspending for a period of 3 days", but its operative clause amends the Annex II chapeau of each proclamation to delete "August 19, 2026" and insert "August 22, 2026" — a moved start date, not a suspension window, with refunds provided for anything collected in between. USITC codified the same date: every note-51 and 9903.03.1x row in the rev_17 change record is dated 8/22/2026.

Rates and products come from different sources. Since 2026 rev_17 — the first archive to carry the headings — the **rate** is read off 9903.03.12-.14 by `extract_section338_rates()`, with the `config/policy_params.yaml` literal demoted to a fallback for earlier archives and for boundary mints built before rev_17 was ingested. The **product lists** remain side-data (`resources/s338_products.csv`), because U.S. note 51(b) is legal-note text that never reaches the JSON export — the same split as Brazil §301, whose note-50 exemption lists stay FR-annex side-data. The promotion is numerically neutral: `tests/test_s338_hts_rates.R` asserts the HTS-extracted rate equals the config rate, and the codified note 51(b) lists were reconciled against `resources/s338_products.csv` at 554/554 HTS-8 codes with zero mismatches.

Mechanics:

- **Rate and scope.** +50 percentage points (`rate_s338`) on Canada rows whose HTS-8 is on a covered list. The duty applies regardless of USMCA origin (`usmca_treatment = 'none'`): no USMCA share reduction is applied.
- **Section 232 full exclusion (note 51(c) / heading 9903.03.15).** Any article *in Section 232 scope* is fully excluded — it pays zero Section 338 even on its non-metal content, and a USMCA-eligible auto part paying 0% under Section 232 is still excluded. Implemented as a per-row scope mask (`statutory_rate_232 > 0`, or an in-scope `s232_annex` tier — `annex_1a/1b/1c/3` — or a `heading_program` flag), deliberately not the content-split stacking class (which would leak the duty onto the non-metal fraction) and not `rate_232 > 0` (which would miss zero-paying USMCA parts). `annex_2` articles are *removed from* Section 232 scope by the April 2026 annex and are no longer "provided for" in the 9903.82 headings note 51(c)(1) cites, so they still pay Section 338 — this covers 54 Canada lines on the covered lists, including beer 2203.00.00 (a former aluminum-can derivative that the alcohol proclamation lists explicitly). The mask is self-updating: when the pharma Section 232 heading activates on 2026-09-29, patented-pharma rows drop out of Section 338, matching note 51(c)(8)'s 9903.04.60–66 exclusion (no covered-list code is pharma, so this is currently a no-op).
- **GN6 civil aircraft (note 51(d) / heading 9903.03.16).** The 554-code note 51(d) list overlaps the covered lists on 28 HTS-8 codes (all on the motor-vehicles list). The exemption is use-conditional (GN6-certified entries only), so overlap lines are scaled by `1 − GN6 utilization share`, with the share resolved measured HTS10 → 0 (unmeasured). Measured shares come from the same IMDB measurement as the Section 122 aircraft scaling (`resources/s122_aircraft_utilization.csv`; 24 of the 28 codes are measured, so 4 fall to the 0 fallback and pay the full duty). Unlike Section 122, there is **no HS2-mean interpolation tier** and the unmeasured fallback is 0, not full exemption: Section 122's exempt set is genuinely civil-aircraft, but Section 338's covered∩GN6 overlap is consumer goods (routers, furniture, cameras) that merely share an HTS-8 with the aircraft list, so an unmeasured overlap code is treated as fully dutiable rather than interpolated from the aircraft-heavy Section 122 chapter mean (which would understate the duty ~9pp on chs 84/85).
- **Chapter 98.** Note 51(a) carries a chapter-98 paragraph, but because Section 338 attaches only on covered HTS-8 codes (all in chapters 4–97), `rate_s338` is zero on every chapter-98 row *before* the shared ch98 secondary-classification zeroing and 9802 value-basis steps run — so those steps are no-ops for `rate_s338` (it is listed in their column sets for uniformity only). Note 51(a) does carve subchapter XXIII and subheadings 9802.00.40/.50/.60/.80 *back in* (those entries of covered Canadian goods legally pay the duty, on repair/processing/assembly value for the 9802 codes); the model does **not** charge Section 338 on those chapter-98 entries. This is a documented deviation — see `docs/statutory_deviations.md` S7. Materiality is small (real vehicles are Section 232-excluded regardless; the exposure is ch98 dairy/alcohol/mv-list entries under repair/assembly provisions).

- **Scope change from 2026-09-15 (PP 11064 alcohol / PP 11065 motor vehicles, codified by 2026 HTS rev_19).** Lists (b)(1) and (b)(3) change: alcohol grows from 63 to 101 codes (adding cheese, hides and leather, furs, boats), "motor vehicles" from 439 to 513 (adding paper, aluminum bars and plates, fasteners and hardware, furniture; dropping salt, cement, lead and two others), and several HTS-8 entries narrow to named HTS-10 statistical lines (Canadian whisky 2208.30.60 → five 10-digit lines). Dairy is unchanged. The proclamations' annexes are images in the Federal Register, so the post-change lists are parsed from the HTS note text (`data/s338/text/note51_rev19.txt`); `resources/s338_products.csv` carries both versions with `valid_from`/`valid_until`, and the adapter selects the version in force on the snapshot date. The same proclamations say the duties "shall apply in addition to duties imposed pursuant to section 232", and rev_19's note 51(c) now carves out only heading 9903.03.13: from 09-15 the §232 scope mask applies to dairy alone, and alcohol- and motor-vehicle-list articles in §232 scope pay both.
- **Motor-vehicle list change from 2026-10-30 (Proclamation 11076, codified by 2026 HTS rev_22).** List (b)(3) grows from 513 to 591 codes — 100 added (chocolate 1806.10, carpets 5701–5705, paints and varnishes, lubricants, wood and paper products, some appliance, tool and instrument lines) and 22 dropped (plywood 4412.33/.34, plastic packaging, some paper and machinery lines). The rest of note 51, including the alcohol and dairy lists and the (c) carve-out, is word-for-word unchanged. Parsed from `data/s338/text/note51_rev22.txt`; the rev_19 motor-vehicle list now ends 2026-10-29 in `resources/s338_products.csv`.
- **Import bans not modeled.** PP 11061/11062/11063 (signed the same day) ban imports of certain Canadian alcohol, dairy and motor-vehicle products from 2026-09-29. Those lines keep the 50% — deviation S13 in `docs/statutory_deviations.md`.

`rate_s338` and final-action `rate_s301fl` are permanent `RATE_SCHEMA` columns:
each persists as all-zero before its effective date.

### Section 232 drones

Proclamation 11055 (signed 2026-08-13, 91 FR 53699) imposes Section 232 duties on unmanned aircraft systems from 2026-09-03, codified by 2026 HTS rev_18 as U.S. note 43 and headings 9903.08.20–.26: +100% on drones with thermal imaging, docking stations and critical components; +25% on drones without thermal imaging; UK +10%; EU, Japan, Korea, Switzerland, Taiwan and Liechtenstein 15% total including the column-1 rate. The program is `section_232_headings.drones` in `config/policy_params.yaml`, date-gated to 09-03; `tests/test_drones_232.R` reconciles its rates against the codified headings.

Like polysilicon, the component is additive to every other duty and bypasses the max-across-heading table (`apply_additive_232_program()`), and because the proclamation adds its articles to no overlay exclusion note it is non-displacing: forced-labor §301, Brazil §301 and §338 keep applying on top. Two placeholder shares scope it (deviation S14): a 0.25 thermal share on the six HTS-8 codes that thermal and non-thermal drones share, and a 0.02 applicability share on the three basket lines of which only the drone slice is covered (8807 parts of all aircraft; 8504.40.9580 and 8537.10.9170 converter / control-board baskets).


### Section 301 Brazil

The USTR Section 301 investigation of Brazil concluded in a Notice of Action (FR Doc 2026-14542, published 2026-07-20) imposing an additional 25% ad-valorem duty on all products of Brazil effective 2026-07-22, via new heading 9903.05.01 under U.S. note 50. This finalizes — with material changes — the June 4, 2026 proposed action (FR Doc 2026-11158) that the repo previously modeled as part of the `new_301` *scenario*; the final action is signed law and is therefore a **baseline** authority (`rate_s301br`), and the scenario overlay no longer carries it. Sources are archived in `data/s301_brazil/` (signed USTR PDF) and `docs/s301_brazil/` (Federal Register full-text XML, June and final).

Because no HTS archive carries the 9903.05.0x headings yet, the authority is hand-fed from `config/policy_params.yaml` (`section_301_brazil:`) plus the extracted exemption annex — the Section 338 pattern — and is date-gated in the authority adapter. The turn-on is materialized in the panel by the `bnd_2026-07-22` boundary mint (`boundary_overrides`). When a real HTS revision publishes the headings, the hand-fed treatment should be reconciled against the parse.

Mechanics:

- **Rate and scope.** +25 percentage points (`rate_s301br`) on every Brazil (census 3510) row not exempted below. Brazil is not a USMCA party (`usmca_treatment = 'none'`).
- **Exemption annex (note 50(a)(ii)–(v) / headings 9903.05.03–.06).** 2,126 HTS-8 provisions across three resource files, extracted by `scripts/build_s301_brazil_annex.R` from the Federal Register XML and kept separate because their legal force differs: the **unconditional** exclusions (`s301_brazil_exempt_products.csv`, 875 = the flat subheading list 864 + eleven "particular articles") are fully exempt; the **civil-aircraft-use** list (`s301_brazil_aircraft_products.csv`, 546) and the **pharmaceutical-use** list (`s301_brazil_pharma_products.csv`, 705) are exempt only for qualifying end use, so covered lines pay the 25% scaled by (1 − utilization share) — 90% aircraft / 50% pharma in `policy_params.yaml`, backed out of GTA's published effective rates for the final action (2.5% and 12.5%). The final annex is substantially broader than the June proposal (1,698): 429 provisions added (pig iron, iron/steel scrap, organic honey, unflavored instant coffee, used clothing, aluminum hydroxide, hides/furskins, additional seafood, wood and pharmaceutical products, antiques/art), and exactly one removed (high-purity dissolving pulp, 4702.00.00). Notably, 364 pharma lines that were unconditional in the June proposal are use-conditional in the final action — the share-scaled treatment preserves that deliberate narrowing, which a flat exemption would silently undo.
- **Section 232 full exclusion (note 50(a)(vi) / heading 9903.05.07).** The final action replaces the June proposal's blanket "articles subject to Section 232" carve-out with an enumerated full-article exclusion: articles of steel/aluminum/copper and their derivatives, passenger vehicles/light trucks and parts, medium- and heavy-duty vehicles and parts, wood products, and semiconductor articles, cited by their chapter-99 heading ranges. Implemented as the same per-row scope mask as Section 338 (`statutory_rate_232 > 0`, or an in-scope `s232_annex` tier, or `heading_program`), replacing the June coding's content-split treatment — a Section 232 article now pays zero Brazil §301 even on its non-metal content, and `annex_2` articles (removed from 232 scope) still pay. Annex I Part B adds patented pharmaceutical articles (9903.04.60–66) to the exclusion effective 2026-07-31; since that precedes the model's pharma-§232 activation (2026-09-29), the `heading_program` arm — which tags pharma rows only from that date — reproduces the legal timeline exactly.
- **Stacking.** Additive (note 50(a): products remain subject to every other subchapter-III/IV duty). In particular it stacks on top of baseline forced-labor §301 — a non-exempt Brazilian good can carry both actions.
- **Chapter 98.** Note 50(a) carries the standard chapter-98 paragraph with the 9802.00.40/.50/.60/.80 value-basis exceptions; `rate_s301br` participates in the shared ch98 zeroing and 9802 value-basis conversion.
- **Not modeled.** The one-week in-transit window (9903.05.02: loaded before 07-22 and entered before 07-29), the donations and informational-materials exemptions (9903.05.08–.09), and FTZ privileged-foreign-status timing.

`rate_s301br` is a permanent `RATE_SCHEMA` column: it persists (all-zero) in pre-2026-07-22 revisions.

## Assumptions and parameter choices

All major policy and modeling parameters live in `config/policy_params.yaml`.

The main non-official assumptions are cataloged in [assumptions.md](assumptions.md), including:

- mutual exclusion versus additive stacking
- derivative metal-share estimation
- product-level USMCA utilization
- resource-file-based exemption and product lists
- duty-free treatment choices
- floor deduction order-of-operations (post-FTA base rate)
- IEEPA exempt product scope (ITA prefix expansion)

## Outputs and interpretation

### Revision-level panel

The revision panel is the legal-in-effect dataset. It answers:

- what statutory tariff rate applied to a given product-country pair
- under which revision and date interval
- which component authorities contributed to that rate

### Daily aggregates

Daily outputs are derived by broadcasting piecewise-constant revision intervals across calendar days, with explicit handling for date-bounded overrides such as Section 122 expiry.

Unweighted daily means are reported with two denominators:

- `*_exposed`: mean across product-country pairs present in the sparse tariff panel (pairs with non-zero tariff activity).
- `*_all_pairs`: mean across the full Cartesian product of all products and all countries in the revision. Missing pairs are treated as having zero additional tariff. This is the default reporting statistic.

The all-pairs denominator is `n_products * n_countries` for overall aggregates and `n_products_total` for per-country aggregates. Products with zero additional tariff across all countries are generally still present in the panel through blanket IEEPA coverage, so the two denominators converge for revisions with broad blanket programs.

### Weighted ETRs

Weighted ETRs are reporting outputs, not separate production logic. They use local import weights when available and summarize the product-country panel by:

- overall
- partner
- authority
- GTAP sector

The overall series (`daily_overall`) carries three import-weighted rate columns; `by_country` and `by_category` carry `weighted_etr` and `weighted_etr_new`:

- **`weighted_etr`** — import-weighted **total** effective rate: `Σ(total_rate · imports) / Σ imports`. Includes the MFN base plus every additional-duty layer (after mutual-exclusion stacking).
- **`weighted_etr_additional`** — import-weighted rate of the **additional-duty layers only** (base-excluded): `Σ(total_additional · imports) / Σ imports`. This includes legacy pre-2025 trade remedies (Section 232 metals, Section 301 China), so it is non-zero on the 2025-01-01 baseline. *(`daily_overall` only.)*
- **`weighted_etr_new`** — import-weighted total ETR **in excess of the Jan-1-2025 baseline**: `weighted_etr(t) − weighted_etr(2025-01-01)`. This isolates the increase attributable to the 2025+ tariff actions and is 0 on 2025-01-01 by construction. Each series is differenced against its **own** 2025-01-01 value (overall against the single baseline; `by_country`/`by_category` against each group's baseline).

The three are related by: `weighted_etr = weighted_etr_new + weighted_etr(2025-01-01)`, and `weighted_etr − weighted_etr_additional` is the import-weighted MFN base. `weighted_etr_new` is only emitted for weighted builds; unweighted builds omit all three.

## Validation and external comparison

### TPC

TPC is used for point-in-time product-country validation and for contextual comparison of weighted aggregates.

The repo's strongest agreement with TPC tends to occur in relatively stable periods. The largest recurring residuals are:

- Liberation Day timing and encoding differences
- floor-country residuals
- Section 232 plus reciprocal stacking differences

### Tariff-ETRs

Tariff-ETRs comparison is useful for cross-repo reconciliation, especially around:

- USMCA treatment
- Section 232 coverage
- denominator choices in ETR reporting
- IEEPA exempt product scope

The main current takeaways from the tracked comparison work are:

- product-level USMCA shares are a meaningful tracker-side improvement
- copper and several auto-related gaps were resolved
- the floor deduction order-of-operations was aligned (Step 6d recomputes against post-FTA base rate, closing the South Korea gap)
- Taiwan and Malaysia gaps are explained by broader ITA prefix expansion in the tracker's IEEPA exempt list (see [assumptions.md, Assumption 15](assumptions.md))
- HTS product concordance remapping in `compare_etrs.R` addresses spurious ETR drops from code renumbering (e.g., Cayman Islands lithium battery codes)
- some remaining differences appear methodological rather than parser bugs

## Open modeling questions

### Legacy non-China Section 301 lines

The repo's China Section 301 logic is intentionally built from the China product lists and active China-oriented Chapter 99 codes. It does not use `9903.89.xx`. Heading `9903.89.01` is the Nicaragua duty, modeled separately (`section_301_nicaragua`); the rest of the range belongs to the separate large civil aircraft dispute with the EU/UK. For the current series horizon, those tariffs are treated as suspended from 2021 onward, so they are not part of the active 2025-2026 China Section 301 modeling path. If the repo is extended to cover the live aircraft-dispute period, that branch should be modeled separately rather than folded into the China blanket logic.

### Floor-country residuals

The Step 6d floor recomputation (against post-FTA base rates) closed the largest floor-country gap versus Tariff-ETRs (South Korea: −4.6pp → approximately closed). Some residual floor-country differences versus TPC remain, which may reflect a different product-level methodology on the benchmark side or an unmodeled exemption path on the tracker side.

### Liberation Day timing

The repo is intentionally tied to published HTS revisions. That means very short-lived announced policies that never become fully encoded in the HTS will remain only partially represented.

### Comparison-runner completeness

The repo has a standalone ETRs comparison script (`compare_etrs.R`) that is fully functional, but it is not yet integrated into the `run_comparisons.R` orchestrator (the `--etrs` flag is reserved).

## What this methodology does not claim

The repo does not estimate incidence, effective collection rates, or behavioral responses. It models statutory tariff rates as encoded in the HTS and related documented assumptions.
