# Tests for the modelling core: building the model data frame, fitting and
# pruning the regression, reviewing coefficient signs, and forecasting.

# make_model_data_frame() warns about the missing optional `brt` column when the
# agency doesn't supply one; that's expected for these fixtures.
quiet_model_df <- function(...) suppressWarnings(make_model_data_frame(...))

# --- make_model_data_frame() --------------------------------------------------

test_that("make_model_data_frame() logs ridership and adds model columns", {
  withr::local_locale(c(LC_TIME = "C"))
  ridership <- make_ridership_fixture(routes = c("1", "2"))

  result <- quiet_model_df(ridership)

  expect_true(all(c("log_upt", "log_upt_avg", "log_vrm", "log_fare", "brt",
                    "year_cent", "time", "weekdays_in_month") %in% names(result)))
  expect_false(any(c("upt", "vrm", "fare") %in% names(result)))
  expect_equal(result$log_vrm, log(ridership$vrm))
  expect_equal(result$log_upt_avg, log(ridership$upt / result$weekdays_in_month))
})

test_that("make_model_data_frame() centres years and numbers months chronologically", {
  result <- quiet_model_df(make_ridership_fixture(routes = "1", years = 2021:2022))

  expect_identical(range(result$year_cent), c(0L, 1L))
  expect_identical(result$time, 1:24)
})

test_that("make_model_data_frame() defaults to a constant fare and no BRT", {
  result <- quiet_model_df(make_ridership_fixture(routes = "1"))

  expect_true(all(result$log_fare == 0))
  expect_true(all(result$brt == 0))
})

test_that("make_model_data_frame() applies fare changes from their start date", {
  fares <- data.frame(change_date = "2022-07-01", prev_fare = 1, new_fare = 2)

  result <- quiet_model_df(make_ridership_fixture(routes = "1"), fare_df = fares)

  before <- result$year < 2022 | (result$year == 2022 & result$month < 7)
  expect_true(all(result$log_fare[before] == log(1)))
  expect_true(all(result$log_fare[!before] == log(2)))
})

test_that("make_model_data_frame() joins gas prices by month and year", {
  ridership <- make_ridership_fixture(routes = "1", years = 2022)
  gas <- data.frame(year = 2022, month = 1:12, gas_price = 3 + (1:12) / 10)

  result <- quiet_model_df(ridership, gas_data = gas)

  expect_equal(result$log_gas_price, log(3 + (1:12) / 10))
  expect_s3_class(result$month, "factor")
})

test_that("make_model_data_frame() returns NA rather than -Inf for zero values", {
  ridership <- make_ridership_fixture(routes = "1", years = 2022)
  ridership$vrm[1] <- 0

  result <- quiet_model_df(ridership)

  expect_true(is.na(result$log_vrm[1]))
})

# --- create_regression_model() ------------------------------------------------

model_vars <- c("[VRM]" = "log_vrm", "[Month]" = "factor(month)", "[Year]" = "year_cent")

# With seed 2 neither the year trend nor the (pure-noise) month dummies are
# significant, so selection prunes all the way down to VRM alone. Fitted once
# and shared by the tests below.
fixture_model <- suppressWarnings(
  create_regression_model(make_ridership_fixture(seed = 2), NULL, NULL, model_vars)
)

test_that("create_regression_model() recovers the true VRM elasticity", {
  expect_s3_class(fixture_model, "fixest")
  expect_equal(unname(coef(fixture_model)[["log_vrm"]]), 0.5, tolerance = 0.02)
})

test_that("create_regression_model() prunes insignificant variables", {
  # Also guards the single-remaining-variable case, which used to crash.
  expect_identical(names(coef(fixture_model)), "log_vrm")
})

test_that("create_regression_model() uses route fixed effects", {
  fe <- get_fe(fixture_model, "route_id")

  expect_named(fe, c("group", "effect"))
  expect_setequal(fe$group, as.character(1:15))
  # Route effects in the fixture step up by 0.5 per route
  fe <- fe[order(as.integer(fe$group)), ]
  expect_equal(diff(fe$effect), rep(0.5, 14), tolerance = 0.05)
})

test_that("create_regression_model() errors when no candidates remain", {
  expect_error(
    suppressWarnings(create_regression_model(
      make_ridership_fixture(), NULL, NULL, character(0)
    )),
    "No candidate variables"
  )
})

# --- check_coefficients() -----------------------------------------------------

# check_coefficients() only needs coef(); a stub keeps the sign cases explicit.
fake_model <- function(coefs) structure(list(coefficients = coefs), class = "fake_model")

local_fake_model_coef <- function(env = parent.frame()) {
  local_mocked_s3_method("coef", "fake_model", function(object, ...) object$coefficients,
                         frame = env)
}

