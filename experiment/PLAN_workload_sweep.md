# Workload sweep 実験手順

**目的**: GET:SET 比率と キー分散 (RECORDS) を変えた時のピーク N の挙動を確認する

**対象サーバ**: CloudLab の任意の 1 アーキ (c220g5 Skylake / xl170 Broadwell / sm110p Sunny Cove / c6620 Emerald)
- どれで実行したか結果ディレクトリの `run_info.md` に記録されるので後で分かる
- 今回は **xl170 (Broadwell)** で実行中

**所要時間**: 約 5.4 時間 (9 sweeps × 36min)

---

## 実験条件

### A. GET:SET 比率変更 (RECORDS=1 固定)
| sweep | UPDATE_RATIO | 内容 |
|---|---|---|
| A1 | 0.0 | GET-only (read-heavy) |
| A2 | 0.25 | GET-heavy |
| A3 | 0.5 | 50:50 (ベースライン、既存) |
| A4 | 0.75 | SET-heavy |
| A5 | 1.0 | SET-only (最大書き込み競合) |

### B. キー分散 (UPDATE_RATIO=0.5 固定)
| sweep | RECORDS | 内容 |
|---|---|---|
| B1 | 10 | 低分散 |
| B2 | 100 | 中分散 |
| B3 | 1000 | item_locks ほぼ分散 |
| B4 | 10000 | 完全分散 |

(RECORDS=1 は A3 と重複するため B では省略)

### 共通設定
- N グリッド: `0 2 5 10 20 50 100 200` (8 点)
- RUNS: 3 (従来の 30 → 10 分の 1、トレンド把握優先)
- warmup: 120s / duration: 60s (既存と同じ)
- 1 sweep ≈ 9 config × (120s + 3×60s) ≈ 45min
- 9 sweeps 合計 ≈ 6.8h

---

## Step 1: 環境準備

```bash
# サーバ login 後
cd /users/Morisaki/memcached

# CPU 固定・perf 設定 (毎回必要、リブートで消える)
sudo bash experiment/setup_perf_env.sh
sudo sh -c 'echo -1 > /proc/sys/kernel/perf_event_paranoid'

# MEMCACHED_BIN が余計な値を持っていないか確認
unset MEMCACHED_BIN
```

**setup_perf_env.sh のエラーは無視して OK** (CPU 10-19 への書き込みは SMT off 後の兄弟コアで発生、有効な 0-9 には正しく適用されてる)

## Step 2: 試走 (5 分で終わる)

```bash
cd /users/Morisaki/memcached
RUNS=1 PAUSE_PER_ROUND_VALUES="10" UPDATE_RATIO=0.0 \
    bash experiment/run_utdelay_sweep_p999.sh 2>&1 | tail -10
```

**期待:** `master` と `N10` の 2 行が summary.csv に書かれて正常終了。

## Step 3: 本番 9 sweep 一括実行

```bash
tmux new -s workload_sweep
cd /users/Morisaki/memcached

cat > /tmp/run_all_sweeps.sh <<'EOF'
#!/bin/bash
set -e
cd /users/Morisaki/memcached

N_GRID="0 2 5 10 20 50 100 200"
RUNS_N=3

# A: UPDATE_RATIO sweep (RECORDS=1)
for u in 0.0 0.25 0.5 0.75 1.0; do
    echo ""
    echo "============================================================"
    echo "A: UPDATE_RATIO=$u, RECORDS=1 (start: $(date +%H:%M:%S))"
    echo "============================================================"
    RUNS=$RUNS_N PAUSE_PER_ROUND_VALUES="$N_GRID" UPDATE_RATIO=$u RECORDS=1 \
        bash experiment/run_utdelay_sweep_p999.sh 2>&1 | tail -8
done

# B: RECORDS sweep (UPDATE_RATIO=0.5)
for r in 10 100 1000 10000; do
    echo ""
    echo "============================================================"
    echo "B: RECORDS=$r, UPDATE_RATIO=0.5 (start: $(date +%H:%M:%S))"
    echo "============================================================"
    RUNS=$RUNS_N PAUSE_PER_ROUND_VALUES="$N_GRID" UPDATE_RATIO=0.5 RECORDS=$r \
        bash experiment/run_utdelay_sweep_p999.sh 2>&1 | tail -8
done

echo ""
echo "============================================================"
echo "ALL 9 SWEEPS DONE at $(date +%H:%M:%S)"
echo "============================================================"
ls -la experiment/results/utdelay_p999_*/summary.csv | tail -12
EOF
chmod +x /tmp/run_all_sweeps.sh

bash /tmp/run_all_sweeps.sh 2>&1 | tee /tmp/sweep_all.log
```

**実行開始したら `Ctrl+b d` で detach。** 戻る時は `tmux a -t workload_sweep`。

## Step 4: 完了後 push

```bash
# tmux に戻って完了確認
tmux a -t workload_sweep
# "ALL 9 SWEEPS DONE" が見えたら exit で tmux 抜ける

cd /users/Morisaki/memcached
EXPERIMENT_TYPE=utdelay bash experiment/push_results.sh
```

→ `myfork/experiment/results/skylake-utdelay-YYYYMMDD` のようなブランチが作られる。

ブランチ名を光に教えてくれれば、ローカルでプロット作成する。

---

## トラブルシューティング

### "mutilate が見つからない"
→ `MUTILATE_BIN=/users/Morisaki/mutilate/mutilate_p999 bash ...` で明示指定

### 試走で `master futex/req` が 0 や極端値
→ `./memcached` が master binary を指してる可能性。`ls -la memcached memcached_master` で両方確認、無ければ:
```bash
cp /users/Morisaki/memcached_master_src/memcached memcached_master
```

### 途中で止まった時
```bash
# どの sweep まで完了したか確認
ls -la experiment/results/utdelay_p999_*/summary.csv
# 残りの sweep だけ手動実行
# 例: B1 (RECORDS=10) から再開する場合
for r in 10 100 1000 10000; do
    RUNS=3 PAUSE_PER_ROUND_VALUES="0 2 5 10 20 50 100 200" UPDATE_RATIO=0.5 RECORDS=$r \
        bash experiment/run_utdelay_sweep_p999.sh 2>&1 | tail -8
done
```

---

## 期待される分析結果

### GET:SET 比率
- GET-only: slabs_lock 不要、item_lock 競合も軽い → ピーク N 低下 or 平坦化
- SET-only: slabs_lock 最大競合 → ピーク N が顕著に出る

### キー分散
- RECORDS=10: 10 キーが 2048 item_locks に分散、競合は item_locks 中心
- RECORDS=1000: ほぼ衝突しない、競合は slabs_lock のみ
- RECORDS=10000: 競合最小、スピンの効果ほぼなし

### 論文での使い道
「スピン導入は競合が高い workload で有効、低競合では N の最適化は不要」の裏付け。
現論文の主張「アーキ依存ピーク N」が workload 依存性とも組み合わさることを示す。
