#include "lom.h"
#include <string.h>
#include <stdlib.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <IOKit/IOKitLib.h>

struct lom { io_connect_t port; int product; };
const char *lom_step = "";

#ifdef LOM_TEST_IPMITOOL
/* Test build only: the same requests go to a LOM on the network (LOM_HOST, LOM_USER, IPMI_PASSWORD).
   LOM_READONLY makes every request that changes something fail before it is sent. */
static int transfer(lom *l, uint8_t fn, uint8_t cmd, const uint8_t *d, int n, uint8_t *out, int *len) {
    static const uint8_t get[][2] = {{6,1},{6,0x42},{6,0x41},{6,0x44},{6,0x46},{0xC,2},{0xC,0x22},{0x36,0x20},{4,0x10},{4,0x13},{0xA,0x42}};
    int i, ok = fn == 6 && cmd == 0x47 && n > 1 && d[1] == 3;
    char c[1024], line[1024]; int k;
    (void)l;
    for (i = 0; i < (int)(sizeof get / 2); i++) if (get[i][0] == fn && get[i][1] == cmd) ok = 1;
    if (getenv("LOM_TRACE")) {
        fprintf(stderr, "%s %02x %02x:", ok ? "get" : "SET", fn, cmd);
        for (i = 0; i < n; i++) fprintf(stderr, fn == 6 && cmd == 0x47 && i > 1 ? " .." : " %02x", d[i]);
        fprintf(stderr, "\n");
    }
    if (!ok && getenv("LOM_READONLY")) { if (len) *len = 0; return 0; }
    k = snprintf(c, sizeof c, "ipmitool -I lanplus -H %s -U %s -E raw 0x%02x 0x%02x", getenv("LOM_HOST"), getenv("LOM_USER"), fn, cmd);
    for (i = 0; i < n; i++) k += snprintf(c + k, sizeof c - k, " 0x%02x", d[i]);
    snprintf(c + k, sizeof c - k, " 2>&1");
    FILE *p = popen(c, "r"); int count = 0, cc = -1;
    if (!p) return LOM_TRANSPORT;
    while (fgets(line, sizeof line, p)) {
        char *r = strstr(line, "rsp=0x"), *s = line, *e;
        if (strstr(line, "HPM")) continue;
        if (r) { cc = (int)strtol(r + 4, NULL, 16); continue; }
        if (line[0] != ' ') continue;
        while (count < 97) { long v = strtol(s, &e, 16); if (e == s) break; if (out) out[count] = (uint8_t)v; count++; s = e; }
    }
    i = pclose(p);
    if (cc > 0) return cc;
    if (i) return LOM_TRANSPORT;
    if (len) *len = count;
    return 0;
}
int lom_present(void) { return 1; }
int lom_open(lom **l) { *l = calloc(1, sizeof **l); return 0; }
void lom_close(lom *l) { free(l); }
#else
static io_service_t service(void) { return IOServiceGetMatchingService(MACH_PORT_NULL, IOServiceMatching("AppleKCS")); }
/* The ACPI device of the management processor. It is there even when macOS has no driver for it. */
static int hardware(void) {
    io_service_t s = IOServiceGetMatchingService(MACH_PORT_NULL, IOServiceNameMatching("IPI0001"));
    if (s) IOObjectRelease(s);
    return s != 0;
}
int lom_present(void) {
    io_service_t s = service();
    if (s) IOObjectRelease(s);
    return s != 0;
}
int lom_open(lom **l) {
    io_service_t s = service();
    io_connect_t p = 0;
    kern_return_t k;
    *l = NULL;
    lom_step = "opening the LOM driver";
    if (!s) return hardware() ? LOM_NO_DRIVER : LOM_NO_DEVICE;
    k = IOServiceOpen(s, mach_task_self(), 0, &p);
    IOObjectRelease(s);
    if (k == kIOReturnNotPrivileged || k == kIOReturnNotPermitted) return LOM_NOT_PRIVILEGED;
    if (k || !p) return k ? (int)k : LOM_TRANSPORT;
    *l = calloc(1, sizeof **l);
    if (!*l) { IOServiceClose(p); return LOM_TRANSPORT; }
    (*l)->port = p;
    return 0;
}
void lom_close(lom *l) { if (l) { IOServiceClose(l->port); free(l); } }
/* Request: netFn << 2, command, data. Reply: netFn, command, completion code, data. */
static int transfer(lom *l, uint8_t fn, uint8_t cmd, const uint8_t *d, int n, uint8_t *out, int *len) {
    uint8_t q[100], r[100];
    size_t size = sizeof r;
    kern_return_t k;
    memset(q, 0, sizeof q); memset(r, 0, sizeof r);
    if (n > 98) return LOM_BAD_VALUE;
    q[0] = (uint8_t)(fn << 2); q[1] = cmd;
    if (n) memcpy(q + 2, d, n);
    k = IOConnectCallStructMethod(l->port, 0, q, n + 2, r, &size);
    memset(q, 0, sizeof q);
    if (k == kIOReturnNotPrivileged || k == kIOReturnNotPermitted) return LOM_NOT_PRIVILEGED;
    if (k) return (int)k;
    if (size < 3) return LOM_SHORT_REPLY;
    if (r[2]) return r[2];
    if (out) memcpy(out, r + 3, size - 3);
    if (len) *len = (int)size - 3;
    return 0;
}
#endif

