# Dynatrace Custom Host Metrics Ingest Script

## Overview
This script collects **CPU**, **memory**, and **disk** metrics from a Linux host (tested on **RHEL 8.1**) and sends them to **Dynatrace** using the **Metrics Ingest API v2** or the **OneAgent local ingest endpoint**.

---

## Metrics Collected

### CPU Metrics (percentage over sampling interval)
- `customhost.cpu.user`
- `customhost.cpu.system`
- `customhost.cpu.idle`
- `customhost.cpu.iowait`
- `customhost.cpu.steal`
- `customhost.cpu.other` (nice + irq + softirq)

### Memory Metrics (bytes)
- `customhost.mem.total`
- `customhost.mem.used` (MemTotal - MemAvailable)
- `customhost.mem.recl` (SReclaimable)
- `customhost.mem.kernel` (Slab)

### Disk Metrics (bytes)
- `customhost.disk.used`
- `customhost.disk.available`

Disk metrics are collected for a **single mount point** to keep metric cardinality low.

---

## Prerequisites

- Linux host with `/proc/stat` and `/proc/meminfo`
- `curl` installed
- Network access to Dynatrace SaaS **OR** ActiveGate

---

## Configuration

Configuration is done via environment variables.

### Required (API ingest)

```bash
export DT_METRICS_INGEST_URL="https://<ENV_ID>.live.dynatrace.com/api/v2/metrics/ingest"
export DT_API_TOKEN="dt0c01.xxxxxxxxxxxxxxxxx" (token with metrics.ingest scope)
```

### Optional

```bash
export USE_LOCAL_INGEST=true              # Use AG local ingest (no token)
export LOCAL_INGEST_URL="https://<AG_IP>:14499/e/<tenant_id>/api/v2/metrics/ingest"

export DISK_MOUNTPOINT="/"               # Filesystem to report disk metrics for
export INTERVAL_SECONDS=10                # Sampling interval
export CURL_INSECURE=true                 # Skip TLS certificate validation
```

---

## Running the Script

```bash
chmod +x dt_cpu_metrics.sh
./dt_cpu_metrics.sh
```

On success, Dynatrace returns HTTP **202 Accepted**.

---

## TLS / Certificate Handling

For environments with self-signed certificates or local endpoints, TLS validation can be disabled:

```bash
export CURL_INSECURE=true
```

⚠️ **Do not disable TLS validation in production SaaS environments.**

---

## Notes on Metric Semantics

- CPU metrics represent **percentage of CPU time during the sampling window**
- Memory values are reported in **bytes**
- Disk metrics are based on `df -B1` and respect filesystem reservations

---

## Troubleshooting

### HTML response instead of HTTP code
- Verify `DT_METRICS_INGEST_URL` is correct
- Ensure you are hitting `/api/v2/metrics/ingest`
- Check proxy / SSO interception

### No output printed
- Ensure `USE_LOCAL_INGEST=true` is exactly lowercase `true`
- Check for `set -e` causing early exit

---

## Recommended Use

This script is best suited for:
- Custom host KPIs
- Gap-filling metrics
- Edge or constrained environments

For full host observability, **Dynatrace OneAgent** remains the recommended approach.

---

## License

Internal / example usage. Adapt as required for your organisation.
