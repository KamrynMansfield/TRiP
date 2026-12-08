# Tests for the slow steps: the Census pull, the gas price pull, model fitting
# and forecasting. One R process serves all users, so these steps run in
# worker processes and the server stays free for other sessions.

# --- worker_count() -------------------------------------------------------------

test_that("worker_count() reads TRIP_WORKERS and defaults to 2", {
  withr::local_envvar(TRIP_WORKERS = NA)
  expect_identical(worker_count(), 2L)

  withr::local_envvar(TRIP_WORKERS = "4")
  expect_identical(worker_count(), 4L)

  withr::local_envvar(TRIP_WORKERS = "0")
  expect_identical(worker_count(), 0L)
})

test_that("worker_count() ignores a value that is not a whole number from 0", {
  for (bad in c("many", "-1", "", "1.5")) {
    withr::local_envvar(TRIP_WORKERS = bad)
    expect_identical(worker_count(), 2L)
  }
})

# --- worker_call() --------------------------------------------------------------

test_that("worker_call() returns the value of a package function", {
  result <- worker_call("count_weekdays", list(data.frame(year = 2024, month = 2)))

  expect_true(result$ok)
  expect_identical(result$value$weekdays_in_month, 21L)
})

test_that("worker_call() returns a failure as data, with the step that failed", {
  local_mocked_bindings(
    prepare_census_data = function(...) stop(step_error("acs", "ACS download failed for 2023: Invalid Key"))
  )

  result <- worker_call("prepare_census_data", list())

  expect_false(result$ok)
  expect_identical(result$step, "acs")
  expect_identical(result$message, "ACS download failed for 2023: Invalid Key")
})

test_that("worker_call() uses the function name as the step for other errors", {
  withr::local_envvar(CENSUS_API_KEY = "census-secret-1")
  local_mocked_bindings(get_gas_data = function(...) stop("failed with key=census-secret-1"))

  result <- worker_call("get_gas_data", list())

  expect_false(result$ok)
  expect_identical(result$step, "get_gas_data")
  expect_identical(result$message, "failed with key=[redacted]")
})

# --- Real worker processes ------------------------------------------------------

test_that("with workers, a task runs in a different R process", {
  skip_on_cran()
  withr::local_envvar(TRIP_WORKERS = "1")
  start_workers()
  withr::defer(stop_workers())

  result <- NULL
  promises::then(run_in_worker("worker_ping", list()), function(value) result <<- value)
  deadline <- Sys.time() + 60
  while (is.null(result) && Sys.time() < deadline) later::run_now(0.1)

  expect_true(result$ok)
  expect_false(identical(result$value, Sys.getpid()))
})

test_that("with TRIP_WORKERS=0, a task runs in the server process", {
  withr::local_envvar(TRIP_WORKERS = "0")

  result <- NULL
  promises::then(run_in_worker("worker_ping", list()), function(value) result <<- value)
  while (!later::loop_empty()) later::run_now()

  expect_identical(result$value, Sys.getpid())
})

test_that("a worker process that fails gives a failure result, not an error", {
  local_mocked_bindings(
    mirai = function(...) promises::promise_reject(simpleError("connection reset")),
    .package = "mirai"
  )
  withr::local_envvar(TRIP_WORKERS = "1")

  result <- NULL
  promises::then(run_in_worker("worker_ping", list()), function(value) result <<- value)
  while (!later::loop_empty()) later::run_now()

  expect_false(result$ok)
  expect_identical(result$step, "worker")
  expect_match(result$message, "connection reset")
})

# Runs the event loop until the promise has a value, and returns the value.
wait_for_result <- function(promise, timeout = 60) {
  result <- NULL
  promises::then(promise, function(value) result <<- value)
  deadline <- Sys.time() + timeout
  while (is.null(result) && Sys.time() < deadline) later::run_now(0.1)
  result
}

