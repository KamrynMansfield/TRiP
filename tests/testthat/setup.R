# count_weekdays() relies on English weekday names from weekdays(), and the
# fixtures in helper-fixtures.R and test-model.R call it outside any
# test_that() block, so pin LC_TIME for the whole run.
withr::local_locale(c(LC_TIME = "C"), .local_envir = testthat::teardown_env())
