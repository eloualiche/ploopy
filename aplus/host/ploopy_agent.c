/* ploopy-agent: switch macOS desktops (Spaces) the way a trackpad swipe does,
 * with no keyboard shortcut involved, and host the LED/status helper.
 *
 *   ploopy-agent left|right     switch one desktop (test)
 *   ploopy-agent check          print permission + current Space id
 *   ploopy-agent run CMD...     run CMD (rex_leds.py); every line it prints
 *                               to stdout as "SPACE left|right" switches a
 *                               desktop. launchd runs this mode.
 *
 * Posting synthetic events needs Accessibility permission for THIS binary
 * (System Settings > Privacy & Security > Accessibility). Because the agent
 * is the process launchd starts, the permission sticks to it, not to
 * Python or uv.
 *
 * How: macOS 27 reads Dock swipes from an IOHIDEvent attached to the CGEvent
 * (older field-based fakes are ignored). Approach and field meanings from
 * Mac Mouse Fix (TouchSimulator.m); constants from Apple's IOHIDEventTypes.h.
 *
 * Build: clang -O2 -o ploopy-agent ploopy_agent.c \
 *          -framework CoreGraphics -framework IOKit -framework CoreFoundation \
 *          -framework ApplicationServices
 */

#include <ApplicationServices/ApplicationServices.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <math.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

/* ---- private IOKit HID event API (exported by IOKit, no public header) ---- */
typedef struct __IOHIDEvent *IOHIDEventRef;
typedef uint32_t             IOHIDEventField;
extern IOHIDEventRef IOHIDEventCreate(CFAllocatorRef, uint32_t type, uint64_t timestamp, uint32_t options);
extern void          IOHIDEventSetIntegerValue(IOHIDEventRef, IOHIDEventField, CFIndex);
extern void          IOHIDEventSetFloatValue(IOHIDEventRef, IOHIDEventField, double);
extern void          IOHIDEventAppendEvent(IOHIDEventRef parent, IOHIDEventRef child, uint32_t options);

/* Constants from IOHIDEventTypes.h */
enum {
    kTypeDockSwipe          = 23,
    kTypeVelocity           = 9,
    kFieldDockSwipeMotion   = (23 << 16) | 1,
    kFieldDockSwipeProgress = (23 << 16) | 2,
    kFieldDockSwipeFlavor   = (23 << 16) | 5,
    kFieldVelocityX         = (9 << 16) | 0,
    kFieldVelocityY         = (9 << 16) | 1,
    kFieldVelocityZ         = (9 << 16) | 2,
    kFlavorDockPrimary      = 3,
    kMotionHorizontal       = 1,
    kPhaseShift             = 24,
    kPhaseBegan             = 1,
    kPhaseChanged           = 2,
    kPhaseEnded             = 4,
};

typedef void (*CGEventSetHIDEventFn)(CGEventRef, IOHIDEventRef);
typedef int (*CGSMainConnectionIDFn)(void);
typedef uint64_t (*CGSGetActiveSpaceFn)(int);

static CGEventSetHIDEventFn set_hid_event;

/* Fallback when SkyLight's setter isn't exported: store the IOHIDEvent where
 * the CGEvent keeps it (offsets from Mac Mouse Fix, CGEventHIDEventBridge.m).
 * The CGEvent releases it on CFRelease, hence the retain. */
static void poke_hid_event(CGEventRef e, IOHIDEventRef ev) {
    CFRetain(ev);
    uint8_t *record = *(uint8_t **)((uint8_t *)e + 0x18);
    *(IOHIDEventRef *)(record + 0xd0) = ev;
}

static void *sym(const char *name) {
    static void *cg, *sl;
    if (!cg) cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW);
    if (!sl) sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
    void *p = cg ? dlsym(cg, name) : NULL;
    if (!p && sl) p = dlsym(sl, name);
    return p;
}

