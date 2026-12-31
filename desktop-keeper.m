// Desktop Keeper: remembers which desktop every app window is on and puts it back after a restart.
//   desktop-keeper run                         background mode (started at login)
//   desktop-keeper list                        show open windows and their desktops
//   desktop-keeper move <windowID> <desktop#>  move one window
//   desktop-keeper open-browser <bundleID> <profile folder> [extra args]   (testing)
// Testing only: DK_BROWSER_DIR, DK_BROWSER_ARGS, DK_STATE=<file>  DK_ONLY=<bundle id prefix>  DK_FORCE=1  DK_INTERVAL=<seconds>
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <sys/sysctl.h>
#import <fcntl.h>
#import <bsm/audit.h>
#import <bsm/audit_session.h>

extern int SLSMainConnectionID(void);
extern CFArrayRef SLSCopySpacesForWindows(int, int, CFArrayRef);
extern CFArrayRef SLSCopyManagedDisplaySpaces(int);

static const double kGoneGrace = 60;      // apps closed this recently still count as open (shutdown closes them one by one)
static const double kRestoreLimit = 120;  // stop placing windows after this long

static NSString *env(NSString *k) { return NSProcessInfo.processInfo.environment[k]; }
static void say(NSString *f, ...) {
  va_list a; va_start(a, f); NSString *s = [[NSString alloc] initWithFormat:f arguments:a]; va_end(a);
  NSDateFormatter *d = [NSDateFormatter new]; d.dateFormat = @"yyyy-MM-dd HH:mm:ss";
  printf("%s %s\n", [d stringFromDate:NSDate.date].UTF8String, s.UTF8String); fflush(stdout);
}

#pragma mark Desktops and windows

// Ordinary desktops only (full-screen apps have their own type), in Mission Control order.
static NSArray<NSDictionary *> *desktops(void) {
  NSMutableArray *r = [NSMutableArray new];
  for (NSDictionary *d in (NSArray *)CFBridgingRelease(SLSCopyManagedDisplaySpaces(SLSMainConnectionID())))
    for (NSDictionary *s in d[@"Spaces"])
      if ([s[@"type"] intValue] == 0) [r addObject:@{@"id": s[@"ManagedSpaceID"], @"uuid": s[@"uuid"] ?: @""}];
  return r;
}
static NSArray<NSNumber *> *spacesOf(NSNumber *w) {
  return CFBridgingRelease(SLSCopySpacesForWindows(SLSMainConnectionID(), 7, (__bridge CFArrayRef)@[w])) ?: @[];
}
static NSNumber *resolve(NSDictionary *saved, NSArray *ds) {
  if ([saved[@"uuid"] length]) for (NSDictionary *d in ds) if ([d[@"uuid"] isEqual:saved[@"uuid"]]) return d[@"id"];
  NSUInteger i = [saved[@"desktop"] unsignedIntegerValue];
  return (i >= 1 && i <= ds.count) ? ds[i - 1][@"id"] : nil;
}
static BOOL moveWindow(NSNumber *w, NSNumber *space) {
  if ([spacesOf(w) isEqual:@[space]]) return YES;
  Class k = objc_getClass("SLSBridgedMoveWindowsToManagedSpaceOperation");
  SEL i = NSSelectorFromString(@"initWithWindows:spaceID:"), p = NSSelectorFromString(@"performWithWMBridgeDelegate");
  if (![k instancesRespondToSelector:i] || ![k instancesRespondToSelector:p]) return NO;
  id op = ((id (*)(id, SEL, id, uint64_t))[k instanceMethodForSelector:i])([k alloc], i, @[w], space.unsignedLongLongValue);
  ((void (*)(id, SEL))[op methodForSelector:p])(op, p);
  for (int t = 0; t < 10; t++) { usleep(100000); if ([spacesOf(w) isEqual:@[space]]) return YES; }
  return NO;
}
// pid -> its normal windows that sit on exactly one ordinary desktop, oldest first.
static NSDictionary<NSNumber *, NSArray *> *windowsByPid(NSArray *ds) {
  NSMutableDictionary *r = [NSMutableDictionary new];
  NSArray *ids = [ds valueForKey:@"id"];
  for (NSDictionary *w in (NSArray *)CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListExcludeDesktopElements, 0))) {
    NSDictionary *b = w[@"kCGWindowBounds"];
    if ([w[@"kCGWindowLayer"] intValue] != 0 || [w[@"kCGWindowAlpha"] doubleValue] <= 0) continue;
    if ([b[@"Width"] intValue] < 120 || [b[@"Height"] intValue] < 120) continue;
    NSArray *s = spacesOf(w[@"kCGWindowNumber"]);
    if (s.count != 1) continue;
    NSUInteger i = [ids indexOfObject:s[0]];
    if (i == NSNotFound) continue;
    NSNumber *pid = w[@"kCGWindowOwnerPID"];
    if (!r[pid]) r[pid] = [NSMutableArray new];
    [r[pid] addObject:@{@"win": w[@"kCGWindowNumber"], @"desktop": @(i + 1), @"uuid": ds[i][@"uuid"],
                        @"frame": @[b[@"X"], b[@"Y"], b[@"Width"], b[@"Height"]]}];
  }
  for (NSNumber *p in r) [r[p] sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"win" ascending:YES]]];
  return r;
}
static BOOL wanted(NSRunningApplication *a) {
  if (a.activationPolicy != NSApplicationActivationPolicyRegular || a.terminated || !a.bundleIdentifier || !a.bundleURL) return NO;
  if ([a.bundleIdentifier isEqual:@"com.apple.finder"]) return NO;
  return !env(@"DK_ONLY") || [a.bundleIdentifier hasPrefix:env(@"DK_ONLY")];
}
// bundle id -> {path, windows}
static NSDictionary *snapshot(void) {
  NSArray *ds = desktops(); NSDictionary *w = windowsByPid(ds); NSMutableDictionary *r = [NSMutableDictionary new];
  for (NSRunningApplication *a in NSWorkspace.sharedWorkspace.runningApplications) {
    NSArray *mine = w[@(a.processIdentifier)];
    if (!mine.count || !wanted(a)) continue;
    NSArray *old = r[a.bundleIdentifier][@"windows"] ?: @[];
    r[a.bundleIdentifier] = @{@"path": a.bundleURL.path, @"windows": [old arrayByAddingObjectsFromArray:mine]};
  }
  return r;
}

