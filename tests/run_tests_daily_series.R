# =============================================================================
# Tests: Daily Series Infrastructure
# =============================================================================
#
# Validates horizon, expiry, decomposition, and schema behavior.
# Uses base R stopifnot() assertions — no external test framework required.
#
# Usage:
#   Rscript tests/run_tests_daily_series.R                  # Fixture-based tests only (CI-safe)
#   Rscript tests/run_tests_daily_series.R --with-artifacts # Also run artifact-dependent integration tests
#
# The default run uses only in-memory fixtures and does not require built
# artifacts (rate_timeseries.rds, snapshots, etc.). Pass --with-artifacts to
# include heavier integration tests that load full build outputs.
#
# =============================================================================

library(tidyverse)
library(here)
source(here('src', 'core', 'helpers.R'))
source(here('src', 'pipeline', '09_daily_series.R'))

# Plank 4c: the §232 annex regime is SPEC-ONLY (no config fallback in the calc),
# so annex-era integration tests must build a spec and pass it. This mirrors the
# calculator's signature and lazily sources the adapter so the suite stays
# self-contained. (Pre-annex tests still call the calc directly.)
.specs_for_calc <- function(products, ch99_data, s232_rates, pp,
                            countries, revision_id, effective_date,
                            ieepa_rates = NULL, usmca = NULL, fentanyl_rates = NULL) {
  if (!exists('build_authority_specs', mode = 'function')) {
    source(here('src', 'model', 'authority_spec.R'))
    source(here('src', 'model', 'authority_adapter.R'))
  }
  build_authority_specs(products, ch99_data, ieepa_rates, usmca,
                        countries, revision_id, effective_date,
                        s232_rates = s232_rates, fentanyl_rates = fentanyl_rates,
                        policy_params = pp)
}

.derivative_specs <- function(steel_rate = 0, aluminum_rate = 0,
                              steel_enabled = FALSE, aluminum_enabled = FALSE) {
  list(section_232 = list(programs = list(
    list(id = 'steel_derivatives', rate = list(default = steel_rate),
         active = list(enabled = steel_enabled)),
    list(id = 'aluminum_derivatives', rate = list(default = aluminum_rate),
         active = list(enabled = aluminum_enabled))
  )))
}

run_artifact_tests <- '--with-artifacts' %in% commandArgs(trailingOnly = TRUE)

pass_count <- 0
fail_count <- 0
skip_count <- 0

skip_test <- function(reason) {
  cond <- structure(class = c('skip', 'condition'), list(message = reason))
  stop(cond)
}

run_test <- function(name, expr) {
  tryCatch({
    force(expr)
    message('  PASS: ', name)
    pass_count <<- pass_count + 1
  }, skip = function(e) {
    message('  SKIP: ', name, ' — ', conditionMessage(e))
    skip_count <<- skip_count + 1
  }, error = function(e) {
    message('  FAIL: ', name, ' — ', conditionMessage(e))
    fail_count <<- fail_count + 1
  })
}


# =============================================================================
# Test fixtures
# =============================================================================

# Minimal synthetic timeseries: 2 products, 2 countries, 2 revisions
make_test_ts <- function(horizon_end = as.Date('2026-12-31')) {
  expand_grid(
    hts10 = c('7208100000', '8703230000'),
    country = c('5700', '4280'),
    revision = c('rev_a', 'rev_b')
  ) %>%
    mutate(
      base_rate = 0.05,
      statutory_base_rate = 0.05,
      rate_232 = if_else(hts10 == '7208100000', 0.50, 0),
      rate_301 = if_else(country == '5700' & hts10 == '8703230000', 0.25, 0),
      rate_ieepa_recip = case_when(
        country == '5700' ~ 0.34,
        country == '4280' ~ 0.15,
        TRUE ~ 0.10
      ),
      rate_ieepa_fent = 0,
      rate_s122 = 0.10,
      rate_section_201 = if_else(hts10 == '8703230000', 0.02, 0),
      rate_other = 0,
      metal_share = if_else(hts10 == '7208100000', 1.0, 0),
      usmca_eligible = FALSE,
      effective_date = if_else(revision == 'rev_a',
                               as.Date('2026-01-01'), as.Date('2026-06-01')),
      valid_from = effective_date,
      valid_until = if_else(revision == 'rev_a',
                            as.Date('2026-05-31'), horizon_end)
    ) %>%
    apply_stacking_rules()
}

make_test_policy_params <- function() {
  list(
    CTY_CHINA = '5700',
    SECTION_122 = list(
      effective_date = as.Date('2026-02-24'),
      expiry_date = as.Date('2026-07-23'),
      finalized = FALSE
    ),
    SWISS_FRAMEWORK = list(
      effective_date = as.Date('2025-11-14'),
      expiry_date = as.Date('2026-03-31'),
      finalized = FALSE,
      countries = c('4419', '4411')
    ),
    SERIES_HORIZON_END = as.Date('2026-12-31')
  )
}

# Minted s122 timeline (2026-06-25). S122 moved from daily-zeroing to minting
# (mirror of pharma): the build mints a bnd_2026-07-24 revision with s122 recomputed
# to 0, so the expiry reaches the published snapshot panel — not just the daily CSV
# (the old daily-only handling never reached the panel; that was the bug). This
# fixture models that minted timeline so the daily-series tests exercise the real
# path: rev_b ends at the expiry (last live day 2026-07-23, s122 active), then
# bnd_2026-07-24 carries s122 = 0 to the horizon.
make_minted_s122_ts <- function(horizon_end = as.Date('2026-12-31')) {
  base <- make_test_ts(horizon_end) %>% dplyr::filter(revision == 'rev_b')
  pre  <- base %>% mutate(valid_until = as.Date('2026-07-23'))
  post <- base %>%
    mutate(revision = 'bnd_2026-07-24', rate_s122 = 0,
           effective_date = as.Date('2026-07-24'),
           valid_from = as.Date('2026-07-24'), valid_until = horizon_end) %>%
    apply_stacking_rules()
  bind_rows(pre, post)
}

make_minted_swiss_ts <- function(horizon_end = as.Date('2026-12-31')) {
  common <- tibble(
    hts10 = '7208100000', country = '4419', base_rate = 0,
    statutory_base_rate = 0, rate_232 = 0, rate_301 = 0,
    rate_ieepa_fent = 0, rate_s122 = 0, rate_section_201 = 0, rate_other = 0,
    swiss_underlying_rate_ieepa_recip = 0.31,
    swiss_framework_floor_rate = 0.15,
    swiss_framework_effective_date = as.Date('2025-11-14'),
    swiss_framework_expiry_date = as.Date('2026-03-31'),
    metal_share = 0, usmca_eligible = FALSE
  )
  pre <- common %>%
    mutate(revision = 'swiss_floor', rate_ieepa_recip = 0.15,
           effective_date = as.Date('2025-11-14'),
           valid_from = as.Date('2025-11-14'), valid_until = as.Date('2026-03-31')) %>%
    apply_stacking_rules()
  post <- common %>%
    mutate(revision = 'bnd_2026-04-01', rate_ieepa_recip = 0.31,
           effective_date = as.Date('2026-04-01'),
           valid_from = as.Date('2026-04-01'), valid_until = horizon_end) %>%
    apply_stacking_rules()
  bind_rows(pre, post)
}


# =============================================================================
# Test 1: Final revision gets valid_until = horizon, not Sys.Date()
# =============================================================================

message('\n--- Test 1: Horizon end date ---')

run_test('final valid_until equals horizon', {
  ts <- make_test_ts(horizon_end = as.Date('2026-12-31'))
  final <- ts %>% filter(revision == 'rev_b') %>% pull(valid_until) %>% unique()
  stopifnot(final == as.Date('2026-12-31'))
})

run_test('series_horizon parsed from YAML', {
  pp <- load_policy_params()
  stopifnot(!is.null(pp$SERIES_HORIZON_END))
  stopifnot(pp$SERIES_HORIZON_END == as.Date('2026-12-31'))
})


# =============================================================================
# Test 1b: Series-window gate (pre-2025 expansion rails, Phase 0)
# =============================================================================

message('\n--- Test 1b: Series window ---')

run_test('shipped config resolves SERIES_HORIZON_START = 2025-01-01', {
  pp <- load_policy_params()
  stopifnot(!is.null(pp$SERIES_HORIZON_START))
  stopifnot(pp$SERIES_HORIZON_START == as.Date('2025-01-01'))
})

# Synthetic CSV with one pre-window row; written once, shared by the window
# tests, unlinked at the end of Test 1b.
.window_fixture_csv <- local({
  path <- tempfile(fileext = '.csv')
  writeLines(c(
    'revision,effective_date,policy_effective_date,policy_event',
    '2016_basic,2016-01-01,NA,Backfill fixture row',
    'basic,2025-01-01,NA,Baseline',
    'rev_1,2025-01-27,2025-02-04,Fixture'
  ), path)
  path
})

run_test('window start excludes pre-window revisions, keeps the rest ordered', {
  dates <- load_revision_dates(.window_fixture_csv,
                               window_start = as.Date('2025-01-01'))
  stopifnot(!'2016_basic' %in% dates$revision)
  stopifnot(identical(dates$revision, c('basic', 'rev_1')))
  stopifnot(min(dates$effective_date) >= as.Date('2025-01-01'))
})

run_test('apply_window = FALSE returns the raw grid', {
  dates <- load_revision_dates(.window_fixture_csv, apply_window = FALSE)
  stopifnot('2016_basic' %in% dates$revision)
  stopifnot(nrow(dates) == 3)
})

run_test('window filters on post-swap policy dates', {
  # rev_1 swaps to 2025-02-04; a window at 2025-02-01 must keep it and drop basic.
  dates <- load_revision_dates(.window_fixture_csv, use_policy_dates = TRUE,
                               window_start = as.Date('2025-02-01'))
  stopifnot(identical(dates$revision, 'rev_1'))
})

run_test('window excluding every revision fails loud', {
  err <- tryCatch({
    load_revision_dates(.window_fixture_csv,
                        window_start = as.Date('2030-01-01'))
    NULL
  }, error = function(e) conditionMessage(e))
  stopifnot(!is.null(err))
  stopifnot(grepl('no revisions remain', err))
})

run_test('shipped window yields exactly the in-window rows of the raw grid', {
  # Until the pre-2025 backfill landed (Phase 2a) the shipped window filtered
  # NOTHING, so this asserted windowed == raw outright. The CSV now carries the
  # 110 historical revision rows, so the invariant is restated in the form that
  # survives the backfill and still catches window drift: the current era's grid
  # is the raw grid restricted to [start_date, end_date], with nothing dropped,
  # reordered, or altered inside the window.
  windowed <- load_revision_dates()
  raw <- load_revision_dates(apply_window = FALSE)
  pp <- load_policy_params()
  expected <- raw %>%
    dplyr::filter(effective_date >= pp$SERIES_HORIZON_START,
                  effective_date <= pp$SERIES_HORIZON_END)
  # Diagnosable pieces first, so a failure reads as "rows changed" vs
  # "attribute drift" (identical() also compares tibble attributes).
  stopifnot(identical(dim(windowed), dim(expected)))
  stopifnot(identical(names(windowed), names(expected)))
  stopifnot(identical(as.data.frame(windowed), as.data.frame(expected)))
  stopifnot(identical(windowed, expected))
  # And the published product's shape, pinned against a literal 2025-01-01
  # rather than the config: adding a historical era must never move it. Not a
  # row count — every ingest adds rows, and a pinned count broke on the first.
  current_era <- raw %>% dplyr::filter(effective_date >= as.Date('2025-01-01'))
  stopifnot(nrow(windowed) == nrow(current_era))
  stopifnot(min(windowed$effective_date) == as.Date('2025-01-01'))
  stopifnot(!any(windowed$effective_date < as.Date('2025-01-01')))
})

