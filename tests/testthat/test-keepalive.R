# A proxy between the browser and the app (Cloudflare, for example) closes a
# WebSocket that carries no data for some time. A closed WebSocket ends the
# Shiny session, and the user loses the work of the session. The page
# therefore sends a small message at a regular interval.

test_that("the page sends a keepalive message more often than one time each minute", {
  html <- htmltools::renderTags(app_ui())
  page <- paste(html$head, html$html)

  expect_match(page, "Shiny.setInputValue('trip_keepalive'", fixed = TRUE)

  interval_ms <- as.numeric(sub(".*TRIP_KEEPALIVE_MS = ([0-9]+).*", "\\1", page))
  expect_gt(interval_ms, 0)
  expect_lte(interval_ms, 30000)
})
