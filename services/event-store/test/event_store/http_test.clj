(ns event-store.http-test
  (:require [clojure.test :refer [deftest is testing]]
            [event-store.http :as http]
            [jsonista.core :as json]))

(defn- call [method uri]
  ((http/app) {:request-method method :uri uri}))

(defn- body-of [response]
  (json/read-value (:body response) json/keyword-keys-object-mapper))

(deftest health-test
  (testing "GET /internal/v1/health responde 200 com JSON"
    (let [response (call :get "/internal/v1/health")]
      (is (= 200 (:status response)))
      (is (= "application/json; charset=utf-8"
             (get-in response [:headers "Content-Type"])))
      (is (= {:status "ok" :service "event-store"} (body-of response))))))

(deftest not-found-test
  (testing "rota inexistente responde 404 no formato de erro do contrato"
    (let [response (call :get "/internal/v1/nao-existe")]
      (is (= 404 (:status response)))
      (is (= "not_found" (get-in (body-of response) [:error :code]))))))
