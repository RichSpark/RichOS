#pragma once
#include <stdbool.h>
#include <stdint.h>

// CGEvent timestamps are monotonic nanoseconds. Pass the first press
// through, including its repeats and release. Only take a distinct second.
typedef struct {
    uint64_t first;
    bool down;
    bool consume;
} RVEscape;

typedef enum { Forward, Interrupt, Emergency, Swallow } RVEscapeAction;

static inline RVEscapeAction rvEscape(RVEscape *key, uint64_t now, bool down,
                                      bool repeat, bool active) {
    if (!down) {
        bool consumed = key->consume;
        key->consume = key->down = false;
        return consumed ? Swallow : Forward;
    }
    if (repeat || key->down) return key->consume ? Swallow : Forward;
    key->down = true;
    if (key->first && now > key->first && now - key->first <= 1000000000ULL) {
        key->first = 0;
        key->consume = true;
        return Emergency;
    }
    key->first = active ? now : 0;
    return active ? Interrupt : Forward;
}
