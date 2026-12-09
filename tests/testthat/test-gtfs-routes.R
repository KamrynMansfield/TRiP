# Tests for get_gtfs_routes(), which turns an uploaded GTFS zip into one
# geometry per route. Only trips.txt and shapes.txt are needed for that, and
# both are streamed in chunks so memory stays bounded on large feeds.

expect_same_routes <- function(actual, expected) {
  expect_s3_class(actual, "sf")
  expect_identical(actual$route_id, expected$route_id)
  expect_true(all(sf::st_equals(actual, expected, sparse = FALSE) |> diag()))
}

# --- Output ---------------------------------------------------------------------

test_that("get_gtfs_routes() returns one unioned geometry per route", {
  zip_path <- write_gtfs_zip()

  routes <- get_gtfs_routes(zip_path)

  expect_identical(routes$route_id, c("1", "2"))
  expect_identical(sf::st_crs(routes), sf::st_crs(4326))
  expect_same_routes(routes, reference_gtfs_routes(zip_path))
})

test_that("get_gtfs_routes() joins out-of-order shape points in sequence order", {
  tables <- gtfs_fixture_tables()
  # Out-of-order points must still be joined in shape_pt_sequence order
  tables$shapes <- tables$shapes[c(3, 1, 2, 6, 5, 4, 9, 7, 8), ]
  zip_path <- write_gtfs_zip(tables)

  expect_same_routes(get_gtfs_routes(zip_path), reference_gtfs_routes(zip_path))
})

test_that("get_gtfs_routes() ignores shapes that no trip uses", {
  tables <- gtfs_fixture_tables()
  tables$shapes <- rbind(tables$shapes, data.frame(
    shape_id = "unused", shape_pt_lat = c(40, 41), shape_pt_lon = c(-80, -81),
    shape_pt_sequence = 1:2
  ))

  routes <- get_gtfs_routes(write_gtfs_zip(tables))

  expect_identical(routes$route_id, c("1", "2"))
  expect_false(anyNA(routes$route_id))
})

test_that("get_gtfs_routes() skips trips without a shape", {
  tables <- gtfs_fixture_tables()
  tables$trips <- rbind(tables$trips, data.frame(
    route_id = "3", service_id = "WK", trip_id = "t6",
    trip_headsign = "Out", shape_id = NA
  ))

  routes <- get_gtfs_routes(write_gtfs_zip(tables))

  expect_identical(routes$route_id, c("1", "2"))
})

test_that("get_gtfs_routes() handles feeds zipped inside a folder", {
  tables <- gtfs_fixture_tables()
  dir <- withr::local_tempdir()
  feed_dir <- file.path(dir, "google_transit")
  dir.create(feed_dir)
  for (name in names(tables)) {
    utils::write.csv(tables[[name]], file.path(feed_dir, paste0(name, ".txt")),
                     row.names = FALSE)
  }
  zip_path <- file.path(dir, "nested.zip")
  withr::with_dir(dir, utils::zip(zip_path, "google_transit", flags = "-rq"))

  expect_identical(get_gtfs_routes(zip_path)$route_id, c("1", "2"))
})

test_that("get_gtfs_routes() errors clearly when shapes.txt is missing", {
  tables <- gtfs_fixture_tables()
  tables$shapes <- NULL

  expect_error(get_gtfs_routes(write_gtfs_zip(tables)), "shapes.txt")
})

# --- Streaming ------------------------------------------------------------------

test_that("get_gtfs_routes() gives the same result however the files are chunked", {
  tables <- gtfs_fixture_tables()
  # Interleave shapes so each shape's points straddle chunk boundaries
  tables$shapes <- tables$shapes[c(1, 4, 7, 2, 5, 8, 3, 6, 9), ]
  zip_path <- write_gtfs_zip(tables)

  expected <- get_gtfs_routes(zip_path)

  for (chunk_size in c(1, 2, 4)) {
    expect_same_routes(get_gtfs_routes(zip_path, chunk_size = chunk_size), expected)
  }
})

test_that("get_gtfs_routes() never reads stop_times.txt", {
  tables <- gtfs_fixture_tables()
  tables$stop_times <- NULL
  # A stop_times.txt that any parser would choke on
  zip_path <- write_gtfs_zip(tables, extra_files = list(
    "stop_times.txt" = c("trip_id,arrival_time", "\"unterminated, quote", "\x01\x02")
  ))

  # Parsing the file would at least warn; not touching it is silent
  expect_no_warning(routes <- get_gtfs_routes(zip_path))
  expect_identical(routes$route_id, c("1", "2"))
})

test_that("get_gtfs_routes() memory does not grow with stop_times.txt", {
  small <- gtfs_fixture_tables()
  large <- small
  # ~200k stop_times rows (~8 MB of CSV) the importer has no use for
  n <- 200000
  large$stop_times <- data.frame(
    trip_id = rep(paste0("t", 1:5), length.out = n),
    arrival_time = "08:00:00", departure_time = "08:00:00",
    stop_id = rep(c("a", "b"), length.out = n), stop_sequence = seq_len(n)
  )
  small_zip <- write_gtfs_zip(small)
  large_zip <- write_gtfs_zip(large)

  small_peak <- peak_heap_mb(get_gtfs_routes(small_zip))
  large_peak <- peak_heap_mb(get_gtfs_routes(large_zip))

  # Parsing that many stop_times rows takes tens of MB; skipping them takes none
  expect_lt(large_peak - small_peak, 2)
})

# --- Upload size ----------------------------------------------------------------

test_that("run_app() raises Shiny's 5 MB upload limit so real GTFS feeds fit", {
  withr::local_options(shiny.maxRequestSize = NULL)

  withr::local_envvar(TRIP_MAX_UPLOAD_MB = NA)

  run_app()

  # 100 MB is the largest request that Cloudflare lets through on the Free and
  # Pro plans. A larger limit in the app would give the user an error page
  # from Cloudflare and not a message from the app.
  expect_identical(getOption("shiny.maxRequestSize"), 100 * 1024^2)
})

test_that("TRIP_MAX_UPLOAD_MB sets the upload limit", {
  withr::local_options(shiny.maxRequestSize = NULL)
  withr::local_envvar(TRIP_MAX_UPLOAD_MB = "200")
  run_app()
  expect_identical(getOption("shiny.maxRequestSize"), 200 * 1024^2)

  # a value that is not a number larger than 0 gives the default
  withr::local_options(shiny.maxRequestSize = NULL)
  withr::local_envvar(TRIP_MAX_UPLOAD_MB = "a lot")
  run_app()
  expect_identical(getOption("shiny.maxRequestSize"), 100 * 1024^2)
})

test_that("run_app() keeps an upload limit the deployment already set", {
  withr::local_options(shiny.maxRequestSize = 500 * 1024^2)

  run_app()

  expect_identical(getOption("shiny.maxRequestSize"), 500 * 1024^2)
})
