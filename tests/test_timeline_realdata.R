# =============================================================================
# timeline real-data gate (Phase 3c + Pass-2 P2-1; updated Phase 1b)
# =============================================================================
# On the REAL policy params + REAL revision grid:
#   discover_boundaries()
#       must emit a mint for EVERY schedule boundary that falls strictly inside a
#       real interval and that the calc re-resolves — and NONE for edge-coincident
#       boundaries. This catches a silently-missing mint (risk R6) and a spurious
#       split on a revision edge (risk R1).
# Usage: Rscript tests/test_timeline_realdata.R
# =============================================================================

suppressPackageStartupMessages({ library(here); library(dplyr); library(tidyr) })
source(here('src', 'core', 'helpers.R'))

pass <- 0L
check <- function(cond, msg) {
  if (!isTRUE(cond)) stop('FAILED: ', msg, call. = FALSE)
  pass <<- pass + 1L; cat('  ok:', msg, '\n')
}

pp <- load_policy_params()
rd <- load_revision_dates()
# The build's own horizon, so the mints past the calendar's last revision
# (2027-02-09, 2027-04-01) are in range, as they are in a real build.
horizon <- as.Date(pp$SERIES_HORIZON_END)

intervals <- rd %>%
  arrange(effective_date) %>%
  transmute(revision,
            valid_from  = as.Date(effective_date),
            valid_until = lead(as.Date(effective_date)) - 1) %>%
  mutate(valid_until = if_else(is.na(valid_until), horizon, valid_until))

# --- POSITIVE CONTROL: discover_boundaries mints every interior boundary -------
# (replaces the old "FINDING" diagnostic — those mid-interval boundaries are now
# actually minted, not just reported). discover_boundaries unions the Ch99-offset
# scan + IEEPA invalidation + §232 exemption expiries; here we assert it agrees
# with the real-grid interior/edge geometry. The Ch99 scan needs the cached
# parses, so the offset-derived assertions skip when data/timeseries is empty.
snapshot_dir <- here('data', 'timeseries')
have_ch99 <- length(list.files(snapshot_dir, pattern = '^ch99_.*\\.rds$')) > 0
b <- discover_boundaries(rd, snapshot_dir, pp,
                         overrides = pp$BOUNDARY_OVERRIDES,
                         horizon = horizon)
cat(sprintf('\ndiscover_boundaries emits %d mint(s): %s\n', nrow(b),
            if (nrow(b)) paste(format(b$date), collapse = ', ') else '(none)'))

# R1: every emitted boundary is STRICTLY interior to its owner's real interval
# (no mint sits on a revision edge).
ok_interior <- TRUE
for (i in seq_len(nrow(b))) {
  row <- intervals %>% filter(revision == b$owner_rev[i])
  if (nrow(row) != 1 || !(row$valid_from < b$date[i] && b$date[i] <= row$valid_until)) {
    ok_interior <- FALSE
    cat(sprintf('  !! %s NOT interior to owner %s\n', format(b$date[i]), b$owner_rev[i]))
  }
}
check(ok_interior, 'every discovered mint is strictly interior to its owner interval (R1)')

# R6: no interior, calc-resolvable boundary is silently missed. The §232 metal
# country-exemption expiry (2025-03-12) is the canonical in-window case — it falls
# strictly inside rev_4 and must be minted.
exemption_expiries <- unique(na.omit(as.Date(vapply(
  pp$S232_COUNTRY_EXEMPTIONS,
  function(ex) if (is.null(ex$expiry_date)) NA_character_ else as.character(as.Date(ex$expiry_date)),
  character(1)))))
for (E in exemption_expiries) {
  inside <- intervals %>% filter(valid_from < E, E <= valid_until)
  if (nrow(inside) > 0) {
    check(as.Date(E) %in% b$date,
          sprintf('interior §232-exemption expiry %s is minted (R6: no missing mint)', format(as.Date(E))))
  } else {
    check(!(as.Date(E) %in% b$date),
          sprintf('edge §232-exemption expiry %s is NOT minted', format(as.Date(E))))
  }
}

