# The version floors in DESCRIPTION must agree with what the dependencies and
# the test suite need.

test_that("DESCRIPTION asks for the R version that tidycensus 2.0.0 needs", {
  desc <- utils::packageDescription("TRiP")

  expect_match(desc$Depends, "R (>= 4.1)", fixed = TRUE)
})

test_that("DESCRIPTION asks for a testthat that can mock a new S3 method", {
  # local_mocked_s3_method() can register a method that does not exist only
  # from testthat 3.3.2. test-model.R does this for coef().
  desc <- utils::packageDescription("TRiP")

  expect_match(desc$Suggests, "testthat (>= 3.3.2)", fixed = TRUE)
})

test_that("there is no Connect Cloud manifest to go out of date", {
  # The app is deployed from the Dockerfile, which pins the R version.
  expect_false(file.exists(test_path("..", "..", "manifest.json")))
})
