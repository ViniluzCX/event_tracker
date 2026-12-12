(ns event-store.health
  "Health check handler. In Phase 2 it will also check Datomic.")

(defn handler
  "Returns 200 while the process is up."
  [_request]
  {:status 200
   :body   {:status "ok" :service "event-store"}})
