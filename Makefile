.PHONY: up up-inspect up-observability down logs test test-tracker test-event-store smoke clean

# Creates .env from the example on first use. The real .env is ignored by git.
.env:
	cp .env.example .env

# Build and start the whole stack (postgres, event-store, tracker) and wait until it is healthy.
up: .env
	docker compose up -d --build --wait

# Same as up, and also publishes the event-store on 127.0.0.1 to inspect what is stored.
up-inspect: .env
	docker compose -f docker-compose.yml -f docker-compose.inspect.yml up -d --build --wait

# Same as up, plus Prometheus (localhost:9090) and Grafana (localhost:3001, login admin).
up-observability: .env
	docker compose --profile observability up -d --build --wait

# --profile so the optional services are stopped too when they were started.
down:
	docker compose --profile observability down

logs:
	docker compose logs -f

# Run both test suites inside containers.
test: test-event-store test-tracker

test-event-store: .env
	docker compose run --build --rm --no-deps event-store clojure -M:test

test-tracker: .env
	docker compose run --rm -e MIX_ENV=test tracker sh -c "mix deps.get && mix test"

# End-to-end check that every service answers. The event-store has no published port,
# so it is probed from inside the tracker container, like the real client does.
smoke:
	@echo "tracker (from host):"
	@curl -fsS http://localhost:$${TRACKER_PORT:-4000}/api/v1/health && echo
	@echo "event-store (from tracker container):"
	@docker compose exec -T tracker curl -fsS http://event-store:3000/internal/v1/health && echo
	@echo "smoke test passed"

# Stop everything and delete volumes (Postgres and Datomic data are lost).
clean:
	docker compose down -v
