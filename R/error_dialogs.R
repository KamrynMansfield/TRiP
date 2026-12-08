# error_dialogs.R ---------------------------------------------------------
# The parts of the error dialogs that app_server() shares.

#' Show the cause of an error in a dialog
#'
#' @param error A condition, or the cause as text.
#' @returns A paragraph tag for use in [shiny::modalDialog()]. API keys are
#'   removed from the text.
#' @keywords internal
#' @noRd
error_detail <- function(error) {
  if (inherits(error, "condition")) error <- conditionMessage(error)

  tags$p(
    class = "text-muted mt-3 mb-0",
    tags$strong("Details: "),
    redact_secrets(paste(error, collapse = " "))
  )
}

#' The dialog for a failure in the Census step
#'
#' The text depends on the step that failed. See [prepare_census_data()] for
#' the step names.
#'
#' @param error The condition that was caught.
#' @param has_server_key `TRUE` if the Census API key comes from the server
#'   environment. That key is not validated at the start, so a bad key shows
#'   only when the ACS download fails.
#' @returns A [shiny::modalDialog()].
#' @keywords internal
#' @noRd
census_error_modal <- function(error, has_server_key = FALSE) {
  step <- if (inherits(error, "trip_step_error")) error$step else "census"

  text <- switch(
    step,
    tracts = "Unable to retrieve U.S. census tract boundaries.
      If you are offline or there is a government shutdown, the data is unable to be accessed.
      If you have good internet connection and www.census.gov seems to be working properly,
      you might find success by simply trying this function again.",
    acs = "Unable to retrieve census data.
      If you are offline or there is a government shutdown, the data is unable to be accessed.
      If you have good internet connection and www.census.gov seems to be working properly,
      you might find success by simply trying this function again.",
    "Unable to prepare the census data for your routes.
      You might find success by simply trying this function again.
      If the problem persists, please contact the site administrator."
  )

  modalDialog(
    title = "ERROR",
    easy_close = TRUE,
    text,
    if (step == "acs" && has_server_key) {
      tags$p("If the problem persists, the server's Census API key may be invalid; please contact the site administrator.")
    },
    error_detail(error)
  )
}
