# =============================================================================
# test_s232_annex_usmca.R — USMCA goods pay the metals annex duties in full,
# except vehicle parts; storage batteries are not auto parts
# =============================================================================
# U.S. note 16(b): the duties of headings 9903.82.02-.26 are collected "in
# addition to any special rate of duty", so USMCA does not reduce them. Runs the
# whole calculator on HTS 2026 rev_24 and compares Canada and Mexico with Chile,
# which gets no relief from any Section 232 program. Heading 8708 parts off the
# auto- and truck-parts lists do get USMCA relief (notes 33(h)(i), 38(k)).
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
trimmed_dir <- trim_hts_archive('2026_rev_24', c('74', '84', '8507', '8544', '8708', '99'),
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
vehicle_parts <- usmca %>%
  filter(!heading_program, substr(hts10, 1, 4) == '8708',
         s232_annex %in% c('annex_1b', 'annex_3'))
metals <- usmca %>% filter(!heading_program, substr(hts10, 1, 4) != '8708')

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

# Vehicle parts in the metals annex, off the auto- and truck-parts lists
for (tier in c('annex_1b', 'annex_3')) {
  rows <- vehicle_parts %>% filter(s232_annex == tier)
  ok(nrow(rows) > 0 && all(rows$rate_232 <= rows$chile_232 + 1e-9) &&
       any(rows$rate_232 < 0.5 * rows$chile_232),
     paste0('8708 parts in ', tier, ': USMCA reduces the duty'))
}
mixed <- vehicle_parts %>% filter(statutory_base_rate > 0)
ok(near(mixed$rate_232 / mixed$statutory_rate_232, mixed$base_rate / mixed$statutory_base_rate),
   '8708 parts: the Section 232 duty falls by the USMCA share, like the column-1 duty')
chile_parts <- snapshot %>%
  filter(country == CTY[['chile']], !heading_program, substr(hts10, 1, 4) == '8708',
         s232_annex == 'annex_1b')
ok(near(chile_parts$rate_232, 0.25), '8708 parts from Chile still pay 25%')

# Lithium-ion batteries: storage systems are not vehicle parts (note 33(h)(ii))
batteries <- snapshot %>% filter(substr(hts10, 1, 6) == '850760')
storage <- batteries %>% filter(hts10 == '8507600030')
others <- batteries %>% filter(hts10 != '8507600030', country == CTY[['chile']])
ok(nrow(storage) == length(CTY) && near(storage$rate_232, 0) && !any(storage$heading_program),
   'storage batteries pay no auto-parts duty')
ok(nrow(others) > 0 && all(others$heading_program) &&
     near(others$rate_232, others$statutory_rate_232) && all(others$rate_232 > 0.2),
   'other lithium-ion batteries still pay the auto-parts duty')
ok(near(storage$rate_s301fl[storage$country == CTY[['chile']]], 0.125),
   'storage batteries pay the forced-labor Section 301 duty in full instead (12.5% for Chile)')

cat(sprintf('\n== SUMMARY: %d passed, %d failed ==\n', pass, fail))
if (fail > 0) quit(status = 1)
