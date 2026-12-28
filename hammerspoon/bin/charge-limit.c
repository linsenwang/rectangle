// 只允许读取电池遥测和调整 bf 系列充电阈值。无任意 SMC 键、路径或命令参数。
#include <IOKit/IOKitLib.h>
#include <libkern/OSByteOrder.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/file.h>
#include <sys/stat.h>

typedef struct {
    uint32_t key;
    uint8_t version[6];
    uint16_t reserved;
    uint8_t power[16];
    struct { uint32_t size, type; uint8_t flags; } info;
    uint8_t result, status, command;
    uint32_t index;
    uint8_t bytes[32];
} Message;
_Static_assert(sizeof(Message) == 80 && offsetof(Message, bytes) == 48, "AppleSMC ABI");

enum { Upper = 0x62664430, Lower = 0x62664530, Mode = 0x62664630,
       Temperature = 0x54423054, Current = 0x42304143 };
typedef struct { uint32_t low, high, mode; } Limits;
static io_connect_t connection;

static int call(Message *req, Message *res, uint8_t command) {
    req->command = command;
    size_t size = sizeof(*res);
    memset(res, 0, sizeof(*res));
    kern_return_t rc = IOConnectCallStructMethod(connection, 2, req, sizeof(*req), res, &size);
    if (rc || size != sizeof(*res) || res->result) {
        fprintf(stderr, "SMC %08x command %u: 0x%x / %u\n", req->key, command, rc, res->result);
        return -1;
    }
    return 0;
}

static int transfer(uint32_t key, void *value, int write) {
    Message req = {.key = key}, res;
    if (call(&req, &res, 9)) return -1;
    uint32_t size = key == Mode ? 1 : key == Current ? 2 : 4;
    uint32_t type = key == Mode ? 0x75693820 : key == Current ? 0x73693136 :
                    key == Temperature ? 0x666c7420 : 0x75693332;
    if (res.info.size != size || res.info.type != type) {
        fprintf(stderr, "Unsupported SMC key %08x: %08x / %u\n", key, res.info.type, res.info.size);
        return -1;
    }
    req.info = res.info;
    if (write) memcpy(req.bytes, value, size);
    if (call(&req, &res, write ? 6 : 5)) return -1;
    if (!write) memcpy(value, res.bytes, size);
    return 0;
}

static int readLimits(Limits *limits) {
    *limits = (Limits){0};
    if (transfer(Lower, &limits->low, 0) || transfer(Upper, &limits->high, 0) ||
        transfer(Mode, &limits->mode, 0)) return -1;
    if ((limits->mode != 0 && limits->mode != 2) || limits->high > 100 ||
        limits->low > limits->high || (limits->mode && limits->high == 0)) {
        fprintf(stderr, "Unsupported firmware state\n");
        return -1;
    }
    return 0;
}

static int change(uint32_t key, uint32_t value) {
    uint32_t actual = 0;
    if (transfer(key, &actual, 0)) return -1;
    if (actual == value) return 0;
    if (transfer(key, &value, 1) || transfer(key, &actual, 0) || actual != value) {
        fprintf(stderr, "SMC write verification failed: %08x\n", key);
        return -1;
    }
    return 0;
}

// 上移时先放宽上限，下移时先降低下限，避免中间状态上下限倒置。
static int apply(Limits target) {
    Limits now;
    if (readLimits(&now)) return -1;
    if (!target.mode && change(Mode, 0)) return -1;
    if (target.high >= now.high) {
        if (change(Upper, target.high) || change(Lower, target.low)) return -1;
    } else if (change(Lower, target.low) || change(Upper, target.high)) return -1;
    if (target.mode && change(Mode, 2)) return -1;
    return readLimits(&now) || now.mode != target.mode ||
           now.low != target.low || now.high != target.high ? -1 : 0;
}

static int percent(const char *s) {
    if (!*s || strlen(s) > 3) return -1;
    int value = 0;
    for (; *s; ++s) {
        if (*s < '0' || *s > '9') return -1;
        value = value * 10 + *s - '0';
    }
    return value;
}

int main(int argc, char **argv) {
    int status = argc == 2 && !strcmp(argv[1], "status");
    int off = argc == 2 && !strcmp(argv[1], "off");
    int set = argc == 4 && !strcmp(argv[1], "set");
    int low = set ? percent(argv[2]) : -1, high = set ? percent(argv[3]) : -1;
    if (!status && !off && !(set && low >= 39 && low < high && high <= 100)) {
        fprintf(stderr, "usage: charge-limit status | off | set LOW HIGH (39 <= LOW < HIGH <= 100)\n");
        return 64;
    }
    if (!status) {
        if (geteuid() != 0) { fprintf(stderr, "Administrator permission required\n"); return 77; }
        int lock = open("/private/var/run/hs-charge-limit.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0600);
        if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB)) { perror("charge lock"); return 75; }
    }
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service || IOServiceOpen(service, mach_task_self(), 0, &connection)) {
        fprintf(stderr, "Cannot open AppleSMC\n"); return 1;
    }
    IOObjectRelease(service);
    Limits before;
    if (readLimits(&before)) return 1;
    if (!status) {
        Limits target = off ? (Limits){before.low, before.high, 0} :
                              (Limits){(uint32_t)low, (uint32_t)high, 2};
        if (apply(target)) {
            fprintf(stderr, "Update failed, rollback %s\n", apply(before) ? "FAILED" : "OK");
            return 1;
        }
        before = target;
    }
    float temperature = 0;
    int16_t current = 0;
    int hasTemp = !transfer(Temperature, &temperature, 0) && temperature > 0 && temperature < 100;
    int hasCurrent = !transfer(Current, &current, 0);
    printf("%u %u %u ", before.low, before.high, before.mode);
    if (hasTemp) printf("%.1f ", temperature); else printf("- ");
    if (hasCurrent) printf("%d\n", current); else printf("-\n");
    IOServiceClose(connection);
    return 0;
}
