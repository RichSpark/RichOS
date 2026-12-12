// Every number that bounds the Connect Worker's work, each beside what one real user needs and
// what it protects. test/limits.test.js holds each to those two numbers.

// New-Mac setups one internet address (an IPv6 address by its /64) may make in any 24 hours. A real
// user sets up a Mac once; ten leaves room for an office or household whose Macs share one address,
// and one address takes at most ten of HOST_CAPACITY's places a day.
export const SETUPS_PER_DAY = 10;

// One scheduled run is one Worker invocation. Workers Free allows it 50 D1 queries (a D1 batch is
// one) and 50 subrequests to other services (Cloudflare's API, APNs, FCM):
// developers.cloudflare.com/d1/platform/limits/ and /workers/platform/limits/.
export const RUN_QUERIES = 50, RUN_SUBREQUESTS = 50;
// A host repair needs at most 8 D1 queries (lease to release) and 6 Cloudflare calls (a new Mac's
// tunnel lookup and creation, its ownership check and configuration, its DNS lookup and creation).
export const HOST_QUERIES = 8, HOST_SUBREQUESTS = 6;
// Each repair run takes this many hosts from each list (unfinished, on), every REPAIR_EVERY minutes.
export const HOSTS_EACH = 2, REPAIR_EVERY = 5;
