# Installs the R packages that the TRiP package imports, and the system
# libraries they need. The Dockerfile runs this script.
#
# The package list comes from the Imports field of DESCRIPTION, so there is
# one list to maintain. gridlayout is not on CRAN. It is installed from a
# source archive of one commit, which gives the same code on each build and
# does not use the GitHub API (the API has a low rate limit for build servers).

gridlayout_commit <- "dc7d8912ae27e5393561dcc2b9bd637f3653ca09"

imports <- read.dcf("DESCRIPTION", fields = "Imports")[[1]]
packages <- trimws(strsplit(imports, ",")[[1]])
packages <- sub("\\s*\\(.*\\)$", "", packages) # remove version rules such as "(>= 2.0.0)"
packages <- setdiff(packages[nzchar(packages)], "gridlayout")

install.packages("pak")
pak::pkg_install(c(
  packages,
  paste0("url::https://github.com/rstudio/gridlayout/archive/", gridlayout_commit, ".tar.gz")
))

# Fail the build now if a package is missing, not when the app starts.
missing <- setdiff(c(packages, "gridlayout"), rownames(installed.packages()))
if (length(missing) > 0) {
  stop("Packages that did not install: ", paste(missing, collapse = ", "))
}
