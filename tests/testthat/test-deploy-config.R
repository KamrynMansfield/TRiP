# Checks of the deployment files (infra/, packer/, Dockerfile). They are not R
# code, but a mistake in them stops production, and some mistakes would put a
# secret in the repository or in the image. These tests run only from the
# source directory: the files are not part of the installed package.

repo_file <- function(name) test_path("..", "..", name)

skip_if_no_repo_file <- function(name) {
  skip_if_not(file.exists(repo_file(name)), paste(name, "is not available"))
}

# --- AWS (infra/ and packer/) ---------------------------------------------------

read_repo_file <- function(...) {
  path <- repo_file(file.path(...))
  skip_if_not(file.exists(path), paste(file.path(...), "is not available"))
  readLines(path)
}

test_that("the OpenTofu configuration has no secret values in it", {
  secrets <- paste(read_repo_file("infra", "secrets.tf"), collapse = "\n")

  # OpenTofu creates the API key parameters with the value "unset" and then
  # ignores the value, so a real key is never in the state.
  for (name in c("census-api-key", "eia-api-key", "carto-api-key")) {
    expect_match(secrets, name, fixed = TRUE)
  }
  app_secret <- sub("(?s).*resource \"aws_ssm_parameter\" \"app_secret\" \\{(.*?)\n\\}.*", "\\1", secrets, perl = TRUE)
  expect_match(app_secret, 'type\\s+= "SecureString"')
  expect_match(app_secret, 'value\\s+= "unset"')
  expect_match(app_secret, "ignore_changes = \\[value\\]")

  # the example variables file has placeholders only
  example <- read_repo_file("infra", "terraform.tfvars.example")
  expect_true(any(grepl('aws_account_id\\s+= "000000000000"', example)))
})

test_that("the instance accepts no inbound connections and has no SSH key", {
  network <- read_repo_file("infra", "network.tf")
  compute <- read_repo_file("infra", "compute.tf")

  expect_false(any(grepl("^resource \"aws_vpc_security_group_ingress_rule\"", network)))
  expect_false(any(grepl("^\\s*ingress\\s*[{=]", network)))
  expect_false(any(grepl("^\\s*key_name\\s*=", compute)))
  # IMDSv2 only, and an encrypted disk
  expect_true(any(grepl('http_tokens\\s+= "required"', compute)))
  expect_true(any(grepl("encrypted\\s+= true", compute)))
})

test_that("the app listens only on the instance itself and does not run as root", {
  unit <- read_repo_file("packer", "files", "trip.service")

  expect_true(any(grepl("host = '127.0.0.1'", unit, fixed = TRUE)))
  expect_true("User=trip" %in% unit)
  expect_true("NoNewPrivileges=true" %in% unit)
  expect_true("Restart=always" %in% unit)
  # the secrets come from a file on a memory file system, not from the unit
  expect_true("EnvironmentFile=/run/trip/app.env" %in% unit)
  # the app cannot get the credentials of the instance role
  expect_true("IPAddressDeny=169.254.169.254" %in% unit)
  # a worker that Linux stops for memory does not stop the app
  expect_true("OOMPolicy=continue" %in% unit)
  # with this option, the app cannot make the directories for the page styles
  expect_false(any(grepl("^RestrictSUIDSGID=", unit)))
  expect_false(any(grepl("API_KEY=", unit, fixed = TRUE)))
})

test_that("the watchdog and the image build make sure that the page loads", {
  for (file in list(c("packer", "files", "trip-watchdog"), c("packer", "provision.sh"))) {
    script <- paste(do.call(read_repo_file, as.list(file)), collapse = "\n")
    expect_match(script, "http://127.0.0.1:10000/healthz", fixed = TRUE)
    expect_match(script, "-o /dev/null http://127.0.0.1:10000/ ", fixed = TRUE)
  }
})

test_that("the instance that builds the image cannot read the secrets", {
  iam <- paste(read_repo_file("infra", "iam.tf"), collapse = "\n")
  deny <- sub('(?s).*data "aws_iam_policy_document" "image_build_no_secrets" \\{(.*?)\n\\}.*', "\\1", iam, perl = TRUE)

  expect_match(deny, 'effect\\s+= "Deny"')
  expect_match(deny, "ssm:GetParameter", fixed = TRUE)
  expect_match(iam, "policy = data.aws_iam_policy_document.image_build_no_secrets.json", fixed = TRUE)
})

test_that("the image and the Dockerfile use the same R version", {
  packer <- paste(read_repo_file("packer", "trip.pkr.hcl"), collapse = "\n")
  dockerfile <- read_repo_file("Dockerfile")

  packer_version <- sub('(?s).*variable "r_version" \\{.*?default\\s+= "([0-9.]+)".*', "\\1", packer, perl = TRUE)
  docker_version <- sub("^FROM rocker/r-ver:", "", grep("^FROM rocker/r-ver:", dockerfile, value = TRUE))

  expect_match(packer_version, "^[0-9]+\\.[0-9]+\\.[0-9]+$")
  expect_identical(packer_version, docker_version)
})

test_that("each alarm gives a runbook that exists", {
  monitoring <- read_repo_file("infra", "monitoring.tf")
  runbooks <- unique(unlist(regmatches(monitoring, gregexpr("[0-9]{2}-[a-z-]+\\.md", monitoring))))

  expect_gt(length(runbooks), 3)
  for (runbook in runbooks) {
    expect_true(file.exists(repo_file(file.path("infra", "runbooks", runbook))), label = runbook)
  }
  alarms <- sum(grepl("^resource \"aws_cloudwatch_metric_alarm\"", monitoring))
  expect_identical(sum(grepl("alarm_description\\s+= \"Runbook: ", monitoring)), alarms)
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

test_that("the Dockerfile listens on the given port and does not run as root", {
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
