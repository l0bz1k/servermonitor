// Configure Lights-Out Management: the "Configure Local Machine" window of Apple's Server Monitor.
// Runs on the Xserve itself, OS X 10.9 and later. Older systems run the original. Manual reference counting.
#import <Cocoa/Cocoa.h>
#import <Security/Security.h>
#include <termios.h>
#include "lom.h"

#pragma mark Command line

static int usage(void) {
    fprintf(stderr,
        "Configures the Lights-Out Management of the Xserve this command runs on.\n\n"
        "  lomsetup show\n"
        "  sudo lomsetup set --ip ADDRESS --mask MASK [--router ADDRESS] --user NAME [--channel 1|2] [--port 1|2]\n"
        "  sudo lomsetup port 1|2\n"
        "  sudo lomsetup restore-defaults --yes\n\n"
        "\"set\" asks for the LOM password, or reads it from standard input.\n"
        "--channel is for models with two LOM channels (before Early 2009), --port for the Early 2009 model.\n");
    return 64;
}
static int readPassword(char *out, size_t n) {
    struct termios old, t;
    int tty = isatty(0) && !tcgetattr(0, &old);
    if (tty) { fprintf(stderr, "LOM password: "); t = old; t.c_lflag &= ~(tcflag_t)ECHO; tcsetattr(0, TCSAFLUSH, &t); }
    char *r = fgets(out, (int)n, stdin);
    if (tty) { tcsetattr(0, TCSAFLUSH, &old); fprintf(stderr, "\n"); }
    if (!r) return 0;
    out[strcspn(out, "\r\n")] = 0;
    return 1;
}
/// Messages go to standard output because the window reads them through a pipe. The last line is OK or "ERROR: …".
static int finish(int e) {
    char b[200];
    if (!e) { printf("OK\n"); fflush(stdout); return 0; }
    printf("ERROR: %s (%s).\n", lom_error(e, b, sizeof b), lom_step);
    fflush(stdout);
    return 1;
}
static int commandLine(int argc, const char **argv) {
    const char *cmd = argv[1], *ip = NULL, *mask = NULL, *router = "0.0.0.0", *user = NULL;
    int channel = 1, port = 0, yes = 0, i, e;
    if (!strcmp(cmd, "port") && argc == 3) { port = atoi(argv[2]); argc = 2; }
    for (i = 2; i < argc; i++) {
        const char *k = argv[i];
        if (!strcmp(k, "--yes")) { yes = 1; continue; }
        if (++i == argc) return usage();
        if (!strcmp(k, "--ip")) ip = argv[i];
        else if (!strcmp(k, "--mask")) mask = argv[i];
        else if (!strcmp(k, "--router")) router = argv[i];
        else if (!strcmp(k, "--user")) user = argv[i];
        else if (!strcmp(k, "--channel")) channel = atoi(argv[i]);
        else if (!strcmp(k, "--port")) port = atoi(argv[i]);
        else return usage();
    }
    lom *l; lom_config c;
    if (!strcmp(cmd, "show")) {
        if ((e = lom_open(&l))) return finish(e);
        e = lom_read(l, &c);
        lom_close(l);
        if (!e) lom_print(&c, stdout);
        return finish(e);
    }
    if (geteuid() == 0) setuid(0);
    if (!strcmp(cmd, "set")) {
        uint8_t a[4], m[4], r[4];
        char pass[64];
        if (!ip || !mask || !user || channel < 1 || channel > 2 || port < 0 || port > 2) return usage();
        if (!lom_parse_ip(ip, a) || !lom_parse_ip(mask, m) || !lom_parse_ip(router, r)) { printf("ERROR: An address consists of four numbers from 0 to 255 with dots between them.\n"); return 1; }
        if (!readPassword(pass, sizeof pass)) return usage();
        const char *bad = lom_check(a, m, r, user, pass);
        if (bad) { printf("ERROR: %s\n", bad); return 1; }
        if ((e = lom_open(&l))) return finish(e);
        e = lom_apply(l, channel - 1, a, m, r, user, pass);
        memset(pass, 0, sizeof pass);
        if (!e && port) e = lom_set_port(l, port);
        lom_close(l);
        return finish(e);
    }
    if (!strcmp(cmd, "port") && (port == 1 || port == 2)) {
        if ((e = lom_open(&l))) return finish(e);
        e = lom_set_port(l, port);
        lom_close(l);
        return finish(e);
    }
    if (!strcmp(cmd, "restore-defaults")) {
        if (!yes) { fprintf(stderr, "This removes all LOM accounts, turns off its network access and erases the event log. Add --yes to go on.\n"); return 64; }
        if ((e = lom_open(&l))) return finish(e);
        e = lom_restore_defaults(l);
        lom_close(l);
        return finish(e);
    }
    return usage();
}

