# frontend service image. The image is the deploy artifact (Week 8): it carries the code and its
# version, and no credentials (the ECS task role supplies AWS access at runtime).
FROM python:3.12-slim

ENV HEALTH_PATH=/health \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# Pull in OS security fixes so the Trivy scan stays clean.
RUN apt-get update \
    && apt-get upgrade -y --no-install-recommends \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY requirements.txt .
# Install the pinned dependencies, then remove pip and setuptools: the running container needs
# no package manager (smaller attack surface), and pip vendors an old setuptools that Trivy flags.
RUN pip install --no-cache-dir -r requirements.txt \
    && python -m pip uninstall -y setuptools pip

COPY app.py .
COPY templates ./templates
COPY static ./static

# APP_VERSION is baked in at build time (the pipeline passes the short git SHA).
# Declared late so a new SHA does not invalidate the apt/pip layers above.
ARG APP_VERSION=dev
ENV APP_VERSION=${APP_VERSION}

# Run as a non-root user.
RUN useradd --create-home --uid 10001 appuser
USER appuser

EXPOSE 8000

# Health check with Python's urllib (no curl in the slim image).
HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
    CMD python -c "import os,urllib.request; urllib.request.urlopen('http://127.0.0.1:8000'+os.environ['HEALTH_PATH'], timeout=2)" || exit 1

# One worker is enough for a quarter vCPU; threads give concurrency.
# Worker heartbeat files go to /dev/shm (tmpfs) so the root filesystem can be read-only on ECS.
CMD ["gunicorn", "--bind", "0.0.0.0:8000", "--workers", "1", "--threads", "4", "--worker-tmp-dir", "/dev/shm", "--no-control-socket", "--access-logfile", "-", "app:app"]
