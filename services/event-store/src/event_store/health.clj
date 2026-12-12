(ns event-store.health
  "Health check. Public (no token) because the Compose healthcheck calls it."
  (:require [datomic.client.api :as d]
            [event-store.errors :as errors]))

(defn- datomic-up?
  "Runs the cheapest real query: if it works, the connection and the schema are usable."
  [conn]
  (try
    (d/q '[:find ?e :where [?e :db/ident :event/key]] (d/db conn))
    true
    (catch Throwable _ false)))

(defn handler
  "200 while Datomic answers, 503 datomic_unavailable otherwise."
  [conn]
  (fn [_request]
    (if (datomic-up? conn)
      {:status 200 :body {:status "ok" :service "event-store"}}
      errors/datomic-unavailable)))
