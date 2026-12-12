(ns event-store.validation
  "Validates the body of PUT /events/{source}/{id} against the internal contract.
  The tracker already applied the business rules; this only checks that what
  arrives has the shape the event-store relies on."
  (:require [malli.core :as m]
            [malli.error :as me]
            [clojure.string :as str])
  (:import (java.time Instant)))

(defn- iso-instant? [s]
  (and (string? s)
       (try (Instant/parse s) true (catch Exception _ false))))

(def ^:private ulid-re #"^[0-9A-HJKMNP-TV-Z]{26}$")
(def ^:private source-re #"^[a-z0-9._-]{1,64}$")
(def ^:private event-type-re #"^[a-z0-9_]+(\.[a-z0-9_]+)+$")
(def ^:private hash-re #"^sha256:[0-9a-f]{64}$")

(def Timestamp
  [:fn {:error/message "must be an ISO-8601 UTC timestamp"} iso-instant?])

(def Source
  [:re {:error/message "must match [a-z0-9._-], 1 to 64 characters"} source-re])

(def EventId
  [:re {:error/message "must be a ULID (26 characters)"} ulid-re])

(def EventInput
  [:map {:closed true}
   [:id EventId]
   [:event [:re {:error/message "must look like payment.completed"} event-type-re]]
   [:source Source]
   [:entity [:map {:closed true}
             [:type [:string {:min 1 :max 64}]]
             [:id [:string {:min 1 :max 128}]]]]
   [:occurred_at Timestamp]
   [:received_at Timestamp]
   [:properties [:fn {:error/message "must be a JSON object"} map?]]
   [:metadata [:fn {:error/message "must be a JSON object"} map?]]
   [:payload_hash [:re {:error/message "must look like sha256:<64 hex characters>"} hash-re]]])

(defn- field-errors [schema value]
  (for [e (:errors (m/explain schema value))]
    {:field  (str/join "." (map name (:in e)))
     :reason (me/error-message e)}))

(defn event-errors
  "Field errors for a PUT body, or an empty seq when it is valid. `path-source`
  and `path-id` come from the URL and must match the body."
  [body path-source path-id]
  (concat
   (field-errors Source path-source)
   (field-errors EventId path-id)
   (if (map? body)
     (concat
      (field-errors EventInput body)
      (when (and (:source body) (not= path-source (:source body)))
        [{:field "source" :reason "does not match the path"}])
      (when (and (:id body) (not= path-id (:id body)))
        [{:field "id" :reason "does not match the path"}]))
     [{:field "$" :reason "body must be a JSON object"}])))
