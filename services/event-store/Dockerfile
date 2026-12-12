# Development image for the event-store (Clojure).
# Dependencies are fetched in their own layer so they are cached until deps.edn changes.
FROM clojure:temurin-25-tools-deps

WORKDIR /app

# curl is used by the Compose healthcheck.
RUN apt-get update \
    && apt-get install -y --no-install-recommends curl \
    && rm -rf /var/lib/apt/lists/*

COPY deps.edn ./
RUN clojure -P && clojure -P -M:test

COPY . .

EXPOSE 3000

CMD ["clojure", "-M:run"]