/* Repeats a request while the LOM says it is busy. */
static int ask(lom *l, uint8_t fn, uint8_t cmd, const uint8_t *d, int n, uint8_t *out, int need) {
    uint8_t r[128];
    int e, len = 0, i;
    for (i = 0; ; i++) {
        e = transfer(l, fn, cmd, d, n, r, &len);
        if (e != 0xC0 || i == 5) break;
        sleep(1);
    }
    if (e) return e;
    if (len < need) return LOM_SHORT_REPLY;
    if (out && need) memcpy(out, r, need);
    return 0;
}
static int lan_get(lom *l, uint8_t ch, uint8_t param, uint8_t *out, int n) {
    uint8_t q[4] = {ch, param, 0, 0}, r[32];
    int e = ask(l, 0x0C, 0x02, q, 4, r, n + 1);
    if (!e) memcpy(out, r + 1, n);
    return e;
}
static int lan_set(lom *l, uint8_t ch, uint8_t param, const uint8_t *d, int n) {
    uint8_t q[32] = {ch, param};
    memcpy(q + 2, d, n);
    return ask(l, 0x0C, 0x01, q, n + 2, NULL, 0);
}
static int lan_set1(lom *l, uint8_t ch, uint8_t param, uint8_t v) { return lan_set(l, ch, param, &v, 1); }
static int sol_set(lom *l, uint8_t ch, uint8_t param, uint8_t v) { uint8_t q[3] = {ch, param, v}; return ask(l, 0x0C, 0x21, q, 3, NULL, 0); }

