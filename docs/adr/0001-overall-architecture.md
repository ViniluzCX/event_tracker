# ADR 0001 — Arquitetura geral do Event Tracker

- **Status:** aceito
- **Contexto de leitura:** este documento é autossuficiente. Não depende de nenhum arquivo fora do repositório.

## Contexto

O Event Tracker recebe eventos de outros sistemas, confirma o recebimento apenas quando o evento está guardado de forma confiável, grava-o como fato imutável e permite consultar o histórico e a timeline de cada entidade.

Objetivos do projeto: explorar programação funcional, processamento assíncrono, arquitetura orientada a eventos e persistência temporal, usando Elixir, Clojure e Datomic.

## Decisão

Dois serviços independentes, comunicando-se por HTTP/JSON:

```
Cliente → tracker (Phoenix) → 202
              │  Postgres: inbox + job Oban (mesma transação)
              ↓
          Oban worker → event-store (Clojure, HTTP interno) → Datomic Local
```

| Componente | Responsabilidade |
|---|---|
| `tracker` (Elixir/Phoenix) | API pública, autenticação por API key, validação do contrato de ingestão, inbox, Oban, retentativas, estado operacional, monitoramento, proxy das consultas |
| `event-store` (Clojure) | Modelo de eventos: schema Datomic, tradução evento → transação, consultas Datalog, timeline, paginação. Valida só o contrato interno |
| Datomic Local | Fatos imutáveis, histórico e consultas temporais |
| PostgreSQL | Estado operacional: inbox, jobs do Oban, chaves de API |

Regra para não duplicar responsabilidade: o `tracker` decide se um evento é **aceitável**; o `event-store` decide **como ele é representado e consultado**.

## Decisões estruturantes

1. **Inbox + Outbox no Postgres.** A linha da inbox e o job do Oban são inseridos na mesma transação; o `202` só sai após o commit. Evita evento aceito sem job. Um reconciliador periódico reenfileira linhas `received` sem job ativo (estados `available`, `scheduled`, `executing`, `retryable`).
2. **Idempotência em três camadas:** índice único `(source, event_id)` no Postgres; entrega *at-least-once* do Oban; `:event/key` como `unique identity` no Datomic. Retentativa é sempre segura.
3. **Três referências temporais:** `occurred-at` (cliente), `received-at` (gerado uma vez no tracker) e `tx-instant` (Datomic).
4. **`payload_hash` calculado só no Elixir:** SHA-256 sobre JSON canônico (chaves ordenadas recursivamente, arrays preservados, números normalizados após validar o schema). O Clojure o trata como texto opaco.
5. **Proteção atômica no Datomic:** consulta prévia mais proteção na transação (`:db/cas` ou função de transação), para que dois PUTs concorrentes com hashes diferentes nunca sobrescrevam um evento.
6. **`properties` como JSON opaco** no MVP; filtro por propriedades fica para depois.
7. **Datomic Local no MVP,** escrevendo apenas contra a Client API para facilitar migração para Pro.
8. **Identificadores ULID;** autenticação por API key por fonte (a `source` vem da chave).
9. **Consulta logo após o `202`:** se o `event-store` não achar o evento, o `tracker` consulta a inbox e informa `received`, `failed` ou `dead`, sem `stored_at`.

## Contrato interno

`/internal/v1/...`, token `Authorization: Bearer`, `X-Request-Id`, erros em `{"error":{"code","message","details"}}`. Especificação em `contracts/internal-v1.yaml`.

Mapeamento de respostas para o Oban: 200/201 → `stored`; 409/422/outros 4xx → `failed` (cancela); 5xx/timeout/conexão → retry com backoff.

## Consequências

- Mais confiabilidade e testabilidade, ao custo de duas aplicações e uma tabela extra (inbox).
- Datomic Local não escala horizontalmente e não é o caminho oficial de produção; aceito para o MVP.
- Perda do próprio Postgres não é coberta pela aplicação (depende de backup e `synchronous_commit`).

## Fora do MVP

Rate limiting, ingestão em lote, projeção de estado da entidade, replay, filtro por propriedades e dashboard.
