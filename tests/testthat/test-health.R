# Tests for monitoring: the health endpoint that the hosting platform and an
# uptime monitor call, and the check of the servers the app depends on.

# --- /healthz -------------------------------------------------------------------

test_that("/healthz answers 200 with no page render and no outside request", {
  local_mocked_bindings(
    app_ui = function() stop("the page must not be built for a health check"),
    GET = function(...) stop("a health check must not call other servers")
  )
  handler <- app_http_handler()

  response <- handler(list(PATH_INFO = "/healthz", REQUEST_METHOD = "GET"))

  expect_s3_class(response, "httpResponse")
  expect_identical(response$status, 200L)
  expect_identical(response$content_type, "text/plain")
  expect_identical(response$content, "ok")
})

test_that("the page is built one time and served for /", {
  builds <- 0
  local_mocked_bindings(app_ui = function() {
    builds <<- builds + 1
    shiny::tags$div("the page")
  })
  handler <- app_http_handler()

  first <- handler(list(PATH_INFO = "/", REQUEST_METHOD = "GET"))
  second <- handler(list(PATH_INFO = "/", REQUEST_METHOD = "GET"))

  expect_match(as.character(first), "the page")
  expect_identical(second, first)
  expect_identical(builds, 1)
})

test_that("run_app() serves the page and the health check, and no other path", {
  app <- run_app()
  pattern <- app$options$uiPattern %||% formals(shiny::shinyApp)$uiPattern

  expect_true(grepl(pattern, "/"))
  expect_true(grepl(pattern, "/healthz"))
  expect_false(grepl(pattern, "/healthz/extra"))
  expect_false(grepl(pattern, "/other"))
})

# --- check_dependencies() -------------------------------------------------------

status_response <- function(status) {
  structure(list(status_code = status, headers = list(), content = raw(0)), class = "response")
}

test_that("check_dependencies() reports each outside server", {
  withr::local_envvar(EIA_API_KEY = "eia-key")
  local_mocked_bindings(GET = function(...) status_response(200L))

  result <- check_dependencies()

  expect_s3_class(result, "data.frame")
  expect_named(result, c("name", "ok", "status", "detail"))
  expect_identical(result$name, c("census_api", "tiger_downloads", "eia_api"))
  expect_identical(result$ok, c(TRUE, TRUE, TRUE))
  expect_identical(result$status, c(200L, 200L, 200L))
})

test_that("check_dependencies() tells an outage apart from a server that answers", {
  withr::local_envvar(EIA_API_KEY = "eia-key")
  local_mocked_bindings(GET = function(url, ...) {
    if (grepl("api.census.gov", url, fixed = TRUE)) stop("Timeout was reached")
    if (grepl("www2.census.gov", url, fixed = TRUE)) return(status_response(503L))
    status_response(200L)
  })

  result <- check_dependencies()

  expect_identical(result$ok, c(FALSE, FALSE, TRUE))
  expect_identical(result$status, c(NA, 503L, 200L))
  expect_match(result$detail[1], "Timeout was reached")
  expect_match(result$detail[2], "HTTP 503")
})

test_that("check_dependencies() sends the EIA key and never shows it", {
  withr::local_envvar(EIA_API_KEY = "eia-secret-2")
  seen_query <- NULL
  local_mocked_bindings(GET = function(url, query = NULL, ...) {
    if (grepl("eia.gov", url, fixed = TRUE)) {
      seen_query <<- query
      stop("could not get https://api.eia.gov/v2/?api_key=eia-secret-2")
    }
    status_response(200L)
  })

  result <- check_dependencies()

  expect_identical(seen_query$api_key, "eia-secret-2")
  expect_false(any(grepl("eia-secret-2", result$detail, fixed = TRUE)))
})

test_that("without an EIA key, check_dependencies() checks only that EIA answers", {
  withr::local_envvar(EIA_API_KEY = "")
  # the EIA API refuses a request that has no key
  local_mocked_bindings(GET = function(url, ...) {
    status_response(if (grepl("eia.gov", url, fixed = TRUE)) 403L else 200L)
  })

  result <- check_dependencies()

  expect_true(result$ok[result$name == "eia_api"])
  expect_match(result$detail[result$name == "eia_api"], "EIA_API_KEY is not set")
})

test_that("with an EIA key, a refused request is a failure", {
  withr::local_envvar(EIA_API_KEY = "bad-key")
  local_mocked_bindings(GET = function(url, ...) {
    status_response(if (grepl("eia.gov", url, fixed = TRUE)) 403L else 200L)
  })

  result <- check_dependencies()

  expect_false(result$ok[result$name == "eia_api"])
})
