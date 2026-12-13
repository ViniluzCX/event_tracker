(ns event-store.projection-test
  (:require [clojure.test :refer [deftest is testing]]
            [event-store.projection :as p]))

(defn- ev
  "An event record as the queries return it, with only what the projection reads."
  [id at properties & {:as more}]
  (merge {:id id :event "payment.updated" :source "payment-service"
          :occurred_at at :properties properties :metadata {}}
         more))

(defn- permutations [xs]
  (if (<= (count xs) 1)
    [(vec xs)]
    (for [i (range (count xs))
          rest* (permutations (concat (take i xs) (drop (inc i) xs)))]
      (into [(nth xs i)] rest*))))

(def payment
  [(ev "A" "2026-12-12T10:00:00Z" {:amount 15000 :currency "BRL" :status "pending"})
   (ev "B" "2026-12-12T10:05:00Z" {:status "processing"})
   (ev "C" "2026-12-12T10:10:00Z" {:status "completed" :method "pix"})])

(deftest no-events-no-state-test
  (is (nil? (p/project [])))
  (is (nil? (p/project nil))))

(deftest merge-test
  (testing "the last value of each key wins and the other keys are kept"
    (is (= {:amount 15000 :currency "BRL" :status "completed" :method "pix"}
           (:state (p/project payment)))))
  (testing "a single event is its own properties"
    (let [r (p/project [(ev "A" "2026-12-12T10:00:00Z" {:a 1})])]
      (is (= {:a 1} (:state r)))
      (is (= 1 (:event_count r)))
      (is (= (:first_event_at r) (:last_event_at r)))))
  (testing "an event without properties changes nothing"
    (is (= {:a 1} (:state (p/project [(ev "A" "2026-12-12T10:00:00Z" {:a 1})
                                      (ev "B" "2026-12-12T10:05:00Z" {})]))))))

(deftest shallow-merge-test
  (testing "a nested object replaces the old one as a whole"
    (is (= {:address {:city "Rio"}}
           (:state (p/project [(ev "A" "2026-12-12T10:00:00Z" {:address {:city "SP" :zip "01000"}})
                               (ev "B" "2026-12-12T10:05:00Z" {:address {:city "Rio"}})]))))))

(deftest null-is-a-value-test
  (testing "null keeps the key, with the value null"
    (let [state (:state (p/project [(ev "A" "2026-12-12T10:00:00Z" {:a 1 :b 2})
                                    (ev "B" "2026-12-12T10:05:00Z" {:a nil})]))]
      (is (contains? state :a))
      (is (nil? (:a state)))
      (is (= 2 (:b state))))))

(deftest only-properties-count-test
  (let [r (p/project [(ev "A" "2026-12-12T10:00:00Z" {:a 1} :metadata {:environment "production"})])]
    (is (= {:a 1} (:state r)))
    (is (not (contains? (:state r) :environment)))))

(deftest order-is-by-occurrence-not-arrival-test
  (testing "any order of the same events gives the same result"
    (let [expected (p/project payment)]
      (doseq [order (permutations payment)]
        (is (= expected (p/project order))))))
  (testing "a late event, which arrives last but happened first, does not override newer values"
    (let [late (ev "L" "2026-12-12T09:00:00Z" {:status "draft" :note "early"} :stored_at "2026-12-12T11:00:00Z")
          r (p/project (conj payment late))]
      (is (= "completed" (get-in r [:state :status])))
      (is (= "early" (get-in r [:state :note])))
      (is (= "2026-12-12T09:00:00Z" (:first_event_at r))))))

(deftest tie-break-test
  (testing "events at the same instant apply in key order, whatever order they come in"
    (let [a (ev "A" "2026-12-12T10:00:00Z" {:v 1})
          b (ev "B" "2026-12-12T10:00:00Z" {:v 2})
          c (ev "C" "2026-12-12T10:00:00Z" {:v 3})]
      (doseq [order (permutations [a b c])]
        (is (= {:v 3} (:state (p/project order))))
        (is (= "C" (get-in (p/project order) [:last_event :id]))))))
  (testing "the key is source:id, so the source breaks a tie before the id"
    (let [x (ev "Z" "2026-12-12T10:00:00Z" {:v "from-a"} :source "a-service")
          y (ev "A" "2026-12-12T10:00:00Z" {:v "from-b"} :source "b-service")]
      (doseq [order (permutations [x y])]
        (is (= {:v "from-b"} (:state (p/project order))))))))

(deftest time-is-compared-as-an-instant-test
  (testing "a fraction of a second is later, even though the text sorts the other way"
    ;; As text, \"10:00:00Z\" sorts AFTER \"10:00:00.5Z\" ('Z' is greater than '.').
    (let [whole (ev "A" "2026-12-12T10:00:00Z" {:v "whole"})
          half  (ev "B" "2026-12-12T10:00:00.5Z" {:v "half"})]
      (doseq [order (permutations [whole half])]
        (is (= {:v "half"} (:state (p/project order))))))))

(deftest summary-fields-test
  (let [r (p/project payment)]
    (is (= 3 (:event_count r)))
    (is (= "2026-12-12T10:00:00Z" (:first_event_at r)))
    (is (= "2026-12-12T10:10:00Z" (:last_event_at r)))
    (is (= {:id "C" :event "payment.updated" :occurred_at "2026-12-12T10:10:00Z"} (:last_event r)))))

(deftest does-not-change-its-input-test
  (let [input (vec payment)]
    (p/project input)
    (is (= payment input))))
