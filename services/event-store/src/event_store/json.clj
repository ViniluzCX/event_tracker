(ns event-store.json
  "The one place that turns data into the JSON text stored in Datomic.

  Validation measures this exact text, and the writer stores this exact text, so
  the size check can never disagree with what Datomic receives."
  (:require [jsonista.core :as json]))

(def max-text-length
  "Datomic rejects any string longer than 4096 characters (\"Item too large\").
  It counts Java chars (UTF-16 units), which is what `count` returns on a String:
  2048 emoji pass, 2049 do not."
  4096)

(defn value->json-text
  "The JSON text for `value`."
  [value]
  (json/write-value-as-string value))
