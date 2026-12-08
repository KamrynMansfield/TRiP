# Regression tests for the production-readiness cleanup: no shared global
# state, no leaked sf settings, no warnings on page load, no dead files.

test_that("app_ui() builds without warnings", {
  expect_no_warning(app_ui())
})

test_that("the legacy loaders that wrote to the global environment are gone", {
  ns <- asNamespace("TRiP")

  expect_false(exists("load_tracts", envir = ns, inherits = FALSE))
  expect_false(exists("tracts_by_state", envir = ns, inherits = FALSE))
  expect_false(exists("load_filter_acs", envir = ns, inherits = FALSE))
})

test_that("the duplicate counties file is not shipped with the package", {
  expect_identical(system.file("extdata", "us_counties.rds", package = "TRiP"), "")
  # the copy the code uses is still there
  expect_s3_class(us_counties, "sf")
})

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

test_that("create_intersecting_tract_percentages() restores the s2 setting", {
  # put the setting of this R session back one time, after the two runs
  original <- sf::sf_use_s2()
  withr::defer(suppressMessages(sf::sf_use_s2(original)))

  for (setting in c(TRUE, FALSE)) {
    suppressMessages(sf::sf_use_s2(setting))

    # sf warns that attributes are assumed constant; that is expected here
    result <- suppressWarnings(suppressMessages(
      create_intersecting_tract_percentages(tract_fixture(), route_fixture())
    ))

    expect_identical(sf::sf_use_s2(), setting)
    expect_equal(result$percent_of_buffer, 1, tolerance = 0.01)
  }
})
