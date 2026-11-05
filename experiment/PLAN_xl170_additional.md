# xl170 (Broadwell) 追加実験手順

**目的**:
1. **A. workload mix による item_lock / slabs_lock 挙動分離** (GET-only / 50:50 / SET-only)
2. **B. 指数バックオフ max 変動 vs スループット**

**対象サーバ**: CloudLab xl170 (Broadwell E5-2640v4)

**推定所要時間**: A 約 2h + B 約 1.5h = **約 3.5h**

---

## A. workload mix × hold-split 実験

### 目的
- GET / SET が item_lock と slabs_lock をどの比率で使うか定量化
- 両ロックの保持時間 (CS 長) が workload mix で変わるか確認
- → 次論文の「ロック別最適化」の基礎データ

### 実験条件
UPDATE_RATIO ∈ {0.0, 0.5, 1.0} × 3 条件
- 各条件で:
  - N (PAUSE 回数) 固定 = 40 (Broadwell の既存最適)
  - item/slabs の呼び出し回数 と 保持時間 p50/p99 を測定

### 必要なバイナリ
`memcached_hold_debug` ← CloudLab setup で既に `/users/Morisaki/memcached/` にあるはず

### Step 1: 環境確認
```bash
cd /users/Morisaki/memcached
ls memcached_hold_debug  # 存在確認
strings memcached_hold_debug | grep hold_item  # hold_item_samples_thread が見えれば OK

sudo bash experiment/setup_perf_env.sh
sudo sh -c 'echo -1 > /proc/sys/kernel/perf_event_paranoid'
```

### Step 2: 3 条件を順次実行

```bash
tmux new -s hold_mix
cd /users/Morisaki/memcached

cat > /tmp/run_hold_workloads.sh <<'EOF'
#!/bin/bash
set -e
cd /users/Morisaki/memcached

# hold_sweep は PAUSE 回数ではなく workload mix を変えるので、
# PAUSE_PER_ROUND_VALUES は固定 N=40 のみ、UPDATE_RATIO を変える
for u in 0.0 0.5 1.0; do
    echo ""
    echo "============================================================"
    echo "hold-split: UPDATE_RATIO=$u (start: $(date +%H:%M:%S))"
    echo "============================================================"
    MEMCACHED_BIN=./memcached_hold_debug \
    PAUSE_PER_ROUND_VALUES="40" \
    UPDATE_RATIO=$u \
    RUNS=3 \
        bash experiment/run_hold_sweep.sh 2>&1 | tail -8
done
echo ""
echo "ALL hold-split DONE at $(date +%H:%M:%S)"
EOF
chmod +x /tmp/run_hold_workloads.sh
bash /tmp/run_hold_workloads.sh 2>&1 | tee /tmp/hold_mix.log
# Ctrl+b d
```

**所要時間**: 3 条件 × (120s warmup + 3×60s + N=40 のみなので ~5min/config) ≒ 30min + master 分 ≒ **約 1-2h**

### Step 3: push
```bash
cd /users/Morisaki/memcached
EXPERIMENT_TYPE=hold bash experiment/push_results.sh
```

---

## B. 指数バックオフ sweep 実験

### 目的
MAX_BACKOFF を変えてスループットを測る。固定 N と比較して、
- 指数バックオフが arch 固有最適化なしに robust か
- MAX_BACKOFF の sweet spot はあるか
を確認。

### 実装 (ローカルで既に実施済みを前提、未実装なら私が別途対応)

**変更ファイル**: `spinlock.h` の `spinlock_lock` / `item_spinlock_lock`
**追加環境変数**: `MEMCACHED_MAX_BACKOFF`
**ブランチ**: `debug/exp-backoff` (新規)

→ **これは別タスクとして事前実装が必要**。実装完了後に下記 sweep。

### 実験条件 (実装完了後)

MAX_BACKOFF ∈ {1, 2, 4, 8, 16, 32, 64, 128, 256} × 9 条件
- 比較用: 固定 N=40 (Broadwell 本論文最適) もう 1 条件

### Step 1: ビルド & push
ローカルで `debug/exp-backoff` ブランチ実装後、CloudLab に取り込み:
```bash
cd /users/Morisaki/memcached
git fetch myfork
git checkout myfork/debug/exp-backoff
make clean && make -j
cp memcached memcached_exp_backoff
# 元に戻す (他実験に影響しないよう)
git checkout results
```

### Step 2: sweep 実行
```bash
tmux new -s expbackoff
cd /users/Morisaki/memcached

cat > /tmp/run_expbackoff.sh <<'EOF'
#!/bin/bash
set -e
cd /users/Morisaki/memcached

for mb in 1 2 4 8 16 32 64 128 256; do
    echo "============================================================"
    echo "exp-backoff: MAX_BACKOFF=$mb (start: $(date +%H:%M:%S))"
    echo "============================================================"
    MEMCACHED_BIN=./memcached_exp_backoff \
    MEMCACHED_MAX_BACKOFF=$mb \
    PAUSE_PER_ROUND_VALUES="dummy" \
    RUNS=3 \
    UPDATE_RATIO=0.5 RECORDS=1 \
        bash experiment/run_utdelay_sweep_p999.sh 2>&1 | tail -5
done

echo "ALL exp-backoff DONE at $(date +%H:%M:%S)"
EOF
```

**注意**: `run_utdelay_sweep_p999.sh` は `PAUSE_PER_ROUND_VALUES` 前提のスクリプトなので、
exp-backoff 用に新スクリプト `run_expbackoff_sweep.sh` を別途作る必要がある可能性大。

### 推定時間
9 conditions × 5min (3 runs) + master = **~50 min**

---

## 進め方

### 今 (xl170 借用中)
**A のみ先に実施推奨** (バイナリは既にあり、すぐ実行可能、2h で完結)

### 後日 (B は実装が必要)
- 私がローカルで `debug/exp-backoff` ブランチを実装 (半日)
- 新 sweep スクリプト作成
- 次に xl170 or 他 arch で B 実験

---

## 結果 push 後にローカルでやる分析

### A
- `hold_item_samples_threadN.bin` と `hold_samples_threadN.bin` から p50/p99/p999 CS 長を取り出す
- UPDATE_RATIO ごとに:
  - item_lock 呼び出し回数 / req (期待: ~2)
  - slabs_lock 呼び出し回数 / req (期待: GET=0, SET=1)
  - 両ロックの保持時間分布
- グラフ化: workload × lock の 2 軸マトリクス

### B
- MAX_BACKOFF vs QPS プロット
- 固定 N=40 と比較: どの MAX_BACKOFF で近い値になるか
- 「指数バックオフは max=16 くらいが頭打ち」の仮説検証
