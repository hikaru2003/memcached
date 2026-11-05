# 残タスク実験手順 (全アーキ × 2 実験)

**最終更新**: 2026-11-05

## 目的: 2 種類の実験を 4 アーキ全てで実施

| 実験 | 目的 | 必要時間 (1 arch) |
|---|---|---|
| **A: hold-split workload mix** | item_lock と slabs_lock を分離測定、GET/SET での挙動差を定量化 | ~30 分 |
| **B: exp-backoff sweep** | glibc 方式の指数バックオフとアーキ依存性の検証 | ~50 分 |

**対象サーバ 4 アーキ**:
- xl170 (Broadwell)
- c220g5 (Skylake)
- sm110p (Sunny Cove)
- c6620 (Emerald Rapids)

**1 セッション (1 arch) あたり所要**: ~1.5h (A + B + 準備・push)
**全 4 アーキ**: ~6h (並列実行推奨)

---

## 0. 事前準備状況 (全て完了済み)

- ✓ `debug/hold-split` ブランチ: 実装・ビルド可能 (既存)
- ✓ `debug/exp-backoff` ブランチ: 実装完了、myfork に push 済み (2026-11-05)
- ✓ `run_expbackoff_sweep.sh`: results ブランチに push 済み (2026-11-05)
- ✓ `run_hold_sweep.sh`: results ブランチに既存

---

## 1. サーバ借用後の初期セットアップ (毎回必要)

```bash
cd /users/Morisaki/memcached
git fetch myfork

# 最新の実験スクリプトを取り込み
git checkout results -- experiment/
# (もし必要なら) results ブランチの最新を pull
git checkout results && git pull myfork results

# バイナリ確認
ls memcached memcached_master memcached_hold_debug
# ↑ 全て存在すべき (setup_cloudlab.sh でビルド済み)
# 無ければ setup_cloudlab.sh を再実行

# exp-backoff バイナリをビルド (まだ無ければ)
if [ ! -x ./memcached_exp_backoff ]; then
    cd /users/Morisaki
    git clone --branch debug/exp-backoff https://github.com/hikaru2003/memcached.git memcached_expbackoff_src 2>/dev/null \
        || (cd memcached_expbackoff_src && git fetch origin debug/exp-backoff && git checkout debug/exp-backoff && git pull)
    cd memcached_expbackoff_src
    ./autogen.sh && ./configure && make -j
    cp memcached /users/Morisaki/memcached/memcached_exp_backoff
    cd /users/Morisaki/memcached
    strings memcached_exp_backoff | grep -q MAX_BACKOFF && echo "[OK] exp-backoff binary built"
fi

# 環境固定 (SMT off / freq pin / turbo off)
sudo bash experiment/setup_perf_env.sh
sudo sh -c 'echo -1 > /proc/sys/kernel/perf_event_paranoid'

# MEMCACHED_BIN 環境変数の汚染を解除
unset MEMCACHED_BIN

echo "=== 初期セットアップ完了 ==="
```

**確認項目**:
- `ls memcached memcached_master memcached_hold_debug memcached_exp_backoff` で 4 ファイル揃う
- `cat /sys/devices/system/cpu/smt/active` が 0
- `cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor` が performance

---

## 2. 実験 A: hold-split workload mix (~30 分)

**目的**: item_lock と slabs_lock を分離測定して、GET/SET 比率による両ロックの挙動差を見る。

### Step A.1: 試走 (3 分)

```bash
cd /users/Morisaki/memcached
MEMCACHED_BIN=./memcached_hold_debug \
PAUSE_PER_ROUND_VALUES="40" \
UPDATE_RATIO=0.5 \
RUNS=1 \
    bash experiment/run_hold_sweep.sh 2>&1 | tail -10

# 出力ディレクトリ確認
LATEST_HOLD=$(ls -dt experiment/results/hold_* | head -1)
ls $LATEST_HOLD/N40/
# 期待: hold_counts.txt, hold_samples_thread{0-3}.bin, hold_item_samples_thread{0-3}.bin
```

