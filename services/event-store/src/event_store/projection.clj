(ns event-store.projection
  "The state of an entity, worked out from its events.

  The event-store does not know what an entity means, so the rule is a generic one:
  take the `properties` of the entity's events in the order they happened, and let
  the last value of each key win. Events that carry only what changed, or the whole
  state, both work.

  Details that make the result predictable:
  - Order is (occurred_at, key), the same as the timeline. The key is
    \"source:id\", so two events that happened at the same instant always apply
    in the same order, whatever order they arrived or were passed in.
  - Time is compared as an instant, never as text: \"...:00Z\" and \"...:00.5Z\"
    do not sort correctly as strings.
  - The merge is shallow. A nested object replaces the old one as a whole.
  - A key set to null stays, with the value null: it does not delete the key.
  - Only `properties` count. `metadata` is context (environment, version), not state."
  (:import (java.time Instant)))

(defn- event-key [event] (str (:source event) ":" (:id event)))

(defn- sort-key [event]
  [(Instant/parse (:occurred_at event)) (event-key event)])

(defn project
  "The state of the entity after `events` (API records, in any order), or nil when
  there are none. Returns
    {:state          the merged properties
     :event_count    how many events were applied
     :first_event_at occurred_at of the earliest
     :last_event_at  occurred_at of the latest
     :last_event     {:id :event :occurred_at} of the latest}"
  [events]
  (when (seq events)
    (let [ordered (vec (sort-by sort-key events))
          first-event (first ordered)
          last-event (peek ordered)]
      {:state          (reduce (fn [state event] (merge state (:properties event))) {} ordered)
       :event_count    (count ordered)
       :first_event_at (:occurred_at first-event)
       :last_event_at  (:occurred_at last-event)
       :last_event     (select-keys last-event [:id :event :occurred_at])})))