#pragma mark Window

static NSTextField *label(NSView *v, NSString *s, NSRect r, CGFloat size, NSTextAlignment a) {
    NSTextField *f = [[[NSTextField alloc] initWithFrame:r] autorelease];
    [f setStringValue:s]; [f setEditable:NO]; [f setSelectable:NO]; [f setBezeled:NO]; [f setDrawsBackground:NO];
    [f setFont:[NSFont systemFontOfSize:size]]; [f setAlignment:a];
    [v addSubview:f];
    return f;
}
static id field(NSView *v, Class c, NSRect r) {
    NSTextField *f = [[[c alloc] initWithFrame:r] autorelease];
    [f setFont:[NSFont systemFontOfSize:13]];
    [[f cell] setScrollable:YES]; [[f cell] setWraps:NO];
    [v addSubview:f];
    return f;
}
static NSButton *button(NSView *v, NSString *t, NSRect r, id target, SEL a) {
    NSButton *b = [[[NSButton alloc] initWithFrame:r] autorelease];
    [b setTitle:t]; [b setBezelStyle:NSRoundedBezelStyle]; [b setFont:[NSFont systemFontOfSize:13]];
    [b setTarget:target]; [b setAction:a];
    [v addSubview:b];
    return b;
}
static NSString *dotted(const uint8_t *a) { return [NSString stringWithFormat:@"%d.%d.%d.%d", a[0], a[1], a[2], a[3]]; }

typedef struct { NSTextField *ip, *mask, *router, *mac; } Fields;

@interface Setup : NSObject {
@public
    NSWindow *window;
    NSString *snapshot;
    BOOL mock;
@private
    NSTabView *tabs;
    Fields net[2];
    NSTextField *user, *pass, *verify, *portLabel, *note;
    NSPopUpButton *port;
    NSButton *apply, *cancel, *restore;
    NSProgressIndicator *progress;
    lom_config config;
    AuthorizationRef authorization;
    BOOL busy, valid;
}
@end

@implementation Setup

