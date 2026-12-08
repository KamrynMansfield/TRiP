# Checks of the deployment files (Dockerfile, render.yaml). They are not R
# code, but a mistake in them stops production, and some mistakes would put a
# secret in the repository or in the image. These tests run only from the
# source directory: the files are not part of the installed package.

repo_file <- function(name) test_path("..", "..", name)

skip_if_no_repo_file <- function(name) {
  skip_if_not(file.exists(repo_file(name)), paste(name, "is not available"))
}

test_that("render.yaml uses the health check and keeps the secrets out of the file", {
  skip_if_no_repo_file("render.yaml")
  skip_if_not_installed("yaml")

  service <- yaml::read_yaml(repo_file("render.yaml"))$services[[1]]

  expect_identical(service$runtime, "docker")
  expect_identical(service$healthCheckPath, "/healthz")
  expect_identical(service$branch, "main")
  # a Shiny session must stay on one instance
  expect_identical(service$numInstances, 1L)

  env <- stats::setNames(service$envVars, vapply(service$envVars, `[[`, "", "key"))
  for (secret in c("CENSUS_API_KEY", "EIA_API_KEY", "CARTO_API_KEY")) {
    expect_false(env[[secret]]$sync, label = paste(secret, "sync"))
    expect_null(env[[secret]]$value, label = paste(secret, "value"))
  }
  expect_match(env$TRIP_WORKERS$value, "^[0-9]+$")
})

test_that("the Docker image cannot contain the local API keys", {
  skip_if_no_repo_file(".dockerignore")

  expect_true(".Renviron" %in% readLines(repo_file(".dockerignore")))

  # the Dockerfile copies named files only, never the complete directory
  skip_if_no_repo_file("Dockerfile")
  copies <- grep("^COPY ", readLines(repo_file("Dockerfile")), value = TRUE)
  expect_false(any(grepl("^COPY +(--[^ ]+ +)*\\.[ /]", copies)))
  expect_false(any(grepl("Renviron", copies)))
})

test_that("the Dockerfile listens on the port that Render gives and does not run as root", {
  skip_if_no_repo_file("Dockerfile")
  dockerfile <- readLines(repo_file("Dockerfile"))

  expect_true(any(grepl("Sys.getenv('PORT'", dockerfile, fixed = TRUE)))
  expect_true(any(grepl("host = '0.0.0.0'", dockerfile, fixed = TRUE)))
  user_lines <- grep("^USER ", dockerfile, value = TRUE)
  expect_identical(user_lines[length(user_lines)], "USER trip")
})

test_that("the example settings file has no real keys in it", {
  skip_if_no_repo_file(".Renviron.example")
  lines <- readLines(repo_file(".Renviron.example"))
  settings <- grep("^[A-Z_]+=", lines, value = TRUE)

  expect_true(all(grepl("^[A-Z_]+=$", settings)))
  expect_setequal(sub("=$", "", settings), c("CENSUS_API_KEY", "EIA_API_KEY", "CARTO_API_KEY"))
})