static uint64_t active_space(void) {
    CGSMainConnectionIDFn conn = (CGSMainConnectionIDFn)sym("CGSMainConnectionID");
    CGSGetActiveSpaceFn   act  = (CGSGetActiveSpaceFn)sym("CGSGetActiveSpace");
    return (conn && act) ? act(conn()) : 0;
}

static void post_dock_swipe(double progress, uint32_t phase, double velocity) {
    IOHIDEventRef ev = IOHIDEventCreate(kCFAllocatorDefault, kTypeDockSwipe, 0, phase << kPhaseShift);
    IOHIDEventSetIntegerValue(ev, kFieldDockSwipeMotion, kMotionHorizontal);
    IOHIDEventSetIntegerValue(ev, kFieldDockSwipeFlavor, kFlavorDockPrimary);
    IOHIDEventSetFloatValue(ev, kFieldDockSwipeProgress, progress);
    if (phase == kPhaseEnded) {
        IOHIDEventRef vel = IOHIDEventCreate(kCFAllocatorDefault, kTypeVelocity, 0, 0);
        IOHIDEventSetFloatValue(vel, kFieldVelocityX, velocity);
        IOHIDEventSetFloatValue(vel, kFieldVelocityY, velocity);
        IOHIDEventSetFloatValue(vel, kFieldVelocityZ, 0.0);
        IOHIDEventAppendEvent(ev, vel, 0);
        CFRelease(vel);
    }
    CGEventRef e = CGEventCreate(NULL);
    CGEventSetType(e, 30);
    set_hid_event(e, ev);
    CGEventPost(kCGSessionEventTap, e);
    CFRelease(e);
    CFRelease(ev);
}

/* One full swipe. dir = -1 / +1; SWIPE_SIGN maps it to left/right. */
#ifndef SWIPE_SIGN
#define SWIPE_SIGN 1.0
#endif
static void switch_space(int dir) {
    double d = dir * SWIPE_SIGN * 0.25, progress = 0;
    post_dock_swipe(0, kPhaseBegan, 0);
    for (int i = 0; i < 4; i++) {
        usleep(8000);
        progress += d;
        post_dock_swipe(progress, kPhaseChanged, 0);
    }
    usleep(8000);
    post_dock_swipe(progress, kPhaseEnded, d * 100);
}

/* Prefer InstantSpaceSwitcher's CLI (no animation, instant). It posts its own
 * events, so it runs as our child and uses our Accessibility permission.
 * Without it, fall back to the animated Dock swipe above. */
#define ISS_CLI "/Applications/InstantSpaceSwitcher.app/Contents/MacOS/ISSCli"

static void go(int dir) {
    if (access(ISS_CLI, X_OK) == 0) {
        char *args[] = {ISS_CLI, dir < 0 ? "left" : "right", NULL};
        pid_t pid;
        if (posix_spawn(&pid, ISS_CLI, NULL, NULL, args, environ) == 0) {
            return; /* reaped in handle_line */
        }
    }
    switch_space(dir);
}

/* "SCROLLEV dy dx phase momentum": one continuous (trackpad-style) pixel
 * scroll event. All smoothing, curves and momentum are decided by the helper;
 * this only posts, so tuning never requires rebuilding (and re-permitting)
 * this binary. phase: 0 none, 1 began, 2 changed, 4 ended, 128 may-begin.
 * momentum: 0 none, 1 begin, 2 continue, 3 end. dy > 0 scrolls up. */
static void post_scroll(const char *args) {
    double dy = 0, dx = 0;
    int phase = 0, momentum = 0;
    if (sscanf(args, "%lf %lf %d %d", &dy, &dx, &phase, &momentum) != 4) return;
    CGEventRef e = CGEventCreateScrollWheelEvent2(NULL, kCGScrollEventUnitPixel, 2,
                                                  (int32_t)lround(dy), (int32_t)lround(dx), 0);
    if (!e) return;
    CGEventSetIntegerValueField(e, kCGScrollWheelEventIsContinuous, 1);
    CGEventSetDoubleValueField(e, kCGScrollWheelEventPointDeltaAxis1, dy);
    CGEventSetDoubleValueField(e, kCGScrollWheelEventPointDeltaAxis2, dx);
    CGEventSetDoubleValueField(e, kCGScrollWheelEventFixedPtDeltaAxis1, dy);
    CGEventSetDoubleValueField(e, kCGScrollWheelEventFixedPtDeltaAxis2, dx);
    CGEventSetIntegerValueField(e, kCGScrollWheelEventScrollPhase, phase);
    CGEventSetIntegerValueField(e, kCGScrollWheelEventMomentumPhase, momentum);
    CGEventPost(kCGSessionEventTap, e);
    CFRelease(e);
}

