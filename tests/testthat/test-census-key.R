# Tests for Census API key handling: the shared server-side key read from
# CENSUS_API_KEY, the per-user fallback, and passing the key explicitly to
# tidycensus rather than setting a process-wide environment variable.

# --- Server key detection -----------------------------------------------------

test_that("a server CENSUS_API_KEY marks the key as valid without user input", {
  withr::local_envvar(CENSUS_API_KEY = "server-key-123")

  local_offline_app_startup()

  shiny::testServer(app_server, {
    expect_true(has_server_census_key)
    expect_identical(key_rv(), "server-key-123")
    expect_true(api_is_valid())
  })
})

test_that("surrounding whitespace in CENSUS_API_KEY is trimmed", {
  withr::local_envvar(CENSUS_API_KEY = "  server-key-123\n")

  local_offline_app_startup()

  shiny::testServer(app_server, {
    expect_identical(key_rv(), "server-key-123")
  })
})

test_that("without CENSUS_API_KEY the app waits for a user-supplied key", {
  withr::local_envvar(CENSUS_API_KEY = NA)

  local_offline_app_startup()

  shiny::testServer(app_server, {
    expect_false(has_server_census_key)
    expect_null(key_rv())
    expect_null(api_is_valid())
  })
})

test_that("a blank CENSUS_API_KEY is treated as unset", {
  withr::local_envvar(CENSUS_API_KEY = "   ")

  local_offline_app_startup()

  shiny::testServer(app_server, {
    expect_false(has_server_census_key)
    expect_null(api_is_valid())
  })
})

# --- Per-user fallback --------------------------------------------------------

test_that("a user key that passes validation is accepted and passed explicitly", {
  withr::local_envvar(CENSUS_API_KEY = NA)
  seen_key <- NULL
  local_mocked_bindings(
    get_acs = function(..., key = NULL) {
      seen_key <<- key
      data.frame(GEOID = "47", estimate = 1)
    },
    .package = "tidycensus"
  )

  local_offline_app_startup()

  shiny::testServer(app_server, {
    session$setInputs(api_key = "  user-key  ", submit_key = 1)

    expect_identical(seen_key, "user-key")
    expect_identical(key_rv(), "user-key")
    expect_true(api_is_valid())
  })
})

test_that("a user key that fails validation is rejected", {
  withr::local_envvar(CENSUS_API_KEY = NA)
  local_mocked_bindings(
    get_acs = function(...) stop("invalid key"),
    .package = "tidycensus"
  )

  local_offline_app_startup()

  shiny::testServer(app_server, {
    session$setInputs(api_key = "bad-key", submit_key = 1)

    expect_null(key_rv())
    expect_false(api_is_valid())
  })
})

test_that("validating a user key does not change the process-wide env var", {
  withr::local_envvar(CENSUS_API_KEY = NA)
  local_mocked_bindings(
    get_acs = function(...) data.frame(GEOID = "47", estimate = 1),
    .package = "tidycensus"
  )

  local_offline_app_startup()

  shiny::testServer(app_server, {
    session$setInputs(api_key = "user-key", submit_key = 1)
  })

  expect_identical(Sys.getenv("CENSUS_API_KEY"), "")
})

# --- pull_acs_data() ----------------------------------------------------------

county_fixture <- data.frame(STATEFP = "47", COUNTYFP = c("037", "187"))

test_that("pull_acs_data() passes the key to get_acs() for every year", {
  calls <- list()
  local_mocked_bindings(get_acs = function(...) {
    calls[[length(calls) + 1]] <<- list(...)
    data.frame(GEOID = "47037000100", estimate = 1)
  })

  result <- pull_acs_data(county_fixture, years = 2022:2023, key = "explicit-key")

  expect_length(calls, 2)
  expect_identical(vapply(calls, `[[`, "", "key"), c("explicit-key", "explicit-key"))
  expect_identical(vapply(calls, `[[`, numeric(1), "year"), c(2022, 2023))
  expect_identical(calls[[1]]$state, "47")
  expect_identical(calls[[1]]$county, c("037", "187"))
  expect_named(result, c("2022", "2023"))
})

test_that("pull_acs_data() defaults to key = NULL so tidycensus uses the env var", {
  seen <- "not called"
  local_mocked_bindings(get_acs = function(..., key) {
    seen <<- key
    data.frame(GEOID = "47037000100", estimate = 1)
  })

  pull_acs_data(county_fixture, years = 2022)

  expect_null(seen)
})

test_that("pull_acs_data() records years that fail to download", {
  local_mocked_bindings(get_acs = function(..., year) {
    if (year == 2023) stop("API error")
    data.frame(GEOID = "47037000100", estimate = 1)
  })

  result <- pull_acs_data(county_fixture, years = 2022:2023, key = "k")

  expect_identical(result$errors, 2023L)
  expect_s3_class(result[["2022"]], "data.frame")
})