run_test('window END gate excludes post-window revisions (era tiling)', {
  # The pre-2025 era's failure mode if the window were start-only: reading the
  # backfilled CSV through a 2016..2024 window must NOT return the 2025-26 rows.
  dates <- load_revision_dates(.window_fixture_csv,
                               window_start = as.Date('2016-01-01'),
                               window_end = as.Date('2024-12-31'))
  stopifnot(identical(dates$revision, '2016_basic'))

  # Both edges open => the whole fixture.
  both <- load_revision_dates(.window_fixture_csv, apply_window = FALSE)
  stopifnot(nrow(both) == 3)

  # An end-only window keeps everything at or before the edge.
  end_only <- load_revision_dates(.window_fixture_csv,
                                  window_start = as.Date('1900-01-01'),
                                  window_end = as.Date('2025-01-01'))
  stopifnot(identical(end_only$revision, c('2016_basic', 'basic')))

  # A window that excludes everything still fails loud from the end side.
  err <- tryCatch({
    load_revision_dates(.window_fixture_csv,
                        window_start = as.Date('1900-01-01'),
                        window_end = as.Date('1901-01-01'))
    NULL
  }, error = function(e) conditionMessage(e))
  stopifnot(!is.null(err), grepl('no revisions remain', err))
})

run_test('series_window_end reads the shipped end_date and honors extends', {
  stopifnot(series_window_end() == as.Date('2026-12-31'))
  old_env <- Sys.getenv('TARIFF_POLICY_PARAMS', unset = NA)
  y <- tempfile(fileext = '.yaml')
  tryCatch({
    # A derived era baseline that names its parent must resolve to ITS OWN
    # window on both edges — the bug this guards is a bare read_yaml() seeing
    # only the child and returning NULL (no bound at all).
    writeLines(c(paste0("extends: '", here('config', 'policy_params.yaml'), "'"),
                 'series_horizon:',
                 "  start_date: '2016-01-01'",
                 "  end_date: '2024-12-31'"), y)
    Sys.setenv(TARIFF_POLICY_PARAMS = y)
    stopifnot(series_window_start() == as.Date('2016-01-01'))
    stopifnot(series_window_end() == as.Date('2024-12-31'))
    # and the inherited body is really there
    pp <- load_policy_params()
    stopifnot(length(pp$EU27_CODES) == 27)
    stopifnot(!'extends' %in% names(pp))
  }, finally = {
    if (is.na(old_env)) Sys.unsetenv('TARIFF_POLICY_PARAMS') else
      Sys.setenv(TARIFF_POLICY_PARAMS = old_env)
    unlink(y)
  })
})

run_test('a derived baseline may not invent top-level keys', {
  old_env <- Sys.getenv('TARIFF_POLICY_PARAMS', unset = NA)
  y <- tempfile(fileext = '.yaml')
  tryCatch({
    writeLines(c(paste0("extends: '", here('config', 'policy_params.yaml'), "'"),
                 'series_horizen:',           # deliberate typo
                 "  start_date: '2016-01-01'"), y)
    Sys.setenv(TARIFF_POLICY_PARAMS = y)
    err <- tryCatch({ load_policy_params(); NULL },
                    error = function(e) conditionMessage(e))
    stopifnot(!is.null(err), grepl('series_horizen', err))
  }, finally = {
    if (is.na(old_env)) Sys.unsetenv('TARIFF_POLICY_PARAMS') else
      Sys.setenv(TARIFF_POLICY_PARAMS = old_env)
    unlink(y)
  })
})

run_test('assert_within_series_window names post-window offenders', {
  rd <- tibble(revision = c('2024_rev_1', 'basic', 'bnd_2024-12-31'),
               effective_date = as.Date(c('2024-01-01', '2025-01-01', '2024-12-31')))
  # in-window ids pass on both edges
  stopifnot(isTRUE(assert_within_series_window(rd, c('2024_rev_1', 'bnd_2024-12-31'),
                                               as.Date('2016-01-01'),
                                               as.Date('2024-12-31'))))
  err <- tryCatch({
    assert_within_series_window(rd, rd$revision, as.Date('2016-01-01'),
                                as.Date('2024-12-31'))
    NULL
  }, error = function(e) conditionMessage(e))
  stopifnot(!is.null(err), grepl('basic', err))
  stopifnot(grepl('series_horizon.end_date', err, fixed = TRUE))
})

run_test('series_window_start honors TARIFF_POLICY_PARAMS and the no-key case', {
  # on.exit() cannot restore from inside run_test's promise evaluation —
  # restore via finally so a failing assertion can't poison later tests'
  # TARIFF_POLICY_PARAMS resolution.
  old_env <- Sys.getenv('TARIFF_POLICY_PARAMS', unset = NA)
  y1 <- tempfile(fileext = '.yaml'); y2 <- tempfile(fileext = '.yaml')
  tryCatch({
    # Env-pointed config with a start_date wins
    writeLines(c('series_horizon:', "  start_date: '2016-01-01'"), y1)
    Sys.setenv(TARIFF_POLICY_PARAMS = y1)
    stopifnot(series_window_start() == as.Date('2016-01-01'))

    # Config without the key => NULL (no bound)
    writeLines("series_horizon:\n  end_date: '2026-12-31'", y2)
    Sys.setenv(TARIFF_POLICY_PARAMS = y2)
    stopifnot(is.null(series_window_start()))

    # Env pointing at a missing file fails CLOSED (rails must not switch
    # themselves off on a typo'd path)
    Sys.setenv(TARIFF_POLICY_PARAMS = tempfile(fileext = '.yaml'))
    err <- tryCatch({ series_window_start(); NULL },
                    error = function(e) conditionMessage(e))
    stopifnot(!is.null(err), grepl('missing file', err))
  }, finally = {
    if (is.na(old_env)) Sys.unsetenv('TARIFF_POLICY_PARAMS') else
      Sys.setenv(TARIFF_POLICY_PARAMS = old_env)
    unlink(c(y1, y2))
  })
})

run_test('assert_within_series_window names pre-window offenders', {
  rd <- tibble(revision = c('2016_basic', 'basic'),
               effective_date = as.Date(c('2016-01-01', '2025-01-01')))
  # NULL window => no-op
  stopifnot(isTRUE(assert_within_series_window(rd, rd$revision, NULL)))
  # in-window ids pass
  stopifnot(isTRUE(assert_within_series_window(rd, 'basic', as.Date('2025-01-01'))))
  err <- tryCatch({
    assert_within_series_window(rd, rd$revision, as.Date('2025-01-01'))
    NULL
  }, error = function(e) conditionMessage(e))
  stopifnot(!is.null(err))
  stopifnot(grepl('2016_basic', err))
  stopifnot(grepl('series_horizon.start_date', err, fixed = TRUE))
})

unlink(.window_fixture_csv)


# =============================================================================
# Test 2: get_rates_at_date() returns non-empty for future dates
# =============================================================================

message('\n--- Test 2: Future date queries ---')

run_test('get_rates_at_date returns data for 2026-12-15', {
  ts <- make_test_ts()
  result <- get_rates_at_date(ts, '2026-12-15')
  stopifnot(nrow(result) > 0)
})

run_test('get_rates_at_date returns data for mid-2026', {
  ts <- make_test_ts()
  result <- get_rates_at_date(ts, '2026-06-15')
  stopifnot(nrow(result) > 0)
  # Should be from rev_b
  stopifnot(all(result$revision == 'rev_b'))
})


# =============================================================================
# Test 3: Section 122 expiry — now realized by the upstream MINT interval
# =============================================================================
# (2026-06-25) S122 moved from daily-zeroing to minting; the daily series drops
# s122 by reading the bnd_2026-07-24 interval, exactly as the real build does.

message('\n--- Test 3: Section 122 expiry (via mint interval) ---')

run_test('s122 active before expiry, zero after (from the mint interval)', {
  ts <- make_minted_s122_ts()
  pp <- make_test_policy_params()
  before <- get_rates_at_date(ts, '2026-07-20', policy_params = pp)
  stopifnot(any(before$rate_s122 > 0))
  after <- get_rates_at_date(ts, '2026-07-24', policy_params = pp)
  stopifnot(all(after$rate_s122 == 0))
  stopifnot(all(after$revision == 'bnd_2026-07-24'))   # drop comes from the mint, not zeroing
})

run_test('total_additional lower after the s122 mint drop', {
  ts <- make_minted_s122_ts()
  pp <- make_test_policy_params()
  before <- get_rates_at_date(ts, '2026-07-20', policy_params = pp)
  after  <- get_rates_at_date(ts, '2026-07-24', policy_params = pp)
  non_232 <- before %>% filter(rate_232 == 0)
  non_232_after <- after %>% filter(rate_232 == 0)
  if (nrow(non_232) > 0 && any(non_232$rate_s122 > 0)) {
    stopifnot(all(non_232_after$total_additional < non_232$total_additional |
                  non_232$rate_s122 == 0))
  }
})

run_test('daily zeroing path no longer silently drops s122 (must come from a mint)', {
  # An UN-minted interval spanning the expiry: the daily path must NOT zero s122
  # anymore — that daily-only handling never reached the snapshot panel (the bug).
  ts <- make_test_ts()   # rev_b spans the expiry, no mint
  pp <- make_test_policy_params()
  after <- get_rates_at_date(ts, '2026-07-24', policy_params = pp)
  stopifnot(all(after$rate_s122 == 0.10))
})


# =============================================================================
# Test 4: Authority decomposition sums to total_additional
# =============================================================================

message('\n--- Test 4: Authority decomposition reconciliation ---')

run_test('net authorities sum to total_additional', {
  ts <- make_test_ts()
  net <- compute_net_authority_contributions(ts, cty_china = '5700')
  decomp_sum <- net$net_232 + net$net_ieepa + net$net_fentanyl +
    net$net_301 + net$net_s122 + net$net_section_201 + net$net_other
  residual <- abs(decomp_sum - net$total_additional)
  max_residual <- max(residual)
  stopifnot(max_residual < 1e-10)
})

# =============================================================================
# Test 5: rate_section_201 preserved by enforce_rate_schema()
# =============================================================================

message('\n--- Test 5: Schema enforcement ---')

run_test('rate_section_201 in RATE_SCHEMA', {
  stopifnot('rate_section_201' %in% RATE_SCHEMA)
})

run_test('enforce_rate_schema preserves rate_section_201', {
  df <- tibble(
    hts10 = '1234567890', country = '5700',
    base_rate = 0.05, rate_section_201 = 0.10,
    rate_232 = 0, rate_301 = 0, rate_ieepa_recip = 0, rate_ieepa_fent = 0,
    rate_s122 = 0, rate_other = 0,
    total_additional = 0.10, total_rate = 0.15,
    metal_share = 1.0, usmca_eligible = FALSE,
    revision = 'test', effective_date = as.Date('2026-01-01')
  )
  result <- enforce_rate_schema(df)
  stopifnot('rate_section_201' %in% names(result))
  stopifnot(result$rate_section_201 == 0.10)
})

run_test('enforce_rate_schema fills missing rate_section_201 with 0', {
  df <- tibble(
    hts10 = '1234567890', country = '5700',
    base_rate = 0.05,
    rate_232 = 0, rate_301 = 0, rate_ieepa_recip = 0, rate_ieepa_fent = 0,
    rate_s122 = 0, rate_other = 0,
    total_additional = 0, total_rate = 0.05,
    metal_share = 1.0, usmca_eligible = FALSE,
    revision = 'test', effective_date = as.Date('2026-01-01')
  )
  result <- enforce_rate_schema(df)
  stopifnot('rate_section_201' %in% names(result))
  stopifnot(result$rate_section_201 == 0)
})


