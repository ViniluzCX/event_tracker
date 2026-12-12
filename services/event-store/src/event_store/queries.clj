(ns event-store.queries
  "Reading events: one event by key, a filtered list, and an entity timeline.

  Pagination (MVP): the matching events are fetched with Datalog, then sorted by
  (occurred-at, key) and sliced IN MEMORY. That costs O(matching events) per page,
  which is fine at portfolio volume and keeps the code simple.
  Evolution if volume demands it: walk the index directly (d/index-range or
  d/datoms) from the cursor, using a composite [entity occurred-at key] tuple for
  the timeline. The API contract does not change."
  (:require [datomic.client.api :as d]
            [jsonista.core :as json])
  (:import (java.time Instant)
           (java.util Base64 Date)))

(def default-limit 50)
(def max-limit 200)

(defn- invalid-query
  "Signals a bad query parameter. The HTTP layer maps it to 422 invalid_query."
  [field reason]
  (ex-info "invalid_query" {:code :invalid_query
                            :fields [{:field field :reason reason}]}))

;; --- cursor -----------------------------------------------------------------
;; Opaque to callers. It carries the (occurred-at, key) of the last item of the
;; previous page, which keeps pagination stable while new events arrive.

(defn- iso [^Date d] (str (.toInstant d)))

(defn encode-cursor [{:keys [occurred-at key]}]
  (let [payload (json/write-value-as-string {:o (iso occurred-at) :k key})]
    (.encodeToString (.withoutPadding (Base64/getUrlEncoder)) (.getBytes payload "UTF-8"))))

(defn decode-cursor
  "Parses a cursor into {:occurred-at Date :key string}. Throws invalid_query
  when it was not produced by encode-cursor."
  [cursor]
  (try
    (let [bytes (.decode (Base64/getUrlDecoder) ^String cursor)
          {:strs [o k]} (json/read-value (String. bytes "UTF-8"))]
      (when-not (and (string? o) (string? k))
        (throw (IllegalArgumentException. "malformed cursor")))
      {:occurred-at (Date/from (Instant/parse o)) :key k})
    (catch Exception _
      (throw (invalid-query "cursor" "is not a valid cursor")))))

;; --- shaping results --------------------------------------------------------

(defn- parse-json [s]
  (json/read-value s json/keyword-keys-object-mapper))

(defn- ->api
  "Datomic entity (pulled) plus its stored-at into the contract's EventRecord."
  [e stored-at]
  {:id           (:event/id e)
   :event        (:event/type e)
   :source       (:event/source e)
   :entity       {:type (:event/entity-type e) :id (:event/entity-id e)}
   :occurred_at  (iso (:event/occurred-at e))
   :received_at  (iso (:event/received-at e))
   :stored_at    (iso stored-at)
   :properties   (parse-json (:event/properties e))
   :metadata     (parse-json (:event/metadata e))
   :payload_hash (:event/payload-hash e)})

(def ^:private pull-pattern
  [:event/id :event/type :event/source :event/entity-type :event/entity-id
   :event/occurred-at :event/received-at :event/properties :event/metadata
   :event/payload-hash])

(defn- hydrate
  "Full API records for the entity ids, in the same order."
  [db eids]
  (let [stored-at (into {} (d/q '[:find ?e ?t
                                  :in $ [?e ...]
                                  :where [?e :event/key _ ?tx]
                                  [?tx :db/txInstant ?t]]
                                db (vec eids)))]
    (mapv #(->api (d/pull db pull-pattern %) (stored-at %)) eids)))

;; --- get one ----------------------------------------------------------------

(defn get-event
  "The stored event for (source, id) as an API record, or nil."
  [db source id]
  (when-let [eid (ffirst (d/q '[:find ?e :in $ ?k :where [?e :event/key ?k]]
                              db (str source ":" id)))]
    (first (hydrate db [eid]))))

;; --- list and timeline ------------------------------------------------------

(defn- rows
  "[eid occurred-at key] for every event matching the equality filters.
  Equality filters go to Datalog (they hit indexes); the time range is applied
  afterwards, in memory, together with ordering and paging."
  [db {:keys [type source entity]}]
  (let [filters [[type   '?type   '[?e :event/type ?type]]
                 [source '?source '[?e :event/source ?source]]
                 [entity '?entity '[?e :event/entity ?entity]]]
        active  (filter first filters)]
    (d/q {:query {:find  '[?e ?occ ?k]
                  :in    (into '[$] (map second) active)
                  :where (into '[[?e :event/occurred-at ?occ] [?e :event/key ?k]]
                               (map #(nth % 2)) active)}
          :args  (into [db] (map first) active)})))

(defn- check-opts [{:keys [limit order cursor] :as opts}]
  (let [limit (or limit default-limit)]
    (when-not (<= 1 limit max-limit)
      (throw (invalid-query "limit" (str "must be between 1 and " max-limit))))
    (when-not (#{:asc :desc} order)
      (throw (invalid-query "order" "must be asc or desc")))
    (assoc opts :limit limit :cursor (some-> cursor decode-cursor))))

(defn- page
  [db filters {:keys [limit order cursor from to]}]
  (let [sort-key (fn [[_ occ k]] [occ k])
        past?    (fn [row]
                   (if cursor
                     (let [c (compare (sort-key row) [(:occurred-at cursor) (:key cursor)])]
                       (if (= order :asc) (pos? c) (neg? c)))
                     true))
        in-range? (fn [[_ occ _]]
                    (and (or (nil? from) (not (neg? (compare occ from))))
                         (or (nil? to)   (neg? (compare occ to)))))
        sorted   (->> (rows db filters)
                      (filter in-range?)
                      (sort-by sort-key (if (= order :asc) compare #(compare %2 %1)))
                      (filter past?))
        window   (take limit sorted)
        more?    (> (count sorted) limit)
        [_ occ k] (last window)]
    {:items       (hydrate db (map first window))
     :next-cursor (when more? (encode-cursor {:occurred-at occ :key k}))}))

(defn list-events
  "A page of events. opts: :type :source :from (inclusive) :to (exclusive)
  :limit (1..200, default 50) :cursor :order (:asc or :desc, default :desc).
  Returns {:items [...] :next-cursor string-or-nil}."
  [db opts]
  (page db (select-keys opts [:type :source])
        (check-opts (merge {:order :desc} opts))))

(defn timeline
  "Events of one entity. Same opts as list-events except :type/:source; the
  default order is :asc (oldest first), which reads as a timeline. An entity
  with no events yields an empty page."
  [db entity-type entity-id opts]
  (page db {:entity [entity-type entity-id]}
        (check-opts (merge {:order :asc} opts))))
