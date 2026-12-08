# End-to-end tests: the real app in a real browser (shinytest2), with real
# worker processes. Only the Census, TIGER and EIA servers are faked. See
# helper-e2e.R.

test_that("an agency can go from the screening questions to the exported forecast", {
  skip_if_no_browser()
  csv_path <- write_ridership_csv(routes = c("1", "2"), years = 2021:2023)
  zip_path <- write_gtfs_zip()

  app <- shinytest2::AppDriver$new(
    e2e_app(), name = "workflow",
    load_timeout = 120 * 1000, timeout = 30 * 1000, width = 1400, height = 900
  )
  withr::defer(app$stop())

  # The health check answers while the app runs.
  health <- httr::GET(paste0(sub("/$", "", app$get_url()), "/healthz"))
  expect_identical(httr::status_code(health), 200L)
  expect_identical(httr::content(health, as = "text", encoding = "UTF-8"), "ok")
  other_path <- httr::GET(paste0(sub("/$", "", app$get_url()), "/healthz/other"))
  expect_identical(httr::status_code(other_path), 404L)

  # 1. Screening, and 2. Ridership upload
  go_to_gtfs_step(app, csv_path)

  # 3. GTFS upload, then Census data. The server has a Census key, so the app
  #    does not ask the user for one.
  app$upload_file(upload_routes = zip_path)
  click_when_ready(app, "get_acs")
  expect_false(app$get_js("document.querySelector('#api_key') !== null"))
  wait_for_tab(app, "pan_4")

  # 4. Model creation: the default model is there, with VRM in it
  default_model <- app$wait_for_value(output = "tbl_mod_stepwise", timeout = 60 * 1000)
  expect_match(output_html(default_model), "VRM")
  app$click(selector = "#use_this_model_button")
  wait_for_tab(app, "pan_5")

  # 5. Model review
  expect_match(output_html(app$wait_for_value(output = "coefficients_review")), "VRM")
  app$click(selector = "#proceed_to_forecast")
  wait_for_tab(app, "pan_6")

  # 6. Scenario for all routes, then the forecast
  app$wait_for_value(output = "dtScenarios")
  app$click(selector = "#save_route_scenario")
  click_when_ready(app, "buttonRun")
  wait_for_tab(app, "pan_7")

  # 7. Visualization: the plot, and the zip with one plot for each route
  expect_false(is.null(app$wait_for_value(output = "viz_plot", timeout = 60 * 1000)$src))
  plots <- utils::unzip(app$get_download("download_plots"), list = TRUE)
  expect_setequal(
    plots$Name,
    c("plot_ridership_1.png", "plot_ridership_2.png", "plot_ridership_all_routes.png")
  )
  expect_true(all(plots$Length > 0))
  app$click(selector = "#go_to_export")
  wait_for_tab(app, "pan_8")

  # 8. Export: CSV and Excel hold the same forecast
  forecast_csv <- utils::read.csv(app$get_download("download_csv"))
  expect_named(forecast_csv, c("route_id", "year", "month", "avg_daily_upt",
                               "tot_weekday_upt", "forecast", "scenario", "date"))
  expect_setequal(unique(forecast_csv$route_id), c("1", "2", "all_routes"))
  expect_setequal(unique(forecast_csv$scenario), c("Observed", "Low", "Medium", "High"))
  expect_identical(max(forecast_csv$date), "2024-12-01")
  expect_true(all(is.finite(forecast_csv$avg_daily_upt)))

  forecast_xlsx <- readxl::read_excel(app$get_download("download_xlsx"))
  expect_identical(nrow(forecast_xlsx), nrow(forecast_csv))
  expect_equal(forecast_xlsx$avg_daily_upt, forecast_csv$avg_daily_upt)

  # No step wrote an error to the server log.
  expect_identical(grep("[TRiP] ERROR", server_log(app), fixed = TRUE, value = TRUE), character(0))
})

test_that("a second user is not blocked while the first user gets Census data", {
  skip_if_no_browser()
  csv_path <- write_ridership_csv(routes = c("1", "2"), years = 2021:2023)
  zip_path <- write_gtfs_zip()

  # Four ACS years at 4 seconds each: the Census step takes 16 seconds or more.
  first <- shinytest2::AppDriver$new(
    e2e_app(census_delay = 4), name = "first-user",
    load_timeout = 120 * 1000, timeout = 30 * 1000
  )
  withr::defer(first$stop())

  go_to_gtfs_step(first, csv_path)
  first$upload_file(upload_routes = zip_path)
  click_when_ready(first, "get_acs")

  # A second browser session on the same R process.
  second <- shinytest2::AppDriver$new(
    first$get_url(), name = "second-user",
    load_timeout = 30 * 1000, timeout = 30 * 1000
  )
  withr::defer(second$stop())

  started <- Sys.time()
  second$click(selector = "#compatibility_button")
  answer <- second$wait_for_value(output = "textWarn1", timeout = 10 * 1000)
  seconds_to_answer <- as.numeric(Sys.time() - started, units = "secs")

  expect_match(output_html(answer), "compatible with the intended use")
  expect_lt(seconds_to_answer, 3)

  # The first user's Census step was in progress during all of that...
  expect_identical(first$get_value(input = "main_nav"), "pan_3")

  # ...and it completes.
  wait_for_tab(first, "pan_4", timeout = 120)
})
