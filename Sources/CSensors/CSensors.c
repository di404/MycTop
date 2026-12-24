#include "CSensors.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/sysctl.h>

// MARK: - IOReport energy counters (private API, no root needed)

typedef struct IOReportSubscription *IOReportSubscriptionRef;
extern CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
extern IOReportSubscriptionRef IOReportCreateSubscription(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
extern CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef, CFMutableDictionaryRef, CFTypeRef);
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef);
extern CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef);
extern int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef, int32_t *);

static double now_seconds(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }

static double joules_per_unit(CFStringRef unit) {
    char s[16] = {0};
    if (!unit || !CFStringGetCString(unit, s, sizeof s, kCFStringEncodingUTF8)) return 0;
    if (strncmp(s, "mJ", 2) == 0) return 1e-3;
    if (strncmp(s, "uJ", 2) == 0) return 1e-6;
    if (strncmp(s, "nJ", 2) == 0) return 1e-9;
    return 0;
}

bool mt_gpu_watts(double *watts) {
    static bool tried = false;
    static IOReportSubscriptionRef sub = NULL;
    static CFMutableDictionaryRef channels = NULL;
    static CFDictionaryRef previous = NULL;
    static double previous_time = 0;

    if (!tried) {
        tried = true;
        CFDictionaryRef group = IOReportCopyChannelsInGroup(CFSTR("Energy Model"), NULL, 0, 0, 0);
        if (group) {
            CFMutableDictionaryRef wanted = CFDictionaryCreateMutableCopy(NULL, 0, group);
            CFRelease(group);
            sub = IOReportCreateSubscription(NULL, wanted, &channels, 0, NULL);
            CFRelease(wanted);
        }
    }
    if (!sub || !channels) return false;

    CFDictionaryRef current = IOReportCreateSamples(sub, channels, NULL);
    double t = now_seconds();
    if (!current) return false;
    CFDictionaryRef delta = previous ? IOReportCreateSamplesDelta(previous, current, NULL) : NULL;
    double elapsed = t - previous_time;
    if (previous) CFRelease(previous);
    previous = current;
    previous_time = t;
    if (!delta) return false;

    double joules = 0;
    CFArrayRef items = CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
    for (CFIndex i = 0; items && i < CFArrayGetCount(items); i++) {
        CFDictionaryRef item = CFArrayGetValueAtIndex(items, i);
        CFStringRef name = IOReportChannelGetChannelName(item);
        if (name && CFStringHasSuffix(name, CFSTR("GPU Energy")))
            joules += IOReportSimpleGetIntegerValue(item, NULL) * joules_per_unit(IOReportChannelGetUnitLabel(item));
    }
    if (elapsed > 0) *watts = joules / elapsed;
    CFRelease(delta);
    return elapsed > 0;
}

// MARK: - SMC

typedef struct { uint8_t major, minor, build, reserved; uint16_t release; } SMCVersion;
typedef struct { uint16_t version, length; uint32_t cpu, gpu, mem; } SMCLimits;
typedef struct { uint32_t size, type; uint8_t attributes; } SMCKeyInfo;
typedef struct {
    uint32_t key;
    SMCVersion version;
    SMCLimits limits;
    SMCKeyInfo info;
    uint8_t result, status, command;
    uint32_t data32;
    uint8_t bytes[32];
} SMCParam;
_Static_assert(sizeof(SMCParam) == 80, "AppleSMC expects an 80 byte struct");

static uint32_t fourcc(const char *s) {
    return (uint32_t)s[0] << 24 | (uint32_t)s[1] << 16 | (uint32_t)s[2] << 8 | (uint32_t)s[3];
}

static bool smc_call(io_connect_t c, SMCParam *in, SMCParam *out) {
    size_t size = sizeof *out;
    return IOConnectCallStructMethod(c, 2, in, sizeof *in, out, &size) == KERN_SUCCESS && out->result == 0;
}

bool mt_smc_read(const char *key, double *value) {
    static io_connect_t conn = 0;
    static bool tried = false;
    if (!tried) {
        tried = true;
        io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
        if (s) {
            if (IOServiceOpen(s, mach_task_self(), 0, &conn) != KERN_SUCCESS) conn = 0;
            IOObjectRelease(s);
        }
    }
    if (!conn || strlen(key) != 4) return false;

    SMCParam in = {0}, out = {0};
    in.key = fourcc(key);
    in.command = 9;
    if (!smc_call(conn, &in, &out)) return false;
    uint32_t type = out.info.type, size = out.info.size;
    in.info.size = size;
    in.command = 5;
    memset(&out, 0, sizeof out);
    if (!smc_call(conn, &in, &out)) return false;

    if (type == fourcc("flt ") && size == 4) {
        float f;
        memcpy(&f, out.bytes, 4);
        *value = f;
        return true;
    }
    if (type == fourcc("ui8 ")) { *value = out.bytes[0]; return true; }
    return false;
}

