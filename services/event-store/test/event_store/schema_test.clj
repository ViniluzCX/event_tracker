(ns event-store.schema-test
  (:require [clojure.test :refer [deftest is testing]]
            [datomic.client.api :as d]
            [event-store.schema :as schema]
            [event-store.test-db :as test-db]))

(defn- conn-with-schema []
  (let [conn (test-db/fresh-conn)]
    (schema/install-schema! conn)
    conn))

(def ^:private event
  {:event/key         "payment-service:01J9Z3K8M2Q4R6T8V0WXYZ1234"
   :event/id          "01J9Z3K8M2Q4R6T8V0WXYZ1234"
   :event/type        "payment.completed"
   :event/source      "payment-service"
   :event/entity-type "payment"
   :event/entity-id   "payment-123"
   :event/occurred-at #inst "2026-12-12T10:30:00Z"
   :event/received-at #inst "2026-12-12T10:30:02Z"
   :event/properties  "{\"amount\":15000}"
   :event/metadata    "{}"
   :event/payload-hash "sha256:abc"})

(deftest install-test
  (testing "installing the schema twice is harmless"
    (let [conn (test-db/fresh-conn)]
      (schema/install-schema! conn)
      (is (some? (schema/install-schema! conn)))
      (is (= 12 (count (d/q '[:find ?a
                              :where [?a :db/ident ?i]
                              [(namespace ?i) ?ns]
                              [(= ?ns "event")]]
                            (d/db conn))))))))

(deftest unique-key-test
  (testing "the same :event/key never creates a second entity (upsert)"
    (let [conn (conn-with-schema)]
      (d/transact conn {:tx-data [event]})
      (d/transact conn {:tx-data [(assoc event :event/type "payment.updated")]})
      (is (= [[1]] (d/q '[:find (count ?e) :where [?e :event/key _]] (d/db conn))))
      (is (= "payment.updated"
             (:event/type (d/pull (d/db conn) [:event/type]
                                  [:event/key (:event/key event)])))
          "upsert replaced the value: the write path must check before transacting"))))

(deftest entity-tuple-test
  (let [conn (conn-with-schema)]
    (d/transact conn {:tx-data [event
                                (assoc event
                                       :event/key "payment-service:OTHER"
                                       :event/entity-id "payment-999")]})
    (testing "Datomic computes :event/entity from its two components"
      (is (= ["payment" "payment-123"]
             (:event/entity (d/pull (d/db conn) [:event/entity]
                                    [:event/key (:event/key event)])))))

    (testing "all events of one entity are found with a single composite lookup"
      (is (= [["payment-service:01J9Z3K8M2Q4R6T8V0WXYZ1234"]]
             (d/q '[:find ?k
                    :in $ ?entity
                    :where [?e :event/entity ?entity]
                    [?e :event/key ?k]]
                  (d/db conn) ["payment" "payment-123"]))))))
