# Nerve ML + PII-Gate sidecar — one of the two permitted language seams.
# Localhost-only FastAPI service: PII Gate (Presidio NER) + Fit/Warmth scoring.
#
# Build (production, large spaCy model):
#   docker build -t nerve-sidecar sidecar/
# Build (test/CI, small spaCy model only -> smaller, faster image):
#   docker build --build-arg SPACY_MODEL=en_core_web_sm -t nerve-sidecar:test sidecar/
#
# The small model (en_core_web_sm) is ALWAYS installed so tests can run with
# SPACY_MODEL=en_core_web_sm regardless of the production model baked in.

FROM python:3.12-slim AS base

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /srv/nerve

# --- Python deps (cached layer) ---
COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

# --- spaCy models ---
# Always install the small model (for tests). Additionally install the
# production model named by SPACY_MODEL when it differs from the small one.
ARG SPACY_MODEL=en_core_web_lg
RUN python -m spacy download en_core_web_sm \
    && if [ "$SPACY_MODEL" != "en_core_web_sm" ]; then \
         python -m spacy download "$SPACY_MODEL"; \
       fi

# --- App + tests ---
COPY app ./app
COPY tests ./tests
COPY pytest.ini ./pytest.ini

# --- Non-root runtime user ---
RUN useradd --create-home --uid 10001 nerve \
    && chown -R nerve:nerve /srv/nerve
USER nerve

# Default to the small model unless overridden at run time. Production runs
# should set SPACY_MODEL=en_core_web_lg explicitly (or rely on the image default
# below by uncommenting). The CMD binds 0.0.0.0 INSIDE the container; the host
# MUST publish loopback-only: -p 127.0.0.1:8001:8001 (localhost invariant).
ENV SPACY_MODEL=${SPACY_MODEL}

EXPOSE 8001

# Healthcheck hits the contract /health endpoint.
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
    CMD python -c "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8001/health').status==200 else 1)"

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8001"]
