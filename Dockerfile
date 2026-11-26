# Single-port image: FastAPI serves /api/v1/* and the built Vue app on $PORT.

# ---- Stage 1: build the web UI ----
FROM node:22-bookworm-slim AS web
WORKDIR /web
COPY services/web/package.json services/web/package-lock.json ./
RUN npm ci
COPY services/web/ ./
# Plain vite build; typecheck/tests run in CI or locally via `npm run verify`.
RUN npx vite build

# ---- Stage 2: Python runtime ----
FROM python:3.12-slim-bookworm

# opencv (pulled in by rapidocr for D11 poster OCR) needs these shared libs.
RUN apt-get update \
    && apt-get install -y --no-install-recommends libgl1 libglib2.0-0 \
    && rm -rf /var/lib/apt/lists/*

COPY --from=ghcr.io/astral-sh/uv:0.8 /uv /usr/local/bin/uv

ENV PYTHONUNBUFFERED=1 \
    PYTHONIOENCODING=utf-8 \
    UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PROJECT_ENVIRONMENT=/app/.venv \
    PATH="/app/.venv/bin:$PATH"

WORKDIR /app
COPY pyproject.toml uv.lock ./
RUN uv sync --frozen --no-install-project

COPY backend ./backend
COPY services/__init__.py ./services/__init__.py
COPY services/agent_api ./services/agent_api
COPY third_party ./third_party
COPY profiles ./profiles
COPY data/chinook ./data/chinook
COPY data/knowledge ./data/knowledge
COPY --from=web /web/dist ./web-dist

# Warm the OCR cache at build time: runtime OCR peaks near 500 MB RSS, which
# would overflow a 512 MB instance. Cache files are keyed by image SHA-256.
ENV RAG_OCR_CACHE_DIR=/app/.ocr-cache
RUN python -c "from pathlib import Path; from services.agent_api.app.knowledge.documents import ocr_image; [ocr_image(p) for p in sorted(Path('data/knowledge').glob('*.png'))]" \
    && ls /app/.ocr-cache/*.json

# Defaults are safe for a public demo link; override at deploy time.
# Use AGENT_RUN_MODE=live plus LLM_API_KEY / LLM_BASE_URL / LLM_MODEL for free-form questions.
ENV WEB_DIST_DIR=/app/web-dist \
    AGENT_RUN_MODE=demo \
    AGENT_BACKEND_MODE=offline_sql_d12 \
    AGENT_ENABLED_PROFILES=chinook-music \
    AGENT_SQL_TIMEOUT_MS=180000 \
    PORT=8000

RUN useradd --create-home --uid 1000 app && chown -R app /app
USER app

EXPOSE 8000
CMD ["sh", "-c", "uvicorn services.agent_api.app.main:app --host 0.0.0.0 --port ${PORT} --proxy-headers --forwarded-allow-ips='*'"]