# =============================================================================
# Test 6: Calendar-owned expiries
# =============================================================================

message('\n--- Test 6: Calendar-owned expiries ---')

run_test('s122 active on exact expiry date', {
  ts <- make_test_ts()
  pp <- make_test_policy_params()
  # On the expiry date itself (2026-07-23), s122 should still be active
  on_expiry <- get_rates_at_date(ts, '2026-07-23', policy_params = pp)
  non_232 <- on_expiry %>% filter(rate_232 == 0)
  stopifnot(any(non_232$rate_s122 > 0))
})

run_test('s122 zero on first day after expiry (from mint boundary)', {
  ts <- make_minted_s122_ts()
  pp <- make_test_policy_params()
  after_expiry <- get_rates_at_date(ts, '2026-07-24', policy_params = pp)
  stopifnot(all(after_expiry$rate_s122 == 0))
})

run_test('swiss framework active on exact expiry date', {
  ts <- make_minted_swiss_ts()
  pp <- make_test_policy_params()
  on_expiry <- get_rates_at_date(ts, '2026-03-31', policy_params = pp)
  stopifnot(nrow(on_expiry) == 1, on_expiry$rate_ieepa_recip == 0.15)
})

run_test('swiss underlying surcharge resumes from minted first-dead-day snapshot', {
  ts <- make_minted_swiss_ts()
  pp <- make_test_policy_params()
  after <- get_rates_at_date(ts, '2026-04-01', policy_params = pp)
  stopifnot(nrow(after) == 1, after$revision == 'bnd_2026-04-01')
  stopifnot(after$rate_ieepa_recip == 0.31, after$total_additional == 0.31)
  stopifnot(after$rate_ieepa_recip == after$swiss_underlying_rate_ieepa_recip)
})

run_test('daily and point paths do not expose post-calculation expiry editors', {
  stopifnot(!exists('collect_expiry_adjustments', mode = 'function'))
  stopifnot(!exists('apply_expiry_zeroing', mode = 'function'))
  stopifnot(!exists('apply_post_interval_adjustments_point', mode = 'function'))
})


# =============================================================================
# Test 7: product-country-day expansion paths
# =============================================================================

message('\n--- Test 7: product-country-day expansion paths ---')

run_test('export_daily_slice requires filter or full_export', {
  ts <- make_test_ts()
  err <- tryCatch({
    export_daily_slice(ts, c('2026-06-01', '2026-06-30'))
    FALSE
  }, error = function(e) TRUE)
  stopifnot(err)
})

run_test('export_daily_slice returns data for filtered query', {
  ts <- make_test_ts()
  pp <- make_test_policy_params()
  result <- export_daily_slice(ts, c('2026-06-01', '2026-06-30'),
                                countries = '5700', policy_params = pp)
  stopifnot(nrow(result) > 0)
  stopifnot(all(result$country == '5700'))
  stopifnot(all(result$date >= as.Date('2026-06-01')))
  stopifnot(all(result$date <= as.Date('2026-06-30')))
})

run_test('export_daily_slice reflects the s122 mint drop', {
  ts <- make_minted_s122_ts()
  pp <- make_test_policy_params()
  result <- export_daily_slice(ts, c('2026-07-20', '2026-07-27'),
                                countries = '4280', policy_params = pp)
  before_expiry <- result %>% filter(date <= as.Date('2026-07-23'))
  after_expiry <- result %>% filter(date > as.Date('2026-07-23'))
  if (nrow(before_expiry) > 0) stopifnot(any(before_expiry$rate_s122 > 0))
  if (nrow(after_expiry) > 0) stopifnot(all(after_expiry$rate_s122 == 0))
})

run_test('expand_to_daily applies the same expiry logic as export_daily_slice', {
  ts <- make_test_ts()
  pp <- make_test_policy_params()
  expanded <- expand_to_daily(
    ts,
    c('2026-07-20', '2026-07-27'),
    countries = '4280',
    products = c('7208100000', '8703230000'),
    policy_params = pp
  ) %>%
    arrange(date, hts10, country)
  exported <- export_daily_slice(
    ts,
    c('2026-07-20', '2026-07-27'),
    countries = '4280',
    products = c('7208100000', '8703230000'),
    policy_params = pp
  ) %>%
    arrange(date, hts10, country)
  stopifnot(nrow(expanded) == nrow(exported))
  stopifnot(identical(expanded, exported))
})


# =============================================================================
# Test 8: Narrow date_range does not crash build_daily_aggregates
# =============================================================================

message('\n--- Test 8: Narrow date_range inputs ---')

run_test('date_range excluding all revisions returns empty daily output', {
  ts <- make_test_ts()
  # All revisions span 2026-01-01 to 2026-12-31; pick a range before that
  result <- build_daily_aggregates(ts, date_range = c(as.Date('2025-01-01'), as.Date('2025-06-01')))
  stopifnot(nrow(result$daily_overall) == 0)
  stopifnot(nrow(result$daily_by_country) == 0)
  stopifnot(nrow(result$daily_by_authority) == 0)
})

run_test('date_range overlapping only first revision clips correctly', {
  ts <- make_test_ts()
  # rev_a: 2026-01-01 to 2026-05-31, rev_b: 2026-06-01 to 2026-12-31
  # Request only February — should only get rev_a dates
  result <- build_daily_aggregates(ts, date_range = c(as.Date('2026-02-01'), as.Date('2026-02-28')))
  stopifnot(nrow(result$daily_overall) == 28)
  stopifnot(all(result$daily_overall$date >= as.Date('2026-02-01')))
  stopifnot(all(result$daily_overall$date <= as.Date('2026-02-28')))
  stopifnot(all(result$daily_overall$revision == 'rev_a'))
})

run_test('date_range after all revisions returns empty', {
  ts <- make_test_ts(horizon_end = as.Date('2026-06-30'))
  result <- build_daily_aggregates(ts, date_range = c(as.Date('2027-01-01'), as.Date('2027-12-31')))
  stopifnot(nrow(result$daily_overall) == 0)
})


# =============================================================================
# Test 10: Country alias validity
# =============================================================================

message('\n--- Test 10: Country alias validity ---')

source(here('src', 'pipeline', '05_parse_policy_params.R'))

run_test('all hardcoded alias codes exist in census_codes.csv', {
  census <- read_csv(here('resources', 'census_codes.csv'),
                     col_types = cols(.default = col_character()))
  valid_codes <- census$Code

  lookup <- build_country_lookup(here('resources', 'census_codes.csv'))

  # The lookup includes official names (from CSV) plus hardcoded aliases.
  # We only need to validate that every CODE in the lookup is in the CSV.
  alias_codes <- unique(unname(lookup))
  missing <- alias_codes[!alias_codes %in% valid_codes]
  if (length(missing) > 0) {
    stop('Alias codes not found in census_codes.csv: ', paste(missing, collapse = ', '))
  }
  stopifnot(length(missing) == 0)
})

run_test('Myanmar maps to Census code 5460', {
  lookup <- build_country_lookup(here('resources', 'census_codes.csv'))
  stopifnot(lookup[['myanmar']] == '5460')
  stopifnot(lookup[['burma']] == '5460')
})

run_test('Macau maps to Census code 5660', {
  lookup <- build_country_lookup(here('resources', 'census_codes.csv'))
  stopifnot(lookup[['macau']] == '5660')
  stopifnot(lookup[['macao']] == '5660')
})

run_test("Cote d'Ivoire maps to Census code 7480", {
  lookup <- build_country_lookup(here('resources', 'census_codes.csv'))
  stopifnot(lookup[["cote d'ivoire"]] == '7480')
  stopifnot(lookup[['ivory coast']] == '7480')
})


# =============================================================================
# Test 11: Section 232 heading gate key alignment
# =============================================================================

message('\n--- Test 11: 232 heading gate alignment ---')

run_test('all policy_params heading names have matching gates', {
  pp <- load_policy_params()
  s232_headings <- pp$section_232_headings
  if (is.null(s232_headings)) {
    message('    (skipped — no section_232_headings in policy_params)')
    return(invisible())
  }

  # Reproduce the heading_gates keys from 06_calculate_rates.R /
  # compute_heading_gates (authority_adapter.R). pharmaceuticals is a
  # register-then-activate dormant heading program (Plank 4a) — it has a gate
  # and must be listed here so this mirror stays in sync with the spec adapter.
  # polysilicon is the same shape: announced before its headings appeared in any
  # HTS archive, so it registers on every snapshot and activates from the
  # config's effective_date (2026-12-04).
  heading_gates <- c('autos_passenger', 'autos_light_trucks', 'auto_parts',
                     'copper', 'softwood', 'wood_furniture', 'kitchen_cabinets',
                     'mhd_vehicles', 'mhd_parts', 'buses', 'semiconductors',
                     'pharmaceuticals', 'polysilicon')

  config_names <- names(s232_headings)
  missing_gates <- config_names[!config_names %in% heading_gates]
  if (length(missing_gates) > 0) {
    stop('Config heading names with no gate entry: ', paste(missing_gates, collapse = ', '),
         '. These will bypass the Ch99 activation check.')
  }
  stopifnot(length(missing_gates) == 0)
})

run_test('autos_light_trucks key exists in heading_gates (not autos_light)', {
  # Verify the gate list contains the correct key
  heading_gates <- c('autos_passenger', 'autos_light_trucks', 'auto_parts',
                     'copper', 'softwood', 'wood_furniture', 'kitchen_cabinets',
                     'mhd_vehicles', 'mhd_parts', 'buses', 'semiconductors')
  stopifnot('autos_light_trucks' %in% heading_gates)
  stopifnot(!'autos_light' %in% heading_gates)
})

run_test('NULL gate lookup bypasses check (regression guard)', {
  # Simulate the gate-check logic from 06_calculate_rates.R lines 843-846
  # A NULL gate_val should NOT skip the heading — it means "no gate, always apply"
  # But a missing key for a real heading IS a bug. This test documents the behavior.
  heading_gates <- list(autos_passenger = TRUE, autos_light_trucks = FALSE)

  # Existing key with FALSE -> should skip
  gate_val <- heading_gates[['autos_light_trucks']]
  should_skip <- !is.null(gate_val) && !gate_val
  stopifnot(should_skip == TRUE)

  # Missing key -> NULL -> should NOT skip (gate is open)
  gate_val_missing <- heading_gates[['nonexistent_key']]
  should_skip_missing <- !is.null(gate_val_missing) && !gate_val_missing
  stopifnot(should_skip_missing == FALSE)
})


# =============================================================================
# Test 12: Country applicability fail-closed
# =============================================================================

message('\n--- Test 12: Country applicability fail-closed ---')

source(here('src', 'pipeline', '06_calculate_rates.R'))

run_test('unknown country_type does not apply', {
  result <- check_country_applies('5700', 'unknown', c(), c())
  stopifnot(result == FALSE)
})

run_test('NA country_type does not apply', {
  result <- check_country_applies('5700', NA_character_, c(), c())
  stopifnot(result == FALSE)
})

run_test('all country_type still applies', {
  result <- check_country_applies('5700', 'all', c(), c())
  stopifnot(result == TRUE)
})

run_test('specific country_type applies to listed country', {
  result <- check_country_applies('5700', 'specific', c('CN', '5700'), c())
  stopifnot(result == TRUE)
})

