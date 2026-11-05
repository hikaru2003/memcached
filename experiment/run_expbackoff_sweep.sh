#!/bin/bash
# Usage:
#   cd ~/memcached
#   bash experiment/run_expbackoff_sweep.sh
#
# Description:
#   指数バックオフモード (MEMCACHED_MAX_BACKOFF) の max 値を sweep して
#   スループットの変化を測定する。
#   同じバイナリで固定 N モードとの比較も可能:
#     MEMCACHED_MAX_BACKOFF 未設定 or 0 → 固定 N (従来)
#     MEMCACHED_MAX_BACKOFF > 0        → 指数バックオフ (round r で 2^r PAUSE、max 上限)
#
#   前提: debug/exp-backoff ブランチの memcached_exp_backoff バイナリが用意されていること。
#
# Parameters (env vars):
#   MEMCACHED_BIN         - exp-backoff 版バイナリ   (default: ./memcached_exp_backoff)
#   MEMCACHED_MASTER_BIN  - master バイナリ          (default: ./memcached_master)
#   MUTILATE_BIN          - mutilate バイナリ        (default: ../mutilate/mutilate_p999)
#   MC_THREADS            - memcached worker 数      (default: 4)
#   MUT_THREADS           - mutilate thread 数       (default: 4)
#   DEPTH                 - mutilate pipeline depth  (default: 32)
#   RECORDS               - key range                (default: 1)
#   UPDATE_RATIO          - SET 比率                 (default: 0.5)
#   WARMUP_SEC            - warmup 秒                (default: 120)
#   DURATION              - 計測秒                   (default: 60)
#   RUNS                  - 各 max_backoff の run 数 (default: 3)
#   SPIN_ROUNDS           - trylock round 数          (default: 30)
#   MAX_BACKOFF_VALUES    - sweep 値                 (default: "1 2 4 8 16 32 64 128 256")
#   PORT                  - memcached port           (default: 11222)
#   MC_CPUS               - memcached CPU affinity   (default: 0-3)
#   WL_CPUS               - mutilate CPU affinity    (default: 4-7)
#
# Output:
#   experiment/results/expbackoff_YYYYMMDD_HHMMSS/
#     run_info.md    - 実験パラメータ
#     summary.csv    - MAX_BACKOFF 別の mean QPS / p99 / p999
#     raw/mut_<label>_run<i>.log  - mutilate 生ログ
#
# Prerequisites:
#   - setup_perf_env.sh 適用済み (SMT off, perf governor, turbo off)
#   - memcached_exp_backoff が存在 (debug/exp-backoff ブランチからビルド)

set -uo pipefail

MEMCACHED_BIN="${MEMCACHED_BIN:-./memcached_exp_backoff}"
MEMCACHED_MASTER_BIN="${MEMCACHED_MASTER_BIN:-./memcached_master}"
MUTILATE_BIN="${MUTILATE_BIN:-../mutilate/mutilate_p999}"
MC_THREADS="${MC_THREADS:-4}"
MUT_THREADS="${MUT_THREADS:-4}"
MUT_CONNS="${MUT_CONNS:-1}"
DEPTH="${DEPTH:-32}"
RECORDS="${RECORDS:-1}"
UPDATE_RATIO="${UPDATE_RATIO:-0.5}"
WARMUP_SEC="${WARMUP_SEC:-120}"
DURATION="${DURATION:-60}"
RUNS="${RUNS:-3}"
SPIN_ROUNDS="${SPIN_ROUNDS:-30}"
MAX_BACKOFF_VALUES="${MAX_BACKOFF_VALUES:-1 2 4 8 16 32 64 128 256}"
PORT="${PORT:-11222}"
MC_CPUS="${MC_CPUS:-0-3}"
WL_CPUS="${WL_CPUS:-4-7}"

if [ ! -x "$MEMCACHED_BIN" ]; then
    echo "[ERROR] $MEMCACHED_BIN not found. Build debug/exp-backoff branch first." >&2
    exit 1
fi
if [ ! -x "$MEMCACHED_MASTER_BIN" ]; then
    echo "[WARN] $MEMCACHED_MASTER_BIN not found. Skipping master baseline." >&2
    HAVE_MASTER=0
else
    HAVE_MASTER=1
fi

TS=$(date +%Y%m%d_%H%M%S)
RESULT_DIR="experiment/results/expbackoff_${TS}"
mkdir -p "$RESULT_DIR/raw"

