# Exercise 8: The crash report, live
*Submitted by Oluwatoose Oke*

## 1. **Read and run the example.** 
   Sections 1-4 of the notebook hold all the
   code: the Spark query (read, crash report, write) and the two teams'
   readers (`pager`, `ops_view`); section 5 runs it (~3 minutes). While it
   runs, watch the query in the **Spark UI** (*Structured Streaming*) and
   the topic `crash_alerts` in Kafka UI. Keep the Spark UI open for the
   whole exercise: it shows what your query does in every micro-batch.
   Which team is not served, and why?

### Run Results
![img.png](img.png)

The operations team is not served. Because 5% of incoming logs arrive up to 
30s late, any crash arriving more than 5 seconds after its 10-second interval ends, is dropped by the watermark
before the `append` mode emits the final count.

For example, `user_1106` and `user_1239` both had 4 and 5 severe crashes respectively in `11:04:40-11:04:50`, but one crash arrived
21s late in both cases, so the report undercounted them.

**Compare "written at" with the interval: why do all rows of an interval arrive together, and why about 7 s (Actually ~13s) after its end?**
![img_1.png](img_1.png)
- In `append` output mode, spark has to output each aggregated row only once, i.e. it cannot write a row to Kafka until its 
count is final and can never change again.

- Spark tracks a single global watermark across the whole stream (max(event_time) - 5 seconds), the watermark crosses `11:04:50` for
every user in the 10-second interval at the same moment inside the same micro-batch,
so Spark closes all open states for `11:04:40-11:04:50` and writes all of their alerts together.

- The delay is in part because (`.withWatermark("event_time", "5 seconds")`) makes Spark waits 5 extra seconds for incoming events.

- After the 5-second patience time, there appears to also be a +~8 seconds Micro-batch execution and commit latency.

## 2. **Choose an architecture:**
**Architecture A** 
- Serves the Operations team as 100% of the problems appear in the records.
- However, waiting 30 seconds for the late data pushes alert latency to at least ~32+ seconds
after each interval, thus it does not serve the on-call engineer's ≤ 20 s (p95) requirement.

**Architecture B**
- Serves both teams with a single streamlining pipeline:
- `mode="update"` emits an alert immediately in the first micro-batch where a user crosses crash_count > 2, giving a 
p95 under 20s for the on-call engineers
- `.withWatermark("event_time", "30 seconds")` keeps each 10-second window's state open in memory for
30 seconds so late records update the count and emit a corrected message to `crash_alerts`
- `pager()` ignores later updates and repeats (`if key not in paged:`), so the on-call engineer is only paged once.
- It does however introduce a high consumer burden as `crash_alerts` is a changelog system and not an append-only event log.

**Architecture C**
- This architecture also serves both teams, but it requires maintaining two separate code/execution paths (
streaming + batch lake ingestion) and allows temporary disagreement between what was paged and what appears in the batch report. 
- `crash_alerts` is clean and append-only (each alert emitted once after 5 s)
- While architecture B has a hard upper bound on lateness (any alerts arriving past the 30s watermark is permanently lost), architecture C 
can capture arbitrarily late data as it relies on the lake to absorb late arrivals.


### My Decision - B
This is heavily dependent on the situation and needs of the consumer. If there is already a maintained raw data lake for
long-term analytics or Machine learning, or when downstream alert consumers require clean append-only events without update noise, or the architecture needs to be robust
to records arriving hours/days late, then architecture C would be the best choice.

However, in the absence of those requirements, I will choose **architecture B** for operational simplicity and consistency without
having to maintain two pipelines as running two separate execution paths risks logic drift ("skew") if the streaming and batch transformations ever diverge.

**What it costs:**
- The hard upperbounds mean that Anything arriving past the 30 s watermark is permanently lost to Architecture B.
- Each reader of `crash_alerts` must understand update semantics and perform key-based deduplication.
- Once the 30 s watermark closes, the ops view and the final alert stream represent the exact same truth.

