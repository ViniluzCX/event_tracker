(ns event-store.events
  "Writing and reading events. Maps the API shape (contract internal-v1) to the
  Datomic shape and decides the outcome of a PUT."
  (:require [datomic.client.api :as d]
            [event-store.json :as ej])
  (:import (clojure.lang ExceptionInfo)
           (java.time Instant)
           (java.util Date)))

(defn- iso-string->date [s]
  (Date/from (Instant/parse s)))

(defn event-key
  "Datomic identity of an event: `source:id`."
  [source id]
  (str source ":" id))

(defn api-event->tx-map
  "Converts an API event (keyword keys, as parsed from the request) into
  Datomic attributes. `properties` and `metadata` are stored as opaque JSON."
  [{:keys [id event source entity occurred_at received_at properties metadata payload_hash]}]
  {:event/key          (event-key source id)
   :event/id           id
   :event/type         event
   :event/source       source
   :event/entity-type  (:type entity)
   :event/entity-id    (:id entity)
   :event/occurred-at  (iso-string->date occurred_at)
   :event/received-at  (iso-string->date received_at)
   :event/properties   (ej/value->json-text properties)
   :event/metadata     (ej/value->json-text metadata)
   :event/payload-hash payload_hash})

(defn- find-stored-hash-and-time
  "Stored hash and stored-at (the tx-instant of the transaction that wrote the
  event) for `k`, or nil when the event does not exist."
  [db k]
  (when-let [[h t] (first (d/q '[:find ?h ?t
                                 :in $ ?k
                                 :where [?e :event/key ?k ?tx]
                                 [?tx :db/txInstant ?t]
                                 [?e :event/payload-hash ?h]]
                               db k))]
    {:stored-hash h :stored-at t}))

(defn- classify-existing-event
  "Outcome for an event whose key already exists."
  [{:keys [stored-hash stored-at]} payload-hash]
  (if (= stored-hash payload-hash)
    {:status :already-stored :stored-at stored-at}
    {:status :conflict :stored-hash stored-hash}))

(defn put-event-idempotently!
  "Stores an API event idempotently. Returns one of:

    {:status :created        :key k :stored-at inst}
    {:status :already-stored :key k :stored-at inst}   same key, same payload
    {:status :conflict       :key k :stored-hash h}    same key, different payload

  A stored event is never overwritten. Two layers keep that true:
  1. a read first, so a retry does not even open a transaction (no empty
     transactions piling up in the history);
  2. a transaction function (event-store.txfn/put-event-unless-key-exists) that repeats the check
     inside the transaction, which closes the window between the read and the
     write when two PUTs for the same key race."
  [conn api-event]
  (let [tx-map (api-event->tx-map api-event)
        k      (:event/key tx-map)
        h      (:event/payload-hash tx-map)
        done   #(assoc % :key k)]
    (if-let [existing (find-stored-hash-and-time (d/db conn) k)]
      (done (classify-existing-event existing h))
      (try
        (let [result  (d/transact conn {:tx-data [(list 'event-store.txfn/put-event-unless-key-exists tx-map)]})
              created? (> (count (:tx-data result)) 1)]
          ;; The function returns [] when another writer stored the same payload
          ;; first; then the only datom in the transaction is its tx-instant.
          (done {:status    (if created? :created :already-stored)
                 :stored-at (:stored-at (find-stored-hash-and-time (d/db conn) k))}))
        (catch ExceptionInfo e
          (if (= "payload_conflict" (ex-message e))
            (done {:status :conflict :stored-hash (:stored-hash (ex-data e))})
            (throw e)))))))
