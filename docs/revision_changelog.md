# HTS Revision Changelog

Verified timeline of Chapter 99 policy changes across all 39 HTS revision points (2025 basic through 2026_rev_4). Generated from `tools/revision_changelog.R`, which diffs Ch99 entries between consecutive revisions to identify additions, removals, rate changes, and suspensions. Full diff data in `output/changelog/revision_diffs.csv`.

---

## Operational Notes

These are the main policy items that still matter operationally when interpreting the later revisions and the forward extension through the end of 2026.

### Revision re-dating (2026-06-05) — RESOLVED, with three known retro windows

The original `effective_date` column (from the releaseList API, partially hand-curated) drifted up to a month from the official change records in `data/hts_change_record/`. As of 2026-06-05, `policy_effective_date` (the `load_revision_dates()` override column) is populated for 35 revisions from a systematic audit (`scripts/audit_revision_dates.R` → `output/revision_date_audit.csv`) cross-checked against the cited proclamations/EOs. Headline corrections: CA/MX fentanyl Mar 4 not Feb 4 (the February pause was being ignored); 232 autos Apr 3 not Mar 12; auto parts May 3 not Apr 11; Geneva (China 125%→30%) May 14 not Apr 14; 232 50% Jun 4 at rev_14 (the old rev_16 override mis-assigned it); copper + CA 35% Aug 1 not Jul 1; wood Oct 14; MHD Nov 1; ag Annex II Nov 13. **2026_rev_8 is excluded from the series** (editorial-only vs rev_7; keeping it would invert ordering against the retro-dated 2026_rev_9 = May 1 Taiwan framework). The *summary table and per-revision dates below this section still show the pre-correction dates* until `tools/revision_changelog.R` is re-run.

Three legally-retroactive windows remain unmodeled (each would need a date-bounded config override like `swiss_framework` if it matters downstream): EU framework exemptions retro to Sep 1, 2025 (text arrived Sep 25); Korea floor retro to Nov 14, 2025 (text arrived Dec 5); Taiwan framework retro May 1 is handled by dating rev_9 at May 1.

### 2026-06-04 methodology fix pass (extreme-eta review)

Six fixes landed from the Census-collections-vs-statutory review (`docs/tracker_review_extreme_etas.md`); they change how snapshots from this date forward compare to earlier builds:

1. **8-digit leaf tariff lines retained.** Lines with no statistical suffix (378 ch98 + 95 ch91, including the Swiss watch complex) were silently dropped from the product universe; now kept, padded to 10 digits with "00" (matching Census reporting).
2. **232 auto-parts applicability shares.** Note 33(g) lists bare heading `8471`, but the duty's operative scope is parts of passenger vehicles/light trucks; general-purpose computers were swept in at ~23.8%. New `applicability_shares_file` on the heading config; interim calibration excludes 8471 (Census-supported). *Restructured 2026-06-05:* the exclusion applies to effective rates only — `statutory_rate_232` preserves the literal-enumeration rate (heading rate minus auto rebate, step 7d) so the statutory-vs-collected wedge on these lines remains measurable downstream rather than being baked into the model.
3. **Country-EO Annex II inheritance + ch98.** India's 9903.01.84 inherits the full note 2(v)(iii) list per note 2(z)(ii)/heading 9903.01.86 (`country_eo_annex_ii_inherit` config); chapter 98 claims are exempt from every country EO per the standard paragraph in each EO's note. Brazil keeps its own enumerated list.
4. **Berman ch97/ch49 exemptions materialized** (exempt-list regeneration; the script fix had never been re-run).
5. **Annex II exemption windows.** `resources/ieepa_exempt_products.csv` now carries `effective_date_start`/`effective_date_end`, stamped by `scripts/build_annex_ii_dates.R` from the per-revision chapter-99 PDFs using change-record legal dates: electronics added 2025-04-05 (retroactive memo); EO 14346 metals/gold added 2025-09-08 (its removals end 2025-09-07); agricultural expansion 2025-11-13; copper exempt only through 2025-07-31 (PP 10962) and wood through 2025-10-13 (PP 10976) — both windows previously missing entirely. Chapter 6 (flowers) was removed from the universal list: it appears only on the Swiss framework annex, never in the universal enumeration. Note: no Swiss product exemptions exist in the 2025 HTS text at all — they first appear in 2026_basic (captured in `data/us_notes/floor_exempt_2026_*.csv`).
6. **USMCA eligibility and shares.** `special`-field S/S+ extraction now inherits from parent legal lines (statistical suffixes were uniformly false-negative; eligible coverage 24.9% → 62.9%), and missing/zero-trade HTS10 shares fall back to the HS8-level value-weighted share instead of defaulting to the full CA/MX rate.

