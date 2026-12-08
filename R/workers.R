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
# The time that a task waits for a free worker is not part of the limit.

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
  .trip_state$worker_target <- n

  # Wait until the workers are connected, so that ensure_workers() does not
  # take a worker that is still starting for one that died.
  deadline <- Sys.time() + 10
  while (connected_workers() < n && Sys.time() < deadline) Sys.sleep(0.05)

  load_package_on_workers()

  log_info("workers", paste("Started", n, "worker process(es)"))
  invisible(n)
}

# The number of worker processes that are connected now.
connected_workers <- function() {
  as.integer(mirai::status()$connections)
}

# Loads the package on each worker. A package that pkgload::load_all() loaded
# is not installed, so the workers must load it from the source directory.
load_package_on_workers <- function() {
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
  invisible(NULL)
}

#' Replace worker processes that died
#'
#' The operating system can kill a worker, for example when the instance has
#' no memory left. mirai does not start a new one. Without this function, each
#' later task would wait for a worker that does not exist.
#'
#' [run_in_worker()] calls this before each task. The task that was running in
#' the worker that died fails immediately. The tasks in the other workers
#' continue.
#'
#' @returns The number of workers that were started, invisibly.
#' @keywords internal
#' @noRd
ensure_workers <- function() {
  if (!isTRUE(.trip_state$started_workers)) return(invisible(0L))

  missing <- .trip_state$worker_target - connected_workers()
  if (missing <= 0) return(invisible(0L))

  log_error("workers", paste(missing, "worker process(es) died and will be replaced"))
  mirai::launch_local(missing)
  deadline <- Sys.time() + 10
  while (connected_workers() < .trip_state$worker_target && Sys.time() < deadline) Sys.sleep(0.05)
  load_package_on_workers()
  invisible(missing)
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

  tryCatch(ensure_workers(), error = function(e) log_error("workers", e))

  # The worker applies the time limit to the work itself (see worker_call()),
  # which frees the worker if a request to another server hangs. The limit of
  # mirai also counts the time that a task waits for a free worker, so it is
  # only a safety net for a worker that does not obey its own limit.
  timeout_sec <- task_timeout_sec()
  task <- mirai::mirai(
    get("worker_call", envir = asNamespace("TRiP"))(fn_name, args, timeout_sec),
    fn_name = fn_name,
    args = args,
    timeout_sec = timeout_sec,
    .timeout = 6 * timeout_sec * 1000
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
#' @param timeout_sec The time limit for the function, in seconds. `NULL` is
#'   no limit.
#' @returns `list(ok = TRUE, value = <result>)`, or
#'   `list(ok = FALSE, step = <step>, message = <cause>)`. The step comes from
#'   a `trip_step_error`. For other errors it is `fn_name`.
#' @keywords internal
#' @noRd
worker_call <- function(fn_name, args, timeout_sec = NULL) {
  if (!is.null(timeout_sec)) {
    on.exit(setTimeLimit(cpu = Inf, elapsed = Inf, transient = FALSE), add = TRUE)
    setTimeLimit(elapsed = timeout_sec, transient = TRUE)
  }

  timed_out <- function() {
    setTimeLimit(cpu = Inf, elapsed = Inf, transient = FALSE)
    worker_failure(fn_name, paste0(
      "The step did not finish in the time limit of ", timeout_sec,
      if (identical(as.numeric(timeout_sec), 1)) " second." else " seconds."
    ))
  }

  failure <- function(step, e) {
    # R stops the function with this message when the time limit is reached
    if (grepl("reached elapsed time limit", conditionMessage(e), fixed = TRUE)) {
      return(timed_out())
    }
    worker_failure(step, conditionMessage(e))
  }

  tryCatch(
    list(ok = TRUE, value = do.call(get(fn_name, envir = asNamespace("TRiP")), args)),
    trip_step_error = function(e) failure(e$step, e),
    error = function(e) failure(fn_name, e),
    # During a request to another server, the time limit arrives as an
    # interrupt. Nothing else interrupts a worker.
    interrupt = function(e) timed_out()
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
  # Short sleeps: in a worker, R does not apply the time limit during one
  # long Sys.sleep().
  end <- Sys.time() + delay_sec
  while (Sys.time() < end) Sys.sleep(0.05)
  Sys.getpid()
}
