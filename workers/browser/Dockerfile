# Nerve browser-worker seam — resident Node + ephemeral Chromium per atomic action.
# Pinned Playwright base: the image ships the matching browser binaries + system
# deps, so the worker's pinned `playwright` (1.61.0) and the bundled browser agree.
# Build:  docker build -t nerve-browser:test workers/browser/
# Run:    docker run --rm -p 127.0.0.1:8002:8002 \
#           -e WORKER_SLOTS=4 -v nerve-sessions:/var/lib/nerve/sessions nerve-browser:test

# ── Build stage: compile TypeScript -> dist/, with full (dev) deps. ──────────────
FROM mcr.microsoft.com/playwright:v1.61.0-noble AS build
WORKDIR /app

COPY package.json package-lock.json ./
# Reproducible install from the committed lockfile (supply-chain hygiene).
RUN npm ci --no-audit --no-fund

COPY tsconfig.json ./
COPY src ./src
RUN npm run build

# ── Runtime stage: production deps only, non-root, localhost bind. ───────────────
FROM mcr.microsoft.com/playwright:v1.61.0-noble AS runtime
WORKDIR /app
ENV NODE_ENV=production

COPY package.json package-lock.json ./
RUN npm ci --omit=dev --no-audit --no-fund \
    && npm cache clean --force

# Compiled JS only — no sources, no dev tooling in the runtime image.
COPY --from=build /app/dist ./dist

# Decrypted storageState only exists in container memory and is deleted per operation.
ENV SESSIONS_DIR=/dev/shm/nerve-sessions
RUN mkdir -p ${SESSIONS_DIR} && chown -R pwuser:pwuser ${SESSIONS_DIR} /app

# Localhost only (the two-seams law). Honored by the server's default WORKER_HOST.
ENV WORKER_HOST=127.0.0.1
ENV WORKER_PORT=8002
ENV WORKER_SLOTS=4
EXPOSE 8002

# The Playwright base ships a non-root 'pwuser'. Never run the browser as root.
USER pwuser

CMD ["node", "dist/server.js"]
