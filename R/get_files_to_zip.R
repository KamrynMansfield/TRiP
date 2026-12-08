# get_files_to_zip.R ------------------------------------------------------
# Helpers behind the "Download Plots (.zip)" button on the Visualization tab.

#' Write one forecast plot per route to a directory
#'
#' Loops over the requested routes, renders the forecast plot for each one with
#' [plot_forecast()], saves it as a PNG in `dir`, and returns the file paths.
#' [write_plots_zip()] bundles the files into a single zip archive.
#'
#' @param forecast_df The forecast data frame created by
#'   [forecast_ridership()]. Must contain `route_id`, `date`, `avg_daily_upt`,
#'   and `scenario` columns.
#' @param routes A character vector of route IDs to plot. Each value must exist
#'   in `forecast_df$route_id`.
#' @param dir The directory to write the PNG files to. The caller owns this
#'   directory and deletes it.
#'
#' @returns A character vector of full file paths to the PNG files that were
#'   written.
#'
#' @keywords internal
#' @noRd
get_files_to_zip <- function(forecast_df, routes, dir){

  files_to_zip <- c() # accumulator for the file paths we create

  for (route in routes){

    # build the ggplot for this single route (average weekday UPT by default)
    plot <- plot_forecast(forecast_df, route)

    # one PNG per route, named so the route is identifiable in the zip
    filepath <- file.path(dir, paste0("plot_ridership_",route,".png"))
    ggsave(filepath, plot = plot, device = "png", width = 7, height = 5)

    files_to_zip <- c(files_to_zip, filepath)
  }

  return(files_to_zip)

}

#' Write the forecast plots for a set of routes to a zip archive
#'
#' Renders one PNG for each route into a scratch directory, zips the files
#' without their directory paths, and deletes the scratch directory. Each call
#' uses its own scratch directory, so sessions that share an R process do not
#' see the files of other sessions.
#'
#' The archive is written with the `zip` package. It does not need a `zip`
#' program on the server.
#'
#' @inheritParams get_files_to_zip
#' @param zipfile The path of the zip archive to write.
#'
#' @returns `zipfile`, invisibly.
#'
#' @examples
#' \dontrun{
#' write_plots_zip(forecast_df, c("1", "2", "all_routes"), "plots.zip")
#' }
#'
#' @keywords internal
#' @noRd
write_plots_zip <- function(forecast_df, routes, zipfile){
  plot_dir <- tempfile("plots_")
  dir.create(plot_dir)
  on.exit(unlink(plot_dir, recursive = TRUE), add = TRUE)

  files_to_zip <- get_files_to_zip(forecast_df, unique(routes), plot_dir)

  # "cherry-pick" stores each file by its base name, with no folders
  zip::zip(zipfile, files = files_to_zip, mode = "cherry-pick")

  invisible(zipfile)
}
