# count_weekdays() relies on English weekday names from weekdays(), and the
# fixtures in helper-fixtures.R and test-model.R call it outside any
# test_that() block, so pin LC_TIME for the whole run.
withr::local_locale(c(LC_TIME = "C"), .local_envir = testthat::teardown_env())

# No Census cache by default, so that one test cannot answer the request of
# another. Tests of the cache turn it on with local_census_cache().
options(TRiP.census_cache = FALSE)

# Cache files (the tigris download folder, for example) go to a directory that
# is deleted after the run, not to the cache directory of the user.
withr::local_envvar(
  TRIP_CACHE_DIR = withr::local_tempdir(.local_envir = testthat::teardown_env()),
  .local_envir = testthat::teardown_env()
)
