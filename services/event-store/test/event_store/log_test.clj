(ns event-store.log-test
  (:require [clojure.string :as str]
            [clojure.test :refer [deftest is testing]]
            [event-store.http :as http]
            [event-store.fixtures :as fx]
            [event-store.log :as log]
            [event-store.middleware :as mw]
            [jsonista.core :as json]))

(defn- lines [out] (remove str/blank? (str/split-lines out)))
(defn- parse [line] (json/read-value line))

(deftest log-line-test
  (testing "one JSON object with time, level, service, message and the given fields"
    (let [out (with-out-str (log/log! :info "hello" {:request_id "r1" :status 200}))
          [line & more] (lines out)
          m (parse line)]
      (is (empty? more))
      (is (= "info" (m "level")))
      (is (= "event-store" (m "service")))
      (is (= "hello" (m "message")))
      (is (= "r1" (m "request_id")))
      (is (= 200 (m "status")))
      (is (string? (m "time")))))
  (testing "a newline in a value cannot start a second log line"
    (let [out (with-out-str (log/log! :error "x" {:detail "a\n{\"level\":\"forged\"}"}))]
      (is (= 1 (count (lines out))))
      (is (= "error" ((parse (first (lines out))) "level"))))))

(defn- app []
  (http/build-ring-app {:conn (fx/conn-with-schema) :token "tok"}))

(defn- request [app uri & {:keys [auth headers] :or {auth "Bearer tok"}}]
  (app {:request-method :get :uri uri
        :headers (cond-> (or headers {}) auth (assoc "authorization" auth))}))

(deftest request-log-test
  (let [a (app)]
    (testing "one line per request, with the id the client sent, the final status and a duration"
      (let [out (with-out-str (request a "/internal/v1/events" :headers {"x-request-id" "abc-123"}))
            [line & more] (lines out)
            m (parse line)]
        (is (empty? more))
        (is (= "request" (m "message")))
        (is (= "abc-123" (m "request_id")))
        (is (= "GET" (m "method")))
        (is (= "/internal/v1/events" (m "path")))
        (is (= 200 (m "status")))
        (is (and (integer? (m "duration_ms")) (>= (m "duration_ms") 0)))))
    (testing "an id is generated when none was sent, and the response carries the same one"
      (let [response (atom nil)
            out (with-out-str (reset! response (request a "/internal/v1/events")))
            id ((parse (first (lines out))) "request_id")]
        (is (not (str/blank? id)))
        (is (= id (get-in @response [:headers "X-Request-Id"])))))
    (testing "a refused request is logged with its status, and nothing of its credentials"
      (let [out (with-out-str (request a "/internal/v1/events" :auth "Bearer wrong-secret"))
            m (parse (first (lines out)))]
        (is (= 401 (m "status")))
        (is (not (str/includes? out "wrong-secret")))
        (is (not (str/includes? out "tok")))))
    (testing "the healthcheck is not logged: it runs every few seconds"
      (is (= "" (with-out-str (request a "/internal/v1/health" :auth nil)))))))

(deftest unexpected-error-log-test
  (let [handler (mw/wrap-errors (fn [_] (throw (RuntimeException. "boom\nline2"))))
        out (with-out-str (handler {:request-id "rid-9"}))
        m (parse (first (lines out)))]
    (testing "an unexpected error is one JSON line with the id, the kind and the message"
      (is (= 1 (count (lines out))))
      (is (= "error" (m "level")))
      (is (= "rid-9" (m "request_id")))
      (is (= "java.lang.RuntimeException" (m "error")))
      (is (str/includes? (m "detail") "boom")))
    (testing "and no stack trace"
      (is (not (str/includes? out "at event_store"))))))