/* op: 0 disable, 1 enable, 2 set, 3 test. 16 bytes, or 20 for a longer password. */
static int password(lom *l, uint8_t user, uint8_t op, const char *p) {
    uint8_t q[22];
    int n = 0, e;
    size_t k = p ? strlen(p) : 0;
    memset(q, 0, sizeof q);
    q[0] = user; q[1] = op;
    if (p) { n = k > 16 ? 20 : 16; if (n == 20) q[0] |= 0x80; memcpy(q + 2, p, k > 20 ? 20 : k); }
    e = ask(l, 0x06, 0x47, q, n + 2, NULL, 0);
    memset(q, 0, sizeof q);
    return e;
}
static int user_access(lom *l, uint8_t ch, uint8_t flags, uint8_t user, uint8_t level) {
    uint8_t q[4] = {(uint8_t)(0x80 | flags | ch), user, level, 0};
    int e = ask(l, 0x06, 0x43, q, 4, NULL, 0);
    return e == 0xCC ? ask(l, 0x06, 0x43, q, 3, NULL, 0) : e;
}
/* Serial over LAN payload; op 0 = enable, 0x40 = disable. */
static int payload_access(lom *l, uint8_t ch, uint8_t user, uint8_t op) {
    uint8_t q[6] = {ch, (uint8_t)(op | user), 2, 0, 0, 0};
    return ask(l, 0x06, 0x4C, q, 6, NULL, 0);
}
/* mode: 0 disabled, 2 always available. Non-volatile first, then volatile. */
static int channel_access(lom *l, uint8_t ch, uint8_t mode) {
    uint8_t nv[3] = {ch, (uint8_t)(0x40 | mode), 0x44}, v[3] = {ch, (uint8_t)(0x80 | mode), 0x84};
    int e = ask(l, 0x06, 0x40, nv, 3, NULL, 0);
    return e ? e : ask(l, 0x06, 0x40, v, 3, NULL, 0);
}
static int user_name(lom *l, uint8_t user, const char *name) {
    uint8_t q[17];
    memset(q, 0, sizeof q);
    q[0] = user;
    if (name) { size_t k = strlen(name); memcpy(q + 1, name, k > 16 ? 16 : k); }
    return ask(l, 0x06, 0x45, q, 17, NULL, 0);
}

int lom_read(lom *l, lom_config *c) {
    uint8_t r[32], q[2];
    int i, e;
    memset(c, 0, sizeof *c);
    lom_step = "reading the LOM version";
    if ((e = ask(l, 0x06, 0x01, NULL, 0, r, 11))) return e;
    if ((r[6] | r[7] << 8 | (r[8] & 0xF) << 16) != 63) return LOM_NOT_APPLE;
    c->major = r[2] & 0x7F; c->minor = r[3];
    l->product = c->product = r[9] | r[10] << 8;
    lom_step = "looking for LAN channels";
    for (i = 1; i <= 13 && c->channels < 2; i++) {
        q[0] = (uint8_t)i;
        e = ask(l, 0x06, 0x42, q, 1, r, 2);
        if (e == LOM_NOT_PRIVILEGED || e == LOM_TRANSPORT) return e;
        if (!e && ((r[1] & 0x7F) == 4 || (r[1] & 0x7F) == 6)) c->channel[c->channels++].number = (uint8_t)i;
    }
    if (!c->channels) return LOM_NO_CHANNEL;
    c->ports = 2;
    for (i = 0; i < c->channels; i++) {
        lom_channel *x = &c->channel[i];
        lom_step = "reading the network settings";
        if ((e = lan_get(l, x->number, 4, &x->source, 1))) return e;
        x->source &= 0xF;
        if ((e = lan_get(l, x->number, 3, x->ip, 4)) || (e = lan_get(l, x->number, 6, x->mask, 4)) ||
            (e = lan_get(l, x->number, 12, x->router, 4)) || (e = lan_get(l, x->number, 5, x->mac, 6))) return e;
        q[0] = x->number; q[1] = 0x40;
        lom_step = "reading the channel access";
        if ((e = ask(l, 0x06, 0x41, q, 2, r, 2))) return e;
        x->remote = (r[0] & 7) == 2;
    }
    lom_step = "reading the account";
    q[0] = 2;
    if ((e = ask(l, 0x06, 0x46, q, 1, r, 16))) return e;
    memcpy(c->user, r, 16);
    q[0] = c->channel[0].number; q[1] = 2;
    if ((e = ask(l, 0x06, 0x44, q, 2, r, 4))) return e;
    c->userEnabled = (r[1] >> 6) == 1 && (r[3] & 0xF) == 4;
    if (c->product == 4 && c->channels < c->ports) {
        lom_step = "reading the Ethernet port";
        q[0] = 1;
        if ((e = ask(l, 0x36, 0x20, q, 1, r, 1))) return e;
        c->port = r[0];
    }
    return 0;
}

#define STEP(name, call) do { lom_step = name; if ((e = (call))) return e; } while (0)