### Query in Spark
**1. The Query List**
![ui-runs.png](ui-runs.png)
- Both executions of crash_alerts share the exact same Query ID (`190b4ff9-c460-41d1-a767-790635a7c3de`), however, each execution recieves
a distinct Run ID.

- `start_query` pointed to the existing CHECKPOINT directory, thus, the restarted query reused:
  - It's Query ID (instead of treating the restart as a brand-new job)
  - The Committed Kafka Offsets: It crashed inside batch 13 before committing, thus, it went back to 
  it's last completed microbatch and re-read batch 13 from Kafka.
  - The State Store Snapshot (Spark didn't forget the 1 or 2 crashes a user had experienced earlier in an open window.)

- Spark's checkpoint behaves like Architecture A (State file) in combination with architecture C (Remove duplicates when reading) from Exercise 7. Spark writes the micro-batch output to Kafka 
before recording the batch's offsets as committed in the checkpoint (offsets/commits folders), so crashing in between (crash_point) 
causes the restarted query to replay batch 13 from the last saved offset, producing duplicate alerts that `pager` and `ops_view` must ignore.

**2. Batch Duration and Global Watermark Gap**
![ui-delay.png](ui-delay.png)
- From the batch duration chart, most micro-batches appear to take between 1,500 ms to 2,300 ms with brief spikes 
up to ~3,800–4,500 ms during startup and catch-up.

- The Global Watermark Gap stays steady around 30 - 33 seconds, matching the 30-second wait time.

- How this explains alert delay: Since the query runs in `update` mode and not `append`, it does not wait for the 30-second watermark
to close before emitting rows, instead emitting an alert in the first micro-batch where a user crosses `crash_count > 2`. Thus, the alert delay
depends only on the batch duration (~1.5 to 2.2 seconds)

**3. Aggregated Number Of Total State Rows and Aggregated Number Of Late Rows Dropped By Watermark:**
![ui-state.png](ui-state.png)
- The Aggregated Number Of Total State Rows chart shows that spark keeps roughly 2000 to 2800 active state rows in memory at any point.
which is double the size of the base architecture (600 to 1200 rows)
- The Aggregated Number Of Late Rows Dropped By Watermark graph is completely flat at 0.00 records across the entire run.

### The Pager
- The Pager ignored repeats written again after the restart, and also updates (new count for the same problem)
- Without the `if key not in paged:` Guard, every single message written to `crash_alerts` would trigger a page. 
  - We would get duplicate pages for the same incident,
  - There would also be misleading alert timestamps.

### Final output of Check_all for Architecture B

```text
 -1 s  query started; writing 2,000 live records/s into `logs`
         watch it in the Spark UI (http://localhost:4040 -> Structured Streaming) and the topic crash_alerts in Kafka UI
   44 s  the query stopped right after writing alerts (simulated crash)
   47 s  query restarted from its checkpoint
  129 s  260,000 records written (13,015 late); waiting until the query has processed them

THE CHECK: 260,000 log records in 130 s, 13,015 of them late (by up to 30 s);
           your query was stopped once and restarted from its checkpoint.
THE TRUTH: 652 problems (a user with more than 2 severe crashes in one 10-second interval) in 8 intervals,
           counted over every record written, late ones included.

ON-CALL ENGINEER: a page at most 20 s after the interval ends, for 95 % of the problems
  delay of the page after the interval ends             p50 0.8 s · p95 18.5 s        MET
  problems paged                                        652 of 652 (100.0 %)
  messages in crash_alerts → pages                      796 → 652
    ignored: repeats (written again after the restart)  10
    ignored: updates (a new count, same problem)        134

OPERATIONS TEAM: a correct report, at least 99 % of the rows right, late records included
  rows correct (right problem, right count)             652 of 652 (100.0 %)          MET
    missing: a problem not in the report                0
    wrong count                                         0
    extra: in the report, but not a problem             0
  read from                                             ops_view(messages)

RESULT: on-call engineer served (p95 18.5 s, needs ≤ 20 s) · operations team served (100.0 % correct, needs ≥ 99 %)
```