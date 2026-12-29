#pragma once
#include <stdbool.h>
#include <stdint.h>

// Measure from the handoff, never from the previous event. A slow
// deliberate move still ends control. Do not filter the user's motion.
static inline bool rvWithinSlop(double dx, double dy) {
    // Freefall's assistive distance, with no event-count or time gate.
    const double takeover = 48;
    return dx*dx + dy*dy < takeover*takeover;
}

// A computer job waits for any real movement, which costs nothing. This much a
// mouse reports when it is only touched.
static inline bool rvUntouched(double dx, double dy) { return dx*dx + dy*dy < 3*3; }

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
