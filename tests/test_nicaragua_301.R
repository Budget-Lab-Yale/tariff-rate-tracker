# =============================================================================
# test_nicaragua_301.R — Section 301 Nicaragua duty (10% from 2027-01-01)
# =============================================================================
# USTR notice 90 FR 60850: heading 9903.89.01 / U.S. note 29, on all products of
# Nicaragua except goods originating under CAFTA-DR: 0% in 2026, 10% from
# 2027-01-01, 15% from 2028-01-01. Checks the schedule against the archived HTS
# text, the scenario switch, and the whole calculator on HTS 2026 rev_24.
#
# Usage: Rscript tests/test_nicaragua_301.R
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

NI <- '2190'
pp <- suppressMessages(load_policy_params(use_policy_dates = TRUE))
schedule <- pp$section_301_nicaragua$rate_schedule

cat('\n== rate schedule (note 29(b)) ==\n')
ok(scheduled_rate(schedule, '2025-12-31') == 0, '2025-12-31: 0')
ok(scheduled_rate(schedule, '2026-12-31') == 0, '2026-12-31: 0')
ok(scheduled_rate(schedule, '2027-01-01') == 0.10, '2027-01-01: 10%')
ok(scheduled_rate(schedule, '2028-01-01') == 0.15, '2028-01-01: 15%')
ok(all(as.Date(c('2027-01-01', '2028-01-01')) %in% pp$BOUNDARY_OVERRIDES),
   'both steps are in boundary_overrides')

cat('\n== scenario switch ==\n')
pp_off <- pp
pp_off$disabled_authorities <- 'section_301_nicaragua'
off <- apply_counterfactual_inputs(
  tibble(ch99_code = '9903.88.01', authority = 'section_301'), policy_params = pp_off)
ok(is.null(off$policy_params$section_301_nicaragua), 'the duty can be removed on its own')
ok(nrow(off$ch99_data) == 1, 'removing it leaves the China headings in place')

archive_dir <- here('data', 'hts_archives')
if (!file.exists(file.path(archive_dir, 'hts_2026_rev_24.json.gz'))) {
  cat('  SKIP: hts_2026_rev_24 archive not present\n')
} else {
  cat('\n== HTS text agrees with the schedule ==\n')
  # The latest archive, plus any dated 2027 or later.
  rd <- suppressMessages(load_revision_dates(use_policy_dates = TRUE)) %>%
    filter(revision == '2026_rev_24' | effective_date >= as.Date('2027-01-01'))
  for (i in seq_len(nrow(rd))) {
    heading <- suppressMessages(
      parse_chapter99(resolve_json_path(rd$revision[i], archive_dir))) %>%
      filter(ch99_code == '9903.89.01')
    ok(nrow(heading) == 1 &&
         near(heading$rate, scheduled_rate(schedule, rd$effective_date[i])),
       paste0(rd$revision[i], ': heading 9903.89.01 matches the schedule'))
  }

  cat('\n== whole calculator on HTS 2026 rev_24 ==\n')
  CTY <- c(nicaragua = NI, honduras = '2150', china = '5700')
  # 09 coffee, 61 knit apparel, 71 gold, 7326 a Section 232 steel derivative.
  trimmed_dir <- trim_hts_archive('2026_rev_24', c('09', '61', '71', '7326', '9802', '99'),
                                  archive_dir)
  build <- function(date) {
    work <- tempfile('nicaragua_')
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
  before <- build('2026-12-31')
  after  <- build('2027-01-01')
  ni <- after$country == NI
  hs2 <- substr(after$hts10, 1, 2)
  goods <- ni & hs2 != '98'

  ok(identical(before$hts10, after$hts10) && identical(before$country, after$country),
     'same product-country grid on both days')
  ok(near(before$rate_301[ni], 0), '2026-12-31: no duty')
  ok(near(after$statutory_rate_301[goods], 0.10), '2027-01-01: statutory 10% on every good')
  share_61 <- load_mfn_exemption_shares() %>%
    filter(hs2 == '61', cty_code == NI) %>% pull(exemption_share)
  ok(near(after$rate_301[ni & hs2 == '61'], 0.10 * (1 - share_61)),
     sprintf('knit apparel pays 10%% on the %.0f%% not claiming CAFTA-DR', 100 * (1 - share_61)))
  ok(near(after$rate_301[ni & hs2 %in% c('09', '71')], 0),
     'coffee and gold are assumed to claim CAFTA-DR')
  metals <- ni & hs2 == '73' & after$rate_232 > 0
  ok(any(metals) && all(after$rate_301[metals] > 0) &&
       near((after$total_additional - before$total_additional)[metals],
            after$rate_301[metals]),
     'Section 232 goods pay it too, added in full')
  ok(near(after$rate_s301fl[ni], before$rate_s301fl[ni]),
     'the forced-labor duty on Nicaragua is unchanged')
  ok(identical(after$rate_301[!ni], before$rate_301[!ni]) &&
       identical(after$total_rate[!ni], before$total_rate[!ni]),
     'Honduras and China are unchanged')
}

cat('\n== quality report ==\n')
source(here('src', 'io', 'quality_report.R'))
ok(setequal(expected_s301_countries(pp), c('5700', NI)),
   'the duty is expected in rate_301, so it is not reported as an anomaly')
ok(identical(expected_s301_countries(NULL), '5700'), 'without settings only China is expected')

cat(sprintf('\n== SUMMARY: %d passed, %d failed ==\n', pass, fail))
if (fail > 0) quit(status = 1)
