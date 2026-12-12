(ns event-store.health
  "Handler do health check. Na Fase 2 passa a verificar também o Datomic.")

(defn handler
  "Responde 200 enquanto o processo está de pé."
  [_request]
  {:status 200
   :body   {:status "ok" :service "event-store"}})