- (void)build {
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(204, 476, 578, 321) styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask
                                           backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Configure Lights-Out Management"];
    [window setReleasedWhenClosed:NO];
    [window setDelegate:(id)self];
    NSView *v = [window contentView];

    tabs = [[[NSTabView alloc] initWithFrame:NSMakeRect(13, 142, 276, 171)] autorelease];
    [v addSubview:tabs];
    for (int i = 0; i < 2; i++) {
        NSTabViewItem *t = [[[NSTabViewItem alloc] initWithIdentifier:[NSString stringWithFormat:@"%d", i + 1]] autorelease];
        [t setLabel:[NSString stringWithFormat:@"Network %d", i + 1]];
        NSView *p = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 256, 125)] autorelease];
        label(p, @"IP Address:", NSMakeRect(0, 105, 111, 17), 13, NSRightTextAlignment);
        label(p, @"Subnet Mask:", NSMakeRect(0, 73, 111, 17), 13, NSRightTextAlignment);
        label(p, @"Router:", NSMakeRect(0, 41, 111, 17), 13, NSRightTextAlignment);
        label(p, @"Ethernet ID:", NSMakeRect(0, 10, 111, 14), 11, NSRightTextAlignment);
        net[i].ip = field(p, [NSTextField class], NSMakeRect(116, 103, 126, 22));
        net[i].mask = field(p, [NSTextField class], NSMakeRect(116, 71, 126, 22));
        net[i].router = field(p, [NSTextField class], NSMakeRect(116, 39, 126, 22));
        net[i].mac = label(p, @"00:00:00:00:00:00", NSMakeRect(116, 10, 124, 14), 11, NSLeftTextAlignment);
        [net[i].mac setSelectable:YES];
        [net[i].ip setDelegate:(id)self];
        [net[i].ip setNextKeyView:net[i].mask]; [net[i].mask setNextKeyView:net[i].router];
        [t setView:p];
        [tabs addTabViewItem:t];
    }
    NSBox *box = [[[NSBox alloc] initWithFrame:NSMakeRect(287, 148, 274, 151)] autorelease];
    [box setTitlePosition:NSNoTitle];
    [v addSubview:box];
    NSView *b = v;      // The original places the account fields inside the box at an offset of (288, 149).
    label(b, @"User Name:", NSMakeRect(311, 260, 104, 17), 13, NSRightTextAlignment);
    label(b, @"Password:", NSMakeRect(323, 228, 92, 17), 13, NSRightTextAlignment);
    label(b, @"Verify Password:", NSMakeRect(301, 196, 114, 17), 13, NSRightTextAlignment);
    user = field(b, [NSTextField class], NSMakeRect(420, 258, 124, 22));
    pass = field(b, [NSSecureTextField class], NSMakeRect(420, 226, 124, 22));
    verify = field(b, [NSSecureTextField class], NSMakeRect(420, 194, 124, 22));
    [user setNextKeyView:pass]; [pass setNextKeyView:verify]; [verify setNextKeyView:net[0].ip];

    portLabel = label(v, @"LOM uses Ethernet:", NSMakeRect(22, 118, 137, 17), 13, NSRightTextAlignment);
    port = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(162, 113, 100, 26) pullsDown:NO] autorelease];
    [port addItemWithTitle:@"Port 1"]; [port addItemWithTitle:@"Port 2"];
    [v addSubview:port];
    note = label(v, @"", NSMakeRect(20, 52, 536, 51), 13, NSLeftTextAlignment);
    [[note cell] setWraps:YES];
    progress = [[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(256, 18, 130, 20)] autorelease];
    [progress setIndeterminate:YES]; [progress setDisplayedWhenStopped:NO]; [progress setUsesThreadedAnimation:YES];
    [v addSubview:progress];
    restore = button(v, @"Restore LOM Factory Defaults", NSMakeRect(14, 12, 227, 32), self, @selector(restoreDefaults:));
    cancel = button(v, @"Cancel", NSMakeRect(400, 12, 82, 32), self, @selector(cancel:));
    [cancel setKeyEquivalent:@"\033"];
    apply = button(v, @"Apply", NSMakeRect(482, 12, 82, 32), self, @selector(apply:));
    [apply setKeyEquivalent:@"\r"];
    [self show];
}

- (void)enable {
    BOOL on = valid && !busy;
    for (int i = 0; i < 2; i++) { [net[i].ip setEnabled:on]; [net[i].mask setEnabled:on]; [net[i].router setEnabled:on]; }
    [user setEnabled:on]; [pass setEnabled:on]; [verify setEnabled:on]; [port setEnabled:on];
    [apply setEnabled:on]; [restore setEnabled:on]; [cancel setEnabled:!busy];
    if (busy) [progress startAnimation:nil]; else [progress stopAnimation:nil];
}

