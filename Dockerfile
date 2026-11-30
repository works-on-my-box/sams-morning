# InterSystems Supply Chain Orchestrator Community Edition with the Holiday Rush app and the CrunchCo data
FROM containers.intersystems.com/intersystems/supplychainorchestrator-community:2026.1-1.7.3

USER root
RUN mkdir -p /opt/holidayrush && chown irisowner:irisowner /opt/holidayrush
USER irisowner

COPY --chown=irisowner:irisowner src /opt/holidayrush/src
COPY --chown=irisowner:irisowner dataset /opt/holidayrush/dataset
COPY --chown=irisowner:irisowner dataset-monday /opt/holidayrush/dataset-monday
COPY --chown=irisowner:irisowner data /opt/holidayrush/data
COPY --chown=irisowner:irisowner iris.script /tmp/iris.script

# the demo login of Sam's page (1: the page signs in as Sam by itself, 0: it asks); his password is set by ./setup.sh
ARG DEMO_LOGIN=1
# the dataset loaded: monday (Monday 14 Dec, dataset-monday/) or snapshot (the contest snapshot of Friday 11 Dec, dataset/)
ARG DATASET=monday

# compile the app into the SC namespace, load the data, build the cubes, deploy KPIs, Sam's user, the web apps and the humidity feed
RUN iris start IRIS \
 && iris session IRIS < /tmp/iris.script \
 && iris stop IRIS quietly
