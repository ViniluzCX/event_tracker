(ns event-store.fixtures
  "Shared test data: events shaped like the PUT body in the contract."
  (:require [event-store.events :as events]
            [event-store.schema :as schema]
            [event-store.test-db :as test-db]))

(defn conn-with-schema
  "A fresh in-memory database with the event schema installed."
  []
  (let [conn (test-db/fresh-conn)]
    (schema/install-schema! conn)
    conn))

(defn api-event
  "An API event. `overrides` replaces any top-level field."
  ([] (api-event {}))
  ([overrides]
   (merge {:id           "01J9Z3K8M2Q4R6T8V0WXYZ1234"
           :event        "payment.completed"
           :source       "payment-service"
           :entity       {:type "payment" :id "payment-123"}
           :occurred_at  "2026-12-12T10:30:00Z"
           :received_at  "2026-12-12T10:30:02Z"
           :properties   {:amount 15000 :currency "BRL"}
           :metadata     {:environment "production"}
           :payload_hash "sha256:aaa"}
          overrides)))

(defn put!
  "Stores an event built from `overrides` and returns the put-event! result."
  [conn overrides]
  (events/put-event-idempotently! conn (api-event overrides)))
