(ns event-store.validation-test
  (:require [clojure.test :refer [deftest is testing]]
            [event-store.fixtures :as fx]
            [event-store.validation :as v]))

(def ^:private ulid "01J9Z3K8M2Q4R6T8V0WXYZ1234")
(def ^:private hash* (str "sha256:" (apply str (repeat 64 "a"))))

(defn- valid-event [& {:as overrides}]
  (merge (fx/api-event {:id ulid :payload_hash hash*}) overrides))

(defn- errors [body] (vec (v/put-body-errors body "payment-service" ulid)))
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
    (is (= #{"source"} (set (map :field (v/put-body-errors (valid-event :source "other-service")
                                                        "payment-service" ulid)))))
    (is (= #{"id"} (set (map :field (v/put-body-errors (valid-event)
                                                    "payment-service" "01J9Z3K8M2Q4R6T8V0WXYZ9999"))))))
  (testing "path segments are validated too"
    (is (seq (v/put-body-errors (valid-event) "Bad Source" ulid)))
    (is (seq (v/put-body-errors (valid-event) "payment-service" "nope")))))

(deftest non-object-body-test
  (is (= [{:field "$" :reason "body must be a JSON object"}]
         (vec (v/put-body-errors [1 2 3] "payment-service" ulid))))
  (is (= [{:field "$" :reason "body must be a JSON object"}]
         (vec (v/put-body-errors nil "payment-service" ulid)))))

;; --- size limits (Datomic rejects strings over 4096 characters) --------------

(defn- props-of-length
  "A properties map whose serialized JSON is exactly `n` characters:
  {\"k\":\"xxx\"} is 8 characters of structure plus the value."
  [n]
  {:k (apply str (repeat (- n 8) "x"))})

(deftest size-limit-test
  (testing "exactly 4096 serialized characters is accepted, 4097 is not"
    (is (empty? (errors (valid-event :properties (props-of-length 4096)))))
    (is (= #{"properties"} (fields (valid-event :properties (props-of-length 4097))))))

  (testing "the same limit applies to metadata"
    (is (empty? (errors (valid-event :metadata (props-of-length 4096)))))
    (is (= #{"metadata"} (fields (valid-event :metadata (props-of-length 4097))))))

  (testing "the reason says how big it is"
    (is (re-find #"at most 4096 characters \(is 4097\)"
                 (:reason (first (errors (valid-event :properties (props-of-length 4097))))))))

  (testing "characters are UTF-16 units, as Datomic counts them: an emoji is 2"
    (let [emoji-props (fn [n] {:k (apply str (repeat n "😀"))})]
      ;; {"k":" + "} = 8 characters, so 2044 emoji = 4088 + 8 = 4096
      (is (empty? (errors (valid-event :properties (emoji-props 2044)))))
      (is (= #{"properties"} (fields (valid-event :properties (emoji-props 2045)))))))

  (testing "both fields can be reported at once"
    (is (= #{"properties" "metadata"}
           (fields (valid-event :properties (props-of-length 5000)
                                :metadata (props-of-length 5000)))))))

(deftest event-type-length-test
  (testing "an event type may have at most 128 characters"
    (let [type-of-length (fn [n] (str "a." (apply str (repeat (- n 2) "b"))))]
      (is (empty? (errors (valid-event :event (type-of-length 128)))))
      (is (= #{"event"} (fields (valid-event :event (type-of-length 129))))))))

;; --- a trailing newline must not slip past the patterns -----------------------

(deftest trailing-newline-test
  (testing "identifiers cannot end in a newline (in Java, $ matches before it)"
    (is (= #{"id" "path.id"} (set (map :field (v/put-body-errors (valid-event :id (str ulid "\n"))
                                                              "payment-service" (str ulid "\n"))))))
    (is (seq (v/put-body-errors (valid-event :source "payment-service\n")
                             "payment-service\n" ulid)))
    (is (= #{"event"} (fields (valid-event :event "payment.completed\n"))))
    (is (= #{"payload_hash"} (fields (valid-event :payload_hash (str hash* "\n")))))))

(deftest path-errors-are-named-test
  (testing "a bad value in the URL is reported under path.<name>, never under an empty name"
    (is (some #{"path.source"} (map :field (v/put-body-errors (valid-event) "Bad Source" ulid))))
    (is (some #{"path.id"} (map :field (v/put-body-errors (valid-event) "payment-service" "nope"))))))
