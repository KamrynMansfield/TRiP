# cache.R -----------------------------------------------------------------
# A cache for data from the Census servers. An ACS table or a set of tract
# boundaries for a given county and year does not change, so the app gets each
# one a single time and then reads it from the cache.
#
# The cache is a directory on disk, so that all R processes on the server
# (the app and its workers) share it. Set TRIP_CACHE_DIR to choose the
# directory. On a host with an ephemeral filesystem, such as Render without a
# persistent disk, the cache is empty after each deploy or restart.
#
# The cache holds public Census data only. It never holds agency data.

# Process-wide state: the cache objects, made when first needed.
.trip_state <- new.env(parent = emptyenv())

#' The directory for cached Census data
#'
#' @returns `TRIP_CACHE_DIR` if it is set. If not, the per-user cache
#'   directory for the package.
#' @keywords internal
#' @noRd
cache_root <- function() {
  dir <- trimws(Sys.getenv("TRIP_CACHE_DIR"))
  if (nzchar(dir)) dir else tools::R_user_dir("TRiP", "cache")
}

#' The directory for shapefiles that tigris downloads
#'
#' @returns `TIGRIS_CACHE_DIR` if the operator set it. If not, the `tigris`
#'   folder below [cache_root()].
#' @keywords internal
#' @noRd
tigris_cache_dir <- function() {
  dir <- trimws(Sys.getenv("TIGRIS_CACHE_DIR"))
  if (nzchar(dir)) dir else file.path(cache_root(), "tigris")
}

#' The cache for Census data
#'
#' A [cachem::cache_disk()] in the `census` folder below [cache_root()]. When
#' the cache is full (`TRIP_CACHE_MAX_MB`, 1024 MB by default), the entries
#' that were used least recently are removed. If the directory cannot be
#' written, the function logs the problem and uses a cache in memory.
#'
#' Set `options(TRiP.census_cache = FALSE)` to turn the cache off, or set the
#' option to a cachem cache to use that cache. The tests use both.
#'
#' @returns A cachem cache, or `NULL` if the cache is off.
#' @keywords internal
#' @noRd
census_cache <- function() {
  configured <- getOption("TRiP.census_cache")
  if (isFALSE(configured)) return(NULL)
  if (!is.null(configured)) return(configured)

  if (is.null(.trip_state$census_cache)) {
    max_mb <- suppressWarnings(as.numeric(Sys.getenv("TRIP_CACHE_MAX_MB", "1024")))
    if (is.na(max_mb) || max_mb <= 0) max_mb <- 1024

    .trip_state$census_cache <- tryCatch(
      cachem::cache_disk(
        dir = file.path(cache_root(), "census"),
        max_size = max_mb * 1024^2,
        evict = "lru"
      ),
      error = function(e) {
        log_error("cache", paste("Cannot use the disk cache, using memory:", conditionMessage(e)))
        cachem::cache_mem(max_size = 256 * 1024^2)
      }
    )
  }

  .trip_state$census_cache
}

#' Forget the cache object, so that the next call opens the directory again
#' @keywords internal
#' @noRd
reset_census_cache <- function() {
  .trip_state$census_cache <- NULL
  invisible(NULL)
}

#' The cache for facts about the Census API that change slowly
#'
#' Held in memory for one day. It is off when the Census cache is off.
#'
#' @returns A cachem cache, or `NULL` if the cache is off.
#' @keywords internal
#' @noRd
status_cache <- function() {
  if (isFALSE(getOption("TRiP.census_cache"))) return(NULL)

  if (is.null(.trip_state$status_cache)) {
    .trip_state$status_cache <- cachem::cache_mem(max_age = 24 * 60 * 60)
  }
  .trip_state$status_cache
}

#' @keywords internal
#' @noRd
reset_status_cache <- function() {
  .trip_state$status_cache <- NULL
  invisible(NULL)
}

#' Get a value from a cache, or compute it and keep it
#'
#' If `compute()` fails, nothing is kept and the error goes to the caller.
#'
#' @param cache A cachem cache, or `NULL` for no cache.
#' @param key The cache key, from [cache_key()].
#' @param compute A function with no arguments that makes the value.
#' @returns The value.
#' @keywords internal
#' @noRd
cached <- function(cache, key, compute) {
  if (is.null(cache)) return(compute())

  value <- cache$get(key)
  if (!cachem::is.key_missing(value)) return(value)

  value <- compute()
  cache$set(key, value)
  value
}

#' Make a cache key from the things that identify a request
#'
#' @param kind A short lower-case name for the type of data.
#' @param ... The values that identify the request. Do not include the API
#'   key: the data is the same for all keys.
#' @returns A key that cachem accepts.
#' @keywords internal
#' @noRd
cache_key <- function(kind, ...) {
  paste0(kind, "_", rlang::hash(list(...)))
}

#' The newest year that has ACS 5-year data
#'
#' [get_max_acs_year()] downloads the catalog of all Census data sets, which
#' is large. This function keeps the answer for one day, so that the download
#' does not occur at the start of each session.
#'
#' @returns The year, as a number.
#' @keywords internal
#' @noRd
latest_acs_year <- function() {
  cached(status_cache(), "latest_acs_year", get_max_acs_year)
}
