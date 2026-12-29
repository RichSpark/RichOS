#include "../Hold.h"
#include "../Escape.h"
#include <assert.h>

int main(void) {
    // A bump: Rich waits and goes on once the mouse is still.
    RVHold h = rvHold(10,false);
    assert(rvHoldMoved(&h,10,false) == StillWaiting);
    assert(rvHoldRest(&h,10.6,false) == StillWaiting);
    assert(rvHoldRest(&h,10.71,false) == GoOn);

    // On the way to the popup within two seconds, there for a minute, away again.
    h = rvHold(10,false);
    for (double t=10;t<11.9;t+=.05) assert(rvHoldMoved(&h,t,false) == StillWaiting);
    assert(rvHoldMoved(&h,11.9,true) == StillWaiting && h.on);
    for (double t=12;t<72;t+=.06) assert(rvHoldRest(&h,t,true) == StillWaiting);
    assert(rvHoldMoved(&h,72,false) == StillWaiting && !h.on);
    assert(rvHoldMoved(&h,74.4,false) == StillWaiting);
    assert(rvHoldRest(&h,75.2,false) == GoOn);

    // The popup is folded or closed under the hand that pressed it.
    h = rvHold(10,false);
    assert(rvHoldMoved(&h,10.5,true) == StillWaiting);
    assert(rvHoldRest(&h,14,false) == StillWaiting && !h.on);
    assert(rvHoldRest(&h,14.71,false) == GoOn);

    // Still moving after two seconds elsewhere is a hand on the Mac.
    h = rvHold(10,false);
    assert(rvHoldMoved(&h,11.95,false) == StillWaiting);
    assert(rvHoldMoved(&h,12.05,false) == TakeBack);
    // So is one that left the popup and does not come to rest.
    h = rvHold(10,false);
    assert(rvHoldMoved(&h,11,true) == StillWaiting);
    assert(rvHoldMoved(&h,12,false) == StillWaiting);
    assert(rvHoldMoved(&h,14.6,false) == TakeBack);

    // After a press on a card, also when the popup comes under the resting pointer.
    h = rvHold(10,true);
    assert(rvHoldRest(&h,10.5,true) == StillWaiting && !h.on);
    assert(rvHoldRest(&h,10.8,true) == GoOn);

    assert(rvUntouched(2,-2) && !rvUntouched(3,0));
}