run_test('specific country_type does not apply to unlisted country', {
  result <- check_country_applies('4280', 'specific', c('CN'), c())
  stopifnot(result == FALSE)
})

run_test('all_except excludes exempt countries', {
  result_exempt <- check_country_applies('1220', 'all_except', c(), c('CA', '1220'))
  result_other <- check_country_applies('5700', 'all_except', c(), c('CA', '1220'))
  stopifnot(result_exempt == FALSE)
  stopifnot(result_other == TRUE)
})

run_test('no unknown country_type in current ch99 data', {
  ch99_path <- here('data', 'processed', 'chapter99_rates.rds')
  if (!file.exists(ch99_path)) {
    skip_test('ch99 data not found')
  }
  ch99 <- readRDS(ch99_path)
  n_unknown <- sum(ch99$country_type == 'unknown', na.rm = TRUE)
  if (n_unknown > 0) {
    stop(n_unknown, ' Ch99 entries have unknown country_type — parser needs updating')
  }
  stopifnot(n_unknown == 0)
})


# =============================================================================
# Test 13: Section 301 scope consistency
# =============================================================================

message('\n--- Test 13: Section 301 scope consistency ---')

run_test('stacking treats rate_301 as additive; scope is enforced upstream', {
  # Phase 2e: rate_301 is ADDITIVE in the stacker with no country check.
  # 301 country scope is enforced UPSTREAM in the calculator, not here — so a
  # non-China row carrying rate_301 > 0 stacks it at full rate. This is what
  # makes the proven "301 -> Vietnam" re-scope possible. With rate_232 = 0 the
  # content_split authorities (recip, s122) also apply at full rate.
  ts_301 <- tibble(
    hts10 = '8703230000', country = '4280',  # Germany, not China
    base_rate = 0.05, statutory_base_rate = 0.05,
    rate_232 = 0, rate_301 = 0.25, rate_ieepa_recip = 0.15,
    rate_ieepa_fent = 0, rate_s122 = 0.10, rate_section_201 = 0,
    rate_other = 0, metal_share = 0, usmca_eligible = FALSE,
    total_additional = 0, total_rate = 0
  )
  stacked <- apply_stacking_rules(ts_301)
  # recip + 301 + s122 = 0.15 + 0.25 + 0.10 = 0.50 (301 included, not excluded)
  stopifnot(abs(stacked$total_additional - 0.50) < 1e-10)
})

run_test('stacking includes rate_301 for China', {
  ts_301_cn <- tibble(
    hts10 = '8703230000', country = '5700',  # China
    base_rate = 0.05, statutory_base_rate = 0.05,
    rate_232 = 0, rate_301 = 0.25, rate_ieepa_recip = 0.34,
    rate_ieepa_fent = 0.10, rate_s122 = 0.10, rate_section_201 = 0,
    rate_other = 0, metal_share = 0, usmca_eligible = FALSE,
    total_additional = 0, total_rate = 0
  )
  stacked <- apply_stacking_rules(ts_301_cn)
  # China: recip + fent + 301 + s122 = 0.34 + 0.10 + 0.25 + 0.10 = 0.79
  stopifnot(abs(stacked$total_additional - 0.79) < 1e-10)
})

run_test('decomposition matches stacking for non-China with rate_301', {
  ts_301 <- tibble(
    hts10 = '8703230000', country = '4280',
    base_rate = 0.05, statutory_base_rate = 0.05,
    rate_232 = 0, rate_301 = 0.25, rate_ieepa_recip = 0.15,
    rate_ieepa_fent = 0, rate_s122 = 0.10, rate_section_201 = 0,
    rate_other = 0, metal_share = 0, usmca_eligible = FALSE,
    total_additional = 0, total_rate = 0
  ) %>% apply_stacking_rules()

  net <- compute_net_authority_contributions(ts_301)
  decomp_sum <- net$net_232 + net$net_ieepa + net$net_fentanyl +
    net$net_301 + net$net_s122 + net$net_section_201 + net$net_other
  residual <- abs(decomp_sum - net$total_additional)
  stopifnot(max(residual) < 1e-10)
})

# =============================================================================
# Artifact-dependent integration tests (opt-in with --with-artifacts)
# =============================================================================

if (!run_artifact_tests) {
  message('\n--- Skipping artifact-dependent tests (pass --with-artifacts to include) ---')
} else {
  message('\n--- Running artifact-dependent integration tests ---')
}

if (run_artifact_tests) run_test('no non-China rate_301 in current timeseries', {
  ts_path <- here('data', 'timeseries', 'rate_timeseries.rds')
  if (!file.exists(ts_path)) {
    skip_test('timeseries not found')
  }
  ts <- readRDS(ts_path)
  non_china <- ts %>% filter(country != '5700' & rate_301 > 0)
  if (nrow(non_china) > 0) {
    stop(nrow(non_china), ' non-China rows with rate_301 > 0 — needs investigation')
  }
  stopifnot(nrow(non_china) == 0)
})


# =============================================================================
# Test 14: All-pairs denominator in daily aggregates
# =============================================================================

message('\n--- Test 14: All-pairs denominator ---')

run_test('all-pairs mean is lower than exposed-pairs mean for sparse panel', {
  # Create a sparse panel: 3 products x 2 countries = 6 possible pairs, but only 4 present
  ts_sparse <- tibble(
    hts10 = c('0101000000', '0101000000', '0102000000', '0102000000',
              '0103000000', '0103000000'),
    country = c('5700', '4280', '5700', '4280', '5700', '4280'),
    revision = 'rev_a',
    base_rate = 0.05, statutory_base_rate = 0.05,
    rate_232 = 0, rate_301 = 0, rate_ieepa_recip = 0.10,
    rate_ieepa_fent = 0, rate_s122 = 0, rate_section_201 = 0,
    rate_other = 0, metal_share = 0, usmca_eligible = FALSE,
    total_additional = 0.10, total_rate = 0.15,
    effective_date = as.Date('2025-04-01'),
    valid_from = as.Date('2025-04-01'), valid_until = as.Date('2025-04-02')
  )
  # Remove one row to make it sparse (5 of 6 pairs)
  ts_sparse <- ts_sparse[-6, ]

  daily <- build_daily_aggregates(ts_sparse,
    date_range = c(as.Date('2025-04-01'), as.Date('2025-04-01')))

  ov <- daily$daily_overall
  stopifnot('mean_additional_exposed' %in% names(ov))
  stopifnot('mean_additional_all_pairs' %in% names(ov))
  stopifnot('n_pairs' %in% names(ov))
  stopifnot('n_all_pairs' %in% names(ov))

  # Exposed mean = sum(0.10 * 5) / 5 = 0.10
  # All-pairs mean = sum(0.10 * 5) / 6 = 0.0833...
  stopifnot(abs(ov$mean_additional_exposed[1] - 0.10) < 1e-10)
  stopifnot(ov$n_pairs[1] == 5)
  stopifnot(ov$n_all_pairs[1] == 6)  # 3 products x 2 countries
  stopifnot(ov$mean_additional_all_pairs[1] < ov$mean_additional_exposed[1])
})

run_test('all-pairs equals exposed when panel is complete', {
  # Complete panel: 2 products x 2 countries = 4 pairs, all present
  ts_full <- tibble(
    hts10 = c('0101000000', '0101000000', '0102000000', '0102000000'),
    country = c('5700', '4280', '5700', '4280'),
    revision = 'rev_a',
    base_rate = 0.05, statutory_base_rate = 0.05,
    rate_232 = 0, rate_301 = 0, rate_ieepa_recip = 0.10,
    rate_ieepa_fent = 0, rate_s122 = 0, rate_section_201 = 0,
    rate_other = 0, metal_share = 0, usmca_eligible = FALSE,
    total_additional = 0.10, total_rate = 0.15,
    effective_date = as.Date('2025-04-01'),
    valid_from = as.Date('2025-04-01'), valid_until = as.Date('2025-04-02')
  )
  daily <- build_daily_aggregates(ts_full,
    date_range = c(as.Date('2025-04-01'), as.Date('2025-04-01')))

  ov <- daily$daily_overall
  stopifnot(ov$n_pairs[1] == ov$n_all_pairs[1])
  stopifnot(abs(ov$mean_additional_exposed[1] - ov$mean_additional_all_pairs[1]) < 1e-10)
})

run_test('by-country all-pairs uses revision product count as denominator', {
  # 3 products x 2 countries, but country 4280 only has 2 of 3 products
  ts_sparse <- tibble(
    hts10 = c('0101000000', '0101000000', '0102000000', '0102000000', '0103000000'),
    country = c('5700', '4280', '5700', '4280', '5700'),
    revision = 'rev_a',
    base_rate = 0.05, statutory_base_rate = 0.05,
    rate_232 = 0, rate_301 = 0, rate_ieepa_recip = 0.10,
    rate_ieepa_fent = 0, rate_s122 = 0, rate_section_201 = 0,
    rate_other = 0, metal_share = 0, usmca_eligible = FALSE,
    total_additional = 0.10, total_rate = 0.15,
    effective_date = as.Date('2025-04-01'),
    valid_from = as.Date('2025-04-01'), valid_until = as.Date('2025-04-02')
  )
  daily <- build_daily_aggregates(ts_sparse,
    date_range = c(as.Date('2025-04-01'), as.Date('2025-04-01')))

  cty <- daily$daily_by_country
  cty_4280 <- cty %>% filter(country == '4280')
  # Country 4280 has 2 rows, exposed mean = 0.10
  # All-pairs: 2 * 0.10 / 3 = 0.0667 (denominator = 3 total products in revision)
  stopifnot(abs(cty_4280$mean_additional_exposed[1] - 0.10) < 1e-10)
  stopifnot(abs(cty_4280$mean_additional_all_pairs[1] - 0.2 / 3) < 1e-10)
  stopifnot(cty_4280$n_products_total[1] == 3)
})


# =============================================================================
# Test 15: Auto deal vs blanket rate separation (232)
# =============================================================================

message('\n--- Test 15: Auto deal vs blanket 232 separation ---')

run_test('deal-only auto entries produce auto_rate = 0', {
  # Simulate ch99 data with only country-specific auto deal entries (no blanket)
  ch99_deal_only <- tibble(
    ch99_code = c('9903.94.05', '9903.94.06'),
    rate = c(0.15, 0.075),
    country_type = c('specific', 'specific'),
    countries = list('GB', 'GB'),
    description = c('passenger vehicles', 'automobile parts'),
    general_raw = c('15%', '+7.5%'),
    authority = 'section_232',
    exempt_countries = list(character(0), character(0))
  )
  s232 <- extract_section232_rates(ch99_deal_only)
  # Blanket auto_rate should be 0 — no 'all' or 'all_except' entries
  stopifnot(s232$auto_rate == 0)
  # But deals exist
  stopifnot(s232$auto_has_deals == TRUE)
})

run_test('blanket auto entry produces auto_rate > 0', {
  ch99_blanket <- tibble(
    ch99_code = '9903.94.01',
    rate = 0.25,
    country_type = 'all',
    countries = list('all'),
    description = 'passenger vehicles',
    general_raw = '25%',
    authority = 'section_232',
    exempt_countries = list(character(0))
  )
  s232 <- extract_section232_rates(ch99_blanket)
  stopifnot(s232$auto_rate == 0.25)
  stopifnot(s232$auto_has_deals == FALSE)
})

