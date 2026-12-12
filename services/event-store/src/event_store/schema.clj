(ns event-store.schema
  "Datomic schema for events. An event is one entity; its attributes are facts.

  Three time references (see ADR 0001):
    :event/occurred-at  when it happened (client)
    :event/received-at  when the tracker accepted it (generated once)
    tx-instant          when Datomic stored it (automatic, not an attribute here)

  Indexing: Datomic Local (like Datomic Cloud) keeps every attribute in the AVET
  index, so there is no :db/index here. Datomic Pro does NOT; moving to Pro means
  adding `:db/index true` to the attributes we filter or sort by (type, source,
  entity-type, entity-id, entity and occurred-at)."
  (:require [datomic.client.api :as d]))

(def attributes
  [;; Identity: source:id. `unique identity` makes the key upsert-able and
   ;; lets us address an event with a lookup ref [:event/key "source:id"].
   {:db/ident       :event/key
    :db/valueType   :db.type/string
    :db/cardinality :db.cardinality/one
    :db/unique      :db.unique/identity
    :db/doc         "Event identity, `source:id`."}

   {:db/ident       :event/id
    :db/valueType   :db.type/string
    :db/cardinality :db.cardinality/one
    :db/doc         "Event id (ULID)."}

   {:db/ident       :event/type
    :db/valueType   :db.type/string
    :db/cardinality :db.cardinality/one
    :db/doc         "Event type, such as payment.completed."}

   {:db/ident       :event/source
    :db/valueType   :db.type/string
    :db/cardinality :db.cardinality/one
    :db/doc         "Service that produced the event."}

   {:db/ident       :event/entity-type
    :db/valueType   :db.type/string
    :db/cardinality :db.cardinality/one
    :db/doc         "Type of the entity the event is about."}

   {:db/ident       :event/entity-id
    :db/valueType   :db.type/string
    :db/cardinality :db.cardinality/one
    :db/doc         "Id of the entity the event is about."}

   ;; Composite attribute: Datomic keeps [entity-type entity-id] up to date by
   ;; itself whenever one of the two components is asserted. Being indexed, it
   ;; turns "all events of this entity" into a direct index lookup.
   {:db/ident       :event/entity
    :db/valueType   :db.type/tuple
    :db/tupleAttrs  [:event/entity-type :event/entity-id]
    :db/cardinality :db.cardinality/one
    :db/doc         "Composite [entity-type entity-id], maintained by Datomic."}

   {:db/ident       :event/occurred-at
    :db/valueType   :db.type/instant
    :db/cardinality :db.cardinality/one
    :db/doc         "When the event happened, as reported by the client."}

   {:db/ident       :event/received-at
    :db/valueType   :db.type/instant
    :db/cardinality :db.cardinality/one
    :db/doc         "When the tracker accepted the event. Generated once, reused on retries."}

   {:db/ident       :event/properties
    :db/valueType   :db.type/string
    :db/cardinality :db.cardinality/one
    :db/doc         "Event data as opaque JSON text. Not filterable in the MVP."}

   {:db/ident       :event/metadata
    :db/valueType   :db.type/string
    :db/cardinality :db.cardinality/one
    :db/doc         "Origin and context as opaque JSON text."}

   {:db/ident       :event/payload-hash
    :db/valueType   :db.type/string
    :db/cardinality :db.cardinality/one
    :db/doc         "sha256:<hex> computed by the tracker. Compared for equality only."}])

(defn install-schema!
  "Transacts the schema. Re-transacting an unchanged schema is a no-op, so it
  is safe to call on every start."
  [conn]
  (d/transact conn {:tx-data attributes}))
