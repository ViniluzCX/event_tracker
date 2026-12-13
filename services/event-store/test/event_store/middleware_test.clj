(ns event-store.middleware-test
  (:require [clojure.test :refer [deftest is testing]]
            [event-store.middleware :as mw]
            [jsonista.core :as json]))

(defn- body [response] (json/read-value (:body response) json/keyword-keys-object-mapper))

(def ^:private ok (constantly {:status 200 :body {:ok true}}))

;; --- token comparison -------------------------------------------------------

(deftest token-matches-test
  (is (true?  (mw/token-matches-in-constant-time? "s3cret" "s3cret")))
  (is (false? (mw/token-matches-in-constant-time? "s3cret" "s3cre")))
  (is (false? (mw/token-matches-in-constant-time? "s3cret" "s3cret!")))
  (is (false? (mw/token-matches-in-constant-time? "s3cret" "")))
  (testing "different lengths are handled without error"
    (is (false? (mw/token-matches-in-constant-time? "short" (apply str (repeat 10000 "x")))))))

(deftest blank-token-is-refused-test
  (testing "the service must not start open because of a missing configuration"
    (is (thrown? IllegalArgumentException (mw/wrap-auth ok "")))
    (is (thrown? IllegalArgumentException (mw/wrap-auth ok nil)))
    (is (thrown? IllegalArgumentException (mw/wrap-auth ok "   ")))))

;; --- authentication ---------------------------------------------------------

(defn- call-auth [req]
  ((mw/wrap-auth ok "s3cret") req))

(deftest auth-test
  (testing "a valid bearer token passes"
    (is (= 200 (:status (call-auth {:uri "/internal/v1/events"
                                    :headers {"authorization" "Bearer s3cret"}})))))
  (testing "the scheme is case-insensitive"
    (is (= 200 (:status (call-auth {:uri "/internal/v1/events"
                                    :headers {"authorization" "bearer s3cret"}})))))
  (testing "missing, wrong or malformed credentials are 401 with the contract body"
    (doseq [headers [{}
                     {"authorization" "Bearer wrong"}
                     {"authorization" "s3cret"}
                     {"authorization" "Basic s3cret"}
                     {"authorization" "Bearer"}
                     {"authorization" "Bearer s3cret extra"}]]
      (let [r (call-auth {:uri "/internal/v1/events" :headers headers})]
        (is (= 401 (:status r)) (pr-str headers))
        (is (= "unauthorized" (get-in r [:body :error :code])))
        (is (= "Bearer" (get-in r [:headers "WWW-Authenticate"])) "header name is exact"))))
  (testing "the health check is public"
    (is (= 200 (:status (call-auth {:uri "/internal/v1/health" :headers {}})))))
  (testing "unknown routes are protected too, so routes cannot be probed"
    (is (= 401 (:status (call-auth {:uri "/internal/v1/anything" :headers {}}))))))

;; --- request id -------------------------------------------------------------

(defn- request-id-of [response] (get-in response [:headers "X-Request-Id"]))

(deftest request-id-test
  (let [h (mw/wrap-request-id ok)]
    (testing "a well-formed id is echoed"
      (is (= "abc-123.X" (request-id-of (h {:headers {"x-request-id" "abc-123.X"}})))))
    (testing "a missing id is generated"
      (is (re-matches #"[0-9a-f-]{36}" (request-id-of (h {:headers {}})))))
    (testing "unsafe or oversized ids are replaced, never echoed"
      (doseq [bad ["has space" "line\nbreak" "<script>" (apply str (repeat 129 "a"))]]
        (is (not= bad (request-id-of (h {:headers {"x-request-id" bad}}))))))
    (testing "the handler sees the id that is returned"
      (let [seen (atom nil)
            h*   (mw/wrap-request-id (fn [r] (reset! seen (:request-id r)) {:status 200}))
            resp (h* {:headers {}})]
        (is (= @seen (request-id-of resp)))))))

;; --- error translation ------------------------------------------------------

(defn- failing [e] (mw/wrap-errors (fn [_] (throw e))))

(deftest wrap-errors-test
  (testing "invalid_query is a 422 with its fields"
    (let [r ((failing (ex-info "invalid_query" {:code :invalid_query
                                                :fields [{:field "limit" :reason "bad"}]})) {})]
      (is (= 422 (:status r)))
      (is (= "invalid_query" (get-in r [:body :error :code])))
      (is (= [{:field "limit" :reason "bad"}] (get-in r [:body :error :details :fields])))))

  (testing "transient Datomic anomalies are 503, so the worker retries"
    (doseq [cat [:cognitect.anomalies/unavailable :cognitect.anomalies/busy
                 :cognitect.anomalies/interrupted]]
      (let [r ((failing (ex-info "x" {:cognitect.anomalies/category cat})) {})]
        (is (= 503 (:status r)) (str cat))
        (is (= "datomic_unavailable" (get-in r [:body :error :code]))))))

  (testing "other Datomic anomalies are our problem: 500"
    (is (= 500 (:status ((failing (ex-info "x" {:cognitect.anomalies/category
                                                :cognitect.anomalies/incorrect})) {})))))

  (testing "unexpected exceptions are 500 and leak nothing"
    (let [r ((failing (RuntimeException. "db password is hunter2")) {})]
      (is (= 500 (:status r)))
      (is (= "internal_error" (get-in r [:body :error :code])))
      (is (not (re-find #"hunter2" (pr-str r))))))

  (testing "a normal response passes through untouched"
    (is (= 200 (:status ((mw/wrap-errors ok) {}))))))

(deftest json-response-test
  (let [r ((mw/wrap-json-response ok) {})]
    (is (= "application/json; charset=utf-8" (get-in r [:headers "Content-Type"])))
    (is (= {:ok true} (body r)))))

(deftest full-stack-keeps-request-id-on-errors-test
  (testing "even an error response carries X-Request-Id"
    (let [h (-> (fn [_] (throw (RuntimeException. "boom")))
                mw/wrap-errors
                mw/wrap-json-response
                mw/wrap-request-id)
          r (h {:headers {"x-request-id" "trace-7"}})]
      (is (= 500 (:status r)))
      (is (= "trace-7" (request-id-of r))))))