run_test('deal-only auto does not set auto_rate for non-deal countries', {
  # With auto_rate = 0 and auto_has_deals = TRUE, heading gates open
  # but per-country rate = 0 for non-deal countries
  s232_mock <- list(
    auto_rate = 0,
    auto_has_deals = TRUE,
    auto_exempt = character(0)
  )
  # Gate should be open
  gate <- s232_mock$auto_rate > 0 || s232_mock$auto_has_deals
  stopifnot(gate == TRUE)
  # But non-deal country rate = 0
  non_deal_rate <- if_else(FALSE, 0, s232_mock$auto_rate)  # not exempt, but rate = 0
  stopifnot(non_deal_rate == 0)
})


# =============================================================================
# Test 16: Policy-date vs HTS-date propagation
# =============================================================================

message('\n--- Test 16: Policy-date propagation ---')

make_mode_test_products <- function() {
  tibble(
    hts10 = '1234567890',
    base_rate = 0.05,
    n_ch99_refs = 0L,
    ch99_refs = list(character(0))
  )
}

make_mode_test_ch99 <- function() {
  tibble(
    ch99_code = c('9903.03.01', '9903.80.01'),
    rate = c(0.10, 0.25),
    country_type = c('all', 'all'),
    countries = list('all', 'all'),
    exempt_countries = list(character(0), character(0)),
    description = c('Section 122 test entry', 'Steel article test entry'),
    general_raw = c('10%', '25%')
  )
}

make_mode_test_ieepa <- function() {
  ieepa <- tibble(
    ch99_code = '9903.02.09',
    rate = 0.50,
    rate_type = 'surcharge',
    phase = 'phase2_aug7',
    terminated = FALSE,
    country_name = 'China',
    census_code = '5700'
  )
  attr(ieepa, 'universal_baseline') <- 0.10
  ieepa
}

run_test('calculator zeroes IEEPA on 2026-02-20 while Section 122 remains HTS-dated', {
  products <- make_mode_test_products()
  ch99_data <- make_mode_test_ch99()
  ieepa_rates <- make_mode_test_ieepa()
  s232_rates <- extract_section232_rates(ch99_data)

  pp_policy <- load_policy_params(use_policy_dates = TRUE)
  pp_hts <- load_policy_params(use_policy_dates = FALSE)

  # Plank 7: the calc is spec-only. The policy-vs-HTS divergence this test checks IS the
  # IEEPA invalidation date, which flows pp$IEEPA_INVALIDATION_DATE -> ieepa_until ->
  # specs[['ieepa_reciprocal']]$active$until. A DISTINCT spec must be built per half;
  # reusing one spec would erase the divergence and make the test vacuous.
  specs_policy <- .specs_for_calc(products, ch99_data, s232_rates, pp_policy,
                                  countries = '5700', revision_id = '2026_rev_4',
                                  effective_date = as.Date('2026-02-20'),
                                  ieepa_rates = ieepa_rates)
  specs_hts <- .specs_for_calc(products, ch99_data, s232_rates, pp_hts,
                               countries = '5700', revision_id = '2026_rev_4',
                               effective_date = as.Date('2026-02-20'),
                               ieepa_rates = ieepa_rates)

  rates_policy <- calculate_rates_for_revision(
    products = products,
    ch99_data = ch99_data,
    usmca = NULL,
    countries = '5700',
    revision_id = '2026_rev_4',
    effective_date = as.Date('2026-02-20'),
    policy_params = pp_policy,
    specs = specs_policy
  )

  rates_hts <- calculate_rates_for_revision(
    products = products,
    ch99_data = ch99_data,
    usmca = NULL,
    countries = '5700',
    revision_id = '2026_rev_4',
    effective_date = as.Date('2026-02-20'),
    policy_params = pp_hts,
    specs = specs_hts
  )

  stopifnot(all(rates_policy$rate_ieepa_recip == 0))
  stopifnot(all(rates_policy$rate_s122 == 0))

  stopifnot(any(rates_hts$rate_ieepa_recip > 0))
  stopifnot(all(rates_hts$rate_s122 == 0))
})

run_test('policy-date mode applies the change-record re-dating (2026-06-05)', {
  pp_policy <- load_policy_params(use_policy_dates = TRUE)
  pp_hts <- load_policy_params(use_policy_dates = FALSE)
  rev_policy <- load_revision_dates(use_policy_dates = TRUE)
  rev_hts <- load_revision_dates(use_policy_dates = FALSE)

  stopifnot(pp_policy$IEEPA_INVALIDATION_DATE == as.Date('2026-02-20'))
  stopifnot(pp_hts$IEEPA_INVALIDATION_DATE == as.Date('2026-02-24'))
  stopifnot(pp_policy$SECTION_122$effective_date == as.Date('2026-02-24'))
  stopifnot(pp_hts$SECTION_122$effective_date == as.Date('2026-02-24'))
  stopifnot(
    rev_policy$effective_date[rev_policy$revision == '2026_rev_4'] ==
      as.Date('2026-02-24')
  )
  stopifnot(
    rev_hts$effective_date[rev_hts$revision == '2026_rev_4'] ==
      as.Date('2026-02-24')
  )

  # Spot-check headline corrections from the 2026-06-05 re-dating
  # (policy dates from data/hts_change_record/ + cited proclamations):
  # 232 50% entered at rev_14 (Jun 4); rev_16 is the Jul-1 staged update
  # (the pre-redating override mis-assigned Jun 4 to rev_16); Geneva at
  # rev_12 (May 14); CA/MX fentanyl at rev_3 (Mar 4, after the Feb pause).
  stopifnot(
    rev_policy$effective_date[rev_policy$revision == 'rev_14'] ==
      as.Date('2025-06-04')
  )
  stopifnot(
    rev_policy$effective_date[rev_policy$revision == 'rev_16'] ==
      as.Date('2025-07-01')
  )
  stopifnot(
    rev_policy$effective_date[rev_policy$revision == 'rev_12'] ==
      as.Date('2025-05-14')
  )
  stopifnot(
    rev_policy$effective_date[rev_policy$revision == 'rev_3'] ==
      as.Date('2025-03-04')
  )
  stopifnot(
    rev_hts$effective_date[rev_hts$revision == 'rev_16'] ==
      as.Date('2025-06-06')
  )

  # 2026_rev_8 is excluded from the series (editorial-only; would invert
  # ordering against the retro-dated 2026_rev_9 = May 1)
  stopifnot(!'2026_rev_8' %in% rev_policy$revision)
  stopifnot(
    rev_policy$effective_date[rev_policy$revision == '2026_rev_9'] ==
      as.Date('2026-05-01')
  )

  # Policy dates must remain strictly monotonic across the series
  stopifnot(!is.unsorted(rev_policy$effective_date, strictly = TRUE))
})


# =============================================================================
# Test 17: Run-mode consistency on built artifacts
# =============================================================================

message('\n--- Test 17: Run-mode consistency ---')

snapshot_signature <- function(df) {
  tibble(
    rows = nrow(df),
    n_products = n_distinct(df$hts10),
    n_countries = n_distinct(df$country),
    sum_total_rate = round(sum(df$total_rate), 8),
    sum_total_additional = round(sum(df$total_additional), 8),
    n_s122_positive = sum(df$rate_s122 > 0, na.rm = TRUE),
    n_ieepa_positive = sum(df$rate_ieepa_recip > 0, na.rm = TRUE)
  )
}

if (run_artifact_tests) run_test('snapshot_rev_16 matches point query on effective date', {
  ts_path <- here('data', 'timeseries', 'rate_timeseries.rds')
  snap_path <- here('data', 'timeseries', 'snapshot_rev_16.rds')
  if (!file.exists(ts_path) || !file.exists(snap_path)) {
    skip_test('timeseries or snapshot_rev_16 missing')
  }

  ts <- readRDS(ts_path)
  snap <- readRDS(snap_path)
  pp <- load_policy_params()
  # rev_16's policy effective date is 2025-07-01 (Jul-1 staged update)
  # after the 2026-06-05 re-dating; Jun 4 now falls in rev_14's window.
  point <- get_rates_at_date(ts, as.Date('2025-07-01'), policy_params = pp)

  stopifnot(unique(point$revision) == 'rev_16')
  stopifnot(identical(snapshot_signature(point), snapshot_signature(snap)))
})

if (run_artifact_tests) run_test('snapshot_2026_rev_4 matches point query on effective date', {
  ts_path <- here('data', 'timeseries', 'rate_timeseries.rds')
  snap_path <- here('data', 'timeseries', 'snapshot_2026_rev_4.rds')
  if (!file.exists(ts_path) || !file.exists(snap_path)) {
    skip_test('timeseries or snapshot_2026_rev_4 missing')
  }

  ts <- readRDS(ts_path)
  snap <- readRDS(snap_path)
  pp <- load_policy_params()
  point <- get_rates_at_date(ts, as.Date('2026-02-20'), policy_params = pp)

  stopifnot(unique(point$revision) == '2026_rev_4')
  stopifnot(identical(snapshot_signature(point), snapshot_signature(snap)))
})

if (run_artifact_tests) run_test('daily_overall matches direct aggregation on timing-sensitive dates', {
  ts_path <- here('data', 'timeseries', 'rate_timeseries.rds')
  daily_path <- here('output', 'daily', 'daily_overall.csv')
  if (!file.exists(ts_path) || !file.exists(daily_path)) {
    skip_test('timeseries or daily_overall.csv missing')
  }

  ts <- readRDS(ts_path)
  daily <- read_csv(daily_path, show_col_types = FALSE)
  pp <- load_policy_params()

  for (d in as.Date(c('2026-02-24', '2026-07-24'))) {
    built_row <- daily %>% filter(date == d)
    stopifnot(nrow(built_row) == 1)

    point <- get_rates_at_date(ts, d, policy_params = pp)
    n_products <- n_distinct(point$hts10)
    n_countries <- n_distinct(point$country)
    n_all_pairs <- n_products * n_countries

    direct_mean_additional_all <- sum(point$total_additional) / n_all_pairs
    direct_mean_total_all <- sum(point$total_rate) / n_all_pairs

    stopifnot(abs(built_row$mean_additional_all_pairs - direct_mean_additional_all) < 1e-10)
    stopifnot(abs(built_row$mean_total_all_pairs - direct_mean_total_all) < 1e-10)
    stopifnot(built_row$n_products == n_products)
    stopifnot(built_row$n_countries == n_countries)
  }
})

if (run_artifact_tests) run_test('daily_by_country matches direct aggregation for China on timing-sensitive dates', {
  ts_path <- here('data', 'timeseries', 'rate_timeseries.rds')
  daily_path <- here('output', 'daily', 'daily_by_country.csv')
  if (!file.exists(ts_path) || !file.exists(daily_path)) {
    skip_test('timeseries or daily_by_country.csv missing')
  }

  ts <- readRDS(ts_path)
  daily <- read_csv(daily_path, show_col_types = FALSE)
  pp <- load_policy_params()

  for (d in as.Date(c('2026-02-24', '2026-07-24'))) {
    built_row <- daily %>% filter(date == d, country == '5700')
    stopifnot(nrow(built_row) == 1)

    point <- get_rates_at_date(ts, d, policy_params = pp) %>%
      filter(country == '5700')
    n_products_total <- n_distinct(get_rates_at_date(ts, d, policy_params = pp)$hts10)

    direct_mean_additional_all <- sum(point$total_additional) / n_products_total
    direct_mean_total_all <- sum(point$total_rate) / n_products_total

    stopifnot(abs(built_row$mean_additional_all_pairs - direct_mean_additional_all) < 1e-10)
    stopifnot(abs(built_row$mean_total_all_pairs - direct_mean_total_all) < 1e-10)
    stopifnot(built_row$n_products_total == n_products_total)
    stopifnot(built_row$n_products_present == nrow(point))
  }
})


# =============================================================================
# BEA metal derivative fixes (2026-04-06)
# =============================================================================

