# =============================================================================
# Tests: discover_boundaries() / build_boundary_mints() (unified timeline / P2-1)
# =============================================================================
# Pure-logic gate for the mintable-boundary discovery (src/model/timeline.R) and the
# idempotency of the minting wrapper (src/pipeline/00_build_timeseries.R). Uses the live
# policy params + the cached ch99_<rev>.rds parses in data/timeseries; the Ch99
# scan assertions skip_test when those caches are absent (config + §232-exemption
# boundaries still resolve without them).
#
# Verified mintable set on the production policy grid (2026-06-25):
#   2025-03-12  owner rev_4        §232 metal country-exemption expiry  [s232 expiry]
#   2025-06-01  owner rev_13       Ch99 rate-less heading expiry (+1)    [ch99 expiry]
#   2025-09-01  owner rev_20       Ch99 rate-less heading expiry (+1)    [ch99 expiry]
#   2025-11-14  owner rev_29       Swiss/Liechtenstein floor starts      [config]
#   2026-02-20  owner 2026_rev_3   IEEPA invalidation (SCOTUS)           [config]
#   2026-04-01  owner 2026_rev_4   Swiss/Liechtenstein floor expires     [config]
# 2026-09-29 (pharma §232 turn-on) was minted from boundary_overrides, owner
# 2026_rev_10, until HTS 2026 rev_20 was policy-dated to it; it is now a real
# revision edge.
# 2026-11-10 (§301 cranes/chassis turn-on under rev_10-rev_22 text) is no longer a
# boundary: HTS 2026 rev_23 (effective 2026-11-10) moved that turn-on to 2027-01-10,
# so 2026-11-10 is now a real revision edge. 2027-01-10 mints, owner 2027_basic.
# 2027-01-01 (refined-copper §232 and Nicaragua §301) is 2027_basic's own edge.
# Edge-coincident boundaries that must NOT mint: 2025-05-03 (auto parts = rev_11
# edge), 2025-04-09 (Phase-1 country rates = rev_8 edge), 2026-04-06 (§232 annex =
# 2026_rev_5 edge). S122 and Swiss expiries mint on their first dead days.
#
# Usage: Rscript tests/test_boundary_discovery.R
# =============================================================================

suppressPackageStartupMessages({ library(here); library(dplyr) })
source(here('src', 'core', 'helpers.R'))               # loads tidyverse + timeline.R
source(here('src', 'pipeline', '00_build_timeseries.R'))   # build_boundary_mints

pass <- 0L; skip <- 0L
check <- function(cond, msg) {
  if (!isTRUE(cond)) stop('FAILED: ', msg, call. = FALSE)
  pass <<- pass + 1L; cat('  ok:', msg, '\n')
}
note_skip <- function(msg) { skip <<- skip + 1L; cat('  SKIP:', msg, '\n') }

snapshot_dir <- here('data', 'timeseries')
pp <- load_policy_params(use_policy_dates = TRUE)
rd <- load_revision_dates(use_policy_dates = TRUE)
real_revs <- rd$revision[!grepl('^(sched_|bnd_)', rd$revision)]
have_ch99 <- all(file.exists(file.path(snapshot_dir, paste0('ch99_', real_revs, '.rds'))))

b <- discover_boundaries(rd, snapshot_dir, pp,
                         overrides = pp$BOUNDARY_OVERRIDES,
                         horizon = pp$SERIES_HORIZON_END)
cat('\ndiscover_boundaries returned ', nrow(b), ' boundary/ies:\n', sep = '')
if (nrow(b)) print(as.data.frame(b[, c('date', 'owner_rev', 'revision', 'source')]))

emitted   <- as.character(b$date)
owner_of  <- function(d) b$owner_rev[match(as.Date(d), b$date)]
src_of    <- function(d) b$source[match(as.Date(d), b$date)]

# --- Shape -------------------------------------------------------------------
check(all(c('date', 'owner_rev', 'revision', 'source') %in% names(b)),
      'discover_boundaries returns date/owner_rev/revision/source')
check(is.character(b$revision) && all(startsWith(b$revision, 'bnd_')),
      'every boundary id is bnd_-prefixed')
check(!any(duplicated(b$date)), 'one row per date (deduped)')
check(identical(b$date, sort(b$date)), 'boundaries sorted by date')
check(all(b$revision == paste0('bnd_', format(b$date, '%Y-%m-%d'))),
      'id == bnd_<ISO date>')

# --- §232 country-exemption expiry (2025-03-12) — needs only policy params ----
check('2025-03-12' %in% emitted, '2025-03-12 (§232 metal-exemption expiry) is discovered')
check(identical(owner_of('2025-03-12'), 'rev_4'),
      '2025-03-12 owner resolves to rev_4 (interval [03-07..03-13])')
check(grepl('s232_exemption_expiry', src_of('2025-03-12')),
      '2025-03-12 sourced from §232 exemption expiry')

