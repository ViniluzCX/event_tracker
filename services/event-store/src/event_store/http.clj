(ns event-store.http
  "HTTP routes and middlewares. Every route lives under /internal/v1 (contract D10)."
  (:require [event-store.health :as health]
            [jsonista.core :as json]
            [reitit.ring :as ring]))

(defn wrap-json-response
  "Encodes :body (a Clojure collection) as JSON and sets the Content-Type.
  Leaves responses without a body, or with a string body, untouched."
  [handler]
  (fn [request]
    (let [response (handler request)
          body     (:body response)]
      (if (coll? body)
        (-> response
            (assoc :body (json/write-value-as-string body))
            (assoc-in [:headers "Content-Type"] "application/json; charset=utf-8"))
        response))))

(def routes
  [["/internal/v1"
    ["/health" {:get health/handler}]]])

(defn app
  "Builds the complete Ring handler."
  []
  (-> (ring/ring-handler
       (ring/router routes)
       (ring/create-default-handler
        {:not-found (constantly {:status 404
                                 :body   {:error {:code    "not_found"
                                                  :message "route not found"
                                                  :details {}}}})}))
      wrap-json-response))