**判定**: 両系統 (`hold_samples_*.bin` と `hold_item_samples_*.bin`) が揃えば OK。

### Step A.2: 本番 3 条件 (~30 分)

```bash
tmux new -s hold_mix
cd /users/Morisaki/memcached

cat > /tmp/run_hold_workloads.sh <<'EOF'
#!/bin/bash
set -e
cd /users/Morisaki/memcached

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
ls -d experiment/results/hold_* | tail -3
EOF
chmod +x /tmp/run_hold_workloads.sh
bash /tmp/run_hold_workloads.sh 2>&1 | tee /tmp/hold_mix.log
```

tmux detach は `Ctrl+b d`、再 attach は `tmux a -t hold_mix`。

**完了判定**:
- `ALL hold-split DONE at HH:MM:SS` が表示
- 3 つのディレクトリができる (u=0.0, u=0.5, u=1.0)
- 各ディレクトリの `N40/` 以下に `hold_samples_*.bin` と `hold_item_samples_*.bin` が揃う

---

## 3. 実験 B: exp-backoff sweep (~50 分)

**目的**: MEMCACHED_MAX_BACKOFF を 1〜256 まで変えてスループット・レイテンシを測定。

### Step B.1: 試走 (3 分)

```bash
cd /users/Morisaki/memcached

MEMCACHED_BIN=./memcached_exp_backoff \
MUTILATE_BIN=/users/Morisaki/mutilate/mutilate_p999 \
WARMUP_SEC=30 DURATION=30 RUNS=1 \
MAX_BACKOFF_VALUES="16" \
    bash experiment/run_expbackoff_sweep.sh 2>&1 | tail -10

# 出力確認
LATEST_EXPB=$(ls -dt experiment/results/expbackoff_* | head -1)
cat $LATEST_EXPB/summary.csv
# 期待: master と MB16 の 2 行、両方 QPS/futex 値が妥当
```

**判定**: master と MB16 の QPS が master < MB16 になれば OK。

### Step B.2: 本番 (~50 分)

```bash
tmux new -s expbackoff
cd /users/Morisaki/memcached

MEMCACHED_BIN=./memcached_exp_backoff \
MEMCACHED_MASTER_BIN=./memcached_master \
MUTILATE_BIN=/users/Morisaki/mutilate/mutilate_p999 \
RUNS=3 \
    bash experiment/run_expbackoff_sweep.sh 2>&1 | tee /tmp/expbackoff.log
```

- デフォルトで MAX_BACKOFF ∈ {1, 2, 4, 8, 16, 32, 64, 128, 256} + master の 10 条件
- 各条件 warmup 120s + 3 × 60s = 300s = 5 min
- 計 50 分

**完了判定**: `完了 / results: experiment/results/expbackoff_...` が表示

---

## 4. 結果の push (A と B まとめて)

```bash
cd /users/Morisaki/memcached

# どのディレクトリが対象か確認
ls -d experiment/results/hold_* experiment/results/expbackoff_* | tail -10

# push_results.sh が対応していれば自動で両方 push
# hold を push
EXPERIMENT_TYPE=hold bash experiment/push_results.sh

# expbackoff 用に手動で push (push_results.sh が未対応と想定)
TODAY=$(date +%Y%m%d)
ARCH=$(uname -n | sed 's/[^a-z].*//g')  # e.g. "node" or hostname-arch 判定
# アーキ名はサーバから推測
if lscpu | grep -q "E5-2640"; then ARCH="broadwell"
elif lscpu | grep -q "Silver 4114"; then ARCH="skylake"
elif lscpu | grep -q "Silver 4314"; then ARCH="icelake"
elif lscpu | grep -q "Gold 6554"; then ARCH="emeraldrapids"
else ARCH="unknown"; fi

BRANCH="experiment/results/${ARCH}-expbackoff-${TODAY}"
git checkout -b "$BRANCH"
git add experiment/results/expbackoff_*
git commit -m "results: exp-backoff sweep on ${ARCH} (MAX_BACKOFF 1..256)"
git push myfork "$BRANCH"

echo "Pushed: myfork/${BRANCH}"
```

