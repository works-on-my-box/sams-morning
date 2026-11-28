# InterSystems Supply Chain Orchestrator Community Edition with the Holiday Rush app and the CrunchCo data
FROM containers.intersystems.com/intersystems/supplychainorchestrator-community:2026.1-1.7.3

USER root
RUN mkdir -p /opt/holidayrush && chown irisowner:irisowner /opt/holidayrush
USER irisowner

COPY --chown=irisowner:irisowner src /opt/holidayrush/src
COPY --chown=irisowner:irisowner dataset /opt/holidayrush/dataset
COPY --chown=irisowner:irisowner data /opt/holidayrush/data
COPY --chown=irisowner:irisowner iris.script /tmp/iris.script

# Sam's password and the demo login of his page (1: the page signs in as Sam by itself, 0: it asks)
ARG SAM_PASSWORD=holidayrush
ARG DEMO_LOGIN=1

# compile the app into the SC namespace, load the data, build the cubes, deploy KPIs, Sam's user, the web apps and the humidity feed
RUN iris start IRIS \
 && iris session IRIS < /tmp/iris.script \
 && iris stop IRIS quietly
