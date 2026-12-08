# A container image of the TRiP app. CI builds it to make sure that the app
# starts in a clean system, and you can use it on your computer. Production
# does not use it: production runs from a machine image (see packer/), which
# installs the same R version and the same packages.
#
# To build and run it on your computer:
#
#   docker build -t trip .
#   docker run --rm -p 10000:10000 --env-file .Renviron trip
#
# Then open http://localhost:10000.

# The R version of the app is set here and nowhere else.
FROM rocker/r-ver:4.6.2

# tini passes stop signals to R, so that the app stops quickly on a deploy.
RUN apt-get update \
    && apt-get install -y --no-install-recommends tini \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build

# Install the dependencies first. Docker keeps this layer until DESCRIPTION
# or the install script changes, so most builds do not install them again.
COPY DESCRIPTION ./
COPY docker/install-deps.R docker/install-deps.R
RUN Rscript docker/install-deps.R \
    && rm -rf /var/lib/apt/lists/* /tmp/*

# Install the app itself as an R package. Only the files that the package
# needs are copied, so a local file (for example .Renviron) cannot get into
# the image, even if .dockerignore does not list it.
COPY NAMESPACE LICENSE LICENSE.md ./
COPY R R
COPY inst inst
RUN R CMD INSTALL --no-docs --no-multiarch . \
    && rm -rf /build

# Do not run the app as root.
RUN useradd --create-home --shell /usr/sbin/nologin trip \
    && mkdir -p /var/cache/trip \
    && chown trip:trip /var/cache/trip
USER trip
WORKDIR /home/trip

# TRIP_CACHE_DIR: where the app keeps public Census data between runs.
# TRIP_WORKERS:   the number of worker processes for the slow steps.
# PORT:           the port that the app listens on.
ENV TRIP_CACHE_DIR=/var/cache/trip \
    TRIP_WORKERS=2 \
    PORT=10000

EXPOSE 10000

ENTRYPOINT ["tini", "--"]
CMD ["Rscript", "-e", "shiny::runApp(TRiP::run_app(), host = '0.0.0.0', port = as.integer(Sys.getenv('PORT', '10000')))"]
