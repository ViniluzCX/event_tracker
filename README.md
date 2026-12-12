# Event Tracker

Plataforma de ingestão, processamento, armazenamento e consulta de eventos, construída com **Elixir/Phoenix**, **Clojure** e **Datomic**.

> Projeto de portfólio em desenvolvimento. O código vive na branch `develop` e chega aqui por Pull Request.

## Visão geral

- `tracker` (Elixir/Phoenix): API pública, validação, inbox e processamento assíncrono com Oban.
- `event-store` (Clojure): modelo de eventos, transações e consultas Datalog no Datomic.
- PostgreSQL: estado operacional (inbox, jobs, chaves de API).

A arquitetura e as decisões estão em `docs/adr/` (disponível a partir da `develop`).

