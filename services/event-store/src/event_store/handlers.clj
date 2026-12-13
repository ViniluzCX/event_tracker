(ns event-store.handlers
  "Ring handlers for the contract's routes. Each one turns a domain result into
  the status code the tracker's worker expects (see event-store.errors)."
  (:require [datomic.client.api :as d]
            [event-store.errors :as errors]
            [event-store.events :as events]
            [event-store.queries :as queries]
            [event-store.timetravel :as tt]
            [event-store.validation :as validation]
            [jsonista.core :as json])
  (:import (java.time Instant)
           (java.util Date)))

(defn- instant->iso-string [^Date d] (str (.toInstant d)))

;; --- PUT /events/{source}/{id} ----------------------------------------------

(defn- read-json-body
  "[:ok parsed] or [:error fields]."
  [request]
  (try
    [:ok (json/read-value (slurp (:body request)) json/keyword-keys-object-mapper)]
    (catch Exception _
      [:error [{:field "$" :reason "body is not valid JSON"}]])))

(defn put-event-handler [conn]
  (fn [request]
    (let [{:keys [source id]} (:path-params request)
          [tag body]          (read-json-body request)
          problems            (if (= :error tag)
                                body
                                (validation/put-body-errors body source id))]
      (if (seq problems)
        (errors/invalid-event-response problems)
        (let [{:keys [status key stored-at stored-hash]} (events/put-event-idempotently! conn body)]
          (case status
            :created        {:status 201 :body {:status "created"
                                                :event {:key key :stored_at (instant->iso-string stored-at)}}}
            :already-stored {:status 200 :body {:status "already_stored"
                                                :event {:key key :stored_at (instant->iso-string stored-at)}}}
            :conflict       (errors/payload-conflict-response stored-hash)))))))

;; --- GET one ----------------------------------------------------------------

(defn get-event-handler [conn]
  (fn [request]
    (let [{:keys [source id]} (:path-params request)]
      (if-let [event (queries/get-event (d/db conn) source id)]
        {:status 200 :body event}
        (errors/not-found-response "event not found")))))

;; --- list and timeline ------------------------------------------------------

(defn- parse-iso-instant-or-invalid [s]
  (try (Date/from (Instant/parse s)) (catch Exception _ ::invalid)))

(defn- parse-query-params
  "Query-string parameters into the options of event-store.queries.
  Returns {:opts m} or {:errors [...]}; every bad parameter is reported at once."
  [params]
  (let [bad    (fn [field reason] {:field field :reason reason})
        parsed (fn [k parse reason]
                 (when-let [raw (get params k)]
                   (let [v (parse raw)]
                     (if (= ::invalid v) {:error (bad k reason)} {:value v}))))
        fields {:from   (parsed "from"  parse-iso-instant-or-invalid "must be an ISO-8601 UTC timestamp")
                :to     (parsed "to"    parse-iso-instant-or-invalid "must be an ISO-8601 UTC timestamp")
                :limit  (parsed "limit" #(or (parse-long %) ::invalid) "must be an integer")
                :order  (parsed "order" #(case % "asc" :asc "desc" :desc ::invalid)
                                "must be asc or desc")}
        errs   (keep (comp :error val) fields)]
    (if (seq errs)
      {:errors (vec errs)}
      {:opts (cond-> (into {} (keep (fn [[k v]] (when v [k (:value v)]))) fields)
               (get params "type")   (assoc :type (get params "type"))
               (get params "source") (assoc :source (get params "source"))
               (get params "cursor") (assoc :cursor (get params "cursor")))})))

(defn- page->response [{:keys [items next-cursor]}]
  {:status 200 :body {:items items :next_cursor next-cursor}})

(defn- paged-handler [run]
  (fn [request]
    (let [{:keys [opts errors]} (parse-query-params (:query-params request))]
      (if errors
        (errors/invalid-query-response errors)
        (page->response (run request opts))))))

(defn list-events-handler [conn]
  (paged-handler (fn [_ opts] (queries/list-events (d/db conn) opts))))

(defn entity-timeline-handler [conn]
  (paged-handler (fn [request opts]
           (let [{:keys [type id]} (:path-params request)]
             (queries/entity-timeline (d/db conn) type id opts)))))

;; --- entity state -----------------------------------------------------------

(defn- parse-instant-param
  "[date-or-nil error-or-nil] for an optional ISO-8601 query parameter."
  [params k]
  (if-let [raw (get params k)]
    (let [v (parse-iso-instant-or-invalid raw)]
      (if (= ::invalid v)
        [nil {:field k :reason "must be an ISO-8601 UTC timestamp"}]
        [v nil]))
    [nil nil]))

(defn entity-state-handler [conn]
  (fn [request]
    (let [params (:query-params request)
          [at at-error] (parse-instant-param params "at")
          [known-at known-at-error] (parse-instant-param params "known_at")
          errors (keep identity [at-error known-at-error])]
      (if (seq errors)
        (errors/invalid-query-response errors)
        (let [{:keys [type id]} (:path-params request)
              db    (cond-> (d/db conn) known-at (tt/known-at known-at))
              state (queries/entity-state db type id
                                          (cond-> {}
                                            (get params "source") (assoc :source (get params "source"))
                                            at (assoc :at at)))]
          (if state
            {:status 200
             :body   (assoc state
                            :entity {:type type :id id}
                            :at (get params "at")
                            :known_at (get params "known_at"))}
            (errors/not-found-response "no events for this entity")))))))