test_that("worker_call() stops a function that passes the time limit", {
  started <- Sys.time()
  result <- worker_call("worker_ping", list(delay_sec = 20), timeout_sec = 1)

  expect_false(result$ok)
  expect_identical(result$step, "worker_ping")
  expect_match(result$message, "time limit of 1 second")
  expect_lt(as.numeric(Sys.time() - started, units = "secs"), 10)

  # the limit is gone after the call
  expect_true(worker_call("worker_ping", list(delay_sec = 1.5), timeout_sec = 60)$ok)
})

test_that("worker_call() reports a time limit that arrives as an interrupt", {
  # During a request to another server, R signals the time limit as an
  # interrupt and not as an error.
  local_mocked_bindings(worker_ping = function(...) rlang::interrupt())

  result <- worker_call("worker_ping", list(), timeout_sec = 30)

  expect_false(result$ok)
  expect_match(result$message, "time limit of 30 seconds")
})

test_that("run_in_worker() gives the time limit to the worker", {
  seen <- NULL
  local_mocked_bindings(
    mirai = function(..., timeout_sec, .timeout = NULL) {
      seen <<- list(timeout_sec = timeout_sec, .timeout = .timeout)
      promises::promise_resolve(list(ok = TRUE, value = 1))
    },
    .package = "mirai"
  )
  local_mocked_bindings(ensure_workers = function() NULL)
  withr::local_envvar(TRIP_WORKERS = "1", TRIP_TASK_TIMEOUT_SEC = NA)

  run_in_worker("worker_ping", list())
  expect_identical(seen$timeout_sec, 600L)

  withr::local_envvar(TRIP_TASK_TIMEOUT_SEC = "30")
  run_in_worker("worker_ping", list())
  expect_identical(seen$timeout_sec, 30L)
  # The limit of mirai also counts the time that a task waits for a free
  # worker. It is only a safety net, so it is much longer.
  expect_gte(seen$.timeout, 4 * 30 * 1000)
})

test_that("a worker that passes the time limit gives a failure result", {
  skip_on_cran()
  withr::local_envvar(TRIP_WORKERS = "1", TRIP_TASK_TIMEOUT_SEC = "60")
  start_workers()
  withr::defer(stop_workers())

  # the worker has loaded the package and answers
  expect_true(wait_for_result(run_in_worker("worker_ping", list()))$ok)

  withr::local_envvar(TRIP_TASK_TIMEOUT_SEC = "1")
  started <- Sys.time()
  result <- wait_for_result(run_in_worker("worker_ping", list(delay_sec = 20)))

  expect_false(result$ok)
  expect_match(result$message, "time limit")
  expect_lt(as.numeric(Sys.time() - started, units = "secs"), 10)

  # the worker is free again for the next task
  withr::local_envvar(TRIP_TASK_TIMEOUT_SEC = "60")
  expect_true(wait_for_result(run_in_worker("worker_ping", list()))$ok)
})

test_that("the time that a task waits for a free worker is not part of its time limit", {
  skip_on_cran()
  withr::local_envvar(TRIP_WORKERS = "1", TRIP_TASK_TIMEOUT_SEC = "3")
  start_workers()
  withr::defer(stop_workers())
  expect_true(wait_for_result(run_in_worker("worker_ping", list()))$ok)

  # two tasks of 2 seconds for one worker: the second waits 2 seconds
  first <- run_in_worker("worker_ping", list(delay_sec = 2))
  second <- run_in_worker("worker_ping", list(delay_sec = 2))

  expect_true(wait_for_result(first)$ok)
  expect_true(wait_for_result(second)$ok)
})

test_that("a worker process that died is replaced", {
  skip_on_cran()
  skip_on_os("windows")
  withr::local_envvar(TRIP_WORKERS = "1", TRIP_TASK_TIMEOUT_SEC = "30")
  start_workers()
  withr::defer(stop_workers())

  first_pid <- wait_for_result(run_in_worker("worker_ping", list()))$value
  tools::pskill(first_pid, tools::SIGKILL)
  deadline <- Sys.time() + 10
  while (mirai::status()$connections > 0 && Sys.time() < deadline) Sys.sleep(0.1)
  expect_identical(as.integer(mirai::status()$connections), 0L)

  result <- wait_for_result(run_in_worker("worker_ping", list()), timeout = 20)

  expect_true(isTRUE(result$ok))
  expect_false(identical(result$value, first_pid))
})

