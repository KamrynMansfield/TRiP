# run_app.R ---------------------------------------------------------------
# The single user-facing entry point of the package. Everything else in R/ is
# either a UI/server component or a helper called from app_server().

#' Run the Shiny Application
#'
#' Launches the TRiP forecasting application in the user's default browser.
#' The app walks a transit agency through eight tabs: screening, ridership data
#' upload, GTFS upload, model creation, model review, forecasting inputs,
#' visualization, and export.
#'
#' Shiny caps uploads at 5 MB by default, which rejects most real GTFS feeds,
#' so the cap is raised to 100 MB unless `shiny.maxRequestSize` is already
#' set. The `TRIP_MAX_UPLOAD_MB` environment variable sets a different cap.
#' 100 MB is the largest request that Cloudflare lets through on its Free and
#' Pro plans. [get_gtfs_routes()] streams the feed, so large uploads don't
#' need a matching amount of memory.
#'
#' The slow steps (the Census pull, the gas price pull, model fitting and
#' forecasting) run in worker processes, so that one user does not block the
#' other users of the same R process. The `TRIP_WORKERS` environment variable
#' sets the number of worker processes. The default is 2, and 0 runs the slow
#' steps in the server process.
#'
#' The app answers `ok` at the path `/healthz`. Use this path for the health
#' check of the hosting platform and for an uptime monitor.
#'
#' @param ... Arguments passed to [shiny::shinyApp()], such as `options`
#'   (for example `options = list(launch.browser = TRUE, port = 8080)`).
#'
#' @return A Shiny app object. Called for its side effect of launching the app.
#'
#' @seealso [app_ui()] and [app_server()] for the UI and server definitions,
#'   and [check_dependencies()] to check the servers the app gets data from.
#'
#' @examples
#' \dontrun{
#' run_app()
#' }
#'
#' @export
run_app <- function(...) {
  if (is.null(getOption("shiny.maxRequestSize"))) {
    options(shiny.maxRequestSize = max_upload_mb() * 1024^2)
  }

  shiny::shinyApp(
    # The handler serves the page, and "/healthz" for the health check of the
    # hosting platform. It builds the page from app_ui() at the first request.
    ui        = app_http_handler(),
    uiPattern = app_ui_pattern,
    server    = app_server,  # app_server is passed by name; Shiny calls it per session
    # The worker processes for the slow steps start with the app, not when
    # this function builds the app object.
    onStart = function() {
      start_workers()
      shiny::onStop(stop_workers)
    },
    ...
  )
}

# The upload limit in MB: TRIP_MAX_UPLOAD_MB, or 100 if the variable is not
# set or is not a whole number larger than 0.
max_upload_mb <- function() {
  raw <- Sys.getenv("TRIP_MAX_UPLOAD_MB", "100")
  if (!grepl("^[1-9][0-9]*$", raw)) return(100)
  as.numeric(raw)
}
