(ns event-store.db
  "Datomic connection. This is the only namespace that knows the database is
  Datomic Local; everything else uses the Client API (datomic.client.api), which
  is also what Datomic Pro speaks, so a later migration stays small."
  (:require [clojure.java.io :as io]
            [datomic.client.api :as d]))

(defn config-from-env
  "Connection settings. EVENT_STORE_DATA_DIR is where Datomic Local keeps its
  files (a volume in Compose); the default is ./data, which git ignores."
  []
  {:storage-dir (.getAbsolutePath (io/file (or (System/getenv "EVENT_STORE_DATA_DIR") "data")))
   :system      "event-tracker"
   :db-name     "events"})

(defn build-datomic-client
  "Builds a Datomic Local client. `storage-dir` is a directory path or :mem
  (in-memory, used by the tests)."
  [{:keys [storage-dir system]}]
  (d/client {:server-type :datomic-local
             :storage-dir storage-dir
             :system      system}))

(defn connect-or-create-database!
  "Returns a connection, creating the database first if it does not exist.
  Creating a database that already exists is a no-op, so this is safe to call
  on every start."
  [client db-name]
  (d/create-database client {:db-name db-name})
  (d/connect client {:db-name db-name}))
