# Extracted from test-helpers.R:42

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
expect_identical(get_eia_region_code(counties_in_state("47")), "R30")
