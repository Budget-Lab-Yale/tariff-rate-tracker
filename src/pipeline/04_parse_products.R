# =============================================================================
# Step 04: Parse Product Data from HTS JSON
# =============================================================================
#
# Extracts HTS10 product data:
#   - Base MFN rate (column 1 general, from the 'general' field)
#   - Column 2 rate (from the 'other' field)
#   - Chapter 99 footnote references
#
# Output: products_{revision}.rds with columns:
#   - hts10: 10-digit HTS code
#   - description: Product description
#   - base_rate: MFN rate (numeric)
#   - base_rate_raw: Original rate text
#   - ch99_refs: List of Chapter 99 references from footnotes
#   - has_complex_rate: Flag for non-ad-valorem rates
#   - base_rate_type: Rate-type bucket (ad_valorem/free/specific_or_compound/
#     other) — an EXPOSURE FLAG, not a conversion (scope decision 2026-06-10).
#     Carried via a parallel type_stack (see below); makes visible which cells
#     the numeric base_rate silently treats as 0 (specific/compound duties).
#   - col2_rate / col2_rate_raw / col2_rate_type: the HTSUS **column 2** rate,
#     parsed by the same parse_rate() / classify_rate_type() pair and under the
#     same S2 no-AVE convention (specific/compound -> NA numeric -> 0
#     downstream, but TYPED so the exposure is measurable). Column 2 is the
#     statutory rate of duty for the handful of origins denied
#     normal-trade-relations treatment (GN 3(b)): Cuba and North Korea always,
#     Russia and Belarus since PL 117-110 (2022-04-09). Which origins those are
#     is NOT in the JSON — GN 3(b) is text-only — so the country side is an
#     exogenous config overlay (`column_2_countries` in policy_params.yaml)
#     consumed in 06_calculate_rates.R. See docs/assumptions.md §20.
#
# =============================================================================

library(tidyverse)
library(jsonlite)

# NOTE: parse_rate(), is_simple_rate(), normalize_hts(), is_valid_hts10(),
# and extract_chapter99_refs() are all defined in helpers.R.
# This file uses those shared versions.


# =============================================================================
# Main Parsing Function
# =============================================================================

