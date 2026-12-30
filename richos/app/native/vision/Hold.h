#pragma once
#include <stdbool.h>

// Whose hand is on the mouse. Any movement of the person's makes Rich wait at
// once. Where the pointer is then decides: on Rich's own popup or bar he waits
// and goes on by himself once it has left and the mouse is still. Anywhere else
// a mouse that keeps moving takes the Mac back. Times are seconds.
typedef struct {
    double start;  // of the way to the popup, or of the way off it
    double last;   // movement
    bool reached;  // the popup or bar, or this began with a press on a card
    bool on;       // the hand is on it now
    bool moved;    // a popup that appears under a resting pointer is no hand
} RVHold;

typedef enum { StillWaiting, GoOn, TakeBack } RVHoldStep;

static const double rvReach = 2, rvWander = 2.5, rvStillness = .7;

static inline RVHold rvHold(double now, bool pressed) {
    return (RVHold){now,now,pressed,false,false};
}

static inline bool rvHoldOn(RVHold *hold, double now, bool over) {
    if (over && hold->moved) return hold->on = hold->reached = true;
    if (hold->on) { hold->on = false; hold->start = hold->last = now; }
    return false;
}

// The person moved the mouse, pressed or scrolled on what is Rich's.
static inline RVHoldStep rvHoldMoved(RVHold *hold, double now, bool over) {
    hold->moved = true;
    bool on = rvHoldOn(hold,now,over);
    hold->last = now;
    return !on && now - hold->start > (hold->reached ? rvWander : rvReach) ? TakeBack : StillWaiting;
}

// Nothing happened. Asked again and again until it says to go on.
static inline RVHoldStep rvHoldRest(RVHold *hold, double now, bool over) {
    return !rvHoldOn(hold,now,over) && now - hold->last >= rvStillness ? GoOn : StillWaiting;
}