# --- IEEPA invalidation (2026-02-20, policy grid) — config setdiff ------------
check('2026-02-20' %in% emitted, '2026-02-20 (IEEPA invalidation) is discovered')
check(identical(owner_of('2026-02-20'), '2026_rev_3'),
      '2026-02-20 owner resolves to 2026_rev_3 (interval [02-07..02-23])')

# --- Swiss framework effective date (2025-11-14) ------------------------------
check('2025-11-14' %in% emitted, '2025-11-14 (Swiss/Liechtenstein floor start) is discovered')
check(identical(owner_of('2025-11-14'), 'rev_29'),
      '2025-11-14 owner resolves to rev_29')

# --- Expiry boundaries --------------------------------------------------------
# 2026-07-24 (s122 first dead day + forced-labor turn-on) is edge-coincident
# with rev_13's policy_effective_date, so it must NOT mint a duplicate
# boundary: rev_13's own snapshot owns the date and enforces both the s122
# sunset (date-gated, expiry 07-23) and the forced-labor turn-on (rates read
# off its codified 9903.05.20-.84 headings).
check(!('2026-07-24' %in% emitted) &&
        any(rd$effective_date == as.Date('2026-07-24')),
      'S122/forced-labor date (2026-07-24) is a real revision edge (rev_13 policy date), not a duplicate boundary')
check(!('2026-02-07' %in% emitted) &&
        any(rd$effective_date == as.Date('2026-02-07')),
      'Solar Section 201 first dead day is a real revision edge, not a duplicate boundary')
check(!('2026-09-29' %in% emitted) &&
        any(rd$effective_date == as.Date('2026-09-29')),
      'Pharma Section 232 date (2026-09-29) is a real revision edge (2026_rev_20 policy date), not a duplicate boundary')
check(!('2026-12-04' %in% emitted) &&
        any(rd$effective_date == as.Date('2026-12-04')),
      'Polysilicon Section 232 date (2026-12-04) is a real revision edge (2026_rev_24 policy date), not a duplicate boundary')
check(!('2027-01-01' %in% emitted) &&
        any(rd$effective_date == as.Date('2027-01-01')),
      'Refined-copper/Nicaragua date (2027-01-01) is a real revision edge (2027_basic), not a duplicate boundary')
check('2026-04-01' %in% emitted,
      'Swiss first-dead-day boundary (2026-04-01) is minted')
check(identical(owner_of('2026-04-01'), '2026_rev_4'),
      '2026-04-01 owner resolves to 2026_rev_4')

# --- Edge-coincident config dates must NOT mint -------------------------------
for (edge in c('2025-04-09', '2026-04-06')) {
  check(!(edge %in% emitted),
        paste0(edge, ' (edge-coincident with a real revision) is NOT minted'))
}

