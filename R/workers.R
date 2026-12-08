# workers.R ---------------------------------------------------------------
# One R process serves all the users who are connected to it. If a slow step
# runs in that process, all other users wait until it is complete. The slow
# steps (the Census pull, the gas price pull, model fitting and forecasting)
# therefore run in worker processes, which the mirai package manages.
# app_server() starts each step with shiny::ExtendedTask and run_in_worker().
#
# TRIP_WORKERS sets the number of worker processes. The default is 2. Each
# worker loads the package and uses approximately the same memory as the
# server process. Set TRIP_WORKERS=0 to run the slow steps in the server
# process: this uses less memory, but one user can then block the others.
#
# TRIP_TASK_TIMEOUT_SEC sets the time limit for one task. The default is 600.

#' The number of worker processes
#'
#' @returns The value of `TRIP_WORKERS` as an integer. If the variable is not
#'   set, or is not a whole number from 0, the value is 2.
#' @keywords internal
#' @noRd
worker_count <- function() {
  raw <- Sys.getenv("TRIP_WORKERS", "2")
  if (!grepl("^[0-9]+$", raw)) return(2L)
  as.integer(raw)
}

#' The time limit for one task in a worker
#'
#' @returns The value of `TRIP_TASK_TIMEOUT_SEC` in seconds. If the variable
#'   is not set, or is not a whole number larger than 0, the value is 600.
#' @keywords internal
#' @noRd
task_timeout_sec <- function() {
  raw <- Sys.getenv("TRIP_TASK_TIMEOUT_SEC", "600")
  if (!grepl("^[1-9][0-9]*$", raw)) return(600L)
  as.integer(raw)
}

#' Start the worker processes
#'
#' Starts `n` mirai daemons and loads the package on each of them, so that the
#' first task does not wait for the package to load. [run_app()] calls this
#' when the app starts. If daemons are already set (by a test, for example),
#' the function does not change them.
#'
#' The standard error stream of the workers goes to the standard error stream
#' of the server, so that their log lines are in the server log.
#'
#' @param n The number of workers.
#' @returns `n`, invisibly.
#' @keywords internal
#' @noRd
start_workers <- function(n = worker_count()) {
  if (n == 0 || mirai::daemons_set()) return(invisible(n))

  mirai::daemons(n, output = TRUE)
  .trip_state$started_workers <- TRUE

  # A package that pkgload::load_all() loaded is not installed, so the workers
  # must load it from the source directory.
  path <- dev_package_path()
  if (is.null(path)) {
    mirai::everywhere(loadNamespace("TRiP"))
  } else {
    mirai::everywhere(
      pkgload::load_all(path, quiet = TRUE, export_all = FALSE, helpers = FALSE,
                        attach_testthat = FALSE),
      path = path
    )
  }

  log_info("workers", paste("Started", n, "worker process(es)"))
  invisible(n)
}

#' Stop the worker processes that [start_workers()] started
#' @keywords internal
#' @noRd
stop_workers <- function() {
  if (isTRUE(.trip_state$started_workers)) {
    mirai::daemons(0)
    .trip_state$started_workers <- FALSE
  }
  invisible(NULL)
}

# The source directory, if pkgload::load_all() loaded the package. If the
# package is installed, NULL.
dev_package_path <- function() {
  if (!requireNamespace("pkgload", quietly = TRUE)) return(NULL)
  if (!pkgload::is_dev_package("TRiP")) return(NULL)
  getNamespaceInfo(asNamespace("TRiP"), "path")
}

#' Run a package function in a worker process
#'
#' @param fn_name The name of a function in this package.
#' @param args A list of arguments for the function.
#'
#' @returns A promise. It always resolves to a result list from
#'   [worker_call()], also when the function or the worker process fails, so
#'   the caller has one place to handle failures. With `TRIP_WORKERS=0` the
#'   function runs in the server process before the promise is returned.
#' @keywords internal
#' @noRd
run_in_worker <- function(fn_name, args) {
  if (worker_count() == 0) {
    return(promises::promise_resolve(worker_call(fn_name, args)))
  }

  # The time limit frees the worker if a request to another server hangs.
  task <- mirai::mirai(
    get("worker_call", envir = asNamespace("TRiP"))(fn_name, args),
    fn_name = fn_name,
    args = args,
    .timeout = task_timeout_sec() * 1000
  )

  # A rejected promise here is a problem with the worker process itself.
  promises::catch(task, function(e) worker_failure("worker", conditionMessage(e)))
}

#' Call a package function and return the result or the failure as data
#'
#' This is the code that runs in the worker. It does not signal errors: a
#' condition object does not keep its fields on the way back to the server.
#'
#' @inheritParams run_in_worker
#' @returns `list(ok = TRUE, value = <result>)`, or
#'   `list(ok = FALSE, step = <step>, message = <cause>)`. The step comes from
#'   a `trip_step_error`. For other errors it is `fn_name`.
#' @keywords internal
#' @noRd
worker_call <- function(fn_name, args) {
  tryCatch(
    list(ok = TRUE, value = do.call(get(fn_name, envir = asNamespace("TRiP")), args)),
    trip_step_error = function(e) worker_failure(e$step, conditionMessage(e)),
    error = function(e) worker_failure(fn_name, conditionMessage(e))
  )
}

worker_failure <- function(step, message) {
  list(ok = FALSE, step = step, message = redact_secrets(message))
}

#' The process id of the process that runs this function
#'
#' Used to make sure that a worker answers.
#'
#' @param delay_sec The number of seconds to wait before the answer. The tests
#'   use this to make a slow task.
#' @keywords internal
#' @noRd
worker_ping <- function(delay_sec = 0) {
  Sys.sleep(delay_sec)
  Sys.getpid()
}