// MARK: - Die temperature

typedef struct __IOHIDEventSystemClient *HIDClient;
typedef struct __IOHIDServiceClient *HIDService;
typedef struct __IOHIDEvent *HIDEvent;
extern HIDClient IOHIDEventSystemClientCreate(CFAllocatorRef);
extern int IOHIDEventSystemClientSetMatching(HIDClient, CFDictionaryRef);
extern CFArrayRef IOHIDEventSystemClientCopyServices(HIDClient);
extern CFTypeRef IOHIDServiceClientCopyProperty(HIDService, CFStringRef);
extern HIDEvent IOHIDServiceClientCopyEvent(HIDService, int64_t, int32_t, int64_t);
extern double IOHIDEventGetFloatValue(HIDEvent, int32_t);

bool mt_die_temperature(double *hottest, double *mean) {
    static CFMutableArrayRef sensors = NULL;
    if (!sensors) {
        sensors = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
        HIDClient client = IOHIDEventSystemClientCreate(kCFAllocatorDefault); // kept alive for the services
        if (!client) return false;
        int page = 0xff00, usage = 5;
        CFNumberRef p = CFNumberCreate(NULL, kCFNumberIntType, &page), u = CFNumberCreate(NULL, kCFNumberIntType, &usage);
        const void *keys[] = {CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage")}, *values[] = {p, u};
        CFDictionaryRef match = CFDictionaryCreate(NULL, keys, values, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        IOHIDEventSystemClientSetMatching(client, match);
        CFRelease(match); CFRelease(p); CFRelease(u);
        CFArrayRef all = IOHIDEventSystemClientCopyServices(client);
        for (CFIndex i = 0; all && i < CFArrayGetCount(all); i++) {
            HIDService s = (HIDService)CFArrayGetValueAtIndex(all, i);
            CFTypeRef name = IOHIDServiceClientCopyProperty(s, CFSTR("Product"));
            if (name && CFGetTypeID(name) == CFStringGetTypeID() &&
                CFStringFind(name, CFSTR("tdie"), 0).location != kCFNotFound)
                CFArrayAppendValue(sensors, s);
            if (name) CFRelease(name);
        }
        if (all) CFRelease(all);
    }
    double top = 0, sum = 0;
    int n = 0;
    for (CFIndex i = 0; i < CFArrayGetCount(sensors); i++) {
        HIDEvent e = IOHIDServiceClientCopyEvent((HIDService)CFArrayGetValueAtIndex(sensors, i), 15, 0, 0);
        if (!e) continue;
        double v = IOHIDEventGetFloatValue(e, 15 << 16);
        CFRelease(e);
        if (v <= 0 || v > 130) continue;
        if (v > top) top = v;
        sum += v;
        n++;
    }
    if (!n) return false;
    *hottest = top;
    *mean = sum / n;
    return true;
}

// MARK: - Network

bool mt_network_bytes(uint64_t *received, uint64_t *sent) {
    int mib[] = {CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0};
    size_t len = 0;
    if (sysctl(mib, 6, NULL, &len, NULL, 0) != 0) return false;
    len += 4096;
    char *buf = malloc(len);
    if (!buf) return false;
    if (sysctl(mib, 6, buf, &len, NULL, 0) != 0) { free(buf); return false; }
    *received = *sent = 0;
    for (char *p = buf; p < buf + len;) {
        struct if_msghdr *h = (struct if_msghdr *)p;
        if (h->ifm_msglen == 0) break;
        if (h->ifm_type == RTM_IFINFO2) {
            struct if_msghdr2 *m = (struct if_msghdr2 *)p;
            struct sockaddr_dl *dl = (struct sockaddr_dl *)(m + 1);
            if (dl->sdl_nlen >= 2 && dl->sdl_data[0] == 'e' && dl->sdl_data[1] == 'n') {
                *received += m->ifm_data.ifi_ibytes;
                *sent += m->ifm_data.ifi_obytes;
            }
        }
        p += h->ifm_msglen;
    }
    free(buf);
    return true;
}

// MARK: - Processes

bool mt_process_usage(pid_t pid, uint64_t *footprint, uint64_t *energy_nj) {
    struct rusage_info_v6 r;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&r) != 0) return false;
    *footprint = r.ri_phys_footprint;
    *energy_nj = r.ri_energy_nj;
    return true;
}
