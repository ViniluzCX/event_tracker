(ns event-store.log
  "One JSON object per line on stdout, for a log collector to read.

  Callers pass a small map of facts (ids, status, durations). Never a payload or a
  token: this namespace writes exactly what it is given."
  (:require [jsonista.core :as json])
  (:import (java.time Instant)))

(defn log!
  "Writes one line: time, level, service, message, then the entries of `fields`.
  A newline inside any value is escaped by the JSON encoding, so a value cannot
  start a second log line."
  [level message fields]
  (let [line (json/write-value-as-string
              (into {"time" (str (Instant/now))
                     "level" (name level)
                     "service" "event-store"
                     "message" message}
                    (map (fn [[k v]] [(name k) v]))
                    fields))]
    (println line)
    (flush)))
