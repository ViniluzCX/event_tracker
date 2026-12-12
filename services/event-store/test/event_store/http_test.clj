(ns event-store.http-test
  (:require [clojure.test :refer [deftest is testing]]
            [event-store.http :as http]
            [jsonista.core :as json]))

(defn- call [method uri]
  ((http/app) {:request-method method :uri uri}))

(defn- body-of [response]
  (json/read-value (:body response) json/keyword-keys-object-mapper))

(deftest health-test
  (testing "GET /internal/v1/health returns 200 with JSON"
    (let [response (call :get "/internal/v1/health")]
      (is (= 200 (:status response)))
      (is (= "application/json; charset=utf-8"
             (get-in response [:headers "Content-Type"])))
      (is (= {:status "ok" :service "event-store"} (body-of response))))))

(deftest not-found-test
  (testing "unknown route returns 404 in the contract error format"
    (let [response (call :get "/internal/v1/does-not-exist")]
      (is (= 404 (:status response)))
      (is (= "not_found" (get-in (body-of response) [:error :code]))))))
