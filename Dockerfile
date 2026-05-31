FROM quay.io/jupyter/pytorch-notebook:cuda12-latest

USER root

# System deps: iptables for egress block, dnsutils for getent at boot,
# su for privilege drop in entrypoint.
RUN apt-get update && apt-get install -y --no-install-recommends \
        iptables \
        dnsutils \
        iproute2 \
    && rm -rf /var/lib/apt/lists/*

# Install Python deps not already in the base image
# Base already includes: numpy, pandas, scipy, scikit-learn, matplotlib,
# seaborn, requests, torch, torchvision
COPY requirements.txt /tmp/requirements.txt
RUN conda install --yes --file /tmp/requirements.txt \
    && conda clean -afy \
    && rm /tmp/requirements.txt

# Drop in lockdown configs and server extension
RUN mkdir -p /opt/lockdown /etc/jupyter
COPY config/page_config.json /opt/conda/share/jupyter/lab/settings/page_config.json
COPY config/jupyter_server_config.py /etc/jupyter/jupyter_server_config.py
COPY config/lockdown.py /opt/lockdown/lockdown.py
ENV PYTHONPATH=/opt/lockdown

# Working dir for the kernel
# Students get dropped to ~/work but we give access to ~ since
# packages assume that dir is available for caching!
RUN mkdir -p /home/jovyan/work && chown -R jovyan:users /home/jovyan

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

# IMPORTANT: container must launch as root for iptables.
# Entrypoint applies iptables then drops to jovyan before exec'ing jupyter.
# Run with: --cap-add=NET_ADMIN -e JUPYTER_TOKEN=...
USER root
EXPOSE 8888

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
