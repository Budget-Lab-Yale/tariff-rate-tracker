# =============================================================================
# Tests: timeline statute invariants (unified timeline / P2-1)
# =============================================================================
# ABSOLUTE assertions on the rate state at specific dates — the kind parity vs the
# OLD reference cannot make, because the unified-timeline mints CHANGE the intervals
# they touch. Mirrors the style of tests/test_rate_calculation.R: reads the built
# snapshot_*.rds (real + bnd_) in data/timeseries and reconstructs which snapshot
# is in force on a query date from rev_dates + the bnd_ ids. SKIPS cleanly when the
# build artifacts (esp. the bnd_ snapshots) are absent.
#
# What the mints fix (verified on the production policy grid):
#   1. §232 metal country-exemption expiry 2025-03-12 (bnd, owner rev_4): CA/EU
#      steel jump 0 -> 25% on 03-12, not at the next revision (03-14).            [IN-WINDOW]
#   2. IEEPA invalidation 2026-02-20 (bnd, owner 2026_rev_3): reciprocal+fentanyl
#      zero on 02-20, not at 2026_rev_4 (02-24).                                  [out-of-window]
#   3. The genuine 4-day [02-20, 02-23] window where IEEPA AND S122 are both 0
#      (S122 starts 02-24). Deliberate; documented (risk R2).
#   4. §301 cranes/chassis (9903.91.12-.16): HTS 2026 rev_23 (effective
#      2026-11-10) moved the turn-on from 2026-11-10 to 2027-01-10, so nothing
#      happens on 2026-11-10 and the duty turns on 2027-01-10 (bnd, owner
#      2026_rev_23) when the horizon reaches it.                                 [out-of-window]
#   5. POSITIVE CONTROLS: §232 annex (2026-04-06) and auto-parts/Phase-1 dates sit
#      ON real revision edges => NO spurious bnd_ split.
#
# Usage: Rscript tests/test_timeline_invariants.R
# =============================================================================

suppressPackageStartupMessages({ library(here); library(dplyr) })
source(here('src', 'core', 'helpers.R'))

pass <- 0L; skip <- 0L
check <- function(cond, msg) {
  if (!isTRUE(cond)) stop('FAILED: ', msg, call. = FALSE)
  pass <<- pass + 1L; cat('  ok:', msg, '\n')
}
skip_all <- function(reason) {
  cat('  SKIP (all): ', reason, '\n', sep = '')
  cat(sprintf('\n%d timeline-invariant assertions passed; SKIPPED (build artifacts absent)\n', pass))
  quit(save = 'no', status = 0)
}

# TARIFF_TS_DIR points the test at a build's own snapshots (array scratch). That
# folder holds one build, so snapshots that are missing or on the wrong date mean
# the build is wrong: fail. The default folder can hold leftovers from older
# builds, or nothing: skip.
named_build  <- nzchar(Sys.getenv('TARIFF_TS_DIR'))
snapshot_dir <- if (named_build) Sys.getenv('TARIFF_TS_DIR') else here('data', 'timeseries')
unusable <- function(reason) {
  if (named_build) stop('FAILED: ', reason, ' (', snapshot_dir, ')', call. = FALSE)
  skip_all(reason)
}
pp <- load_policy_params(use_policy_dates = TRUE)
rd <- load_revision_dates(use_policy_dates = TRUE)
horizon <- pp$SERIES_HORIZON_END

snap_files <- list.files(snapshot_dir, pattern = '^snapshot_.*\\.rds$')
if (length(snap_files) == 0) unusable('no snapshot_*.rds files')
bnd_files <- grep('^snapshot_bnd_', snap_files, value = TRUE)
if (length(bnd_files) == 0)
  unusable('no bnd_ snapshots — run a build with the unified-timeline mints first')

# discover_boundaries never mints on a real revision edge. In the default folder such
# a snapshot was left by a build on an older timeline, and nothing below can be
# judged from the mix.
edge_bnd <- intersect(sub('^snapshot_bnd_(.*)\\.rds$', '\\1', bnd_files),
                      as.character(rd$effective_date))