/// Fills the window from the LOM. The password cannot be read back.
- (void)show {
    BOOL single = config.channels < 2;
    if (single && [tabs numberOfTabViewItems] == 2) { [tabs removeTabViewItem:[tabs tabViewItemAtIndex:1]]; [[tabs tabViewItemAtIndex:0] setLabel:@"Network"]; }
    for (int i = 0; i < config.channels; i++) {
        lom_channel *x = &config.channel[i];
        [net[i].ip setStringValue:dotted(x->ip)]; [net[i].mask setStringValue:dotted(x->mask)]; [net[i].router setStringValue:dotted(x->router)];
        [net[i].mac setStringValue:[NSString stringWithFormat:@"%02x:%02x:%02x:%02x:%02x:%02x", x->mac[0], x->mac[1], x->mac[2], x->mac[3], x->mac[4], x->mac[5]]];
    }
    [portLabel setHidden:config.port == 0]; [port setHidden:config.port == 0];
    if (config.port) [port selectItemAtIndex:config.port == 2 ? 1 : 0];
    [user setStringValue:[NSString stringWithCString:config.user encoding:NSASCIIStringEncoding] ?: @""];
    [pass setStringValue:@""]; [verify setStringValue:@""];
    NSString *s = @"To configure Lights-Out Management on your local machine please provide a static IP address, subnet mask, user name and password.";
    if (valid && config.channel[0].source == 2) s = [s stringByAppendingString:@" The LOM now gets its address from a DHCP server; Apply makes it static."];
    [note setStringValue:s];
    [self enable];
}

/// "192.168.1.5/24" also fills the subnet mask, as in the original.
- (BOOL)control:(NSControl *)c textShouldEndEditing:(NSText *)t {
    NSArray *p = [[t string] componentsSeparatedByString:@"/"];
    int bits = [p count] == 2 ? [[p objectAtIndex:1] intValue] : 0;
    if (bits > 0 && bits < 31) {
        uint32_t m = 0xFFFFFFFFu << (32 - bits);
        uint8_t b[4] = {m >> 24, m >> 16, m >> 8, m};
        for (int i = 0; i < 2; i++) if (c == (id)net[i].ip) [net[i].mask setStringValue:dotted(b)];
        [t setString:[p objectAtIndex:0]];
    }
    return YES;
}

- (void)alert:(NSString *)title text:(NSString *)text {
    NSAlert *a = [[[NSAlert alloc] init] autorelease];
    [a setMessageText:title]; [a setInformativeText:text];
    [a beginSheetModalForWindow:window modalDelegate:nil didEndSelector:NULL contextInfo:NULL];
}

#pragma mark Privileged copy of this program

- (int)authorize {
    if (authorization || geteuid() == 0) return 0;
    OSStatus s = AuthorizationCreate(NULL, kAuthorizationEmptyEnvironment, kAuthorizationFlagDefaults, &authorization);
    if (s) return (int)s;
    AuthorizationItem item = {kAuthorizationRightExecute, 0, NULL, 0};
    AuthorizationRights rights = {1, &item};
    s = AuthorizationCopyRights(authorization, &rights, kAuthorizationEmptyEnvironment,
                                kAuthorizationFlagDefaults | kAuthorizationFlagInteractionAllowed | kAuthorizationFlagPreAuthorize | kAuthorizationFlagExtendRights, NULL);
    if (s) { AuthorizationFree(authorization, kAuthorizationFlagDefaults); authorization = NULL; }
    return (int)s;
}
/// Runs `lomsetup args` as root and returns its output. The password goes through the pipe, never through the arguments.
- (NSString *)run:(NSArray *)args input:(NSString *)input {
    if (mock) { [NSThread sleepForTimeInterval:1]; return @"OK\n"; }
    NSUInteger n = [args count];
    char *argv[32]; FILE *f = NULL;
    if (n > 30) return nil;
    for (NSUInteger i = 0; i < n; i++) argv[i] = (char *)[[args objectAtIndex:i] UTF8String];
    argv[n] = NULL;
    const char *path = [[[NSBundle mainBundle] executablePath] fileSystemRepresentation];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    OSStatus s = AuthorizationExecuteWithPrivileges(authorization, path, kAuthorizationFlagDefaults, argv, &f);
#pragma clang diagnostic pop
    if (s || !f) return [NSString stringWithFormat:@"ERROR: The configuration tool could not be started (%d).", (int)s];
    if (input) { fprintf(f, "%s\n", [input UTF8String]); fflush(f); }
    NSMutableString *out = [NSMutableString string];
    char line[300];
    while (fgets(line, sizeof line, f)) [out appendString:[NSString stringWithUTF8String:line] ?: @""];
    fclose(f);
    return out;
}
static NSString *problem(NSString *out) {
    NSArray *lines = [[out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] componentsSeparatedByString:@"\n"];
    NSString *s = [lines lastObject];
    if ([s isEqualToString:@"OK"]) return nil;
    return [s hasPrefix:@"ERROR: "] ? [s substringFromIndex:7] : @"The configuration tool stopped unexpectedly.";
}

