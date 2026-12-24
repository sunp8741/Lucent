#ifndef FM_PROC_METRICS_H
#define FM_PROC_METRICS_H

#include <stdint.h>
#include <sys/types.h>

uint64_t fm_phys_footprint_bytes(pid_t pid);
uint64_t fm_resident_size_bytes(pid_t pid);
uint64_t fm_cpu_time_ns(pid_t pid);

#endif
