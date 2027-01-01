# =============================================================================
# test_workbook_author.R — the published daily workbook names The Budget Lab
# =============================================================================
# openxlsx records the login name by default, and the workbook is public.
#
# Usage: Rscript tests/test_workbook_author.R
# =============================================================================
suppressPackageStartupMessages({ library(tidyverse); library(here); library(openxlsx) })
suppressMessages(source(here('src', 'pipeline', '09_daily_series.R')))

pass <- 0L; fail <- 0L
ok <- function(cond, msg) {
  if (isTRUE(cond)) { pass <<- pass + 1L; cat('  PASS: ', msg, '\n') }
  else { fail <<- fail + 1L; cat('  FAIL: ', msg, '\n') }
}
authors <- function(path) {
  core <- read_file(unzip(path, 'docProps/core.xml', exdir = tempfile()))
  str_match_all(core, '<(?:dc:creator|cp:lastModifiedBy)>([^<]*)')[[1]][, 2]
}
daily <- list(daily_overall = tibble(date = '2026-12-31', weighted_etr = 0.1),
              daily_by_country = tibble(country = '1220'),
              daily_by_authority = tibble(mean_232 = 0.1))

new_path <- tempfile(fileext = '.xlsx')
save_daily_workbook(daily, new_path)
ok(identical(authors(new_path), rep(WORKBOOK_AUTHOR, 2)), 'new workbook')

existing <- createWorkbook(creator = 'netid1')
addWorksheet(existing, 'notes')
existing_path <- tempfile(fileext = '.xlsx')
saveWorkbook(existing, existing_path)
save_daily_workbook(daily, existing_path)
ok(identical(authors(existing_path), rep(WORKBOOK_AUTHOR, 2)), 'existing workbook by someone else')
ok('notes' %in% getSheetNames(existing_path), 'its other sheets are kept')

release_script <- readLines(here('scripts', 'publish_github_release.sh'))
ok(any(startsWith(release_script, paste0('WORKBOOK_AUTHOR="', WORKBOOK_AUTHOR, '"'))),
   'the release script checks for the same name')

cat(sprintf('\n== SUMMARY: %d passed, %d failed ==\n', pass, fail))
if (fail > 0) quit(status = 1)
