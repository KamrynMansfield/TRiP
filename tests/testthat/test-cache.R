# Tests for the Census cache. ACS tables and tract boundaries for a given
# county and year do not change, so a second run must not ask the Census
# servers for them again.

acs_fixture_row <- function() data.frame(GEOID = "47037000100", estimate = 1)

# --- pull_acs_data() ------------------------------------------------------------

test_that("pull_acs_data() asks the Census API one time for the same counties and year", {
  local_census_cache()
  calls <- 0
  local_mocked_bindings(get_acs = function(...) {
    calls <<- calls + 1
    acs_fixture_row()
  })

  first <- pull_acs_data(county_fixture, years = 2022:2023, key = "k")
  second <- pull_acs_data(county_fixture, years = 2022:2023, key = "k")

  expect_identical(calls, 2)
  expect_identical(second, first)
})

test_that("the ACS cache is shared between API keys", {
  local_census_cache()
  calls <- 0
  local_mocked_bindings(get_acs = function(...) {
    calls <<- calls + 1
    acs_fixture_row()
  })

  pull_acs_data(county_fixture, years = 2023, key = "key-of-user-a")
  pull_acs_data(county_fixture, years = 2023, key = "key-of-user-b")

  expect_identical(calls, 1)
})

test_that("the ACS cache does not depend on the order of the counties", {
  local_census_cache()
  calls <- 0
  local_mocked_bindings(get_acs = function(...) {
    calls <<- calls + 1
    acs_fixture_row()
  })

  pull_acs_data(county_fixture, years = 2023)
  pull_acs_data(county_fixture[2:1, ], years = 2023)

  expect_identical(calls, 1)
})

test_that("a different year or county is a different cache entry", {
  local_census_cache()
  seen <- list()
  local_mocked_bindings(get_acs = function(..., year, county) {
    seen[[length(seen) + 1]] <<- list(year = year, county = county)
    acs_fixture_row()
  })

  pull_acs_data(county_fixture, years = 2023)
  pull_acs_data(county_fixture, years = 2022)
  pull_acs_data(county_fixture[1, ], years = 2023)

  expect_length(seen, 3)
})

test_that("a failed ACS download is not cached", {
  local_census_cache()
  attempts <- 0
  local_mocked_bindings(get_acs = function(...) {
    attempts <<- attempts + 1
    if (attempts == 1) stop("API error")
    acs_fixture_row()
  })

  suppressMessages(failed <- pull_acs_data(county_fixture, years = 2023))
  retried <- pull_acs_data(county_fixture, years = 2023)

  expect_identical(failed$errors, 2023)
  expect_null(retried$errors)
  expect_identical(retried[["2023"]], acs_fixture_row())
})

test_that("the cache can be turned off", {
  withr::local_options(TRiP.census_cache = FALSE)
  calls <- 0
  local_mocked_bindings(get_acs = function(...) {
    calls <<- calls + 1
    acs_fixture_row()
  })

  pull_acs_data(county_fixture, years = 2023)
  pull_acs_data(county_fixture, years = 2023)

  expect_identical(calls, 2)
})

# --- get_tract_geometry() -------------------------------------------------------

test_that("get_tract_geometry() downloads the tracts for a year one time", {
  local_census_cache()
  calls <- 0
  local_mocked_bindings(tracts = function(..., year) {
    calls <<- calls + 1
    route_fixture_tracts(year)
  })

  first <- get_tract_geometry("47", "037", 2022:2023)
  second <- get_tract_geometry("47", "037", 2022:2023)

  expect_identical(calls, 2)
  expect_identical(second, first)
  expect_identical(first$year, c(2022L, 2023L))
})

test_that("an empty tract result is not cached", {
  local_census_cache()
  calls <- 0
  local_mocked_bindings(tracts = function(..., year) {
    calls <<- calls + 1
    tracts <- route_fixture_tracts(year)
    if (calls == 1) tracts[0, ] else tracts
  })

  expect_error(suppressMessages(get_tract_geometry("47", "037", 2023)), "no census tracts")
  expect_gt(nrow(get_tract_geometry("47", "037", 2023)), 0)
})

