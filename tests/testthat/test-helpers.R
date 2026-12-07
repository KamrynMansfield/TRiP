# Tests for the small data-in/data-out helpers used throughout the app.

# --- count_weekdays() ---------------------------------------------------------

test_that("count_weekdays() counts Monday-Friday days per month", {
  withr::local_locale(c(LC_TIME = "C"))
  df <- data.frame(year = c(2024, 2023, 2024, 2025), month = c(2, 2, 9, 6))

  result <- count_weekdays(df)

  # Feb 2024 (leap year) has 21, Feb 2023 has 20, Sep 2024 has 21, Jun 2025 has 21
  expect_identical(result$weekdays_in_month, c(21L, 20L, 21L, 21L))
})

test_that("count_weekdays() keeps existing columns and supports custom names", {
  withr::local_locale(c(LC_TIME = "C"))
  df <- data.frame(yr = 2024, mo = 12, upt = 100)

  result <- count_weekdays(df, year_col = "yr", month_col = "mo")

  expect_named(result, c("yr", "mo", "upt", "weekdays_in_month"))
  expect_identical(result$weekdays_in_month, 22L)
})

test_that("count_weekdays() errors when the year or month column is missing", {
  expect_error(
    count_weekdays(data.frame(year = 2024)),
    "year and month columns must exist"
  )
})

# --- get_eia_region_code() ----------------------------------------------------

counties_in_state <- function(statefp) {
  sf::st_sf(
    STATEFP = statefp,
    geometry = sf::st_sfc(sf::st_point(c(0, 0)), crs = 4326)
  )
}

test_that("get_eia_region_code() maps a state FIPS code to its PADD region", {
  expect_identical(get_eia_region_code(counties_in_state("47")), "R20") # Tennessee
  expect_identical(get_eia_region_code(counties_in_state("48")), "R30") # Texas
  expect_identical(get_eia_region_code(counties_in_state("36")), "R1Y") # New York
  expect_identical(get_eia_region_code(counties_in_state("06")), "R50") # California
  expect_identical(get_eia_region_code(counties_in_state("08")), "R40") # Colorado
})

test_that("get_eia_region_code() uses the first county's state", {
  counties <- sf::st_sf(
    STATEFP = c("47", "06"),
    geometry = sf::st_sfc(sf::st_point(c(0, 0)), sf::st_point(c(1, 1)), crs = 4326)
  )

  expect_identical(get_eia_region_code(counties), "R20")
})

# --- organize_scenario_df() ---------------------------------------------------

test_that("organize_scenario_df() reshapes to long format with decimal changes", {
  scenarios <- data.frame(
    Variable = c("VRM", "Gas Price"),
    Low.Estimate = c("-5%", "0"),
    Mid.Estimate = c("0%", "2.5"),
    High.Estimate = c("5%", "10%")
  )

  result <- organize_scenario_df(scenarios)

  expect_named(result, c("variable", "scenario", "change"))
  expect_identical(result$variable, rep(c("VRM", "Gas Price"), each = 3))
  expect_identical(result$scenario, rep(c("Low", "Medium", "High"), 2))
  expect_equal(result$change, c(-0.05, 0, 0.05, 0, 0.025, 0.10))
})

# --- get_elasticity_variables() -----------------------------------------------

test_that("get_elasticity_variables() returns display labels for model coefficients", {
  coefs <- c(log_vrm = 0.4, log_fare = -0.2, year_cent = 0.01)

  expect_identical(
    get_elasticity_variables(coefs),
    c("VRM" = "log_vrm", "Fares" = "log_fare")
  )
})

test_that("get_elasticity_variables() excludes brt", {
  result <- get_elasticity_variables(c(log_vrm = 0.4, brt = 0.1))

  expect_false("brt" %in% result)
})

test_that("get_elasticity_variables() includes agency-supplied variables", {
  coefs <- c(log_vrm = 0.4, log_stops = 0.1)

  result <- get_elasticity_variables(coefs, addnl_vars = c("Stops" = "log_stops"))

  expect_identical(result, c("VRM" = "log_vrm", "Stops" = "log_stops"))
})

test_that("get_elasticity_variables() falls back to VRM and gas price with no model", {
  expect_identical(
    get_elasticity_variables(),
    c("VRM" = "log_vrm", "Gas Price" = "log_gas_price")
  )
})
