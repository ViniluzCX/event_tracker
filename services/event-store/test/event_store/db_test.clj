(ns event-store.db-test
  (:require [clojure.test :refer [deftest is testing]]
            [datomic.client.api :as d]
            [event-store.db :as db]))

(deftest connect-test
  (let [client (db/build-datomic-client {:storage-dir :mem :system "connect-test"})]
    (testing "connect! creates the database and returns a usable connection"
      (let [conn (db/connect-or-create-database! client "events")]
        (is (some? (d/db conn)))
        (d/transact conn {:tx-data [{:db/ident       :probe/name
                                     :db/valueType   :db.type/string
                                     :db/cardinality :db.cardinality/one}]})
        (d/transact conn {:tx-data [{:probe/name "kept"}]})))

    (testing "connecting again to an existing database keeps its data"
      (let [conn (db/connect-or-create-database! client "events")]
        (is (= [["kept"]]
               (d/q '[:find ?n :where [_ :probe/name ?n]] (d/db conn))))))))

(deftest config-from-env-test
  (testing "defaults to an absolute ./data directory"
    (let [{:keys [storage-dir db-name]} (db/config-from-env)]
      (is (.isAbsolute (java.io.File. ^String storage-dir)))
      (is (= "events" db-name)))))