### Swiss and Liechtenstein framework

The Swiss and Liechtenstein floor framework is represented both by native HTS entries in later revisions and by a date-bounded override for earlier revisions inside the framework window. The governing parameters live in `config/policy_params.yaml` under `swiss_framework`.

### Section 122

Section 122 becomes the post-IEEPA blanket authority in the February 25, 2026 revision sequence. The repo treats it as temporary unless `section_122.finalized` is set to `true`, and enforces expiry in the build, daily outputs, and point-in-time queries.

### Semiconductor tariffs (Note 39 / 9903.79, effective 2026-01-15)

Section 232 semiconductor tariffs use Chapter 99 heading 9903.79.01 (25% on "semiconductor articles of all countries" per Note 39(a)). Unlike most Ch99 authorities, Note 39(b) scopes coverage through the combination of HTS headings **8471.50, 8471.80, 8473.30** and a per-article TPP/DRAM bandwidth technical gate that cannot be expressed in HTS codes (target: Nvidia H200, AMD MI325X class accelerators).

Because Note 39 scope lives in legal text rather than per-product HTS footnotes, the tracker requires a resource-based override layer:

- `resources/s232_semi_products.csv` — HTS10 scope (Note 39(b)).
- `resources/semi_qualifying_shares.csv` — per-HTS10 blended share approximating the TPP/DRAM tech gate. Default 1.0 (uncalibrated upper bound); see `todo.md` for calibration plan.
- `config/policy_params.yaml` `section_232_headings.semiconductors` — rate, USMCA (none under Note 39), and `end_use_exemption_share` blending for 9903.79.03–.09 carve-outs (data centers, R&D, startups, consumer, industrial, public sector). Default 0.

Stacking exclusions per Note 39(a) + Note 2(v)(xvi) + Note 2(y)(xv)/(z)(xiii):

- IEEPA universal + country EOs (9903.01.24–.76, plus Brazil .77, India .84), full Phase 2 reciprocal block (9903.02.01–.73, plus .80/.83/.88 floors), MX/CA fentanyl (9903.01.01, .10), all 232 paths (steel, aluminum, copper, autos, MHD, wood, and their derivatives): excluded.
- China fentanyl (9903.01.20, below the .24 floor), Section 122 (9903.03), Section 301 (9903.88–.91): stack.

These exclusions are implemented via the standard `nonmetal_share = 0` mechanism in `apply_stacking_rules()` (same pattern as copper and other 232 headings). A final per-product override in `calculate_rates_for_revision()` ensures the semi rate persists through downstream 232 pipeline stages (aluminum derivative overlap at 8473.30.20/.51, April 2026 annex restructuring).

---

## Summary Table

