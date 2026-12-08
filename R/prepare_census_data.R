# prepare_census_data.R ---------------------------------------------------
# The complete Census pipeline behind the "Get Census Data" button, as one
# function with no Shiny code in it. This is the slowest step of the app.

#' Get and prepare the Census data for a set of routes
#'
#' Runs the geography pipeline in this order:
#' \enumerate{
#'   \item [get_tract_geometry()]: the tract boundaries for each year
#'   \item [create_intersecting_tract_percentages()]: the buffer overlap weights
#'   \item [pull_acs_data()]: the raw ACS variables for each tract
#'   \item [combine_acs_data()]: one column for each variable
#'   \item [create_final_acs_data()]: the monthly series for each route
#' }
#'
#' If a step fails, the function stops with a condition of class
#' `trip_step_error`. The `step` field of the condition is one of `"tracts"`,
#' `"tract_overlap"`, `"acs"` or `"acs_prepare"`, and the message gives the
#' cause. `app_server()` uses the step to show the correct dialog.
#'
#' @param route_geom The route geometry from [get_gtfs_routes()].
#' @param county_info The counties from [find_overlapping_counties()].
#' @param years The ACS years to get.
#' @param start_month,end_month The first and last month of the ridership
#'   data, as `"<year>-<month>"`.
#' @param key The Census API key. `NULL` uses the `CENSUS_API_KEY` environment
#'   variable.
#' @param progress A function that is called before each step with the
#'   fraction of the work the step represents and a description of the step.
#'
#' @returns The route-level monthly ACS data frame from
#'   [create_final_acs_data()].
#'
#' @keywords internal
#' @noRd
prepare_census_data <- function(route_geom, county_info, years, start_month, end_month,
                                key = NULL, progress = function(amount, detail) NULL) {
  state_fps  <- unique(county_info$STATEFP)
  county_fps <- unique(county_info$COUNTYFP)

  progress(0.20, "Pulling in census tracts")
  census_tract_geom <- at_step("tracts", get_tract_geometry(state_fps, county_fps, years))

  progress(0.15, "Finding tracts that intersect bus routes")
  tract_buffer_data <- at_step(
    "tract_overlap",
    create_intersecting_tract_percentages(census_tract_geom, route_geom)
  )

  progress(0.30, "Pulling ACS data")
  # The key is passed explicitly rather than set with
  # tidycensus::census_api_key(), which writes a process-wide env var that
  # concurrent sessions on a shared server would overwrite.
  pulled_acs <- at_step("acs", pull_acs_data(county_sf = county_info, years = years, key = key))

  if ("errors" %in% names(pulled_acs)) {
    causes <- attr(pulled_acs, "error_messages")
    stop(step_error(
      "acs",
      paste0("ACS download failed for ", paste0(names(causes), ": ", causes, collapse = "; "))
    ))
  }

  progress(0.05, "Organizing ACS data")
  organized_acs <- at_step("acs_prepare", combine_acs_data(pulled_acs))

  progress(0.20, "Preparing data for model")
  at_step("acs_prepare", create_final_acs_data(
    combined_acs_data   = organized_acs,
    intersecting_tracts = tract_buffer_data,
    start_month         = start_month,
    end_month           = end_month
  ))
}

# Evaluates `expr`. If it fails, stops with a trip_step_error for `step`.
at_step <- function(step, expr) {
  tryCatch(
    expr,
    trip_step_error = function(e) stop(e),
    error = function(e) stop(step_error(step, conditionMessage(e)))
  )
}
