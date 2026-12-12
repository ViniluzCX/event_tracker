(ns event-store.core
  "Ponto de entrada: sobe e derruba o servidor HTTP."
  (:require [event-store.http :as http]
            [ring.adapter.jetty :as jetty])
  (:gen-class))

(defn port
  "Porta lida de EVENT_STORE_PORT (padrão 3000)."
  []
  (parse-long (or (System/getenv "EVENT_STORE_PORT") "3000")))

(defn start!
  "Sobe o Jetty sem bloquear a thread. Devolve o servidor."
  [p]
  (jetty/run-jetty (http/app) {:port p :join? false}))

(defn stop!
  [server]
  (.stop server))

(defn -main [& _args]
  (let [p (port)]
    (start! p)
    (println (str "event-store ouvindo na porta " p))))
