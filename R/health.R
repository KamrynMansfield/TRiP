# health.R ----------------------------------------------------------------
# Monitoring. Two things are here:
#
#   * The /healthz endpoint. The hosting platform (Render) and an uptime
#     monitor call it to learn if the app is in operation.
#   * check_dependencies(), which calls the servers the app gets data from.
#     When a step of the app fails, this shows quickly if the cause is an
#     outage of one of those servers or a problem in the app.

# The URL paths that the app serves: the page ("/") and the health check.
app_ui_pattern <- "^/(healthz)?$"

#' The HTTP handler for the app
#'
#' Shiny calls this function for each page request.
#'
#' `/healthz` gives the answer `ok` with status 200. It does not build the
#' page and it does not call other servers, so it is fast and it cannot fail
#' because of them. All other requests get the page, which is built one time.
#'
#' @returns A function of the request, for the `ui` argument of
#'   [shiny::shinyApp()].
#' @keywords internal
#' @noRd
app_http_handler <- function() {
  page <- NULL

  function(req) {
    if (identical(req$PATH_INFO, "/healthz")) {
      return(shiny::httpResponse(200L, "text/plain", "ok"))
    }

    if (is.null(page)) page <<- app_ui()
    page
  }
}

#' Check the servers that the app depends on
#'
#' Sends one small request to each of these servers:
#' \describe{
#'   \item{census_api}{The Census data API, which gives the ACS tables.}
#'   \item{tiger_downloads}{The Census TIGER/Line download server, which gives
#'     the tract boundaries.}
#'   \item{eia_api}{The EIA API, which gives the gas prices. The request uses
#'     the `EIA_API_KEY` environment variable. If the variable is not set, the
#'     check makes sure only that the server answers.}
#' }
#'
#' Use this when a step of the app fails, to learn if one of these servers is
#' the cause. The function does not stop on a failure: each failure is a row
#' in the result.
#'
#' @param timeout_sec The number of seconds to wait for each server.
#'
#' @returns A data frame with one row for each server and these columns:
#'   `name`, `ok` (`TRUE` if the server gave a good answer), `status` (the HTTP
#'   status, or `NA` if there was no answer) and `detail` (the cause of a
#'   failure, without API keys).
#' @export
#'
#' @examples
#' \dontrun{
#' check_dependencies()
#' }
check_dependencies <- function(timeout_sec = 5) {
  eia_key <- trimws(Sys.getenv("EIA_API_KEY"))
  has_eia_key <- nzchar(eia_key)

  checks <- list(
    list(
      name = "census_api",
      url = "https://api.census.gov/data/2020/dec/pl",
      query = list(get = "NAME", `for` = "us:1"),
      accept = function(status) status == 200L,
      note = ""
    ),
    list(
      name = "tiger_downloads",
      url = "https://www2.census.gov/geo/tiger/",
      query = NULL,
      accept = function(status) status == 200L,
      note = ""
    ),
    list(
      name = "eia_api",
      url = "https://api.eia.gov/v2/petroleum/pri/gnd/",
      query = if (has_eia_key) list(api_key = eia_key) else NULL,
      # with no key the EIA API refuses the request, which shows that it is up
      accept = if (has_eia_key) function(status) status == 200L else function(status) status < 500L,
      note = if (has_eia_key) "" else "EIA_API_KEY is not set: checked only that the server answers"
    )
  )

  rows <- lapply(checks, function(check) {
    response <- tryCatch(
      GET(check$url, query = check$query, timeout(timeout_sec)),
      error = function(e) e
    )

    if (inherits(response, "error")) {
      return(data.frame(name = check$name, ok = FALSE, status = NA_integer_,
                        detail = redact_secrets(conditionMessage(response))))
    }

    status <- as.integer(status_code(response))
    ok <- check$accept(status)
    data.frame(
      name = check$name,
      ok = ok,
      status = status,
      detail = if (ok) check$note else paste0("HTTP ", status)
    )
  })

  do.call(rbind, rows)
}