int lom_apply(lom *l, int index, const uint8_t ip[4], const uint8_t mask[4], const uint8_t router[4], const char *user, const char *pass) {
    lom_config c;
    uint8_t ch, public[18] = "public", none[5] = {0}, now[4];
    int e, i;
    if ((e = lom_read(l, &c))) return e;
    if (index < 0 || index >= c.channels) return LOM_NO_CHANNEL;
    ch = c.channel[index].number;
    lan_set1(l, ch, 10, 0);                 /* not every LOM has parameters 10 and 11 */
    if (ip) {
        struct { uint8_t param; const uint8_t *v; const char *name; } a[3] = {
            {3, ip, "setting the IP address"}, {6, mask, "setting the subnet mask"}, {12, router, "setting the router"}};
        STEP("setting the static address mode", lan_set1(l, ch, 4, 1));
        for (i = 0; i < 3; i++)
            if (lan_get(l, ch, a[i].param, now, 4) || memcmp(now, a[i].v, 4)) STEP(a[i].name, lan_set(l, ch, a[i].param, a[i].v, 4));
    }
    lan_set1(l, ch, 11, 3);
    lan_set1(l, ch, 10, 3);
    STEP("setting the SNMP community", lan_set(l, ch, 16, public, 18));
    STEP("setting the user name", user_name(l, 2, user));
    STEP("setting the password", password(l, 2, 2, pass));
    STEP("enabling the account", password(l, 2, 1, NULL));
    STEP("setting the account privileges", user_access(l, ch, 0x30, 2, 4));
    STEP("allowing serial over LAN", payload_access(l, ch, 2, 0));
    STEP("enabling network access", channel_access(l, ch, 2));
    STEP("enabling serial over LAN", sol_set(l, ch, 1, 1));
    STEP("setting the serial speed", sol_set(l, ch, 5, 9));
    STEP("setting the serial speed", sol_set(l, ch, 6, 9));
    STEP("turning off old authentication", lan_set(l, ch, 2, none, 5));
    STEP("disabling the anonymous account", user_access(l, ch, 0, 1, 0xF));
    STEP("disabling the anonymous account", password(l, 1, 0, NULL));
    lan_set1(l, ch, 11, 0xFE);

    /* The original stops here. Read everything back. */
    if ((e = lom_read(l, &c))) return e;
    lom_step = "checking the new settings";
    if (ip && (memcmp(c.channel[index].ip, ip, 4) || memcmp(c.channel[index].mask, mask, 4) || memcmp(c.channel[index].router, router, 4) || c.channel[index].source != 1)) return LOM_VERIFY;
    if (strncmp(c.user, user, 16) || !c.userEnabled || !c.channel[index].remote) return LOM_VERIFY;
    e = lom_test_password(l, pass);
    return e == 0x80 || e == 0x81 ? LOM_VERIFY : 0;
}

int lom_test_password(lom *l, const char *p) { return password(l, 2, 3, p); }

int lom_set_port(lom *l, int port) {
    lom_config c;
    uint8_t q[2] = {1, (uint8_t)port}, r[1];
    int e, i;
    if ((e = lom_read(l, &c))) return e;
    lom_step = "setting the Ethernet port";
    if (!c.port || port < 1 || port > c.ports) return LOM_BAD_VALUE;
    if (c.port == port) return 0;
    if ((e = ask(l, 0x36, 0x21, q, 2, NULL, 0))) return e;
    lom_step = "restarting the LOM";
    if ((e = ask(l, 0x06, 0x02, NULL, 0, NULL, 0))) return e;
    for (i = 0; i < 60; i++) {
        sleep(1);
        if (i < 4 || ask(l, 0x06, 0x01, NULL, 0, NULL, 0)) continue;
        lom_step = "checking the Ethernet port";
        if (ask(l, 0x36, 0x20, q, 1, r, 1)) continue;
        return r[0] == port ? 0 : LOM_VERIFY;
    }
    return LOM_NO_ANSWER;
}