#pragma mark Saved state

static NSString *statePath(void) {
  return env(@"DK_STATE") ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Desktop Keeper/state.json"];
}
static NSString *sessionID(void) {
  char b[64] = ""; size_t n = sizeof b; sysctlbyname("kern.bootsessionuuid", b, &n, NULL, 0);
  auditinfo_addr_t ai = {0}; getaudit_addr(&ai, sizeof ai);
  return [NSString stringWithFormat:@"%s/%d", b, ai.ai_asid];
}
static NSDictionary *loadState(void) {
  NSData *d = [NSData dataWithContentsOfFile:statePath()];
  id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
  return [j isKindOfClass:NSDictionary.class] ? j : nil;
}
// Written to a temp file, forced to disk, then swapped in, so a power cut cannot leave half a file.
static void saveState(NSDictionary *s) {
  NSString *p = statePath(), *t = [p stringByAppendingString:@".tmp"];
  [NSFileManager.defaultManager createDirectoryAtPath:p.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  NSData *d = [NSJSONSerialization dataWithJSONObject:s options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
  int fd = open(t.fileSystemRepresentation, O_CREAT | O_WRONLY | O_TRUNC, 0600);
  if (fd < 0) { say(@"cannot write %@", t); return; }
  BOOL ok = write(fd, d.bytes, d.length) == (ssize_t)d.length;
  if (fcntl(fd, F_FULLFSYNC) < 0) fsync(fd);
  close(fd);
  if (ok) rename(t.fileSystemRepresentation, p.fileSystemRepresentation);
}

#pragma mark Reopening apps

static void launch(NSString *path, NSArray *args, BOOL newInstance) {
  NSWorkspaceOpenConfiguration *c = [NSWorkspaceOpenConfiguration configuration];
  c.activates = NO; c.addsToRecentItems = NO; c.createsNewApplicationInstance = newInstance; if (args) c.arguments = args;
  [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:path] configuration:c completionHandler:^(NSRunningApplication *a, NSError *e) {
    if (e) say(@"could not open %@: %@", path.lastPathComponent, e.localizedDescription);
  }];
}
static NSString *browserFolder(NSString *bid) {
  if (env(@"DK_BROWSER_DIR")) return env(@"DK_BROWSER_DIR");
  NSString *s = @{@"com.brave.browser": @"BraveSoftware/Brave-Browser", @"com.google.chrome": @"Google/Chrome",
                  @"com.microsoft.edgemac": @"Microsoft Edge", @"com.vivaldi.vivaldi": @"Vivaldi"}[bid.lowercaseString];
  return s ? [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"] stringByAppendingPathComponent:s] : nil;
}
// Chromium browsers do not restore their windows after a power cut unless the "Crashed" mark is cleared,
// and show a profile picker instead of windows when there are several profiles. The browser must be closed here.
static void launchBrowser(NSString *path, NSString *dir, NSArray *extra) {
  NSData *ls = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"Local State"]];
  NSDictionary *j = ls ? [NSJSONSerialization JSONObjectWithData:ls options:0 error:nil] : nil;
  NSArray *profiles = j[@"profile"][@"last_active_profiles"];
  if (!profiles.count) profiles = @[@"Default"];
  double delay = 0;
  for (NSString *name in profiles) {
    NSString *p = [[dir stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"Preferences"];
    NSString *s = [NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil];
    NSString *n = [s stringByReplacingOccurrencesOfString:@"\"exit_type\":\"Crashed\"" withString:@"\"exit_type\":\"Normal\""];
    if (s && ![s isEqual:n]) {
      NSDictionary *at = [NSFileManager.defaultManager attributesOfItemAtPath:p error:nil];
      if ([n writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil])
        [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions: at[NSFilePosixPermissions] ?: @0600} ofItemAtPath:p error:nil];
    }
    NSArray *args = [@[@"--restore-last-session", [@"--profile-directory=" stringByAppendingString:name]] arrayByAddingObjectsFromArray:extra ?: @[]];
    dispatch_after(dispatch_time(0, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ launch(path, args, YES); });
    delay += 4;
  }
}

