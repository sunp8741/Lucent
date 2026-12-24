#include "proc_metrics.h"

#include <libproc.h>
#include <mach/mach_time.h>
#include <sys/resource.h>

static double g_ns_per_tick = 1.0;

__attribute__((constructor))
static void init_timebase(void) {
    mach_timebase_info_data_t tb;
    if (mach_timebase_info(&tb) == KERN_SUCCESS && tb.denom != 0) {
        g_ns_per_tick = (double)tb.numer / (double)tb.denom;
    }
}

static int read_rusage_v4(pid_t pid, struct rusage_info_v4 *out) {
    struct rusage_info_v4 ri;
    int rc = proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ri);
    if (rc != 0) {
        return -1;
    }
    *out = ri;
    return 0;
}

uint64_t fm_phys_footprint_bytes(pid_t pid) {
    struct rusage_info_v4 ri;
    if (read_rusage_v4(pid, &ri) != 0) return 0;
    return ri.ri_phys_footprint;
}

uint64_t fm_resident_size_bytes(pid_t pid) {
    struct rusage_info_v4 ri;
    if (read_rusage_v4(pid, &ri) != 0) return 0;
    return ri.ri_resident_size;
}

uint64_t fm_cpu_time_ns(pid_t pid) {
    struct rusage_info_v4 ri;
    if (read_rusage_v4(pid, &ri) != 0) return 0;
    // ri_user_time / ri_system_time are kernel Mach time ticks; convert to nanoseconds.
    double ticks = (double)ri.ri_user_time + (double)ri.ri_system_time;
    return (uint64_t)(ticks * g_ns_per_tick);
}
