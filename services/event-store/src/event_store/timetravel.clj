(ns event-store.timetravel
  "Datomic's two time-travel tools, applied to events.

  Every event has three times (ADR 0001):
    occurred-at  when it happened, reported by the client
    received-at  when the tracker accepted it
    tx-instant   when Datomic recorded it (exposed as stored_at)

  Datomic only knows the last one. So:
  - ordering a timeline uses occurred-at (an attribute we store);
  - `known-at` answers \"what did the system know at instant T?\" using tx-instant.
  A late event (it happened at 09:00 but arrived at 11:00) sorts early in the
  timeline, yet is invisible to `known-at` 10:30.

  Not exposed over HTTP yet: there is no product need for it (the contract only
  reserves the idea)."
  (:require [datomic.client.api :as d]))

(defn known-at
  "The database as it was at `t`: an instant (java.util.Date), a transaction
  number or a transaction id. Every query in event-store.queries accepts it in
  place of a normal db value, so a past view needs no extra code.

  Prefer a transaction number when you have one. An instant has millisecond
  resolution and is not unique: when several transactions share a millisecond,
  as-of that instant resolves to the first of them and hides the later ones. So
  `(known-at db stored-at)` can miss an event written in the same millisecond as
  an earlier transaction. If this is ever exposed over HTTP, document that
  instants are only precise to the millisecond."
  [db t]
  (try
    (d/as-of db t)
    (catch clojure.lang.ExceptionInfo e
      ;; Datomic refuses an instant after its latest transaction ("Db not yet
      ;; available"), and reports it as :unavailable, which this service treats as a
      ;; failure worth retrying. It is not: nothing has happened since, so what the
      ;; system knew at that instant is the database as it is now.
      (if (re-find #"Db not yet available" (str (ex-message e)))
        db
        (throw e)))))

(defn event-history
  "Every assertion and retraction ever made about an event, oldest first, as
  [{:attribute kw :value v :tx-instant inst :added? bool}]. Returns nil for an
  unknown event.

  Events are immutable in normal operation, so this is usually one transaction.
  It becomes interesting when a fact is corrected: Datomic keeps the old value
  as a retraction instead of overwriting it."
  [db source id]
  (when-let [eid (ffirst (d/q '[:find ?e :in $ ?k :where [?e :event/key ?k]]
                              db (str source ":" id)))]
    (->> (d/q '[:find ?attr ?v ?t ?added
                :in $ ?e
                :where [?e ?a ?v ?tx ?added]
                [?a :db/ident ?attr]
                [?tx :db/txInstant ?t]]
              (d/history db) eid)
         (map (fn [[attr v t added]]
                {:attribute attr :value v :tx-instant t :added? added}))
         ;; retractions before assertions inside the same transaction
         (sort-by (juxt :tx-instant :added? :attribute)))))
