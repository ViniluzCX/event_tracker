(ns event-store.errors
  "Error responses in the contract's format:
  {\"error\": {\"code\": ..., \"message\": ..., \"details\": {...}}}.

  Which status means what (and what the tracker's Oban worker does with it):
    401  unauthorized         bad or missing token
    404  not_found            no such event
    409  payload_conflict     key exists with a different payload   (permanent)
    422  invalid_event        PUT body does not match the contract  (permanent)
    422  invalid_query        bad filter, cursor or pagination      (permanent)
    422  too_many_events     an entity has too many events to work out its state
    503  datomic_unavailable  transient database failure           (retry)
    500  internal_error       a bug on our side                     (retry)")

(defn error-response
  "A Ring response carrying the contract's error body."
  ([status code message] (error-response status code message {}))
  ([status code message details]
   {:status status
    :body   {:error {:code code :message message :details details}}}))

(def unauthorized-response
  (assoc-in (error-response 401 "unauthorized" "missing or invalid internal token")
            [:headers "WWW-Authenticate"] "Bearer"))

(defn not-found-response [message] (error-response 404 "not_found" message))

(defn invalid-event-response [fields]
  (error-response 422 "invalid_event" "body does not match the contract" {:fields (vec fields)}))

(defn invalid-query-response [fields]
  (error-response 422 "invalid_query" "invalid query parameters" {:fields (vec fields)}))

(defn too-many-events-response [limit found]
  (error-response 422 "too_many_events"
                  "the entity has more events than a state can be worked out from"
                  {:limit limit :found found}))

(defn payload-conflict-response [stored-hash]
  (error-response 409 "payload_conflict" "event key already stored with a different payload"
         {:stored_hash stored-hash}))

(def datomic-unavailable-response
  (error-response 503 "datomic_unavailable" "could not reach Datomic"))

(def internal-error-response
  (error-response 500 "internal_error" "unexpected error"))

(def ^:private transient-categories
  #{:cognitect.anomalies/unavailable
    :cognitect.anomalies/busy
    :cognitect.anomalies/interrupted})

(defn transient-datomic-anomaly?
  "True for Datomic anomalies that are worth retrying."
  [e]
  (contains? transient-categories (:cognitect.anomalies/category (ex-data e))))
