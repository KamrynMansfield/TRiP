# log.R -------------------------------------------------------------------
# One place for server-side logging. Lines go to stderr, which the hosting
# platform (Render) collects as the service log. Each line starts with
# "[TRiP]" so that it is easy to find.

#' Write an error to the server log
#'
#' Writes one line to stderr in this form:
#'
#' `[TRiP] ERROR step=<step> session=<id> <name>=<value> ...: <cause>`
#'
#' Call this each time the app catches an error, so that no failure is silent.
#' API keys are removed from the line. Do not pass agency data (file contents,
#' ridership numbers) as context.
#'
#' @param step A short name for the step that failed, for example
#'   `"gtfs_upload"`.
#' @param error The condition that was caught, or a text message.
#' @param session The Shiny session, if there is one. Only the first eight
#'   characters of its token are logged, to connect the lines of one session.
#' @param ... Named context values that are not sensitive, for example
#'   `year = 2023`.
#'
#' @returns The log line, invisibly.
#'
#' @keywords internal
#' @noRd
log_error <- function(step, error, session = NULL, ...) {
  log_line("ERROR", step, error, session, ...)
}

#' Write an information line to the server log
#'
#' @inheritParams log_error
#' @param text The text to log.
#'
#' @keywords internal
#' @noRd
log_info <- function(step, text, session = NULL, ...) {
  log_line("INFO", step, text, session, ...)
}

log_line <- function(level, step, cause, session = NULL, ...) {
  if (inherits(cause, "condition")) cause <- conditionMessage(cause)

  context <- list(...)
  context_text <- if (length(context) > 0) {
    paste0(" ", paste0(names(context), "=", vapply(context, format_log_value, ""), collapse = " "))
  } else {
    ""
  }

  # one log line for each event, whatever the cause looks like
  cause <- gsub("\\s+", " ", trimws(paste(cause, collapse = " ")))

  line <- paste0(
    "[TRiP] ", level, " step=", step, " session=", session_id(session),
    context_text, ": ", cause
  )
  line <- redact_secrets(line)

  message(line)
  invisible(line)
}

format_log_value <- function(value) {
  paste(format(value, trim = TRUE), collapse = ",")
}

#' A short identifier for a Shiny session
#'
#' @param session A Shiny session, or `NULL`.
#' @returns The first eight characters of the session token, or `"-"`.
#' @keywords internal
#' @noRd
session_id <- function(session = NULL) {
  token <- tryCatch(session$token, error = function(e) NULL)
  if (is.null(token) || !nzchar(token)) return("-")
  substr(token, 1, 8)
}

#' Remove API keys from text
#'
#' Replaces the values of `key=` and `api_key=` URL parameters, and each
#' occurrence of the server API keys, with `[redacted]`.
#'
#' @param text A character vector.
#' @returns `text` without API keys.
#' @keywords internal
#' @noRd
redact_secrets <- function(text) {
  text <- gsub("((?:api_)?key=)[^&[:space:]\"']+", "\\1[redacted]", text, perl = TRUE)

  for (name in c("CENSUS_API_KEY", "EIA_API_KEY", "CARTO_API_KEY")) {
    secret <- trimws(Sys.getenv(name))
    if (nzchar(secret)) text <- gsub(secret, "[redacted]", text, fixed = TRUE)
  }

  text
}

#' Make an error that records the step that failed
#'
#' The Census pipeline uses this so that the app can show the correct dialog
#' for each step.
#'
#' @param step A short name for the step.
#' @param message The cause, as text. It is safe to show to the user.
#' @returns A condition of class `trip_step_error`. Signal it with `stop()`.
#' @keywords internal
#' @noRd
step_error <- function(step, message) {
  structure(
    class = c("trip_step_error", "error", "condition"),
    list(message = redact_secrets(message), call = NULL, step = step)
  )
}
