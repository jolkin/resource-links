# Tiny helper image for rendering the coverage figure, so the host only needs
# Docker + Python-3 stdlib (matplotlib lives here instead of on the reviewer's
# machine). reproduce.sh uses this automatically when host matplotlib is absent.
#   docker build -f docker/Dockerfile.plot -t resource-repro-plot .
FROM python:3.12-slim
RUN pip install --no-cache-dir matplotlib
WORKDIR /work