#' Parse all products from HTS JSON
#'
#' @param json_path Path to HTS JSON file
#' @param hts_raw The same file already read with
#'   fromJSON(simplifyDataFrame = FALSE); read from json_path when not supplied
#' @return Tibble with product data
parse_products <- function(json_path,
                           hts_raw = fromJSON(json_path, simplifyDataFrame = FALSE)) {
  message('Parsing products from: ', json_path)
  message('  Total items: ', length(hts_raw))

  # Every step below works on whole columns, one element per schedule line.
  # Building a one-row tibble per line instead took ~100s per archive.
  htsno   <- hts_text_field(hts_raw, 'htsno')
  general <- hts_text_field(hts_raw, 'general')
  other   <- hts_text_field(hts_raw, 'other')
  indent  <- vapply(hts_raw, function(item) as.integer(item$indent %||% 0), integer(1))

  # The schedule repeats a few thousand distinct rate strings across ~36k lines.
  # Run the scalar rate helpers once per distinct string.
  map_distinct <- function(text, rate_helper, value_type) {
    distinct_text <- unique(text)
    vapply(distinct_text, rate_helper, value_type, USE.NAMES = FALSE)[match(text, distinct_text)]
  }
  general_is_blank <- trimws(general) == ''
  other_is_blank   <- trimws(other) == ''
  own_rate      <- map_distinct(general, parse_rate, numeric(1))
  own_rate_is_simple <- map_distinct(general, is_simple_rate, logical(1))
  own_type      <- classify_rate_type(general)
  own_col2_rate <- map_distinct(other, parse_rate, numeric(1))
  own_col2_type <- classify_rate_type(other)

  # Statistical suffixes (empty general field, ~59% of HTS10 products) inherit
  # from the nearest parent in the indent hierarchy.
  #
  # Known edge case (rare): this assumes the JSON preserves parent-before-child
  # order and that indent levels increase monotonically within a heading. If
  # USITC changes the JSON structure (e.g., reorders items or introduces
  # non-standard indent jumps), inherited rates could be wrong. No validation
  # pass currently checks for these anomalies.
  #
  # base_rate: only a line whose rate PARSES is a source. A specific/compound
  # parent — whose rate is NA — is skipped and never clears deeper levels, so a
  # suffix can inherit a STALE numeric from a prior sibling subtree (the known,
  # parity-gated stale-sibling bug, todo.md).
  rate_parent <- nearest_parent_line(indent, !is.na(own_rate) | own_rate_is_simple)

  # base_rate_type (exposure flag): ANY legal line (non-empty general) is a
  # source, as in extract_usmca_eligibility(), so it reflects the TRUE nearest
  # legal parent. Where the two disagree (base_rate_type ==
  # 'specific_or_compound' but base_rate is a non-NA inherited number) is exactly
  # where the stale-sibling bug bites — the flag surfaces it without changing any
  # rate number.
  type_parent <- nearest_parent_line(indent, !general_is_blank)

  # Column 2: ANY legal column-2 line (non-empty `other`) is a source for both
  # the numeric and the type, so the two can never disagree. A specific/compound
  # column-2 parent correctly SHADOWS any shallower numeric: col2_rate is NA -> 0
  # with an honest type rather than a stale number from an unrelated sibling.
  col2_parent <- nearest_parent_line(indent, !other_is_blank)

  inherits_rate <- is.na(own_rate) & general_is_blank & !is.na(rate_parent)
  inherits_type <- is.na(own_type) & general_is_blank & !is.na(type_parent)
  inherits_col2 <- other_is_blank & !is.na(col2_parent)
  base_rate      <- if_else(inherits_rate, own_rate[rate_parent], own_rate)
  base_rate_type <- if_else(inherits_type, own_type[type_parent], own_type)
  col2_rate      <- if_else(inherits_col2, own_col2_rate[col2_parent], own_col2_rate)
  col2_rate_type <- if_else(inherits_col2, own_col2_type[col2_parent], own_col2_type)

  # Keep 10-digit codes and 8-digit candidates. Some tariff lines are leaves
  # at 8 digits (no statistical suffix) — e.g., most of ch91 watches and ch98
  # special provisions (473 lines in 2026_rev_2). Census reports these as
  # HTS10 with a "00" suffix. Non-leaf 8-digit rows (those with 10-digit
  # statistical children) are dropped in the post-pass below. Chapter 99
  # entries are not products.
  clean_code <- gsub('\\.', '', htsno)
  is_numeric_code <- grepl('^[0-9]+$', clean_code)
  is_8digit_line <- nchar(clean_code) == 8 & is_numeric_code
  is_10digit_line <- nchar(clean_code) == 10 & is_numeric_code
  is_product <- (is_10digit_line | is_8digit_line) & !grepl('^99', htsno)

  ch99_refs <- lapply(hts_raw[is_product], function(item) extract_chapter99_refs(item$footnotes))

  products <- tibble(
    hts10 = vapply(htsno[is_product], normalize_hts, character(1),
                   USE.NAMES = FALSE),  # pads 8-digit codes to 10 with "00"
    description = hts_text_field(hts_raw[is_product], 'description'),
    base_rate = base_rate[is_product],
    base_rate_raw = general[is_product],
    base_rate_type = base_rate_type[is_product],
    col2_rate = col2_rate[is_product],
    col2_rate_raw = other[is_product],
    col2_rate_type = col2_rate_type[is_product],
    ch99_refs = ch99_refs,
    has_complex_rate = (!own_rate_is_simple & general != '')[is_product],
    n_ch99_refs = lengths(ch99_refs),
    is_8digit_line = is_8digit_line[is_product]
  )
  n_inherited <- sum(inherits_rate[is_product])

  # Post-pass: keep 8-digit lines only when they are LEAVES (no 10-digit
  # statistical children in this revision). An 8-digit parent with children
  # is a grouping row, not a product; an 8-digit leaf IS the tariff line.
  ten_digit_prefixes <- unique(substr(products$hts10[!products$is_8digit_line], 1, 8))
  drop_8digit_parent <- products$is_8digit_line &
    substr(products$hts10, 1, 8) %in% ten_digit_prefixes
  n_8digit_leaves <- sum(products$is_8digit_line & !drop_8digit_parent)
  products <- products %>%
    filter(!drop_8digit_parent) %>%
    select(-is_8digit_line)

  message('  Parsed products: ', nrow(products))
  message('  8-digit leaf lines retained (padded to 10): ', n_8digit_leaves)
  message('  With Chapter 99 refs: ', sum(products$n_ch99_refs > 0))
  message('  With complex rates: ', sum(products$has_complex_rate))
  message('  Specific/compound (exposure flag): ',
          sum(products$base_rate_type == 'specific_or_compound', na.rm = TRUE))
  # Diagnostic for the parity-gated stale-sibling bug: cells the robust
  # type_stack marks specific/compound but whose base_rate inherited a non-NA
  # number off rate_stack (a stale sibling rate). Zero today would be ideal.
  n_stale_sibling <- sum(products$base_rate_type == 'specific_or_compound' &
                           !is.na(products$base_rate), na.rm = TRUE)
  message('  Stale-sibling suspects (spec/compound w/ non-NA base_rate): ',
          n_stale_sibling)
  message('  Inherited parent rate: ', n_inherited, ' (',
          round(n_inherited / nrow(products) * 100, 1), '%)')
  message('  With NA base_rate: ', sum(is.na(products$base_rate)))
  # Column 2 coverage + S2 exposure. col2 is only consumed for the handful of
  # non-NTR origins, but the exposure share is what §20 of assumptions.md
  # promises to report: column 2 is far more specific-duty-heavy than column 1
  # (~22% vs ~7% of lines), so those origins' levels read LOW until AVEs exist.
  message('  Column 2 — parsed (ad valorem/Free): ',
          sum(!is.na(products$col2_rate)),
          ' | NA (specific/compound/other): ', sum(is.na(products$col2_rate)))
  message('  Column 2 — specific/compound (exposure flag): ',
          sum(products$col2_rate_type == 'specific_or_compound', na.rm = TRUE))

  return(products)
}


