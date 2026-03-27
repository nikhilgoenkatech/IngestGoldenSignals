#!/usr/bin/env bash
set -euo pipefail

# ----------------------------
# Dynatrace configuration
# ----------------------------
DT_METRICS_INGEST_URL="${DT_METRICS_INGEST_URL:-https://YOUR_ENV_ID.live.dynatrace.com/api/v2/metrics/ingest}"
DT_API_TOKEN="${DT_API_TOKEN:-}"

# Optional: OneAgent local ingest (no token required)
USE_LOCAL_INGEST="${USE_LOCAL_INGEST:-true}"
LOCAL_INGEST_URL="${LOCAL_INGEST_URL:-https://<AG_IP>:14499/e/<tenant_id>/api/v2/metrics/ingest}"

# ----------------------------
# Dimensions
# ----------------------------
HOST_DIM_KEY="${HOST_DIM_KEY:-host}"
HOST_DIM_VAL="${HOST_DIM_VAL:-$(hostname -f 2>/dev/null || hostname)}"

# Disk mount point to report (single filesystem to keep cardinality low)
DISK_MOUNTPOINT="${DISK_MOUNTPOINT:-/}"

# Sampling interval (seconds)
INTERVAL_SECONDS="${INTERVAL_SECONDS:-10}"

# ----------------------------
# CPU: read counters from /proc/stat
# Returns: usr nic sys idl iow irq sirq stl
# ----------------------------
read_cpu_fields() {
  awk '
    $1=="cpu" {
      usr=$2; nic=$3; sys=$4; idl=$5; iow=$6; irq=$7; sirq=$8; stl=$9;
      print usr, nic, sys, idl, iow, irq, sirq, stl;
      exit
    }' /proc/stat
}

# ----------------------------
# Memory: read key fields from /proc/meminfo (values in BYTES)
# MemTotal (kB), MemAvailable (kB), SReclaimable (kB), Slab (kB)
# ----------------------------
read_mem_bytes() {
  awk '
    BEGIN { mt=0; ma=0; sr=0; slab=0 }
    $1=="MemTotal:"      { mt=$2 }
    $1=="MemAvailable:"  { ma=$2 }
    $1=="SReclaimable:"  { sr=$2 }
    $1=="Slab:"          { slab=$2 }
    END {
      # Convert kB to bytes (kB in /proc/meminfo)
      print mt*1024, ma*1024, sr*1024, slab*1024
    }' /proc/meminfo
}

# ----------------------------
# Disk: read Used and Available in BYTES for a mountpoint
# Uses POSIX format and forces bytes for stable parsing.
# Output: used_bytes avail_bytes filesystem mountpoint
# ----------------------------
read_disk_bytes() {
  local mp="$1"
  # df -P ensures predictable columns; -B1 forces bytes
  df -P -B1 "$mp" 2>/dev/null | awk 'NR==2 { print $3, $4, $1, $6 }'
}

# ----------------------------
# Post metrics (multi-line payload) and print HTTP status code
# ----------------------------
post_metrics() {
  local payload="$1"
  local http_code

  echo "Attempting USE_LOCAL_INGEST " ${payload}  
  if [[ "${USE_LOCAL_INGEST}" == "true" ]]; then
    set +e  
    http_code="$(curl -k -sS -o /dev/null -w "%{http_code}" \
      -X POST \
      -H "Content-Type: text/plain; charset=utf-8" \
      -H "Authorization: Api-Token ${DT_API_TOKEN}" \
      --data-binary "${payload}" \
      "${LOCAL_INGEST_URL}")"
    echo "OUTPUT USE_LOCAL_INGEST ${http_code}"  
  else
    if [[ -z "${DT_API_TOKEN}" ]]; then
      echo "DT_API_TOKEN is empty. Set DT_API_TOKEN for API ingest, or set USE_LOCAL_INGEST=true." >&2
      exit 1
    fi

    http_code="$(curl -sS -o /dev/null -w "%{http_code}" \
      -X POST \
      -H "Authorization: Api-Token ${DT_API_TOKEN}" \
      -H "Content-Type: text/plain; charset=utf-8" \
      --data-binary "${payload}" \
      "${DT_METRICS_INGEST_URL}")"
  fi

  echo "Dynatrace ingest HTTP status: ${http_code}"

  # Dynatrace Metrics v2 ingest returns 202 Accepted when it accepts the payload.
  if [[ "${http_code}" != "202" ]]; then
    echo "Non-202 status. Payload sent was:" >&2
    echo "${payload}" >&2
  fi
}

