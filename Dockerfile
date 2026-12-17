# InterSystems Supply Chain Orchestrator Community Edition with the Holiday Rush app and the CrunchCo data
FROM containers.intersystems.com/intersystems/supplychainorchestrator-community:2026.1-1.7.3

USER root
RUN mkdir -p /opt/holidayrush && chown irisowner:irisowner /opt/holidayrush
USER irisowner

# the CrunchCo data (tools/fetch_dataset.py): the 17 files of the contest snapshot, each checked by its SHA-256, and
# Monday 14 Dec built from them by the weekend replay and checked the same way; a file of dataset/ of the clone with the
# right SHA-256 is used as it is, any other is downloaded from DATASET_URL (default: the contest template on GitHub)
COPY --chown=irisowner:irisowner tools /opt/holidayrush/tools
# dataset/ of the clone if there is one (with the file of sums, the COPY works without it too)
COPY --chown=irisowner:irisowner tools/dataset.sha256 datase[t] /opt/holidayrush/dataset/
ARG DATASET_URL=
RUN python3 -B /opt/holidayrush/tools/fetch_dataset.py /opt/holidayrush

COPY --chown=irisowner:irisowner src /opt/holidayrush/src
COPY --chown=irisowner:irisowner data /opt/holidayrush/data
# DeepSeeWeb: the script that installs it and the PDF report addon (dsw/pdfReport.js)
COPY --chown=irisowner:irisowner dsw /opt/holidayrush/dsw
COPY --chown=irisowner:irisowner iris.script /tmp/iris.script

# the demo login of Sam's page (1: the page signs in as Sam by itself, 0: it asks); his password is set by ./setup.sh
ARG DEMO_LOGIN=1
# the dataset loaded: monday (Monday 14 Dec, dataset-monday/) or snapshot (the contest snapshot of Friday 11 Dec, dataset/)
ARG DATASET=monday
# the weather source of the humidity service, an Open-Meteo forecast address (docker-compose.yml: the service weather);
# empty: the saved Open-Meteo answer of data/weather/
ARG WEATHER_URL=
# the forecast of the humidity feed: sample (the sample storm) or saved (the Open-Meteo forecast saved for the warehouse
# on Monday 14 Dec, data/weather/open-meteo-2026-12-14.json); kept in the image, ./test.sh reads it there
ARG FORECAST=sample
ENV FORECAST=$FORECAST

# DeepSeeWeb from the public IPM registry first (the build stops without it), then compile the app into the SC
# namespace, load the data, build the cubes, deploy KPIs, Sam's user, the web apps, the humidity feed and DSW for Sam
RUN iris start IRIS \
 && iris session IRIS -U %SYS < /opt/holidayrush/dsw/install-dsw.script \
 && iris session IRIS < /tmp/iris.script \
 && iris stop IRIS quietly
