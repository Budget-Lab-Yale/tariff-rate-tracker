# =============================================================================
# test_s232_annex_usmca.R — USMCA goods pay the metals annex duties in full
# =============================================================================
# U.S. note 16(b): the duties of headings 9903.82.02-.26 are collected "in
# addition to any special rate of duty", so USMCA does not reduce them. Runs the
# whole calculator on HTS 2026 rev_24 and compares Canada and Mexico with Chile,
# which gets no relief from any Section 232 program.
#
# Usage: Rscript tests/test_s232_annex_usmca.R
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

archive_dir <- here('data', 'hts_archives')
if (!file.exists(file.path(archive_dir, 'hts_2026_rev_24.json.gz'))) {
  cat('  SKIP: hts_2026_rev_24 archive not present\n')
  quit(status = 0)
}
CTY <- c(canada = '1220', mexico = '2010', chile = '3370')
pp <- suppressMessages(load_policy_params(use_policy_dates = TRUE))
trimmed_dir <- trim_hts_archive('2026_rev_24', c('74', '84', '8544', '8708', '99'),
                                archive_dir)
work <- tempfile('annex_usmca_')
dir.create(work)
invisible(capture.output(res <- suppressMessages(suppressWarnings(
  build_revision_snapshot(
    rev_id = '2026_rev_24', eff_date = as.Date('2026-12-04'), archive_dir = trimmed_dir,
    country_lookup = build_country_lookup(here('resources', 'census_codes.csv')),
    countries = unname(CTY),
    census_codes = tibble(Code = unname(CTY), Country = names(CTY)),
    output_dir = work, pp_build = pp)))))
snapshot <- readRDS(res$snapshot_path)
unlink(work, recursive = TRUE)

chile <- snapshot %>%
  filter(country == CTY[['chile']]) %>%
  select(hts10, chile_232 = rate_232)
usmca <- snapshot %>%
  filter(country != CTY[['chile']]) %>%
  inner_join(chile, by = 'hts10', relationship = 'many-to-one')
metals <- usmca %>% filter(!heading_program)

for (tier in c('annex_1a', 'annex_1b')) {
  rows <- metals %>% filter(s232_annex == tier)
  ok(near(rows$rate_232, rows$chile_232),
     paste0(tier, ': Canada and Mexico pay the same metals duty as Chile'))
}
copper <- metals %>% filter(substr(hts10, 1, 2) == '74', s232_annex == 'annex_1a')
ok(near(copper$rate_232, 0.50), 'copper articles pay 50%')
ok(any(copper$base_rate < copper$statutory_base_rate),
   'USMCA still removes the column-1 duty on them')

annex_3 <- metals %>% filter(s232_annex == 'annex_3', statutory_base_rate < 0.15)
ok(near(annex_3$base_rate + annex_3$rate_232, 0.15),
   'Annex III: column-1 duty plus metals duty is 15%, with or without USMCA')
ok(any(annex_3$rate_232 > annex_3$statutory_rate_232),
   'Annex III: the metals duty rises where USMCA lowers the column-1 duty')

annex_1c <- metals %>% filter(s232_annex == 'annex_1c')
ok(nrow(annex_1c) > 0 && all(annex_1c$rate_232 >= 0.15 & annex_1c$rate_232 <= 0.25) &&
     any(annex_1c$rate_232 < 0.25),
   'Annex I-C keeps its own USMCA rule (15% to 25%)')
auto_parts <- usmca %>% filter(heading_program, substr(hts10, 1, 4) == '8708', chile_232 > 0)
ok(nrow(auto_parts) > 0 && any(auto_parts$rate_232 < auto_parts$chile_232),
   'auto parts keep the USMCA exemption of their own program')

cat(sprintf('\n== SUMMARY: %d passed, %d failed ==\n', pass, fail))
if (fail > 0) quit(status = 1)
