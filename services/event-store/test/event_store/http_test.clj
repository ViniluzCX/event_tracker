(ns event-store.http-test
  "The HTTP layer against an in-memory Datomic, following the contract's status codes."
  (:require [clojure.test :refer [deftest is testing]]
            [event-store.events :as events]
            [event-store.fixtures :as fx]
            [event-store.http :as http]
            [jsonista.core :as json])
  (:import (java.io ByteArrayInputStream)))

(def ^:private token "test-token")
(def ^:private ulid "01J9Z3K8M2Q4R6T8V0WXYZ1234")
(def ^:private hash-a (str "sha256:" (apply str (repeat 64 "a"))))
(def ^:private hash-b (str "sha256:" (apply str (repeat 64 "b"))))

(defn- new-app []
  (let [conn (fx/conn-with-schema)]
    {:conn conn :app (http/build-ring-app {:conn conn :token token})}))

(defn- call
  [app method uri & {:keys [body query auth headers] :or {auth (str "Bearer " token)}}]
  (let [raw (cond (nil? body) nil
                  (string? body) body
                  :else (json/write-value-as-string body))]
    (app (cond-> {:request-method method
                  :uri            uri
                  :headers        (cond-> (or headers {})
                                    auth (assoc "authorization" auth))}
           query (assoc :query-string query)
           raw   (assoc :body (ByteArrayInputStream. (.getBytes ^String raw "UTF-8")))))))

(defn- json-of [response]
  (json/read-value (:body response) json/keyword-keys-object-mapper))

(defn- put-body [& {:as overrides}]
  (fx/api-event (merge {:id ulid :payload_hash hash-a} overrides)))

(defn- put! [app & {:as overrides}]
  (let [b (apply put-body (mapcat identity overrides))]
    (call app :put (str "/internal/v1/events/" (:source b) "/" (:id b)) :body b)))

(defn- code-of [response] (get-in (json-of response) [:error :code]))

;; --- health and authentication ----------------------------------------------

(deftest health-test
  (let [{:keys [app]} (new-app)
        r (call app :get "/internal/v1/health" :auth nil)]
    (testing "is public and reports ok"
      (is (= 200 (:status r)))
      (is (= {:status "ok" :service "event-store"} (json-of r))))
    (testing "carries the request id"
      (is (some? (get-in r [:headers "X-Request-Id"]))))))

(deftest health-reports-unavailable-test
  (testing "503 when Datomic cannot be queried"
    (let [r ((http/build-ring-app {:conn nil :token token})
             {:request-method :get :uri "/internal/v1/health" :headers {}})]
      (is (= 503 (:status r)))
      (is (= "datomic_unavailable" (code-of r))))))

(deftest authentication-test
  (let [{:keys [app]} (new-app)]
    (testing "every route except health needs the token"
      (doseq [[m uri] [[:get "/internal/v1/events"]
                       [:get "/internal/v1/events/payment-service/x"]
                       [:put "/internal/v1/events/payment-service/x"]
                       [:get "/internal/v1/entities/payment/p1/events"]
                       [:get "/internal/v1/unknown"]]]
        (let [r (call app m uri :auth nil)]
          (is (= 401 (:status r)) (str m " " uri))
          (is (= "unauthorized" (code-of r))))))
    (testing "a wrong token is rejected"
      (is (= 401 (:status (call app :get "/internal/v1/events" :auth "Bearer nope")))))))

(deftest request-id-test
  (let [{:keys [app]} (new-app)]
    (testing "echoes the caller's id on success and on error"
      (let [ok  (call app :get "/internal/v1/events" :headers {"x-request-id" "trace-1"})
            bad (call app :get "/internal/v1/events" :auth nil :headers {"x-request-id" "trace-2"})]
        (is (= "trace-1" (get-in ok [:headers "X-Request-Id"])))
        (is (= "trace-2" (get-in bad [:headers "X-Request-Id"])))))))

;; --- PUT ---------------------------------------------------------------------

(deftest put-created-and-retry-test
  (let [{:keys [app]} (new-app)
        first* (put! app)
        retry  (put! app)]
    (testing "first PUT: 201 created"
      (is (= 201 (:status first*)))
      (is (= "created" (:status (json-of first*))))
      (is (= (str "payment-service:" ulid) (get-in (json-of first*) [:event :key]))))
    (testing "retry: 200 already_stored with the same stored_at"
      (is (= 200 (:status retry)))
      (is (= "already_stored" (:status (json-of retry))))
      (is (= (get-in (json-of first*) [:event :stored_at])
             (get-in (json-of retry) [:event :stored_at]))))))

