# Extracted from test-helpers.R:53

# setup ------------------------------------------------------------------------
library(testthat)
test_env <- simulate_test_env(package = "TRiP", path = "..")
attach(test_env, warn.conflicts = FALSE)

# prequel ----------------------------------------------------------------------
counties_in_state <- function(statefp) {
  sf::st_sf(
    STATEFP = statefp,
    geometry = sf::st_sfc(sf::st_point(c(0, 0)), crs = 4326)
  )
}

# test -------------------------------------------------------------------------
counties <- sf::st_sf(
    STATEFP = c("47", "06"),
    geometry = sf::st_sfc(sf::st_point(c(0, 0)), sf::st_point(c(1, 1)), crs = 4326)
  )
expect_identical(get_eia_region_code(counties), "R30")
