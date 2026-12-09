# app_ui.R ----------------------------------------------------------------
# The complete user interface, built with bslib's page_navbar(). The app is a
# linear eight-step workflow; each nav_panel() below is one step, and the user
# is advanced through them programmatically by nav_select() calls in
# app_server() rather than by clicking the tabs directly.
#
#   1. Screening              - is this tool appropriate for the agency?
#   2. Ridership Data Upload  - .xlsx of monthly UPT and VRM, plus fare history
#   3. GTFS Upload            - route geometry, then pull Census data
#   4. Model Creation         - compare the default stepwise model to a custom one
#   5. Model Review           - sanity-check coefficients, set BRT and fare plans
#   6. Forecasting Inputs     - per-route Low / Mid / High scenario assumptions
#   7. Visualization          - forecast charts, download plots
#   8. Export                 - download the raw forecast data
#
# Every input and output ID here has a matching handler in app_server.R.

#' Application User Interface
#'
#' Builds the top-level UI. Not intended to be called directly; use
#' [run_app()] instead.
#'
#' The panel IDs are `"pan_1"` through `"pan_8"`, matching the eight workflow
#' steps listed in the file header. `app_server()` moves the user between them
#' with `bslib::nav_select("main_nav", "pan_n")` once each step's prerequisites
#' are satisfied.
#'
#' Several regions are rendered as `uiOutput()` placeholders rather than static
#' inputs, so that they only appear once the previous step has succeeded. These
#' include `screening_button_placeholder`, `rider_data_next_placeholder`,
#' `api_key_placeholder`, `api_button_placeholder`, `acs_button_placeholder`,
#' `forced_coef_placeholder`, `brt_date`, and `brt_routes`.
#'
#' @return A [shiny::tagList()] containing the full UI definition.
#'
#' @seealso [app_server()] for the corresponding server logic.
#'
#' @keywords internal
app_ui <- function() {
  # page_navbar() gives each step its own tab. id = "main_nav" is the handle
  # app_server() uses to drive navigation; selected = "pan_1" opens on Screening.
  bslib::page_navbar(
    id = "main_nav",
    title = "TRiP App",
    selected = "pan_1",
    theme = bslib::bs_theme(),

    # page_navbar() accepts only panels as direct children, so the page-wide
    # script and styles go in `header`.
    header = tags$head(
      # This JavaScript snippet should warn people before they refresh/close the page
      tags$script(HTML("
      window.addEventListener('beforeunload', function (e) {
        // Cancel the event as stated by the standard.
        e.preventDefault();
        // Chrome requires returnValue to be set.
        e.returnValue = '';
      });
    ")),

      # A proxy between the browser and the app (Cloudflare, for example)
      # closes a WebSocket that carries no data for some time, and that ends
      # the session. This message keeps the connection in use. The server
      # does nothing with it.
      tags$script(HTML("
      var TRIP_KEEPALIVE_MS = 25000;
      setInterval(function () {
        if (window.Shiny && Shiny.setInputValue && Shiny.shinyapp && Shiny.shinyapp.isConnected()) {
          Shiny.setInputValue('trip_keepalive', Date.now(), {priority: 'event'});
        }
      }, TRIP_KEEPALIVE_MS);
    ")),

      # Custom CSS for the amber warning box on the Screening tab. The classes
      # defined here are applied in the renderUI() for output$textWarn1.
      tags$style(HTML("\
      .screening-warning { border: 1px solid #e5b94f; border-radius: 6px; overflow: hidden; }\
      .screening-warning-header { background: #ffc107; color: #212529; font-weight: 700; padding: 10px 14px; }\
      .screening-warning-body { background: #fff8df; color: #212529; padding: 12px 14px; }\
      .screening-warning-body ul { margin: 0; padding-left: 20px; }\
    "))
    ),

    # STEP 1 -----------------------------------------------------------------
    # Three yes/no questions that flag conditions the model handles poorly: a
    # recent network redesign (history no longer describes current service), a
    # single dominant ridership generator, and recent rail investment. Answering
    # yes does not block the user; the continue button just changes to
    # "Continue Anyways".
    ##### 1. screening #####
    nav_panel(
      value = "pan_1",
      title = "1. Screening",
      grid_container(
        layout = c("area0 area1", "area0 area1"),
        row_sizes = c("1fr", "1fr"),
        col_sizes = c("1fr", "1fr"),
        gap_size = "10px",

        grid_card(
          area = "area0",
          card_header(
            markdown(mds = c(
              "The **TRiP App** was created to help small- to medium-sized transit agencies create short-term ridership forecasts.",
              "<br>",
              "<br>",
              "Please answer the following questions to see if this app is appropriate for your agency."
            ))
          ),
          card_body(
            radioButtons(
              "qRedesign",
              "Has your agency had a system redesign within the last three years?",
              choices = c("Yes" = "yes", "No" = "no"),
              selected = "no",
              width = "100%"
            ),
            radioButtons(
              "qUniversity",
              "Is a majority of your system ridership from a university or a single employer?",
              choices = c("Yes" = "yes", "No" = "no"),
              selected = "no",
              width = "100%"
            ),
            radioButtons(
              "qRail",
              "Does your city have light- or heavy-rail transit? If so, have there been any major rail transit investments in the last three years?",
              choices = c("Yes" = "yes", "No" = "no"),
              selected = "no",
              width = "100%"
            ),
            actionButton("compatibility_button", "Check Compatibility", class = "btn-primary")
          )
        ),

        grid_card(
          area = "area1",
          card_body(
            uiOutput("textWarn1"),
            uiOutput("screening_button_placeholder")
          )
        )
      )
    ),
    # STEP 2 -----------------------------------------------------------------
    # Left card explains the required .xlsx format; right card previews the parsed
    # upload and collects adult base fare change history. The fare table is only
    # shown when has_fare_changes == "yes" (conditionalPanel, evaluated in the
    # browser). Validation of the upload happens server-side.
    ##### 2. rider data #####
    nav_panel(
      value = "pan_2",
      title = "2. Ridership Data Upload",
      grid_container(
        layout = c(
          "area1 vrm",
          "area1 vrm"
        ),
        row_sizes = c(
          "1fr",
          "1fr"
        ),
        col_sizes = c(
          "1fr",
          "1fr"
        ),
        gap_size = "10px",
        grid_card(
          area = "vrm",
          card_body(
            div(
              style = "height: 375px; overflow-y: auto; width: 100%; max-width: 100%; overflow-x: auto; border: 1px solid #cccccc; border-radius: 4px; padding: 10px;",
              strong("Imported File Preview"),
              # preview of the parsed upload, so the user can confirm it read correctly
              DTOutput(outputId = "input_data", width = "98%")
            ),
            "Just one more question before creating your model for forecasting.",
            radioButtons(
              # gates the fare-change entry form below; fare history feeds log_fare
              # in make_model_data_frame()
              inputId = "has_fare_changes",
              label = "Have you changed your adult base fare in the past 5 years?",
              choices = c("No" = "no", "Yes" = "yes"),
              selected = "no",
              inline = TRUE
            ),
            conditionalPanel(
              condition = "input.has_fare_changes === 'yes'",
              h5("Inputting Changes to Adult Base Fare"),
              div(
                style = "display:flex; gap:.5rem; flex-wrap:wrap;",
                dateInput("new_date", "Date of change", width = "150px",
                          value = Sys.Date(),
                          min = Sys.Date() - 10000,
                          max = Sys.Date()),
                numericInput("new_prev", "Previous fare", value = NA, min = 0, step = 0.25, width = "150px"),
                numericInput("new_new", "New fare", value = NA, min = 0, step = 0.25, width = "150px")
              ),
              div(
                style = "display:flex; gap:.5rem; flex-wrap:wrap;",
                actionButton("add", "Submit fare change", class = "btn-primary"),
                "You may select a row from the table below if you want to delete it.",
                actionButton("delete", "Delete selected row in fare table", class = "btn-danger")
              )
            ),
            conditionalPanel(
              condition = "input.has_fare_changes === 'yes'",
              DTOutput("tbl")
            ),
            uiOutput(outputId = "rider_data_next_placeholder")
          )
        ),
        grid_card(
          area = "area1",
          card_body(
            "Upload a properly formatted excel or csv file with monthly weekday Unlinked Passenger Trips (UPT) and Vehicle Revenue Miles (VRM) for each route ",
            "(see example below for data format).",
            "Due to unusual ridership patterns during the COVID-19 pandemic, it is recommended that your data not go back past the year 2023.",
            # .xlsx only; parsed and validated by the processed_data() reactive
            fileInput("upload_data", "",
                      accept = c(".csv",".xlsx"),
                      width = "100%"),
            hr(),
            h5("Input Data Example"),

            # tableOutput(outputId = "example_input"),
            # static screenshot of the expected format, served from inst/app/www
            # via the resource path registered in .onLoad()
            tags$img(src = "www/dataexample.png",),
            "The uploaded data must match the format shown above.",
            "The column names must match exactly.",
            "If you have routes classified as Bus Rapid Transit (BRT), you may optionally add a brt column.",
            "The values in the route_id column must match the route ID in the GTFS files.",
            "If you have your own variables you would also like to model, you may add columns that contain positive integers. The model
          will transform any added variables using the natural logarithm. Therefore, if you add any variables,
            list actual values (not transformed values) and avoid putting 'log' in the column name."
          )
        )
      )
    ),

    # STEP 3 -----------------------------------------------------------------
    # GTFS upload plus the map that lets the user confirm the routes and counties
    # look right. The Census API key input and the "Get Census Data" button are
    # rendered as placeholders so they only appear after a valid feed is parsed.
    ##### 3. gtfs #####
    nav_panel(
      value = "pan_3",
      title = "3. GTFS Upload",
      grid_container(
        layout = c(
          "area1 plot1  ",
          "area1 plot1"
        ),
        row_sizes = c(
          "1fr",
          "1fr"
        ),
        col_sizes = c(
          "0.5fr",
          "1.5fr"
        ),
        gap_size = "10px",
        grid_card(
          area = "plot1",
          card_body(leafletOutput("route_map"))
        ),
        grid_card(
          area = "area1",
          card_header("Route Data Upload"),
          card_body(
            "Upload your agency's GTFS zip file.",
            actionLink("skip_gtfs", "Skip this step"),
            # GTFS zip; route_id values here must match those in the ridership file
            fileInput("upload_routes","GTFS Upload", accept = ".zip"),
            uiOutput(outputId = "acs_description"),
            uiOutput(outputId = "api_key_placeholder"),
            uiOutput(outputId = "api_button_placeholder"),
            uiOutput(outputId = "acs_button_placeholder")
          )
        )
      )
    ),
    # STEP 4 -----------------------------------------------------------------
    # Three columns: instructions and variable glossary on the left, the default
    # stepwise model in the middle, the user's custom model on the right. Each
    # model card has its own "Continue With This Model" button, which is how
    # selected_model() gets set.
    ##### 4. Create Model #####
    nav_panel(
      value = "pan_4",
      title = "4. Model Creation",
      card(
        full_screen = TRUE,
        card_body(
          grid_container(


            layout = c(
              "desc       model1 model2",
              "create_mod model1 model2",
              "create_mod model1 model2"
            ),
            row_sizes = c(
              "1.66fr",
              "0.67fr",
              "0.67fr"
            ),
            col_sizes = c(
              "550px",
              "1fr",
              "1fr"
            ),
            gap_size = "1rem",
            grid_card(
              style = "background-color: #f0f0f0;",
              area = "desc",
              card_body(
                markdown("
              *Once the data is uploaded, follow these steps to choose a
              linear regression model to forecast your ridership.*

              **View Default Model:** The default model will be displayed in the middle of the page.
              It was generated by the app using a
              backwards stepwise method (see note below). Note that significant variables are
              highlighted with darker shades of green (and given asterisks) for higher levels of significance.

              **Create Your Own Model:** The selection pane below contains every variable that is
              available to put in the model (see below for variable descriptions). The pre-selected variables
              are those belonging to the default model.
              You may click the selection pane to update which variables you want to test in the model.
              Note that VRM, Month, and Year variables are required to be selected.
              Once you have selected variables you want to see in the model, click the Create Alternative Model Button.

              **Compare Models:** The most recent model you created will be
              displayed next to the default model so you can compare your new model with
              the model the app created.

              **Choose Model:** You may continue with the model you have created,
              or you may choose to continue with the model that was created by the app.
              Select the model that you feel best reflects the variables affecting your
              local context.

              ***How to interpret the models:*** *A positive coefficient means an increase or presence of the
              variable is associated with an increase in UPT. A negative coefficient means an increase or presence of the
              variable is associated with a decrease in UPT. The magnitude of the coefficient
              indicates how much effect the variable has on the UPT.*

              ***p-value interpretation:***

              - *`No asterisk` (Light Yellow) = Not statistically significant.*

              - *`*` (White) = Statistically significant at a 90% confidence level.*

              - *`**` (Light Green) = Statistically significant at a 95% confidence level.*

              - *`***` (Darker Green) = Statistically significant at a 99% confidence level.*

              ***Note:*** *To produce the default model, the app creates a large
              model using every variable, and then
              iteratively removes the variables with the highest p-values
              until they all fall within a 10% confidence threshold.*

              **-- Variable Descriptions --**

              ***Provided by Agency***

              - *`VRM` Vehicle Revenue Miles (required in model)*

              - *`Month` (required in model)*

              - *`Year` (required in model)*

              - *`BRT` Bus Rapid Transit Designation (optional)*

              - *Additional variables uploaded by agency (optional)*

              ***Provided in the App***

              - *Gas price at the regional level (US Energy Information Administration)*

              - *Total workers 16 years and over (American Community Survey)*

              - *Percent of workers working from home (American Community Survey)*

              - *Percent of workers commuting by taxicab, motorcycle or other means (American Community Survey)*

              - *Percent of workers commuting by car (American Community Survey)*

              - *Percent of households with no vehicle available (American Community Survey)*

              - *Percent of workers who are below 100 percent of the poverty level (American Community Survey)*

              - *Percent of workers who are between 100 to 149 percent of the poverty level (American Community Survey)*

              - *Percent of workers who are female (American Community Survey)*

              - *Percent of workers in renter-occupied housing units (American Community Survey)*

              - *Labor force participation rate per census tract (American Community Survey)*

              - *Unemployment rate per census tract (American Community Survey)*
                       "
                )
              )
            ),
            grid_card(
              # style = "background-color: #f0f0f0;",
              area = "create_mod",
              card_body(
                # choices are populated server-side once the ACS data is available, and
                # pre-selected with whatever the default stepwise model retained
                selectizeInput(inputId = "variables_forced",
                               label = "Variable Selection",
                               choices = c("[VRM]" = "log_vrm"),
                               selected = c("[VRM]" = "log_vrm"),
                               multiple = TRUE,
                               width = "100%"
                ),
                div(
                  style = "display:flex; gap:.5rem; flex-wrap:wrap;",
                  input_task_button("run_model_forced", "Create Alternative Model")
                )
              )
            ),
            grid_card(
              area = "model2",
              card_header("Alternative Model Results"),
              card_body(
                input_task_button("use_this_model_button_forced", "Continue With This Model"),
                gt_output(outputId = "tbl_mod_forced")
              )
            ),
            grid_card(
              area = "model1",
              card_header("Default Model Results"),
              card_body(
                input_task_button("use_this_model_button", "Continue With This Model"),
                gt_output(outputId = "tbl_mod_stepwise")
              )
            )


          )
        )
      )
    ),
    # STEP 5 -----------------------------------------------------------------
    # Left: the coefficient table from check_coefficients(), colored for
    # implausible signs. Middle: forward-looking questions about BRT conversions
    # and fare increases, with a date/route entry table shown conditionally.
    # Right: optional checkboxes to override estimated coefficients with published
    # literature elasticities.
    ##### 5. Review Model #####
    nav_panel(
      value = "pan_5",
      title = "5. Model Review",
      grid_container(
        layout = c(
          "area0 area1 area2",
          "area0 area1 area2"
        ),
        row_sizes = c(
          "1fr",
          "1fr"
        ),
        col_sizes = c(
          "1fr",
          "1fr",
          "1fr"
        ),
        gap_size = "10px",
        grid_card(
          area = "area0",
          card_body(
            strong("Selected model"),
            gt_output("coefficients_review")
          ),
          card_body()
        ),
        grid_card(
          area = "area1",
          card_body(
            strong("Pre-forecasting questions"),
            radioButtons(
              # answering yes reveals the BRT date/route entry table and adds the BRT
              # option to the forced-coefficient checkboxes
              inputId = "brt_question",
              label = "In the next year, do you plan to convert any of your routes to BRT?",
              choices = list("No" = "no","Yes" = "yes"),
              selected = "no",
              inline = TRUE
            ),
            radioButtons(
              inputId = "fare_question",
              label = "In the next year, do you plan to change the adult base fare?",
              choices = list("No" = "no","Yes" = "yes"),
              selected = "no",
              inline = TRUE
            ),
            # uiOutput(outputId = "brt_question_placeholder"),
            conditionalPanel(
              condition = "input.brt_question === 'yes'",
              hr(),
              strong("Input BRT Changes"),
              "Please select the route and the approximate date that it will be converted to BRT",
              div(
                style = "display:flex; gap:.5rem; flex-wrap:wrap;",
                uiOutput(outputId = "brt_date"),
                uiOutput(outputId = "brt_routes"),
                div(
                  style = "display:flex; gap:.5rem; flex-wrap:wrap;",
                  actionButton("add_brt", "Submit BRT change", class = "btn-primary"),
                  "You may select a row from the table below if you want to delete it.",
                  actionButton("delete_brt", "Delete selected row in BRT table", class = "btn-danger")
                )
              )
            ),
            conditionalPanel(
              condition = "input.brt_question === 'yes'",
              DTOutput("tbl_brt")
            )
          ),
          card_body(),
          card_body()
        ),
        grid_card(
          area = "area2",
          card_body(
            markdown(
              "Research has cited the following elasticities for the coefficients below.
          If you would prefer to replace or add these coefficients to your model, you can check the corresponding boxes.
          ***Only replace a coefficient if you have good reason to believe the
          coefficient listed below is a better representation of your local
          context than the calculated coefficient.***"
            ),
            uiOutput(outputId = "forced_coef_placeholder"),
            "If you have reviewed the coefficients, added any forced coefficients you wanted, and decided this is the model you want to use, click the button below.",
            actionButton(
              # locks in final_coefs() and builds the scenario table on the next tab
              inputId = "proceed_to_forecast",
              label = "Proceed to Forecasting",
              class = "btn-primary"
            )
          ),
          card_body(),
          card_body()
        )
      )
    ),
    # STEP 6 -----------------------------------------------------------------
    # Scenario entry. The editable table on the lower left holds Low/Mid/High
    # annual percent changes for each model variable; the route selector and Save
    # button assign that set of assumptions to one route, to all unsaved routes, or
    # over routes already saved. Saved assumptions accumulate in the table on the
    # right, and "Run Forecasts" triggers forecast_ridership().
    ##### 6. Forecasting #####
    nav_panel(
      value = "pan_6",
      title = "6. Forecasting Inputs",
      grid_container(
        layout = c(
          "instr area1",
          "area0 area1"
        ),
        row_sizes = c(
          ".6fr",
          "1.4fr"
        ),
        col_sizes = c(
          "1fr",
          "1fr"
        ),
        gap_size = "10px",
        grid_card(
          style = "background-color: #f0f0f0;",
          area = "instr",
          card_body(
            markdown("
          **Scenario Estimation:** Estimate three scenarios based on
          realistic assumptions of the direction of each variable (growth/decline)
          and the magnitude of the expected annual percent change in each variable.
          For example:

          - *Low Estimate* might represent a scenario with small decreases in Vehicle Revenue Miles (VRM) and other variables.

          - *Mid Estimate* might represent a status quo scenario with no changes in VRM and minimal changes in other variables.

          - *High Estimate* might represent a large increase in VRM and changes in other variables.

          In many cases, the same set of scenarios will apply to all the routes, but there are
          some cases where individual routes will have different scenarios
          (e.g., you know one route will double its service but the rest will stay the same).

          In the case where all your routes have the same scenarios, you can select \"*All remaining routes*\" and click save.
          This will save the same scenario estimates for each route.

          If some of your routes will have different scenarios, it is easiest to make those estimates first,
          save those routes, and then make the scenario estimates that will apply to \"*All remaining routes*\".

          **Existing Routes Overwrite:** You may overwrite any of the saved routes if you need to make adjustments.
          Note that some users first create general scenarios and apply it to each route.
          Then they go back and overwrite the few routes that have different estimates.
                   ")
          )
        ),
        grid_card(
          area = "area0",
          card_body(
            # DTOutput(outputId = "dtScenarios", width = "100%"),
            radioButtons(
              # controls whether Save applies to not-yet-saved routes or overwrites
              # routes that already have assumptions stored
              "route_mode",
              "Apply forecasting scenario to:",
              choices = c("Routes without existing forecast" = "new",
                          "Routes with existing forecast (overwrite saved forecasts)" = "overwrite"),
              selected = "new",
              inline = TRUE
            ),

            selectInput("route_selected", "Route", choices = NULL),

            actionButton("save_route_scenario", "Save", class = "btn-primary"),

            DTOutput("dtScenarios")
          )
        ),
        grid_card(
          area = "area1",
          card_body(
            # users can select whether they want a 5-year or a 1-year forecast
            selectInput(
              "select_1_or_5",
              label = "",
              choices = list("1-year forecast" = "one", "5-year forecast" = "five"),
              selected = "one"
            ),
            # runs the forecast; input_task_button disables itself while busy
            uiOutput(outputId = "forecast_run_placeholder"),
            # input_task_button("buttonRun","Forecast Ridership"),
            "The assumed scenarios for each route will be displayed below.
          Check your estimate values once more before proceeding ",
            actionLink("delete_scenarios", "Clear scenarios and start over"),
            # Show saved scenarios
            DTOutput("dtSavedScenarios")
          )
        )
      )
    ),
    # STEP 7 -----------------------------------------------------------------
    # Forecast chart for the selected route, plus a bulk download that zips one PNG
    # per route via get_files_to_zip().
    ##### 7. Visualize #####
    nav_panel(
      value = "pan_7",
      title = "7. Visualization",
      grid_container(
        layout = c(
          "area0 area1",
          "area0 area1"
        ),
        row_sizes = c(
          "1fr",
          "1fr"
        ),
        col_sizes = c(
          "0.5fr",
          "1.5fr"
        ),
        gap_size = "10px",
        grid_card(
          area = "area0",
          card_body(
            style = "display: flex; flex-direction: column; height: 100%;",
            selectInput(
              # populated from the forecast results after Run Forecasts completes
              inputId = "input_route_to_plot",
              label = "Choose a route to plot",
              choices = "Waiting for forecast..."
            ),
            downloadButton("download_plots", "Download Plots (.zip)", class = "btn-success"),
            input_task_button("go_to_export", "Export Forecast Data",style = "margin-top: auto;")
          )
        ),
        grid_card(area = "area1",
                  plotOutput("viz_plot") #,
                  # plotOutput("viz_plot_2")
        )
      )
    ),
    # STEP 8 -----------------------------------------------------------------
    # Preview of the raw forecast data with CSV and Excel download buttons, and a
    # data dictionary describing each exported column.
    ##### 8. Export #####
    nav_panel(
      value = "pan_8",
      title = "8. Export",
      grid_container(
        layout = c(
          "area1 area0",
          "desc area0"
        ),
        row_sizes = c(
          ".8fr",
          "1.2fr"
        ),
        col_sizes = c(
          "1fr",
          "1fr"
        ),
        gap_size = "10px",
        grid_card(
          area = "area0",
          card_body(
            strong("Raw Forecast Data"),
            DTOutput(outputId = "outputExample", width = "100%")
          )
        ),
        grid_card(
          area = "area1",
          card_body(
            "You can download the raw forecast data as either an Excel or a CSV file
          (see a description of each of the variables below).",
            downloadButton("download_csv", "Download as CSV"),
            downloadButton("download_xlsx", "Download as Excel")
          )
        ),
        grid_card(
          style = "background-color: #f0f0f0;",
          area = "desc",
          card_body(
            h5("Data Description"),
            markdown("
                   **route_id** = Route ID

                   **year** = Year

                   **month** = Month

                   **avg_daily_upt** = Average Weekday Unlinked Passenger Trips (UPT)

                   **tot_weekday_upt** = Average Weekday UPT multiplied by total weekdays in the month.

                   **forecast** = True/False indicating whether the value was forecasted or not.

                   **scenario** = The name of the scenario that the forecasted value belongs to. If it is not a forecasted value, it will be labeled *observed*.

                   **date** = Combined month and year in a date format for easier plotting.


                   ")
          )
        )
      )
    )
  )
}
