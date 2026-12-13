(ns event-store.queries-test
  (:require [clojure.test :refer [deftest is testing]]
            [event-store.fixtures :as fx]
            [event-store.queries :as q]
            [datomic.client.api :as d])
  (:import (clojure.lang ExceptionInfo)))

(defn- seed!
  "Five events. 02 (payment) and 04 (user) share the same occurred_at on purpose,
  and 05 is inserted last although it happened first (a late arrival)."
  []
  (let [conn (fx/conn-with-schema)
        put! (partial fx/put! conn)]
    (put! {:id "01" :event "payment.created"    :occurred_at "2026-12-12T10:00:00Z"
           :entity {:type "payment" :id "p1"}})
    (put! {:id "02" :event "payment.processing" :occurred_at "2026-12-12T10:05:00Z"
           :entity {:type "payment" :id "p1"}})
    (put! {:id "03" :event "payment.completed"  :occurred_at "2026-12-12T10:10:00Z"
           :entity {:type "payment" :id "p1"}})
    (put! {:id "04" :event "user.created" :source "user-service"
           :occurred_at "2026-12-12T10:05:00Z" :entity {:type "user" :id "u1"}})
    (put! {:id "05" :event "payment.created"    :occurred_at "2026-12-12T09:00:00Z"
           :entity {:type "payment" :id "p2"}})
    conn))

(defn- ids [page] (mapv :id (:items page)))

(defn- all-pages
  "Follows next-cursor until it is nil. Returns the ids of every page, in order."
  [f]
  (loop [cursor nil, acc []]
    (let [p (f cursor)
          acc (conj acc (ids p))]
      (if-let [nc (:next-cursor p)]
        (recur nc acc)
        acc))))

(defn- thrown-code [f]
  (try (f) nil
       (catch ExceptionInfo e (:code (ex-data e)))))

(deftest get-event-test
  (let [db (d/db (seed!))]
    (testing "returns the contract's EventRecord shape"
      (let [e (q/get-event db "payment-service" "01")]
        (is (= "01" (:id e)))
        (is (= "payment.created" (:event e)))
        (is (= {:type "payment" :id "p1"} (:entity e)))
        (is (= "2026-12-12T10:00:00Z" (:occurred_at e)))
        (is (= {:amount 15000 :currency "BRL"} (:properties e)))
        (is (string? (:stored_at e)))))
    (testing "an unknown event is nil"
      (is (nil? (q/get-event db "payment-service" "nope"))))))

(deftest list-order-test
  (let [db (d/db (seed!))]
    (testing "newest first by default; equal occurred_at is broken by key"
      (is (= ["03" "04" "02" "01" "05"] (ids (q/list-events db {})))))
    (testing "oldest first with :asc"
      (is (= ["05" "01" "02" "04" "03"] (ids (q/list-events db {:order :asc})))))))

