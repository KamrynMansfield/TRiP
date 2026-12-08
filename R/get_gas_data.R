#' Get monthly U.S. retail gasoline prices from the EIA API
#'
#' See [EIA Open Data](https://www.eia.gov/opendata/) page for more info.
#'
#' @param start_month integer, 1-12
#' @param start_year integer, e.g. 2020
#' @param end_month integer, 1-12
#' @param end_year integer, e.g. 2024
#' @param api_key character, your EIA API key
#' @param region EIA duoarea code, e.g. "NUS" (U.S. avg) or "R10"-"R50" (PADDs),
#'   Defaults to U.S. average.
#' @param product EIA product code: "EPMR" = regular grade, "EPMM" = midgrade,
#'   "EPMP" = premium, "EPM0" = all grades. Defaults to all_grades.
#' @param timeout_sec The number of seconds to wait for the EIA API.
#'
#' @return tibble with columns: gas_price, month, year. The function stops
#'   with an error if the EIA API cannot be reached, refuses the request, or
#'   returns no data. The caller logs the error.
get_gas_data <- function(start_month,
                         start_year,
                         end_month,
                         end_year,
                         api_key,
                         region = "NUS",
                         product = "EPM0",
                         timeout_sec = 30) {

  # EIA expects YYYY-MM formatted start/end dates
  start_date <- sprintf("%04d-%02d", start_year, start_month)
  end_date   <- sprintf("%04d-%02d", end_year, end_month)

  base_url <- "https://api.eia.gov/v2/petroleum/pri/gnd/data/"

  query_params <- list(
    api_key              = api_key,
    frequency            = "monthly",
    "data[0]"            = "value",
    "facets[duoarea][]"  = region,
    "facets[product][]"  = product,
    start                = start_date,
    end                  = end_date,
    "sort[0][column]"    = "period",
    "sort[0][direction]" = "asc",
    offset               = 0,
    length               = 5000
  )

  # A slow EIA API must not hold the request open without limit.
  resp <- GET(base_url, query = query_params, timeout(timeout_sec))
  httr::stop_for_status(resp, task = "retrieve data from EIA API")

  parsed <- jsonlite::fromJSON(
    httr::content(resp, as = "text", encoding = "UTF-8"),
    simplifyVector = TRUE
  )

  df <- parsed$response$data

  if (is.null(df) || NROW(df) == 0) {
    stop("No data returned from EIA API for region ", region, ", ",
         start_date, " to ", end_date, ".", call. = FALSE)
  }

  out <- tibble::tibble(
    gas_price = as.numeric(df$value),
    month     = as.numeric(substr(df$period, 6, 7)),
    year      = as.numeric(substr(df$period, 1, 4))
  )

  out <- out[order(out$year, out$month), ]
  tibble::as_tibble(out)
}
