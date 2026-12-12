(ns event-store.http
  "Rotas e middlewares HTTP. Toda rota fica sob /internal/v1 (contrato D10)."
  (:require [event-store.health :as health]
            [jsonista.core :as json]
            [reitit.ring :as ring]))

(defn wrap-json-response
  "Converte :body (mapa Clojure) em JSON e define o Content-Type.
  Ignora respostas sem corpo ou que já tenham corpo em texto."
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
  "Constrói o handler Ring completo."
  []
  (-> (ring/ring-handler
       (ring/router routes)
       (ring/create-default-handler
        {:not-found (constantly {:status 404
                                 :body   {:error {:code    "not_found"
                                                  :message "route not found"
                                                  :details {}}}})}))
      wrap-json-response))
