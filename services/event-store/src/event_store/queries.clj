(ns event-store.queries
  "Reading events: one event by key, a filtered list, and an entity timeline.

  Pagination (MVP): the matching events are fetched with Datalog, then sorted by
  (occurred-at, key) and sliced IN MEMORY. That costs O(matching events) per page,
  which is fine at portfolio volume and keeps the code simple.
  Evolution if volume demands it: walk the index directly (d/index-range or
  d/datoms) from the cursor, using a composite [entity occurred-at key] tuple for
  the timeline. The API contract does not change."
  (:require [datomic.client.api :as d]
            [event-store.projection :as projection]
            [jsonista.core :as json])
  (:import (java.time Instant)
           (java.util Base64 Date)))

(def default-limit 50)
(def max-limit 200)

(defn- invalid-query-error
  "Signals a bad query parameter. The HTTP layer maps it to 422 invalid_query."
  [field reason]
  (ex-info "invalid_query" {:code :invalid_query
                            :fields [{:field field :reason reason}]}))

;; --- cursor -----------------------------------------------------------------
;; Opaque to callers. It carries the (occurred-at, key) of the last item of the
;; previous page, which keeps pagination stable while new events arrive.

(defn- instant->iso-string [^Date d] (str (.toInstant d)))

(defn encode-cursor [{:keys [occurred-at key]}]
  (let [payload (json/write-value-as-string {:o (instant->iso-string occurred-at) :k key})]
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
      (throw (invalid-query-error "cursor" "is not a valid cursor")))))

;; --- shaping results --------------------------------------------------------

(defn- parse-json-text [s]
  (json/read-value s json/keyword-keys-object-mapper))

(defn- event-entity->api-record
  "Datomic entity (pulled) plus its stored-at into the contract's EventRecord."
  [e stored-at]
  {:id           (:event/id e)
   :event        (:event/type e)
   :source       (:event/source e)
   :entity       {:type (:event/entity-type e) :id (:event/entity-id e)}
   :occurred_at  (instant->iso-string (:event/occurred-at e))
   :received_at  (instant->iso-string (:event/received-at e))
   :stored_at    (instant->iso-string stored-at)
   :properties   (parse-json-text (:event/properties e))
   :metadata     (parse-json-text (:event/metadata e))
   :payload_hash (:event/payload-hash e)})

(def ^:private pull-pattern
  [:event/id :event/type :event/source :event/entity-type :event/entity-id
   :event/occurred-at :event/received-at :event/properties :event/metadata
   :event/payload-hash])

(defn- load-api-records
  "Full API records for the entity ids, in the same order."
  [db eids]
  (let [stored-at (into {} (d/q '[:find ?e ?t
                                  :in $ [?e ...]
                                  :where [?e :event/key _ ?tx]
                                  [?tx :db/txInstant ?t]]
                                db (vec eids)))]
    (mapv #(event-entity->api-record (d/pull db pull-pattern %) (stored-at %)) eids)))

;; --- get one ----------------------------------------------------------------

(defn get-event
  "The stored event for (source, id) as an API record, or nil."
  [db source id]
  (when-let [eid (ffirst (d/q '[:find ?e :in $ ?k :where [?e :event/key ?k]]
                              db (str source ":" id)))]
    (first (load-api-records db [eid]))))

;; --- list and timeline ------------------------------------------------------

(defn- find-matching-event-rows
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

(defn- validate-and-default-options [{:keys [limit order cursor] :as opts}]
  (let [limit (or limit default-limit)]
    (when-not (<= 1 limit max-limit)
      (throw (invalid-query-error "limit" (str "must be between 1 and " max-limit))))
    (when-not (#{:asc :desc} order)
      (throw (invalid-query-error "order" "must be asc or desc")))
    (assoc opts :limit limit :cursor (some-> cursor decode-cursor))))

(defn- fetch-event-page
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
        sorted   (->> (find-matching-event-rows db filters)
                      (filter in-range?)
                      (sort-by sort-key (if (= order :asc) compare #(compare %2 %1)))
                      (filter past?))
        window   (take limit sorted)
        more?    (> (count sorted) limit)
        [_ occ k] (last window)]
    {:items       (load-api-records db (map first window))
     :next-cursor (when more? (encode-cursor {:occurred-at occ :key k}))}))

(defn list-events
  "A page of events. opts: :type :source :from (inclusive) :to (exclusive)
  :limit (1..200, default 50) :cursor :order (:asc or :desc, default :desc).
  Returns {:items [...] :next-cursor string-or-nil}."
  [db opts]
  (fetch-event-page db (select-keys opts [:type :source])
        (validate-and-default-options (merge {:order :desc} opts))))

(defn entity-timeline
  "Events of one entity. Same opts as list-events (:type is ignored; :source keeps
  only that service's events, which is how the tracker scopes a key to its own
  events); the default order is :asc (oldest first), which reads as a timeline.
  An entity with no events yields an empty page."
  [db entity-type entity-id opts]
  (fetch-event-page db (merge {:entity [entity-type entity-id]} (select-keys opts [:source]))
        (validate-and-default-options (merge {:order :asc} opts))))

;; --- entity state -----------------------------------------------------------

(def max-state-events
  "The most events one state is worked out from. The fold reads every event of the
  entity, so past this the call is refused rather than slow, and never answered
  with a state built from only some of the events."
  10000)

(defn entity-state
  "The state of an entity (see event-store.projection) from its events, or nil when it
  has none. opts: :source keeps only that service's events; :at is an inclusive
  upper bound on occurred_at (events at exactly :at count). Throws too_many_events
  when the entity has more than max-state-events events."
  [db entity-type entity-id {:keys [source at]}]
  (let [filters (cond-> {:entity [entity-type entity-id]} source (assoc :source source))
        rows    (->> (find-matching-event-rows db filters)
                     (filter (fn [[_ occ _]] (or (nil? at) (not (pos? (compare occ at)))))))]
    (when (> (count rows) max-state-events)
      (throw (ex-info "too_many_events" {:code  :too_many_events
                                         :limit max-state-events
                                         :found (count rows)})))
    (when (seq rows)
      (projection/project (load-api-records db (map first rows))))))
