# Event Tracker

A platform for ingesting, processing, storing and querying events, built with **Elixir/Phoenix**, **Clojure** and **Datomic**.

> Portfolio project under development. Work lives on the `develop` branch and reaches `main` through Pull Requests.

## Overview

- `tracker` (Elixir/Phoenix): public API, validation, inbox and asynchronous processing with Oban.
- `event-store` (Clojure): event model, transactions and Datalog queries on Datomic.
- PostgreSQL: operational state (inbox, jobs, API keys).

The architecture and its decisions are documented in `docs/adr/` (available from `develop`).