(deftest put-conflict-test
  (let [{:keys [app]} (new-app)
        _ (put! app)
        r (put! app :payload_hash hash-b)]
    (testing "a different payload for the same key: 409, reporting the stored hash"
      (is (= 409 (:status r)))
      (is (= "payload_conflict" (code-of r)))
      (is (= hash-a (get-in (json-of r) [:error :details :stored_hash]))))
    (testing "and the stored event is untouched"
      (is (= hash-a (:payload_hash
                     (json-of (call app :get (str "/internal/v1/events/payment-service/" ulid)))))))))

(deftest put-invalid-test
  (let [{:keys [app]} (new-app)]
    (testing "a body that breaks the contract: 422 with the offending fields"
      (let [r (put! app :occurred_at "yesterday" :payload_hash "abc")]
        (is (= 422 (:status r)))
        (is (= "invalid_event" (code-of r)))
        (is (= #{"occurred_at" "payload_hash"}
               (set (map :field (get-in (json-of r) [:error :details :fields])))))))
    (testing "malformed JSON: 422 on the whole body"
      (let [r (call app :put (str "/internal/v1/events/payment-service/" ulid) :body "{not json")]
        (is (= 422 (:status r)))
        (is (= [{:field "$" :reason "body is not valid JSON"}]
               (get-in (json-of r) [:error :details :fields])))))
    (testing "an empty body: 422"
      (is (= 422 (:status (call app :put (str "/internal/v1/events/payment-service/" ulid))))))
    (testing "URL and body disagree: 422"
      (let [r (call app :put "/internal/v1/events/payment-service/01J9Z3K8M2Q4R6T8V0WXYZ9999"
                    :body (put-body))]
        (is (= 422 (:status r)))
        (is (= [{:field "id" :reason "does not match the path"}]
               (get-in (json-of r) [:error :details :fields])))))
    (testing "nothing invalid was stored"
      (is (= [] (:items (json-of (call app :get "/internal/v1/events"))))))))

