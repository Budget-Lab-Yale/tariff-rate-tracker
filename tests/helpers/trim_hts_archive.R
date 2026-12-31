#' Copy one revision's HTS archive to a temporary folder, keeping some chapters.
#'
#' Lets a test run the whole calculator on real HTS text in seconds. Rows
#' without a number (superior text) stay with the numbered row they follow.
#'
#' @param revision Revision id, e.g. '2026_rev_24'
#' @param prefixes HTS number prefixes to keep, e.g. c('74', '99')
#' @param archive_dir Folder holding the full archive
#' @return Path of the temporary folder
trim_hts_archive <- function(revision, prefixes, archive_dir) {
  name <- paste0('hts_', revision, '.json.gz')
  rows <- jsonlite::fromJSON(gzfile(file.path(archive_dir, name)),
                             simplifyDataFrame = FALSE)
  number <- vapply(rows, function(r) r$htsno %||% '', character(1))
  number[number == ''] <- NA
  number <- tidyr::fill(tibble::tibble(number), number)$number
  keep <- grepl(paste0('^(', paste(prefixes, collapse = '|'), ')'), number)

  out_dir <- tempfile('trimmed_hts_')
  dir.create(out_dir)
  con <- gzfile(file.path(out_dir, name), 'w')
  on.exit(close(con))
  writeLines(jsonlite::toJSON(rows[keep], auto_unbox = TRUE, null = 'null'), con)
  out_dir
}