message('\n--- BEA metal derivative fixes ---')

run_test('copper heading products get non-zero copper_share from BEA', {
  # Copper heading products (ch74) that are NOT derivatives.
  # Use codes present in resources/metal_content_shares_bea_hs10.csv.
  copper_hts10 <- c('7403110000', '7403120000')
  deriv_hts10 <- c('9401790010')  # a derivative, not copper
  all_hts10 <- c(copper_hts10, deriv_hts10)

  metal_cfg <- list(method = 'bea', flat_share = 0.50,
                    primary_chapters = c('72', '73', '76'))

  result <- load_metal_content(metal_cfg, all_hts10, derivative_hts10 = deriv_hts10)

  # Copper heading products should have copper_share > 0 even though not derivatives
  copper_rows <- result %>% filter(hts10 %in% copper_hts10)
  stopifnot(all(copper_rows$copper_share > 0))
  # Their metal_share should still be 1.0 (non-derivative)
  stopifnot(all(copper_rows$metal_share == 1.0))
})

run_test('decomposition uses steel_share for steel derivatives', {
  df <- tibble(
    hts10 = c('9401790010', '7604100010'),
    country = c('4280', '4280'),
    rate_232 = c(0.50, 0.50),
    rate_ieepa_recip = c(0.20, 0.20),
    rate_ieepa_fent = c(0, 0),
    rate_301 = c(0, 0),
    rate_s122 = c(0.10, 0.10),
    rate_section_201 = c(0, 0),
    rate_other = c(0, 0),
    metal_share = c(0.30, 1.0),
    steel_share = c(0.30, 0.80),
    aluminum_share = c(0.05, 0.10),
    copper_share = c(0.01, 0.02),
    deriv_type = c('steel', NA_character_),
    is_copper_heading = c(FALSE, FALSE)
  )

  net <- compute_net_authority_contributions(df, cty_china = '5700')

  # Steel derivative: nonmetal_share should be 1 - steel_share = 0.70
  stopifnot(abs(net$net_ieepa[1] - 0.20 * 0.70) < 1e-10)
  stopifnot(abs(net$net_s122[1] - 0.10 * 0.70) < 1e-10)
  # Ch76 product: nonmetal_share = 1 - aluminum_share = 0.90
  stopifnot(abs(net$net_ieepa[2] - 0.20 * 0.90) < 1e-10)
})

run_test('no-derivative path returns zero-filled per-type shares', {
  metal_cfg <- list(method = 'flat', flat_share = 0.50,
                    primary_chapters = c('72', '73', '76'))
  result <- load_metal_content(metal_cfg, c('0101000000', '0202000000'),
                               derivative_hts10 = character(0))

  stopifnot(all(c('steel_share', 'aluminum_share', 'copper_share',
                  'other_metal_share') %in% names(result)))
  stopifnot(all(result$steel_share == 0))
  stopifnot(all(result$aluminum_share == 0))
  stopifnot(all(result$copper_share == 0))
  stopifnot(all(result$other_metal_share == 0))
})

run_test('flat method zero-fills per-type columns when primary chapters are present', {
  metal_cfg <- list(method = 'flat', flat_share = 1.0,
                    primary_chapters = c('72', '73', '76'))
  result <- load_metal_content(
    metal_cfg,
    c('8407901000', '7208100000'),
    derivative_hts10 = c('8407901000')
  )

  stopifnot(all(c('steel_share', 'aluminum_share', 'copper_share',
                  'other_metal_share') %in% names(result)))
  stopifnot(all(result$steel_share == 0))
  stopifnot(all(result$aluminum_share == 0))
  stopifnot(all(result$copper_share == 0))
  stopifnot(all(result$other_metal_share == 0))
  stopifnot(result$metal_share[result$hts10 == '8407901000'] == 1.0)
  stopifnot(result$metal_share[result$hts10 == '7208100000'] == 1.0)
})

run_test('flat 100 derivative keeps full 232 rate through derivative scaling and stacking', {
  rates <- tibble(
    hts10 = c('8407901000', '7208100000'),
    country = c('4280', '4280'),
    base_rate = c(0, 0),
    rate_232 = c(0, 0),
    statutory_rate_232 = c(0, 0),
    rate_ieepa_recip = c(0.15, 0),
    rate_ieepa_fent = c(0, 0),
    rate_301 = c(0, 0),
    rate_s122 = c(0, 0),
    rate_section_201 = c(0, 0),
    rate_other = c(0, 0),
    total_additional = c(0, 0),
    total_rate = c(0, 0)
  )
  products <- tibble(
    hts10 = c('8407901000', '7208100000'),
    base_rate = c(0, 0)
  )
  pp_flat <- load_policy_params()
  pp_flat$metal_content$method <- 'flat'
  pp_flat$metal_content$flat_share <- 1.0

  specs <- .derivative_specs(steel_rate = 0.50, steel_enabled = TRUE)
  scaled <- apply_232_derivatives(
    rates,
    products,
    specs,
    countries = '4280',
    heading_products = character(0),
    policy_params = pp_flat,
    effective_date = as.Date('2025-08-18')
  )
  scaled_rates <- scaled$rates

  deriv_row <- scaled_rates %>% filter(hts10 == '8407901000', country == '4280')
  stopifnot(nrow(deriv_row) == 1)
  stopifnot(all(c('steel_share', 'aluminum_share', 'copper_share') %in% names(scaled_rates)))
  stopifnot(all(deriv_row %>% select(steel_share, aluminum_share, copper_share) == 0))
  stopifnot(abs(deriv_row$rate_232 - 0.50) < 1e-10)
  stopifnot(abs(deriv_row$metal_share - 1.0) < 1e-10)

  stacked <- apply_stacking_rules(deriv_row, cty_china = '5700')
  stopifnot(abs(stacked$total_additional - 0.50) < 1e-10)
})

run_test('BEA-unmatched derivative falls back to aggregate share, not zero', {
  # 8483.90.50.20 is tagged as an aluminum derivative but has no exact HTS10
  # row in the BEA shares file, so load_metal_content() gives it the flat
  # aggregate fallback (0.50) with zero-filled per-type shares. The per-type
  # scaling and nonmetal_share paths must fall back to the aggregate share —
  # multiplying by the zero type share wiped the duty entirely.
  rates <- tibble(
    hts10 = '8483905020',
    country = '5880',
    base_rate = 0,
    rate_232 = 0,
    statutory_rate_232 = 0,
    rate_ieepa_recip = 0.15,
    rate_ieepa_fent = 0,
    rate_301 = 0,
    rate_s122 = 0,
    rate_section_201 = 0,
    rate_other = 0,
    total_additional = 0,
    total_rate = 0
  )
  products <- tibble(hts10 = '8483905020', base_rate = 0)
  pp_bea <- load_policy_params()
  pp_bea$metal_content$method <- 'bea'

  specs <- .derivative_specs(aluminum_rate = 0.25, aluminum_enabled = TRUE)
  scaled <- apply_232_derivatives(
    rates,
    products,
    specs,
    countries = '5880',
    heading_products = character(0),
    policy_params = pp_bea,
    effective_date = as.Date('2025-08-18')
  )
  row <- scaled$rates %>% filter(hts10 == '8483905020')
  stopifnot(nrow(row) == 1)
  # Confirm the fixture premise: BEA-unmatched -> flat aggregate, zero type share
  stopifnot(abs(row$metal_share - 0.50) < 1e-10)
  stopifnot(row$aluminum_share == 0)
  # Regression: rate scales by the aggregate share, not the zero type share
  stopifnot(abs(row$rate_232 - 0.25 * 0.50) < 1e-10)
  # Stacking sees the aggregate non-metal fraction for content-split layers
  stacked <- apply_stacking_rules(row, cty_china = '5700')
  stopifnot(abs(stacked$total_additional - (0.25 * 0.50 + 0.15 * 0.50)) < 1e-10)
})

run_test('heading-overlap reset safe without per-type columns', {
  # Simulate flat/CBO mode: metal_share exists but no per-type columns
  rates <- tibble(
    hts10 = c('8544490010', '8544490020', '7208100000'),
    country = c('4280', '4280', '4280'),
    rate_232 = c(0.25, 0.25, 0.50),
    metal_share = c(0.50, 0.50, 1.0),
    deriv_type = c('aluminum', 'aluminum', NA_character_)
  )

  deriv_matched <- c('8544490010', '8544490020')
  heading_products <- c('8544490010')  # one product is also a heading match

  has_per_type <- all(c('steel_share', 'aluminum_share') %in% names(rates))
  stopifnot(!has_per_type)  # confirm no per-type columns

  # This should NOT error — the per-type reset is gated on has_per_type
  heading_derivs <- intersect(deriv_matched, heading_products)
  if (length(heading_derivs) > 0) {
    rates <- rates %>%
      mutate(metal_share = if_else(hts10 %in% heading_derivs, 1.0, metal_share))
    if (has_per_type) {
      rates <- rates %>%
        mutate(
          steel_share       = if_else(hts10 %in% heading_derivs, 0, steel_share),
          aluminum_share    = if_else(hts10 %in% heading_derivs, 0, aluminum_share),
          copper_share      = if_else(hts10 %in% heading_derivs, 0, copper_share),
          other_metal_share = if_else(hts10 %in% heading_derivs, 0, other_metal_share)
        )
    }
  }

  # Heading product should have metal_share reset to 1.0
  stopifnot(rates$metal_share[rates$hts10 == '8544490010'] == 1.0)
  # Non-heading derivative keeps its metal_share
  stopifnot(rates$metal_share[rates$hts10 == '8544490020'] == 0.50)
})


# =============================================================================
# Section 232 annex restructuring (2026-04-06)
# =============================================================================

message('\n--- Section 232 annex restructuring ---')

run_test('annex rate override applies correct rates by annex', {
  # Synthetic fixture: products in each annex with base rates
  df <- tibble(
    hts10 = c('7208100000', '8481800010', '9999990000', '7326900010'),
    country = rep('4280', 4),
    base_rate = c(0.0, 0.025, 0.0, 0.05),
    rate_232 = c(0.50, 0.50, 0.50, 0.50),  # old single-rate
    s232_annex = c('annex_1a', 'annex_1b', 'annex_2', 'annex_3')
  )

  annex_cfg <- list(
    effective_date = as.Date('2026-04-06'),
    annexes = list(
      annex_1a = list(rate = 0.50, uk_rate = 0.25),
      annex_1b = list(rate = 0.25, uk_rate = 0.15),
      annex_2 = list(rate = 0.0),
      annex_3 = list(rate_type = 'floor', floor_rate = 0.15)
    )
  )

  # Apply annex rate override (inline logic matching 06_calculate_rates.R step 5c)
  df <- df %>% mutate(
    rate_232 = case_when(
      s232_annex == 'annex_2' ~ 0,
      s232_annex == 'annex_1a' ~ annex_cfg$annexes$annex_1a$rate,
      s232_annex == 'annex_1b' ~ annex_cfg$annexes$annex_1b$rate,
      s232_annex == 'annex_3' ~ pmax(0, annex_cfg$annexes$annex_3$floor_rate - base_rate),
      TRUE ~ rate_232
    )
  )

  stopifnot(abs(df$rate_232[1] - 0.50) < 1e-10)   # I-A: 50%
  stopifnot(abs(df$rate_232[2] - 0.25) < 1e-10)   # I-B: 25%
  stopifnot(abs(df$rate_232[3] - 0.00) < 1e-10)   # II: removed
  stopifnot(abs(df$rate_232[4] - 0.10) < 1e-10)   # III: max(0, 0.15 - 0.05) = 0.10
})

