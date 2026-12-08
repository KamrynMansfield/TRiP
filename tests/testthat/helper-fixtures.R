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

# Writes the ridership fixture to a CSV file, as an agency uploads it on tab 2.
# The file is removed when the calling test finishes.
write_ridership_csv <- function(..., env = parent.frame()) {
  path <- withr::local_tempfile(fileext = ".csv", .local_envir = env)
  utils::write.csv(make_ridership_fixture(...), path, row.names = FALSE)
  path
}

# The value Shiny gives the server for a fileInput().
upload_value <- function(path) {
  data.frame(name = basename(path), size = file.size(path), type = "", datapath = path)
}

# Records each dialog the server shows, as HTML text, in place of sending it
# to a browser. Returns an environment; read the dialogs from `$shown`.
local_capture_modals <- function(env = parent.frame()) {
  captured <- new.env()
  captured$shown <- character(0)
  testthat::local_mocked_bindings(
    showModal = function(ui, ...) {
      captured$shown <- c(captured$shown, as.character(ui))
      invisible(NULL)
    },
    .env = env
  )
  captured
}

# One square tract around a short route in Nashville, TN.
tract_fixture <- function() {
  square <- sf::st_polygon(list(rbind(
    c(-86.80, 36.15), c(-86.76, 36.15), c(-86.76, 36.18), c(-86.80, 36.18), c(-86.80, 36.15)
  )))
  sf::st_sf(GEOID = "47037000100", year = 2023, geometry = sf::st_sfc(square, crs = 4326))
}

route_fixture <- function() {
  line <- sf::st_linestring(rbind(c(-86.79, 36.16), c(-86.77, 36.17)))
  sf::st_sf(route_id = "1", geometry = sf::st_sfc(line, crs = 4326))
}

# The tract fixture in the shape tigris::tracts() returns it, for one year.
route_fixture_tracts <- function(year) {
  tracts <- tract_fixture()
  tracts$year <- NULL
  tracts
}

# The counties that the route fixture crosses (Davidson County, TN).
county_fixture <- data.frame(STATEFP = "47", COUNTYFP = c("037", "187"))

# Turns on an empty Census cache, in memory, until the calling test finishes.
local_census_cache <- function(env = parent.frame()) {
  cache <- cachem::cache_mem()
  withr::local_options(TRiP.census_cache = cache, .local_envir = env)
  cache
}

# One tract of ACS data in the long format tidycensus::get_acs() returns with
# geometry = TRUE: one row for each of the 19 variables the app asks for.
# `scale` changes the values, so that different years can differ.
acs_long_fixture <- function(scale = 1) {
  values <- c(
    B08006_001 = 1000, B08006_017 = 100, B08006_016 = 10, B08006_002 = 700,
    B08006_008 = 100, B08006_014 = 20, B08006_015 = 50,
    S0802_C01_039 = 10, S0802_C01_040 = 8, S0802_C01_037 = 40000,
    S0802_C01_001 = 1000, S0802_C01_010 = 48, S0802_C01_093 = 40,
    DP05_0001 = 3000,
    S2301_C02_001 = 65, S2301_C03_001 = 60, S2301_C04_001 = 5,
    B08201_001 = 1200, B08201_002 = 100
  )
  tract <- tract_fixture()

  sf::st_sf(
    GEOID = tract$GEOID,
    NAME = "Census Tract 1; Davidson County; Tennessee",
    variable = names(values),
    estimate = unname(values) * scale,
    moe = 1,
    geometry = rep(sf::st_geometry(tract), length(values))
  )
}

# Runs the event loop until the background tasks of a testServer() session
# are complete and the server has reacted to their results.
wait_for_tasks <- function(session) {
  for (i in 1:50) {
    while (!later::loop_empty()) later::run_now()
    session$flushReact()
    if (later::loop_empty()) break
  }
  invisible(NULL)
}

# Replaces the worker pool with promises that the test resolves by hand, to
# look at the server while a task is still in progress. Returns an environment:
# `$calls` lists the functions that were started, and `$finish(i)` completes
# call `i` in the test process.
local_manual_workers <- function(env = parent.frame()) {
  pool <- new.env()
  pool$calls <- character(0)
  pool$resolvers <- list()
  pool$args <- list()
  pool$finish <- function(i = length(pool$resolvers)) {
    pool$resolvers[[i]](worker_call(pool$calls[[i]], pool$args[[i]]))
  }
  testthat::local_mocked_bindings(
    run_in_worker = function(fn_name, args) {
      promises::promise(function(resolve, reject) {
        i <- length(pool$calls) + 1
        pool$calls[[i]] <- fn_name
        pool$args[[i]] <- args
        pool$resolvers[[i]] <- resolve
      })
    },
    .env = env
  )
  pool
}

# Route-level monthly Census data in the shape prepare_census_data() returns.
census_result_fixture <- function(routes = c("1", "2"), years = 2020:2023) {
  grid <- expand.grid(route_id = routes, year = years, month = 1:12, stringsAsFactors = FALSE)
  data.frame(
    route_id = grid$route_id,
    date = as.Date(sprintf("%d-%02d-01", grid$year, grid$month)),
    workers_16_over = 1000 + 10 * (grid$year - 2020) + as.numeric(grid$route_id)
  )
}
