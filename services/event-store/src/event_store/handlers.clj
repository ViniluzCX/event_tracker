(ns event-store.handlers
  "Ring handlers for the contract's routes. Each one turns a domain result into
  the status code the tracker's worker expects (see event-store.errors)."
  (:require [datomic.client.api :as d]
            [event-store.errors :as errors]
            [event-store.events :as events]
            [event-store.queries :as queries]
            [event-store.validation :as validation]
            [jsonista.core :as json])
  (:import (java.time Instant)
           (java.util Date)))

(defn- iso [^Date d] (str (.toInstant d)))

;; --- PUT /events/{source}/{id} ----------------------------------------------

(defn- read-body
  "[:ok parsed] or [:error fields]."
  [request]
  (try
    [:ok (json/read-value (slurp (:body request)) json/keyword-keys-object-mapper)]
    (catch Exception _
      [:error [{:field "$" :reason "body is not valid JSON"}]])))

(defn put-event [conn]
  (fn [request]
    (let [{:keys [source id]} (:path-params request)
          [tag body]          (read-body request)
          problems            (if (= :error tag)
                                body
                                (validation/event-errors body source id))]
      (if (seq problems)
        (errors/invalid-event problems)
        (let [{:keys [status key stored-at stored-hash]} (events/put-event! conn body)]
          (case status
            :created        {:status 201 :body {:status "created"
                                                :event {:key key :stored_at (iso stored-at)}}}
            :already-stored {:status 200 :body {:status "already_stored"
                                                :event {:key key :stored_at (iso stored-at)}}}
            :conflict       (errors/payload-conflict stored-hash)))))))

;; --- GET one ----------------------------------------------------------------

(defn get-event [conn]
  (fn [request]
    (let [{:keys [source id]} (:path-params request)]
      (if-let [event (queries/get-event (d/db conn) source id)]
        {:status 200 :body event}
        (errors/not-found "event not found")))))

;; --- list and timeline ------------------------------------------------------

(defn- parse-instant [s]
  (try (Date/from (Instant/parse s)) (catch Exception _ ::invalid)))

(defn- query-opts
  "Query-string parameters into the options of event-store.queries.
  Returns {:opts m} or {:errors [...]}; every bad parameter is reported at once."
  [params]
  (let [bad    (fn [field reason] {:field field :reason reason})
        parsed (fn [k parse reason]
                 (when-let [raw (get params k)]
                   (let [v (parse raw)]
                     (if (= ::invalid v) {:error (bad k reason)} {:value v}))))
        fields {:from   (parsed "from"  parse-instant "must be an ISO-8601 UTC timestamp")
                :to     (parsed "to"    parse-instant "must be an ISO-8601 UTC timestamp")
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

(defn- page-response [{:keys [items next-cursor]}]
  {:status 200 :body {:items items :next_cursor next-cursor}})

(defn- paged [run]
  (fn [request]
    (let [{:keys [opts errors]} (query-opts (:query-params request))]
      (if errors
        (errors/invalid-query errors)
        (page-response (run request opts))))))

(defn list-events [conn]
  (paged (fn [_ opts] (queries/list-events (d/db conn) opts))))

(defn timeline [conn]
  (paged (fn [request opts]
           (let [{:keys [type id]} (:path-params request)]
             (queries/timeline (d/db conn) type id opts)))))