# --- Ch99-offset scan (needs the cached parses) -------------------------------
if (have_ch99) {
  # HTS 2026 rev_23 (effective 2026-11-10) moved the §301 cranes/chassis turn-on
  # (9903.91.12-.16) to 2027-01-10 and extended the 9903.88.69/.70 exclusions
  # through 2027-01-09. 2026-11-10 is now rev_23's own edge, so it must not mint;
  # 2027-01-10 mints only when the series horizon reaches it.
  check(!('2026-11-10' %in% emitted) &&
          any(rd$effective_date == as.Date('2026-11-10')),
        '2026-11-10 is a real revision edge (rev_23), not a minted boundary')
  horizon <- as.Date(pp$SERIES_HORIZON_END)
  if (horizon >= as.Date('2027-01-10')) {
    check('2027-01-10' %in% emitted && identical(owner_of('2027-01-10'), '2027_basic'),
          '2027-01-10 (§301 exclusions end, cranes/chassis turn on) minted, owner 2027_basic')
  } else {
    check(!('2027-01-10' %in% emitted), '2027-01-10 lies past the horizon and is not minted')
  }
  # Ch99 rate-less heading expiries (expiry-mirror scan): state flips on expiry+1.
  check(identical(owner_of('2025-06-01'), 'rev_13') && grepl('ch99_expiry', src_of('2025-06-01')),
        '2025-06-01 (Ch99 heading expiry) discovered, owner rev_13')
  check(identical(owner_of('2025-09-01'), 'rev_20') && grepl('ch99_expiry', src_of('2025-09-01')),
        '2025-09-01 (Ch99 heading expiry) discovered, owner rev_20')
  check(!('2025-05-03' %in% emitted),
        '2025-05-03 (auto parts = rev_11 edge) is NOT minted')
  # On the production grid exactly these boundaries are mintable (incl. the
  # two Ch99 rate-less heading expiries 2025-06-01 / 2025-09-01).
  #
  # Six dates are deliberately NOT here, all the same pattern: policy-dating a
  # revision to its duty's legal turn-on makes that date a real revision edge, so
  # discover_boundaries drops the mint (owner_of returns NA on edges) and the
  # revision's own snapshot owns the date.
  #   2026-07-24  rev_13 (forced-labor §301)   — see the "not a duplicate
  #                                               boundary" check above
  #   2026-08-15  rev_16 (quartz §201)         — would otherwise mint from the
  #                                               s201_quartz program window
  #   2026-08-22  rev_17 (§338 Canada)         — was bnd_2026-08-19 until PP
  #                                               11056 moved the turn-on
  #   2026-09-29  rev_20 (pharma §232)         — minted from boundary_overrides
  #                                               until rev_20 codified it
  #   2026-12-04  rev_24 (polysilicon §232)    — minted from boundary_overrides
  #                                               until rev_24 codified it
  #   2027-01-01  2027_basic (Nicaragua §301   — minted from boundary_overrides
  #               codified; refined copper       until the 2027 edition; copper
  #               still from config)             is still not in the HTS
  # All six remain listed in boundary_overrides; that is harmless and is the
  # established convention (2026-07-24 has been listed since rev_13 landed).
  expected <- c('2025-03-12', '2025-06-01', '2025-09-01', '2025-11-14',
                '2026-02-20', '2026-04-01', '2026-07-22',
                '2026-07-31',
                # Refined-copper §232 step from 15% to 30%.
                if (as.Date(pp$SERIES_HORIZON_END) >= as.Date('2028-01-01')) '2028-01-01',
                if (as.Date(pp$SERIES_HORIZON_END) >= as.Date('2027-08-15')) '2027-08-15',
                if (as.Date(pp$SERIES_HORIZON_END) >= as.Date('2027-01-10')) '2027-01-10',
                # Assumed start of the 35% §232 duty on Canadian autos.
                if (as.Date(pp$SERIES_HORIZON_END) >= as.Date('2027-01-08')) '2027-01-08',
                if (as.Date(pp$SERIES_HORIZON_END) >= as.Date('2027-02-09')) '2027-02-09',
                # Start date of the ec301_* scenarios; no rate change in actual.
                if (as.Date(pp$SERIES_HORIZON_END) >= as.Date('2027-04-01')) '2027-04-01')
  check(setequal(emitted, expected),
        paste0('exactly {', paste(expected, collapse = ', '), '} discovered on the live grid'))
  check(all(!is.na(b$owner_rev)),
        'each discovered boundary maps to an owner (no silent missing-mint)')
} else {
  note_skip('Ch99 scan assertions (no ch99_<rev>.rds in data/timeseries)')
}

# --- Owner is always interior to a real interval ------------------------------
real <- rd %>% filter(!grepl('^(sched_|bnd_)', revision)) %>% arrange(effective_date)
iv <- real %>% transmute(revision,
                         vf = as.Date(effective_date),
                         vu = lead(as.Date(effective_date)) - 1) %>%
  mutate(vu = if_else(is.na(vu), pp$SERIES_HORIZON_END, vu))
for (i in seq_len(nrow(b))) {
  row <- iv[iv$revision == b$owner_rev[i], ]
  check(nrow(row) == 1 && row$vf < b$date[i] && b$date[i] <= row$vu,
        paste0(b$revision[i], ' is strictly interior to owner ', b$owner_rev[i],
               ' [', row$vf, '..', row$vu, ']'))
}

# --- Idempotency: build_boundary_mints skips ids already in rev_dates ----------
# Pre-seed rev_dates with the discovered bnd_ rows; minting must then be a no-op
# (no recompute, rev_dates returned unchanged). Exercises the skip path WITHOUT
# triggering an expensive build_revision_snapshot.
if (nrow(b) > 0) {
  rd_seeded <- bind_rows(rd, tibble(revision = b$revision, effective_date = b$date))
  out <- build_boundary_mints(rd_seeded, b, pp, snapshot_dir,
                              country_lookup = NULL, countries = NULL,
                              census_codes = NULL,
                              archive_dir = here('data', 'hts_archives'))
  check(nrow(out) == nrow(rd_seeded) && all(out$revision == rd_seeded$revision),
        'build_boundary_mints is idempotent (all ids present => no-op, no recompute)')
}

# --- Empty/degenerate inputs --------------------------------------------------
empty_b <- discover_boundaries(rd, tempfile(), policy_params = NULL,
                               horizon = as.Date('2026-12-31'))
check(nrow(empty_b) == 0,
      'no policy params + no ch99 caches => empty boundary set')
check(identical(build_boundary_mints(rd, empty_b, pp, snapshot_dir,
                                     country_lookup = NULL, countries = NULL,
                                     census_codes = NULL)$revision, rd$revision),
      'build_boundary_mints on empty boundaries returns rev_dates unchanged')

cat(sprintf('\nALL %d BOUNDARY-DISCOVERY ASSERTIONS PASSED (%d skipped)\n', pass, skip))
