# Tests for error handling: each caught error goes to the server log with
# context, and the user sees the cause when it helps them.

# --- log_error() ----------------------------------------------------------------

test_that("log_error() writes one line with the step, the session and the cause", {
  session <- list(token = "abcdef1234567890")

  expect_message(
    log_error("gtfs_upload", simpleError("shapes.txt is missing"), session, routes = 12),
    "^\\[TRiP\\] ERROR step=gtfs_upload session=abcdef12 routes=12: shapes.txt is missing\\n$"
  )
})

test_that("log_error() accepts plain text and works without a session", {
  expect_message(
    log_error("startup", "Census API is down"),
    "[TRiP] ERROR step=startup session=-: Census API is down",
    fixed = TRUE
  )
})

test_that("log_error() keeps a multi-line cause on one log line", {
  expect_message(
    log_error("acs", simpleError("first line\nsecond line")),
    "first line second line",
    fixed = TRUE
  )
})

test_that("redact_secrets() removes API keys from text", {
  withr::local_envvar(CENSUS_API_KEY = "census-secret-1", EIA_API_KEY = "eia-secret-2")

  expect_identical(
    redact_secrets("GET https://api.census.gov/data?get=NAME&key=user-typed-key&for=us:1 failed"),
    "GET https://api.census.gov/data?get=NAME&key=[redacted]&for=us:1 failed"
  )
  expect_identical(
    redact_secrets("https://api.eia.gov/v2/?api_key=eia-secret-2"),
    "https://api.eia.gov/v2/?api_key=[redacted]"
  )
  expect_identical(redact_secrets("bad key census-secret-1 used"), "bad key [redacted] used")
})

test_that("log_error() redacts API keys", {
  withr::local_envvar(CENSUS_API_KEY = "census-secret-1")

  expect_message(
    log_error("acs", simpleError("request with key=census-secret-1 failed")),
    "request with key=[redacted] failed",
    fixed = TRUE
  )
})

# --- Census helpers -------------------------------------------------------------

test_that("get_tract_geometry() reports the year and the cause of a failed download", {
  local_mocked_bindings(tracts = function(..., year) {
    if (year == 2023) stop("TIGER server is down")
    route_fixture_tracts(year)
  })

  expect_message(
    expect_error(
      get_tract_geometry("47", "037", 2022:2023),
      "2023.*TIGER server is down"
    ),
    "ERROR step=tracts .*year=2023: TIGER server is down"
  )
})

test_that("get_tract_geometry() reports a year that comes back empty", {
  local_mocked_bindings(tracts = function(..., year) route_fixture_tracts(year)[0, ])

  expect_error(
    suppressMessages(get_tract_geometry("47", "037", 2023)),
    "2023.*no census tracts"
  )
})

test_that("pull_acs_data() logs each failed year and keeps the causes", {
  local_mocked_bindings(get_acs = function(..., year) {
    if (year == 2023) stop("Invalid Key")
    data.frame(GEOID = "47037000100", estimate = 1)
  })

  expect_message(
    result <- pull_acs_data(county_fixture, years = 2022:2023, key = "k"),
    "ERROR step=acs .*year=2023: Invalid Key"
  )

  expect_identical(result$errors, 2023L)
  expect_identical(attr(result, "error_messages"), c("2023" = "Invalid Key"))
})

test_that("prepare_census_data() names the step that failed", {
  local_mocked_bindings(
    get_tract_geometry = function(...) stop("Census tract download failed for 2023: timeout")
  )

  err <- expect_error(
    prepare_census_data(route_fixture(), county_fixture, 2022:2023, "2022-1", "2023-12", "k"),
    class = "trip_step_error"
  )
  expect_identical(err$step, "tracts")
  expect_match(conditionMessage(err), "timeout")
})

test_that("prepare_census_data() fails at the ACS step when a year does not download", {
  local_mocked_bindings(
    get_tract_geometry = function(...) tract_fixture(),
    get_acs = function(...) stop("Invalid Key")
  )

  err <- expect_error(
    suppressMessages(suppressWarnings(
      prepare_census_data(route_fixture(), county_fixture, 2023, "2023-1", "2023-12", "k")
    )),
    class = "trip_step_error"
  )
  expect_identical(err$step, "acs")
  expect_match(conditionMessage(err), "2023: Invalid Key")
})

# --- Gas prices -----------------------------------------------------------------

fake_response <- function(status, body = "{}") {
  structure(
    list(
      url = "https://api.eia.gov/v2/petroleum/pri/gnd/data/?api_key=eia-key",
      status_code = status,
      headers = list(`content-type` = "application/json"),
      content = charToRaw(body)
    ),
    class = "response"
  )
}

test_that("get_gas_data() stops when the EIA API refuses the request", {
  local_mocked_bindings(GET = function(...) fake_response(403L))

  expect_error(get_gas_data(1, 2022, 12, 2023, "eia-key"), "HTTP 403")
})