| Revision | Effective | Ch99 | Added | Rate Chg | Suspensions | Policy Event |
|----------|-----------|------|-------|----------|-------------|--------------|
| basic | 2025-01-01 | 447 | — | — | — | Baseline (pre-Trump 2.0) |
| rev_1 | 2025-01-27 | 451 | 4 | 0 | 0 | China IEEPA fentanyl (+10%) |
| rev_2 | 2025-02-01 | 451 | 0 | 0 | 0 | (no Ch99 changes) |
| rev_3 | 2025-02-04 | 459 | 8 | 0 | 0 | CA/MX fentanyl (+25% each), China fentanyl increase (+20%) |
| rev_4 | 2025-03-04 | 475 | 16 | 0 | 1 | USMCA carve-outs, 232 derivatives (steel/aluminum), 301 suspension |
| rev_5 | 2025-03-05 | 475 | 0 | 0 | 1 | (description changes only) |
| rev_6 | 2025-03-12 | 479 | 4 | 0 | 1 | **232 Autos** (9903.94.01-04, 25%) |
| rev_7 | 2025-04-02 | 523 | 44 | 0 | 1 | **IEEPA Phase 1 reciprocal** (9903.01.25-76, country-specific rates) |
| rev_8 | 2025-04-03 | 523 | 0 | 1 | 0 | China IEEPA reciprocal: 34% → 84% |
| rev_9 | 2025-04-05 | 523 | 0 | 1 | 33 | China IEEPA reciprocal: 84% → 125%; **Phase 1 suspended** (90-day pause) |
| rev_10 | 2025-04-09 | 523 | 0 | 0 | 34 | Phase 1 suspension continues (description updates) |
| rev_11 | 2025-04-11 | 525 | 2 | 0 | 34 | 232 Auto parts (9903.94.05-06) |
| rev_12 | 2025-04-14 | 525 | 0 | 1 | 1 | China IEEPA: 125% → 34% (Geneva agreement); **9903.01.63 suspended** |
| rev_13 | 2025-04-22 | 525 | 0 | 0 | 0 | (no Ch99 changes) |
| rev_14 | 2025-05-02 | 535 | 10 | 8 | 35 | **232 rate increase** (steel/aluminum derivatives 25% → 50%) |
| rev_15 | 2025-05-14 | 535 | 0 | 0 | 35 | (Phase 1 suspension continues) |
| rev_16 | 2025-06-06 | 538 | 3 | 0 | 0 | 232 auto parts rates, IEEPA reciprocal entry (9903.96.01) |
| rev_17 | 2025-07-01 | 541 | 3 | 1 | 0 | **CA fentanyl: 25% → 35%**; copper 232 (9903.78.xx); transshipment |
| rev_18 | 2025-08-07 | 619 | 78 | 0 | 0 | **IEEPA Phase 2 reciprocal** (9903.02.01-71); Brazil EO (+40%); Phase 1 unsuspended |
| rev_19 | 2025-08-12 | 619 | 0 | 0 | 0 | (no Ch99 changes) |
| rev_20 | 2025-08-20 | 625 | 6 | 0 | 0 | **India EO** (+25%, 9903.01.84); additional country-specific entries |
| rev_21 | 2025-08-28 | 625 | 0 | 0 | 0 | (no Ch99 changes) |
| rev_22 | 2025-09-03 | 625 | 0 | 0 | 0 | (no Ch99 changes) |
| rev_23 | 2025-09-12 | 632 | 7 | 0 | 0 | **Japan floor** (9903.02.72-73, 15%); 232 auto Japan entries |
| rev_24 | 2025-09-19 | 640 | 8 | 0 | 0 | EU exemption entries (9903.02.74-77); 232 auto EU entries |
| rev_25 | 2025-09-26 | 647 | 7 | 0 | 0 | **Section 122** entries (9903.76.xx) |
| rev_26 | 2025-10-06 | 663 | 16 | 0 | 0 | MHD vehicles/buses 232 (9903.74.xx); copper 232; 232 auto additional entries |
| rev_27 | 2025-10-15 | 668 | 5 | 1 | 0 | **301 cranes** (9903.91.12-16, 100%); China fentanyl: 20% → 10% (post-Geneva) |
| rev_28 | 2025-10-22 | 668 | 0 | 0 | 0 | (no Ch99 changes) |
| rev_29 | 2025-10-31 | 669 | 1 | 0 | 0 | Phase 2 exemption entry (9903.02.78) |
| rev_30 | 2025-11-05 | 670 | 1 | 0 | 0 | Additional entry (9903.01.90) |
| rev_31 | 2025-11-12 | 670 | 0 | 0 | 0 | (no Ch99 changes) |
| rev_32 | 2025-11-15 | 680 | 10 | 0 | 0 | **S. Korea floor** (9903.02.79-80, 15%); 232 auto S. Korea entries; Section 122 |
| 2026_basic | 2026-01-01 | 691 | 11 | 0 | 1 | **Switzerland/Liechtenstein floor** (9903.02.82-91, 15%); legacy aircraft-dispute 301 code; China 34% re-suspended |

