# fit_default_model.R -----------------------------------------------------
# The default model on tab 4. It has no Shiny code, so that app_server() can
# run it in a worker process.

#' Fit the default (stepwise) model
#'
#' Offers all the candidate variables to [create_regression_model()], which
#' removes variables until all that remain are significant at the 10% level.
#' VRM must be in the model. If the stepwise selection removed it, the function
#' fits the selected variables again together with VRM, with
#' [create_regression_model_forced()].
#'
#' @inheritParams create_regression_model
#'
#' @returns A `fixest` model.
#' @keywords internal
#' @noRd
fit_default_model <- function(data_xlsx, acs_data, gas_data, variables, fare_df) {
  mod <- create_regression_model(data_xlsx = data_xlsx,
                                 acs_data = acs_data,
                                 gas_data = gas_data,
                                 variables = variables,
                                 fare_df = fare_df)

  if (!"log_vrm" %in% names(mod$coefficients)){
    variables_used <- c(names(mod$coefficients), "log_vrm")

    # the month dummies go back to their formula form
    if (TRUE %in% grepl("month",variables_used)){
      vars <- c(variables_used[grepl("month",variables_used) == FALSE], "factor(month)")
    } else{
      vars <- variables_used
    }

    mod <- create_regression_model_forced(data_xlsx = data_xlsx,
                                          acs_data = acs_data,
                                          gas_data = gas_data,
                                          variables = vars,
                                          fare_df = fare_df)
  }

  mod
}
