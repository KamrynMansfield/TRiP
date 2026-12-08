# Helpers for the browser tests in test-e2e.R.

# The browser tests need Chrome. On a developer machine without it they are
# skipped. On CI a missing Chrome is a failure, so that the tests cannot stop
# running without anyone noticing.
skip_if_no_browser <- function() {
  testthat::skip_on_cran()
  testthat::skip_if_not_installed("shinytest2")
  on_ci <- isTRUE(as.logical(Sys.getenv("CI", "false")))
  if (!on_ci) {
    chrome <- tryCatch(chromote::find_chrome(), error = function(e) NULL)
    testthat::skip_if(is.null(chrome) || !nzchar(chrome), "Chrome is not installed")
  }
}

# Returns the function that shinytest2 runs in a new R process to start the
# app. The app is the real one, with real worker processes. Only the calls to
# other servers are replaced: the Census API (tidycensus), the TIGER downloads
# (tigris) and the EIA API.
#
# `census_delay` makes each fake ACS request take that number of seconds, to
# make the Census step slow.
#
# The function must be complete in itself: shinytest2 sends it to the new
# process, and it sends the fakes on to the worker processes.
e2e_app <- function(census_delay = 0) {
  app <- function() {
    library(TRiP)

    install_fakes <- function(census_delay) {
      trip <- asNamespace("TRiP")
      replace <- function(name, value, env) {
        if (bindingIsLocked(name, env)) unlockBinding(name, env)
        assign(name, value, envir = env)
      }

      # Two tracts that together cover the routes of the GTFS fixture.
      tract_polygons <- function() {
        box <- function(xmin, xmax) {
          sf::st_polygon(list(rbind(
            c(xmin, 36.10), c(xmax, 36.10), c(xmax, 36.20), c(xmin, 36.20), c(xmin, 36.10)
          )))
        }
        sf::st_sf(
          GEOID = c("47037000100", "47037000200"),
          geometry = sf::st_sfc(box(-86.90, -86.795), box(-86.795, -86.70), crs = 4326)
        )
      }

      # tigris::tracts()
      replace("tracts", function(state, county, year, ...) tract_polygons(), parent.env(trip))

      # tidycensus::get_acs(): long format, 19 variables for each tract. The
      # values change from year to year and are the same on each run.
      replace("get_acs", function(variables, year, ...) {
        Sys.sleep(census_delay)
        tracts <- tract_polygons()
        set.seed(year)
        rows <- lapply(seq_len(nrow(tracts)), function(i) {
          is_count <- grepl("^B0|^DP05|S0802_C01_001|S0802_C01_037", variables)
          base <- ifelse(is_count, 1000 + 100 * seq_along(variables), 20 + seq_along(variables))
          sf::st_sf(
            GEOID = tracts$GEOID[i],
            NAME = paste("Census Tract", i),
            variable = variables,
            estimate = round(base * (1 + 0.03 * (year - 2020) + 0.1 * i) *
                               stats::runif(length(variables), 0.9, 1.1), 1),
            moe = 1,
            geometry = rep(sf::st_geometry(tracts)[i], length(variables))
          )
        })
        do.call(rbind, rows)
      }, parent.env(trip))

      # httr::GET(), which get_gas_data() uses for the EIA API
      replace("GET", function(url, ...) {
        periods <- format(seq(as.Date("2019-01-01"), as.Date("2026-12-01"), by = "month"), "%Y-%m")
        prices <- round(3 + 0.5 * sin(seq_along(periods) / 3), 3)
        body <- jsonlite::toJSON(
          list(response = list(data = data.frame(period = periods, value = prices))),
          auto_unbox = TRUE
        )
        structure(
          list(url = url, status_code = 200L,
               headers = list(`content-type` = "application/json"),
               content = charToRaw(as.character(body))),
          class = "response"
        )
      }, parent.env(trip))

      # the two checks that app_server() makes at the start of each session
      replace("census_api_up", function(...) TRUE, trip)
      replace("get_max_acs_year", function() 2023, trip)

      invisible(TRUE)
    }

    Sys.setenv(
      TRIP_WORKERS = "1",
      CENSUS_API_KEY = "e2e-census-key",
      EIA_API_KEY = "e2e-eia-key",
      TRIP_CACHE_DIR = tempfile("trip-e2e-cache-")
    )

    # Start the workers before the app does, to put the fakes on them too.
    TRiP:::start_workers()
    mirai::everywhere(
      install_fakes(census_delay),
      install_fakes = install_fakes,
      census_delay = census_delay
    )
    install_fakes(census_delay)

    run_app()
  }

  # shinytest2 sends the function to the new process together with its
  # environment. The environment of a function made here has the TRiP
  # namespace above it, and the new process would then load an installed copy
  # of TRiP (possibly an old one) in place of the source. So the function gets
  # an environment that holds only `census_delay`.
  environment(app) <- list2env(list(census_delay = census_delay), parent = globalenv())
  app
}

# Waits until `condition()` is TRUE. Fails the test if that does not occur in
# `timeout` seconds.
wait_until <- function(condition, what, timeout = 60) {
  deadline <- Sys.time() + timeout
  while (Sys.time() < deadline) {
    if (isTRUE(tryCatch(condition(), error = function(e) FALSE))) return(invisible(TRUE))
    Sys.sleep(0.2)
  }
  testthat::fail(paste("Timed out after", timeout, "seconds waiting for", what))
  invisible(FALSE)
}

# Waits until the app shows the given workflow tab ("pan_1" to "pan_8").
wait_for_tab <- function(app, tab, timeout = 60) {
  wait_until(
    function() identical(app$get_value(input = "main_nav"), tab),
    paste("tab", tab),
    timeout
  )
}

# Waits until an element that the server renders later is on the page, then
# clicks it.
click_when_ready <- function(app, id, timeout = 30) {
  selector <- paste0("#", id)
  wait_until(
    function() app$get_js(sprintf("document.querySelector('%s') !== null", selector)),
    paste("the element", selector),
    timeout
  )
  app$click(selector = selector)
}

# The lines the app wrote to the server log.
server_log <- function(app) {
  logs <- app$get_logs()
  logs$message[logs$location == "shiny"]
}

# The HTML of an output value, as one string. Some outputs give a string and
# some give a list with the HTML in it.
output_html <- function(value) {
  paste(unlist(value), collapse = " ")
}

# Steps 1 and 2 of the workflow: answers the screening questions, uploads the
# ridership file and continues to the GTFS step. The app shows the controls of
# a step only when its tab is open, so a test must go through the tabs in
# order, as a user does.
go_to_gtfs_step <- function(app, csv_path) {
  app$click(selector = "#compatibility_button")
  testthat::expect_match(
    output_html(app$wait_for_value(output = "textWarn1")),
    "compatible with the intended use"
  )
  click_when_ready(app, "screening_button")
  wait_for_tab(app, "pan_2")

  app$upload_file(upload_data = csv_path)
  click_when_ready(app, "rider_data_next")
  wait_for_tab(app, "pan_3")
}
