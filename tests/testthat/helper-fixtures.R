# Shared fixtures for the TRiP test suite. testthat sources helper-*.R files
# before running tests, so everything defined here is available in every test.

# Synthetic ridership data in the shape agencies upload on tab 2: one row per
# route-month with route_id, year, month, upt (monthly unlinked passenger
# trips) and vrm (vehicle revenue miles).
#
# Average weekday ridership is generated as
#   log(upt_avg) = route effect + vrm_elasticity * log(vrm) + noise
# so a correctly specified model should recover `vrm_elasticity`.
make_ridership_fixture <- function(routes = as.character(1:15),
                                   years = 2021:2023,
                                   vrm_elasticity = 0.5,
                                   noise_sd = 0.01,
                                   seed = 42) {
  withr::local_seed(seed)

  df <- expand.grid(
    route_id = routes,
    year = years,
    month = 1:12,
    stringsAsFactors = FALSE
  )
  df <- df[order(df$route_id, df$year, df$month), ]
  rownames(df) <- NULL

  route_effect <- stats::setNames(seq(5, by = 0.5, length.out = length(routes)), routes)
  df$vrm <- round(stats::runif(nrow(df), 5000, 15000))

  log_upt_avg <- route_effect[df$route_id] +
    vrm_elasticity * log(df$vrm) +
    stats::rnorm(nrow(df), sd = noise_sd)

  df <- count_weekdays(df)
  df$upt <- exp(log_upt_avg) * df$weekdays_in_month
  df$weekdays_in_month <- NULL

  tibble::as_tibble(df)
}

# A scenario table in the shape the tab-6 editor produces: percentages typed
# as strings, with display labels in Variable.
make_scenario_fixture <- function(low = "0%", mid = "10%", high = "20%") {
  data.frame(
    Variable = "VRM",
    Low.Estimate = low,
    Mid.Estimate = mid,
    High.Estimate = high
  )
}

# app_server() checks the Census API and downloads its dataset catalog at the
# start of every session. Mock both so server tests run offline and fast.
local_offline_app_startup <- function(env = parent.frame()) {
  testthat::local_mocked_bindings(
    census_api_up = function(...) TRUE,
    get_max_acs_year = function() 2023,
    .env = env
  )
}
