(ns event-store.core
  "Entry point: connects to Datomic, installs the schema and starts the HTTP server."
  (:require [clojure.string :as str]
            [event-store.db :as db]
            [event-store.http :as http]
            [event-store.schema :as schema]
            [ring.adapter.jetty :as jetty])
  (:gen-class))

(defn port-from-env
  "Port read from EVENT_STORE_PORT (default 3000)."
  []
  (parse-long (or (System/getenv "EVENT_STORE_PORT") "3000")))

(defn start-server!
  "Starts Jetty without blocking the current thread and returns the server.
  `conn` is a Datomic connection with the schema installed; `token` is the shared
  secret for the internal API. Port 0 picks a free port (used by the tests)."
  [{:keys [port conn token]}]
  (jetty/run-jetty (http/build-ring-app {:conn conn :token token})
                   {:port port :join? false}))

(defn stop-server! [server]
  (.stop server))

(defn listening-port
  "The port a started server is actually listening on."
  [server]
  (.getLocalPort (first (.getConnectors server))))

(defn- exit-with-error! [message]
  (binding [*out* *err*]
    (println (str "event-store: " message)))
  (System/exit 1))

(defn -main [& _args]
  (let [token (System/getenv "INTERNAL_TOKEN")]
    ;; Refuse to start rather than run with an open internal API.
    (when (str/blank? token)
      (exit-with-error! "INTERNAL_TOKEN is not set; refusing to start without authentication"))
    (let [{:keys [db-name] :as config} (db/config-from-env)
          conn   (db/connect-or-create-database! (db/build-datomic-client config) db-name)
          _      (schema/install-schema! conn)
          p      (port-from-env)
          server (start-server! {:port p :conn conn :token token})]
      (.addShutdownHook (Runtime/getRuntime) (Thread. ^Runnable #(stop-server! server)))
      (println (str "event-store listening on port " p
                    ", data in " (:storage-dir config))))))