static int handle_line(const char *line) {
    if (strncmp(line, "SCROLLEV ", 9) == 0) { post_scroll(line + 9); return 1; }
    while (waitpid(-1, NULL, WNOHANG) > 0) {} /* reap finished ISSCli runs */
    if (strncmp(line, "SPACE left", 10) == 0) { go(-1); return 1; }
    if (strncmp(line, "SPACE right", 11) == 0) { go(+1); return 1; }
    return 0;
}

static int run_child(char **argv) {
    int fds[2];
    if (pipe(fds) != 0) { perror("pipe"); return 1; }
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, fds[1], STDOUT_FILENO);
    posix_spawn_file_actions_addclose(&fa, fds[0]);
    pid_t pid;
    if (posix_spawnp(&pid, argv[0], &fa, NULL, argv, environ) != 0) { perror("spawn"); return 1; }
    close(fds[1]);
    FILE *in = fdopen(fds[0], "r");
    char line[512];
    while (fgets(line, sizeof line, in)) {
        if (!handle_line(line)) { fputs(line, stderr); fflush(stderr); }
    }
    int status = 0;
    waitpid(pid, &status, 0);
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}

int main(int argc, char **argv) {
    set_hid_event = (CGEventSetHIDEventFn)sym("SLEventSetIOHIDEvent");
    if (!set_hid_event) set_hid_event = (CGEventSetHIDEventFn)sym("CGEventSetIOHIDEvent");
    if (!set_hid_event) set_hid_event = poke_hid_event;

    if (argc >= 3 && strcmp(argv[1], "run") == 0) {
        if (!CGPreflightPostEventAccess()) {
            fprintf(stderr, "ploopy-agent: no Accessibility permission yet; asking (desktop switching disabled until granted)\n");
            /* Shows the standard "would like to control this computer" dialog
               whose button opens the right Settings list with us pre-added. */
            const void *k[] = {kAXTrustedCheckOptionPrompt};
            const void *v[] = {kCFBooleanTrue};
            CFDictionaryRef opts = CFDictionaryCreate(NULL, k, v, 1, &kCFTypeDictionaryKeyCallBacks,
                                                      &kCFTypeDictionaryValueCallBacks);
            AXIsProcessTrustedWithOptions(opts);
            CFRelease(opts);
            CGRequestPostEventAccess();
        }
        /* Tell the helper it may use native posting (smooth scrolling) only
           when we can actually post; otherwise the A+ keeps plain wheel notches. */
        if (CGPreflightPostEventAccess()) setenv("PLOOPY_AGENT", "1", 1);
        return run_child(argv + 2);
    }
    if (argc == 2 && strcmp(argv[1], "check") == 0) {
        printf("post-event access: %s\nactive space: %llu\n", CGPreflightPostEventAccess() ? "yes" : "no",
               (unsigned long long)active_space());
        return 0;
    }
    if (argc == 2 && (strcmp(argv[1], "left") == 0 || strcmp(argv[1], "right") == 0)) {
        uint64_t before = active_space();
        switch_space(strcmp(argv[1], "left") == 0 ? -1 : +1);
        usleep(900000);
        printf("space %llu -> %llu\n", (unsigned long long)before, (unsigned long long)active_space());
        return 0;
    }
    fprintf(stderr, "usage: %s left|right|check|run CMD...\n", argv[0]);
    return 64;
}
