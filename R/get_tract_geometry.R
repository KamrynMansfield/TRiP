# get_tract_geometry.R ----------------------------------------------------
# Step 3 of the geography pipeline: pull census tract boundaries for the
# counties the routes touch, one layer per year. These are overlaid with the
# route buffer in create_intersecting_tract_percentages().

#' Get census tract geometry for given counties
#'
#' This function uses the tigris package to retrieve the census tract boundaries
#' for every requested year and stacks them into a single `sf` object with a
#' `year` column. Because tract boundaries are redrawn between vintages, each
#' year must be fetched separately and later joined to ACS data of the same year.
#' Each year that downloads is kept in the Census cache, so a later call for the
#' same counties and year does not download it again.
#'
#' Any failure (no internet, a Census.gov outage, an unreleased vintage, or an
#' empty result) stops the function with an error that gives the year and the
#' cause. The function does not return partial data. The cause is also written
#' to the server log.
#'
#' @param state_fips A state fips or vector of state fips
#' @param county_fips A county fips or vector of county fips
#' @param years A year or list of years
#'
#' @returns An sf object of the requested tract boundaries that have been
#'   validated using `st_make_valid`, with an added `year` column.
#' @export
#'
#' @examples
#' \dontrun{
#' state_fips  <- unique(county_sf$STATEFP)
#' county_fips <- unique(county_sf$COUNTYFP)
#' tract_geom  <- get_tract_geometry(state_fips, county_fips, 2020:2024)
#' }
get_tract_geometry <- function(state_fips, county_fips, years){

  tracts_list <- list() # one sf object per year, combined at the end

  # tigris keeps the shapefiles it downloads when this option is on. The files
  # go below the TRiP cache directory. Both settings are put back on exit.
  dir.create(tigris_cache_dir(), recursive = TRUE, showWarnings = FALSE)
  old_options <- options(tigris_use_cache = TRUE)
  old_env <- Sys.getenv("TIGRIS_CACHE_DIR", unset = NA)
  Sys.setenv(TIGRIS_CACHE_DIR = tigris_cache_dir())
  on.exit({
    options(old_options)
    if (is.na(old_env)) Sys.unsetenv("TIGRIS_CACHE_DIR") else Sys.setenv(TIGRIS_CACHE_DIR = old_env)
  }, add = TRUE)

  for (year in years){

    # tigris downloads can fail for lots of reasons (offline, shutdown, vintage
    # not published yet). Log the cause and stop with the year that failed.
    # The tracts for a county and year do not change, so they are read from the
    # Census cache when they are there.
    tracts_sf <- tryCatch({
      cached(
        census_cache(),
        cache_key("tracts", sort(state_fips), sort(county_fips), as.numeric(year)),
        function() tracts(state = state_fips, county = county_fips, year = year)
      ) |>
        mutate(year = year) # tag the vintage so it can be joined to matching ACS data
    }, error = function(e) {
      log_error("tracts", e, year = year)
      stop("Census tract download failed for ", year, ": ", conditionMessage(e), call. = FALSE)
    })

    # an empty result is as bad as a failed download
    if (nrow(tracts_sf) == 0){
      log_error("tracts", "no census tracts were returned", year = year)
      stop("Census tract download failed for ", year, ": no census tracts were returned",
           call. = FALSE)
    }

    tracts_list[[as.character(year)]] <- tracts_sf
  }

  combined_tracts <- bind_rows(tracts_list)

  # st_make_valid() repairs self-intersecting rings so st_intersection() later won't fail
  st_make_valid(combined_tracts)
}
