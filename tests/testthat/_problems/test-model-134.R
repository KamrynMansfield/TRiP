# Extracted from test-model.R:134

# setup ------------------------------------------------------------------------
library(testthat)
test_env <- simulate_test_env(package = "TRiP", path = "..")
attach(test_env, warn.conflicts = FALSE)

# prequel ----------------------------------------------------------------------
quiet_model_df <- function(...) suppressWarnings(make_model_data_frame(...))
model_vars <- c("[VRM]" = "log_vrm", "[Month]" = "factor(month)", "[Year]" = "year_cent")
fit_fixture_model <- function(seed = 2, vars = model_vars) {
  suppressWarnings(
    create_regression_model(make_ridership_fixture(seed = seed), NULL, NULL, vars)
  )
}
fake_model <- function(coefs) structure(list(coefficients = coefs), class = "fake_model")
coef.fake_model <- function(object, ...) object$coefficients
registerS3method("coef", "fake_model", coef.fake_model)
coef_table_data <- function(coefs) check_coefficients(fake_model(coefs), NULL)[["_data"]]

# test -------------------------------------------------------------------------
result <- coef_table_data(c(log_vrm = -0.5))
expect_identical(result$sign_check, "error")
expect_match(result$Message, "VRM coefficient must be positive")