#pragma mark Reading

- (void)load {
    char b[200];
    lom *l;
    int e;
    if (mock) {
        const char *t = "product=4\nfirmware=1.19\nchannels=1\nports=2\nport=2\nuser=lomadmin\nuserEnabled=1\nchannel1.number=2\nchannel1.source=1\nchannel1.remote=1\n"
                        "channel1.ip=10.0.0.42\nchannel1.mask=255.255.255.0\nchannel1.router=10.0.0.1\nchannel1.mac=00:24:36:00:00:01";
        [self parse:[NSString stringWithUTF8String:t]];
    } else {
        if (!(e = lom_open(&l))) { e = lom_read(l, &config); lom_close(l); }
        if (e == LOM_NOT_PRIVILEGED) {          // Some systems let only an administrator talk to the driver.
            if ([self authorize]) { valid = NO; [self show]; return; }
            NSString *out = [self run:[NSArray arrayWithObject:@"show"] input:nil], *p = problem(out);
            if (p) { [self show]; return [self alert:@"The LOM settings could not be read." text:p]; }
            [self parse:out];
        } else if (e) {
            [self show];
            return [self alert:@"The LOM settings could not be read." text:[NSString stringWithFormat:@"%s (%s).", lom_error(e, b, sizeof b), lom_step]];
        }
    }
    valid = YES;
    [self show];
}
- (void)parse:(NSString *)out {
    memset(&config, 0, sizeof config);
    for (NSString *s in [out componentsSeparatedByString:@"\n"]) lom_scan([s UTF8String], &config);
}

#pragma mark Writing

- (IBAction)apply:(id)sender {
    [window makeFirstResponder:nil];
    if (![[pass stringValue] isEqualToString:[verify stringValue]]) return [self alert:@"Passwords do not match." text:@"Both password fields must match."];
    NSString *name = [user stringValue], *word = [pass stringValue];
    NSMutableArray *jobs = [NSMutableArray array];
    for (int i = 0; i < config.channels; i++) {
        NSString *s[3] = {[net[i].ip stringValue], [net[i].mask stringValue], [net[i].router stringValue]};
        uint8_t a[3][4];
        for (int k = 0; k < 3; k++) {
            s[k] = [[s[k] componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] componentsJoinedByString:@""];
            if (![s[k] length] && k == 2) s[k] = @"0.0.0.0";
            if (!lom_parse_ip([s[k] UTF8String], a[k])) return [self alert:@"This is not a usable address." text:@"Enter four numbers from 0 to 255 with dots between them."];
        }
        // A model with two channels may use only one of them.
        if (config.channels == 2 && !(a[0][0] | a[0][1] | a[0][2] | a[0][3])) continue;
        const char *bad = lom_check(a[0], a[1], a[2], [name UTF8String], [word UTF8String]);
        if (bad) return [self alert:@"The settings cannot be used." text:[NSString stringWithUTF8String:bad]];
        [jobs addObject:[NSArray arrayWithObjects:@"set", @"--channel", [NSString stringWithFormat:@"%d", i + 1], @"--ip", s[0], @"--mask", s[1], @"--router", s[2], @"--user", name, nil]];
    }
    if (![jobs count]) return [self alert:@"This is not a usable address." text:@"Enter an IP address for at least one network."];
    if (config.port && [port indexOfSelectedItem] + 1 != config.port)
        [jobs addObject:[NSArray arrayWithObjects:@"port", [NSString stringWithFormat:@"%d", (int)[port indexOfSelectedItem] + 1], nil]];
    [self start:jobs password:word failure:@"The LOM was not set up"];
}
- (IBAction)restoreDefaults:(id)sender {
    NSAlert *a = [[[NSAlert alloc] init] autorelease];
    [a setAlertStyle:NSCriticalAlertStyle];
    [a setMessageText:@"Restore LOM Factory Defaults"];
    [a setInformativeText:@"This erases the accounts, the network access, the mail settings and the event log of the LOM. Afterwards it can only be set up again on this Xserve."];
    [a addButtonWithTitle:@"Cancel"]; [a addButtonWithTitle:@"Restore"];
    [a beginSheetModalForWindow:window modalDelegate:self didEndSelector:@selector(restoreEnded:code:context:) contextInfo:NULL];
}
- (void)restoreEnded:(NSAlert *)a code:(NSInteger)code context:(void *)x {
    [[a window] orderOut:nil];
    if (code == NSAlertSecondButtonReturn) [self start:[NSArray arrayWithObject:[NSArray arrayWithObjects:@"restore-defaults", @"--yes", nil]] password:nil failure:@"The LOM was not reset"];
}
- (void)start:(NSArray *)jobs password:(NSString *)word failure:(NSString *)title {
    if (!mock) {
        int s = [self authorize];
        if (s == errAuthorizationCanceled) return;
        if (s) return [self alert:title text:[NSString stringWithFormat:@"Administrator privileges were not granted (%d).", s]];
    }
    busy = YES;
    [self enable];
    [self performSelectorInBackground:@selector(work:) withObject:[NSDictionary dictionaryWithObjectsAndKeys:jobs, @"jobs", title, @"title", word, @"word", nil]];
}
- (void)work:(NSDictionary *)d {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *p = nil;
    for (NSArray *job in [d objectForKey:@"jobs"]) if ((p = problem([self run:job input:[[job objectAtIndex:0] isEqual:@"set"] ? [d objectForKey:@"word"] : nil]))) break;
    [self performSelectorOnMainThread:@selector(done:) withObject:[NSArray arrayWithObjects:[d objectForKey:@"title"], p, nil] waitUntilDone:NO];
    [pool drain];
}
- (void)done:(NSArray *)r {
    busy = NO;
    [self load];
    if ([r count] == 2) [self alert:[r objectAtIndex:0] text:[r objectAtIndex:1]];
    else [note setStringValue:@"Done. The LOM confirmed the new settings."];
}

