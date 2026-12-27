#include "../Escape.h"
#include <assert.h>

int main(void) {
    assert(rvWithinSlop(1, 0) && rvWithinSlop(-2, 2));
    assert(rvWithinSlop(4, 0) && !rvWithinSlop(3, 3));
    assert(!rvWithinSlop(0, -5));
    RVEscape key = {0};
    assert(rvEscape(&key,1,true,false,true) == Interrupt);
    assert(rvEscape(&key,2,true,true,false) == Forward);
    assert(rvEscape(&key,3,true,false,false) == Forward);
    assert(rvEscape(&key,4,false,false,false) == Forward);
    assert(rvEscape(&key,1000000001,true,false,false) == Emergency);
    assert(rvEscape(&key,1000000002,true,true,false) == Swallow);
    assert(rvEscape(&key,1000000003,false,false,false) == Swallow);
    assert(rvEscape(&key,1000000004,true,false,false) == Forward);
    assert(rvEscape(&key,1000000005,false,false,false) == Forward);
    key = (RVEscape){0};
    assert(rvEscape(&key,1,true,false,true) == Interrupt);
    assert(rvEscape(&key,2,false,false,false) == Forward);
    assert(rvEscape(&key,1000000002,true,false,false) == Forward);
}