# ----------------------------
# Main loop
# ----------------------------
while true; do
  # CPU sample 1
  read -r u1 n1 s1 i1 w1 irq1 sirq1 stl1 < <(read_cpu_fields)
  sleep "${INTERVAL_SECONDS}"
  # CPU sample 2
  read -r u2 n2 s2 i2 w2 irq2 sirq2 stl2 < <(read_cpu_fields)

  du=$((u2 - u1))
  dn=$((n2 - n1))
  ds=$((s2 - s1))
  di=$((i2 - i1))
  dw=$((w2 - w1))
  dirq=$((irq2 - irq1))
  dsirq=$((sirq2 - sirq1))
  dstl=$((stl2 - stl1))

  total=$((du + dn + ds + di + dw + dirq + dsirq + dstl))
  if [[ "${total}" -le 0 ]]; then
    echo "Invalid CPU delta detected (total=${total}). Skipping." >&2
    continue
  fi

  # CPU percentages (two decimals)
  cpu_user="$(awk -v x="${du}"      -v t="${total}" 'BEGIN { printf "%.2f", (x/t)*100 }')"
  cpu_system="$(awk -v x="${ds}"    -v t="${total}" 'BEGIN { printf "%.2f", (x/t)*100 }')"
  cpu_idle="$(awk -v x="${di}"      -v t="${total}" 'BEGIN { printf "%.2f", (x/t)*100 }')"
  cpu_iowait="$(awk -v x="${dw}"    -v t="${total}" 'BEGIN { printf "%.2f", (x/t)*100 }')"
  cpu_steal="$(awk -v x="${dstl}"   -v t="${total}" 'BEGIN { printf "%.2f", (x/t)*100 }')"
  other_raw=$((dn + dirq + dsirq))  # nice + irq + softirq
  cpu_other="$(awk -v x="${other_raw}" -v t="${total}" 'BEGIN { printf "%.2f", (x/t)*100 }')"

  # Memory (bytes)
  read -r mem_total_b mem_avail_b mem_recl_b mem_slab_b < <(read_mem_bytes)

  # mem.used = MemTotal - MemAvailable (both in bytes)
  mem_used_b=$(( mem_total_b > mem_avail_b ? mem_total_b - mem_avail_b : 0 ))

  # Disk (bytes) for one mount point
  read -r disk_used_b disk_avail_b disk_fs disk_mp < <(read_disk_bytes "${DISK_MOUNTPOINT}")

  # Multi-line payload: each line is one datapoint (Dynatrace metric ingestion protocol)
  payload=$(
    cat <<EOF
customhost.cpu.user,${HOST_DIM_KEY}="${HOST_DIM_VAL}" ${cpu_user}
customhost.cpu.system,${HOST_DIM_KEY}="${HOST_DIM_VAL}" ${cpu_system}
customhost.cpu.idle,${HOST_DIM_KEY}="${HOST_DIM_VAL}" ${cpu_idle}
customhost.cpu.iowait,${HOST_DIM_KEY}="${HOST_DIM_VAL}" ${cpu_iowait}
customhost.cpu.steal,${HOST_DIM_KEY}="${HOST_DIM_VAL}" ${cpu_steal}
customhost.cpu.other,${HOST_DIM_KEY}="${HOST_DIM_VAL}" ${cpu_other}
customhost.mem.total,${HOST_DIM_KEY}="${HOST_DIM_VAL}" ${mem_total_b}
customhost.mem.used,${HOST_DIM_KEY}="${HOST_DIM_VAL}" ${mem_used_b}
customhost.mem.recl,${HOST_DIM_KEY}="${HOST_DIM_VAL}" ${mem_recl_b}
customhost.mem.kernel,${HOST_DIM_KEY}="${HOST_DIM_VAL}" ${mem_slab_b}
customhost.disk.used,${HOST_DIM_KEY}="${HOST_DIM_VAL}",mount="${disk_mp}",fs="${disk_fs}" ${disk_used_b}
customhost.disk.available,${HOST_DIM_KEY}="${HOST_DIM_VAL}",mount="${disk_mp}",fs="${disk_fs}" ${disk_avail_b}
EOF
  )

  post_metrics "${payload}"
  echo "Sent CPU%, memory bytes, and disk bytes for host=${HOST_DIM_VAL} mount=${DISK_MOUNTPOINT}"
done
