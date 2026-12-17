# IRIS BI in Streamlit (app.py): the Python 3.12 of the SCO image, the image the app already uses, so the service needs no
# other base image; Streamlit and its packages from PyPI, every version pinned (requirements.txt), in a folder of their
# own (site-packages: Streamlit takes any other folder for its own development mode). No password in the image: the app
# asks for the IRIS login.
FROM containers.intersystems.com/intersystems/supplychainorchestrator-community:2026.1-1.7.3

USER root
COPY requirements.txt /opt/streamlit/requirements.txt
RUN python3 -m pip install --no-cache-dir --disable-pip-version-check --target /opt/streamlit/site-packages -r /opt/streamlit/requirements.txt
COPY --chown=irisowner:irisowner . /opt/streamlit/app
USER irisowner
WORKDIR /opt/streamlit/app

ENV PYTHONPATH=/opt/streamlit/site-packages PYTHONDONTWRITEBYTECODE=1 STREAMLIT_BROWSER_GATHER_USAGE_STATS=false
EXPOSE 8501
ENTRYPOINT ["python3", "-m", "streamlit", "run", "app.py", "--server.port=8501", "--server.address=0.0.0.0", "--server.headless=true", "--server.fileWatcherType=none", "--browser.gatherUsageStats=false", "--logger.hideWelcomeMessage=true"]
