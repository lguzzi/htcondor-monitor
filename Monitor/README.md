# HTCondor monitoring

This monitor consists of three services:

```text
HTCondor pool
    ↓ queried when scraped
Condor exporter :9118
    ↓ scraped every minute
Prometheus :9090
    ↑ queried with PromQL
Grafana :3000
```

The three services have different responsibilities. The exporter reads the current state of the HTCondor pool and presents it as metrics. Prometheus periodically collects those metrics and stores timestamped samples so they can be queried over time. Grafana queries Prometheus and presents the results in dashboards. Prometheus's time-series store is not a relational database, and Grafana's own database—used for Grafana configuration—is separate from the metrics store.

## HTCondor terminology

An HTCondor pool is made up of daemons that advertise information about themselves and the resources or jobs they manage. These advertisements are called **ads** and use HTCondor's ClassAd format: a collection of named attributes, such as `Name`, `MyAddress`, `State`, or `JobStatus`. ClassAds are records exchanged by HTCondor, not rows in a SQL database.

- The **Collector** receives and serves ads so other tools can discover the daemons and resources in the pool.
- A **Schedd** (scheduler) manages submitted jobs, including their queued state and job history. A **schedd ad** identifies a schedd and contains contact information that lets clients connect to it.
- A **Startd** runs on an execution machine and advertises the machine's execution slots. A **slot** is a resource HTCondor can assign to run a job; its ad includes state and activity information.

The exporter is implemented in `../CondorExporter/exporter/CondorExporter.py`. It first queries the Collector for Startd and Schedd ads. It then uses the Schedd ads to connect to each scheduler and query its active jobs and history. The `machine`, `slot`, and `address` labels identify slot metrics; job metrics are labeled by submitter, cluster, and job-cluster ID.

## Condor exporter

Each request to `/metrics` performs a fresh collection from HTCondor. The exporter does not retain historical samples; it formats the current results using Prometheus's text exposition format. A direct request with `curl` shows that snapshot, while Prometheus is responsible for saving samples over time.

Run it from the repository root in an environment containing the exporter dependencies:

```bash
mamba activate grafana
python3 CondorExporter/exporter/CondorExporter.py --host 127.0.0.1 --port 9118
```

The exporter defaults to the local HTCondor Collector and listens on port `9118`. Use `--collector HOST:PORT` if the pool's Collector is at a different address. The `--host 127.0.0.1` option limits access to the local host, which is appropriate here because Prometheus runs on the same host.

Check the exported metrics with:

```bash
curl http://127.0.0.1:9118/metrics
```

Each sample has a metric name, optional labels, and a numeric value. Labels distinguish separate time series that share the same metric name. For example, each slot has its own slot-activity series, while job-state metrics report counts for individual clusters.

The Condor metrics include:

- `condor_slot_activity_idle` and `condor_slot_activity_busy`: whether each slot has that activity.
- `condor_slot_state_owner`, `condor_slot_state_claimed`, and `condor_slot_state_unclaimed`: whether each slot has that state.
- `condor_job_state_idle`, `condor_job_state_running`, `condor_job_state_held`, and `condor_job_state_completed`: job counts per cluster and submitter.
- `condor_job_avg_running_time_seconds`: average runtime for completed jobs in each cluster.

The slot activity and slot state metrics are gauges that indicate whether a slot is in a particular activity or state. The job-state metrics are gauges containing counts, and the runtime metric is an average measured in seconds. The exporter also exposes standard Python process metrics such as `process_cpu_seconds_total`.

## Prometheus

Prometheus uses a pull model: on each scrape it sends an HTTP request to the exporter's `/metrics` endpoint, parses the response, and stores each sample with its scrape timestamp. The current configuration is in [`prometheus/prometheus.yml`](./prometheus/prometheus.yml); it scrapes `127.0.0.1:9118` every minute. The global scrape interval is 30 seconds, but the job-specific one-minute interval takes precedence. As a result, exporter metrics are collected once per minute even if a Grafana dashboard refreshes more often.

Prometheus identifies a time series by its metric name and complete set of labels. It can then select, aggregate, or calculate over these series with PromQL. For example, `sum(condor_job_state_running)` adds the running-job counts across clusters. The built-in `up` metric records whether the last scrape of a target succeeded.

The `Monitor/start-prometheus.sh` script starts the `prom-server` Podman container (or creates it if it does not exist), then waits for the readiness endpoint. On HERC it uses host networking because the host does not allow creating network namespaces. Prometheus listens only on `127.0.0.1:9090`. The `--user 0` setting is root inside the rootless container, not system root.

From the repository root, start Prometheus with:

```bash
./Monitor/start-prometheus.sh
```

Prometheus stores its time-series database in [`storage/`](./storage/), which is excluded from Git. The directory contains Prometheus's internal block and write-ahead-log files; it is not intended for direct SQL access or manual editing. Restarting the container preserves this data. To stop it:

```bash
podman stop prom-server
```

Open the Prometheus UI at <http://127.0.0.1:9090/graph> to enter PromQL expressions and view their results. A query or Grafana dashboard refresh reads samples already stored by Prometheus; it does not trigger an immediate scrape. To inspect target health, query:

```promql
up
```

An `up` value of `1` means the target was scraped successfully; `0` means the scrape failed. To query Condor metrics, try:

```promql
sum(condor_job_state_running)
sum by (machine) (condor_slot_activity_idle)
```

The alert rules in [`prometheus/alert.rules`](./prometheus/alert.rules) include `service_down` and `high_load`. `high_load` requires the `node_load1` metric, which is not provided by the Condor exporter; add a node exporter scrape target for that alert to evaluate.

## Grafana

Grafana is the visualization layer. It does not collect metrics directly from HTCondor; instead, its Prometheus data source connects to Prometheus and runs PromQL queries. Dashboards are made of panels, and each panel displays the result of a query as a graph, table, or single value. Refreshing a panel reruns its query against Prometheus, but does not make Prometheus scrape the exporter immediately.

On HERC, start the user-installed Grafana server in a separate terminal:

```bash
~/.local/bin/grafana-enterprise
```

Open <http://127.0.0.1:3000>. Add a Prometheus data source with URL `http://127.0.0.1:9090`; because Grafana and Prometheus run on the same host, loopback is the correct address. The sample dashboard definitions are under `grafana/dashboards/`. Grafana stores users, data-source settings, and dashboard configuration in its own database, but the metric values remain in Prometheus.

## Start and verify the full stack

Start each service in its own terminal, in this order:

1. Start the Condor exporter using the command above.
2. Start Prometheus with `./Monitor/start-prometheus.sh`.
3. Start Grafana with `~/.local/bin/grafana-enterprise`.

Check that Prometheus is ready and that it can scrape the exporter:

```bash
curl http://127.0.0.1:9090/-/ready
curl -G --data-urlencode 'query=up' http://127.0.0.1:9090/api/v1/query
```

If you change Prometheus configuration, restart it to apply the changes:

```bash
podman restart prom-server
```
