# Exercise 9 Solution: The dashboard, on demand

## 1. Design

### Where the work happens
- **Crash report:** Its work is mostly **finding** the few severe crash rows out of millions of records and counting them per `(interval_start, user_id)`. I moved this work to **write time** using a separate **rollup table (`logs_rollup`)** with `ROLLUP_SCHEMA` (`crash_user` transform: `user_id` when `content` matches `crash` and `severity` is `High` or `Critical`, else `''`), `ROLLUP_INGESTION` (`COUNT(*)` aggregation into `records`), and `noDictionaryColumns: ["records"]`. The query filters `WHERE crash_user != ''` and sums `records`.
- **Error rate:** Its work is **counting** every record per `(interval_start, status)`. I moved this work to **write time** in the same **`logs_rollup`** table (`interval_start` transform `round("timestamp", 10000)` + `COUNT(*)` aggregation into `records`). The query simply sums `records` grouped by `interval_start, status` without scanning raw records.

### Alternative rejected
- **Star-Tree index (`STAR_TREE`) + ingestion transforms on `logs`:** Rejected because a Star-Tree index is only built when a segment is **sealed** (every 100,000 rows). The 4 consuming segments (up to 400,000 rows) are still scanned record-by-record at query time, and `logs` still stores all raw rows. With `logs_rollup`, pre-aggregation happens immediately as records arrive in memory, keeping both consuming and sealed segments tiny.

### Cost & future changes
- **What the tables store:** `logs` stores all 4,360,000 raw records (877 MB sealed segments) so ad-hoc/new questions can be answered within 5 s without changing any table. `logs_rollup` stores only 23,880 pre-aggregated rows (0 MB sealed yet) by reading the `logs` topic a second time.
- **New panel next month (e.g., crashes of *any* severity):** Because `crash_user` in `logs_rollup` only captures `High`/`Critical` crashes, `logs_rollup` cannot answer a query for *any* severity. We would either query `logs` directly (if fast enough, or add a `TEXT_INDEX` on `logs.content`) or create a new rollup table / update `logs_rollup` (which only applies to newly ingested records unless re-ingested from Kafka).

---

## 2. Inside Pinot

- **Work reduction & plan operator (`ui-stats.png`, `ui-plan.png`):**
  - The error rate query on `logs_rollup` touches only **20,104** records (`0` scanned in filter, `20,104` docs scanned) and answers in **~9 ms (p50) / 20 ms (p95)** under load, compared to scanning **4,360,000+** raw records in the example.
  - In `EXPLAIN PLAN FOR` (`ui-plan.png`), Pinot uses `AGGREGATE_NO_SCAN` / `PROJECT` / `FILTER_MATCH_ENTIRE_SEGMENT` over the tiny pre-aggregated `logs_rollup` segments rather than scanning raw log rows.
- **Offset tracking (`ui-segment.png`):**
  - Pinot stores the Kafka offsets (`segment.realtime.startOffset` and `segment.realtime.endOffset`) directly in each segment's metadata (no Kafka consumer group). After a restart, it resumes from the last sealed segment's `endOffset`. This corresponds to the **self-managed / metadata-tracked offset** architecture from Exercise 7.
- **Late records without a watermark:**
  - Because Pinot computes panels **on demand (pull)** over all records ingested so far, a late record is simply inserted into its `interval_start` bucket and counted on the next query—no watermark or state finalization is needed.
  - **Cost compared with Exercise 8:** Every dashboard refresh recomputes the query (pull) instead of pushing pre-computed alerts once per micro-batch, and early query results for an interval can still change when late records arrive.

### Screenshots
- `ui-stats.png`: Query Console stats for `ERROR_RATE` on `logs_rollup`
- `ui-plan.png`: `EXPLAIN PLAN FOR` output for `ERROR_RATE`
- `ui-segment.png`: `logs_REALTIME` sealed segment metadata showing `startOffset` and `endOffset`

---

## 3. `check_all` Output

```text
THE CHECK: Pinot read the topic (4,240,000 records before the check) into logs, logs_rollup in 160 s;
           then 120,000 live records in 60 s, 6,019 of them late (by up to 30 s),
           while 50 screens refreshed the dashboard every 5 s (10 refreshes/s, both panels).
THE TRUTH: counted over every live record written, late ones included, in 5 complete 10-second intervals:
           137 problems (crash report) and 15 rows (error rate).

FAST: each panel answers in at most 100 ms (p95), at 10 refreshes/s
  crash report: time per answer, 50 screens refreshing      p50 21 ms · p95 46 ms             MET
    time per answer alone (one query, nothing else running) 81 ms
  error rate: time per answer, 50 screens refreshing        p50 9 ms · p95 20 ms              MET
    time per answer alone (one query, nothing else running) 13 ms

SCALES: each panel touches at most 1,000,000 records per query (scanned to find the rows + read),
        so that it stays fast when the log grows
  crash report: records touched per query                   39,788                            MET
    values scanned to find the rows (filter)                20,104
    records read (the rows found)                           19,684
    values read to count them (aggregate)                   59,052
  error rate: records touched per query                     20,104                            MET
    values scanned to find the rows (filter)                0
    records read (the rows found)                           20,104
    values read to count them (aggregate)                   60,312

FRESH: a record counts on the dashboard at most 5 s after it was written (p95)
  delay until a live record counts (error rate)             p50 0.0 s · p95 0.0 s             MET

CORRECT: at least 99 % of the rows of each panel right, late records included
  crash report: rows right                                  137 of 137 (100.0 %)              MET
  error rate: rows right                                    15 of 15 (100.0 %)                MET

NEW QUESTIONS: answered from the table `logs` within 5 s, without changing any table
  what happened to one user? (their last 20 failures)       12 ms                             MET
  which IP addresses caused the most vulnerability alerts?  3,290 ms                          MET

COST: what the tables store
  logs: rows                                                4,360,000
  logs: size of its sealed segments                         877 MB
  logs_rollup: rows                                         23,880
  logs_rollup: size of its sealed segments                  none sealed yet

RESULT: fast · scales · fresh · correct · new questions answered
```