static void clear_smtp(lom *l, uint8_t param, uint8_t set) {
    uint8_t q[19];
    int block;
    memset(q, 0, sizeof q);
    q[0] = param; q[1] = set;
    for (block = 1; block < 255; block++) { q[2] = (uint8_t)block; if (ask(l, 0x30, 0xB3, q, 19, NULL, 0)) return; }
}
/* 0x80 means that this LOM has no such parameter. */
static int soft(int e) { return e == 0x80 ? 0 : e; }

static int restore_channel(lom *l, uint8_t ch, int users) {
    static const uint8_t zero[18], mask[4] = {255, 255, 255, 0};
    uint8_t q[14];
    int e, i;
    for (i = 1; i < users; i++) {
        STEP("removing account privileges", user_access(l, ch, 0, (uint8_t)i, 0xF));
        STEP("removing account privileges", payload_access(l, ch, (uint8_t)i, 0x40));
    }
    STEP("clearing the network settings", soft(lan_set(l, ch, 4, zero, 1)));
    STEP("clearing the network settings", soft(lan_set(l, ch, 3, zero, 4)));
    STEP("clearing the network settings", soft(lan_set(l, ch, 6, mask, 4)));
    STEP("clearing the network settings", soft(lan_set(l, ch, 12, zero, 4)));
    STEP("clearing the network settings", soft(lan_set(l, ch, 13, zero, 6)));
    STEP("clearing the network settings", soft(lan_set(l, ch, 14, zero, 4)));
    STEP("clearing the network settings", soft(lan_set(l, ch, 15, zero, 6)));
    lan_set1(l, ch, 11, 3);
    lan_set1(l, ch, 10, 0);
    STEP("clearing the SNMP community", soft(lan_set(l, ch, 16, zero, 18)));
    STEP("disabling network access", channel_access(l, ch, 0));
    STEP("disabling serial over LAN", sol_set(l, ch, 1, 0));
    STEP("disabling serial over LAN", sol_set(l, ch, 5, 7));
    STEP("disabling serial over LAN", sol_set(l, ch, 6, 7));
    STEP("clearing authentication", soft(lan_set(l, ch, 2, zero, 5)));
    for (i = 0; i < 4; i++) {               /* alert destinations; the original ignores errors here */
        memset(q, 0, sizeof q);
        lan_set(l, ch, 0xC4, q, 2);
        q[0] = (uint8_t)i;
        lan_set(l, ch, 18, q, 4);
        lan_set(l, ch, 19, q, 13);
    }
    return 0;
}

int lom_restore_defaults(lom *l) {
    lom_config c;
    uint8_t q[24], r[32];
    int e, i, n, users;
    if ((e = lom_read(l, &c))) return e;
    q[0] = c.channel[0].number; q[1] = 1;
    STEP("reading the accounts", ask(l, 0x06, 0x44, q, 2, r, 4));
    users = r[0] & 0x3F;
    for (i = 0; i < c.channels; i++) if ((e = restore_channel(l, c.channel[i].number, users))) return e;
    for (i = 1; i < users; i++) {
        if (i != 1) {
            STEP("removing accounts", user_name(l, (uint8_t)i, NULL));
            STEP("removing accounts", password(l, (uint8_t)i, 2, "                    "));
        }
        STEP("removing accounts", password(l, (uint8_t)i, 0, NULL));
    }
    lom_step = "clearing the email settings";
    clear_smtp(l, 1, (uint8_t)users);
    for (i = 0; i < 4; i++) {
        clear_smtp(l, 4, (uint8_t)i); clear_smtp(l, 3, (uint8_t)i); clear_smtp(l, 5, (uint8_t)i); clear_smtp(l, 7, (uint8_t)i);
        q[0] = 6; q[1] = (uint8_t)i; q[2] = 0;
        ask(l, 0x30, 0xB3, q, 3, NULL, 0);
    }
    q[0] = 8; q[1] = q[2] = 0;              /* alert policies, then event filters */
    if (!ask(l, 0x04, 0x13, q, 3, r, 2)) for (n = r[1] & 0x7F, i = 1; i < n; i++) {
        memset(q, 0, 5); q[0] = 9; q[1] = (uint8_t)i;
        ask(l, 0x04, 0x12, q, 5, NULL, 0);
    }
    if (!ask(l, 0x04, 0x10, NULL, 0, r, 3)) for (n = r[2], i = 1; i <= n; i++) {
        q[0] = 6; q[1] = (uint8_t)i; q[2] = 0;
        if (ask(l, 0x04, 0x13, q, 3, r, 3) || (r[1] & 0x7F) != i) continue;
        q[0] = 7; q[1] = (uint8_t)i; q[2] = r[2] & 0x40 ? r[2] & 0x7F : 0;
        ask(l, 0x04, 0x12, q, 3, NULL, 0);
    }
    STEP("clearing the event log", ask(l, 0x0A, 0x42, NULL, 0, r, 2));
    q[0] = r[0]; q[1] = r[1]; q[2] = 'C'; q[3] = 'L'; q[4] = 'R'; q[5] = 0xAA;
    STEP("clearing the event log", ask(l, 0x0A, 0x47, q, 6, NULL, 0));
    return c.port > 1 ? lom_set_port(l, 1) : 0;
}