# --- fit_default_model() and forecast_saved_scenarios() -------------------------

test_that("fit_default_model() fits the stepwise model", {
  data <- make_ridership_fixture()

  model <- suppressWarnings(fit_default_model(
    data_xlsx = data, acs_data = NULL, gas_data = NULL,
    variables = c("[VRM]" = "log_vrm", "[Month]" = "factor(month)"), fare_df = NULL
  ))

  expect_s3_class(model, "fixest")
  expect_equal(coef(model)[["log_vrm"]], 0.5, tolerance = 0.05)
})

test_that("fit_default_model() puts VRM back when the stepwise model drops it", {
  forced_variables <- NULL
  local_mocked_bindings(
    create_regression_model = function(...) list(coefficients = c("factor(month)2" = 1, year_cent = 2)),
    create_regression_model_forced = function(..., variables) {
      forced_variables <<- variables
      "forced model"
    }
  )

  model <- fit_default_model(make_ridership_fixture(), NULL, NULL, c("log_vrm", "year_cent"), NULL)

  expect_identical(model, "forced model")
  expect_setequal(forced_variables, c("year_cent", "log_vrm", "factor(month)"))
})

test_that("forecast_saved_scenarios() forecasts each route with its own scenario", {
  scenarios <- rbind(
    cbind(Route = "1", make_scenario_fixture(low = "0%", mid = "0%", high = "0%")),
    cbind(Route = "2", make_scenario_fixture(low = "0%", mid = "10%", high = "20%"))
  )

  result <- suppressWarnings(forecast_saved_scenarios(
    coefs = c(log_vrm = 0.5),
    data_xlsx = make_ridership_fixture(routes = c("1", "2")),
    acs_data = NULL, gas_data = NULL,
    saved_scenarios = scenarios,
    five_year = FALSE
  ))

  expect_setequal(unique(result$route_id), c("1", "2", "all_routes"))
  last <- result[result$year == 2024 & result$month == 12, ]
  spread <- function(route) {
    rows <- last[last$route_id == route, ]
    rows$avg_daily_upt[rows$scenario == "High"] / rows$avg_daily_upt[rows$scenario == "Low"]
  }
  expect_equal(spread("1"), 1)
  expect_equal(spread("2"), 1.20^0.5)
  expect_equal(
    sum(last$avg_daily_upt[last$route_id == "all_routes"]),
    sum(last$avg_daily_upt[last$route_id %in% c("1", "2")])
  )
})

# --- The app: Census ------------------------------------------------------------

test_that("the server stays free while the Census step runs in a worker", {
  withr::local_envvar(EIA_API_KEY = "", CENSUS_API_KEY = "census-key")
  csv_path <- write_ridership_csv(routes = c("1", "2"))
  zip_path <- write_gtfs_zip()
  local_offline_app_startup()
  local_mocked_bindings(prepare_census_data = function(...) census_result_fixture())
  workers <- local_manual_workers()

  shiny::testServer(app_server, {
    session$setInputs(upload_data = upload_value(csv_path), upload_routes = upload_value(zip_path))

    # The click returns at once. The work is with the worker.
    session$setInputs(get_acs = 1)
    wait_for_tasks(session)
    expect_identical(workers$calls, "prepare_census_data")
    expect_identical(census_task$status(), "running")
    expect_null(acs_data())

    # The server answers other input during that time.
    session$setInputs(qRedesign = "yes", qUniversity = "no", qRail = "no")
    expect_true(screening_result()$has_warnings)

    workers$finish()
    wait_for_tasks(session)
    expect_identical(census_task$status(), "success")
    expect_identical(acs_data(), census_result_fixture())
    expect_true(ok_to_run_model())
  })
})

