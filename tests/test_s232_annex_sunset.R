# =============================================================================
# test_s232_annex_sunset.R — temporary Section 232 metals tiers expire 2027-12-31
# =============================================================================
# From 2028-01-01 the products of Annex I-C and Annex III move to Annex I-B. They
# must get everything that tier carries: the 25% rate, the UK's 15% rate on steel
# and aluminum articles, and the Russia aluminum surcharge. Lines that pay a
# heading program (autos, trucks, ...) keep that program's rate.
#
# Usage: Rscript tests/test_s232_annex_sunset.R
# =============================================================================

suppressPackageStartupMessages({
  library(tidyverse); library(here)
})
suppressMessages(source(here('src', 'pipeline', '00_build_timeseries.R')))
source(here('tests', 'helpers', 'trim_hts_archive.R'))

pass <- 0L; fail <- 0L
ok <- function(cond, msg) {
  if (isTRUE(cond)) { pass <<- pass + 1L; cat('  PASS: ', msg, '\n') }
  else { fail <<- fail + 1L; cat('  FAIL: ', msg, '\n') }
}
near <- function(x, y) length(x) > 0 && !anyNA(x) && all(abs(x - y) < 1e-9)

pp <- suppressMessages(load_policy_params(use_policy_dates = TRUE))
annexes <- pp$S232_ANNEXES$annexes
for (tier in c('annex_1c', 'annex_3')) {
  ok((as.Date(annexes[[tier]]$sunset_date) + 1) %in% pp$BOUNDARY_OVERRIDES,
     paste0(tier, ': the day after expiry is in boundary_overrides'))
}

archive_dir <- here('data', 'hts_archives')
if (!file.exists(file.path(archive_dir, 'hts_2026_rev_24.json.gz'))) {
  cat('  SKIP: hts_2026_rev_24 archive not present\n')
} else {
  trimmed_dir <- trim_hts_archive('2026_rev_24', c('84', '85', '87', '99'), archive_dir)
  CTY <- c(canada = '1220', uk = '4120', germany = '4280', russia = '4621', china = '5700')
  build <- function(date) {
    work <- tempfile('annex_sunset_')
    dir.create(work)
    on.exit(unlink(work, recursive = TRUE), add = TRUE)
    invisible(capture.output(res <- suppressMessages(suppressWarnings(
      build_revision_snapshot(
        rev_id = '2026_rev_24', eff_date = as.Date(date), archive_dir = trimmed_dir,
        country_lookup = build_country_lookup(here('resources', 'census_codes.csv')),
        countries = unname(CTY),
        census_codes = tibble(Code = unname(CTY), Country = names(CTY)),
        output_dir = work, pp_build = pp)))))
    readRDS(res$snapshot_path) %>% arrange(hts10, country)
  }
  last_day <- build('2027-12-31')
  expired  <- build('2028-01-01')
  ok(identical(last_day$hts10, expired$hts10) && identical(last_day$country, expired$country),
     'same product-country grid on both days')

  temporary <- last_day$s232_annex %in% c('annex_1c', 'annex_3')
  heading   <- expired$heading_program %in% TRUE
  moved     <- temporary & !heading
  from      <- function(country) moved & expired$country == CTY[[country]]
  ok(all(c('annex_1c', 'annex_3') %in% last_day$s232_annex), 'both tiers are live on 2027-12-31')
  ok(all(expired$s232_annex[temporary] == 'annex_1b'), 'both tiers are in Annex I-B on 2028-01-01')

  metal <- classify_s232_metal_type(expired$hts10, load_annex_products(as.Date('2028-01-01')),
                                    load_hts10_transfers())
  ok(near(expired$rate_232[from('china')], 0.25), 'China: 25%')
  ok(all(expired$rate_232[from('germany')] <= 0.25 + 1e-9) &&
       all(expired$rate_232[from('germany')] >= last_day$rate_232[from('germany')]),
     'Germany: at most 25% (aircraft use is exempt) and never below its 2027 rate')
  ok(near(expired$rate_232[from('uk') & metal %in% c('steel', 'aluminum')], 0.15),
     'UK steel and aluminum articles: 15%')
  ok(any(abs(expired$rate_232[from('russia')] - 2) < 1e-9),
     'Russia aluminum articles: 200% surcharge survives')
  ok(near(expired$rate_232[temporary & heading], last_day$rate_232[temporary & heading]) ||
       !any(temporary & heading),
     'heading-program lines keep their own rate')
  same_tier <- !temporary & !(last_day$s232_annex %in% 'annex_refined_copper')
  ok(identical(last_day$rate_232[same_tier], expired$rate_232[same_tier]),
     'no other product changes its Section 232 rate')
}

cat(sprintf('\n== SUMMARY: %d passed, %d failed ==\n', pass, fail))
if (fail > 0) quit(status = 1)
