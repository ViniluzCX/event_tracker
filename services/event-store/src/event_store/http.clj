(ns event-store.http
  "Routes and middleware stack. Every route lives under /internal/v1 (contract
  internal-v1.yaml)."
  (:require [event-store.errors :as errors]
            [event-store.handlers :as handlers]
            [event-store.health :as health]
            [event-store.middleware :as mw]
            [reitit.ring :as ring]
            [ring.middleware.params :refer [wrap-params]]))

(defn- routes [conn]
  [["/internal/v1"
    ["/health"                    {:get (health/handler conn)}]
    ["/events"                    {:get (handlers/list-events conn)}]
    ["/events/:source/:id"        {:get (handlers/get-event conn)
                                   :put (handlers/put-event conn)}]
    ["/entities/:type/:id/events" {:get (handlers/timeline conn)}]]])

(defn app
  "Builds the Ring handler. `conn` is a Datomic connection and `token` the
  shared secret the tracker sends as `Authorization: Bearer <token>`."
  [{:keys [conn token]}]
  (-> (ring/ring-handler
       (ring/router (routes conn))
       (ring/create-default-handler
        {:not-found          (constantly (errors/not-found "route not found"))
         :method-not-allowed (constantly (errors/error 405 "method_not_allowed"
                                                       "method not allowed on this route"))
         :not-acceptable     (constantly (errors/error 406 "not_acceptable" "not acceptable"))}))
      wrap-params
      (mw/wrap-auth token)
      mw/wrap-errors
      mw/wrap-json-response
      mw/wrap-request-id))