test_that("the Census step sends the worker the routes, counties, years and key", {
  withr::local_envvar(EIA_API_KEY = "", CENSUS_API_KEY = "census-key")
  csv_path <- write_ridership_csv(routes = c("1", "2"), years = 2021:2023)
  zip_path <- write_gtfs_zip()
  local_offline_app_startup()
  workers <- local_manual_workers()

  shiny::testServer(app_server, {
    session$setInputs(upload_data = upload_value(csv_path), upload_routes = upload_value(zip_path))
    session$setInputs(get_acs = 1)
    wait_for_tasks(session)

    args <- workers$args[[1]]
    expect_identical(args$years, 2020:2023)
    expect_identical(args$start_month, "2021-1")
    expect_identical(args$end_month, "2023-12")
    expect_identical(args$key, "census-key")
    expect_identical(args$route_geom$route_id, c("1", "2"))
    expect_true("47" %in% args$county_info$STATEFP)
  })
})

test_that("a Census result for data that was replaced is discarded", {
  withr::local_envvar(EIA_API_KEY = "", CENSUS_API_KEY = "census-key")
  csv_path <- write_ridership_csv(routes = c("1", "2"))
  newer_csv_path <- write_ridership_csv(routes = c("1", "2"), years = 2022:2023)
  zip_path <- write_gtfs_zip()
  local_offline_app_startup()
  local_mocked_bindings(prepare_census_data = function(...) census_result_fixture())
  workers <- local_manual_workers()

  shiny::testServer(app_server, {
    session$setInputs(upload_data = upload_value(csv_path), upload_routes = upload_value(zip_path))
    session$setInputs(get_acs = 1)
    wait_for_tasks(session)

    session$setInputs(upload_data = upload_value(newer_csv_path))
    wait_for_tasks(session)

    expect_message(
      {
        workers$finish(1)
        wait_for_tasks(session)
      },
      "INFO step=census .*discarded"
    )
    expect_null(acs_data())
    expect_null(ok_to_run_model())
  })
})

# --- The app: gas prices --------------------------------------------------------

test_that("gas prices come from a worker", {
  withr::local_envvar(EIA_API_KEY = "eia-key", CENSUS_API_KEY = "census-key")
  csv_path <- write_ridership_csv(routes = c("1", "2"), years = 2022:2023)
  zip_path <- write_gtfs_zip()
  local_offline_app_startup()
  prices <- data.frame(gas_price = 3.5, month = 1, year = 2022)
  local_mocked_bindings(get_gas_data = function(...) prices)
  workers <- local_manual_workers()

  shiny::testServer(app_server, {
    session$setInputs(upload_data = upload_value(csv_path), upload_routes = upload_value(zip_path))
    wait_for_tasks(session)

    expect_identical(workers$calls, "get_gas_data")
    expect_null(gas())
    expect_identical(workers$args[[1]]$api_key, "eia-key")
    expect_identical(workers$args[[1]]$start_year, 2022)

    workers$finish()
    wait_for_tasks(session)
    expect_identical(gas(), prices)
  })
})

test_that("the default model is not fitted while the gas prices are on their way", {
  withr::local_envvar(EIA_API_KEY = "eia-key", CENSUS_API_KEY = "census-key")
  csv_path <- write_ridership_csv(routes = c("1", "2"), years = 2022:2023)
  zip_path <- write_gtfs_zip()
  local_offline_app_startup()
  prices <- data.frame(gas_price = 3.5, month = 1, year = 2022)
  local_mocked_bindings(get_gas_data = function(...) prices)
  workers <- local_manual_workers()

  suppressWarnings(shiny::testServer(app_server, {
    session$setInputs(
      upload_data = upload_value(csv_path), upload_routes = upload_value(zip_path),
      has_fare_changes = "no", brt_question = "no", fare_question = "no",
      select_1_or_5 = "one", route_mode = "new"
    )
    session$setInputs(confirm_skip = 1)
    wait_for_tasks(session)

    # A fit now would be without gas price, and a second fit would replace it
    # when the prices arrive, possibly after the user selected the first one.
    expect_identical(workers$calls, "get_gas_data")

    workers$finish()
    wait_for_tasks(session)
    expect_identical(workers$calls, c("get_gas_data", "fit_default_model"))
    expect_identical(workers$args[[2]]$gas_data, prices)
  }))
})

# --- The app: models and forecast -----------------------------------------------

