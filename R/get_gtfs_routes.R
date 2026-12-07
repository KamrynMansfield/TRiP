# get_gtfs_routes.R -------------------------------------------------------
# Step 1 of the geography pipeline. Turns the agency's uploaded GTFS zip into
# one line geometry per route, which everything downstream (county lookup,
# tract buffer overlay, leaflet map) depends on.

#' Get transit route geometry
#'
#' Reads a GTFS feed and collapses it into a single line feature per route.
#' GTFS stores geometry in `shapes.txt` keyed by `shape_id`, and a route
#' typically has many shape IDs (one per pattern and direction), so this
#' function joins shapes to routes through `trips.txt` and then unions all the
#' shapes belonging to each route.
#'
#' Only `trips.txt` and `shapes.txt` are extracted from the zip, and both are
#' streamed `chunk_size` rows at a time keeping just the columns needed, so
#' memory stays bounded however large the feed is. In particular the
#' (typically largest) `stop_times.txt` is never read. Shapes that no trip
#' uses, and trips without a shape, are ignored.
#'
#' @param gtfs_zip_file Path to the agency's GTFS zip file. The GTFS files may
#'   sit at the top level of the zip or inside a single folder.
#' @param chunk_size Number of rows of `trips.txt` and `shapes.txt` to read at
#'   a time.
#'
#' @returns An `sf` data frame with one row per route, containing a `route_id`
#'   column and the unioned line geometry for that route, in EPSG:4326.
#'   The `route_id` values must match the `route_id` values in the uploaded
#'   ridership spreadsheet; `app_server()` checks this and blocks the user if
#'   they disagree.
#' @export
#'
#' @examples
#' \dontrun{
#' route_geom <- get_gtfs_routes("knoxville_gtfs.zip")
#' }
get_gtfs_routes <- function(gtfs_zip_file, chunk_size = 100000){
  # extract only the two files we need into a scratch directory
  exdir <- tempfile("gtfs_")
  on.exit(unlink(exdir, recursive = TRUE), add = TRUE)
  paths <- extract_gtfs_files(gtfs_zip_file, c("trips.txt", "shapes.txt"), exdir)

  # get route and shape id combinations
  # trips.txt is the only table linking a route to the shapes it uses. Real
  # feeds have many trips per pattern, so de-duplicate as each chunk arrives.
  route_list <- NULL
  readr::read_csv_chunked(
    paths[["trips.txt"]],
    readr::SideEffectChunkCallback$new(function(chunk, pos) {
      chunk <- chunk[!is.na(chunk$shape_id), c("route_id", "shape_id")]
      route_list <<- distinct(rbind(route_list, chunk))
    }),
    chunk_size = chunk_size,
    col_types = readr::cols_only(route_id = "c", shape_id = "c"),
    progress = FALSE
  )

  # keep only the points of shapes some trip actually uses
  used_shapes <- unique(route_list$shape_id)
  shape_points <- readr::read_csv_chunked(
    paths[["shapes.txt"]],
    readr::DataFrameCallback$new(function(chunk, pos) {
      chunk[chunk$shape_id %in% used_shapes, ]
    }),
    chunk_size = chunk_size,
    col_types = readr::cols_only(
      shape_id = "c", shape_pt_lat = "d", shape_pt_lon = "d", shape_pt_sequence = "d"
    ),
    progress = FALSE
  )

  # convert to sf lines with route id
  # shapes_as_sf() orders each shape's points by shape_pt_sequence and turns
  # them into LINESTRINGs (EPSG:4326)
  shapes_routes <- shapes_as_sf(shape_points) %>%
    inner_join(route_list, by = "shape_id", relationship = "many-to-many")

  # group shapes by route id and combine shapes
  # do_union = TRUE merges the many patterns of a route into one MULTILINESTRING
  comb_shapes_routes <- shapes_routes %>%
    group_by(route_id) %>%
    summarise(do_union = TRUE)

  return(comb_shapes_routes)
}

# Extracts the named GTFS files from a zip into `exdir` and returns their paths,
# named by file. Feeds are sometimes zipped inside a folder, so files are
# matched by base name wherever they sit in the archive.
extract_gtfs_files <- function(zip_path, files, exdir) {
  members <- utils::unzip(zip_path, list = TRUE)$Name
  matched <- members[basename(members) %in% files]

  missing <- setdiff(files, basename(matched))
  if (length(missing) > 0) {
    stop("GTFS feed is missing required file(s): ", paste(missing, collapse = ", "),
         call. = FALSE)
  }

  utils::unzip(zip_path, files = matched, exdir = exdir, junkpaths = TRUE)
  stats::setNames(file.path(exdir, files), files)
}

# route_geom <- get_gtfs_routes("../data/Nashville/GTFS/2024-12-16.zip")

# gtfs_zip_file <- "../data/MARTA Data/marta_gtfs_12-14-2021.zip"
#
# route_geom <- comb_shapes_routes |>
#   filter(route_id %in% bus_routes)
