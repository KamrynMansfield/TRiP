## code to prepare `my_pkg_data` dataset goes here

# State Planes Data
load("inst/extdata/state_planes_crs.rda")

# US Counties Data
# The county layer is the Census cartographic boundary file (see
# ?find_overlapping_counties). The only copy is the one in R/sysdata.rda, so
# load it from there and save it again with the other data sets.
sysdata <- new.env()
load("R/sysdata.rda", envir = sysdata)
us_counties <- sysdata$us_counties

eia_region_df <- readr::read_csv("inst/extdata/eia_PADD_regions.csv")



usethis::use_data(state_planes_crs, us_counties, eia_region_df, overwrite = TRUE, internal = TRUE)

