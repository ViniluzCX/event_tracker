(ns event-store.middleware
  "Cross-cutting HTTP concerns. From outermost to innermost, as http/build-ring-app applies them:
  request-id, json encoding, error translation, authentication."
  (:require [clojure.string :as str]
            [event-store.errors :as errors]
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

(defn- log-unexpected-error! [request e]
  (binding [*out* *err*]
    (println (str "ERROR request-id=" (:request-id request)
                  " " (.getName (class e)) ": " (ex-message e)))))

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