# run_info.md
cat > "$RESULT_DIR/run_info.md" <<EOF
# Run info (exp-backoff sweep)
- date: $(date '+%Y-%m-%d %H:%M:%S')
- commit: $(git rev-parse --short HEAD 2>/dev/null || echo unknown)
- branch: $(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)
- exp_backoff_bin: $MEMCACHED_BIN
- master_bin: $MEMCACHED_MASTER_BIN
- mutilate_bin: $MUTILATE_BIN
- mc_threads: $MC_THREADS (cpus: $MC_CPUS)
- mut: -T $MUT_THREADS -c $MUT_CONNS -d $DEPTH -r $RECORDS -u $UPDATE_RATIO
- warmup: ${WARMUP_SEC}s / duration: ${DURATION}s / runs: $RUNS
- spin_rounds: $SPIN_ROUNDS (fixed)
- max_backoff values: $MAX_BACKOFF_VALUES
EOF

SUMMARY="$RESULT_DIR/summary.csv"
echo "label,max_backoff,spin_rounds,run,QPS,r_p99_us,r_p999_us" > "$SUMMARY"

# ---- memcached lifecycle ----
MC_PID=""
cleanup() {
    if [ -n "$MC_PID" ] && kill -0 "$MC_PID" 2>/dev/null; then
        kill "$MC_PID" 2>/dev/null; wait "$MC_PID" 2>/dev/null
    fi
    MC_PID=""
}
trap cleanup EXIT

start_mc() {
    local bin=$1 mb=$2
    cleanup
    fuser -k "${PORT}"/tcp 2>/dev/null || true
    sleep 0.3
    if [ "$mb" = "master" ]; then
        taskset -c "$MC_CPUS" "$bin" -p "$PORT" -t "$MC_THREADS" -m 256 -u nobody 2>&1 &
    else
        MEMCACHED_SPIN_ROUNDS="$SPIN_ROUNDS" \
        MEMCACHED_MAX_BACKOFF="$mb" \
            taskset -c "$MC_CPUS" "$bin" -p "$PORT" -t "$MC_THREADS" -m 256 -u nobody 2>&1 &
    fi
    MC_PID=$!
    for i in $(seq 1 10); do
        sleep 0.5
        if ss -tnlp 2>/dev/null | grep -q ":$PORT"; then
            echo "[mc] PID=$MC_PID  bin=$(basename "$bin")  max_backoff=$mb"
            return 0
        fi
    done
    echo "[ERROR] memcached did not start" >&2; return 1
}

extract_qps()   { grep -E "^Total QPS" "$1" | awk '{print $4}'; }
extract_r_p99() { grep -E "^read"   "$1" | awk '{print $10}'; }
extract_r_p999(){ grep -E "^read"   "$1" | awk '{print $11}'; }

run_one() {
    local label=$1 bin=$2 mb=$3
    echo ""
    echo "=============================="
    echo " $label  (max_backoff=$mb)"
    echo "=============================="
    start_mc "$bin" "$mb"
    echo "    warmup ${WARMUP_SEC}s ..."
    taskset -c "$WL_CPUS" "$MUTILATE_BIN" \
        -s "127.0.0.1:$PORT" -r "$RECORDS" -u "$UPDATE_RATIO" \
        -T "$MUT_THREADS" -c "$MUT_CONNS" -d "$DEPTH" -t "$WARMUP_SEC" \
        > /dev/null 2>&1 || true
    for i in $(seq 1 "$RUNS"); do
        local log="$RESULT_DIR/raw/mut_${label}_run${i}.log"
        taskset -c "$WL_CPUS" "$MUTILATE_BIN" \
            -s "127.0.0.1:$PORT" -r "$RECORDS" -u "$UPDATE_RATIO" \
            -T "$MUT_THREADS" -c "$MUT_CONNS" -d "$DEPTH" -t "$DURATION" \
            > "$log" 2>&1
        local q p99 p999
        q=$(extract_qps "$log")
        p99=$(extract_r_p99 "$log")
        p999=$(extract_r_p999 "$log")
        printf "    run %d/%d: QPS=%s  r_p99=%s  r_p999=%s\n" "$i" "$RUNS" "$q" "$p99" "$p999"
        echo "$label,$mb,$SPIN_ROUNDS,$i,$q,$p99,$p999" >> "$SUMMARY"
    done
}

# ---- master baseline ----
if [ "$HAVE_MASTER" = "1" ]; then
    run_one "master" "$MEMCACHED_MASTER_BIN" "master"
fi

# ---- exp-backoff sweep ----
for mb in $MAX_BACKOFF_VALUES; do
    run_one "MB${mb}" "$MEMCACHED_BIN" "$mb"
done

cleanup

echo ""
echo "============================================================"
echo " 完了"
echo " results: $RESULT_DIR"
echo " summary: $SUMMARY"
echo "============================================================"