const char *lom_error(int code, char *b, size_t n) {
    const char *t = NULL;
    switch (code) {
        case LOM_NO_DEVICE: t = "this Mac has no Lights-Out Management processor"; break;
        case LOM_NO_DRIVER: t = "this Xserve has a LOM, but its macOS does not include the driver for it (AppleKCS). Start up from an older system that does, or change the settings over the network"; break;
        case LOM_NOT_PRIVILEGED: t = "administrator privileges are required"; break;
        case LOM_TRANSPORT: t = "the LOM could not be reached"; break;
        case LOM_SHORT_REPLY: t = "the LOM sent an incomplete reply"; break;
        case LOM_NOT_APPLE: t = "the management processor is not an Apple LOM"; break;
        case LOM_NO_CHANNEL: t = "the LOM has no such network channel"; break;
        case LOM_VERIFY: t = "the LOM accepted the settings but reports different ones"; break;
        case LOM_BAD_VALUE: t = "the LOM does not support this value"; break;
        case LOM_NO_ANSWER: t = "the LOM did not answer within a minute after its restart"; break;
    }
    if (t) snprintf(b, n, "%s", t);
    else if (code > 0 && code < 256) snprintf(b, n, "the LOM refused the request (completion code 0x%02X)", code);
    else snprintf(b, n, "driver error 0x%08X", code);
    return b;
}

int lom_parse_ip(const char *s, uint8_t out[4]) {
    struct in_addr a;
    if (!s || inet_pton(AF_INET, s, &a) != 1) return 0;
    memcpy(out, &a, 4);
    return 1;
}
int lom_is_local_address(const uint8_t ip[4]) {
    struct ifaddrs *list, *i;
    int found = 0;
    if (getifaddrs(&list)) return 0;
    for (i = list; i; i = i->ifa_next)
        if (i->ifa_addr && i->ifa_addr->sa_family == AF_INET && !memcmp(&((struct sockaddr_in *)i->ifa_addr)->sin_addr, ip, 4)) found = 1;
    freeifaddrs(list);
    return found;
}
static int plain(const char *s) { for (; *s; s++) if (*s < 0x20 || *s > 0x7E) return 0; return 1; }
const char *lom_check(const uint8_t ip[4], const uint8_t mask[4], const uint8_t router[4], const char *user, const char *pass) {
    uint32_t a, m, g;
    memcpy(&a, ip, 4); memcpy(&m, mask, 4); memcpy(&g, router, 4);
    a = ntohl(a); m = ntohl(m); g = ntohl(g);
    if (!m || (~m & (~m + 1))) return "The subnet mask is not valid.";
    if (a >> 24 == 0 || a >> 24 == 127 || a >> 28 >= 14 || !(a & ~m) || (a & ~m) == ~m) return "The IP address cannot be used for a computer.";
    if (g && ((g & m) != (a & m) || g == a)) return "The router is not in the same subnet as the IP address.";
    if (lom_is_local_address(ip)) return "This Mac already uses this IP address. The LOM needs an address of its own.";
    if (strlen(user) < 1 || strlen(user) > 16) return "A LOM allows user names of 1 to 16 characters.";
    if (strlen(pass) < 8 || strlen(pass) > 20) return "A LOM allows passwords of 8 to 20 characters.";
    if (!plain(user) || !plain(pass)) return "The user name and password may contain only Latin letters, digits and signs.";
    return NULL;
}

