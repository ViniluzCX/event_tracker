(ns event-store.validation-test
  (:require [clojure.test :refer [deftest is testing]]
            [event-store.fixtures :as fx]
            [event-store.validation :as v]))

(def ^:private ulid "01J9Z3K8M2Q4R6T8V0WXYZ1234")
(def ^:private hash* (str "sha256:" (apply str (repeat 64 "a"))))

(defn- valid-event [& {:as overrides}]
  (merge (fx/api-event {:id ulid :payload_hash hash*}) overrides))

(defn- errors [body] (vec (v/event-errors body "payment-service" ulid)))
(defn- fields [body] (set (map :field (errors body))))

(deftest valid-event-test
  (is (empty? (errors (valid-event)))))

(deftest missing-fields-test
  (testing "every required field is reported"
    (is (= #{"id" "event" "source" "entity" "occurred_at" "received_at"
             "properties" "metadata" "payload_hash"}
           (fields {})))))

(deftest format-errors-test
  (testing "each malformed field is named, with a reason"
    (is (= #{"id"} (fields (valid-event :id "not-a-ulid"))))
    (is (= #{"event"} (fields (valid-event :event "Payment Completed"))))
    (is (= #{"occurred_at"} (fields (valid-event :occurred_at "yesterday"))))
    (is (= #{"received_at"} (fields (valid-event :received_at "2026-12-12"))))
    (is (= #{"payload_hash"} (fields (valid-event :payload_hash "abc"))))
    (is (= #{"properties"} (fields (valid-event :properties [1 2]))))
    (is (= #{"entity.type"} (fields (valid-event :entity {:type "" :id "p1"}))))
    (is (every? string? (map :reason (errors (valid-event :id "x")))))))

(deftest unknown-fields-test
  (testing "extra fields are rejected, so typos do not pass silently"
    (is (= #{"surprise"} (fields (valid-event :surprise 1))))
    (is (= #{"entity.extra"} (fields (valid-event :entity {:type "a" :id "b" :extra 1}))))))

(deftest path-must-match-body-test
  (testing "the URL and the body must describe the same event"
    (is (= #{"source"} (set (map :field (v/event-errors (valid-event :source "other-service")
                                                        "payment-service" ulid)))))
    (is (= #{"id"} (set (map :field (v/event-errors (valid-event)
                                                    "payment-service" "01J9Z3K8M2Q4R6T8V0WXYZ9999"))))))
  (testing "path segments are validated too"
    (is (seq (v/event-errors (valid-event) "Bad Source" ulid)))
    (is (seq (v/event-errors (valid-event) "payment-service" "nope")))))

(deftest non-object-body-test
  (is (= [{:field "$" :reason "body must be a JSON object"}]
         (vec (v/event-errors [1 2 3] "payment-service" ulid))))
  (is (= [{:field "$" :reason "body must be a JSON object"}]
         (vec (v/event-errors nil "payment-service" ulid)))))
