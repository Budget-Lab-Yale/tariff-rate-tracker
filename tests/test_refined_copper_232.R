# =============================================================================
# test_refined_copper_232.R — Section 232 refined copper (effective 2027-01-01)
# =============================================================================
# Proclamation of 2026-12-30, "Further Strengthening Actions Taken to Adjust
# Imports of Copper": heading 9903.82.27, +15% from 2027-01-01 and +30% from
# 2028-01-01 on seven HTS-8 lines of heading 7403, for every origin. Checks the
# dated annex rows, the rate schedule, the minted start date, and the whole
# calculator on the real HTS 2026 rev_24 archive.
#
# Usage: Rscript tests/test_refined_copper_232.R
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

REFINED <- c('74031100', '74031200', '74031300', '74031900',
             '74032100', '74032200', '74032901')
pp <- suppressMessages(load_policy_params(use_policy_dates = TRUE))
schedule <- pp$S232_ANNEXES$annexes$annex_refined_copper$rate_schedule

cat('\n== rate schedule ==\n')
ok(scheduled_rate(schedule, '2026-12-31') == 0, '2026-12-31: 0')
ok(scheduled_rate(schedule, '2027-01-01') == 0.15, '2027-01-01: 15%')
ok(scheduled_rate(schedule, '2027-12-31') == 0.15, '2027-12-31: 15%')
ok(scheduled_rate(schedule, '2028-01-01') == 0.30, '2028-01-01: 30%')
ok(inherits(try(scheduled_rate(NULL, '2027-01-01'), silent = TRUE), 'try-error'),
   'a missing schedule stops instead of returning 0')

cat('\n== product scope ==\n')
tier_on <- function(codes, date) {
  classify_s232_annex(codes, load_annex_products(as.Date(date)))
}
ok(all(tier_on(paste0(REFINED, '00'), '2027-01-01') == 'annex_refined_copper'),
   'the seven annex lines are in scope on 2027-01-01')
ok(all(is.na(tier_on(paste0(REFINED, '00'), '2026-12-31'))),
   'and unclassified the day before')
ok(all(is.na(tier_on(c('7401000000', '7402000000', '7404003020', '7405006030'),
                     '2027-01-01'))),
   'mattes, unrefined copper, scrap and master alloys stay out of scope')
ok(identical(tier_on('7408113000', '2027-01-01'), 'annex_1a'),
   'copper wire keeps its 50% tier')

cat('\n== start dates ==\n')
ok(all(as.Date(names(schedule)) %in% pp$BOUNDARY_OVERRIDES),
   'every schedule step is in boundary_overrides')

cat('\n== whole calculator on HTS 2026 rev_24 ==\n')
archive_dir <- here('data', 'hts_archives')
if (!file.exists(file.path(archive_dir, 'hts_2026_rev_24.json.gz'))) {
  cat('  SKIP: hts_2026_rev_24 archive not present\n')
} else {
  # Only the chapters the checks read, to keep three builds quick: 74 (copper),
  # 84 (Annex I-B / I-C / III lines), 99 (additional duties).
  trimmed_dir <- trim_hts_archive('2026_rev_24', c('74', '84', '99'), archive_dir)
  CTY <- c(chile = '3370', canada = '1220', uk = '4120', china = '5700')
  build <- function(date) {
    work <- tempfile('refined_copper_')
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
  step   <- build('2028-01-01')
  is_refined <- substr(after$hts10, 1, 8) %in% REFINED

  ok(identical(before$hts10, after$hts10) && identical(before$country, after$country),
     'same product-country grid on both days')
  ok(n_distinct(substr(after$hts10[is_refined], 1, 8)) == length(REFINED),
     'all seven lines are in the archive')
  ok(near(before$rate_232[is_refined], 0), '2026-12-31: no Section 232 duty')
  ok(near(after$rate_232[is_refined], 0.15),
     '2027-01-01: 15% for every origin, incl. Canada (no USMCA relief) and the UK')
  ok(near(after$statutory_rate_232[is_refined], 0.15), 'statutory layer also 15%')
  ok(near(step$rate_232[is_refined], 0.30), '2028-01-01: 30%')
  ok(near((after$total_additional - before$total_additional)[is_refined], 0.15),
     'the duty adds to the total in full; nothing else on these lines moves')
  china <- is_refined & after$country == CTY[['china']]
  ok(all(after$rate_301[china] > 0) &&
       identical(after$rate_301[china], before$rate_301[china]),
     'China keeps paying its Section 301 duty on top')
  expired <- before$s232_annex %in% c('annex_1c', 'annex_3')
  ok(any(expired) && all(step$s232_annex[expired] == 'annex_1b') && !anyNA(step$rate_232),
     '2028-01-01: Annex I-C and III lines move to I-B, and no other row loses its rate')
  ok(identical(before$rate_232[!is_refined], after$rate_232[!is_refined]),
     'no other product changes its Section 232 rate on 2027-01-01')
}

cat('\n== HTS text agrees with the schedule once codified ==\n')
rd <- suppressMessages(load_revision_dates(use_policy_dates = TRUE)) %>%
  filter(effective_date >= as.Date('2027-01-01'))
codified <- FALSE
for (i in seq_len(nrow(rd))) {
  path <- tryCatch(resolve_json_path(rd$revision[i], archive_dir), error = function(e) NULL)
  if (is.null(path)) next
  heading <- suppressMessages(parse_chapter99(path)) %>% filter(ch99_code == '9903.82.27')
  if (nrow(heading) == 0) next
  codified <- TRUE
  ok(near(heading$rate, scheduled_rate(schedule, rd$effective_date[i])),
     paste0(rd$revision[i], ': heading 9903.82.27 matches the schedule'))
}
if (!codified) cat('  SKIP: no archived revision carries heading 9903.82.27 yet\n')

cat(sprintf('\n== SUMMARY: %d passed, %d failed ==\n', pass, fail))
if (fail > 0) quit(status = 1)
