(ns event-store.events-test
  (:require [clojure.test :refer [deftest is testing]]
            [datomic.client.api :as d]
            [event-store.events :as events]
            [event-store.schema :as schema]
            [event-store.test-db :as test-db]))

(defn- conn-with-schema []
  (let [conn (test-db/fresh-conn)]
    (schema/install! conn)
    conn))

(defn- api-event
  "An event shaped like the PUT body in the contract."
  ([] (api-event "sha256:aaa"))
  ([hash]
   {:id           "01J9Z3K8M2Q4R6T8V0WXYZ1234"
    :event        "payment.completed"
    :source       "payment-service"
    :entity       {:type "payment" :id "payment-123"}
    :occurred_at  "2026-12-12T10:30:00Z"
    :received_at  "2026-12-12T10:30:02Z"
    :properties   {:amount 15000 :currency "BRL"}
    :metadata     {:environment "production"}
    :payload_hash hash}))

(defn- entity-count [conn]
  (ffirst (d/q '[:find (count ?e) :where [?e :event/key _]] (d/db conn))))

(def ^:private key* "payment-service:01J9Z3K8M2Q4R6T8V0WXYZ1234")

(deftest ->tx-map-test
  (let [m (events/->tx-map (api-event))]
    (testing "builds the key from source and id"
      (is (= key* (:event/key m))))
    (testing "parses timestamps into instants"
      (is (= #inst "2026-12-12T10:30:00Z" (:event/occurred-at m)))
      (is (= #inst "2026-12-12T10:30:02Z" (:event/received-at m))))
    (testing "keeps properties and metadata as JSON text"
      (is (= "{\"amount\":15000,\"currency\":\"BRL\"}" (:event/properties m)))
      (is (= "{\"environment\":\"production\"}" (:event/metadata m))))))

(deftest put-event-created-test
  (let [conn   (conn-with-schema)
        result (events/put-event! conn (api-event))]
    (is (= :created (:status result)))
    (is (= key* (:key result)))
    (is (inst? (:stored-at result)))
    (is (= 1 (entity-count conn)))))

(deftest put-event-retry-test
  (testing "the same event again is already_stored, with the same stored-at"
    (let [conn    (conn-with-schema)
          first*  (events/put-event! conn (api-event))
          retry   (events/put-event! conn (api-event))]
      (is (= :already-stored (:status retry)))
      (is (= (:stored-at first*) (:stored-at retry)))
      (is (= 1 (entity-count conn)))))

  (testing "a retry does not open a transaction (no empty transactions in history)"
    (let [conn (conn-with-schema)
          _    (events/put-event! conn (api-event))
          t1   (:t (d/db conn))
          _    (events/put-event! conn (api-event))
          t2   (:t (d/db conn))]
      (is (= t1 t2)))))

(deftest put-event-conflict-test
  (let [conn (conn-with-schema)
        _    (events/put-event! conn (api-event "sha256:aaa"))
        r    (events/put-event! conn (api-event "sha256:bbb"))]
    (testing "a different payload for an existing key is a conflict"
      (is (= :conflict (:status r)))
      (is (= "sha256:aaa" (:stored-hash r))))
    (testing "the stored event is not overwritten"
      (is (= "sha256:aaa"
             (:event/payload-hash (d/pull (d/db conn) [:event/payload-hash]
                                          [:event/key key*])))))
    (testing "no second entity appears"
      (is (= 1 (entity-count conn))))))

(deftest put-event-race-test
  (testing "concurrent PUTs for one key with two payloads: one winner, no overwrite"
    (let [conn    (conn-with-schema)
          results (doall (pmap (fn [i]
                                 (events/put-event! conn (api-event (if (even? i) "sha256:A" "sha256:B"))))
                               (range 40)))
          stored  (:event/payload-hash (d/pull (d/db conn) [:event/payload-hash]
                                               [:event/key key*]))
          by      (group-by :status results)]
      (is (= 1 (entity-count conn)))
      (is (= 1 (count (:created by))) "exactly one writer creates the event")
      (is (every? #(= stored (:stored-hash %)) (:conflict by))
          "every conflict reports the hash that actually won")
      (is (= 40 (count results)) "no PUT failed with an unexpected error"))))
