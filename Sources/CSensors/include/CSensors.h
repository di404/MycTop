#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <sys/types.h>

/// Mean GPU power since the previous call, in watts. Returns false on the first call or if unsupported.
/// The CPU channels of the same group read as zero without root on macOS 27, so they are not exposed.
bool mt_gpu_watts(double *watts);

/// Reads a numeric SMC key such as "PSTR" (total system watts) or "F0Ac" (fan rpm).
bool mt_smc_read(const char *key, double *out);

/// Hottest and mean SoC die temperature in °C.
bool mt_die_temperature(double *hottest, double *mean);

/// Cumulative bytes over physical interfaces (en*).
bool mt_network_bytes(uint64_t *received, uint64_t *sent);

/// Memory footprint (bytes) and cumulative energy (nJ). Only works for the current user's processes.
bool mt_process_usage(pid_t pid, uint64_t *footprint, uint64_t *energy_nj);
