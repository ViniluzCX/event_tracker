(ns event-store.test-db
  "Test helper: an isolated, in-memory Datomic database per call."
  (:require [event-store.db :as db]))

(defn fresh-conn
  "Connects to a brand-new in-memory database. The unique names keep tests
  from seeing each other's data."
  []
  (let [id     (str (random-uuid))
        client (db/build-datomic-client {:storage-dir :mem :system (str "test-" id)})]
    (db/connect-or-create-database! client (str "db-" id))))