test_that("get_gas_data() stops when the EIA API cannot be reached", {
  local_mocked_bindings(GET = function(...) stop("Could not resolve host: api.eia.gov"))

  expect_error(get_gas_data(1, 2022, 12, 2023, "eia-key"), "Could not resolve host")
})

test_that("get_gas_data() stops when the EIA API returns no data", {
  local_mocked_bindings(GET = function(...) fake_response(200L, '{"response": {"data": []}}'))

  expect_error(get_gas_data(1, 2022, 12, 2023, "eia-key", region = "R10"), "No data returned.*R10")
})

test_that("get_gas_data() returns the monthly prices in date order", {
  body <- '{"response": {"data": [
    {"period": "2022-02", "value": "3.61"},
    {"period": "2022-01", "value": "3.41"}
  ]}}'
  local_mocked_bindings(GET = function(...) fake_response(200L, body))

  result <- get_gas_data(1, 2022, 2, 2022, "eia-key")

  expect_identical(result$month, c(1, 2))
  expect_identical(result$gas_price, c(3.41, 3.61))
})

# --- The route map --------------------------------------------------------------

test_that("make_route_leaflet() draws NAD83 counties without a datum warning", {
  counties <- sf::st_transform(tract_fixture(), sf::st_crs(us_counties))

  expect_no_warning(make_route_leaflet(route_fixture(), counties))
})

# --- The app --------------------------------------------------------------------

test_that("a GTFS zip with a missing file tells the user which file", {
  tables <- gtfs_fixture_tables()
  tables$shapes <- NULL
  zip_path <- write_gtfs_zip(tables)
  local_offline_app_startup()
  modals <- local_capture_modals()

  shiny::testServer(app_server, {
    expect_message(
      session$setInputs(upload_routes = upload_value(zip_path)),
      "ERROR step=gtfs_upload .*missing required file\\(s\\): shapes.txt"
    )

    expect_length(modals$shown, 1)
    expect_match(modals$shown, "Unable to process file")
    expect_match(modals$shown, "GTFS feed is missing required file(s): shapes.txt", fixed = TRUE)
  })
})

test_that("a failed gas price download is logged and the model goes on without it", {
  withr::local_envvar(EIA_API_KEY = "eia-key", CENSUS_API_KEY = "census-key")
  csv_path <- write_ridership_csv(routes = c("1", "2"))
  zip_path <- write_gtfs_zip()
  local_offline_app_startup()
  local_mocked_bindings(get_gas_data = function(...) stop("EIA API returned 503"))

  shiny::testServer(app_server, {
    expect_message(
      {
        session$setInputs(
          upload_data = upload_value(csv_path),
          upload_routes = upload_value(zip_path)
        )
        wait_for_tasks(session)
      },
      "ERROR step=gas_prices .*: EIA API returned 503"
    )

    expect_null(gas())
  })
})

test_that("a failed Census download shows the cause and keeps the session alive", {
  withr::local_envvar(EIA_API_KEY = "", CENSUS_API_KEY = "census-key")
  csv_path <- write_ridership_csv(routes = c("1", "2"))
  zip_path <- write_gtfs_zip()
  local_offline_app_startup()
  modals <- local_capture_modals()
  local_mocked_bindings(
    prepare_census_data = function(...) stop(step_error("acs", "ACS download failed for 2023: Invalid Key"))
  )

  shiny::testServer(app_server, {
    session$setInputs(
      upload_data = upload_value(csv_path),
      upload_routes = upload_value(zip_path)
    )

    expect_message(
      {
        session$setInputs(get_acs = 1)
        wait_for_tasks(session)
      },
      "ERROR step=acs .*: ACS download failed for 2023: Invalid Key"
    )

    expect_match(modals$shown, "Unable to retrieve census data")
    expect_match(modals$shown, "ACS download failed for 2023: Invalid Key", fixed = TRUE)
    expect_match(modals$shown, "Census API key may be invalid")
    expect_null(acs_data())
    expect_null(ok_to_run_model())
  })
})

test_that("an unexpected error in the Census step is logged and shown", {
  withr::local_envvar(EIA_API_KEY = "", CENSUS_API_KEY = "census-key")
  csv_path <- write_ridership_csv(routes = c("1", "2"))
  zip_path <- write_gtfs_zip()
  local_offline_app_startup()
  modals <- local_capture_modals()
  local_mocked_bindings(prepare_census_data = function(...) stop("subscript out of bounds"))

  shiny::testServer(app_server, {
    session$setInputs(
      upload_data = upload_value(csv_path),
      upload_routes = upload_value(zip_path)
    )

    expect_message(
      {
        session$setInputs(get_acs = 1)
        wait_for_tasks(session)
      },
      "ERROR step=census .*: subscript out of bounds"
    )

    expect_match(modals$shown, "subscript out of bounds", fixed = TRUE)
    expect_null(acs_data())
  })
})