if (length(edge_bnd) > 0)
  unusable(paste0('bnd_ snapshot minted on a revision edge: ', paste(edge_bnd, collapse = ', ')))

# --- Reconstruct the in-force interval table (real revs + minted bnd_ revs) ----
revs_built <- sub('^snapshot_(.*)\\.rds$', '\\1', snap_files)
real_tbl <- rd %>% filter(revision %in% revs_built) %>%
  transmute(revision, effective_date = as.Date(effective_date))
bnd_revs <- grep('^bnd_', revs_built, value = TRUE)
bnd_tbl <- tibble(revision = bnd_revs,
                  effective_date = as.Date(sub('^bnd_', '', bnd_revs)))
intervals <- bind_rows(real_tbl, bnd_tbl) %>%
  arrange(effective_date) %>%
  mutate(valid_from = effective_date,
         valid_until = lead(effective_date) - 1,
         valid_until = if_else(is.na(valid_until), horizon, valid_until))

active_rev_on <- function(D) {
  D <- as.Date(D)
  hit <- intervals %>% filter(valid_from <= D, D <= valid_until)
  if (nrow(hit) == 0) stop('no interval covers ', D)
  hit$revision[nrow(hit)]
}
# Memory-frugal snapshot access: each snapshot is ~5M rows (~1.3 GB in RAM), so
# we keep only the rate/key columns the assertions need and gc() the full read,
# caching the small subset by revision. Peak stays ~one snapshot — runs in the
# interactive alloc, not just a high-mem sbatch.
.NEEDED <- c('hts10', 'country', 'rate_232', 'rate_301',
             'rate_ieepa_recip', 'rate_ieepa_fent', 'rate_s122')
.snap_cache <- new.env(parent = emptyenv())
snap_on <- function(D) {
  rev_id <- active_rev_on(D)
  if (!is.null(.snap_cache[[rev_id]])) return(.snap_cache[[rev_id]])
  full <- readRDS(file.path(snapshot_dir, paste0('snapshot_', rev_id, '.rds')))
  small <- full[, intersect(.NEEDED, names(full)), drop = FALSE]
  rm(full); invisible(gc(verbose = FALSE))
  .snap_cache[[rev_id]] <- small
  small
}
# rate_232 for a country's products in given HTS2 chapters
r232_chapter <- function(D, country, chapters) {
  s <- snap_on(D)
  s %>% filter(country == !!country, substr(hts10, 1, 2) %in% chapters) %>% pull(rate_232)
}

DE <- '4280'; CA <- '1220'  # Germany (EU), Canada

# --- (1) §232 metal country-exemption expiry: 0 on 03-11, 25% on 03-12 ---------
check(file.exists(file.path(snapshot_dir, 'snapshot_bnd_2025-03-12.rds')),
      'bnd_2025-03-12 snapshot exists (in-window §232 exemption mint)')
for (cc in list(c('CA', CA), c('EU/DE', DE))) {
  pre  <- r232_chapter('2025-03-11', cc[2], c('72', '73'))
  post <- r232_chapter('2025-03-12', cc[2], c('72', '73'))
  check(length(pre) > 0 && max(pre) == 0,
        paste0(cc[1], ' steel (ch72/73) rate_232 == 0 on 2025-03-11 (exemption active)'))
  check(length(post) > 0 && max(post) == 0.25,
        paste0(cc[1], ' steel (ch72/73) rate_232 == 0.25 on 2025-03-12 (exemption expired, not held to 03-14)'))
}

# --- POSITIVE CONTROL: §232 auto-parts / Phase-1 dates are real edges (no mint) -
for (edge in c('2025-05-03', '2025-04-09', '2026-04-06')) {
  check(!file.exists(file.path(snapshot_dir, paste0('snapshot_bnd_', edge, '.rds'))),
        paste0('no spurious bnd_ mint at the revision edge ', edge))
}
# Annex edge: 04-05 is the pre-annex regime, 04-06 the annex regime (different revs).
# 04-05 falls in the interval minted at 2026-04-01 (Swiss framework expiry).
check(active_rev_on('2026-04-05') == 'bnd_2026-04-01' && active_rev_on('2026-04-06') == '2026_rev_5',
      '§232 annex edge: 2026-04-05 -> bnd_2026-04-01 (pre-annex), 2026-04-06 -> 2026_rev_5 (annex)')