---

## Detailed Changelog

### `basic` — 2025-01-01 (Baseline)
447 Chapter 99 entries. Pre-Trump 2.0 tariff regime:
- Section 232 steel (ch72-73), aluminum (ch76): 25% since 2018/2020
- Section 301 China (Lists 1-4A, Biden accelerations): 7.5%-100%
- Section 201 safeguards (solar, washers): various rates
- No IEEPA entries

### `rev_1` — 2025-01-27: China IEEPA Fentanyl
**EO 14195** (Feb 1, 2025): IEEPA fentanyl surcharges on China/Hong Kong.
- Added: 9903.01.20 (+10% China/HK), 9903.01.21-23 (exemptions: humanitarian, informational, in-transit)

### `rev_2` — 2025-02-01
No Chapter 99 changes. Product-level updates only.

### `rev_3` — 2025-02-04: CA/MX Fentanyl
**EO 14193/14194**: IEEPA fentanyl surcharges on Canada (+25%) and Mexico (+25%).
- Added: 9903.01.01 (MX +25%), 9903.01.10 (CA +25%), 9903.01.13 (CA energy/minerals +10%)
- Added: 9903.01.24 (China/HK +20%, cumulative with rev_1's +10%)
- Exemptions: humanitarian, informational materials

### `rev_4` — 2025-03-04: USMCA Carve-outs, 232 Derivatives
- Added: 9903.01.04/14 (USMCA duty-free entries for MX/CA)
- Added: 9903.01.05/15 (potash carve-outs at +10% for MX/CA)
- Added: 9903.81.87-93 (steel derivative 232 at 25%)
- Added: 9903.85.02-09 (aluminum derivative 232 at 25%)
- Suspended: 9903.88.16 (301 List 4A provision)

### `rev_5` — 2025-03-05
Description updates only (301 suspension text reformatting).

### `rev_6` — 2025-03-12: 232 Autos
**Proclamation 10908**: Section 232 tariffs on automobiles.
- Added: 9903.94.01 (autos/light trucks 25%, effective Apr 3)
- Added: 9903.94.02-04 (exemptions: USMCA, US content, in-transit)
- *TPC validation date: 2025-03-17*

### `rev_7` — 2025-04-02: IEEPA Phase 1 Reciprocal
**EO 14257** (Liberation Day): Country-specific IEEPA reciprocal tariffs.
- Added: 9903.01.25 (universal 10% baseline)
- Added: 9903.01.26-34 (exemptions: CA, MX, in-transit, insular, humanitarian, etc.)
- Added: 9903.01.43-76 (country-specific rates, 11%-50%)
  - 9903.01.63: China +34%
  - Rates: Cameroon/DRC 11%, Chad/Eq. Guinea 13%, Nigeria 14%, Norway/Venezuela 15%, ...up to 50%

### `rev_8` — 2025-04-03: China Escalation (Round 1)
- Rate change: 9903.01.63 (China): 34% → 84%

### `rev_9` — 2025-04-05: China Escalation (Round 2) + Phase 1 Pause
- Rate change: 9903.01.63 (China): 84% → 125%
- **Suspended: 9903.01.43-76** (all Phase 1 country-specific rates except China's 9903.01.63)
- 90-day pause on non-China reciprocal tariffs; universal 10% baseline (9903.01.25) remains active
- *TPC validation date: 2025-04-17 (rev_10)*

### `rev_10` — 2025-04-09: Phase 1 Pause Continues
- Phase 1 suspension confirmed in updated descriptions (34 entries)
- No new entries or rate changes

### `rev_11` — 2025-04-11: 232 Auto Parts
- Added: 9903.94.05 (auto parts 25%, effective May 3)
- Added: 9903.94.06 (USMCA-content auto parts exempt)

### `rev_12` — 2025-04-14: Geneva Agreement (China De-escalation)
**US-China Geneva Joint Statement**: Mutual tariff reduction.
- Rate change: 9903.01.63 (China): 125% → 34%
- **Suspended: 9903.01.63** (China 34% entry now also suspended)
- Net effect: China falls back to universal 10% baseline (9903.01.25)

### `rev_13` — 2025-04-22
No Chapter 99 changes.

### `rev_14` — 2025-05-02: 232 Rate Increase
**Proclamation 10945**: Section 232 rates doubled for steel/aluminum derivatives.
- Rate changes (8 entries): 9903.81.87-93, 9903.85.02-07: 25% → 50%
- Added: 9903.81.94-99 (new steel 232 entries at 25%)
- Added: 9903.85.12-15 (new aluminum 232 entries)
- Phase 1 suspension continues (35 entries)

### `rev_15` — 2025-05-14
Phase 1 suspension continues. No new entries.

### `rev_16` — 2025-06-06: 232 Auto Parts Rates + UK Deal
- Added: 9903.94.31 (auto parts 7.5% — UK parts floor)
- Added: 9903.94.32 (auto parts 10% — UK vehicles surcharge)
- Added: 9903.96.01 (IEEPA reciprocal entry)
- UK auto deal: vehicles +7.5% surcharge, parts 10% floor (per US-UK trade framework)

### `rev_17` — 2025-07-01: CA Fentanyl Increase + Copper 232
- Rate change: 9903.01.10 (CA fentanyl): 25% → **35%**
- Added: 9903.01.16 (CA transshipment evasion +40%)
- Added: 9903.78.01-02 (copper 232 entries)
- *TPC validation date: 2025-07-17*

### `rev_18` — 2025-08-07: IEEPA Phase 2 Reciprocal
**EO 14323** (Phase 2): Country-specific reciprocal tariffs resume with individual negotiated rates.
- Added: 9903.02.01-71 (71 entries, country-specific Phase 2 rates)
  - Key rates: Brazil +10%, UK +10%, EU +15% (floor), India +25%, Switzerland +39%, China +40% (via 9903.01.77)
  - Floor countries (base < 15% → 15%): EU (9903.02.20), Japan (9903.02.30), S. Korea (9903.02.56), and others at 15%
  - High-rate countries: Laos/Myanmar +40%, Syria +41%, Iraq +35%, Serbia +35%
- Added: 9903.01.77-83 (Brazil EO at +40%, per EO 14323)
- **Unsuspended: Phase 1 entries** (9903.01.43-76 descriptions updated, suspension removed)
- Net: Phase 1 + Phase 2 stack for most countries; China's Phase 1 (9903.01.63) remains suspended
- *TPC validation date: 2025-10-17*

### `rev_19` — 2025-08-12
No Chapter 99 changes.

### `rev_20` — 2025-08-20: India EO
- Added: 9903.01.84 (India +25%, per country-specific EO)
- Added: 9903.01.85-89 (India exemptions and additional entries)
- India total: Phase 1 (suspended) + Phase 2 (+25%, 9903.02.26) + EO (+25%, 9903.01.84) = +50%

### `rev_21-22` — 2025-08-28 to 2025-09-03
No Chapter 99 changes.

### `rev_23` — 2025-09-12: Japan Floor + 232 Auto Deal
**Japan trade framework**: Floor structure replaces surcharge.
- Added: 9903.02.72 (Japan passthrough, base >= 15%)
- Added: 9903.02.73 (Japan 15% floor, base < 15%)
- Added: 9903.94.40-43 (232 auto Japan entries: vehicles 15% floor, parts 15% floor)
- Added: 9903.96.02 (IEEPA reciprocal entry)

### `rev_24` — 2025-09-19: EU Floor Entries + 232 Auto Deal
- Added: 9903.02.74-77 (EU exemption/passthrough entries)
- Added: 9903.94.50-53 (232 auto EU entries: vehicles 15% floor, parts 15% floor)

### `rev_25` — 2025-09-26: Section 122 Entries
- Added: 9903.76.01-04 (Section 122 entries, 10%-25%)
- Added: 9903.76.20-22 (Section 122 entries, 10%-15%)

### `rev_26` — 2025-10-06: MHD Vehicles/Buses 232, Copper 232, More Autos
- Added: 9903.74.01-11 (MHD vehicles/buses and copper Section 232 entries)
- Added: 9903.94.07 (auto 232), 9903.94.33 (auto 10%)
- Added: 9903.94.44-45, 9903.94.54-55 (232 auto floor entries)

### `rev_27` — 2025-10-15: 301 Cranes + China Fentanyl Reduction
- Added: 9903.91.12 (intermodal chassis 100%), 9903.91.14 (ship-to-shore cranes 100%)
- Added: 9903.91.13/15/16 (crane exemptions)
- Rate change: 9903.01.24 (China/HK fentanyl): 20% → **10%** (post-Geneva reduction)

### `rev_28` — 2025-10-22
No Chapter 99 changes.

### `rev_29` — 2025-10-31
- Added: 9903.02.78 (Phase 2 exemption entry)

### `rev_30` — 2025-11-05
- Added: 9903.01.90 (additional IEEPA entry)

### `rev_31` — 2025-11-12
No Chapter 99 changes.

### `rev_32` — 2025-11-15: S. Korea Floor + 232 Auto Deal
**S. Korea trade framework**: Floor structure.
- Added: 9903.02.79 (S. Korea passthrough, base >= 15%)
- Added: 9903.02.80 (S. Korea 15% floor, base < 15%)
- Added: 9903.02.81 (general exemption entry)
- Added: 9903.76.23 (Section 122 entry)
- Added: 9903.94.60-65 (232 auto S. Korea entries: vehicles 15% floor, parts 15% floor)
- *TPC validation date: 2025-11-17*

### `2026_basic` — 2026-01-01: Switzerland/Liechtenstein Floor
**EO 14346** (per 90 FR 59281): US-Switzerland-Liechtenstein trade framework.
- Added: 9903.02.82-83 (Switzerland passthrough + 15% floor)
- Added: 9903.02.84-86 (Switzerland exemptions: PTAAP, aircraft, pharma)
- Added: 9903.02.87-88 (Liechtenstein passthrough + 15% floor)
- Added: 9903.02.89-91 (Liechtenstein exemptions)
- Added: 9903.89.01 (Nicaragua Section 301, U.S. note 29, 90 FR 60850: 0% in 2026, 10% from 2027-01-01, 15% from 2028-01-01)
- Suspended: 9903.01.63 (China +34%, re-confirmed suspended)

### `2026_rev_1` — 2026-01-16: Semiconductor Tariffs
**Semiconductor tariffs (US Note 39)**: New subchapter for semiconductor articles.
- Added: 9903.79.01 (semiconductor articles, 25%)
- Added: 9903.79.02-09 (exemptions: transit, USMCA, country-specific)
- 19 description changes

### `2026_rev_2` — 2026-01-30
No Chapter 99 changes. +153 product line additions.

### `2026_rev_3` — 2026-02-12: Argentina Beef Quota
- Added: 9903.54.01 (Argentina beef quota, no rate change)
- 6 description changes
- Phase 1 entries grew from 85 to 90 (5 unsuspensions)

### `2026_rev_4` — 2026-02-25: Section 122 Phase 3
**Section 122 Phase 3** (US Note 2 subdivision (aa)): 10% blanket on all countries.
- Added: 9903.03.01 (10% blanket on all countries)
- Added: 9903.03.02-11 (exemptions: transit, IEEPA exempt, civil aircraft, 232, CA/MX, CAFTA-DR, donations, informational materials)
- 14 description changes

---

## Key Policy Milestones

| Date | Event | Revisions |
|------|-------|-----------|
| 2025-01-27 | China IEEPA fentanyl (+10%) | rev_1 |
| 2025-02-04 | CA/MX fentanyl (+25% each) | rev_3 |
| 2025-03-04 | USMCA carve-outs, 232 derivatives | rev_4 |
| 2025-03-12 | 232 Autos (25%) | rev_6 |
| 2025-04-02 | **Liberation Day**: IEEPA Phase 1 reciprocal (10%-50%) | rev_7 |
| 2025-04-05 | Phase 1 suspended (90-day pause); China escalated to 125% | rev_9 |
| 2025-04-14 | **Geneva Agreement**: China de-escalated to 10% baseline | rev_12 |
| 2025-05-02 | 232 derivatives doubled (25% → 50%) | rev_14 |
| 2025-07-01 | CA fentanyl increased to 35% | rev_17 |
| 2025-08-07 | **Phase 2 reciprocal** (country-specific, 71 entries) | rev_18 |
| 2025-08-20 | India EO (+25%) | rev_20 |
| 2025-09-12 | Japan floor (15%) + 232 auto deal | rev_23 |
| 2025-09-19 | EU floor entries + 232 auto deal | rev_24 |
| 2025-10-06 | MHD vehicles/buses 232 + copper 232 | rev_26 |
| 2025-10-15 | 301 cranes (100%); China fentanyl reduced to 10% | rev_27 |
| 2025-11-15 | S. Korea floor (15%) | rev_32 |
| 2026-01-01 | Switzerland/Liechtenstein floor (15%) | 2026_basic |
| 2026-01-16 | Semiconductor tariffs (25%; 9903.79) | 2026_rev_1 |
| 2026-02-12 | Argentina beef quota | 2026_rev_3 |
| 2026-02-25 | **Section 122 Phase 3** (10% blanket; 9903.03) | 2026_rev_4 |

## Authority Count Evolution

| Revision | 232 | 301 | IEEPA | 201 | Other | Total |
|----------|-----|-----|-------|-----|-------|-------|
| basic | 220 | 103 | 2 | 20 | 102 | 447 |
| rev_7 | 236 | 103 | 2 | 20 | 162 | 523 |
| rev_14 | 248 | 103 | 2 | 20 | 162 | 535 |
| rev_18 | 250 | 103 | 3 | 20 | 243 | 619 |
| rev_32 | 270 | 108 | 4 | 20 | 278 | 680 |
| 2026_basic | 270 | 109 | 4 | 20 | 288 | 691 |
| 2026_rev_1 | 270 | 109 | 4 | 20 | 297 | 700 |
| 2026_rev_4 | 270 | 109 | 4 | 20 | 309 | 712 |

---

## Notes

1. **Phase 1 suspension (rev_9-17)**: All country-specific Phase 1 entries (9903.01.43-76) were suspended during the 90-day pause. The universal 10% baseline (9903.01.25) remained active throughout.

2. **China IEEPA trajectory**: +10% (rev_1) → +34% (rev_7) → +84% (rev_8) → +125% (rev_9) → +34% (rev_12, Geneva) → suspended/10% baseline (rev_12+). Note: 9903.01.77 is the Brazil EO entry (+40%, EO 14323), not a China entry. China's Phase 1 entry (9903.01.63) remains suspended post-Geneva; China is subject to the universal 10% baseline (9903.01.25) plus any Phase 2 rates in the 9903.02.xx range.

3. **Floor country pattern**: EU (rev_18/24), Japan (rev_23), S. Korea (rev_32), Switzerland/Liechtenstein (2026_basic). Each gets passthrough (base >= 15%) + floor (base < 15% → 15%) + exemption entries.

4. **"Other" authority**: The `classify_authority()` function classifies IEEPA Phase 1 (9903.01.xx) and Phase 2 (9903.02.xx) entries as "other" rather than "ieepa_reciprocal". The IEEPA reciprocal count reflects only 9903.90/93/95/96 entries, not the full IEEPA range. The extraction pipeline (`05_parse_policy_params.R`) correctly handles the full ranges.

5. **TPC date gaps**: rev_18 (effective 2025-08-07) is validated against TPC date 2025-10-17 — a 2+ month gap. Policy changes between these dates (revisions 19-27) may cause discrepancies. See `config/revision_dates.csv` for the full date mapping. The `tpc_policy_revision` column maps each validation row to the correct policy snapshot (e.g., rev_10 validates against rev_7's rates).

6. **Bug fixes (2026-03-13)**: Three high-priority fixes applied to the stacking and rate-assignment logic:
   - **Fentanyl stacking on 232 products**: `apply_stacking_rules()` and `compute_net_authority_contributions()` in `helpers.R` were incorrectly scaling fentanyl by `nonmetal_share` for non-China 232 products (zeroing fentanyl on full-metal items). Initially fixed (2026-03-13) to stack fentanyl in full matching the China path, then revised (2026-03-27) to scale non-China fentanyl by `nonmetal_share` — following the same content-based split as IEEPA reciprocal. China fentanyl continues to stack in full.
   - **Country alias codes**: Myanmar (5560→5460), Macau (5850→5660), Cote d'Ivoire (7230→7480) were mapped to wrong Census codes in `05_parse_policy_params.R`.
   - **232 light-truck gate**: `06_calculate_rates.R` used `autos_light` instead of `autos_light_trucks` in its heading gates, causing light-truck prefixes to bypass the Ch99-activation check.

7. **Additional fixes (2026-03-13)**:
   - **Country applicability fail-closed**: `check_country_applies()` now returns `FALSE` for unknown/NA `country_type` values, preventing unmatched Ch99 descriptions from applying to all countries.
   - **Empty revision early return**: Removed the `nrow(rates) == 0` early return in `calculate_rates_for_revision()`. Blanket-authority steps (IEEPA, 232, 301, S122) now populate rows even when the footnote seed is empty.
   - **Section 301 scope**: Excluded `rate_301` from non-China branches in `apply_stacking_rules()` so stacking matches the decomposition.
   - **Auto deal vs blanket 232**: `extract_section232_rates()` no longer falls back to `max(deal_rate)` as a global auto tariff when only country-specific deal entries exist. Non-deal countries correctly stay at zero.
   - **All-pairs denominator**: Daily aggregates now report both `*_exposed` (sparse panel) and `*_all_pairs` (full Cartesian product) means. Reporting default is `*_all_pairs`.
   - **Revision date automation**: `01_scrape_revision_dates.R` rewritten to use the USITC REST API (`releaseList`) for discovering new revisions. Includes Chapter 99 PDF change detection via SHA-256 hash comparison.
   - **Assumption #12 renumbered**: The former TPC additive stacking assumption was replaced. Assumption 12 now covers Section 122 / Section 232 mutual exclusion on metal products. The TPC additive stacking methodology is referenced in Assumption 1 (`tpc_additive` mode) and in code comments in `helpers.R`.
