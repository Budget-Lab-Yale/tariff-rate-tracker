# =============================================================================
# test_canada_autos_232.R — Section 232 autos: Canada at 35%
# =============================================================================
# Proclamation of 2026-12-31: 35% on listed passenger vehicles and core parts of
# Canada; USMCA-qualifying goods owe it on non-US content only (vehicles already
# did; core parts were exempt). Light trucks and other parts stay at 25%.
#
# Usage: Rscript tests/test_canada_autos_232.R
# =============================================================================

suppressPackageStartupMessages({ library(tidyverse); library(here) })
suppressMessages(source(here('src', 'pipeline', '00_build_timeseries.R')))
source(here('tests', 'helpers', 'trim_hts_archive.R'))

pass <- 0L; fail <- 0L
ok <- function(cond, msg) {
  if (isTRUE(cond)) { pass <<- pass + 1L; cat('  PASS: ', msg, '\n') }
  else { fail <<- fail + 1L; cat('  FAIL: ', msg, '\n') }
}
near <- function(x, y) length(x) > 0 && !anyNA(x) && all(abs(x - y) < 1e-9)

pp <- suppressMessages(load_policy_params(use_policy_dates = TRUE))
cfg <- pp$section_232_canada_autos
start <- as.Date(cfg$effective_date)

cat('\n== configuration ==\n')
ok(start %in% as.Date(pp$BOUNDARY_OVERRIDES), 'the start date is in boundary_overrides')
ok(is.null(resolve_canada_autos(cfg, '8703230120', start - 1)), 'off the day before')

cat('\n== comparison scenarios ==\n')
on_date <- '2027-04-01'
copper_rate <- function(p) scheduled_rate(
  p$section_232_annexes$annexes$annex_refined_copper$rate_schedule, on_date)
expected <- tribble(
  ~scenario,            ~copper, ~canada,
  'no_copper_ca_autos', 0,       FALSE,
  'copper_only',        0.15,    FALSE,
  'ca_autos_only',      0,       TRUE,
  'copper30_ca_autos',  0.30,    TRUE)
for (i in seq_len(nrow(expected))) {
  p <- suppressMessages(load_policy_params(use_policy_dates = TRUE,
                                           scenario = expected$scenario[i]))
  canada_on <- !is.null(resolve_canada_autos(p$section_232_canada_autos, '8703230120', on_date))
  raw <- p$S232_ANNEXES$annexes$annex_refined_copper$rate_schedule
  ok(near(copper_rate(p), expected$copper[i]) && canada_on == expected$canada[i] &&
       (is.null(raw) || near(scheduled_rate(raw, on_date), expected$copper[i])),
     paste0(expected$scenario[i], ': the intended duties are on'))
}

archive_dir <- here('data', 'hts_archives')
if (!file.exists(file.path(archive_dir, 'hts_2026_rev_24.json.gz'))) {
  cat('  SKIP: hts_2026_rev_24 archive not present\n')
} else {
  cat('\n== whole calculator on HTS 2026 rev_24 ==\n')
  trimmed_dir <- trim_hts_archive('2026_rev_24', c('7403', '84', '85', '87', '99'),
                                  archive_dir)
  CTY <- c(canada = '1220', mexico = '2010', japan = '5880', brazil = '3510', peru = '3330')
  build <- function(date, params = pp) {
    work <- tempfile('canada_autos_'); dir.create(work)
    on.exit(unlink(work, recursive = TRUE), add = TRUE)
    invisible(capture.output(res <- suppressMessages(suppressWarnings(
      build_revision_snapshot(
        rev_id = '2026_rev_24', eff_date = as.Date(date), archive_dir = trimmed_dir,
        country_lookup = build_country_lookup(here('resources', 'census_codes.csv')),
        countries = unname(CTY),
        census_codes = tibble(Code = unname(CTY), Country = names(CTY)),
        output_dir = work, pp_build = params)))))
    readRDS(res$snapshot_path) %>% arrange(hts10, country)
  }
  before <- build(start - 1)
  after  <- build(start)
  listed <- resolve_canada_autos(cfg, after$hts10, start)
  ca <- after$country == CTY[['canada']]
  vehicle <- ca & after$hts10 %in% listed$vehicles
  core    <- ca & after$hts10 %in% listed$core_parts
  rebate  <- pp$auto_rebate$rebate_rate * pp$auto_rebate$us_assembly_share
  full    <- cfg$rate - rebate

  ok(identical(before$hts10, after$hts10) && identical(before$country, after$country),
     'same product-country grid on both days')
  prefixes <- read_csv(here(cfg$products_file), comment = '#',
                       col_types = cols(.default = 'c'))$hts_prefix
  ok(all(map_lgl(prefixes, ~ any(startsWith(after$hts10, .x)))),
     'every annex line exists in the archive')
  ok(near(after$statutory_rate_232[vehicle | core], full), 'statutory rate is 35% less the rebate')
  ok(near(after$rate_232[vehicle] / before$rate_232[vehicle], full / (0.25 - rebate)),
     'vehicles: same non-US-content base, higher rate')
  ok(all(after$rate_232[core] >= full * (1 - cfg$core_parts_us_content_share) - 1e-9) &&
       all(after$rate_232[core] <= full + 1e-9),
     'core parts: between 35% on non-US content and 35% on full value')
  ok(any(before$rate_232[core] < 0.01), 'some core parts were exempt under USMCA before')
  ok(identical(before$rate_232[!(vehicle | core)], after$rate_232[!(vehicle | core)]),
     'nothing else moves: light trucks, other parts, batteries for storage, Mexico, Japan')
  ok(any(ca & startsWith(after$hts10, '8704') & after$rate_232 > 0), 'light trucks are in the check')
  ok(near((after$total_rate - before$total_rate)[vehicle | core],
          (after$rate_232 - before$rate_232)[vehicle | core]),
     'the increase passes to the total in full')

  cat('\n== with both duties off, copper returns to its 2026 treatment ==\n')
  pp_off <- suppressMessages(load_policy_params(use_policy_dates = TRUE,
                                                scenario = 'no_copper_ca_autos'))
  off <- build(start, pp_off)
  dec <- build('2026-12-31')
  copper <- startsWith(off$hts10, '7403')
  ok(any(after$rate_232[copper] > 0) && near(off$rate_232[copper], 0), 'the copper duty is gone')
  ok(near(off$total_rate[copper] - dec$total_rate[copper], 0),
     'every duty on refined copper matches 2026-12-31, forced-labor and Brazil included')
  ok(near(off$rate_232[vehicle | core] - before$rate_232[vehicle | core], 0),
     'Canadian autos match the day before the increase')
}

cat(sprintf('\n== SUMMARY: %d passed, %d failed ==\n', pass, fail))
if (fail > 0) quit(status = 1)
