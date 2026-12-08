# forecast_saved_scenarios.R ----------------------------------------------
# The forecast run behind the "Forecast Ridership" button. It has no Shiny
# code, so that app_server() can run it in a worker process.

#' Forecast all the routes that have saved scenarios
#'
#' Routes that share identical Low/Mid/High assumptions are grouped and
#' forecast together (one call to [forecast_ridership()] per distinct
#' assumption set rather than one per route). The results are filtered back
#' down to the routes in each group and stacked, and the system-wide totals are
#' added as the route `"all_routes"`.
#'
#' @inheritParams forecast_ridership
#' @param saved_scenarios The saved scenario table from tab 6: one row for
#'   each route and variable, with the columns `Route`, `Variable`,
#'   `Low.Estimate`, `Mid.Estimate` and `High.Estimate`.
#'
#' @returns The forecast data frame, in the shape [forecast_ridership()]
#'   returns.
#' @keywords internal
#' @noRd
forecast_saved_scenarios <- function(coefs, data_xlsx, acs_data, gas_data,
                                     saved_scenarios, five_year = FALSE) {

  # Collapse each route's assumptions into a single string per scenario, then
  # assign a shared group ID to routes whose strings all match.
  grouped_routes <- saved_scenarios |>
    group_by(Route) |>
    summarize(low = paste(Low.Estimate, collapse = ", "),
              mid = paste(Mid.Estimate, collapse = ", "),
              high = paste(High.Estimate, collapse = ", ")) |>
    ungroup() |>
    group_by(low, mid, high) |>
    mutate(route_group_id = cur_group_id()) |>
    ungroup() |>
    select(Route, route_group_id)

  grouped_predictions <- saved_scenarios |>
    left_join(grouped_routes, by = join_by(Route))

  forecast_dfs <- list()
  for (group_id in unique(grouped_predictions$route_group_id)){
    filtered_grouped_predictions <- grouped_predictions |>
      filter(route_group_id == group_id)

    one_route_in_group <- filtered_grouped_predictions$Route[[1]]

    scenario_df <- grouped_predictions |>
      filter(Route == one_route_in_group)

    df_unfiltered <- forecast_ridership(coefs = coefs,
                                        data_xlsx = data_xlsx,
                                        acs_data = acs_data,
                                        gas_data = gas_data,
                                        scenario_inputs_df = scenario_df,
                                        start_year = NULL,
                                        start_month = NULL,
                                        five_year = five_year)

    df <- df_unfiltered |>
      filter(route_id %in% unique(filtered_grouped_predictions$Route))

    forecast_dfs[[as.character(group_id)]] <- df
  }

  final_df <- bind_rows(forecast_dfs)

  # system-wide totals, recomputed after the per-group forecasts are stacked
  df_all_routes <- final_df |>
    summarize(route_id = "all_routes",
              avg_daily_upt = sum(avg_daily_upt, na.rm = T),
              tot_weekday_upt = sum(tot_weekday_upt, na.rm = T),
              .by = c(year, month, scenario)) |>
    mutate(date = ym(paste(year, month,sep = "/")))

  bind_rows(final_df, df_all_routes)
}