#pragma mark Background mode

@interface Keeper : NSObject
@property NSDictionary *apps; @property NSMutableDictionary *gone; @property NSDictionary *lastSaved;
@property NSDictionary *restoring; @property NSMutableDictionary *firstSeen, *placed; @property NSMutableSet *settled;
@property NSDate *restoreStart, *frozenUntil;
@end
@implementation Keeper
- (void)start {
  NSDictionary *s = loadState();
  self.gone = [NSMutableDictionary new];
  [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceWillPowerOffNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    say(@"shutting down, keeping the saved layout"); self.frozenUntil = [NSDate dateWithTimeIntervalSinceNow:180];
  }];
  if (s && (![s[@"session"] isEqual:sessionID()] || env(@"DK_FORCE"))) [self beginRestore:s];
  else say(@"watching windows");
  [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) { if (self.restoring) [self restoreTick]; }];
  double iv = env(@"DK_INTERVAL").doubleValue ?: 5;
  [NSTimer scheduledTimerWithTimeInterval:iv repeats:YES block:^(NSTimer *t) { if (!self.restoring) [self watchTick]; }];
}
- (void)watchTick {
  if (self.frozenUntil && self.frozenUntil.timeIntervalSinceNow > 0) return;
  NSDictionary *now = snapshot(); double t = NSDate.date.timeIntervalSince1970;
  for (NSString *b in self.apps) if (!now[b]) self.gone[b] = @{@"at": @(t), @"app": self.apps[b]};
  for (NSString *b in self.gone.allKeys) if (now[b] || t - [self.gone[b][@"at"] doubleValue] > kGoneGrace) [self.gone removeObjectForKey:b];
  self.apps = now;
  NSDictionary *s = @{@"session": sessionID(), @"apps": now, @"gone": [self.gone copy]};
  if (![s isEqual:self.lastSaved]) { saveState(s); self.lastSaved = s; }
}
- (void)beginRestore:(NSDictionary *)s {
  NSMutableDictionary *want = [NSMutableDictionary new];
  for (NSString *b in s[@"gone"]) want[b] = s[@"gone"][b][@"app"];
  [want addEntriesFromDictionary:s[@"apps"] ?: @{}];
  self.restoring = want; self.restoreStart = NSDate.date;
  self.firstSeen = [NSMutableDictionary new]; self.placed = [NSMutableDictionary new]; self.settled = [NSMutableSet new];
  say(@"restoring %lu app(s)", want.count);
  double delay = 0;
  for (NSString *b in want) {
    NSString *path = want[b][@"path"];
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) { say(@"%@ is no longer installed", path.lastPathComponent); [self.settled addObject:b]; continue; }
    dispatch_after(dispatch_time(0, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      if ([NSRunningApplication runningApplicationsWithBundleIdentifier:b].count) return;
      say(@"opening %@", path.lastPathComponent);
      NSString *dir = browserFolder(b);
      if (dir) launchBrowser(path, dir, [env(@"DK_BROWSER_ARGS") componentsSeparatedByString:@" "]); else launch(path, nil, NO);
    });
    delay += 0.7;
  }
}
- (void)restoreTick {
  NSArray *ds = desktops(); NSDictionary *now = snapshot(); double age = -self.restoreStart.timeIntervalSinceNow;
  for (NSString *b in self.restoring) {
    if ([self.settled containsObject:b] || !now[b]) continue;
    NSArray *saved = self.restoring[b][@"windows"], *live = now[b][@"windows"];
    if (!self.firstSeen[b]) self.firstSeen[b] = @(age);
    double seen = age - [self.firstSeen[b] doubleValue];
    NSMutableSet *done = self.placed[b] ?: (self.placed[b] = [NSMutableSet new]);
    NSSet *targets = [NSSet setWithArray:[saved valueForKey:@"desktop"]];
    if (targets.count == 1) {  // everything was on one desktop: send each window there once
      NSNumber *sp = resolve(saved[0], ds);
      if (sp) for (NSDictionary *w in live) if (![done containsObject:w[@"win"]]) {
        BOOL ok = moveWindow(w[@"win"], sp); [done addObject:w[@"win"]];
        say(@"%@ -> desktop %@%@", [self.restoring[b][@"path"] lastPathComponent], saved[0][@"desktop"], ok ? @"" : @" FAILED");
      }
      NSMutableSet *alive = [NSMutableSet setWithArray:[live valueForKey:@"win"]]; [alive intersectSet:done];
      if (!sp || (alive.count >= saved.count && seen > 8)) [self.settled addObject:b];
      continue;
    }
    // Spread over several desktops: wait for all windows, and leave them if the app placed them itself.
    if ((live.count < saved.count || seen < 5) && seen < 25) continue;
    NSCountedSet *a = [NSCountedSet setWithArray:[saved valueForKey:@"desktop"]], *c = [NSCountedSet setWithArray:[live valueForKey:@"desktop"]];
    if ([a isEqual:c]) say(@"%@ put its own windows back", [self.restoring[b][@"path"] lastPathComponent]);
    else [self matchSaved:saved live:live app:b desktops:ds];
    [self.settled addObject:b];
  }
  if (self.settled.count >= self.restoring.count || age > kRestoreLimit) {
    say(@"restore finished, %lu of %lu app(s) in place", self.settled.count, self.restoring.count);
    self.restoring = nil; [self watchTick];
  }
}
// Closest position and size wins; between equal windows, one already on the right desktop stays, then oldest to oldest.
- (void)matchSaved:(NSArray *)saved live:(NSArray *)live app:(NSString *)b desktops:(NSArray *)ds {
  NSMutableArray *pairs = [NSMutableArray new];
  for (NSUInteger i = 0; i < saved.count; i++) for (NSUInteger k = 0; k < live.count; k++) {
    double d = 0; for (int q = 0; q < 4; q++) d += fabs([saved[i][@"frame"][q] doubleValue] - [live[k][@"frame"][q] doubleValue]);
    if (![saved[i][@"desktop"] isEqual:live[k][@"desktop"]]) d += 5;
    [pairs addObject:@[@(d + 0.01 * labs((long)i - (long)k)), @(i), @(k)]];
  }
  [pairs sortUsingComparator:^(NSArray *x, NSArray *y) { return [x[0] compare:y[0]]; }];
  NSMutableSet *us = [NSMutableSet new], *ul = [NSMutableSet new];
  for (NSArray *p in pairs) {
    if ([us containsObject:p[1]] || [ul containsObject:p[2]]) continue;
    [us addObject:p[1]]; [ul addObject:p[2]];
    NSDictionary *sv = saved[[p[1] intValue]]; NSNumber *sp = resolve(sv, ds);
    BOOL ok = sp && moveWindow(live[[p[2] intValue]][@"win"], sp);
    say(@"%@ window -> desktop %@%@", [self.restoring[b][@"path"] lastPathComponent], sv[@"desktop"], ok ? @"" : @" FAILED");
  }
}
@end

