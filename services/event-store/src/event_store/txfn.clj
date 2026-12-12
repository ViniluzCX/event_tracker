(ns event-store.txfn
  "Transaction functions. They run inside the transaction, serialized with every
  other write, so a check done here cannot race with another writer.
  They must be on the classpath of the process that runs the transactor
  (for Datomic Local, that is this JVM)."
  (:require [datomic.client.api :as d]))

(defn put-event-unless-key-exists
  "Returns tx-data that stores `event` unless its :event/key already exists.

  - key absent                    -> [event]  (store it)
  - key present, same payload     -> []       (nothing to write)
  - key present, different payload -> throws, aborting the transaction;
    the stored event is never overwritten."
  [db event]
  (let [k      (:event/key event)
        ;; The Client API only supports relation finds (no `.` scalar form).
        stored (ffirst (d/q '[:find ?h
                              :in $ ?k
                              :where [?e :event/key ?k]
                              [?e :event/payload-hash ?h]]
                            db k))]
    (cond
      (nil? stored)                              [event]
      (= stored (:event/payload-hash event))     []
      :else (throw (ex-info "payload_conflict"
                            {:event/key k :stored-hash stored})))))
