(ns event-store.core-test
  "A real Jetty server on a free port, called over HTTP: proves the pieces work
  together outside of the in-process Ring tests."
  (:require [clojure.test :refer [deftest is testing]]
            [event-store.core :as core]
            [event-store.fixtures :as fx]
            [jsonista.core :as json])
  (:import (java.net URI)
           (java.net.http HttpClient HttpRequest HttpRequest$BodyPublishers HttpResponse$BodyHandlers)))

(def ^:private token "wire-token")

(defn- send! [port method path {:keys [auth body]}]
  (let [builder (-> (HttpRequest/newBuilder (URI. (str "http://localhost:" port path)))
                    (.header "Content-Type" "application/json"))
        _       (when auth (.header builder "Authorization" auth))
        request (-> builder
                    (.method method (if body
                                      (HttpRequest$BodyPublishers/ofString body)
                                      (HttpRequest$BodyPublishers/noBody)))
                    (.build))
        resp    (.send (HttpClient/newHttpClient) request (HttpResponse$BodyHandlers/ofString))]
    {:status  (.statusCode resp)
     :headers (into {} (map (fn [[k v]] [k (first v)])) (.map (.headers resp)))
     :body    (json/read-value (.body resp) json/keyword-keys-object-mapper)}))

(deftest server-over-the-wire-test
  (let [conn   (fx/conn-with-schema)
        server (core/start-server! {:port 0 :conn conn :token token})
        port   (core/listening-port server)
        auth   (str "Bearer " token)
        event  (json/write-value-as-string
                (fx/api-event {:payload_hash (str "sha256:" (apply str (repeat 64 "a")))}))
        path   "/internal/v1/events/payment-service/01J9Z3K8M2Q4R6T8V0WXYZ1234"]
    (try
      (testing "health answers without a token"
        (let [r (send! port "GET" "/internal/v1/health" {})]
          (is (= 200 (:status r)))
          (is (= "ok" (get-in r [:body :status])))
          (is (contains? (:headers r) "x-request-id"))))

      (testing "the API rejects a missing token"
        (is (= 401 (:status (send! port "GET" "/internal/v1/events" {})))))

      (testing "PUT then GET round-trips an event"
        (is (= 201 (:status (send! port "PUT" path {:auth auth :body event}))))
        (is (= 200 (:status (send! port "PUT" path {:auth auth :body event}))))
        (let [r (send! port "GET" path {:auth auth})]
          (is (= 200 (:status r)))
          (is (= "payment.completed" (get-in r [:body :event])))))
      (finally
        (core/stop-server! server)))))
