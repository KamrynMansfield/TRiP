# GTFS fixtures for the get_gtfs_routes() tests. Builds a minimal but valid
# feed (two routes in downtown Nashville) and writes it to a zip, with knobs for
# the cases the importer has to handle.

gtfs_fixture_tables <- function() {
  list(
    agency = data.frame(
      agency_id = "A", agency_name = "Test Transit",
      agency_url = "https://example.com", agency_timezone = "America/Chicago"
    ),
    routes = data.frame(
      route_id = c("1", "2"), agency_id = "A",
      route_short_name = c("1", "2"), route_type = 3
    ),
    calendar = data.frame(
      service_id = "WK", monday = 1, tuesday = 1, wednesday = 1, thursday = 1,
      friday = 1, saturday = 0, sunday = 0,
      start_date = "20210101", end_date = "20251231"
    ),
    # Route 1 runs two patterns (s1a, s1b); route 2 runs one (s2), and several
    # trips share each pattern, as in real feeds.
    trips = data.frame(
      route_id = c("1", "1", "1", "2", "2"),
      service_id = "WK",
      trip_id = paste0("t", 1:5),
      trip_headsign = c("Out", "In", "Out", "Out", "In"),
      shape_id = c("s1a", "s1b", "s1a", "s2", "s2")
    ),
    stops = data.frame(
      stop_id = c("a", "b"), stop_name = c("A", "B"),
      stop_lat = c(36.16, 36.152), stop_lon = c(-86.78, -86.80)
    ),
    stop_times = data.frame(
      trip_id = paste0("t", 1:5), arrival_time = "08:00:00",
      departure_time = "08:00:00", stop_id = "a", stop_sequence = 1
    ),
    shapes = data.frame(
      shape_id = c(rep("s1a", 3), rep("s1b", 3), rep("s2", 3)),
      shape_pt_lat = c(36.160, 36.156, 36.152, 36.152, 36.156, 36.160,
                       36.165, 36.158, 36.150),
      shape_pt_lon = c(-86.780, -86.790, -86.800, -86.800, -86.795, -86.780,
                       -86.785, -86.805, -86.830),
      shape_pt_sequence = c(1:3, 1:3, 1:3)
    )
  )
}

# Writes `tables` (a named list of data frames, one per GTFS file) to a zip in
# a temporary directory that is removed when the calling test finishes.
# `extra_files` adds raw files by name, e.g. a deliberately unparseable
# stop_times.txt.
write_gtfs_zip <- function(tables = gtfs_fixture_tables(),
                           extra_files = list(),
                           env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  feed_dir <- file.path(dir, "feed")
  dir.create(feed_dir)

  for (name in names(tables)) {
    utils::write.csv(tables[[name]], file.path(feed_dir, paste0(name, ".txt")),
                     row.names = FALSE, na = "")
  }
  for (name in names(extra_files)) {
    writeLines(extra_files[[name]], file.path(feed_dir, name))
  }

  zip_path <- file.path(dir, "gtfs.zip")
  zip::zip(zip_path, list.files(feed_dir, full.names = TRUE), mode = "cherry-pick")
  zip_path
}

# Route geometries as the original importer built them: read the whole feed
# with tidytransit and union each route's shapes. Used as the reference the
# streaming importer must match.
reference_gtfs_routes <- function(zip_path) {
  gtfs <- tidytransit::read_gtfs(zip_path)
  route_list <- dplyr::distinct(gtfs$trips[, c("route_id", "shape_id")])
  tidytransit::shapes_as_sf(gtfs$shapes) |>
    dplyr::inner_join(route_list, by = "shape_id") |>
    dplyr::group_by(route_id) |>
    dplyr::summarise(do_union = TRUE)
}

# Peak R heap usage, in MB, while evaluating `expr`.
peak_heap_mb <- function(expr) {
  gc(reset = TRUE, full = TRUE)
  force(expr)
  sum(gc(full = TRUE)[, "max used"] * c(56, 8)) / 2^20
}
