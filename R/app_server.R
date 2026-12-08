# app_server.R ------------------------------------------------------------
# All server-side logic for the eight-step workflow defined in app_ui.R.
#
# Data flow through the reactive graph, top to bottom:
#
#   input$upload_data   -> processed_data()  -> check_names()/check_numeric()/
#                                               check_log() -> data_check()
#   input$upload_routes -> route_sf()        -> county_sf()
#   input$get_acs       -> acs_data()        (tracts -> buffers -> ACS -> monthly)
#   processed_data() +
#   acs_data()          -> first_model()     (stepwise, tab 4 middle column)
#                       -> model_forced()    (user-selected, tab 4 right column)
#                       -> selected_model()  -> final_coefs()
#   saved$by_route +
#   final_coefs()       -> forecast_df()     -> plots, zip, csv/xlsx exports
#
# A few conventions used throughout:
#   * Validation failures surface as showModal() dialogs rather than errors.
#   * Navigation between tabs is driven by bslib::nav_select(), never by the
#     user clicking a tab, which keeps the workflow strictly sequential.
#   * Several outputs are rendered inside observeEvent() blocks so that buttons
#     only exist once their prerequisites are met.

#' Application Server Logic
#'
#' Implements every reactive, observer, and output for the TRiP app. Not called
#' directly; [run_app()] passes it to [shiny::shinyApp()].
#'
#' @param input,output,session Internal Shiny parameters.
#'
#' @return Called for side effects. Returns `NULL` invisibly.
#'
#' @seealso [app_ui()] for the interface these handlers are bound to.
#'
#' @keywords internal
#'
#' @export
app_server <- function(input, output, session){

  census_works <- census_api_up()

  # getting the max acs year available to be used in later functions.
  # defaults to 2024 if for some reason it cannot connect to the api
  # the default doesn't really matter, because other checks will stop the code app from pulling census data
  # but some other warning depend on the variable max_acs_year
  if (census_works){
    max_acs_year <- tryCatch(
      {
        latest_acs_year()
      },
      warning = function(w) {
        log_error("startup", paste("get_max_acs_year() warning, defaulting to 2024:", conditionMessage(w)), session)
        2024
      },
      error = function(e) {
        log_error("startup", paste("get_max_acs_year() failed, defaulting to 2024:", conditionMessage(e)), session)
        2024
      }
    )
  } else{
    max_acs_year <- 2024
    log_error("startup", "The Census API is not reachable", session)
    showModal(
      modalDialog(
        title = "ERROR",
        easy_close = TRUE,
        "Unable to access U.S. Census API. If you wish to continue and make
        a model without variables from the U.S. Census, you may skip
        the GTFS upload and census retrieval on step 3."
      )
    )
  }

  # get the gas api key working
  api_key <- Sys.getenv("EIA_API_KEY")

  # Shared Census API key from the server environment (e.g. .Renviron or the
  # hosting platform's env vars). When set, users skip the key prompt on tab 3;
  # when unset, the app falls back to asking each user for their own key.
  server_census_key <- trimws(Sys.getenv("CENSUS_API_KEY"))
  has_server_census_key <- nzchar(server_census_key)

  # --- Background tasks -----------------------------------------------------
  # One R process serves all sessions, so the slow steps (the Census pull, the
  # gas price pull, model fitting and forecasting) run in worker processes
  # (see workers.R). Each step is an ExtendedTask: the observer that starts it
  # returns at once, and a second observer handles the result when it arrives.
  # The result is always a list from worker_call(): `ok`, then `value` or
  # `step` and `message`.

  # Counts the changes to the uploaded files. A task records the count when it
  # starts. If the count is different when the result arrives, the result is
  # for files that the user replaced, and it is discarded.
  inputs_generation <- reactiveVal(0)
  observeEvent(list(input$upload_data, input$upload_routes), {
    inputs_generation(isolate(inputs_generation()) + 1)
  }, ignoreInit = TRUE, priority = 100)

  new_task <- function(fn_name) {
    ExtendedTask$new(function(args, generation = NULL) {
      promises::then(run_in_worker(fn_name, args), function(result) {
        result$generation <- generation
        result
      })
    })
  }

  is_stale <- function(result) {
    !identical(result$generation, isolate(inputs_generation()))
  }

  census_task       <- new_task("prepare_census_data") |> bslib::bind_task_button("get_acs")
  gas_task          <- new_task("get_gas_data")
  model_task        <- new_task("fit_default_model")
  forced_model_task <- new_task("create_regression_model_forced") |> bslib::bind_task_button("run_model_forced")
  forecast_task     <- new_task("forecast_saved_scenarios") |> bslib::bind_task_button("buttonRun")

  #### 1. SCREENING ####

  # Evaluates the three screening questions and returns both a flag and the
  # text of any warnings triggered. Kept as a reactive so that both the warning
  # panel and the continue button can read the same result.
  screening_result <- reactive({
    warnings <- c(
      redesign = "Because your agency has implemented a system redesign within the last three years,
            historic route ridership data may not accurately reflect current or future service patterns.
            As a result, this tool may not provide reliable ridership forecasts for your system.",
      university = "Because most of your system ridership comes from a university or a single employer,
            the variables used in this app may not be the largest predictors of ridership,
            and, therefore, the app's predictions may not be accurate.
            Note that if you have your own data to capture these unique circumstances,
            there is an option to add those to the model.",
      rail = "This tool is intended for cities and demographics served primarily by bus.
      Even if you exclude non-bus routes, the results may not be reliable."
    )

    selected_warnings <- warnings[c(
      input$qRedesign == "yes",
      input$qUniversity == "yes",
      input$qRail == "yes"
    )]

    list(has_warnings = length(selected_warnings) > 0, warnings = unname(selected_warnings))
  })

  # Renders either a green all-clear or an amber list of caveats.
  # bindEvent() on the button means the message only updates when the user
  # explicitly asks to check compatibility, not as they toggle radio buttons.
  output$textWarn1 <- renderUI({
    result <- screening_result()

    if (!result$has_warnings) {
      return(tags$div(
        class = "alert alert-success",
        "Your responses are compatible with the intended use of this tool."
      ))
    }

    tags$div(
      class = "screening-warning",
      tags$div(class = "screening-warning-header", "Warning"),
      tags$div(
        class = "screening-warning-body",
        tags$p("One or more responses may affect the reliability of this tool:"),
        tags$ul(lapply(result$warnings, tags$li))
      )
    )
  }) |>
    bindEvent(input$compatibility_button, ignoreInit = TRUE)


  # The continue button is generated rather than static so its label and color
  # can reflect the screening outcome. Either way it advances the user; the
  # screening is advisory, not a hard gate.
  output$screening_button_placeholder <- renderUI({
    if (screening_result()$has_warnings) {
      bslib::input_task_button(
        "screening_button",
        "Continue Anyway",
        class = "btn-warning"
      )
    } else {
      bslib::input_task_button(
        "screening_button",
        "Continue",
        class = "btn-primary"
      )
    }
  }) |>
    bindEvent(input$compatibility_button, ignoreInit = TRUE)

  # advance to the Ridership Data Upload tab
  observeEvent(input$screening_button, {
    bslib::nav_select("main_nav", "pan_2")
  })


  #### 2. RIDERSHIP DATA UPLOAD ####

  # acs data reactive value that is mainly updated in step 3
  acs_data <- reactiveVal(NULL)

  # a variable to make sure the data is ok to be used in the models
  good_data <- reactiveVal(TRUE)

  # a variable to let the code know if it is ok to run the first model
  ok_to_run_model <- reactiveVal(NULL)

  # gas data reactive value, mirrors acs_data
  gas <- reactiveVal(NULL)

  # Read and modify the uploaded data
  # Parses the uploaded .xlsx. Route IDs are coerced to numeric when they
  # convert cleanly, purely so routes sort in a sensible order (2 before 10)
  # rather than alphabetically. Non-numeric IDs are left as-is.
  # Anything other than .xlsx is rejected with a modal.
  processed_data <- reactive({
    req(input$upload_data) # Ensure a file is uploaded
    path <- input$upload_data$datapath
    is_xlsx <- grepl("\\.xlsx$", tolower(path))
    is_csv <- grepl("\\.csv$", tolower(path))

    if (is_xlsx | is_csv){
      if (is_xlsx){
        df <- read_excel(path)
      } else{
        df <- read_csv(path)
      }


      # count rows of original df to know how many were dropped due to NA values
      old_count <- nrow(df)

      # delete any rows that don't have a month or year value
      df <- df |>
        dplyr::filter(!is.na(year)) |>
        dplyr::filter(!is.na(month))

      deleted <- old_count - nrow(df)

      # warn user that rows were removed
      if (deleted == 1){
        showNotification(paste(deleted, "row removed due to missing month or year values"),
                         type = "message",
                         duration = 4)
      } else if (deleted > 0){
        showNotification(paste(deleted, "rows removed due to missing month or year values"),
                         type = "message",
                         duration = 4)
      }

      numeric_vec <- tryCatch(
        {
          as.numeric(df$route_id)
        },
        error = function(e) {
          NULL
        },
        warning = function(w) {
          NULL
        }
      )

      if (!is.null(numeric_vec)){
        df$route_id <- numeric_vec

        df <- df |>
          arrange(route_id)
      }

      return(df)
    } else{
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "File must be an excel file (.xlsx) or a comma separated file (.csv)"
        )
      )
      good_data(FALSE)
      return(NULL)
    }

  })


  # checking to make sure the data is formatted correctly
  # Validation 1: are all five required columns present and spelled correctly?
  check_names <- reactive({
    req(processed_data())
    df <- processed_data()

    needed_cols <- c("route_id", "month", "year", "upt", "vrm")
    # must_contain route_id, month,  year,   upt, and vrm columns
    check_names_long <- needed_cols %in% names(df)

    sum(check_names_long) == 5

  })

  # Validation 2: can every column except route_id be coerced to numeric?
  # tryCatch traps the coercion warning that as.numeric() raises on text, which
  # is what makes a bad column detectable.
  check_numeric <- reactive({
    req(processed_data())
    df <- processed_data()

    # all columns except rout_id must be able to be numeric
    numeric_cols <- names(df)[names(df) != "route_id"]
    for (col in numeric_cols){
      df[,col] <- tryCatch(
        {
          as.numeric(unlist(df[,col]))
        },
        warning = function(w) {
          return("warning")
        },
        error = function(e) {
          return("error")
        }
      )
    }

    check_numeric_long <- sapply(df, is.numeric)

    sum(check_numeric_long[-1]) == length(check_numeric_long[-1])
  })

  # Validation 3: reject columns whose names suggest they are already logged.
  # make_model_data_frame() logs every extra column it finds, so a pre-logged
  # column would be logged twice.
  check_log <- reactive({
    req(processed_data())
    df <- processed_data()

    col_names <- names(df)

    has_log <- grepl("log_",col_names, ignore.case = TRUE)

    sum(has_log) == 0

  })

  # All three validations combined; gates the Census data pull.
  data_check <- reactive({
    req(check_names())
    req(check_numeric())

    check_names() == TRUE & check_numeric() == TRUE & check_log() == TRUE
  })


  # send a message if the data is not formatted correctly
  observe({
    req(processed_data())

    check_names <- check_names()
    check_numeric <- check_numeric()
    check_log <- check_log()

    df <- processed_data()

    # if the columns are numbers, I want to check to see if the lowest year is
    # higher than the ACS data available. If so, it will give a warning
    # if columns are not numbers, then it will through a different warning later
    if (check_numeric){

      lowest_year <- min(df$year, na.rm = T)

      if(check_names & (lowest_year > max_acs_year)){
        # warning message if the data years are greater than the available ACS data years
        w_message <- paste0("The earliest your data in this file are from the year ",
                            lowest_year,
                            ", but the census data is only current until ",
                            max_acs_year,
                            ". If you choose to continue with this data, note that the census data will be extrapolated from previous years and may not be as accurate.")
        showModal(
          modalDialog(
            title = "WARNING",
            easy_close = TRUE,
            w_message
          )
        )

        output$rider_data_next_placeholder <- renderUI({
          input_task_button("rider_data_next", "Continue")
        })
      }
    }


    if (check_names == FALSE & check_numeric == FALSE & check_log == FALSE){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "It appears you are missing or have incorrectly spelled some of the required columns (route_id, month, year, upt, vrm). You also have some columns that can't be converted to numbers. Any columns (apart from route_id) in the data must be numeric. You also have some unacceptable column names that suggest logarithmic values. The modeling process will take the logarithm of any added variables, so please put original values in any columns you add."
        )
      )
      good_data(FALSE)
      output$rider_data_next_placeholder <- renderUI({
        em("*Upload a compatible file to continue")
      })
    } else if (check_names == FALSE & check_log == FALSE){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "It appears you are missing or have incorrectly spelled some of the required columns (route_id, month, year, upt, vrm). You also have some unacceptable column names that suggest logarithmic values. The modeling process will take the logarithm of any added variables, so please put original values in any columns you add."
        )
      )
      good_data(FALSE)
      output$rider_data_next_placeholder <- renderUI({
        em("*Upload a compatible file to continue")
      })
    } else if (check_log == FALSE & check_numeric == FALSE){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "You have some columns that can't be converted to numbers. Any columns (apart from route_id) in the data must be numeric. You also have some unacceptable column names that suggest logarithmic values. The modeling process will take the logarithm of any added variables, so please put original values in any columns you add."
        )
      )
      good_data(FALSE)
      output$rider_data_next_placeholder <- renderUI({
        em("*Upload a compatible file to continue")
      })
    } else if (check_names == FALSE & check_numeric == FALSE){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "It appears you are missing or have incorrectly spelled some of the required columns (route_id, month, year, upt, vrm). Additionally, you have some columns that can't be converted to numbers. Any columns (apart from route_id) in the data must be numeric."
        )
      )
      good_data(FALSE)
      output$rider_data_next_placeholder <- renderUI({
        em("*Upload a compatible file to continue")
      })
    } else if(check_names == FALSE){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "It appears you are missing or have incorrectly spelled some of the required columns (route_id, month, year, upt, vrm)."
        )
      )
      good_data(FALSE)
      output$rider_data_next_placeholder <- renderUI({
        em("*Upload a compatible file to continue")
      })
    } else if(check_log == FALSE){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "You have some unacceptable column names that suggest logarithmic values. The modeling process will take the logarithm of any added variables, so please put original values in any columns you add."
        )
      )
      good_data(FALSE)
      output$rider_data_next_placeholder <- renderUI({
        em("*Upload a compatible file to continue")
      })
    } else if(check_numeric == FALSE){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "You have some columns that can't be converted to numbers. Any columns (apart from route_id) in the data must be numeric."
        )
      )
      good_data(FALSE)
      output$rider_data_next_placeholder <- renderUI({
        em("*Upload a compatible file to continue")
      })
    } else if(check_numeric & check_names){
      good_data(TRUE)
      output$rider_data_next_placeholder <- renderUI({
        input_task_button("rider_data_next", "Continue")
      })

    } else{
      showNotification("ERROR: There was an unknown error with your file. Please double check to make sure it follows the correct formatting.",
                       type = "error",
                       duration = 15)
      good_data(FALSE)
      output$rider_data_next_placeholder <- renderUI({
        em("*Upload a compatible file to continue")
      })
    }

  }) |>
    bindEvent(processed_data())



  # send some warning messages if the dates dont work
  observe({
    req(processed_data())

    df <- processed_data()

    non_num_df <- df$year
    num_df <- as.numeric(non_num_df)

    can_be_numeric <- sum(is.na(non_num_df)) == sum(is.na(num_df))

    req(can_be_numeric == TRUE)


    # Get some information about the years in the data
    data_years <- unique(df$year) # all unique values in year column
    min_data_year <- min(data_years) # min year
    max_data_year <- max(data_years) # max year
    data_span <- min_data_year:max_data_year # span of years that data represents
    # check data years against the span of years to make sure it's not missing data
    data_missing_years <- length(data_years) < length(data_span)

    if (data_missing_years){
      showModal(
        modalDialog(
          title = "WARNING",
          easy_close = TRUE,
          "It appears your data has some missing years. If that was not your intention, you may be missing some data."
        )
      )
      output$rider_data_next_placeholder <- renderUI({
        input_task_button("rider_data_next", "Continue")
      })
    }

    # Get the current year to create an acceptable range of
    # years that they can have in the data
    # (the data can't contain a year that hasn't happened or
    # a year from before 2009 when acs 5-year summaries started)
    current_year <- lubridate::today() |>
      lubridate::year()
    lowest_year <- 2009

    # is there a year that is higher than the acceptable years? (i.e. a year that hasn't happened yet)
    has_future_year <- sum(data_years > current_year) > 0
    # is there a year that is too old in the data
    has_old_year <- sum(data_years < lowest_year) > 0

    # give an error message if their data is outside of the acceptable years
    if (has_future_year){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "It appears your data has some years that haven't happened yet. Years must reference past dates."
        )
      )
      good_data(FALSE)
      output$rider_data_next_placeholder <- renderUI({
        em("*Upload a compatible file to continue")
      })
    }

    if (has_old_year){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "Your data goes further back than the available census data. Please remove any data from before 2009."
        )
      )
      good_data(FALSE)
      output$rider_data_next_placeholder <- renderUI({
        em("*Upload a compatible file to continue")
      })
    }

    data_months <- unique(df$month)
    months_bad <- !all(data_months[!is.na(data_months)] %in% c(1:12))

    if (months_bad){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "It appears your month colum has some values outside the appropriate range.
          Month values must only be from 1 to 12."
        )
      )
      good_data(FALSE)
      output$rider_data_next_placeholder <- renderUI({
        em("*Upload a compatible file to continue")
      })
    }

  }) |>
    bindEvent(processed_data())

  observe({
    bslib::nav_select("main_nav", "pan_3")
  }) |>
    bindEvent(input$rider_data_next)


  # If new data is input, there are some things I need to do
  observeEvent(processed_data(), {

    req(good_data() == TRUE)

    # clear the scenario df
    saved$by_route <- NULL

    # erase the previously selected model.
    selected_model(NULL)

    # erase the previously created model.
    model_forced(NULL)

    # make it like they haven't run the model yet
    ok_to_run_model(NULL)

    gas(NULL)

    # make it so users can't select
    updateSelectizeInput(inputId = "variables_forced",
                         choices = c("[VRM]" = "log_vrm"),
                         selected = c("[VRM]" = "log_vrm"))

    if (is.null(acs_data())){
      # ok to make model
      return()
    } else{
      # we need to check to see if the acs data matches the ridership data
      # assing both the acs data and the ridership data to variables
      df_acs <- acs_data()
      df_ridership <- processed_data()

      # see if the routes have the same names
      route_name_check <- all(unique(df_ridership$route_id) %in% unique(df_acs$route_id))

      # see if the acs years match the ridership years
      years_acs <- lubridate::year(df_acs$date) |>
        unique()
      years_ridership <- unique(df_ridership$year)

      matching_year_check <- all(years_ridership %in% years_acs)

      # if the route names don't match, they need a new gtfs file, but
      # if only the years don't match, then they might be able to keep the gtfs file and just get new census data
      if (route_name_check == FALSE){
        showModal(
          modalDialog(
            title = "WARNING",
            easy_close = TRUE,
            "The new data you input is not compatible with your existing census data.
          The model will not work unless you upload a matching gtfs file and
            retrieve new census data in the next step."
          )
        )
        acs_data(NULL)
        return()
      } else if (route_name_check == TRUE & matching_year_check == FALSE){
        showModal(
          modalDialog(
            title = "WARNING",
            easy_close = TRUE,
            "The new data you input is not compatible with your existing census data.
          The model will not work unless you retrieve new census data in the next step."
          )
        )
        acs_data(NULL)
        return()
      } else{
        return()
      }

    }


  })

  # Any column beyond the five required ones is treated as a user-supplied
  # predictor. Returns a named vector mapping the original column name to its
  # logged counterpart, which is spliced into the variable lookups used by the
  # model tables, check_coefficients(), and the scenario table.
  addnl_vars <- reactive({
    req(processed_data())
    df <- processed_data()

    extra_variables <- names(df)[!names(df) %in% c("route_id","month","year","upt","vrm", "brt")]

    if (length(extra_variables) > 0){
      addnl_vars <- paste0("log_",extra_variables)
      names(addnl_vars) <- extra_variables
    } else{
      addnl_vars <- NULL
    }

    addnl_vars
  })


  ##### Copied AI code for fare change table #####


  # --- Fare change table (tab 2) -------------------------------------------
  # A small editable CRUD table: add rows with the date/prev/new inputs, edit
  # cells inline, delete selected rows. Stored in a reactiveVal so edits persist
  # across re-renders.
  # Current agency working table (no agency column yet; add on save)
  current <- reactiveVal(
    data.frame(
      change_date = as.Date(character()),
      prev_fare   = numeric(),
      new_fare    = numeric(),
      stringsAsFactors = FALSE
    )
  )

  # append a fare change row, keeping the table sorted by date
  observeEvent(input$add, {
    req(input$new_date)
    req(!is.na(input$new_prev), !is.na(input$new_new))

    df <- current()
    df <- rbind(df, data.frame(
      change_date = as.Date(input$new_date),
      prev_fare   = as.numeric(input$new_prev),
      new_fare    = as.numeric(input$new_new),
      stringsAsFactors = FALSE
    ))

    # Optional: keep sorted by date
    df <- df[order(df$change_date), ]

    current(df)
  })

  # Render current table (editable)
  # dom = "t" shows just the table body, no search or paging chrome
  output$tbl <- renderDT({
    datatable(
      current(),
      rownames = FALSE,
      selection = "multiple",
      editable = list(target = "cell", disable = list(columns = NULL)),
      options = list(dom = "t", paging = FALSE)
    ) |>
      formatStyle('change_date', backgroundColor = 'lightgrey') |>
      formatStyle('prev_fare', backgroundColor = 'lightgrey') |>
      formatStyle('new_fare', backgroundColor = 'lightgrey')
  })

  # Apply cell edits from DT to current()
  # DT reports edits with 0-based column indexes, hence col + 1.
  # Values that fail to coerce are ignored rather than written back as NA.
  observeEvent(input$tbl_cell_edit, {
    info <- input$tbl_cell_edit
    df <- current()

    i <- info$row
    j <- info$col + 1
    v <- info$value

    colname <- names(df)[j]

    if (colname == "change_date") {
      # Expect yyyy-mm-dd; coerce to Date
      v2 <- as.Date(v)
      if (is.na(v2)) return()  # ignore invalid edits
      df[i, j] <- v2
    } else {
      v2 <- suppressWarnings(as.numeric(v))
      if (is.na(v2)) return()
      df[i, j] <- v2
    }

    # Optional: re-sort after editing date
    df <- df[order(df$change_date), ]

    current(df)
  })

  # Delete selected rows
  # drop whichever rows the user has selected
  observeEvent(input$delete, {
    sel <- input$tbl_rows_selected
    if (length(sel) == 0) return()
    df <- current()
    df <- df[-sel, , drop = FALSE]
    current(df)
  })

  # switching the question back to "no" clears any rows already entered, so a
  # stale fare history can't silently feed the model
  observeEvent(input$has_fare_changes, {
    if (input$has_fare_changes == "no") {
      # clear your current fare-change table
      current(current()[0, , drop = FALSE])
      # optionally reset the add-row inputs too
      updateNumericInput(session, "new_prev", value = NA)
      updateNumericInput(session, "new_new",  value = NA)
      updateDateInput(session, "new_date", value = Sys.Date())
    }
  })

  # Normalizes the fare table for downstream use: an empty table becomes NULL,
  # which is what make_model_data_frame() expects when there is no fare history.
  fare_tbl <- reactive({
    req(current())

    fare_df <- current()

    if (nrow(fare_df) == 0){
      updated_fare_df <- NULL
    } else {
      updated_fare_df <- fare_df
    }

    updated_fare_df

  })


  # Show a preview of the input that was just uploaded
  # five-row preview of the upload, read-only
  output$input_data <- renderDT({
    req(processed_data())
    processed_data() |>
      datatable(rownames = FALSE,
                options = list(
                  pageLength = 5,                         # Sets default view to 5 rows
                  lengthChange = FALSE,                  # doesn't allow changing the length
                  searching = FALSE                     # doesn't allow searching
                ))
  })


  #### 3. GTFS UPLOAD ####

  # getting routes sf from gtfs
  # Parses the GTFS zip into one geometry per route. If the feed cannot be
  # read, the cause is logged and the reactive returns the error condition (it
  # does not signal it), so callers test with inherits(route_sf(), "error")
  # before using it.
  route_sf <- reactive({
    req(input$upload_routes) # Ensure a file is uploaded

    if (census_api_up() == FALSE){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "Unable to access Census API. Census data retrieval will not work."
        )
      )
    }

    routes <- input$upload_routes$datapath

    is_zip <- grepl("\\.zip$", tolower(routes))

    if (is_zip == FALSE){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "File must be a GTFS zip file (.zip)"
        )
      )
      return(NULL)
    }

    tryCatch(
      {
        get_gtfs_routes(routes)
      },
      error = function(e) {
        log_error("gtfs_upload", e, session, size_mb = round(input$upload_routes$size / 1024^2, 1))
        e
      }
    )

  })

  # display a message stating that the plot is rendering
  observe({
    showNotification(
      paste("Plotting routes. Please wait a moment."),
      type = "message",
      duration = 20
    )
  }) |>
    bindEvent(input$upload_routes)

  # getting the counties it touches
  # Counties the routes pass through. Drives both the map's background layer
  # and the state/county FIPS codes sent to tigris and tidycensus.
  county_sf <- reactive({
    req(!inherits(route_sf(), "error"))
    find_overlapping_counties(route_sf())
  })

  # once someone uploads the gtfs,
  # On a successful upload, draw the map and reveal the API key input and the
  # Census pull button. These are rendered here rather than defined statically
  # so they can't be clicked before a valid feed exists.
  observeEvent(input$upload_routes, {
    req(!inherits(route_sf(), "error"))



    output$route_map <- renderLeaflet({
      make_route_leaflet(route_sf(),county_sf())
    })

    output$acs_description <- renderUI({
      tagList(
        markdown("
Your transit routes and the counties they cross are displayed to the right.
If these are the routes and counties you expected, you are ready for the next step.
    "),
        if (has_server_census_key) {
          markdown("Click **Get Census Data** to retrieve census data.")
        } else {
          tagList(
            markdown("Input your census API key to get census data."),
            tags$p(
              "Need an API key? ",
              tags$a(
                href = "https://api.census.gov/data/key_signup.html",
                target = "_blank",
                rel = "noopener noreferrer",
                "click here"
              )
            )
          )
        }
      )
    })

    # With a shared server key there is nothing for the user to enter, so the
    # key input and submit button are not rendered at all.
    output$api_key_placeholder <- renderUI({
      if (has_server_census_key) return(NULL)
      passwordInput("api_key", "Census API Key", placeholder = "40-character key")
    })

    output$api_button_placeholder <- renderUI({
      if (has_server_census_key) return(NULL)
      actionButton("submit_key", "Submit API Key")
    })

    # Once finished, render the button to pull acs data
    output$acs_button_placeholder <- renderUI({
      input_task_button("get_acs", "Get Census Data")
    })


  })


  observe({
    # only attempt this once we have ridership data and a valid route/county pull
    req(processed_data())

    cs <- tryCatch(county_sf(), error = function(e) NULL)

    if (is.null(cs)) {
      gas(NULL)
      return()
    } else if (nrow(cs) == 0){
      gas(NULL)
      return()
    }

    df <- processed_data()
    start_year <- min(df$year)
    start_month <- df$month[df$year == start_year] |> min()

    end_year <- max(df$year)
    end_month <- df$month[df$year == end_year] |> max()

    # Without an EIA key there is nothing to ask for. The model does not use
    # gas price then.
    if (!nzchar(api_key)) {
      gas(NULL)
      return()
    }

    reg_code <- get_eia_region_code(cs)

    gas_task$invoke(
      list(start_month = start_month, start_year = start_year,
           end_month = end_month, end_year = end_year,
           api_key = api_key, region = reg_code, product = "EPM0"),
      generation = inputs_generation()
    )
  })

  # The gas prices arrived (or the request failed). The priority makes this
  # observer run before the observer that fits the default model, which waits
  # for the gas prices.
  observeEvent(gas_task$result(), priority = 10, {
    result <- gas_task$result()

    if (is_stale(result)) return()

    if (!result$ok) {
      log_error("gas_prices", result$message, session)
      showNotification(
        "Gas price data is not available at this time. The model will not use gas price.",
        type = "warning",
        duration = 8
      )
      gas(NULL)
      return()
    }

    gas(result$value)
  })


  # check to make sure it is a good file
  observe({
    req(route_sf())

    if (inherits(route_sf(), "error")){

      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "Unable to process file. Make sure it is a valid GTFS-formatted file.",
          error_detail(route_sf())
        )
      )

    }
  }) |>
    bindEvent(input$upload_routes)

  # --- Census retrieval -----------------------------------------------------
  # The longest-running step in the app. Validates the API key, checks that the
  # ridership and GTFS route IDs agree, then runs the full geography pipeline
  # inside a progress bar.
  ##### GET AND PREPARE CENSUS DATA #####

  # Pre-seeded with the shared server key when one is configured, so the
  # validation step below is skipped entirely.
  key_rv <- reactiveVal(if (has_server_census_key) server_census_key else NULL)

  # Validates the key with one cheap, known-good query before accepting it, so
  # a typo is caught here rather than midway through the expensive pull.
  # also creates a variable showing the validation to use in a later check
  api_is_valid <- reactiveVal(if (has_server_census_key) TRUE else NULL)
  observeEvent(input$submit_key, {

    k <- trimws(input$api_key)
    req(nzchar(k))

    # validate api key with a cheap call before accepting it
    test <- tryCatch({
      setTimeLimit(cpu = 10, elapsed = 10, transient = TRUE)
      tidycensus::get_acs(geography = "state", variables = "B01003_001",
                          year = 2022, state = "TN", key = k)
      }, error = function(e) e,
      finally = setTimeLimit()
    )

    if (inherits(test, "error")) {
      log_error("census_key", test, session)
      key_rv(NULL)
      showNotification("Invalid API key — check it and try again.", type = "error")
      api_is_valid(FALSE)
    } else {
      key_rv(k)
      showNotification("API key accepted.", type = "message")
      api_is_valid(TRUE)
    }
  })


  observeEvent(input$get_acs, {


    if (is.null(input$upload_data)){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "It looks like you have not uploaded your ridership data. Cannot retrieve census data without ridership data."
        )
      )

      return()
    } else if(data_check() == FALSE){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "It looks like there is something wrong with your ridership data. Cannot retrieve census data without proper ridership data."
        )
      )
      return()
    }


    if (is.null(api_is_valid())){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "You must submit your API key before retrieving census data."
        )
      )
      return()
    } else if (api_is_valid() == FALSE){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "You must input a valid census API key before retrieving data. You can get a free API key on the census website. https://api.census.gov/data/key_signup.html"
        )
      )
      return()
    }


    # The spreadsheet and the GTFS feed must name routes identically, otherwise
    # the ACS data could never be joined to ridership. Block if they disagree.
    excel_routes <- unique(processed_data()$route_id)
    gtfs_routes <- unique(route_sf()$route_id)

    if (all(excel_routes %in% gtfs_routes) == FALSE){
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "All route_id values from ridership data must be present
          in GTFS data, but some of your route IDs are not the same.
          Make sure you have the correct GTFS file and that it is naming
          the routes the same way you name them in your ridership file."
        )
      )
      return()
    }


    req(data_check() == TRUE)
    req(api_is_valid() == TRUE)

    vrm_data <- processed_data()

    year_start <- min(vrm_data$year, na.rm = T)
    month_start <- vrm_data |>
      dplyr::filter(year == year_start) |>
      dplyr::pull(month) |>
      min(na.rm = TRUE)
    month_start <- paste0(year_start, "-", month_start)


    year_end <- max(vrm_data$year, na.rm = T)
    month_end <- vrm_data |>
      dplyr::filter(year == year_end) |>
      dplyr::pull(month) |>
      max(na.rm = TRUE)
    month_end <- paste0(year_end, "-", month_end)

    # This prevents it from looking for ACS data above the years it is availabl.
    # max_acs_year is created earlier in the script to record the max acs year availabe.
    if(year_end > max_acs_year){
      year_end_val <- max_acs_year
    } else {
      year_end_val <- year_end
    }


    route_geom  <- route_sf()
    county_info <- county_sf()

    year_vals <- (year_start-1):year_end_val

    if (year_start >= max_acs_year){
      year_vals <- (max_acs_year - 1):year_end_val
    }

    # prepare_census_data() runs the geography pipeline in a worker process.
    # This observer returns at once, and the observer below handles the result.
    showNotification(
      "Getting Census data. This can take one to two minutes.",
      id = "census_progress",
      type = "message",
      duration = NULL
    )

    census_task$invoke(
      list(route_geom  = route_geom,
           county_info = county_info,
           years       = year_vals,
           start_month = month_start,
           end_month   = month_end,
           key         = key_rv()),
      generation = inputs_generation()
    )
  })

  # The Census data arrived (or a step failed). A step that fails gives a
  # result with the step name and the cause. The cause goes to the server log
  # and to the user, and the session continues.
  observeEvent(census_task$result(), {
    removeNotification("census_progress")
    result <- census_task$result()

    if (is_stale(result)) {
      log_info("census", "Result discarded: the uploaded files changed during the request", session)
      return()
    }

    if (!result$ok) {
      # an error that is not from a known step has the function name as its step
      step <- if (identical(result$step, "prepare_census_data")) "census" else result$step
      error <- step_error(step, result$message)
      log_error(step, error, session)
      showModal(census_error_modal(error, has_server_census_key))
      return()
    }

    # keep the finished ACS data and move the user on to Model Creation
    acs_data(result$value)

    ok_to_run_model(TRUE)
    bslib::nav_select("main_nav", "pan_4")
  })



  # move on to the next page
  observeEvent(input$skip_gtfs, {
    showModal(modalDialog(
      title = "Skip Census Retrieval",
      "This skips waiting for census data retrieval from the API,
      therefore your model will only be created using data you have input.",
      footer = tagList(
        modalButton("Cancel"),
        actionButton("confirm_skip", "OK", class = "btn-primary")
      )
    ))
  })

  # move on to the next page
  observeEvent(input$confirm_skip, {
    removeModal()
    acs_data(NULL)
    ok_to_run_model(TRUE)
    bslib::nav_select("main_nav", "pan_4")
  })

  #### 4. MODEL CREATION ####
  # get first model after user inputs the files
  # The default model: every available variable is offered to
  # fit_default_model(), which prunes back to a 10% significance threshold.
  # The named vector below is the full candidate set, with display labels as
  # names. The model is fitted in a worker process each time its inputs change.
  #
  # The fit waits until the gas price request is complete. A fit without gas
  # price would be replaced when the prices arrive, possibly after the user
  # selected it.
  model_generation <- reactiveVal(0)
  observe({
    req(input$upload_data$datapath)
    req(ok_to_run_model())
    req(!identical(gas_task$status(), "running"))

    vars <- c("[VRM]" = "log_vrm",
              "[Month]" = "factor(month)",
              "[Year]" = "year_cent",
              "[Year Squared]" = "year_cent^2",
              "[Bus Rapid Transit]" = "brt",
              "[Adult Base Fare]" = "log_fare")

    if (!is.null(gas())){
      vars <- c(vars,
                "[Gas Price]" = "log_gas_price")
    }

    if (!is.null(acs_data())){
      vars <- c(vars,
                "[Total Workers]" = "log_workers_16_over",
                "[% No Vehicle Households]" = "log_perc_hshlds_noveh",
                "[% Workers Below Federal Poverty Line]" = "log_below_fpl",
                "[% Commuting by Car]" = "log_perc_car",
                "[% Commuting by Taxi]" = "log_perc_taxicab",
                "[% Work From Home]" = "log_perc_wfh",
                "[% Female Workers]" = "log_perc_female",
                "[% Workers Between 100-149% of Federal Poverty Level]" = "log_fpl_100_150",
                "[% Workers in Renter Occupied Housing Units]" = "log_perc_renter_occupied",
                "[Labor Participation Rate]" = "log_labor_part_rate",
                "[Unemployment Rate]" = "log_unemp_rate")
    }

    vars <- c(vars, addnl_vars())

    # Each fit has a number. Only the result of the newest fit is used: a fit
    # that starts while another one runs waits for it, and the result of the
    # earlier fit is then for old inputs.
    generation <- isolate(model_generation()) + 1
    model_generation(generation)

    model_task$invoke(
      list(
        data_xlsx = processed_data(),
        acs_data = acs_data(),
        gas_data = gas(),
        variables = vars,
        fare_df = fare_tbl()
      ),
      generation = generation
    )
  })

  # a model that cannot be fitted goes to the server log one time
  observeEvent(model_task$result(), {
    result <- model_task$result()
    if (!result$ok) log_error(result$step, result$message, session)
  })

  # The default model. While the worker fits it, this reactive is silent (as
  # with req()), so the outputs that use it stay empty.
  first_model <- reactive({
    req(input$upload_data$datapath)
    req(ok_to_run_model())

    result <- model_task$result()
    req(identical(result$generation, model_generation()))
    validate(need(result$ok, paste("Unable to create the model:", result$message)))
    result$value
  })

  # Renders the default model's coefficient table: raw names swapped for
  # readable labels, stars appended by significance, and rows shaded green to
  # yellow by p-value. The numeric pval helper column is hidden at the end.
  output$tbl_mod_stepwise <- render_gt({
    req(first_model())

    created_model <- first_model() # first model

    name_key <- c("VRM" = "log_vrm",
                  "February" = "factor(month)2",
                  "March" = "factor(month)3",
                  "April" = "factor(month)4",
                  "May" = "factor(month)5",
                  "June" = "factor(month)6",
                  "July" = "factor(month)7",
                  "August" = "factor(month)8",
                  "September" = "factor(month)9",
                  "October" = "factor(month)10",
                  "November" = "factor(month)11",
                  "December" = "factor(month)12",
                  "Year" = "year_cent",
                  "Year Squared" = "I(year_cent^2)",
                  "Gas Price" = "log_gas_price",
                  "Total Workers" = "log_workers_16_over",
                  "% No Vehicle Households" = "log_perc_hshlds_noveh",
                  "% Workers Below Federal Poverty Line" = "log_below_fpl",
                  "% Commuting by Car" = "log_perc_car",
                  "% Commuting by Taxi" = "log_perc_taxicab",
                  "% Work From Home" = "log_perc_wfh",
                  "% Female Workers" = "log_perc_female",
                  "% Workers Between 100-149% of Federal Poverty Level" = "log_fpl_100_150",
                  "% Workers in Renter Occupied Housing Units" = "log_perc_renter_occupied",
                  "Labor Participation Rate" = "log_labor_part_rate",
                  "Unemployment Rate" = "log_unemp_rate",
                  "Is Bus Rapid Transit" = "brt",
                  "Fare" = "log_fare",
                  addnl_vars())

    var_table <- data.frame("Variable" = names(name_key),
                            "vars" = unname(name_key))

    coef_table <- data.frame("vars" = names(created_model$coefficients),
                             "Coef" = round(created_model$coefficients,3),
                             "P.value" = round(fixest::pvalue(created_model), 3))

    table <- coef_table |>
      left_join(var_table, by = "vars") |>
      select("Variable", "Coef", "P.value")

    table <- table |>
      mutate(pval = P.value) |>
      mutate(P.value = as.character(P.value)) |>
      mutate(P.value = case_when(
        P.value <= 0.1 & P.value > 0.05  ~ paste0(P.value, "*"),
        P.value <= 0.05 & P.value > 0.01  ~ paste0(P.value, "**"),
        P.value <= 0.01  ~ paste0(P.value, "***"),
        TRUE ~ P.value
      ))

    table |>
      select("Variable", "Coef", "P.value", "pval") |>
      gt() |>
      # when it is above 10% threshold
      tab_style(
        style = cell_fill(color = "#FEFFEB"),
        locations = cells_body(rows = pval > 0.1)
      ) |>
      # when it is below 10% but above 5% threshold
      tab_style(
        style = cell_fill(color = "#FFFFFF"),
        locations = cells_body(rows = pval <= .1 & P.value > .05)
      ) |>
      # when it is below 5% but above 1% threshold
      tab_style(
        style = cell_fill(color = "#F2FFF9"),
        locations = cells_body(rows = pval <= .05 & P.value > .01)
      ) |>
      # when it is below 1% threshold
      tab_style(
        style = cell_fill(color = "#E6FFF2"),
        locations = cells_body(rows = pval <= .01)
      ) |>
      cols_hide(columns = pval) |>
      tab_source_note(source_note = "* p < 0.1") |>
      tab_source_note(source_note = "** p < 0.05") |>
      tab_source_note(source_note = "*** p < 0.01")
  })

  # Create the proxy handle for the output table
  # Proxy handle created for in-place table updates. Not currently used; the
  # table is re-rendered rather than patched.
  proxy <- dataTableProxy("tbl_mod_stepwise")


  # Once the first model is made, populate the variable picker on tab 4 with every
  # candidate variable, pre-selecting the ones the default model kept. Month
  # dummies and the squared year term are collapsed back to their formula form
  # ("factor(month)", "year_cent^2") so the selection round-trips correctly.
  observeEvent(first_model(),
               {
                 variables_used <- names(first_model()$coefficients) #first model

                 all_vars <- c("[VRM]" = "log_vrm",
                           "[Month]" = "factor(month)",
                           "[Year]" = "year_cent",
                           "[Year Squared]" = "year_cent^2",
                           "[Bus Rapid Transit]" = "brt",
                           "[Adult Base Fare]" = "log_fare")

                 if (!is.null(gas())){
                   all_vars <- c(all_vars,
                             "[Gas Price]" = "log_gas_price")
                 }

                 if (!is.null(acs_data())){
                   all_vars <- c(all_vars,
                             "[Total Workers]" = "log_workers_16_over",
                             "[% No Vehicle Households]" = "log_perc_hshlds_noveh",
                             "[% Workers Below Federal Poverty Line]" = "log_below_fpl",
                             "[% Commuting by Car]" = "log_perc_car",
                             "[% Commuting by Taxi]" = "log_perc_taxicab",
                             "[% Work From Home]" = "log_perc_wfh",
                             "[% Female Workers]" = "log_perc_female",
                             "[% Workers Between 100-149% of Federal Poverty Level]" = "log_fpl_100_150",
                             "[% Workers in Renter Occupied Housing Units]" = "log_perc_renter_occupied",
                             "[Labor Participation Rate]" = "log_labor_part_rate",
                             "[Unemployment Rate]" = "log_unemp_rate")
                 }

                 all_vars <- c(all_vars, addnl_vars())

                 if (!is.null(fare_tbl())){
                   all_vars <- c(all_vars, "[Adult Base Fare]" = "log_fare")
                 }

                 if (TRUE %in% grepl("month",variables_used)){
                   new_selected <- c(variables_used[grepl("month",variables_used) == FALSE], "factor(month)")
                 } else{
                   new_selected <- variables_used
                 }
                 if (TRUE %in% grepl("year_cent^2",new_selected,fixed = TRUE)){
                   new_selected <- c(new_selected[grepl("year_cent^2",new_selected,fixed = TRUE) == FALSE], "year_cent^2")
                 }

                 new_vars <- all_vars[all_vars %in% new_selected]

                 updateSelectizeInput(inputId = "variables_forced",
                                      choices = all_vars,
                                      selected = new_vars)

               })

  observeEvent(input$variables_forced,{

    selected <- input$variables_forced

    if(!"log_vrm" %in% selected){
      updateSelectizeInput(inputId = "variables_forced",
                           selected = c(input$variables_forced, "[VRM]" = "log_vrm"))
      showNotification(
        paste("VRM must be present in the model"),
        type = "message",
        duration = 2
      )
    }

  }, ignoreNULL = FALSE)

  # value to make sure the model has been run
  # Left over from an earlier two-model flow; model_forced() is now the source
  # of truth for whether a custom model exists.
  model_ran <- reactiveVal(FALSE)

  model_forced <- reactiveVal(NULL)



  # Fits the user's hand-picked specification with no stepwise elimination.
  observeEvent(input$run_model_forced,
               ignoreNULL = TRUE,
               {
                 if(is.null(input$upload_data$datapath)){
                   showNotification(
                     paste("Please upload ridership data first"),
                     type = "message",
                     duration = 2
                   )
                 }

                 if(good_data() == FALSE){
                   showNotification(
                     paste("Please upload properly formatted ridership data first"),
                     type = "message",
                     duration = 2
                   )
                 }

                 req(good_data() == TRUE)
                 req(input$upload_data$datapath)

                 forced_model_task$invoke(
                   list(data_xlsx = processed_data(),
                        acs_data = acs_data(),
                        gas_data = gas(),
                        variables = input$variables_forced,
                        fare_df = fare_tbl()),
                   generation = inputs_generation()
                 )
               })

  # The alternative model arrived (or could not be fitted).
  observeEvent(forced_model_task$result(), {
    result <- forced_model_task$result()

    if (is_stale(result)) return()

    if (!result$ok) {
      log_error(result$step, result$message, session)
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "Unable to create the alternative model with the selected variables.",
          error_detail(result$message)
        )
      )
      return()
    }

    model_forced(result$value)
  })


  # show the coefficients that were generated from regression model function
  # Same coefficient table treatment as the default model, for side-by-side
  # comparison on tab 4.
  output$tbl_mod_forced <- render_gt({
    req(model_forced())

    created_model <- model_forced()

    name_key <- c("VRM" = "log_vrm",
                  "February" = "factor(month)2",
                  "March" = "factor(month)3",
                  "April" = "factor(month)4",
                  "May" = "factor(month)5",
                  "June" = "factor(month)6",
                  "July" = "factor(month)7",
                  "August" = "factor(month)8",
                  "September" = "factor(month)9",
                  "October" = "factor(month)10",
                  "November" = "factor(month)11",
                  "December" = "factor(month)12",
                  "Year" = "year_cent",
                  "Year Squared" = "I(year_cent^2)",
                  "Gas Price" = "log_gas_price",
                  "Total Workers" = "log_workers_16_over",
                  "% No Vehicle Households" = "log_perc_hshlds_noveh",
                  "% Workers Below Federal Poverty Line" = "log_below_fpl",
                  "% Commuting by Car" = "log_perc_car",
                  "% Commuting by Taxi" = "log_perc_taxicab",
                  "% Work From Home" = "log_perc_wfh",
                  "% Female Workers" = "log_perc_female",
                  "% Workers Between 100-149% of Federal Poverty Level" = "log_fpl_100_150",
                  "% Workers in Renter Occupied Housing Units" = "log_perc_renter_occupied",
                  "Labor Participation Rate" = "log_labor_part_rate",
                  "Unemployment Rate" = "log_unemp_rate",
                  "Is Bus Rapid Transit" = "brt",
                  "Fare" = "log_fare",
                  addnl_vars())

    var_table <- data.frame("Variable" = names(name_key),
                            "vars" = unname(name_key))

    coef_table <- data.frame("vars" = names(created_model$coefficients),
                             "Coef" = round(created_model$coefficients,3),
                             "P.value" = round(fixest::pvalue(created_model), 3))


    coef_table <- coef_table |>
      mutate(pval = P.value) |>
      mutate(P.value = as.character(P.value)) |>
      mutate(P.value = case_when(
        P.value <= 0.1 & P.value > 0.05  ~ paste0(P.value, "*"),
        P.value <= 0.05 & P.value > 0.01  ~ paste0(P.value, "**"),
        P.value <= 0.01  ~ paste0(P.value, "***"),
        TRUE ~ P.value
      ))

    coef_table |>
      left_join(var_table, by = "vars") |>
      select("Variable", "Coef", "P.value", "pval") |>
      gt() |>
      # when it is above 10% threshold
      tab_style(
        style = cell_fill(color = "#FEFFEB"),
        locations = cells_body(rows = pval > 0.1)
      ) |>
      # when it is below 10% but above 5% threshold
      tab_style(
        style = cell_fill(color = "#FFFFFF"),
        locations = cells_body(rows = pval <= .1 & P.value > .05)
      ) |>
      # when it is below 5% but above 1% threshold
      tab_style(
        style = cell_fill(color = "#F2FFF9"),
        locations = cells_body(rows = pval <= .05 & P.value > .01)
      ) |>
      # when it is below 1% threshold
      tab_style(
        style = cell_fill(color = "#E6FFF2"),
        locations = cells_body(rows = pval <= .01)
      ) |>
      cols_hide(columns = pval) |>
      tab_source_note(source_note = "* p < 0.1") |>
      tab_source_note(source_note = "** p < 0.05") |>
      tab_source_note(source_note = "*** p < 0.01")
  })

  # Whichever model the user commits to; everything downstream reads this.
  selected_model <- reactiveVal(NULL)

  # "Continue With This Model" under the default model
  observeEvent(input$use_this_model_button, {
    req(first_model())

    m <- isolate(first_model())

    selected_model(m)

    bslib::nav_select("main_nav", "pan_5")
  })

  # "Continue With This Model" under the alternative model
  observeEvent(input$use_this_model_button_forced, {
    fm <- isolate(model_forced())
    req(fm)
    selected_model(fm)
    bslib::nav_select("main_nav", "pan_5")
  })


  #### 5. REVIEW MODEL ####
  # Coefficient sanity check, colored red for impossible signs and yellow for
  # questionable ones.
  output$coefficients_review <- render_gt({
    req(!is.null(selected_model()))
    check_coefficients(selected_model(),addnl_vars())
  })


  ##### BRT CHANGES CODE #####


  # add inputs for a brt change
  # Builds the BRT entry inputs on demand. The route choices come from the
  # uploaded ridership data so the user can only pick routes that exist.
  observeEvent(input$brt_question, {

    if (input$brt_question == "yes"){

      # render the date input
      output$brt_date <- renderUI({
        dateInput(
          inputId = "brt_change_date",
          label = "Date of change",
          value = Sys.Date(),
          min = Sys.Date() - 10000,
          max = Sys.Date() + 10000,
          width = "150px")
      })

      input_df <- processed_data()
      routes <- input_df$route_id

      if (!is.null(routes)){
        route_list <- as.list(routes)
      } else{
        route_list <- list("no","routes","found")
      }

      output$brt_routes <- renderUI({
        selectizeInput(
          "select_brt_routes",
          "Routes converted to BRT",
          route_list,
          multiple = TRUE,
          width = "200px"
        )
      })


    } else{
      # render the date input
      output$brt_date <- renderUI({
        ""
      })

      output$brt_routes <- renderUI({
        ""
      })



    }

  })


  ### COPIED AI RESPONSE FOR BRT STUFF ###

  # Current agency working table
  # --- BRT conversion table (tab 5) ----------------------------------------
  # Same add/edit/delete pattern as the fare table. Multiple routes sharing one
  # conversion date are stored as a single comma-separated string and split back
  # out in brt_tbl() below.
  current_brt <- reactiveVal(
    data.frame(
      change_date_brt = as.Date(character()),
      routes_brt = character(),
      stringsAsFactors = FALSE
    )
  )

  observeEvent(input$add_brt, {
    req(input$brt_change_date)
    req(!is.na(input$select_brt_routes))

    df <- current_brt()
    df <- rbind(df, data.frame(
      change_date_brt = as.Date(input$brt_change_date),
      routes_brt   = paste(as.character(input$select_brt_routes), collapse = ","),
      stringsAsFactors = FALSE
    ))

    # Optional: keep sorted by date
    df <- df[order(df$change_date_brt), ]

    current_brt(df)
  })

  # Render current_brt table (editable)
  output$tbl_brt <- renderDT({
    datatable(
      current_brt(),
      rownames = FALSE,
      selection = "multiple",
      editable = list(target = "cell", disable = list(columns = NULL)),
      options = list(dom = "t", paging = FALSE)
    )  |>
      formatStyle('change_date_brt', backgroundColor = 'lightgrey') |>
      formatStyle('routes_brt', backgroundColor = 'lightgrey')
  })

  # Apply cell edits from DT to current_brt()
  observeEvent(input$tbl_brt_cell_edit, {
    info <- input$tbl_brt_cell_edit
    df <- current_brt()

    i <- info$row
    j <- info$col + 1
    v <- info$value

    colname <- names(df)[j]

    if (colname == "change_date_brt") {
      # Expect yyyy-mm-dd; coerce to Date
      v2 <- as.Date(v)
      if (is.na(v2)) return()  # ignore invalid edits
      df[i, j] <- v2
    }

    # Optional: re-sort after editing date
    df <- df[order(df$change_date_brt), ]

    current_brt(df)
  })

  # Delete selected rows
  observeEvent(input$delete_brt, {
    sel <- input$tbl_brt_rows_selected
    if (length(sel) == 0) return()
    df <- current_brt()
    df <- df[-sel, , drop = FALSE]
    current_brt(df)
  })

  observeEvent(input$brt_question, {
    if (input$brt_question == "no") {
      # clear your current_brt fare-change table
      current_brt(current_brt()[0, , drop = FALSE])
      # optionally reset the add-row inputs too
      updateDateInput(session, "brt_change_date", value = Sys.Date())
    }
  })



  # Expands the comma-separated route strings into one row per route-date pair,
  # which is the shape forecast_ridership() expects. Returns NULL when empty.
  brt_tbl <- reactive({
    req(current_brt())

    brt_df <- current_brt()

    if (nrow(brt_df) == 0){
      updated_brt_df <- NULL
    } else {
      df_list <- list()
      for (row_num in 1:nrow(brt_df)){
        new_df <- data.frame(change_date_brt = brt_df$change_date_brt[[row_num]], routes_brt = unlist(strsplit(brt_df$routes_brt[[row_num]],",")))
        df_list[[row_num]] <- new_df
      }

      updated_brt_df <- bind_rows(df_list)
    }

    updated_brt_df

  })



  # Builds the list of literature elasticities the user may substitute for
  # their own estimates. VRM is always offered; gas, fares, and BRT appear only
  # when relevant to the chosen model or the user's stated plans.
  forced_coef_choices <- reactive({
    req(input$brt_question)
    req(input$fare_question)
    req(selected_model())

    coefs <- coef(selected_model())

    choices <- c("VRM (0.45)" = "vrm")
    if ("log_gas_price" %in% names(coefs)){
      choices <- c(choices, "Gas Price (0.15)" = "gas")
    }

    if ("log_fare" %in% names(coefs) | input$fare_question == "yes"){
      choices <- c(choices, "Fares (-0.3)" = "fares")
    } else{
      choices <- choices[!choices %in% "fares"]
    }

    # Note that the BRT coefficient is not an elasticity because BRT is a dummy variable.
    # This 0.26 value equates to a 30% increase in ridership which is
    # consistent with the literature
    if (input$brt_question == "yes"){
      choices <- c(choices, "BRT (0.26)" = "brt")
    } else{
      choices <- choices[!choices %in% "brt"]
    }

    choices |> as.list()

  })

  # Builds the list of literature elasticities the user may substitute for
  # their own estimates. VRM is always offered; gas, fares, and BRT appear only
  # when relevant to the chosen model or the user's stated plans.
  forced_coef_selected <- reactive({
    req(input$brt_question)
    req(input$fare_question)
    req(selected_model())

    coefs <- coef(selected_model())

    selected <- NULL

    if ("log_fare" %in% names(coefs) & input$fare_question == "yes"){
      selected <- selected
    } else if (input$fare_question == "yes"){
      selected <- c(selected, "fares")
    }

    # Note that the BRT coefficient is not an elasticity because BRT is a dummy variable.
    # This 0.26 value equates to a 30% increase in ridership which is
    # consistent with the literature
    if (input$brt_question == "yes"){
      selected <- c(selected, "brt")
    }

    selected |> as.list()

  })

  output$forced_coef_placeholder <- renderUI({
    checkboxGroupInput(
      inputId = "forced_coef_checkbox",
      label = "Common Coefficient Values",
      choices = forced_coef_choices(),
      selected = forced_coef_selected()
    )
  })


  # getting a vector with the final coefficients that will be used in the model
  # Merges the model's estimated coefficients with any literature values the
  # user chose to force. The `map` vector translates between the checkbox IDs
  # ("vrm", "gas") and the model's variable names ("log_vrm", "log_gas_price"),
  # then the estimated versions of the overridden variables are dropped and the
  # forced values appended in their place.
  final_coefs <- reactive({
    req(selected_model())

    if (is.null(input$forced_coef_checkbox)){
      final_coefs <- coef(selected_model())
    } else{
      updated_coefs <- input$forced_coef_checkbox

      new_coefs <- c(vrm = .45, gas = .15, fares = -0.3, brt = 0.26)
      new_coefs <- new_coefs[names(new_coefs) %in% updated_coefs]

      coefs_og <- coef(selected_model())

      # map coefs_og names -> new_coef names
      map <- c(log_vrm = "vrm",
               log_gas_price = "gas",
               log_fare = "fares",
               brt = "brt")
      new_names <- map[map %in% names(new_coefs)]
      names(new_coefs) <- names(new_names)

      # replace v2 values where mapping exists (and key exists in v1)
      idx <- !names(coefs_og) %in% names(new_coefs)
      final_coefs <- c(coefs_og[idx],new_coefs)
    }


    final_coefs

  })


  #### 6 FORECAST AND VIZUALIZATION ####

  # every route present in the uploaded ridership data
  routes <- reactive({
    req(input$upload_data$datapath)
    ridership_df <- processed_data()

    unique(ridership_df$route_id)
  })

  # the editable Low/Mid/High scenario table currently on screen
  v <- reactiveValues(data = NULL)

  # store saved scenarios (all routes)
  saved <- reactiveValues(by_route = NULL)

  # for overwrite confirmation workflow
  pending <- reactiveValues(routes_to_save = NULL, mode = NULL)

  # your full set of routes (replace routes() with your real source)
  all_routes <- reactive({
    req(routes())     # routes() should return a character vector of route ids/names
    routes()
  })

  # which routes already have saved scenarios
  saved_routes <- reactive({
    if (is.null(saved$by_route)) character(0) else sort(unique(saved$by_route$Route))
  })

  # remaining (unsaved) routes
  unsaved_routes <- reactive({
    setdiff(all_routes(), saved_routes())
  })

  # Use an observer to get the model they choose to use
  # and create a data frame for the forecasting inputs
  # Seeds the scenario table with one row per model variable and placeholder
  # assumptions of -1% / 2% / 5%, then moves to the Forecasting Inputs tab.
  observeEvent(input$proceed_to_forecast, {
    req(final_coefs())
    elasticities <- get_elasticity_variables(final_coefs(), addnl_vars())

    elast_table <- data.frame("Variable" = names(elasticities),
                              "Low" = "-1%",
                              "Mid" = "2%",
                              "High" = "5%")
    elast_table <- elast_table[,2:4]
    rownames(elast_table) <- names(elasticities)
    names(elast_table) <- c("Low Estimate","Mid Estimate","High Estimate")

    # Update the reactiveValues with the elasticities table
    v$data <- elast_table

    bslib::nav_select("main_nav", "pan_6")
  })

  # The route dropdown's contents depend on the mode: unsaved routes (plus an
  # "all remaining" shortcut) when adding, already-saved routes when overwriting.
  # NEW: keep the route dropdown updated based on mode and what's already saved
  observe({
    req(input$route_mode)

    if (input$route_mode == "new") {
      rem <- unsaved_routes()
      choices <- c("All remaining routes" = "__ALL_REMAINING__", rem)

      updateSelectInput(
        session, "route_selected",
        choices = choices,
        selected = "__ALL_REMAINING__"
      )

    } else { # overwrite mode
      existing <- saved_routes()
      choices <- c( "All saved routes" = "__ALL_SAVED__", existing)

      updateSelectInput(
        session, "route_selected",
        choices = choices,
        selected = if (length(existing)) existing[1] else "__ALL_SAVED__"
      )
    }
  })

  # 2. Render the table with editable = TRUE
  # The editable scenario grid. Users type values like "5%" directly into cells.
  output$dtScenarios <- renderDT({
    req(v$data)
    datatable(v$data, editable = 'cell', selection = 'none',
              options = list(
                dom = 't',         # Only show the Table (hides search, paging, etc.)
                paging = FALSE,    # Show all data at once
                ordering = FALSE,  # Disable column sorting
                searching = FALSE  # Remove the search box
              ))
  })

  # 3. Use a proxy to update the table without a full re-render
  proxy_scenarios <- dataTableProxy('dtScenarios')

  # 4. Observe the 'cell_edit' event
  # Writes an edited cell back into v$data and refreshes the table through the
  # proxy, avoiding a full re-render that would lose scroll position.
  observeEvent(input$dtScenarios_cell_edit, {
    info <- input$dtScenarios_cell_edit

    # Extract row and column
    i <- info$row
    j <- info$col
    k <- info$value

    # don't allow users to edit the column with the variable names
    if (j == 0){
      return()
    }

    v$data[i, j] <- DT::coerceValue(k, v$data[i, j])

    replaceData(proxy_scenarios, v$data, resetPaging = FALSE)
  })



  # helper that performs the save (overwrites only targeted routes)
  # Stamps the current scenario grid onto each target route and merges it into
  # the saved store, replacing any existing rows for those routes.
  save_routes <- function(routes_to_save) {
    base <- data.frame(
      Variable = rownames(v$data),
      as.data.frame(v$data, stringsAsFactors = FALSE),
      row.names = NULL
    )

    to_save <- do.call(rbind, lapply(routes_to_save, function(rt) cbind(Route = rt, base)))

    if (is.null(saved$by_route)) {
      saved$by_route <- to_save
    } else {
      saved$by_route <- subset(saved$by_route, !(Route %in% routes_to_save))
      saved$by_route <- rbind(saved$by_route, to_save)
    }
  }

  # Save button handler (with confirmation when overwriting)
  # Save handler. Overwriting existing routes requires an explicit confirmation
  # modal; saving to new routes happens immediately.
  observeEvent(input$save_route_scenario, {
    req(v$data, input$route_selected, input$route_mode)

    routes_to_save <- if (input$route_mode == "new") {
      if (identical(input$route_selected, "__ALL_REMAINING__")) unsaved_routes() else input$route_selected
    } else {
      if (identical(input$route_selected, "__ALL_SAVED__")) saved_routes() else input$route_selected
    }

    validate(need(length(routes_to_save) > 0, "No routes selected."))

    # Require confirmation for overwrite mode
    if (input$route_mode == "overwrite") {
      pending$routes_to_save <- routes_to_save
      pending$mode <- "overwrite"

      showModal(modalDialog(
        title = "Confirm overwrite",
        paste0(
          "You are about to overwrite saved scenarios for ",
          length(routes_to_save), " route(s):\n",
          paste(head(routes_to_save, 10), collapse = ", "),
          if (length(routes_to_save) > 10) ", ..." else ""
        ),
        footer = tagList(
          modalButton("Cancel"),
          actionButton("confirm_overwrite", "Yes, overwrite", class = "btn-danger")
        )
      ))
      return()
    }

    output$forecast_run_placeholder <- renderUI({
      input_task_button("buttonRun","Forecast Ridership")
    })

    # New routes mode: save immediately
    save_routes(routes_to_save)
  })

  # confirm overwrite
  observeEvent(input$confirm_overwrite, {
    removeModal()
    req(pending$routes_to_save)
    save_routes(pending$routes_to_save)
    pending$routes_to_save <- NULL
    pending$mode <- NULL
  })

  # view saved scenarios
  # running list of every route that now has saved assumptions
  output$dtSavedScenarios <- renderDT({
    req(saved$by_route)
    datatable(saved$by_route, options = list(pageLength = 25),
              rownames = FALSE)
  })


  # Clear saved scenarios so user can start over if they wish
  observeEvent(input$delete_scenarios, {
    saved$by_route <- NULL
  })


  #### RUNNING FORECASTS ####

  missing_forecasts <- reactiveVal(NULL)

  # The forecast run. This observer checks the saved scenarios and starts
  # forecast_saved_scenarios() in a worker process.
  #
  # If some routes have no saved scenario, the forecast still runs for the
  # routes that have one, and a dialog asks the user to confirm.
  observeEvent(input$buttonRun, {

    req(final_coefs())
    req(!is.null(v$data))
    req(saved$by_route)

    saved_predictions <- saved$by_route

    routes <- routes()

    if (length(unique(saved_predictions$Route)) < length(routes)){
      num_predicted_routes <- length(unique(saved_predictions$Route))
      num_total_routes <- length(routes)
      missing_routes <- paste(routes[!routes %in% unique(saved_predictions$Route)], collapse = ", ")
      msg <- paste0("Only ",num_predicted_routes, "/",num_total_routes," routes with scenarios.",
                    " Missing scenarios for the following routes: ",
                    missing_routes)
      showModal(modalDialog(
        title = "Missing Scenarios",
        msg,
        footer = tagList(
          modalButton("Back to scenario editor"),
          actionButton("confirm_forecast", "Forecast for current routes only", class = "btn-primary")
        )
      ))

      missing_forecasts(TRUE)
    } else{
      missing_forecasts(NULL)
    }

    forecast_task$invoke(list(
      coefs = final_coefs(),
      data_xlsx = processed_data(),
      acs_data = acs_data(),
      gas_data = gas(),
      saved_scenarios = saved_predictions,
      five_year = input$select_1_or_5 != "one"
    ))
  })

  # a forecast that fails goes to the server log and to the user
  observeEvent(forecast_task$result(), {
    result <- forecast_task$result()

    if (!result$ok) {
      log_error(result$step, result$message, session)
      showModal(
        modalDialog(
          title = "ERROR",
          easy_close = TRUE,
          "Unable to create the forecast.",
          error_detail(result$message)
        )
      )
    }
  })

  # The forecast. While the worker runs it, this reactive is silent (as with
  # req()), so the outputs that use it stay empty.
  forecast_df <- reactive({
    result <- forecast_task$result()
    validate(need(result$ok, paste("Unable to create the forecast:", result$message)))
    result$value
  })

  # Advances to the Visualization tab if all the routes have a forecast
  observeEvent(forecast_df(), {
    if (is.null(missing_forecasts())){
      bslib::nav_select("main_nav", "pan_7")
    }
  })

  # Advances to the Visualization tab if they confirm they are ok with
  # not forecasting everything
  observeEvent(input$confirm_forecast, {
    removeModal()
    bslib::nav_select("main_nav", "pan_7")
  })


  #### 7. VISUALIZATION PAGE ####
  observeEvent(forecast_df(), {

    # If possible, get routes as numbers to arrange
    # the routes in numerical order
    df <- forecast_df()

    # get the unique routes
    unique_routes <- unique(df$route_id)

    # convert routes to numeric. If they aren't numeric, they will become NA
    routes_as_numeric <- unique_routes |>
      as.numeric() |>
      suppressWarnings()

    # list which routes can't be converted to numeric
    na_routes <- unique_routes[which(is.na(routes_as_numeric))]

    # put the numbers in order
    routes_as_numeric <- routes_as_numeric |>
      sort()

    if (length(na_routes) == 1 & "all_routes" %in% na_routes){
      route_choices <- c("all_routes", routes_as_numeric)
    } else{
      route_names <- unique_routes[!unique_routes %in% "all_routes"]
      route_choices <- c("all_routes", route_names)
    }

    updateSelectInput(
      session, "input_route_to_plot",
      choices = route_choices,
      selected = "all_routes"
    )
  })

  # redraws whenever the user picks a different route from the dropdown
  output$viz_plot <- renderPlot({
    req(forecast_df())
    df <- forecast_df()
    plot_forecast(df, route = input$input_route_to_plot)
  }, res = 120)

  # go to the next tab when clicked
  observe({
    bslib::nav_select("main_nav", "pan_8")
  }) |>
    bindEvent(input$go_to_export)

  # Handle the ZIP download
  # One PNG per route, zipped without folder paths. A large agency has more
  # than 100 plots, which take many seconds to draw, so a worker process draws
  # them. The worker writes the zip to `file`, and the download starts when the
  # promise resolves.
  output$download_plots <- downloadHandler(
    filename = function() {
      paste0("ridership_plots_", Sys.Date(), ".zip")
    },
    content = function(file) {
      req(forecast_df())

      forecast_df <- forecast_df()

      promises::then(
        # forecast_df already holds the "all_routes" total
        run_in_worker("write_plots_zip", list(
          forecast_df = forecast_df,
          routes = unique(forecast_df$route_id),
          zipfile = file
        )),
        function(result) {
          if (!result$ok) {
            log_error("plots_zip", result$message, session)
            stop("Unable to create the plots: ", result$message)
          }
          invisible(NULL)
        }
      )
    },
    contentType = "application/zip"
  )


  #### 8. FINAL DOWNLOAD PAGE ####

  # the exact column set exported to CSV and Excel, documented on tab 8
  output_df <- reactive({
    forecast_df() |>
      select(route_id, year, month, avg_daily_upt, tot_weekday_upt, forecast, scenario, date)
  })

  # Show a preview of the output that is about to be downloaded
  # rounded preview of the export; rounding is display-only and does not
  # affect the downloaded files
  output$outputExample <- renderDT({
    req(forecast_df())
    output_df <- output_df()
    output_df |>
      mutate(avg_daily_upt = round(avg_daily_upt,1),
             tot_weekday_upt = round(tot_weekday_upt,1))
  })

  # Handle the csv download
  output$download_csv <- downloadHandler(
    filename = function() {
      paste("TRiP-forecasted-data-", Sys.Date(), ".csv", sep = "")
    },
    content = function(file) {
      write.csv(output_df(), file, row.names = FALSE)
    }
  )

  # Handle the xlsx download
  output$download_xlsx <- downloadHandler(
    filename = function() {
      paste("TRiP-forecasted-data-", Sys.Date(), ".xlsx", sep = "")
    },
    content = function(file) {
      write_xlsx(output_df(), file)
    }
  )

  invisible(NULL)
}