#' Parse products from multiple HTS revisions
#'
#' @param revisions Vector of revision identifiers (e.g., c('basic', 'rev_1', 'rev_32'))
#' @param archive_dir Directory containing HTS JSON files
#' @return Named list of product tibbles
parse_all_revisions <- function(revisions, archive_dir = 'data/hts_archives') {
  results <- list()

  for (rev in revisions) {
    # resolve_json_path prefers the committed .json.gz, falling back to raw .json
    filepath <- tryCatch(resolve_json_path(rev, archive_dir),
                         error = function(e) NA_character_)
    if (is.na(filepath)) {
      warning('File not found for revision: ', rev)
      next
    }

    message('\n=== Processing ', rev, ' ===')
    products <- parse_products(filepath)
    results[[rev]] <- products
  }

  return(results)
}


#' Compare products between two revisions
#'
#' @param old_products Products from older revision
#' @param new_products Products from newer revision
#' @return List with changes
compare_products <- function(old_products, new_products) {
  old_hts <- old_products$hts10

  new_hts <- new_products$hts10

  added_hts <- setdiff(new_hts, old_hts)
  removed_hts <- setdiff(old_hts, new_hts)

  # Check for Chapter 99 ref changes
  common <- intersect(old_hts, new_hts)

  old_refs <- old_products %>%
    filter(hts10 %in% common) %>%
    select(hts10, old_refs = ch99_refs, old_n = n_ch99_refs)

  new_refs <- new_products %>%
    filter(hts10 %in% common) %>%
    select(hts10, new_refs = ch99_refs, new_n = n_ch99_refs)

  ref_changes <- old_refs %>%
    inner_join(new_refs, by = 'hts10') %>%
    filter(old_n != new_n | map2_lgl(old_refs, new_refs, ~!setequal(.x, .y)))

  list(
    added = new_products %>% filter(hts10 %in% added_hts),
    removed = old_products %>% filter(hts10 %in% removed_hts),
    ref_changes = ref_changes,
    n_added = length(added_hts),
    n_removed = length(removed_hts),
    n_ref_changes = nrow(ref_changes)
  )
}


# =============================================================================
# Main Execution
# =============================================================================

if (sys.nframe() == 0) {
  library(here)
  source(here('src', 'core', 'helpers.R'))

  # Parse baseline and latest revision
  products_basic <- parse_products('data/hts_archives/hts_2025_basic.json')
  products_rev32 <- parse_products('data/hts_archives/hts_2025_rev_32.json')

  # Compare
  cat('\n=== Changes from Basic to Rev 32 ===\n')
  changes <- compare_products(products_basic, products_rev32)
  cat('Added products:', changes$n_added, '\n')
  cat('Removed products:', changes$n_removed, '\n')
  cat('Chapter 99 ref changes:', changes$n_ref_changes, '\n')

  if (changes$n_ref_changes > 0) {
    cat('\nSample Chapter 99 reference changes:\n')
    print(head(changes$ref_changes %>% select(hts10, old_n, new_n), 20))
  }

  # Save
  ensure_dir('data/processed')
  saveRDS(products_basic, 'data/processed/products_basic.rds')
  saveRDS(products_rev32, 'data/processed/products_rev32.rds')
  message('\nSaved product data')

  # Summary stats
  cat('\n=== Summary ===\n')
  cat('Basic edition: ', nrow(products_basic), ' products, ',
      sum(products_basic$n_ch99_refs > 0), ' with Ch99 refs\n', sep = '')
  cat('Rev 32: ', nrow(products_rev32), ' products, ',
      sum(products_rev32$n_ch99_refs > 0), ' with Ch99 refs\n', sep = '')
}
