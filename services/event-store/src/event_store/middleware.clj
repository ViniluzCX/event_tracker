(ns event-store.middleware
  "Cross-cutting HTTP concerns. From outermost to innermost, as http/build-ring-app applies them:
  request-id, json encoding, error translation, authentication."
  (:require [clojure.string :as str]
            [event-store.errors :as errors]
            [event-store.log :as log]
            [jsonista.core :as json])
  (:import (java.security MessageDigest)
           (java.util UUID)))

;; --- request id -------------------------------------------------------------

(def ^:private safe-request-id #"^[A-Za-z0-9._-]{1,128}$")

(defn wrap-request-id
  "Echoes a well-formed X-Request-Id or generates one, and always returns it.
  A caller-supplied value is only trusted if it is short and made of safe
  characters, so it cannot inject anything into logs or headers."
  [handler]
  (fn [request]
    (let [incoming (get-in request [:headers "x-request-id"])
          id       (if (and incoming (re-matches safe-request-id incoming))
                     incoming
                     (str (UUID/randomUUID)))
          response (handler (assoc request :request-id id))]
      (assoc-in response [:headers "X-Request-Id"] id))))

;; --- request log ------------------------------------------------------------

(def ^:private unlogged-paths
  "The Compose healthcheck calls this every few seconds; logging it would drown the rest."
  #{"/internal/v1/health"})

(defn wrap-request-logging
  "One log line per request: method, path, status, duration and the request id. It sits
  just inside wrap-request-id, so the id is known and the status is the final one."
  [handler]
  (fn [request]
    (let [started  (System/nanoTime)
          response (handler request)]
      (when-not (contains? unlogged-paths (:uri request))
        (log/log! :info "request"
                  {:request_id  (:request-id request)
                   :method      (str/upper-case (name (:request-method request)))
                   :path        (:uri request)
                   :status      (:status response)
                   :duration_ms (quot (- (System/nanoTime) started) 1000000)}))
      response)))

;; --- json -------------------------------------------------------------------

(defn wrap-json-response
  "Encodes a collection :body as JSON and sets the Content-Type. Leaves
  responses without a body, or with a string body, untouched."
  [handler]
  (fn [request]
    (let [response (handler request)
          body     (:body response)]
      (if (coll? body)
        (-> response
            (assoc :body (json/write-value-as-string body))
            (assoc-in [:headers "Content-Type"] "application/json; charset=utf-8"))
        response))))

;; --- errors -----------------------------------------------------------------

(defn- log-unexpected-error!
  "Logs the kind of error and its message, never the stack or the request body."
  [request e]
  (log/log! :error "unexpected error"
            {:request_id (:request-id request)
             :error      (.getName (class e))
             :detail     (ex-message e)}))

(defn wrap-errors
  "Turns exceptions into contract errors so no stack trace or internal message
  ever reaches the client.
    :invalid_query                 -> 422
    transient Datomic anomaly      -> 503 (the caller should retry)
    anything else                  -> 500"
  [handler]
  (fn [request]
    (try
      (handler request)
      (catch clojure.lang.ExceptionInfo e
        (cond
          (= :invalid_query (:code (ex-data e)))
          (errors/invalid-query-response (:fields (ex-data e)))

          (= :too_many_events (:code (ex-data e)))
          (errors/too-many-events-response (:limit (ex-data e)) (:found (ex-data e)))

          (errors/transient-datomic-anomaly? e)
          (do (log-unexpected-error! request e) errors/datomic-unavailable-response)

          :else
          (do (log-unexpected-error! request e) errors/internal-error-response)))
      (catch Throwable e
        (log-unexpected-error! request e)
        errors/internal-error-response))))

;; --- authentication ---------------------------------------------------------

(defn- sha256-bytes ^bytes [^String s]
  (.digest (MessageDigest/getInstance "SHA-256") (.getBytes s "UTF-8")))

(defn token-matches-in-constant-time?
  "Constant-time comparison. Both sides are hashed first, so the comparison
  always runs over 32 bytes regardless of the lengths involved, and
  MessageDigest/isEqual does not stop at the first differing byte."
  [expected provided]
  (MessageDigest/isEqual (sha256-bytes expected) (sha256-bytes provided)))

(defn- extract-bearer-token [request]
  (some->> (get-in request [:headers "authorization"])
           (re-matches #"(?i)^Bearer\s+(\S+)$")
           second))

(def ^:private public-paths #{"/internal/v1/health"})

(defn wrap-auth
  "Requires `Authorization: Bearer <token>` on every route except the health
  check, which the Compose healthcheck calls without credentials. Unknown
  routes also require the token, so unauthenticated callers cannot probe which
  routes exist."
  [handler token]
  (when (str/blank? token)
    (throw (IllegalArgumentException. "internal token must not be blank")))
  (fn [request]
    (if (or (contains? public-paths (:uri request))
            (some->> (extract-bearer-token request) (token-matches-in-constant-time? token)))
      (handler request)
      errors/unauthorized-response)))
