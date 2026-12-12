(ns event-store.core
  "Entry point: connects to Datomic, installs the schema and starts the HTTP server."
  (:require [clojure.string :as str]
            [event-store.db :as db]
            [event-store.http :as http]
            [event-store.schema :as schema]
            [ring.adapter.jetty :as jetty])
  (:gen-class))

(defn port
  "Port read from EVENT_STORE_PORT (default 3000)."
  []
  (parse-long (or (System/getenv "EVENT_STORE_PORT") "3000")))

(defn start!
  "Starts Jetty without blocking the current thread and returns the server.
  `conn` is a Datomic connection with the schema installed; `token` is the shared
  secret for the internal API. Port 0 picks a free port (used by the tests)."
  [{:keys [port conn token]}]
  (jetty/run-jetty (http/app {:conn conn :token token})
                   {:port port :join? false}))

(defn stop! [server]
  (.stop server))

(defn local-port
  "The port a started server is actually listening on."
  [server]
  (.getLocalPort (first (.getConnectors server))))

(defn- fail! [message]
  (binding [*out* *err*]
    (println (str "event-store: " message)))
  (System/exit 1))

(defn -main [& _args]
  (let [token (System/getenv "INTERNAL_TOKEN")]
    ;; Refuse to start rather than run with an open internal API.
    (when (str/blank? token)
      (fail! "INTERNAL_TOKEN is not set; refusing to start without authentication"))
    (let [{:keys [db-name] :as config} (db/config-from-env)
          conn   (db/connect! (db/client config) db-name)
          _      (schema/install! conn)
          p      (port)
          server (start! {:port p :conn conn :token token})]
      (.addShutdownHook (Runtime/getRuntime) (Thread. ^Runnable #(stop! server)))
      (println (str "event-store listening on port " p
                    ", data in " (:storage-dir config))))))
