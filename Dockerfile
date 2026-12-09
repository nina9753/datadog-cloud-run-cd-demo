FROM gcr.io/datadoghq/serverless-init@sha256:432ecf7d02a2a110b5335f0e78dabba701fd33510f42a8fc8e9e24ab35ff7243 AS datadog-init

FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PORT=8080

ARG DD_GIT_REPOSITORY_URL
ARG DD_GIT_COMMIT_SHA
ENV DD_GIT_REPOSITORY_URL=${DD_GIT_REPOSITORY_URL} \
    DD_GIT_COMMIT_SHA=${DD_GIT_COMMIT_SHA}

WORKDIR /app

RUN apt-get update \
    && apt-get install --yes --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/*

COPY app/requirements.txt ./requirements.txt
RUN pip install --no-cache-dir --requirement requirements.txt

COPY app/ ./
COPY --from=datadog-init /datadog-init /app/datadog-init

RUN useradd --create-home --uid 10001 appuser
USER appuser

ENTRYPOINT ["/app/datadog-init"]
CMD ["ddtrace-run", "gunicorn", "--bind", "0.0.0.0:8080", "--workers", "1", "--threads", "8", "--timeout", "0", "main:app"]
