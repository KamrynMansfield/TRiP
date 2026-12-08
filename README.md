
<!-- README.md is generated from README.Rmd. Please edit that file -->

# TRiP <a href="https://kamrynmansfield.github.io/TRiP/"><img src="man/figures/logo.png" align="right" height="136" alt="TRiP website" /></a>

<!-- badges: start -->

<!-- badges: end -->

This is where you will find documentation to the R code behind the
**T**ransit **Ri**dership **P**rediction (TRiP) Tool.

## Introduction

The goal of the TRiP Tool is to help small- to medium- sized transit
agencies predict their future bus ridership.

## Accessing the App

[Download the PDF Users Manual](user_guide.pdf)

[Open TRiP
Tool](https://019f7142-d057-c4b5-68a3-3421b30aab9e.share.connect.posit.cloud/)

## Access the App’s Code

Click [here](https://github.com/KamrynMansfield/TRiP) to access the
github repository for the TRiP Tool Shiny App.

The R code below will install the development version of the TRiP R
package from [GitHub](https://github.com/). This is not recommended as
the r package mainly exists to document the Shiny App, but you are
welcome to install it in order to use the functions created for the
Shiny App.

``` r
# install.packages("pak")
pak::pak("KamrynMansfield/TRiP")
```

## Where the Code Is

The app is an R package. All the R code is in the `R` folder.

- `R/app_ui.R` contains the user interface.
- `R/app_server.R` contains the server logic for the eight steps of the
  app.
- `R/run_app.R` starts the app.
- Each other file in `R` contains one function, or a small group of
  related functions.
- `tests/testthat` contains the tests.

The reference tab of the documentation site describes each exported
function.

## Local Development

### Prerequisites

- R 4.1 or later. Production uses R 4.6.2.
- Google Chrome, if you want to run the browser tests.
- Docker, if you want to build the production image.

### Set Up

1.  Clone the repository and open the folder in R.

2.  Install the dependencies:

    ``` r
    install.packages("pak")
    pak::local_install_deps(dependencies = TRUE)
    ```

3.  Copy `.Renviron.example` to `.Renviron`.

4.  Put your API keys in `.Renviron`. The file tells you where to get
    each key.

5.  Start R again. R reads `.Renviron` only when it starts.

Git ignores `.Renviron`. Do not commit your keys.

### Run the App

``` r
shiny::runApp()
```

This command runs `app.R`, which loads the package from the source files
and calls `run_app()`.

### Run the Tests

``` r
testthat::test_local()
```

- The tests do not use the internet and do not need API keys.
- The browser tests (`tests/testthat/test-e2e.R`) run the complete
  workflow in Chrome. If Chrome is not installed, these tests are
  skipped.
- GitHub Actions runs all the tests for each pull request. It also
  builds the production image and starts the app in it.

### Run the Production Image

``` sh
docker build -t trip .
docker run --rm -p 10000:10000 --env-file .Renviron trip
```

Then open <http://localhost:10000>.

## Settings

The app reads its settings from environment variables.

| Variable | Necessary | Default | Function |
|----|----|----|----|
| `CENSUS_API_KEY` | Recommended | none | The Census API key that all users share. |
| `EIA_API_KEY` | Recommended | none | The EIA API key, for gas prices. |
| `CARTO_API_KEY` | No | none | The key for the base map on the GTFS step. |
| `TRIP_WORKERS` | No | `2` | The number of worker processes for the slow steps. |
| `TRIP_TASK_TIMEOUT_SEC` | No | `600` | The time limit for one slow step, in seconds. |
| `TRIP_CACHE_DIR` | No | The R user cache. `/var/cache/trip` in the image. | The directory for cached Census data. |
| `TRIP_CACHE_MAX_MB` | No | `1024` | The maximum size of the Census cache, in MB. |
| `PORT` | No | `10000` | The port that the app listens on in the image. Render sets it. |

### If There Is No Census Key on the Server

If `CENSUS_API_KEY` is not set, the app asks each user for a Census API
key on the GTFS step.

- The app makes one small request to make sure that the key is correct.
- The app uses the key only for the session of that user.
- The app does not save the key and does not write it to the log.

If `CENSUS_API_KEY` is set, users do not see the key field. The app does
not check the server key when it starts. If the server key is incorrect,
the Census step fails and the error dialog tells the user to contact the
site administrator.

### If There Is No EIA Key on the Server

If `EIA_API_KEY` is not set, the app does not get gas prices, and the
model does not use gas price.

## Deploy to Render

Production runs on [Render](https://render.com) from the `main` branch
of `OneBusAway/TRiP`. Two files in the repository control the
deployment:

- `Dockerfile` builds the image. It sets the R version and installs the
  R packages.
- `render.yaml` is the Render Blueprint. It sets the plan, the health
  check and the environment variables.

### Create the Service

Do this procedure one time.

1.  In the Render Dashboard, select **New**, then **Blueprint**.
2.  Connect the `OneBusAway/TRiP` repository. Render reads
    `render.yaml`.
3.  Enter the values of `CENSUS_API_KEY` and `EIA_API_KEY`.
    `CARTO_API_KEY` is optional.
4.  Apply the Blueprint. Render builds the image and starts the app.
5.  Open the URL of the service and do the complete workflow one time:
    screening, ridership upload, GTFS upload, Census data, model,
    forecast, plots, CSV export and Excel export.
6.  In the GitHub repository, set the variable `PRODUCTION_URL` to the
    URL of the service. Set the secret `EIA_API_KEY` too. The monitor
    workflow uses the two values.

The API keys are secrets in Render. They are not in the repository and
they are not in the image.

### Deploy a Change

Merge the change into `main`. Render deploys the commit after its GitHub
Actions checks pass. Render sends traffic to the new version only after
`/healthz` answers.

### Change the R Version or the Packages

- To change the R version, change the `FROM` line in `Dockerfile`.
- To add or remove a package, change `Imports` in `DESCRIPTION`. The
  image installs the packages in that list.
- The repository has no `manifest.json` file. Posit Connect Cloud used
  that file, and it had to be made again with
  `rsconnect::writeManifest()` after each change. The `Dockerfile`
  replaces it.

### Processes

One instance runs these processes:

- One server process. It serves all the users.
- `TRIP_WORKERS` worker processes. They do the slow steps: the Census
  data, the gas prices, the models, the forecast and the plot files.

While a worker does a slow step for one user, the server process
continues to answer the other users. If more users start slow steps than
there are workers, the steps wait in a queue.

- Each slow step has a time limit (`TRIP_TASK_TIMEOUT_SEC`). The time
  that a step waits in the queue is not part of the limit.
- If a worker process dies (for example, because the instance has no
  memory left), the step that it was doing fails. The app starts a new
  worker for the next step and writes a `[TRiP] ERROR step=workers` line
  to the log.

Keep `numInstances` at `1` in `render.yaml`. A user’s session must stay
on one instance, and Render does not send all the requests of a session
to the same instance. To serve more users, select a larger plan and
increase `TRIP_WORKERS`.

### Instance Size

The plan in `render.yaml` is `2c-4g`: 2 CPU and 4 GB of memory. These
measurements are the basis for that selection. They were made in the
production image with real data from the Census API.

| Measurement | Memory |
|----|----|
| One R process with the package loaded | 280 MB |
| The instance with no users (server and 2 workers) | 735 MB |
| First county lookup in the server process (one time) | \+ 210 MB |
| One worker, small agency: Census data, model and forecast | 310 MB |
| One worker, large agency: Census data, model and forecast | 420 MB to 600 MB |
| The instance, with two large agencies in the slow steps at the same time | 1,980 MB |

- The small agency has 30 routes in 2 counties, with 3 years of
  ridership (4 years of Census data).
- The large agency is King County Metro: 142 routes in 3 counties, with
  5 years of ridership (6 years of Census data). This is larger than the
  agencies the app is made for.

The peak of 1,980 MB is too near the limit of a 2 GB plan. The 4 GB plan
leaves approximately 2 GB for more sessions and for uploads.

If cost is more important than capacity, the `1c-2g` plan (1 CPU, 2 GB)
is sufficient with `TRIP_WORKERS=1`. With one worker, a second user
waits while the first user’s slow step runs. The server continues to
answer.

These are the times of the slow steps for the two agencies:

| Step                                     | Small agency | Large agency |
|------------------------------------------|--------------|--------------|
| Census data, first run                   | 11 s         | 34 s         |
| Census data, later runs (from the cache) | 2 s          | 12 s         |
| Default model                            | 0.3 s        | 1.3 s        |
| 5-year forecast                          | 2 s          | 9 s          |
| Plot files (.zip)                        | 4 s          | 20 s         |

### Upload Limit

A user can upload files of up to 200 MB each. `run_app()` sets this
limit with the `shiny.maxRequestSize` option. If that option is set
before `run_app()` is called, the app does not change it.

The app reads only `trips.txt` and `shapes.txt` from a GTFS zip file, a
part at a time. A large `stop_times.txt` does not increase the memory
use.

### Census Cache

The app keeps the Census tables and the tract boundaries that it
downloads in `TRIP_CACHE_DIR`. A later run for the same counties and
years does not download them again. The cache contains only public
Census data.

On Render, the disk of an instance is erased at each deploy and each
restart. The cache is then empty, and the first run for each agency
downloads the data again. For the two agencies above, the cache used 112
MB.

To keep the cache, attach a Render persistent disk at `/var/cache/trip`.
Before you do this, read the Render documentation about disks: a service
with a disk has a short stop of service at each deploy.

## Monitoring

### Health Check

The app answers `ok` at the path `/healthz`. The answer does not use the
Census API or the EIA API, so it shows only if the app itself is in
operation. Render calls this path. If the app does not answer, Render
starts it again.

### Scheduled Monitor

The GitHub Actions workflow `monitor.yaml` runs two times each hour. It
has two jobs:

- `uptime` calls `/healthz` on `PRODUCTION_URL`.
- `dependencies` calls the Census API, the TIGER download server and the
  EIA API.

If a job fails, GitHub sends an email to the person who last changed the
workflow file.

- If only `uptime` fails, the app has a problem.
- If `dependencies` fails, one of the outside servers has a problem. The
  Census step or the gas prices can fail until that server is in
  operation again.

GitHub can start a scheduled run late. If you must know about a stop of
service in a few minutes, add an external uptime monitor that calls
`/healthz`.

### Server Log

The app writes one line to the log each time it catches an error. The
line has this form:

    [TRiP] ERROR step=<step> session=<id> <name>=<value>: <cause>

- `step` is the part of the app that failed, for example `gtfs_upload`,
  `tracts`, `acs` or `gas_prices`.
- `session` is a short random identifier. Use it to find all the lines
  of one session.

To find errors, search the service log in the Render Dashboard for
`[TRiP] ERROR`. Look at the log regularly. There is no automatic alert
for these lines.

### Check the Outside Servers by Hand

When a step fails, run this command in the Render Shell of the service,
or in R on your computer:

``` sh
Rscript -e 'TRiP::check_dependencies()'
```

The result shows if the Census API, the TIGER download server and the
EIA API are in operation.

## Data Handling

This section is for agencies that use the app. It describes what the app
does with your data.

**Your files**

- You upload a ridership file and, optionally, a GTFS zip file.
- The server keeps each uploaded file in a temporary folder during your
  session.
- The server deletes the uploaded files when your session ends. Your
  session ends when you close the browser tab or lose the connection.
- The server deletes the files that it extracts from the GTFS zip file
  immediately after it reads them.

**Your results**

- The model and the forecast are kept in the memory of the server only
  during your session.
- The server creates a download file (plots, CSV or Excel) when you ask
  for it, and deletes it after it sends it to you.
- The app has no database and no user accounts. After your session ends,
  the server has no copy of your data or your results.
- If you want to continue later, you must upload your files again.

**What the server keeps**

- The server keeps a cache of public Census data (tables and tract
  boundaries for counties). The cache does not contain agency data.
- The server log records errors. A log line contains the name of the
  step, a random session identifier, the size of an uploaded file and
  the text of the error. It does not contain the contents of your files
  or your ridership numbers.
- Some R packages can leave short-lived working files in the temporary
  folder of the server. The server’s disk is erased at each restart and
  each deploy.

**What other services receive**

- The U.S. Census Bureau receives the codes of the counties that your
  routes are in, and the years of your data.
- The U.S. Energy Information Administration (EIA) receives the code of
  your region and the dates of your data.
- Your browser gets the base map of the GTFS step directly from CARTO.
  CARTO can see the area of the map that you look at.
- No other service receives your ridership data or your GTFS file.