static void quad(FILE *f, int i, const char *k, const uint8_t *v) { fprintf(f, "channel%d.%s=%d.%d.%d.%d\n", i + 1, k, v[0], v[1], v[2], v[3]); }
void lom_print(const lom_config *c, FILE *f) {
    int i;
    fprintf(f, "product=%d\nfirmware=%d.%02X\nchannels=%d\nports=%d\nport=%d\nuser=%s\nuserEnabled=%d\n", c->product, c->major, c->minor, c->channels, c->ports, c->port, c->user, c->userEnabled);
    for (i = 0; i < c->channels; i++) {
        const lom_channel *x = &c->channel[i];
        fprintf(f, "channel%d.number=%d\nchannel%d.source=%d\nchannel%d.remote=%d\n", i + 1, x->number, i + 1, x->source, i + 1, x->remote);
        quad(f, i, "ip", x->ip); quad(f, i, "mask", x->mask); quad(f, i, "router", x->router);
        fprintf(f, "channel%d.mac=%02x:%02x:%02x:%02x:%02x:%02x\n", i + 1, x->mac[0], x->mac[1], x->mac[2], x->mac[3], x->mac[4], x->mac[5]);
    }
}
void lom_scan(const char *s, lom_config *c) {
    char k[32], v[64];
    int i, m[6], j;
    if (sscanf(s, "%31[^=]=%63[^\n]", k, v) != 2) return;
    if (!strcmp(k, "product")) c->product = atoi(v);
    else if (!strcmp(k, "firmware")) sscanf(v, "%d.%x", &c->major, (unsigned *)&c->minor);
    else if (!strcmp(k, "channels")) c->channels = atoi(v) > 2 ? 2 : atoi(v);
    else if (!strcmp(k, "ports")) c->ports = atoi(v);
    else if (!strcmp(k, "port")) c->port = atoi(v);
    else if (!strcmp(k, "user")) { memset(c->user, 0, sizeof c->user); strncpy(c->user, v, 16); }
    else if (!strcmp(k, "userEnabled")) c->userEnabled = atoi(v);
    else if (!strncmp(k, "channel", 7) && (k[7] == '1' || k[7] == '2') && k[8] == '.') {
        lom_channel *x; const char *p = k + 9;
        i = k[7] - '1'; x = &c->channel[i];
        if (!strcmp(p, "number")) x->number = (uint8_t)atoi(v);
        else if (!strcmp(p, "source")) x->source = (uint8_t)atoi(v);
        else if (!strcmp(p, "remote")) x->remote = atoi(v);
        else if (!strcmp(p, "ip")) lom_parse_ip(v, x->ip);
        else if (!strcmp(p, "mask")) lom_parse_ip(v, x->mask);
        else if (!strcmp(p, "router")) lom_parse_ip(v, x->router);
        else if (!strcmp(p, "mac") && sscanf(v, "%x:%x:%x:%x:%x:%x", (unsigned *)&m[0], (unsigned *)&m[1], (unsigned *)&m[2], (unsigned *)&m[3], (unsigned *)&m[4], (unsigned *)&m[5]) == 6)
            for (j = 0; j < 6; j++) x->mac[j] = (uint8_t)m[j];
    }
}
