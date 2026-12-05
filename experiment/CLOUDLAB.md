# CloudLab で実験を動かすときの注意

## CloudLab サーバでの perf_event_paranoid エラー

**症状**: `run_futex_sweep*.sh` 実行時に以下のエラーが出る
```
[ERROR] PERF_BIN が見つからない: /home/morisaki/linux/tools/perf/perf
[WARN] perf_event_paranoid=4: syscall tracepoint には -1 以下が必要
```

**原因**:
1. CloudLab サーバにはカスタムビルドの perf がない（ann サーバ専用パスがデフォルト）
2. `perf_event_paranoid` がデフォルトで 4（権限不足）

**解決手順**:
```bash
sudo sh -c 'echo -1 > /proc/sys/kernel/perf_event_paranoid'
PERF_BIN=/usr/bin/perf bash experiment/run_futex_sweep_trial.sh
# 本番も同様
PERF_BIN=/usr/bin/perf bash experiment/run_futex_sweep.sh
```