if (have_ch99) {
  # The mint set splits into two tiers. Asserting one flat set made this test
  # flip with local cache freshness AND go stale every time a revision was
  # re-dated, which is how it came to expect 2026-07-24 long after rev_13 took
  # that date over. Assert each tier for what it actually guarantees.
  #
  # Tier 1 — config / override / exemption derived. These do not depend on the
  # ch99 caches at all, so they must ALWAYS be minted on the real grid:
  #   2025-03-12 §232 metal country-exemption expiry (also R6 above)
  #   2025-11-14 §232 exemption expiry
  #   2026-02-20 IEEPA invalidation
  #   2026-04-01 Swiss framework expiry
  #   2026-07-22 Brazil §301 turn-on      (boundary_overrides)
  #   2026-07-31 patented-pharma exclusion (boundary_overrides)
  #   2027-01-08 Canada autos §232 at 35%  (boundary_overrides; assumed date)
  #   2027-02-09 drone §232 Annex III      (boundary_overrides; within horizon)
  #   2027-04-01 start date of the ec301_* scenarios (boundary_overrides; no
  #              rate change in actual)
  config_derived <- c('2025-03-12', '2025-11-14', '2026-02-20', '2026-04-01',
                      '2026-07-22', '2026-07-31',
                      if (as.Date(pp$SERIES_HORIZON_END) >= as.Date('2028-01-01')) '2028-01-01',
                      if (as.Date(pp$SERIES_HORIZON_END) >= as.Date('2027-08-15')) '2027-08-15',
                      if (as.Date(pp$SERIES_HORIZON_END) >= as.Date('2027-01-08')) '2027-01-08',
                      if (as.Date(pp$SERIES_HORIZON_END) >= as.Date('2027-02-09')) '2027-02-09',
                      if (as.Date(pp$SERIES_HORIZON_END) >= as.Date('2027-04-01')) '2027-04-01')

  # Tier 2 — discovered by the Ch99 effective_date/expiry offset scan, so they
  # appear only when data/timeseries holds FRESH caches for the owning revision.
  # have_ch99 only proves SOME ch99_*.rds exists, not that it is current, so a
  # stale or partial local scratch legitimately omits these. Allowed, not required.
  #   2025-06-01 / 2025-09-01 rate-less Ch99 heading expiries
  #   2027-01-10              §301 exclusions end + cranes/chassis turn on (rev_23
  #                           text; only when the horizon reaches it). Until rev_23
  #                           this was 2026-11-10, now rev_23's own edge.
  ch99_derived <- c('2025-06-01', '2025-09-01',
                    if (as.Date(pp$SERIES_HORIZON_END) >= as.Date('2027-01-10')) '2027-01-10')

  # Dates that must NEVER be minted: policy-dating a revision to its duty's
  # turn-on makes that date a real revision edge, and discover_boundaries drops
  # a mint that lands on an edge (owner_of returns NA there) because the
  # revision's own snapshot owns the date. Same invariant as
  # test_boundary_discovery.R and test_mint_equals_zeroing.R.
  #   2026-07-24 rev_13 (forced-labor §301 / §122 sunset)
  #   2026-08-15 rev_16 (quartz §201)
  #   2026-08-22 rev_17 (§338 Canada)
  #   2026-09-29 2026_rev_20 (pharma §232 turn-on; minted from
  #              boundary_overrides until rev_20 codified it)
  #   2026-11-10 2026_rev_23 (moved the §301 cranes/chassis turn-on to 2027-01-10)
  #   2026-12-04 2026_rev_24 (polysilicon §232 turn-on)
  #   2027-01-01 2027_basic (Nicaragua §301 step; refined-copper §232 turn-on)
  edge_owned <- c('2026-07-24', '2026-08-15', '2026-08-22', '2026-09-29',
                  '2026-11-10', '2026-12-04', '2027-01-01')

  emitted <- as.character(b$date)

  missing <- setdiff(config_derived, emitted)
  check(length(missing) == 0,
        paste0('every config/override-derived mint is present (missing: ',
               if (length(missing)) paste(missing, collapse = ', ') else 'none', ')'))

  unexpected <- setdiff(emitted, c(config_derived, ch99_derived))
  check(length(unexpected) == 0,
        paste0('no mint outside the known config + ch99 sets (unexpected: ',
               if (length(unexpected)) paste(unexpected, collapse = ', ') else 'none', ')'))

  leaked <- intersect(edge_owned, emitted)
  check(length(leaked) == 0,
        paste0('no mint on a date a revision edge already owns (leaked: ',
               if (length(leaked)) paste(leaked, collapse = ', ') else 'none', ')'))

  stale_caches <- setdiff(ch99_derived, emitted)
  if (length(stale_caches) > 0) {
    cat('  NOTE: ch99-offset mints absent (stale/partial local caches): ',
        paste(stale_caches, collapse = ', '),
        ' — rebuild data/timeseries to exercise them\n', sep = '')
  }
} else {
  cat('  SKIP: full mint-set assertion (no ch99 caches present)\n')
}

cat(sprintf('\nALL %d REAL-DATA TIMELINE ASSERTIONS PASSED\n', pass))