coef_table_data <- function(coefs, extra_vars = NULL) {
  local_fake_model_coef()
  check_coefficients(fake_model(coefs), extra_vars)[["_data"]]
}

test_that("check_coefficients() passes coefficients with the expected sign", {
  result <- coef_table_data(c(log_vrm = 0.5, log_fare = -0.3))

  expect_identical(result$Variable, c("VRM", "Fare"))
  expect_identical(result$sign_check, c("sign_ok", "sign_ok"))
  expect_false("Message" %in% names(result))
})

test_that("check_coefficients() flags a negative VRM coefficient as an error", {
  result <- coef_table_data(c(log_vrm = -0.5))

  expect_identical(result$sign_check, "error")
  expect_match(result$Message, "VRM coefficient must be positive")
})

test_that("check_coefficients() warns on unexpected signs for other variables", {
  result <- coef_table_data(c(log_vrm = 0.5, log_gas_price = -0.1, log_fare = 0.2))

  expect_identical(result$sign_check, c("sign_ok", "warning", "warning"))
})

test_that("check_coefficients() always warns about BRT", {
  expect_identical(coef_table_data(c(brt = 0.2))$sign_check, "warning")
  expect_identical(coef_table_data(c(brt = -0.2))$sign_check, "warning")
})

test_that("check_coefficients() labels agency-supplied variables", {
  result <- coef_table_data(c(log_vrm = 0.5, log_stops = 0.1), c("Stops" = "log_stops"))

  expect_identical(result$Variable, c("VRM", "Stops"))
})

# --- forecast_ridership() -----------------------------------------------------

forecast_fixture <- function(scenarios = make_scenario_fixture(), ...) {
  suppressWarnings(forecast_ridership(
    coefs = c(log_vrm = 0.5),
    data_xlsx = make_ridership_fixture(routes = c("1", "2")),
    acs_data = NULL,
    gas_data = NULL,
    scenario_inputs_df = scenarios,
    ...
  ))
}

# The default one-year forecast, computed once and shared by the tests below.
fixture_forecast <- forecast_fixture()

test_that("forecast_ridership() returns observed history plus three scenarios", {
  result <- fixture_forecast

  expect_named(result, c("route_id", "year", "month", "avg_daily_upt",
                         "tot_weekday_upt", "forecast", "scenario", "date"))
  expect_setequal(unique(result$scenario), c("Observed", "Low", "Medium", "High"))
  expect_setequal(unique(result$route_id), c("1", "2", "all_routes"))
  expect_false(any(result$forecast[result$scenario == "Observed"]))
})

test_that("forecast_ridership() forecasts 12 months past the last observation", {
  result <- fixture_forecast

  forecast_dates <- result$date[result$forecast]
  expect_identical(max(forecast_dates), as.Date("2024-12-01"))
  # The reference month is repeated as the first forecast point for continuity
  expect_identical(min(forecast_dates), as.Date("2023-12-01"))
})

test_that("forecast_ridership() can forecast five years ahead", {
  result <- forecast_fixture(five_year = TRUE)

  expect_identical(max(result$date), as.Date("2028-12-01"))
})

test_that("forecast_ridership() applies the elasticity to scenario changes", {
  result <- fixture_forecast
  route_1 <- result[result$route_id == "1", ]

  ref <- route_1$avg_daily_upt[route_1$scenario == "Observed" &
                                 route_1$year == 2023 & route_1$month == 12]
  dec_2024 <- route_1[route_1$year == 2024 & route_1$month == 12, ]
  by_scenario <- stats::setNames(dec_2024$avg_daily_upt, dec_2024$scenario)

  # 12 months of 0%, 10% and 20% annual VRM growth, elasticity 0.5
  expect_equal(by_scenario[["Low"]], ref)
  expect_equal(by_scenario[["Medium"]], ref * 1.10^0.5)
  expect_equal(by_scenario[["High"]], ref * 1.20^0.5)
})

test_that("forecast_ridership() sums routes into all_routes", {
  result <- fixture_forecast
  medium <- result[result$scenario == "Medium" & result$year == 2024 & result$month == 6, ]

  expect_equal(
    medium$avg_daily_upt[medium$route_id == "all_routes"],
    sum(medium$avg_daily_upt[medium$route_id %in% c("1", "2")])
  )
})

test_that("forecast_ridership() converts averages to monthly weekday totals", {
  withr::local_locale(c(LC_TIME = "C"))
  result <- count_weekdays(fixture_forecast)

  expect_equal(result$tot_weekday_upt, result$avg_daily_upt * result$weekdays_in_month)
})
