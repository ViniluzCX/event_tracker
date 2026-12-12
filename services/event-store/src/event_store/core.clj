(ns event-store.core
  "Entry point: starts and stops the HTTP server."
  (:require [event-store.http :as http]
            [ring.adapter.jetty :as jetty])
  (:gen-class))

(defn port
  "Port read from EVENT_STORE_PORT (default 3000)."
  []
  (parse-long (or (System/getenv "EVENT_STORE_PORT") "3000")))

(defn start!
  "Starts Jetty without blocking the current thread. Returns the server."
  [p]
  (jetty/run-jetty (http/app) {:port p :join? false}))

(defn stop!
  [server]
  (.stop server))

(defn -main [& _args]
  (let [p (port)]
    (start! p)
    (println (str "event-store listening on port " p))))