(deftest put-transient-failure-test
  (testing "a transient Datomic failure is 503, so the worker retries"
    (let [{:keys [app]} (new-app)]
      (with-redefs [events/put-event-idempotently! (fn [& _] (throw (ex-info "down" {:cognitect.anomalies/category
                                                                        :cognitect.anomalies/unavailable})))]
        (let [r (put! app)]
          (is (= 503 (:status r)))
          (is (= "datomic_unavailable" (code-of r)))
          (is (not (re-find #"down" (:body r))) "internal messages are not leaked"))))))

(deftest put-unexpected-failure-test
  (testing "an unexpected error is 500, not a stack trace"
    (let [{:keys [app]} (new-app)]
      (with-redefs [events/put-event-idempotently! (fn [& _] (throw (RuntimeException. "secret detail")))]
        (let [r (put! app)]
          (is (= 500 (:status r)))
          (is (= "internal_error" (code-of r)))
          (is (not (re-find #"secret detail" (:body r)))))))))

;; --- GET ---------------------------------------------------------------------

(deftest get-event-test
  (let [{:keys [app]} (new-app)
        _ (put! app)
        r (call app :get (str "/internal/v1/events/payment-service/" ulid))
        e (json-of r)]
    (is (= 200 (:status r)))
    (is (= ulid (:id e)))
    (is (= {:type "payment" :id "payment-123"} (:entity e)))
    (is (= {:amount 15000 :currency "BRL"} (:properties e)))
    (is (string? (:stored_at e)))
    (testing "unknown event: 404 in the error format"
      (let [r (call app :get "/internal/v1/events/payment-service/nope")]
        (is (= 404 (:status r)))
        (is (= "not_found" (code-of r)))))))

;; --- list and timeline --------------------------------------------------------

(defn- uid
  "A valid ULID that differs only in its last digits."
  [n]
  (format "01J9Z3K8M2Q4R6T8V0WXYZ%04d" n))

(defn- seed! [app]
  (doseq [[n type at] [[1 "payment.created"   "2026-12-12T10:00:00Z"]
                       [2 "payment.completed" "2026-12-12T10:10:00Z"]
                       [3 "payment.created"   "2026-12-12T10:20:00Z"]]]
    (put! app :id (uid n) :event type :occurred_at at)))

(deftest list-test
  (let [{:keys [app]} (new-app)
        _ (seed! app)
        ids #(map :id (:items (json-of %)))
        list* #(call app :get "/internal/v1/events" :query %)]
    (testing "newest first by default"
      (is (= (map uid [3 2 1]) (ids (list* nil)))))
    (testing "filters by type and order"
      (is (= (map uid [1 3]) (ids (list* "type=payment.created&order=asc")))))
    (testing "from is inclusive, to is exclusive"
      (is (= (map uid [1 2]) (ids (list* "from=2026-12-12T10:00:00Z&to=2026-12-12T10:20:00Z&order=asc")))))
    (testing "pages follow next_cursor and the last one has none"
      (let [p1 (json-of (list* "limit=2"))
            p2 (json-of (list* (str "limit=2&cursor=" (:next_cursor p1))))]
        (is (= (map uid [3 2]) (map :id (:items p1))))
        (is (some? (:next_cursor p1)))
        (is (= [(uid 1)] (map :id (:items p2))))
        (is (nil? (:next_cursor p2)))))))

(deftest list-invalid-query-test
  (let [{:keys [app]} (new-app)
        r (call app :get "/internal/v1/events"
                :query "limit=abc&from=yesterday&order=sideways")]
    (testing "all bad parameters are reported together, as 422 invalid_query"
      (is (= 422 (:status r)))
      (is (= "invalid_query" (code-of r)))
      (is (= #{"limit" "from" "order"}
             (set (map :field (get-in (json-of r) [:error :details :fields]))))))
    (testing "limit out of range and a forged cursor are 422 too"
      (is (= 422 (:status (call app :get "/internal/v1/events" :query "limit=0"))))
      (is (= 422 (:status (call app :get "/internal/v1/events" :query "limit=201"))))
      (is (= "invalid_query" (code-of (call app :get "/internal/v1/events" :query "cursor=forged")))))))

(deftest timeline-test
  (let [{:keys [app]} (new-app)
        _ (seed! app)
        r (call app :get "/internal/v1/entities/payment/payment-123/events")]
    (testing "oldest first by default"
      (is (= 200 (:status r)))
      (is (= (map uid [1 2 3]) (map :id (:items (json-of r))))))
    (testing "an entity without events is an empty page, not 404"
      (let [r (call app :get "/internal/v1/entities/payment/ghost/events")]
        (is (= 200 (:status r)))
        (is (= {:items [] :next_cursor nil} (json-of r)))))))

;; --- routing -----------------------------------------------------------------

(deftest routing-test
  (let [{:keys [app]} (new-app)]
    (testing "unknown route: 404 in the error format"
      (let [r (call app :get "/internal/v1/does-not-exist")]
        (is (= 404 (:status r)))
        (is (= "not_found" (code-of r)))))
    (testing "wrong method: 405 in the error format"
      (let [r (call app :delete "/internal/v1/events")]
        (is (= 405 (:status r)))
        (is (= "method_not_allowed" (code-of r)))))))

(deftest put-oversized-payload-test
  (let [{:keys [app]} (new-app)
        big {:k (apply str (repeat 5000 "x"))}]
    (testing "properties over 4096 serialized characters: a permanent 422, never a 500"
      (let [r (put! app :properties big)]
        (is (= 422 (:status r)))
        (is (= "invalid_event" (code-of r)))
        (is (= ["properties"] (map :field (get-in (json-of r) [:error :details :fields]))))))
    (testing "the same for metadata"
      (is (= 422 (:status (put! app :metadata big)))))
    (testing "nothing was stored"
      (is (= [] (:items (json-of (call app :get "/internal/v1/events"))))))))

;; --- entity state -------------------------------------------------------------

(defn- put-state-events! [app]
  (doseq [[id at props] [["01J9Z3K8M2Q4R6T8V0WXYZ000A" "2026-12-12T10:00:00Z" {:status "pending" :amount 15000}]
                         ["01J9Z3K8M2Q4R6T8V0WXYZ000B" "2026-12-12T10:05:00Z" {:status "processing"}]
                         ["01J9Z3K8M2Q4R6T8V0WXYZ000C" "2026-12-12T10:10:00Z" {:status "completed"}]]]
    (put! app :id id :occurred_at at :entity {:type "payment" :id "p1"} :properties props)))

(deftest entity-state-http-test
  (let [{:keys [app]} (new-app)
        _ (put-state-events! app)
        get-state (fn [& [query]] (call app :get "/internal/v1/entities/payment/p1/state" :query query))]
    (testing "200 with the state, the counts and the entity"
      (let [r (get-state)
            body (json-of r)]
        (is (= 200 (:status r)))
        (is (= {:status "completed" :amount 15000} (:state body)))
        (is (= 3 (:event_count body)))
        (is (= {:type "payment" :id "p1"} (:entity body)))
        (is (= "2026-12-12T10:00:00Z" (:first_event_at body)))
        (is (= "2026-12-12T10:10:00Z" (:last_event_at body)))
        (is (= "01J9Z3K8M2Q4R6T8V0WXYZ000C" (get-in body [:last_event :id])))
        (is (nil? (:at body)))))
    (testing "?at is inclusive and is echoed back"
      (let [body (json-of (get-state "at=2026-12-12T10:05:00Z"))]
        (is (= "processing" (get-in body [:state :status])))
        (is (= "2026-12-12T10:05:00Z" (:at body)))))
    (testing "?source keeps only that service"
      (is (= 404 (:status (get-state "source=other-service")))))
    (testing "an entity with no events is 404 not_found"
      (let [r (call app :get "/internal/v1/entities/payment/ghost/state")]
        (is (= 404 (:status r)))
        (is (= "not_found" (code-of r)))))
    (testing "before the first event it is 404 too"
      (is (= 404 (:status (get-state "at=2026-12-12T09:00:00Z")))))
    (testing "a bad ?at is 422 invalid_query naming the field"
      (let [r (get-state "at=yesterday")]
        (is (= 422 (:status r)))
        (is (= "invalid_query" (code-of r)))
        (is (= "at" (get-in (json-of r) [:error :details :fields 0 :field])))))
    (testing "needs the internal token"
      (is (= 401 (:status (call app :get "/internal/v1/entities/payment/p1/state" :auth nil)))))))

(deftest entity-state-too-many-events-http-test
  (let [{:keys [app]} (new-app)
        _ (put-state-events! app)]
    (with-redefs [event-store.queries/max-state-events 2]
      (let [r (call app :get "/internal/v1/entities/payment/p1/state")]
        (testing "422 too_many_events with the limit and the count"
          (is (= 422 (:status r)))
          (is (= "too_many_events" (code-of r)))
          (is (= {:limit 2 :found 3} (get-in (json-of r) [:error :details]))))))))

(deftest entity-state-known-at-http-test
  (let [{:keys [app]} (new-app)
        _ (Thread/sleep 15) ; the first event must not share a millisecond with the schema
        ids ["01J9Z3K8M2Q4R6T8V0WXYZ000A" "01J9Z3K8M2Q4R6T8V0WXYZ000B" "01J9Z3K8M2Q4R6T8V0WXYZ000C"]
        _ (doseq [[id at props] (map vector ids
                                     ["2026-12-12T10:00:00Z" "2026-12-12T10:05:00Z" "2026-12-12T10:10:00Z"]
                                     [{:status "pending"} {:status "processing"} {:status "completed"}])]
            (put! app :id id :occurred_at at :entity {:type "payment" :id "p1"} :properties props)
            (Thread/sleep 15))
        stored-at (->> (json-of (call app :get "/internal/v1/events" :query "order=asc"))
                       :items (map :stored_at) vec)
        state (fn [query] (call app :get "/internal/v1/entities/payment/p1/state" :query query))]
    (testing "?known_at is inclusive of the event stored at that instant, and echoed back"
      (let [r (state (str "known_at=" (second stored-at)))
            body (json-of r)]
        (is (= 200 (:status r)))
        (is (= 2 (:event_count body)))
        (is (= "processing" (get-in body [:state :status])))
        (is (= (second stored-at) (:known_at body)))))
    (testing "the first instant knows only the first event"
      (is (= 1 (:event_count (json-of (state (str "known_at=" (first stored-at))))))))
    (testing "a future instant knows everything"
      (is (= 3 (:event_count (json-of (state "known_at=2100-01-01T00:00:00Z"))))))
    (testing "an instant before any event is 404, not an error"
      (is (= 404 (:status (state "known_at=1970-01-01T00:00:00Z")))))
    (testing "at and known_at together"
      (let [body (json-of (state (str "at=2026-12-12T10:07:00Z&known_at=" (last stored-at))))]
        (is (= 2 (:event_count body)))
        (is (= "2026-12-12T10:07:00Z" (:at body)))
        (is (= (last stored-at) (:known_at body)))))
    (testing "both parameters are checked and every bad one is listed"
      (let [r (state "at=yesterday&known_at=tomorrow")
            fields (set (map :field (get-in (json-of r) [:error :details :fields])))]
        (is (= 422 (:status r)))
        (is (= "invalid_query" (code-of r)))
        (is (= #{"at" "known_at"} fields))))))