test_that("get_tract_geometry() turns on the tigris download cache for its calls only", {
  withr::local_options(tigris_use_cache = NULL)
  seen <- NULL
  local_mocked_bindings(tracts = function(..., year) {
    seen <<- getOption("tigris_use_cache")
    route_fixture_tracts(year)
  })

  get_tract_geometry("47", "037", 2023)

  expect_true(seen)
  expect_null(getOption("tigris_use_cache"))
})

# --- The pipeline ---------------------------------------------------------------

test_that("a second Census run for the same agency makes no Census request", {
  local_census_cache()
  requests <- 0
  local_mocked_bindings(
    tracts = function(..., year) {
      requests <<- requests + 1
      route_fixture_tracts(year)
    },
    get_acs = function(..., year) {
      requests <<- requests + 1
      acs_long_fixture()
    }
  )
  run <- function() {
    suppressWarnings(suppressMessages(prepare_census_data(
      route_fixture(), county_fixture[1, ], 2022:2023, "2022-1", "2023-12", "k"
    )))
  }

  first <- run()
  expect_identical(requests, 4)

  second <- run()
  expect_identical(requests, 4)
  expect_identical(second, first)
})

# --- Where the cache is -----------------------------------------------------------

test_that("census_cache() keeps its files in TRIP_CACHE_DIR", {
  dir <- withr::local_tempdir()
  withr::local_envvar(TRIP_CACHE_DIR = dir)
  withr::local_options(TRiP.census_cache = NULL)
  reset_census_cache()
  withr::defer(reset_census_cache())

  census_cache()$set("abc", 1)

  expect_true(dir.exists(file.path(dir, "census")))
  expect_length(list.files(file.path(dir, "census")), 1)
})

test_that("the disk cache outlives the R process that wrote it", {
  dir <- withr::local_tempdir()
  withr::local_envvar(TRIP_CACHE_DIR = dir)
  withr::local_options(TRiP.census_cache = NULL)
  withr::defer(reset_census_cache())

  reset_census_cache()
  census_cache()$set("abc", "value from an earlier process")

  # a new process starts with no cache object and opens the same directory
  reset_census_cache()
  expect_identical(census_cache()$get("abc"), "value from an earlier process")
})

test_that("the tigris download cache goes below TRIP_CACHE_DIR", {
  dir <- withr::local_tempdir()
  withr::local_envvar(TRIP_CACHE_DIR = dir, TIGRIS_CACHE_DIR = NA)

  expect_identical(tigris_cache_dir(), file.path(dir, "tigris"))
})

test_that("an operator's TIGRIS_CACHE_DIR is kept", {
  withr::local_envvar(TRIP_CACHE_DIR = "/somewhere", TIGRIS_CACHE_DIR = "/operator/choice")

  expect_identical(tigris_cache_dir(), "/operator/choice")
})

# --- Session start-up -------------------------------------------------------------

test_that("the newest ACS year is looked up one time, not for each session", {
  local_census_cache()
  reset_status_cache()
  withr::defer(reset_status_cache())
  lookups <- 0
  local_mocked_bindings(get_max_acs_year = function() {
    lookups <<- lookups + 1
    2023
  })

  expect_identical(latest_acs_year(), 2023)
  expect_identical(latest_acs_year(), 2023)
  expect_identical(lookups, 1)
})

test_that("a failed lookup of the newest ACS year is not remembered", {
  local_census_cache()
  reset_status_cache()
  withr::defer(reset_status_cache())
  lookups <- 0
  local_mocked_bindings(get_max_acs_year = function() {
    lookups <<- lookups + 1
    if (lookups == 1) stop("census.gov is down")
    2023
  })

  expect_error(latest_acs_year(), "census.gov is down")
  expect_identical(latest_acs_year(), 2023)
})
