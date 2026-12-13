(ns event-store.timetravel-test
  (:require [clojure.test :refer [deftest is testing]]
            [datomic.client.api :as d]
            [event-store.fixtures :as fx]
            [event-store.queries :as q]
            [event-store.timetravel :as tt]))

(defn- ids [page] (mapv :id (:items page)))

(deftest known-at-test
  (let [conn (fx/conn-with-schema)
        _    (fx/put! conn {:id "A" :occurred_at "2026-12-12T10:00:00Z"})
        t1   (:t (d/db conn))
        _    (fx/put! conn {:id "B" :occurred_at "2026-12-12T10:05:00Z"})
        db   (d/db conn)]

    (testing "the present sees both events"
      (is (= ["A" "B"] (ids (q/list-events db {:order :asc})))))

    (testing "a past view, by transaction number, sees only what existed then"
      (is (= ["A"] (ids (q/list-events (tt/known-at db t1) {:order :asc})))))

    (testing "the past view is read-only history: later writes do not leak into it"
      (let [past (tt/known-at db t1)]
        (fx/put! conn {:id "C" :occurred_at "2026-12-12T10:10:00Z"})
        (is (= ["A"] (ids (q/list-events past {:order :asc}))))))))

(deftest known-at-instant-test
  (testing "a past view by instant: the tx-instant of an event includes it, a later one does not"
    (let [conn  (fx/conn-with-schema)
          ;; Instants have millisecond resolution and do not identify one transaction.
          ;; Without this pause the schema and A can share a millisecond, and as-of
          ;; that instant resolves to the schema transaction, hiding A. (Measured:
          ;; every failure in 300 runs happened when the two shared a millisecond.)
          _     (Thread/sleep 15)
          a     (fx/put! conn {:id "A"})
          _     (Thread/sleep 15)
          _     (fx/put! conn {:id "B" :occurred_at "2026-12-12T10:05:00Z"})
          db    (d/db conn)
          at-a  (tt/known-at db (:stored-at a))]
      (is (= ["A"] (ids (q/list-events at-a {:order :asc}))))
      (is (= #{"A" "B"} (set (ids (q/list-events db {}))))))))

(deftest late-event-test
  (testing "occurred-at order and arrival (tx-instant) order are different things"
    (let [conn (fx/conn-with-schema)
          ;; A happened at 10:00 and was recorded first.
          _    (fx/put! conn {:id "A" :occurred_at "2026-12-12T10:00:00Z"})
          t1   (:t (d/db conn))
          _    (Thread/sleep 15)
          ;; B happened EARLIER (09:00) but only reached the system afterwards.
          _    (fx/put! conn {:id "B" :occurred_at "2026-12-12T09:00:00Z"})
          db   (d/db conn)
          all  (:items (q/list-events db {:order :asc}))]

      (testing "the timeline (occurred-at) puts the late event first"
        (is (= ["B" "A"] (mapv :id all))))

      (testing "arrival order (stored_at) puts it last"
        ;; Compare instants, not strings: Instant/toString drops a zero fraction ("...:25Z"),
        ;; and as text "Z" sorts after "." so the order would depend on the millisecond.
        (is (= ["A" "B"] (mapv :id (sort-by #(java.time.Instant/parse (:stored_at %)) all)))))

      (testing "what the system knew before it arrived does not include it"
        (is (= ["A"] (ids (q/list-events (tt/known-at db t1) {:order :asc}))))))))

(deftest event-history-test
  (let [conn (fx/conn-with-schema)
        _    (fx/put! conn {:id "A" :event "payment.created"})
        t1   (:t (d/db conn))]

    (testing "an unknown event has no history"
      (is (nil? (tt/event-history (d/db conn) "payment-service" "nope"))))

    (testing "an untouched event: every fact was asserted once, in one transaction"
      (let [h (tt/event-history (d/db conn) "payment-service" "A")]
        (is (every? :added? h))
        (is (= 1 (count (distinct (map :tx-instant h)))))
        (is (= "payment.created"
               (:value (first (filter #(= :event/type (:attribute %)) h)))))))

    (testing "a correction keeps the old value as a retraction instead of erasing it"
      ;; Production code never mutates an event. This raw transaction simulates a
      ;; manual correction to show what Datomic would keep.
      (Thread/sleep 15)
      (d/transact conn {:tx-data [{:event/key "payment-service:A" :event/type "payment.corrected"}]})
      (let [db (d/db conn)
            h  (filter #(= :event/type (:attribute %))
                       (tt/event-history db "payment-service" "A"))]
        (is (= [["payment.created"   true]
                ["payment.created"   false]
                ["payment.corrected" true]]
               (mapv (juxt :value :added?) h)))

        (testing "and as-of still shows the value before the correction"
          (is (= "payment.created"
                 (:event (q/get-event (tt/known-at db t1) "payment-service" "A"))))
          (is (= "payment.corrected"
                 (:event (q/get-event db "payment-service" "A")))))))))
