# Tests for the "Download Plots (.zip)" archive on the Visualization tab.

zip_forecast_fixture <- function() {
  suppressWarnings(forecast_ridership(
    coefs = c(log_vrm = 0.5),
    data_xlsx = make_ridership_fixture(routes = c("1", "2")),
    acs_data = NULL,
    gas_data = NULL,
    scenario_inputs_df = make_scenario_fixture()
  ))
}

test_that("write_plots_zip() builds a flat zip with one PNG for each route", {
  zipfile <- withr::local_tempfile(fileext = ".zip")

  write_plots_zip(zip_forecast_fixture(), c("1", "2", "all_routes"), zipfile)

  contents <- utils::unzip(zipfile, list = TRUE)
  expect_setequal(
    contents$Name,
    c("plot_ridership_1.png", "plot_ridership_2.png", "plot_ridership_all_routes.png")
  )
  expect_true(all(contents$Length > 0))
})

test_that("write_plots_zip() does not need a system zip program", {
  # utils::zip() runs the program named in R_ZIPCMD. Point it at nothing.
  withr::local_envvar(R_ZIPCMD = "/nonexistent/zip", PATH = "")
  zipfile <- withr::local_tempfile(fileext = ".zip")

  write_plots_zip(zip_forecast_fixture(), "1", zipfile)

  expect_identical(utils::unzip(zipfile, list = TRUE)$Name, "plot_ridership_1.png")
})

test_that("write_plots_zip() plots each route one time only", {
  zipfile <- withr::local_tempfile(fileext = ".zip")

  write_plots_zip(zip_forecast_fixture(), c("1", "all_routes", "all_routes"), zipfile)

  expect_length(utils::unzip(zipfile, list = TRUE)$Name, 2)
})

test_that("write_plots_zip() leaves no plot files behind", {
  zipfile <- withr::local_tempfile(fileext = ".zip")
  before <- list.files(tempdir(), recursive = TRUE)

  write_plots_zip(zip_forecast_fixture(), c("1", "2"), zipfile)

  left_behind <- setdiff(list.files(tempdir(), recursive = TRUE), before)
  expect_identical(setdiff(left_behind, basename(zipfile)), character(0))
})

test_that("the app does not call utils::zip()", {
  server_code <- paste(deparse(app_server), collapse = "\n")
  expect_false(grepl("utils::zip", server_code, fixed = TRUE))
  expect_false("zip" %in% getNamespaceImports("TRiP")[["utils"]])
})
