#ifndef SPINLOCK_H
#define SPINLOCK_H

#include <pthread.h>

#define cpu_relax() asm volatile("rep; nop")

typedef struct {
    pthread_mutex_t mutex;
} spinlock_t;

#define SPINLOCK_INITIALIZER { PTHREAD_MUTEX_INITIALIZER }

/* MySQL (InnoDB) -like spinlock + optional glibc-style exponential backoff.
 *
 * Mode A (固定 N, 既存): MEMCACHED_MAX_BACKOFF 未設定 or 0 の場合
 *   Pattern: [trylock -> cpu_relax x global_pause_per_round] x global_spin_rounds
 *            -> pthread_mutex_lock (futex fallback)
 *   global_pause_per_round を env MEMCACHED_PAUSE_PER_ROUND で指定。
 *
 * Mode B (指数バックオフ): MEMCACHED_MAX_BACKOFF > 0 の場合
 *   Pattern: round r の試行で backoff = min(2^r, max_backoff) PAUSEs を実行。
 *   ロック解放後は呼び出しごとに backoff が 1 からリスタート。
 *   glibc PTHREAD_MUTEX_ADAPTIVE_NP の pthread_mutex_backoff.h 相当 (MAX_BACKOFF=16 デフォルト)。
 *
 * global_spin_rounds   : trylock 失敗時に retry する最大 round 数 (both modes).
 *                        Set via MEMCACHED_SPIN_ROUNDS at startup (default 30).
 * global_pause_per_round : Mode A の 1 round あたり PAUSE 数.
 *                        Set via MEMCACHED_PAUSE_PER_ROUND. 0 = no delay.
 * global_max_backoff   : Mode B の backoff 上限. 0 = Mode A を使う.
 *                        Set via MEMCACHED_MAX_BACKOFF.
 */
extern int global_spin_rounds;
extern int global_pause_per_round;
extern int global_max_backoff;

static inline void spinlock_init(spinlock_t *sl) {
    pthread_mutex_init(&sl->mutex, NULL);
}

static inline void spinlock_lock(spinlock_t *sl) {
    if (global_max_backoff > 0) {
        /* Mode B: exponential backoff (glibc-style) */
        int backoff = 1;
        for (int round = 0; round < global_spin_rounds; round++) {
            if (pthread_mutex_trylock(&sl->mutex) == 0)
                return;
            for (int p = 0; p < backoff; p++) {
                cpu_relax();
            }
            if (backoff < global_max_backoff) {
                backoff <<= 1;
            }
        }
    } else {
        /* Mode A: fixed N PAUSEs per round */
        for (int round = 0; round < global_spin_rounds; round++) {
            if (pthread_mutex_trylock(&sl->mutex) == 0)
                return;
            for (int p = 0; p < global_pause_per_round; p++) {
                cpu_relax();
            }
        }
    }
    pthread_mutex_lock(&sl->mutex);
}

static inline int spinlock_trylock(spinlock_t *sl) {
    return pthread_mutex_trylock(&sl->mutex) == 0 ? 0 : -1;
}

static inline void spinlock_unlock(spinlock_t *sl) {
    pthread_mutex_unlock(&sl->mutex);
}

#endif /* SPINLOCK_H */
