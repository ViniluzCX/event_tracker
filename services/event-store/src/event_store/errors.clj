(ns event-store.errors
  "Error responses in the contract's format:
  {\"error\": {\"code\": ..., \"message\": ..., \"details\": {...}}}.

  Which status means what (and what the tracker's Oban worker does with it):
    401  unauthorized         bad or missing token
    404  not_found            no such event
    409  payload_conflict     key exists with a different payload   (permanent)
    422  invalid_event        PUT body does not match the contract  (permanent)
    422  invalid_query        bad filter, cursor or pagination      (permanent)
    503  datomic_unavailable  transient database failure           (retry)
    500  internal_error       a bug on our side                     (retry)")

(defn error
  "A Ring response carrying the contract's error body."
  ([status code message] (error status code message {}))
  ([status code message details]
   {:status status
    :body   {:error {:code code :message message :details details}}}))

(def unauthorized
  (assoc-in (error 401 "unauthorized" "missing or invalid internal token")
            [:headers "WWW-Authenticate"] "Bearer"))

(defn not-found [message] (error 404 "not_found" message))

(defn invalid-event [fields]
  (error 422 "invalid_event" "body does not match the contract" {:fields (vec fields)}))

(defn invalid-query [fields]
  (error 422 "invalid_query" "invalid query parameters" {:fields (vec fields)}))

(defn payload-conflict [stored-hash]
  (error 409 "payload_conflict" "event key already stored with a different payload"
         {:stored_hash stored-hash}))

(def datomic-unavailable
  (error 503 "datomic_unavailable" "could not reach Datomic"))

(def internal-error
  (error 500 "internal_error" "unexpected error"))

(def ^:private transient-categories
  #{:cognitect.anomalies/unavailable
    :cognitect.anomalies/busy
    :cognitect.anomalies/interrupted})

(defn transient?
  "True for Datomic anomalies that are worth retrying."
  [e]
  (contains? transient-categories (:cognitect.anomalies/category (ex-data e))))
