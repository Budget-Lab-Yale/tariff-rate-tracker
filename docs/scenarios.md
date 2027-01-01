# Scenarios, alternatives, and counterfactuals

The config overlay model is the sole scenario mechanism. "Baseline = the empty
scenario."

## The model

Every non-baseline series is a folder:

```
config/scenarios/<name>/
  meta.yaml      kind + description + publish flag + optional extends parent
  overlay.yaml   the config DIFF vs config/policy_params.yaml
```

At load time, `load_policy_params(scenario = name)` (or `TARIFF_SCENARIO=<name>`)
deep-merges the overlay onto the baseline config (`.deep_merge_lists()` in
`src/model/policy_params.R`: maps merge field-by-field, everything else replaces
wholesale; `key: ~` deletes a baseline key). The rest of the pipeline runs
unchanged on the merged params, so every downstream column — stacking, daily
series, ETR exports — recomputes consistently.

Overlay keys are validated recursively before merging. Unknown top-level or
nested keys stop with their full path, so a spelling error cannot silently turn
a scenario into the baseline. Scenario-only keys and optional baseline fields
are explicitly registered in `policy_params.R`.

One scenario may reuse another scenario's policy facts with `extends` in
`meta.yaml`. Parent overlays resolve first and the child overlay is then applied.
For example, `new_301` extends `forced_labor`; its empty overlay is ready for only
the facts that eventually distinguish it. Missing parents and inheritance cycles
fail loud.

The registry (`src/model/scenario_registry.R`) reads the folders:

- `list_scenarios()` — names, kinds, descriptions
- `resolve_alternatives_selector('all' | 'alternatives' | 'counterfactuals' | 'a,b,c')`
- `build_scenario_alt_specs(names)` — alt-runner specs whose `pp_override` is
  exactly the pp a `TARIFF_SCENARIO=<name>` build would see

## Kinds

| kind | meaning | how it runs |
|---|---|---|
| `alternative` | methodology/calibration variant (USMCA share modes, `metal_flat`, `dutyfree_nonzero`, `subdivision_r_mid`) | `--alternatives` on the main build → `alt_runner()` → `output/scenarios/<name>/` |
| `counterfactual` | policy what-if (`no_301`, `no_232`, `no_ieepa`, `no_ieepa_recip`, `no_s122`, `no_s338`, `pre_2025`) | same runner |
| `scenario` | full named series (`forced_labor`, `new_301`, the three `ec301_*`) | main build under `TARIFF_SCENARIO=<name>` / `TARIFF_SERIES=<name>` — persisted snapshots, quality reports |
| `baseline` | `actual` — documentation stub | never run |

## Running alternatives

```bash
Rscript src/pipeline/00_build_timeseries.R --alternatives all
Rscript src/pipeline/00_build_timeseries.R --alternatives no_301,metal_flat
Rscript src/pipeline/00_build_timeseries.R --alternatives counterfactuals --alternatives-only
```

Unknown names fail loud. Each variant is a full per-revision recalc (counterfactuals
are not cheap column patches anymore — consistency over speed), dispatched
through `alt_runner()` with one fresh subprocess per variant when
`--parallel --alt-workers N` is set.

## Counterfactuals: remove an authority before calculation

A counterfactual overlay sets one key:

```yaml
# config/scenarios/no_301/overlay.yaml
disabled_authorities: [section_301, section_301_nicaragua, section_301_brazil]
```

Supported names are section_232, section_301, section_301_content_split,
section_301_nicaragua, section_301_brazil, section_338, ieepa_reciprocal, ieepa_fentanyl, section_122,
and other. The shared revision builder calls `apply_counterfactual_inputs()`
after parsing the source data and before building authority specs or
calculating rates. It removes the disabled authority's Chapter 99 rows, any
authority-specific extracted inputs, and config-only authority blocks
(section_338, section_301_brazil, the §232 annex/heading programs), then runs
the normal calculator. Cross-authority effects, exemptions, floors, stacking,
totals, and contribution shares are therefore recalculated for the
counterfactual world rather than edited after the fact.

Unknown names fail loud. A direct calculator call with a counterfactual config
also fails unless this input step has run, preventing accidental use of the old
late-column-edit behavior. The key is absent in baseline, so baseline inputs are
unchanged.

`no_301` removes ALL §301 instruments: the legacy China columns, the Nicaragua
duty (10% from 2027-01-01, also in `rate_301`) and the 2026-07-22 Brazil baseline authority (which would otherwise leak in from its
turn-on date).

Baseline authorities that turn on mid-series must be listed explicitly in any
"pre-2025 only" style counterfactual. `pre_2025` disables `section_338` (the
2026-08-22 Canada +50% duty), `section_301_brazil` (the 2026-07-22 Brazil
25% duty, FR 2026-14542), `section_301_nicaragua` and
`section_301_forced_labor` (2026-07-24) alongside IEEPA/§122; without those lines the duties
would leak into the counterfactual from their turn-on dates. Any future
baseline authority added to `policy_params.yaml` must be added to `pre_2025`'s
`disabled_authorities` too.

## Proposed Section 301 excess-capacity duties (`ec301_*`)

Three scenarios switch on the duties USTR proposed on 2026-11-25 against 14
economies, from an assumed start date of 2027-04-01, together with the proposed
Brazil change (finished aircraft pay a flat 10%):

- `ec301_proposed`: each economy at the rate its notice states first.
- `ec301_no_deals`: every economy at its higher, no-deal rate.
- `ec301_all_deals`: every economy at its lower, deal rate.

The rate table and the rules sit in `config/policy_params.yaml` under
`section_301_excess_capacity`, switched off. An overlay sets `enabled: true`,
picks `deal` or `no_deal` for each economy under `outcome`, and switches on
`section_301_brazil.modification_2026_11`. The baseline `boundary_overrides`
list includes 2027-04-01, so every series, `actual` included, has a snapshot
starting that date (in `actual` its rates equal the interval before). The duty
is the `rate_s301ec` column. It exists only in these scenarios: `actual` has no
such column in its snapshots, daily files or quality report. Build all four
series with `config/build/s301ec.yaml` and check the result with
`scripts/verify_s301ec_snapshot.R`.

## Authoring a new scenario

1. `mkdir config/scenarios/<name>` and write `meta.yaml` (pick the kind) +
   `overlay.yaml` containing ONLY the diff vs baseline.
2. Empty overlay == baseline unless `meta.yaml` declares `extends: <parent>`.
   Unknown config keys fail loud. Add a deliberate schema entry and calculator
   hook for a genuinely new key rather than patching outputs.
3. `Rscript tests/test_scenario_registry.R` — registry validation is part of
   the suite.
4. For a publishable full series, set `kind: scenario` and build with
   `TARIFF_SCENARIO=<name>`; for sensitivity/counterfactual daily series, use
   `--alternatives <name>`.

Baseline and all scenarios use the same `build_revision_snapshot()` unit. A
small committed HTS fixture checks the saved baseline and no-§232 outputs.