test_that("the default model, the alternative model and the forecast come from workers", {
  withr::local_envvar(EIA_API_KEY = "", CENSUS_API_KEY = "census-key")
  csv_path <- write_ridership_csv(routes = c("1", "2"))
  local_offline_app_startup()
  workers <- local_manual_workers()

  suppressWarnings(shiny::testServer(app_server, {
    session$setInputs(
      upload_data = upload_value(csv_path),
      has_fare_changes = "no", brt_question = "no", fare_question = "no",
      select_1_or_5 = "one", route_mode = "new"
    )
    session$setInputs(confirm_skip = 1)
    wait_for_tasks(session)

    # default model
    expect_identical(workers$calls, "fit_default_model")
    expect_error(first_model(), class = "shiny.silent.error")
    workers$finish()
    wait_for_tasks(session)
    expect_s3_class(first_model(), "fixest")
    # The inputs of the model change two times before a fit is complete. The
    # second fit waits for the first. The result of the first fit is for old
    # inputs, so it is not shown.
    gas(data.frame(gas_price = 3.5, month = 1, year = 2022))
    wait_for_tasks(session)
    gas(NULL)
    wait_for_tasks(session)
    workers$resolvers[[2]](list(ok = TRUE, value = "a model for old inputs"))
    wait_for_tasks(session)
    expect_error(first_model(), class = "shiny.silent.error")
    expect_length(workers$calls, 3)
    workers$finish(3)
    wait_for_tasks(session)
    expect_s3_class(first_model(), "fixest")

    # alternative model
    session$setInputs(variables_forced = c("log_vrm", "factor(month)"), run_model_forced = 1)
    wait_for_tasks(session)
    expect_identical(workers$calls[[4]], "create_regression_model_forced")
    expect_null(model_forced())
    workers$finish()
    wait_for_tasks(session)
    expect_s3_class(model_forced(), "fixest")

    # forecast
    session$setInputs(use_this_model_button = 1)
    session$setInputs(proceed_to_forecast = 1)
    session$setInputs(route_selected = "__ALL_REMAINING__", save_route_scenario = 1)
    session$setInputs(buttonRun = 1)
    wait_for_tasks(session)
    expect_identical(workers$calls[[5]], "forecast_saved_scenarios")
    expect_error(forecast_df(), class = "shiny.silent.error")
    workers$finish()
    wait_for_tasks(session)
    expect_setequal(unique(forecast_df()$route_id), c("1", "2", "all_routes"))
    expect_setequal(unique(forecast_df()$scenario), c("Observed", "Low", "Medium", "High"))

    # plot zip: 143 plots for a large agency take 20 seconds, so a worker
    # draws them too
    try(output$download_plots, silent = TRUE)
    wait_for_tasks(session)
    expect_identical(workers$calls[[4]], "write_plots_zip")
    expect_setequal(workers$args[[4]]$routes, c("1", "2", "all_routes"))
    expect_match(workers$args[[4]]$zipfile, "\\.zip$")
  }))
})

test_that("a model that cannot be fitted is logged and explained", {
  withr::local_envvar(EIA_API_KEY = "", CENSUS_API_KEY = "census-key")
  csv_path <- write_ridership_csv(routes = c("1", "2"))
  local_offline_app_startup()
  local_mocked_bindings(fit_default_model = function(...) stop("no candidate variables remain"))

  shiny::testServer(app_server, {
    session$setInputs(upload_data = upload_value(csv_path), has_fare_changes = "no")

    expect_message(
      {
        session$setInputs(confirm_skip = 1)
        wait_for_tasks(session)
      },
      "ERROR step=fit_default_model .*: no candidate variables remain"
    )
    expect_error(first_model(), "Unable to create the model.*no candidate variables remain")
  })
})

# --- run_app() ------------------------------------------------------------------

test_that("run_app() starts the workers when the app starts, and stops them after", {
  started <- 0
  stopped <- 0
  local_mocked_bindings(
    start_workers = function(...) started <<- started + 1,
    stop_workers = function(...) stopped <<- stopped + 1
  )

  app <- run_app()
  expect_identical(started, 0)

  app$onStart()
  expect_identical(started, 1)
})
