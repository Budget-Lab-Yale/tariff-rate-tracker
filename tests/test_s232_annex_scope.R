# =============================================================================
# test_s232_annex_scope.R — which goods pay the metals annex duties
# =============================================================================
# Runs the whole calculator on HTS 2026 rev_24. Two rules (issue #13):
#   * Only goods listed in U.S. note 16(c) pay. A pre-annex derivative code that
#     is on no list pays nothing, and a renumbered code follows the retired code
#     it replaces.
#   * The note-35 aircraft exemption covers goods for use in civil aircraft, not
#     every good on the lines it names.
#
# Usage: Rscript tests/test_s232_annex_scope.R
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
CTY <- c(chile = '3370', germany = '4280', taiwan = '5830')
pp <- suppressMessages(load_policy_params(use_policy_dates = TRUE))
trimmed_dir <- trim_hts_archive(
  '2026_rev_24', c('2106', '73', '8412', '8413', '8479', '8483', '8541', '8708', '9401', '99'), archive_dir)
work <- tempfile('annex_scope_')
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
chile <- snapshot %>% filter(country == CTY[['chile']])
rate <- function(codes) chile$rate_232[match(codes, chile$hts10)]

# --- other programs' rows -----------------------------------------------------
# Some auto and truck parts are also on Annex III. They pay the parts duty (25%,
# less the US-assembly credit on auto parts), not the metals floor. All five have a
# free base rate today, so step 6e's guard for these rows has nothing to change yet.
parts <- chile %>% filter(heading_program, s232_annex == 'annex_3')
parts_rate <- 0.25 - c(0, pp$auto_rebate$rebate_rate * pp$auto_rebate$us_assembly_share)
ok(nrow(parts) == 5 && all(round(parts$rate_232, 9) %in% round(parts_rate, 9)),
   'the five parts lines also on Annex III pay the parts duty, not the 15% floor')

# --- scope --------------------------------------------------------------------
removed <- c('2106909993', '2106909994', '8541900010', '8541900080')
ok(near(rate(removed), 0), 'successors of codes Annex II removed pay nothing')
unlisted <- c('8412909005', '8412909085', '9401999040', '9401999085')
ok(near(rate(unlisted), 0), 'pre-annex derivatives on no annex list pay nothing')
gone <- chile %>% filter(hts10 %in% c(removed, unlisted))
ok(all(gone$rate_s301fl[gone$hts10 %in% unlisted] > 0),
   'out of Section 232 scope, they owe the forced-labor duty instead')
ok(near(rate(c('8412909070', '8412909075')), 0.25), 'their listed siblings still pay 25%')
ok(near(rate(c('8413919020', '8413919029', '8413919044', '8413919059', '8413919099')), 0.25),
   'successors of Annex I-B codes keep 25%')
annex_3 <- chile %>% filter(hts10 %in% c('8479899510', '8479899597'))
ok(near(annex_3$base_rate + annex_3$rate_232, 0.15),
   'successors of an Annex III code pay 15% in total')

# --- aircraft -----------------------------------------------------------------
util <- read_csv(here('resources', 's122_aircraft_utilization.csv'),
                 col_types = cols(hts10 = col_character(), .default = col_double()))
lines_for <- list(
  germany = load_232_aircraft_exempt_floor_groups(policy_params = pp) %>%
    filter(country == CTY[['germany']]) %>% pull(hts8),
  taiwan = load_232_aircraft_exempt_taiwan())
for (nm in names(lines_for)) {
  rows <- snapshot %>%
    filter(country == CTY[[nm]], s232_annex %in% c('annex_1a', 'annex_1b'), !heading_program) %>%
    mutate(listed = substr(hts10, 1, 8) %in% lines_for[[nm]]) %>%
    inner_join(util, by = 'hts10', relationship = 'one-to-one')
  air <- rows %>% filter(listed)
  ok(near(air$rate_232, air$statutory_rate_232 * (1 - air$exempt_share)),
     paste0(nm, ': listed lines pay the duty on their non-aircraft share'))
  ok(any(air$exempt_share < 0.05 & air$rate_232 > 0.2),
     paste0(nm, ': a listed line with almost no aircraft trade pays nearly in full'))
}
parts <- snapshot %>%
  filter(country == CTY[['germany']], heading_program, !is.na(s232_annex), statutory_rate_232 > 0,
         substr(hts10, 1, 8) %in% lines_for$germany)
ok(near(parts$rate_232, parts$statutory_rate_232),
   'the aircraft share does not touch duties of other Section 232 programs')
ok(near(gn6_exempt_share(c('8400000001', '8400000009', '9900000001'),
                         c('8400000001' = 0.2, '8400000002' = 0.6)), c(0.2, 0.4, 1)),
   'aircraft share: measured, then chapter mean, then 1')

# --- renumbered codes -----------------------------------------------------------
ok(near(measured_aircraft_share(c('7304416040', '8413919044', '8400000001'),
                                c('7304416045' = 0.1, '8413919055' = 0.2, '8413919060' = 0.4))[1:2],
        c(0.1, 0.3)),
   'aircraft share: a new code takes the share of the code(s) it replaced')
ok(is.na(measured_aircraft_share('8400000001', c('7304416045' = 0.1))),
   'aircraft share: a code that replaced nothing measured stays unmeasured')
chain <- tibble(old_hts10 = c('A', 'B', 'C'), new_hts10 = c('B', 'C', 'C'))
ok(setequal(hts10_predecessors('C', chain)$predecessor, c('A', 'B')),
   'predecessors are followed through several renumberings')

if (!file.exists(file.path(archive_dir, 'hts_2027_basic.json.gz'))) {
  cat('  SKIP: hts_2027_basic archive not present\n')
} else {
  cat('\n== whole calculator on the HTS 2027 Basic Edition ==\n')
  CTY27 <- c(CTY, russia = '4621')
  trimmed_27 <- trim_hts_archive('2027_basic', c('3701', '7304', '7306', '7616', '8536', '99'), archive_dir)
  work <- tempfile('annex_scope_27_')
  dir.create(work)
  invisible(capture.output(res <- suppressMessages(suppressWarnings(
    build_revision_snapshot(
      rev_id = '2027_basic', eff_date = as.Date('2027-01-01'), archive_dir = trimmed_27,
      country_lookup = build_country_lookup(here('resources', 'census_codes.csv')),
      countries = unname(CTY27),
      census_codes = tibble(Code = unname(CTY27), Country = names(CTY27)),
      output_dir = work, pp_build = pp)))))
  basic_2027 <- readRDS(res$snapshot_path)
  unlink(work, recursive = TRUE)
  rate_27 <- function(codes, cty) {
    rows <- basic_2027 %>% filter(country == CTY27[[cty]])
    rows$rate_232[match(codes, rows$hts10)]
  }
  ok(near(rate_27(c('3701300010', '3701300090', '8536908540', '8536908590', '7616995155'), 'russia'), 2),
     'new codes of aluminum articles keep the 200% duty on Russia')
  ok(near(rate_27(c('3701300010', '8536908540'), 'chile'), 0.25),
     'and the ordinary 25% for other countries')
  ok(near(rate_27(c('7304416040', '7304416050', '7304416060', '7304490055'), 'germany'), 0.5),
     'new steel-tube codes keep the measured zero aircraft share')
}

cat(sprintf('\n== SUMMARY: %d passed, %d failed ==\n', pass, fail))
if (fail > 0) quit(status = 1)
