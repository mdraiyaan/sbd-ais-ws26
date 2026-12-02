# Exercise 8: the crash report, live

## Decision: stream for the pager, batch for Operations

I used Architecture C. The stream uses a 5-second watermark and append output, so it sends each alert after Spark decides the 10-second window is complete. The operations report is computed separately from the Parquet lake with the Exercise 7 job. That keeps the pager quick without asking Operations to accept the rows the watermark may have missed.

There is a cost to the two paths: the pager can see a different count from the final report, and sometimes it gets no alert for an interval that the report later identifies. Readers of `crash_alerts` should treat a key as one interval and user, and the pager should ignore repeated messages for that key.

## Query and checkpoint

Spark reads `logs` in micro-batches. Each batch parses the event timestamp, filters for severe crash records, groups by 10-second event-time window and user, counts them, and keeps counts above two. The query writes the completed rows to `crash_alerts` with `foreachBatch`.

The 5-second watermark bounds how long Spark keeps window state. In the successful run, the UI showed a maximum watermark gap of about 15.9 seconds, up to 1,594 state rows, and up to 70 late rows dropped by the watermark. Batch duration was mostly around one second after startup. The 5-second setting is a lateness threshold; it does not mean every alert arrives exactly five seconds after the interval. A batch still has to run and Kafka has to accept the write.

The checker stopped the query after a batch had written to Kafka but before Spark committed that batch in its checkpoint. On restart, Spark reused the same query ID and resumed from the checkpoint. Since the Kafka write had already happened, the batch was written again. This is like Exercise 7 Architecture A, where progress is kept separately from the output; the checkpoint records offsets and state, but it does not make the Kafka write and checkpoint commit one atomic operation. The pager's `if key not in paged` prevents a repeated key from causing another page.

## Pager and report

I chose append mode, so the stream does not send count updates. The pager only ignores repeated messages from the simulated restart. In the recorded run, it received 643 messages and made 575 pages; 68 messages were repeats.

The report is a batch calculation over the lake, using the same `crash_report()` function. The successful check had 632 true problems. Operations got 632/632 rows correct, with no missing, wrong-count, or extra rows. The batch report took 24 seconds.

The pager's p95 delay was 10.0 seconds (p50 7.9 seconds), under the 20-second limit. It paged 575 of 632 problems (91.0%). This distinction matters: the checker marks the latency target as met based on the delays of the pages that were sent; it reports the number of unpaged problems separately. In this run, 57 problems in the final report were never paged, and 24 paged counts differed from the report. Those discrepancies come from records arriving after the stream watermark. So the measured latency passes, while alert coverage is lower than 95% in this run.

## `check_all` result

```text
THE CHECK: 260,000 log records in 130 s, 13,014 late (up to 30 s)
THE TRUTH: 632 problems in 8 intervals

ON-CALL: p50 7.9 s, p95 10.0 s                 MET (<= 20 s)
  problems paged: 575 / 632 (91.0 %)
  messages -> pages: 643 -> 575
  ignored repeats: 68; ignored updates: 0

OPERATIONS: 632 / 632 rows correct (100.0 %)   MET (>= 99 %)
  missing: 0; wrong count: 0; extra: 0
  batch report: 24 s

ALERTS vs REPORT:
  report problems never paged: 57
  paged with a different count: 24

RESULT: on-call latency MET; Operations accuracy MET
```

The exact counts vary between runs because the feed is random. The screenshots are from the successful run shown above: `ui-runs.png`, `ui-delay.png`, and `ui-state.png`.