**光に報告すべきこと**:
- hold ブランチ名 (例: `myfork/experiment/results/broadwell-hold-20261105`)
- exp-backoff ブランチ名 (例: `myfork/experiment/results/broadwell-expbackoff-20261105`)

---

## 5. 実行推奨順 (1 サーバ借用時)

1. **初期セットアップ** (Section 1): 5 分
2. **実験 A 試走** (Step A.1): 3 分
3. **実験 A 本番** (Step A.2): 30 分 (tmux detach して放置可)
4. 完了待ちの間に **実験 B 試走** (Step B.1): 3 分 (A と並行不可、同じメモリ使う)
5. A 完了後、**実験 B 本番** (Step B.2): 50 分 (tmux detach して放置可)
6. **push** (Section 4): 5 分

**合計**: ~1.5h (放置時間込み)

---

## 6. 全 4 アーキ分の管理

| アーキ | CloudLab マシン | 推定実行日 | hold ブランチ | expbackoff ブランチ |
|---|---|---|---|---|
| Broadwell | xl170 | TBD | TBD | TBD |
| Skylake | c220g5 | TBD | TBD | TBD |
| Sunny Cove | sm110p | TBD | TBD | TBD |
| Emerald Rapids | c6620 | TBD | TBD | TBD |

→ 実行後にブランチ名をここに追記していく

---

## 7. トラブルシューティング

### "memcached_exp_backoff not found"
```bash
cd /users/Morisaki
git clone --branch debug/exp-backoff https://github.com/hikaru2003/memcached.git memcached_expbackoff_src
cd memcached_expbackoff_src
./autogen.sh && ./configure && make -j
cp memcached /users/Morisaki/memcached/memcached_exp_backoff
```

### "memcached_hold_debug not found"
→ setup_cloudlab.sh を再実行:
```bash
sudo bash experiment/setup_cloudlab.sh
```

### "MEMCACHED_BIN=./memcached が使われる (hold_debug ではなく)"
→ `unset MEMCACHED_BIN` を実行してから再度スクリプト起動

### "試走で futex/req が 0 や極端値"
→ `strings ./memcached_hold_debug | grep hold_item` で計装確認、何も出なければ別バイナリ配置

### "試走で hold_samples_*.bin が片方しか dump されない"
→ バイナリが古い (debug/hold-split 以外)。`strings ./memcached_hold_debug | grep hold_item_samples` で確認。

### push_results.sh が expbackoff を認識しない
→ 上記 Section 4 の手動 push コマンドを使用

---

## 8. ローカル (ann) での結果解析

全 4 アーキ分 push 完了後、ann マシンでプロット生成:

### A 実験 (hold-split) 解析
```bash
cd ~/Application/memcached
git fetch myfork

# 各アーキの hold ブランチから取り込み
for arch in broadwell skylake icelake emeraldrapids; do
    git archive myfork/experiment/results/${arch}-hold-YYYYMMDD experiment/results/ | tar -xf -
    mkdir -p experiment/results/${arch}/hold_workload_c220g5  # arch 別に移動
    mv experiment/results/hold_* experiment/results/${arch}/hold_workload_c220g5/
done

# 統計抽出 (各 arch × 各 UPDATE_RATIO)
# → 分析スクリプトを別途作成 (plot_hold_workload.py など)
```

### B 実験 (exp-backoff) 解析
```bash
for arch in broadwell skylake icelake emeraldrapids; do
    git archive myfork/experiment/results/${arch}-expbackoff-YYYYMMDD experiment/results/ | tar -xf -
    mkdir -p experiment/results/${arch}/expbackoff_c220g5
    mv experiment/results/expbackoff_* experiment/results/${arch}/expbackoff_c220g5/
done

# 可視化 (未作成): QPS vs MAX_BACKOFF の 4 アーキ比較プロット
# → plot_expbackoff_cross_arch.py を別途作成
```

ローカル解析スクリプトは全 4 アーキ分データ揃ってから作成。