(deftest list-filters-test
  (let [db (d/db (seed!))]
    (testing "by type"
      (is (= ["01" "05"] (ids (q/list-events db {:type "payment.created"})))))
    (testing "by source"
      (is (= ["04"] (ids (q/list-events db {:source "user-service"})))))
    (testing "from is inclusive and to is exclusive"
      (is (= ["01" "02" "04"]
             (ids (q/list-events db {:order :asc
                                     :from  #inst "2026-12-12T10:00:00Z"
                                     :to    #inst "2026-12-12T10:10:00Z"})))))
    (testing "filters combine with AND"
      (is (= ["05"] (ids (q/list-events db {:type "payment.created"
                                            :to   #inst "2026-12-12T10:00:00Z"})))))))

(deftest pagination-test
  (let [db (d/db (seed!))]
    (testing "pages cover every event exactly once, newest first"
      (is (= [["03" "04"] ["02" "01"] ["05"]]
             (all-pages #(q/list-events db {:limit 2 :cursor %})))))
    (testing "and oldest first"
      (is (= [["05" "01"] ["02" "04"] ["03"]]
             (all-pages #(q/list-events db {:limit 2 :order :asc :cursor %})))))
    (testing "the last page has no cursor, even when it is exactly full"
      (let [p (q/list-events db {:limit 5})]
        (is (= 5 (count (:items p))))
        (is (nil? (:next-cursor p)))))
    (testing "the cursor round-trips"
      (let [c {:occurred-at #inst "2026-12-12T10:05:00Z" :key "payment-service:02"}]
        (is (= c (q/decode-cursor (q/encode-cursor c))))))))

(deftest pagination-is-stable-test
  (testing "an event that arrives between two requests does not shift or repeat pages"
    (let [conn  (seed!)
          page1 (q/list-events (d/db conn) {:limit 2})
          _     (fx/put! conn {:id "06" :event "payment.created"
                               :occurred_at "2026-12-12T10:30:00Z"
                               :entity {:type "payment" :id "p9"}})
          rest* (all-pages #(q/list-events (d/db conn) {:limit 2 :cursor (or % (:next-cursor page1))}))]
      (is (= ["03" "04"] (ids page1)))
      (is (= [["02" "01"] ["05"]] rest*)))))

(deftest timeline-test
  (let [db (d/db (seed!))]
    (testing "an entity's events, oldest first by default"
      (is (= ["01" "02" "03"] (ids (q/entity-timeline db "payment" "p1" {})))))
    (testing "only that entity's events"
      (is (= ["05"] (ids (q/entity-timeline db "payment" "p2" {})))))
    (testing "newest first with :desc"
      (is (= ["03" "02" "01"] (ids (q/entity-timeline db "payment" "p1" {:order :desc})))))
    (testing "paginates like the list"
      (is (= [["01" "02"] ["03"]]
             (all-pages #(q/entity-timeline db "payment" "p1" {:limit 2 :cursor %})))))
    (testing "an entity with no events is an empty page, not an error"
      (is (= {:items [] :next-cursor nil} (q/entity-timeline db "payment" "ghost" {}))))
    (testing "entity type and id are matched together"
      (is (= [] (ids (q/entity-timeline db "user" "p1" {})))))))

(deftest timeline-source-filter-test
  (let [conn (fx/conn-with-schema)
        put! (partial fx/put! conn)
        _    (do (put! {:id "a1" :occurred_at "2026-12-12T10:00:00Z" :entity {:type "payment" :id "p1"}})
                 (put! {:id "b1" :source "other-service" :occurred_at "2026-12-12T10:01:00Z"
                        :entity {:type "payment" :id "p1"}})
                 (put! {:id "a2" :occurred_at "2026-12-12T10:02:00Z" :entity {:type "payment" :id "p1"}})
                 (put! {:id "a3" :occurred_at "2026-12-12T10:03:00Z" :entity {:type "payment" :id "p1"}}))
        db   (d/db conn)]
    (testing "without :source the timeline has every service's events"
      (is (= ["a1" "b1" "a2" "a3"] (ids (q/entity-timeline db "payment" "p1" {})))))
    (testing "with :source only that service's events"
      (is (= ["a1" "a2" "a3"] (ids (q/entity-timeline db "payment" "p1" {:source "payment-service"}))))
      (is (= ["b1"] (ids (q/entity-timeline db "payment" "p1" {:source "other-service"}))))
      (is (= [] (ids (q/entity-timeline db "payment" "p1" {:source "nobody"})))))
    (testing "pages are full: the filter applies before paging, not after"
      (is (= [["a1" "a2"] ["a3"]]
             (all-pages #(q/entity-timeline db "payment" "p1" {:source "payment-service" :limit 2 :cursor %})))))))

(deftest invalid-input-test
  (let [db (d/db (seed!))]
    (testing "a cursor that is not ours"
      (is (= :invalid_query (thrown-code #(q/list-events db {:cursor "not-a-cursor"})))))
    (testing "limit out of range"
      (is (= :invalid_query (thrown-code #(q/list-events db {:limit 0}))))
      (is (= :invalid_query (thrown-code #(q/list-events db {:limit 201})))))
    (testing "unknown order"
      (is (= :invalid_query (thrown-code #(q/list-events db {:order :sideways})))))
    (testing "the maximum limit is accepted"
      (is (= 5 (count (:items (q/list-events db {:limit 200}))))))))

;; --- entity state -------------------------------------------------------------

(defn- seed-payment! []
  (let [conn (fx/conn-with-schema)
        put! (partial fx/put! conn)
        entity {:type "payment" :id "p1"}]
    (put! {:id "A" :occurred_at "2026-12-12T10:00:00Z" :entity entity
           :properties {:amount 15000 :status "pending"}})
    (put! {:id "B" :occurred_at "2026-12-12T10:05:00Z" :entity entity
           :properties {:status "processing"}})
    (put! {:id "C" :occurred_at "2026-12-12T10:10:00Z" :entity entity
           :properties {:status "completed" :method "pix"}})
    (put! {:id "X" :source "other-service" :occurred_at "2026-12-12T10:20:00Z" :entity entity
           :properties {:status "from-another-service" :extra true}})
    conn))

(defn- instant [s] (java.util.Date/from (java.time.Instant/parse s)))

(deftest entity-state-test
  (let [db (d/db (seed-payment!))]
    (testing "the state of the whole history, from every service"
      (let [r (q/entity-state db "payment" "p1" {})]
        (is (= {:amount 15000 :status "from-another-service" :method "pix" :extra true} (:state r)))
        (is (= 4 (:event_count r)))))
    (testing ":source keeps only that service's events"
      (let [r (q/entity-state db "payment" "p1" {:source "payment-service"})]
        (is (= {:amount 15000 :status "completed" :method "pix"} (:state r)))
        (is (= 3 (:event_count r)))
        (is (= "C" (get-in r [:last_event :id])))))
    (testing "an entity with no events at all is nil, not an empty state"
      (is (nil? (q/entity-state db "payment" "ghost" {})))
      (is (nil? (q/entity-state db "user" "p1" {}))))
    (testing "a service with no events about the entity is nil"
      (is (nil? (q/entity-state db "payment" "p1" {:source "nobody"}))))))

(deftest entity-state-at-test
  (let [db (d/db (seed-payment!))
        state-at (fn [t] (q/entity-state db "payment" "p1" {:source "payment-service" :at (instant t)}))]
    (testing ":at is inclusive: an event at exactly that instant counts"
      (is (= "processing" (get-in (state-at "2026-12-12T10:05:00Z") [:state :status]))))
    (testing "and one a millisecond earlier does not"
      (is (= "pending" (get-in (state-at "2026-12-12T10:04:59.999Z") [:state :status]))))
    (testing "between two events, the state is the earlier one"
      (let [r (state-at "2026-12-12T10:07:00Z")]
        (is (= {:amount 15000 :status "processing"} (:state r)))
        (is (= 2 (:event_count r)))
        (is (= "B" (get-in r [:last_event :id])))))
    (testing "after the last event it is the full state"
      (is (= "completed" (get-in (state-at "2030-01-01T00:00:00Z") [:state :status]))))
    (testing "before the first event the entity did not exist yet: nil"
      (is (nil? (state-at "2026-12-12T09:59:59.999Z"))))))

(deftest entity-state-limit-test
  (let [conn (fx/conn-with-schema)]
    (doseq [n (range 4)]
      (fx/put! conn {:id (str "E" n) :occurred_at (str "2026-12-12T10:0" n ":00Z")
                     :entity {:type "t" :id "big"} :properties {:n n}}))
    (let [db (d/db conn)]
      (with-redefs [q/max-state-events 4]
        (testing "exactly the limit is still answered"
          (is (= 4 (:event_count (q/entity-state db "t" "big" {})))))
        (testing "an :at that leaves the entity within the limit is answered too"
          (is (= 3 (:event_count (q/entity-state db "t" "big" {:at (instant "2026-12-12T10:02:00Z")})))))
        (fx/put! conn {:id "E4" :occurred_at "2026-12-12T10:04:00Z"
                       :entity {:type "t" :id "big"} :properties {:n 4}}))
      (with-redefs [q/max-state-events 4]
        (testing "one more than the limit is refused, never truncated"
          (is (= :too_many_events
                 (thrown-code #(q/entity-state (d/db conn) "t" "big" {}))))
          (let [data (try (q/entity-state (d/db conn) "t" "big" {}) (catch ExceptionInfo e (ex-data e)))]
            (is (= 4 (:limit data)))
            (is (= 5 (:found data)))))))))
