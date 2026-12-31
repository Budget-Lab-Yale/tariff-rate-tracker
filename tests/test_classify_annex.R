# =============================================================================
# classify_s232_annex unit tests (Plank 4c — slice 1: shared classifier)
# =============================================================================
# Pure-logic checks for the shared §232 annex classifier in src/model/data_loaders.R
# (the single source of truth used by BOTH the calculator and the spec adapter).
# Pins the load-bearing behaviors that, if drifted, would red the parity gate:
#   - longest-prefix-first, first-match-wins,
#   - renumbered codes take the tier of the retired code they replace,
#   - anything else is out of scope (no chapter or derivative inference).
# No build data, no calculator. The extraction is a parity-neutral refactor.
#
# Usage: Rscript tests/test_classify_annex.R
# =============================================================================

suppressPackageStartupMessages({
  library(here)
  library(dplyr)
  library(tibble)
})
source(here('src', 'model', 'data_loaders.R'))

pass <- 0L
check <- function(cond, msg) {
  if (!isTRUE(cond)) stop('FAILED: ', msg, call. = FALSE)
  pass <<- pass + 1L; cat('  ok:', msg, '\n')
}

# Small annex prefix map mirroring load_annex_products() output shape: hts_prefix
# + an already-'annex_'-prefixed s232_annex column.
annex_map <- tibble(
  hts_prefix = c('8503',        # short catch-all
                 '85030045',    # longer, more specific -> must override 8503
                 '84271040',    # Annex I-C mobile industrial equipment
                 '7301',        # chapter-73 product explicitly CSV-listed as 1b
                 '7616109090'), # sibling of the arm-order case, CSV-matched 1a
  s232_annex = c('annex_1b', 'annex_2', 'annex_1c', 'annex_1b', 'annex_1a')
)
# 484(f) renumberings. 7616109090 split; 8503009999 -> 8500000002 -> 8500000003 is
# a chain starting at a listed 8503 line; 7301000000 -> 8800000000 has a live old code.
transfers <- tibble(
  old_hts10 = c('7616109090', '7616109090', '8503009999', '8500000002', '7301000000'),
  new_hts10 = c('7616109093', '7616109095', '8500000002', '8500000003', '8800000000'))

cls <- function(x) classify_s232_annex(x, annex_map, transfers)

cat('--- longest-prefix-first, first-match-wins ---\n')
check(identical(cls('8503004500'), 'annex_2'),
      '8503004500 matches the longer 85030045 (annex_2), not 8503 (annex_1b)')
check(identical(cls('8503009000'), 'annex_1b'),
      '8503009000 matches only the short 8503 -> annex_1b')
check(identical(cls('8427104000'), 'annex_1c'),
      '8427104000 matches Annex I-C mobile equipment -> annex_1c')

cat('--- CSV match beats inference (CSV before chapter) ---\n')
check(identical(cls('7301000000'), 'annex_1b'),
      '7301000000 is chapter 73 but CSV-listed annex_1b -> CSV wins over chapter inference')

cat('--- renumbered codes follow the retired code they replace ---\n')
check(identical(cls(c('7616109093', '7616109095')), c('annex_1a', 'annex_1a')),
      'both halves of a split 7616109090 keep its annex_1a')
check(identical(cls('8500000003'), 'annex_1b'),
      'a code renumbered twice is traced back to the listed 8503 line')
check(identical(cls(c('7301000000', '8800000000')), c('annex_1b', NA)),
      'a transfer from a code that is still in use does not carry its tier')
check(is.na(classify_s232_annex('7616109093', annex_map, NULL)),
      'without the transfer table a renumbered code is unmatched')
split_tiers <- tibble(old_hts10 = c('8503004500', '8503009000'), new_hts10 = '8500000009')
check(inherits(try(classify_s232_annex('8500000009', annex_map, split_tiers), silent = TRUE),
               'try-error'),
      'predecessors in different tiers stop the build')

cat('--- unmatched -> NA (no chapter or derivative inference) ---\n')
check(is.na(cls('7208000000')),
      '7208000000: chapter 72, CSV-unmatched -> NA (out of scope)')
check(is.na(cls('2106909994')),
      '2106909994: pre-annex derivative on no annex list -> NA (issue #13)')
check(is.na(cls('6101000000')),
      '6101000000: chapter 61, unmatched + non-derivative -> NA')

cat('--- vector input preserves order + duplicates ---\n')
v <- classify_s232_annex(c('7208000000', '6101000000', '7208000000', '8503004500'),
                         annex_map, transfers)
check(identical(v, c(NA_character_, NA_character_, NA_character_, 'annex_2')),
      'vectorized: result aligned to input order, duplicates handled')

cat('--- empty annex_map -> nothing in scope ---\n')
check(all(is.na(classify_s232_annex(c('7616109090', '7208000000'), annex_map[0, ], transfers))),
      'empty map: every product is NA')

cat('--- classify_s232_metal_type: same winning row as the tier ---\n')
annex_map_mt <- annex_map %>% mutate(
  metal_type = c('aluminum', 'steel', 'steel', 'steel', 'aluminum'))
mt <- function(x) classify_s232_metal_type(x, annex_map_mt, transfers)
check(identical(mt('8503004500'), 'steel'),
      'metal_type from the longest-prefix winning row (85030045 steel, not 8503 aluminum)')
check(identical(mt('8503009000'), 'aluminum'),
      'metal_type follows the short-prefix winner where only it matches')
check(identical(mt('7616109093'), 'aluminum'),
      'renumbered code: metal_type of the retired code it replaces')
check(is.na(mt('6101000000')),
      'unmatched -> NA metal_type')
check(is.na(classify_s232_metal_type('8503004500', annex_map, transfers)),
      'annex_map without metal_type column -> NA')

cat('--- load_annex_products keeps newest effective row per prefix ---\n')
tmp <- tempfile(fileext = '.csv')
writeLines(c(
  'hts_prefix,annex,metal_type,source,effective_date',
  '84271040,1b,steel,old,2026-04-06',
  '84271040,1c,steel,new,2026-06-08',
  '87082921,1b,steel,old,2026-04-06',
  '87082921,2,steel,new,2026-06-08',
  '8708292120,3,steel,new_specific,2026-06-08'
), tmp)
pre <- load_annex_products(as.Date('2026-06-07'), tmp)
post <- load_annex_products(as.Date('2026-06-08'), tmp)
check(identical(pre$s232_annex[pre$hts_prefix == '84271040'], 'annex_1b'),
      'before June 8, older 84271040 row remains active')
check(identical(post$s232_annex[post$hts_prefix == '84271040'], 'annex_1c'),
      'on June 8, latest 84271040 row supersedes old row')
check(identical(
  classify_s232_annex('8708292120', post, NULL),
  'annex_3'
), 'longer June 8 8708292120 row beats broader 87082921 annex_2 row')

cat('\nALL', pass, 'classify_s232_annex checks passed\n')