# --- (2)+(3) IEEPA invalidation + the 4-day [02-20, 02-23] both-zero window -----
check(file.exists(file.path(snapshot_dir, 'snapshot_bnd_2026-02-20.rds')),
      'bnd_2026-02-20 snapshot exists (IEEPA invalidation mint)')
pre_inv <- snap_on('2026-02-19')
check(max(pre_inv$rate_ieepa_recip) > 0,
      'IEEPA reciprocal is LIVE on 2026-02-19 (before invalidation)')
inv <- snap_on('2026-02-20')
check(max(inv$rate_ieepa_recip) == 0 && max(inv$rate_ieepa_fent) == 0,
      'IEEPA reciprocal AND fentanyl == 0 on 2026-02-20 (invalidation)')
gap <- snap_on('2026-02-23')
check(max(gap$rate_ieepa_recip) == 0 && max(gap$rate_s122) == 0,
      'the 4-day gap: on 2026-02-23 BOTH IEEPA reciprocal and S122 are 0 (R2)')
s122_on <- snap_on('2026-02-24')
check(max(s122_on$rate_s122) > 0,
      'S122 turns on 2026-02-24 (rate_s122 > 0)')

# --- (4) §301 cranes/chassis turn-on (China), moved to 2027-01-10 by rev_23 ----
# The duty-imposing codes 9903.91.12 (chassis, note 31(k)(i)) + 9903.91.14
# (cranes, note 31(l)) are priced at +100% in section_301_rates. Under rev_10-
# rev_22 text they turned on 2026-11-10 (bnd_2026-11-10). HTS 2026 rev_23
# (effective 2026-11-10; FR Doc 2026-22867) moved the start to 2027-01-10, so
# 2026-11-10 is now an ordinary revision edge with no change in this duty, and
# the turn-on mints as bnd_2027-01-10 when the horizon reaches it. The 0%
# complements/exemptions (.13/.15/.16) are MAX-mooted and not separately modeled.
check(!file.exists(file.path(snapshot_dir, 'snapshot_bnd_2026-11-10.rds')),
      'no bnd_2026-11-10 snapshot (rev_23 owns 2026-11-10)')
crane_codes <- c('9903.91.12', '9903.91.13', '9903.91.14', '9903.91.15', '9903.91.16')
priced <- !is.null(pp$SECTION_301_RATES) && any(crane_codes %in% pp$SECTION_301_RATES$ch99_pattern)
check(priced, '§301 cranes/chassis headings are priced in section_301_rates')
cc_hts8 <- c('84261900', '87163900', '87169030', '87169050')   # cranes 8426.19 + chassis 8716.39/.90
cc_maxr <- function(D) {
  s <- snap_on(D); v <- s$rate_301[s$country == '5700' & substr(s$hts10, 1, 8) %in% cc_hts8]
  if (length(v)) max(v) else NA_real_
}
nov9 <- cc_maxr('2026-11-09'); nov10 <- cc_maxr('2026-11-10')
check(isTRUE(nov10 < 1.0) && isTRUE(all.equal(nov9, nov10)),
      sprintf('§301 cranes/chassis rate_301 unchanged on 2026-11-10 (%.2f -> %.2f; turn-on moved)', nov9, nov10))
if (as.Date(pp$SERIES_HORIZON_END) >= as.Date('2027-01-10')) {
  check(file.exists(file.path(snapshot_dir, 'snapshot_bnd_2027-01-10.rds')),
        'bnd_2027-01-10 snapshot exists (§301 cranes/chassis boundary minted)')
  jan9 <- cc_maxr('2027-01-09'); jan10 <- cc_maxr('2027-01-10')
  check(isTRUE(jan10 == 1.0) && isTRUE(jan9 < jan10),
        sprintf('§301 cranes/chassis rate_301 rises to 1.00 on 2027-01-10 (was %.2f on 01-09)', jan9))
}

cat(sprintf('\nALL %d TIMELINE-INVARIANT ASSERTIONS PASSED (%d skipped)\n', pass, skip))