run_test('annex III floor formula edge cases', {
  annex3_floor <- 0.15

  # base_rate = 0% → floor rate = 15%
  stopifnot(pmax(0, annex3_floor - 0.00) == 0.15)
  # base_rate = 2.5% → floor rate = 12.5%
  stopifnot(pmax(0, annex3_floor - 0.025) == 0.125)
  # base_rate = 15% → floor rate = 0%
  stopifnot(pmax(0, annex3_floor - 0.15) == 0.00)
  # base_rate = 20% → floor rate = 0% (not negative)
  stopifnot(pmax(0, annex3_floor - 0.20) == 0.00)
})

run_test('UK annex deal applies correctly', {
  uk <- '4120'
  df <- tibble(
    hts10 = c('7208100000', '7208100000', '7408110000'),
    country = c(uk, uk, uk),
    s232_annex = c('annex_1a', 'annex_1b', 'annex_1a'),
    rate_232 = c(0.50, 0.25, 0.50)
  )

  uk_steel_alum <- c('72', '73', '76')
  df <- df %>% mutate(
    rate_232 = case_when(
      country == uk & s232_annex == 'annex_1a' &
        substr(hts10, 1, 2) %in% uk_steel_alum ~ 0.25,
      country == uk & s232_annex == 'annex_1b' &
        substr(hts10, 1, 2) %in% uk_steel_alum ~ 0.15,
      TRUE ~ rate_232
    )
  )

  stopifnot(df$rate_232[1] == 0.25)  # UK steel I-A → 25%
  stopifnot(df$rate_232[2] == 0.15)  # UK steel I-B → 15%
  stopifnot(df$rate_232[3] == 0.50)  # UK copper I-A → 50% (no UK deal for copper)
})

run_test('Russia annex exporter-country surcharge applies to aluminum only', {
  # 3004909244 = FR 2025-15819 derivative line (aluminum+steel) with NO annex-map
  # row -> classifies annex_1b via the derivative inference arm. The previous
  # fixture (2106909971) only reached annex_1b through the pre-585ce25
  # HS8-truncation over-inclusion; the FR lists nothing but .9993/.9994/.9998
  # under 21069099, so it now correctly classifies NA.
  # Russia (4621) is a column-2 origin (GN 3(b) / PL 117-110), so the product
  # fixture must carry the parsed column-2 columns — apply_column_2_rates()
  # fails loud otherwise rather than silently pricing it at column 1. Germany
  # (4280) is the NTR control. See docs/assumptions.md §20.
  products <- tibble(
    hts10 = c('7601100000', '3004909244', '7208100000'),
    base_rate = c(0.00, 0.05, 0.00),
    col2_rate = c(0.25, 0.35, 0.20),
    col2_rate_type = 'ad_valorem',
    n_ch99_refs = 0L,
    ch99_refs = list(character(0), character(0), character(0))
  )
  ch99_data <- tibble(
    ch99_code = c('9903.03.01', '9903.80.01'),
    rate = c(0.10, 0.25),
    country_type = c('all', 'all'),
    countries = list('all', 'all'),
    exempt_countries = list(character(0), character(0)),
    description = c('Section 122 test entry', 'Steel article test entry'),
    general_raw = c('10%', '25%')
  )
  s232_rates <- extract_section232_rates(ch99_data)
  pp <- load_policy_params()

  specs <- .specs_for_calc(products, ch99_data, s232_rates, pp,
                           countries = c('4621', '4280'), revision_id = '2026_rev_5',
                           effective_date = as.Date('2026-04-06'))
  rates <- calculate_rates_for_revision(
    products = products,
    ch99_data = ch99_data,
    usmca = NULL,
    countries = c('4621', '4280'),
    revision_id = '2026_rev_5',
    effective_date = as.Date('2026-04-06'),
    policy_params = pp,
    specs = specs
  ) %>%
    select(hts10, country, s232_annex, rate_232, base_rate,
           statutory_base_rate, base_rate_source)

  # Column 2 lands on Russia and NOT on Germany, and — the point of this test —
  # the flat §232 surcharges below are untouched by that repointing. Russia also
  # keeps base_rate == statutory_base_rate: column-2 origins get no preference
  # scaling in step 6c.
  ru_rows <- rates %>% filter(country == '4621')
  de_rows <- rates %>% filter(country == '4280')
  stopifnot(all(ru_rows$base_rate_source == 'col2_other'))
  stopifnot(all(de_rows$base_rate_source == 'col1_general'))
  stopifnot(abs(ru_rows$base_rate[ru_rows$hts10 == '3004909244'] - 0.35) < 1e-8)
  stopifnot(all(abs(ru_rows$base_rate - ru_rows$statutory_base_rate) < 1e-12))

  stopifnot(rates$s232_annex[rates$hts10 == '7601100000' & rates$country == '4621'] == 'annex_1a')
  stopifnot(abs(rates$rate_232[rates$hts10 == '7601100000' & rates$country == '4621'] - 2.0) < 1e-8)

  stopifnot(rates$s232_annex[rates$hts10 == '3004909244' & rates$country == '4621'] == 'annex_1b')
  stopifnot(abs(rates$rate_232[rates$hts10 == '3004909244' & rates$country == '4621'] - 2.0) < 1e-8)

  stopifnot(abs(rates$rate_232[rates$hts10 == '7601100000' & rates$country == '4280'] - 0.50) < 1e-8)
  stopifnot(abs(rates$rate_232[rates$hts10 == '3004909244' & rates$country == '4280'] - 0.25) < 1e-8)

  stopifnot(rates$s232_annex[rates$hts10 == '7208100000' & rates$country == '4621'] == 'annex_1a')
  stopifnot(abs(rates$rate_232[rates$hts10 == '7208100000' & rates$country == '4621'] - 0.50) < 1e-8)
})

run_test('annex classification is NA for pre-April-6 dates', {
  # Simulate date-gating check
  effective_date <- '2026-03-15'
  annex_effective <- as.Date('2026-04-06')
  is_annex_era <- as.Date(effective_date) >= annex_effective
  stopifnot(!is_annex_era)
})

run_test('load_annex_products returns populated data with annex_ prefix', {
  result <- load_annex_products(effective_date = '2026-04-06')
  stopifnot(nrow(result) > 0)
  stopifnot('hts_prefix' %in% names(result))
  stopifnot('s232_annex' %in% names(result))
  stopifnot(all(result$s232_annex %in% c('annex_1a', 'annex_1b', 'annex_2', 'annex_3')))
})

run_test('annex prefix matching: specific prefix wins over shorter catchall', {
  # Regression test: shorter prefix (e.g., 850300 → 1b) must not shadow
  # longer specific prefix (e.g., 85030045 → annex_2). The loop must process
  # longest prefixes first so the specific classification takes priority.
  annex_map <- tibble(
    hts_prefix  = c('850300',    '85030045',  '85030090',  '848390',    '84839020'),
    s232_annex  = c('annex_1b',  'annex_2',   'annex_2',   'annex_1b',  'annex_3')
  )
  annex_pattern_map <- annex_map %>%
    mutate(pattern = paste0('^', hts_prefix)) %>%
    arrange(desc(nchar(hts_prefix)))

  # Simulate matching against HTS10 codes
  test_hts <- c('8503004500', '8503009000', '8503003500', '8483902000', '8483905000')
  s232_annex <- rep(NA_character_, length(test_hts))
  for (i in seq_len(nrow(annex_pattern_map))) {
    mask <- grepl(annex_pattern_map$pattern[i], test_hts)
    s232_annex[mask & is.na(s232_annex)] <- annex_pattern_map$s232_annex[i]
  }

  stopifnot(s232_annex[1] == 'annex_2')   # 8503004500 → specific 85030045 → annex_2 (not 1b)
  stopifnot(s232_annex[2] == 'annex_2')   # 8503009000 → specific 85030090 → annex_2 (not 1b)
  stopifnot(s232_annex[3] == 'annex_1b')  # 8503003500 → catchall 850300 → annex_1b
  stopifnot(s232_annex[4] == 'annex_3')   # 8483902000 → specific 84839020 → annex_3 (not 1b)
  stopifnot(s232_annex[5] == 'annex_1b')  # 8483905000 → catchall 848390 → annex_1b
})


# --- Post-annex full-value stacking tests ---

run_test('post-annex derivative: nonmetal_share forced to 0 (full customs value)', {
  df <- tibble(
    hts10 = '8481801000', country = '5880',
    base_rate = 0.03, rate_232 = 0.25, rate_ieepa_recip = 0, rate_ieepa_fent = 0,
    rate_301 = 0, rate_s122 = 0.10, rate_section_201 = 0, rate_other = 0,
    metal_share = 0.60, steel_share = 0.60, aluminum_share = 0, copper_share = 0,
    other_metal_share = 0, deriv_type = 'steel', is_copper_heading = FALSE,
    s232_annex = 'annex_1b'
  )
  result <- apply_stacking_rules(df)
  # Post-annex: 232 on full value → nonmetal_share = 0 → S122 contributes zero
  stopifnot(abs(result$total_additional - 0.25) < 1e-6)
})

run_test('pre-annex derivative: BEA stacking preserved (s232_annex = NA)', {
  df <- tibble(
    hts10 = '8481801000', country = '5880',
    base_rate = 0.03, rate_232 = 0.25, rate_ieepa_recip = 0, rate_ieepa_fent = 0,
    rate_301 = 0, rate_s122 = 0.10, rate_section_201 = 0, rate_other = 0,
    metal_share = 0.60, steel_share = 0.60, aluminum_share = 0, copper_share = 0,
    other_metal_share = 0, deriv_type = 'steel', is_copper_heading = FALSE,
    s232_annex = NA_character_
  )
  result <- apply_stacking_rules(df)
  # Pre-annex: nonmetal_share = 1 - 0.60 = 0.40 → S122 contributes 0.10 * 0.40 = 0.04
  expected <- 0.25 + 0.10 * 0.40
  stopifnot(abs(result$total_additional - expected) < 1e-6)
})

run_test('annex II product (removed from 232): full S122 applies', {
  df <- tibble(
    hts10 = '8481801000', country = '5880',
    base_rate = 0.03, rate_232 = 0, rate_ieepa_recip = 0, rate_ieepa_fent = 0,
    rate_301 = 0, rate_s122 = 0.10, rate_section_201 = 0, rate_other = 0,
    metal_share = 0.60, steel_share = 0.60, aluminum_share = 0, copper_share = 0,
    other_metal_share = 0, deriv_type = 'steel', is_copper_heading = FALSE,
    s232_annex = 'annex_2'
  )
  result <- apply_stacking_rules(df)
  # Annex II: rate_232 = 0, so S122 applies at full value
  stopifnot(abs(result$total_additional - 0.10) < 1e-6)
})

run_test('post-annex decomposition parity: net contributions match stacking total', {
  df <- tibble(
    hts10 = '8481801000', country = '5880',
    base_rate = 0.03, rate_232 = 0.25, rate_ieepa_recip = 0, rate_ieepa_fent = 0,
    rate_301 = 0, rate_s122 = 0.10, rate_section_201 = 0, rate_other = 0,
    metal_share = 0.60, steel_share = 0.60, aluminum_share = 0, copper_share = 0,
    other_metal_share = 0, deriv_type = 'steel', is_copper_heading = FALSE,
    s232_annex = 'annex_1b'
  )
  stacked <- apply_stacking_rules(df)
  decomp <- compute_net_authority_contributions(df)
  decomp_total <- decomp$net_232 + decomp$net_ieepa + decomp$net_fentanyl +
    decomp$net_301 + decomp$net_s122 + decomp$net_section_201 + decomp$net_other
  stopifnot(abs(stacked$total_additional - decomp_total) < 1e-6)
  # S122 net should be zero post-annex
  stopifnot(abs(decomp$net_s122) < 1e-6)
})