int main(int argc, char **argv) { @autoreleasepool {
  NSString *cmd = argc > 1 ? @(argv[1]) : @"";
  if ([cmd isEqual:@"list"]) {
    NSDictionary *s = snapshot();
    for (NSString *b in [s.allKeys sortedArrayUsingSelector:@selector(compare:)]) for (NSDictionary *w in s[b][@"windows"])
      printf("desktop %d  %-24s window %d\n", [w[@"desktop"] intValue], [[s[b][@"path"] lastPathComponent] UTF8String], [w[@"win"] intValue]);
    return 0;
  }
  if ([cmd isEqual:@"move"] && argc == 4) {
    NSNumber *sp = resolve(@{@"desktop": @(atoi(argv[3]))}, desktops());
    BOOL ok = sp && moveWindow(@(atoi(argv[2])), sp); puts(ok ? "moved" : "failed"); return !ok;
  }
  [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
  if ([cmd isEqual:@"open-browser"] && argc >= 4) {
    NSMutableArray *x = [NSMutableArray new]; for (int i = 4; i < argc; i++) [x addObject:@(argv[i])];
    launchBrowser([NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@(argv[2])].path, @(argv[3]), x);
    dispatch_after(dispatch_time(0, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ exit(0); });
    [NSApp run];
  }
  if (![cmd isEqual:@"run"]) { puts("usage: desktop-keeper run | list | move <windowID> <desktop#>"); return 2; }
  Keeper *k = [Keeper new]; [k start]; [NSApp run]; (void)k;
} return 0; }
