(ns event-store.validation
  "Validates the body of PUT /events/{source}/{id} against the internal contract.
  The tracker already applied the business rules; this only checks that what
  arrives has the shape the event-store relies on."
  (:require [event-store.json :as ej]
            [malli.core :as m]
            [malli.error :as me]
            [clojure.string :as str])
  (:import (java.time Instant)))

(defn- iso-instant? [s]
  (and (string? s)
       (try (Instant/parse s) true (catch Exception _ false))))

;; Anchored with \z, not $: in Java `$` also matches just before a final newline,
;; so "payment-service\n" would pass a pattern ending in $.
(def ^:private ulid-re #"^[0-9A-HJKMNP-TV-Z]{26}\z")
(def ^:private source-re #"^[a-z0-9._-]{1,64}\z")
;; The lookahead caps the whole type at 128 characters.
(def ^:private event-type-re #"^(?=.{1,128}\z)[a-z0-9_]+(\.[a-z0-9_]+)+\z")
(def ^:private hash-re #"^sha256:[0-9a-f]{64}\z")

(def Timestamp
  [:fn {:error/message "must be an ISO-8601 UTC timestamp"} iso-instant?])

(def Source
  [:re {:error/message "must match [a-z0-9._-], 1 to 64 characters"} source-re])

(def EventId
  [:re {:error/message "must be a ULID (26 characters)"} ulid-re])

(def EventInput
  [:map {:closed true}
   [:id EventId]
   [:event [:re {:error/message "must look like payment.completed (at most 128 characters)"} event-type-re]]
   [:source Source]
   [:entity [:map {:closed true}
             [:type [:string {:min 1 :max 64}]]
             [:id [:string {:min 1 :max 128}]]]]
   [:occurred_at Timestamp]
   [:received_at Timestamp]
   [:properties [:fn {:error/message "must be a JSON object"} map?]]
   [:metadata [:fn {:error/message "must be a JSON object"} map?]]
   [:payload_hash [:re {:error/message "must look like sha256:<64 hex characters>"} hash-re]]])

(defn- schema-field-errors [schema value]
  (for [e (:errors (m/explain schema value))]
    {:field  (str/join "." (map name (:in e)))
     :reason (me/error-message e)}))

(defn- path-param-errors
  "Errors for a value taken from the URL, reported under `field` (for example
  path.id), since the value itself has no field name."
  [field schema value]
  (for [e (schema-field-errors schema value)]
    (assoc e :field field)))

(defn- oversized-json-errors
  "Datomic rejects strings over 4096 characters, and properties and metadata are
  stored as JSON text. Measure the exact text that will be stored (event-store.json)
  so an oversized event is a permanent 422 here, never a retryable 500 later."
  [body]
  (for [field [:properties :metadata]
        :let  [v (get body field)]
        :when (map? v)
        :let  [n (count (ej/value->json-text v))]
        :when (> n ej/max-text-length)]
    {:field  (name field)
     :reason (str "serialized JSON must be at most " ej/max-text-length
                  " characters (is " n ")")}))

(defn put-body-errors
  "Field errors for a PUT body, or an empty seq when it is valid. `path-source`
  and `path-id` come from the URL and must match the body."
  [body path-source path-id]
  (concat
   (path-param-errors "path.source" Source path-source)
   (path-param-errors "path.id" EventId path-id)
   (if (map? body)
     (concat
      (schema-field-errors EventInput body)
      (oversized-json-errors body)
      (when (and (:source body) (not= path-source (:source body)))
        [{:field "source" :reason "does not match the path"}])
      (when (and (:id body) (not= path-id (:id body)))
        [{:field "id" :reason "does not match the path"}]))
     [{:field "$" :reason "body must be a JSON object"}])))
