(ns event-store.http
  "Routes and middleware stack. Every route lives under /internal/v1 (contract
  internal-v1.yaml)."
  (:require [event-store.errors :as errors]
            [event-store.handlers :as handlers]
            [event-store.health :as health]
            [event-store.middleware :as mw]
            [reitit.ring :as ring]
            [ring.middleware.params :refer [wrap-params]]))

(defn- build-routes [conn]
  [["/internal/v1"
    ["/health"                    {:get (health/health-handler conn)}]
    ["/events"                    {:get (handlers/list-events-handler conn)}]
    ["/events/:source/:id"        {:get (handlers/get-event-handler conn)
                                   :put (handlers/put-event-handler conn)}]
    ["/entities/:type/:id/events" {:get (handlers/entity-timeline-handler conn)}]
    ["/entities/:type/:id/state"  {:get (handlers/entity-state-handler conn)}]]])

(defn build-ring-app
  "Builds the Ring handler. `conn` is a Datomic connection and `token` the
  shared secret the tracker sends as `Authorization: Bearer <token>`."
  [{:keys [conn token]}]
  (-> (ring/ring-handler
       (ring/router (build-routes conn))
       (ring/create-default-handler
        {:not-found          (constantly (errors/not-found-response "route not found"))
         :method-not-allowed (constantly (errors/error-response 405 "method_not_allowed"
                                                       "method not allowed on this route"))
         :not-acceptable     (constantly (errors/error-response 406 "not_acceptable" "not acceptable"))}))
      wrap-params
      (mw/wrap-auth token)
      mw/wrap-errors
      mw/wrap-json-response
      mw/wrap-request-logging
      mw/wrap-request-id))