- (IBAction)cancel:(id)sender { [window close]; }
- (BOOL)windowShouldClose:(id)w { return !busy; }
- (void)windowWillClose:(NSNotification *)n { [NSApp terminate:nil]; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)a { return busy ? NSTerminateCancel : NSTerminateNow; }

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    [self build];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self load];
    if (snapshot) [self performSelector:@selector(capture) withObject:nil afterDelay:1];
}
- (void)capture {
    NSView *v = [[window contentView] superview];
    NSBitmapImageRep *b = [v bitmapImageRepForCachingDisplayInRect:[v bounds]];
    [v cacheDisplayInRect:[v bounds] toBitmapImageRep:b];
    [[b representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]] writeToFile:snapshot atomically:YES];
    [NSApp terminate:nil];
}
@end

static NSMenu *menuBar(void) {
    NSMenu *bar = [[[NSMenu alloc] init] autorelease];
    NSMenu *app = [[[NSMenu alloc] init] autorelease], *edit = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [app addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [[bar addItemWithTitle:@"" action:NULL keyEquivalent:@""] setSubmenu:app];
    [[bar addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:edit];
    return bar;
}

int main(int argc, const char **argv) {
    // Finder on older systems passes -psn_…; "-" options belong to AppKit.
    if (argc > 1 && argv[1][0] != '-') return commandLine(argc, argv);
    if (argc > 1 && (!strcmp(argv[1], "-h") || !strcmp(argv[1], "--help"))) return usage();
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    Setup *s = [[Setup alloc] init];
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--mock")) s->mock = YES;
        if (!strcmp(argv[i], "--snapshot") && i + 1 < argc) s->snapshot = [[NSString alloc] initWithUTF8String:argv[i + 1]];
    }
    [NSApplication sharedApplication];
    [NSApp setMainMenu:menuBar()];
    [NSApp setDelegate:(id)s];
    [NSApp run];
    [pool drain];
    return 0;
}