# =============================================================================
# Test 18: Annex integration + export parity
# =============================================================================

message('\n--- Test 18: Annex integration + export parity ---')

source(here('tools', 'generate_etrs_config.R'))
source(here('src', 'io', 'quality_report.R'))

make_annex_integration_products <- function() {
  tibble(
    hts10 = c('7308200035', '8503003500', '8503004500', '8483902000'),
    base_rate = c(0.05, 0.025, 0.025, 0.05),
    n_ch99_refs = 0L,
    ch99_refs = list(character(0), character(0), character(0), character(0))
  )
}

make_annex_integration_ch99 <- function() {
  tibble(
    ch99_code = c('9903.03.01', '9903.80.01'),
    rate = c(0.10, 0.25),
    country_type = c('all', 'all'),
    countries = list('all', 'all'),
    exempt_countries = list(character(0), character(0)),
    description = c('Section 122 test entry', 'Steel article test entry'),
    general_raw = c('10%', '25%')
  )
}

run_test('calculate_rates_for_revision populates annex tags through config-driven path', {
  products <- make_annex_integration_products()
  ch99_data <- make_annex_integration_ch99()
  s232_rates <- extract_section232_rates(ch99_data)
  pp <- load_policy_params()

  specs <- .specs_for_calc(products, ch99_data, s232_rates, pp,
                           countries = '4280', revision_id = '2026_rev_5',
                           effective_date = as.Date('2026-04-06'))
  rates <- calculate_rates_for_revision(
    products = products,
    ch99_data = ch99_data,
    usmca = NULL,
    countries = '4280',
    revision_id = '2026_rev_5',
    effective_date = as.Date('2026-04-06'),
    policy_params = pp,
    specs = specs
  ) %>%
    select(hts10, base_rate, s232_annex, rate_232)

  stopifnot(rates$s232_annex[match('7308200035', rates$hts10)] == 'annex_1a')
  stopifnot(rates$s232_annex[match('8503003500', rates$hts10)] == 'annex_1b')
  stopifnot(rates$s232_annex[match('8503004500', rates$hts10)] == 'annex_2')
  stopifnot(rates$s232_annex[match('8483902000', rates$hts10)] == 'annex_3')

  stopifnot(abs(rates$rate_232[match('7308200035', rates$hts10)] - 0.50) < 1e-8)
  stopifnot(abs(rates$rate_232[match('8503003500', rates$hts10)] - 0.25) < 1e-8)
  stopifnot(abs(rates$rate_232[match('8503004500', rates$hts10)] - 0.00) < 1e-8)
  annex3_idx <- match('8483902000', rates$hts10)
  expected_annex3 <- pmax(0, pp$S232_ANNEXES$annexes$annex_3$floor_rate - rates$base_rate[annex3_idx])
  stopifnot(abs(rates$rate_232[annex3_idx] - expected_annex3) < 1e-8)
})

run_test('primary chapter product gets annex_1a even without pre-existing rate_232', {
  # Simulates rev_5: old Ch99 entries (9903.80/81) removed, so ch72 products
  # arrive at step 5c with rate_232 = 0. They should still be classified annex_1a.
  # Include ch72 products alongside the standard test products.
  products <- tibble(
    hts10 = c('7208100000', '7209150000', '7308200035', '8503003500', '8503004500', '8483902000'),
    base_rate = c(0.0, 0.0, 0.05, 0.025, 0.025, 0.05),
    n_ch99_refs = 0L,
    ch99_refs = list(character(0), character(0), character(0), character(0), character(0), character(0))
  )
  # Use the standard Ch99 fixture (has steel article entry for heading programs)
  ch99_data <- make_annex_integration_ch99()
  s232_rates <- extract_section232_rates(ch99_data)
  pp <- load_policy_params()

  specs <- .specs_for_calc(products, ch99_data, s232_rates, pp,
                           countries = '4280', revision_id = '2026_rev_5',
                           effective_date = as.Date('2026-04-06'))
  rates <- calculate_rates_for_revision(
    products = products, ch99_data = ch99_data,
    usmca = NULL, countries = '4280',
    revision_id = '2026_rev_5', effective_date = as.Date('2026-04-06'),
    policy_params = pp,
    specs = specs
  )

  # Ch72 products should be annex_1a at 50% even though no old 9903.80 Ch99 entries
  stopifnot(rates$s232_annex[rates$hts10 == '7208100000'] == 'annex_1a')
  stopifnot(rates$s232_annex[rates$hts10 == '7209150000'] == 'annex_1a')
  stopifnot(abs(rates$rate_232[rates$hts10 == '7208100000'] - 0.50) < 1e-8)
  stopifnot(abs(rates$rate_232[rates$hts10 == '7209150000'] - 0.50) < 1e-8)

  # Annex CSV matches still work
  stopifnot(rates$s232_annex[rates$hts10 == '8503003500'] == 'annex_1b')
  stopifnot(abs(rates$rate_232[rates$hts10 == '8503003500'] - 0.25) < 1e-8)
})

run_test('annex-era calculator fails closed when annex resource path is invalid', {
  products <- make_annex_integration_products()
  ch99_data <- make_annex_integration_ch99()
  s232_rates <- extract_section232_rates(ch99_data)
  pp <- load_policy_params()
  pp$S232_ANNEXES$resource_file <- file.path('resources', 'does_not_exist.csv')

  # Plank 4c: the annex fail-closed now lives in the ADAPTER (it loads the annex
  # prefix map when building the spec). A bad resource path must error there.
  err <- tryCatch(
    {
      .specs_for_calc(products, ch99_data, s232_rates, pp,
                      countries = '4280', revision_id = '2026_rev_5',
                      effective_date = as.Date('2026-04-06'))
      NULL
    },
    error = function(e) e
  )

  stopifnot(inherits(err, 'error'))
  stopifnot(grepl('annex mapping is empty', conditionMessage(err), ignore.case = TRUE))
})

run_test('export_statutory_rates uses annex programs for post-annex snapshots', {
  products <- make_annex_integration_products()
  ch99_data <- make_annex_integration_ch99()
  s232_rates <- extract_section232_rates(ch99_data)
  pp <- load_policy_params()

  specs <- .specs_for_calc(products, ch99_data, s232_rates, pp,
                           countries = '4280', revision_id = '2026_rev_5',
                           effective_date = as.Date('2026-04-06'))
  rates <- calculate_rates_for_revision(
    products = products,
    ch99_data = ch99_data,
    usmca = NULL,
    countries = '4280',
    revision_id = '2026_rev_5',
    effective_date = as.Date('2026-04-06'),
    policy_params = pp,
    specs = specs
  )

  out_dir <- file.path(tempdir(), 'etrs_annex_export_test')
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

  active_programs <- export_statutory_rates(
    snapshot = rates,
    policy_params = pp,
    output_dir = out_dir,
    ch99_data = ch99_data,
    date = as.Date('2026-04-06')
  )

  stopifnot(all(c('annex_1a', 'annex_1b', 'annex_3') %in% active_programs))
  stopifnot(!('steel_derivatives' %in% active_programs))
  stopifnot(!('aluminum_derivatives' %in% active_programs))

  exported <- read_csv(file.path(out_dir, 'statutory_rates.csv.gz'), show_col_types = FALSE)
  stopifnot(all(c('s232_annex_1a', 's232_annex_1b', 's232_annex_3') %in% names(exported)))
  stopifnot(!('s232_steel_derivatives' %in% names(exported)))
  stopifnot(!('s232_aluminum_derivatives' %in% names(exported)))
})

run_test('other_params excludes annex programs from metal scaling lists', {
  pp <- load_policy_params()
  out_dir <- file.path(tempdir(), 'etrs_annex_params_test')
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

  generate_other_params_yaml(
    date = as.Date('2026-04-06'),
    policy_params = pp,
    output_dir = out_dir,
    active_s232_programs = c('annex_1a', 'annex_1b', 'annex_3', 'steel', 'copper')
  )

  cfg <- yaml::read_yaml(file.path(out_dir, 'other_params.yaml'))
  metal_programs <- unlist(cfg$metal_content$metal_programs)

  stopifnot(all(c('steel', 'copper') %in% metal_programs))
  stopifnot(!any(c('annex_1a', 'annex_1b', 'annex_3') %in% metal_programs))
})

run_test('check_annex_classification flags all-missing post-annex revisions', {
  pp <- load_policy_params()
  ts <- tibble(
    revision = c('2026_rev_5', '2026_rev_5'),
    effective_date = as.Date(c('2026-04-06', '2026-04-06')),
    s232_annex = c(NA_character_, NA_character_)
  )

  anomalies <- check_annex_classification(ts, pp)
  stopifnot(nrow(anomalies) == 1)
  stopifnot(anomalies$revision[1] == '2026_rev_5')
  stopifnot(anomalies$anomaly_type[1] == 'annex_missing')
})

run_test('check_annex_classification ignores pre-annex revisions', {
  pp <- load_policy_params()
  ts <- tibble(
    revision = c('2026_rev_4', '2026_rev_4'),
    effective_date = as.Date(c('2026-02-24', '2026-02-24')),
    s232_annex = c(NA_character_, NA_character_)
  )

  anomalies <- check_annex_classification(ts, pp)
  stopifnot(nrow(anomalies) == 0)
})

run_test('Section 232 country exemptions gate on effective_date as well as expiry', {
  # The pre-2025 era dates exemptions on both edges (Russia aluminum 200% from
  # 2023-03-10; Canada/Mexico temporarily exempt until 2018-06-01). The 2025-26
  # baseline entries carry no effective_date, so their behaviour is unchanged.
  if (!exists('.s232_blanket_by_country', mode = 'function')) {
    source(here('src', 'model', 'authority_adapter.R'))
  }
  if (!exists('is_232_exempt', mode = 'function')) {
    source(here('src', 'pipeline', '05_parse_policy_params.R'))
  }
  pp <- list(S232_COUNTRY_EXEMPTIONS = list(
    list(countries = c('1220', '2010'), rate = 0, applies_to = c('steel', 'aluminum'),
         effective_date = NULL, expiry_date = as.Date('2018-06-01')),
    list(countries = '4621', rate = 2.0, applies_to = 'aluminum',
         effective_date = as.Date('2023-03-10'), expiry_date = NULL)))
  s232 <- list(aluminum_exempt = character(0), aluminum_country_overrides = list())
  at <- function(d) .s232_blanket_by_country(s232, pp, c('1220', '2010', '4621', '5700'),
                                             as.Date(d), 'aluminum_exempt',
                                             'aluminum_country_overrides', 'aluminum')
  rate_of <- function(bc, cty) unname(unlist(bc)[cty])   # overlay may be a named list
  early <- at('2018-03-23')     # CA/MX exempt; Russia not yet surcharged
  stopifnot(identical(rate_of(early, c('1220', '2010')), c(0, 0)), !'4621' %in% names(early))
  mid <- at('2019-01-01')       # CA/MX exemption expired; Russia still not surcharged
  stopifnot(is.null(mid))
  late <- at('2023-03-10')      # Russia surcharge starts on its first live day
  stopifnot(identical(rate_of(late, '4621'), 2.0), !'1220' %in% names(late))
})


# =============================================================================
# Summary
# =============================================================================

message('\n', strrep('=', 50))
message('Tests: ', pass_count, ' passed, ', skip_count, ' skipped, ', fail_count, ' failed')
message(strrep('=', 50))
if (fail_count > 0) stop(fail_count, ' test(s) failed')
