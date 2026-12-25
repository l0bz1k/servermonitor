/* Setup of the Xserve LOM from the Xserve itself. Plain C, OS X 10.9 and later.
   The requests repeat IPMIConfigureLANChannelForRemoteAccess, IPMISetLANChannelToPhysicalPortMap
   and IPMIRestoreBMCFactoryDefaults of Apple's PlatformHardwareManagement framework. */
#ifndef LOM_H
#define LOM_H
#include <stdint.h>
#include <stdio.h>

/* Results: 0 = success, 1...255 = IPMI completion code, larger = one of these or an IOReturn. */
enum { LOM_NO_DEVICE = 0x1001, LOM_NO_DRIVER, LOM_NOT_PRIVILEGED, LOM_TRANSPORT, LOM_SHORT_REPLY, LOM_NOT_APPLE, LOM_NO_CHANNEL, LOM_VERIFY, LOM_BAD_VALUE, LOM_NO_ANSWER };

typedef struct lom lom;
typedef struct {
    uint8_t number;             /* IPMI channel; 0 = none */
    uint8_t source;             /* 1 static, 2 DHCP */
    uint8_t ip[4], mask[4], router[4], mac[6];
    int remote;                 /* channel access is "always available" */
} lom_channel;
typedef struct {
    int product, major, minor;  /* LOM model and firmware */
    int channels, ports;
    lom_channel channel[2];
    int port;                   /* Ethernet port the single channel uses; 0 = not selectable */
    char user[17];              /* account 2, the administrator */
    int userEnabled;
} lom_config;

int  lom_present(void);                     /* no privileges needed */
int  lom_open(lom **l);
void lom_close(lom *l);
int  lom_read(lom *l, lom_config *c);
/* index is 0 or 1. NULL ip leaves the addresses alone. */
int  lom_apply(lom *l, int index, const uint8_t ip[4], const uint8_t mask[4], const uint8_t router[4], const char *user, const char *password);
int  lom_set_port(lom *l, int port);        /* restarts the LOM when the port changes */
int  lom_restore_defaults(lom *l);
int  lom_test_password(lom *l, const char *password);   /* 0 right, 0x80 wrong */

const char *lom_error(int code, char *buffer, size_t size);
extern const char *lom_step;                /* the step that failed */

int  lom_parse_ip(const char *s, uint8_t out[4]);       /* 1 = valid */
/* NULL = fine, otherwise the original's message for the user. */
const char *lom_check(const uint8_t ip[4], const uint8_t mask[4], const uint8_t router[4], const char *user, const char *password);
int  lom_is_local_address(const uint8_t ip[4]);
void lom_print(const lom_config *c, FILE *f);           /* key=value lines */
void lom_scan(const char *line, lom_config *c);
#endif
