# Development image for the tracker (Phoenix).
# Dependencies are compiled in their own layer so they are cached until mix.lock changes.
FROM elixir:1.20.2-otp-29

RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential git curl \
    && rm -rf /var/lib/apt/lists/*

RUN mix local.hex --force && mix local.rebar --force

WORKDIR /app

ENV MIX_ENV=dev

COPY mix.exs mix.lock ./
COPY config config
RUN mix deps.get && mix deps.compile

COPY . .

EXPOSE 4000

# deps and _build live in named volumes that outlive the image, so they can be older than
# mix.lock: fetch what is missing, then create and migrate the database, then serve.
CMD ["sh", "-c", "mix deps.get && mix ecto.create && mix ecto.migrate && mix phx.server"]
