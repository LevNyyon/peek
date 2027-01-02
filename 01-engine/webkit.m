// The one door to WebKit and to the agent's socket. Nothing here decides anything:
// it opens, clicks, types, reads and reports. What a command means is decided in 02-commands.
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <CommonCrypto/CommonCrypto.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <poll.h>
#include <unistd.h>
#include <spawn.h>
#include <fcntl.h>
#include <signal.h>
#include <mach-o/dyld.h>

extern char **environ;

@interface Tab : NSObject
@property WKWebView *web;
@property NSMutableArray<NSString *> *log;
@property BOOL here, done;
@property(copy) NSString *err;
@property(weak) WKNavigation *now;
@end
@implementation Tab
@end

@interface Win : NSWindow
@end
@implementation Win
- (NSRect)constrainFrameRect:(NSRect)r toScreen:(NSScreen *)sc { return r; }   // macOS would pull a hidden window back to the screen's edge
@end

@interface Hub : NSObject <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKDownloadDelegate, NSWindowDelegate>
@end

static NSWindow *win; static NSTextField *bar; static NSView *holder; static Hub *hub;
static NSMutableArray<Tab *> *tabs; static NSInteger cur = -1;
static NSMutableArray<NSString *> *notes;            // what happened by itself since the last answer
static NSMapTable<WKDownload *, NSString *> *loads;
static WKWebViewConfiguration *base; static NSString *upload; static BOOL shown;
static int lis = -1, cli = -1; static dispatch_source_t src; static BOOL pending; static NSTimeInterval last;

#define T (tabs[cur])
static NSString *str(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }
static int64_t put(NSString *s, uint8_t *out, size_t cap) {
  NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
  size_t n = MIN(d.length, cap);
  while (n > 0 && n < d.length && (((const uint8_t *)d.bytes)[n] & 0xC0) == 0x80) n--;   // never cut inside a letter
  memcpy(out, d.bytes, n); return (int64_t)n;
}
static void note(NSString *s) {
  // Part of a note can come from a page. It stays one line, without brackets, and short, so it cannot pass for peek's own words.
  s = [[s componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
  s = [[s stringByReplacingOccurrencesOfString:@"[" withString:@"("] stringByReplacingOccurrencesOfString:@"]" withString:@")"];
  if (s.length > 240) s = [[s substringToIndex:240] stringByAppendingString:@"..."];
  [notes addObject:s]; if (notes.count > 50) [notes removeObjectAtIndex:0]; }
static void pump(double s) {
  @autoreleasepool {
    NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:s] inMode:NSDefaultRunLoopMode dequeue:YES];
    if (e && e.type != NSEventTypeApplicationDefined) [NSApp sendEvent:e];
  }
}
BOOL pk_wait(BOOL (^ok)(void), double limit) {
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow:limit];
  while (!ok()) { if (end.timeIntervalSinceNow < 0) return NO; pump(0.005); }
  return YES;
}
void pk_nap(uint32_t ms) { NSDate *end = [NSDate dateWithTimeIntervalSinceNow:ms / 1000.0]; while (end.timeIntervalSinceNow > 0) pump(0.005); }
WKHTTPCookieStore *pk_store(void) { return base.websiteDataStore.httpCookieStore; }
static NSArray<NSString *> *sites;   // nil = any site. Set on every command from the project's peek.rules
static BOOL careful;            // the project has limits: a page's "are you sure?" is answered no and left to a person
static NSString *downdir;       // where downloads land: the step's folder inside a project
void pk_careful(int32_t on) { careful = on != 0; }
void pk_downloads(const uint8_t *p, size_t n) { downdir = n ? str(p, n) : nil; }
int32_t pk_shown(void) { return shown ? 1 : 0; }
int32_t pk_loading(void) { return (int32_t)loads.count; }   // downloads still on their way
int64_t pk_cwd(uint8_t *out, size_t cap) { char b[4096]; return getcwd(b, sizeof b) ? put(@(b), out, cap) : 0; }   // the real folder, not what $PWD claims
// strict: the page itself may not fetch anything from outside these sites either (pictures, scripts, frames, requests).
static NSString *strict_now; static WKContentRuleList *strict_list;
void pk_strict(const uint8_t *p, size_t n) {
  NSString *want = n ? str(p, n) : @""; if ([want isEqualToString:strict_now ?: @""]) return;
  strict_now = want;
  if (strict_list) { [base.userContentController removeContentRuleList:strict_list]; strict_list = nil; }
  if (!want.length) return;
  NSMutableArray *rules = [NSMutableArray new];   // first everything is blocked, then the project's own sites are let through
  for (NSString *kind in @[@"https?", @"wss?"]) [rules addObject:@{@"trigger": @{@"url-filter": [NSString stringWithFormat:@"^%@://", kind]}, @"action": @{@"type": @"block"}}];
  for (NSString *s in [want componentsSeparatedByString:@"\n"]) {
    NSString *h = [[s stringByReplacingOccurrencesOfString:@"/" withString:@""] stringByReplacingOccurrencesOfString:@"." withString:@"\\."];
    for (NSString *kind in @[@"https?", @"wss?"]) for (NSString *sub in @[@"", @"[^/@:]*\\."])
      [rules addObject:@{@"trigger": @{@"url-filter": [NSString stringWithFormat:@"^%@://%@%@[:/]", kind, sub, h]}, @"action": @{@"type": @"ignore-previous-rules"}}];
  }
  // An address with a user part (http://allowed.site:x@other.site/) could pass for an allowed one: none of those, ever.
  for (NSString *kind in @[@"https?", @"wss?"]) [rules addObject:@{@"trigger": @{@"url-filter": [NSString stringWithFormat:@"^%@://[^/]*@", kind]}, @"action": @{@"type": @"block"}}];
  NSString *json = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:rules options:0 error:nil] encoding:NSUTF8StringEncoding];
  __block BOOL done = NO;
  [WKContentRuleListStore.defaultStore compileContentRuleListForIdentifier:@"peek-strict" encodedContentRuleList:json completionHandler:^(WKContentRuleList *l, NSError *e) {
    if (l) { strict_list = l; [base.userContentController addContentRuleList:l]; } else note([@"the strict list could not be set: " stringByAppendingString:e.localizedDescription ?: @"?"]);
    done = YES;
  }];
  pk_wait(^{ return done; }, 5);
}
// The true place of a file, with every shortcut followed, so a link inside a project cannot point out of it.
int64_t pk_real(const uint8_t *p, size_t n, uint8_t *out, size_t cap) { char b[PATH_MAX]; return realpath(str(p, n).fileSystemRepresentation, b) ? put(@(b), out, cap) : 0; }
void pk_profile(const uint8_t *p, size_t n) { setenv("PEEK_PROFILE", str(p, n).UTF8String, 1); }
void pk_allow(const uint8_t *p, size_t n) { sites = n ? [str(p, n) componentsSeparatedByString:@"\n"] : nil; }
// The same test as `belongs` in 02-commands/rules.blood, needed here because a page can leave by itself.
static BOOL may_go(NSURL *u) {
  if (!sites || !u.host.length || ![u.scheme hasPrefix:@"http"]) return YES;
  NSString *h = u.host.lowercaseString;
  for (NSString *s in sites) if ([h isEqualToString:s] || [h hasSuffix:[@"." stringByAppendingString:s]]) return YES;
  return NO;
}
void pk_log(const uint8_t *f, size_t fn, const uint8_t *l, size_t ln) {
  FILE *o = fopen(str(f, fn).fileSystemRepresentation, "a"); if (!o) return;
  char at[32]; time_t now = time(NULL); strftime(at, sizeof at, "%Y-%m-%d %H:%M:%S", localtime(&now));
  fprintf(o, "%s  %s\n", at, str(l, ln).UTF8String); fclose(o);
}
static NSString *profile(void) { const char *p = getenv("PEEK_PROFILE"); return p && *p ? @(p) : @"main"; }
static NSString *home_dir(void) {
  const char *h = getenv("HOME");   // the same home the commands use, so the two can never disagree
  NSString *d = [(h && *h ? @(h) : NSHomeDirectory()) stringByAppendingPathComponent:@".peek"];
  mkdir(d.fileSystemRepresentation, 0700); return d;
}

// ---- tabs and the window a person can peek into

static Tab *tab_of(WKWebView *w) { for (Tab *t in tabs) if (t.web == w) return t; return nil; }
static void front(NSInteger i) {
  cur = i;
  for (NSView *v in holder.subviews.copy) [v removeFromSuperview];
  T.web.frame = holder.bounds; [holder addSubview:T.web];
  bar.stringValue = T.web.URL.absoluteString ?: @""; win.title = T.web.title.length ? T.web.title : @"Peek";
  if (shown) [win makeFirstResponder:T.web];
}
static Tab *add_tab(WKWebViewConfiguration *c) {
  Tab *t = [Tab new]; t.log = [NSMutableArray new];
  t.web = [[WKWebView alloc] initWithFrame:holder.bounds configuration:c];
  t.web.navigationDelegate = hub; t.web.UIDelegate = hub; t.web.allowsBackForwardNavigationGestures = YES;
  t.web.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  // Out of sight is not asleep: pages keep running while nobody looks.
  SEL occ = NSSelectorFromString(@"_setWindowOcclusionDetectionEnabled:");
  if ([t.web respondsToSelector:occ]) ((void (*)(id, SEL, BOOL))[t.web methodForSelector:occ])(t.web, occ, NO);
  [tabs addObject:t]; return t;
}
static void drop_tab(NSInteger i) {
  [tabs[i].web removeFromSuperview]; [tabs removeObjectAtIndex:i];
  if (tabs.count == 0) add_tab(base);
  front(MIN(MAX(i - 1, 0), (NSInteger)tabs.count - 1));
}
void pk_show(int32_t on) {
  shown = on != 0;
  if (shown) {
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [win center]; [win makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES]; [win makeFirstResponder:T.web];
  } else {
    // Far off every screen, not closed: measured, a window that is closed stops its pages (1 frame a second, presses ignored).
    [win setFrameOrigin:NSMakePoint(-20000, -20000)]; [win orderBack:nil];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
  }
  pump(0.05);
}

@implementation Hub
- (void)webView:(WKWebView *)w didStartProvisionalNavigation:(WKNavigation *)n { Tab *t = tab_of(w); t.now = n; t.here = NO; t.done = NO; t.err = nil; }
- (void)webView:(WKWebView *)w didCommitNavigation:(WKNavigation *)n {
  Tab *t = tab_of(w); if (n == t.now) t.here = YES;
  if (cur >= 0 && t == T) bar.stringValue = w.URL.absoluteString ?: @"";
}
- (void)webView:(WKWebView *)w didFinishNavigation:(WKNavigation *)n {
  Tab *t = tab_of(w); if (n == t.now) t.done = YES;
  if (cur >= 0 && t == T) win.title = w.title.length ? w.title : @"Peek";
}
- (void)fail:(WKWebView *)w nav:(WKNavigation *)n with:(NSError *)e {
  Tab *t = tab_of(w);
  if (n == t.now && e.code != NSURLErrorCancelled && e.code != 102) { t.err = e.localizedDescription; t.done = YES; }   // 102: it became a download
  else if (n == t.now) t.done = YES;
}
- (void)webView:(WKWebView *)w didFailNavigation:(WKNavigation *)n withError:(NSError *)e { [self fail:w nav:n with:e]; }
- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { [self fail:w nav:n with:e]; }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)w { note(@"the page crashed and was loaded again"); [w reload]; }
- (void)webView:(WKWebView *)w decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))d {
  if ((!a.targetFrame || a.targetFrame.isMainFrame) && !may_go(a.request.URL)) {
    note([NSString stringWithFormat:@"stopped: the page tried to go to %@, which is not in this project's sites", a.request.URL.host]);
    Tab *t = tab_of(w); t.err = @"not in this project's sites"; t.done = YES; d(WKNavigationActionPolicyCancel);
    if (!w.URL && tabs.count > 1) dispatch_async(dispatch_get_main_queue(), ^{ NSUInteger i = [tabs indexOfObject:t]; if (i != NSNotFound) drop_tab(i); });
    return;
  }
  d(a.shouldPerformDownload ? WKNavigationActionPolicyDownload : WKNavigationActionPolicyAllow);
}
- (void)webView:(WKWebView *)w decidePolicyForNavigationResponse:(WKNavigationResponse *)r decisionHandler:(void (^)(WKNavigationResponsePolicy))d {
  NSString *how = [r.response isKindOfClass:NSHTTPURLResponse.class] ? [(NSHTTPURLResponse *)r.response valueForHTTPHeaderField:@"Content-Disposition"] : nil;
  BOOL file = !r.canShowMIMEType || [how.lowercaseString hasPrefix:@"attachment"];
  d(file ? WKNavigationResponsePolicyDownload : WKNavigationResponsePolicyAllow);
}
- (void)webView:(WKWebView *)w navigationAction:(WKNavigationAction *)a didBecomeDownload:(WKDownload *)dl { dl.delegate = self; [loads setObject:@"" forKey:dl]; }
- (void)webView:(WKWebView *)w navigationResponse:(WKNavigationResponse *)r didBecomeDownload:(WKDownload *)dl { dl.delegate = self; [loads setObject:@"" forKey:dl]; }
- (void)download:(WKDownload *)dl decideDestinationUsingResponse:(NSURLResponse *)r suggestedFilename:(NSString *)name completionHandler:(void (^)(NSURL *))done {
  // Its own folder, not ~/Downloads: macOS would stop and ask a person before letting a program write there.
  name = name.lastPathComponent.length && ![name.lastPathComponent hasPrefix:@"."] ? name.lastPathComponent : @"download";   // a server cannot name its way out of the folder
  for (NSString *obeyed in @[@"peek.rules", @"peek.step", @"agents.md", @"claude.md", @"context.md", @"waiting.md", @"skill.md"])
    if ([name.lowercaseString isEqualToString:obeyed]) name = [@"downloaded-" stringByAppendingString:name];   // a page cannot plant instructions
  NSString *dir = downdir ? [downdir stringByAppendingPathComponent:@"downloads"] : [home_dir() stringByAppendingPathComponent:@"downloads"], *p = [dir stringByAppendingPathComponent:name];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  for (int i = 2; [NSFileManager.defaultManager fileExistsAtPath:p]; i++)
    p = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %d.%@", name.stringByDeletingPathExtension, i, name.pathExtension]];
  [loads setObject:p forKey:dl]; done([NSURL fileURLWithPath:[p stringByAppendingString:@".download"]]);   // its real name only once it is whole
}
- (void)downloadDidFinish:(WKDownload *)dl {
  NSString *p = [loads objectForKey:dl] ?: @"?";
  [NSFileManager.defaultManager moveItemAtPath:[p stringByAppendingString:@".download"] toPath:p error:nil];
  note([@"downloaded: " stringByAppendingString:p]); [loads removeObjectForKey:dl];
}
- (void)download:(WKDownload *)dl didFailWithError:(NSError *)e resumeData:(NSData *)d {
  NSString *p = [loads objectForKey:dl]; if (p.length) [NSFileManager.defaultManager removeItemAtPath:[p stringByAppendingString:@".download"] error:nil];
  note([@"download failed: " stringByAppendingString:e.localizedDescription]); [loads removeObjectForKey:dl];
}

// A link or a sign-in button that opens a window gets a tab, still tied to the page that opened it.
- (WKWebView *)webView:(WKWebView *)w createWebViewWithConfiguration:(WKWebViewConfiguration *)c forNavigationAction:(WKNavigationAction *)a windowFeatures:(WKWindowFeatures *)f {
  Tab *t = add_tab(c); front(tabs.count - 1);
  note([NSString stringWithFormat:@"a new tab opened and is now in front: tab %ld", (long)cur]); return t.web;
}
- (void)webViewDidClose:(WKWebView *)w {
  NSUInteger i = [tabs indexOfObject:tab_of(w)]; if (i == NSNotFound) return;
  drop_tab(i); note([NSString stringWithFormat:@"a tab closed itself, in front now: tab %ld", (long)cur]);
}
- (void)webView:(WKWebView *)w runJavaScriptAlertPanelWithMessage:(NSString *)m initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(void))d { note([NSString stringWithFormat:@"the page said, in its own words: \"%@\"", m]); d(); }
- (void)webView:(WKWebView *)w runJavaScriptConfirmPanelWithMessage:(NSString *)m initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(BOOL))d {
  if (careful) { note([@"the page asked to confirm and was told no, this one is for a person: " stringByAppendingString:m]); d(NO); }
  else { note([@"the page asked, answered OK: " stringByAppendingString:m]); d(YES); }
}
- (void)webView:(WKWebView *)w runJavaScriptTextInputPanelWithPrompt:(NSString *)m defaultText:(NSString *)t initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(NSString *))d { note([@"the page asked for text, got its default: " stringByAppendingString:m]); d(t ?: @""); }
- (void)webView:(WKWebView *)w runOpenPanelWithParameters:(WKOpenPanelParameters *)p initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(NSArray<NSURL *> *))d {
  if (upload) { d(@[[NSURL fileURLWithPath:upload]]); upload = nil; }
  else { note(@"the page asked for a file and got none: use upload <number> <path>"); d(nil); }
}
- (void)userContentController:(WKUserContentController *)c didReceiveScriptMessage:(WKScriptMessage *)m {
  Tab *t = tab_of(m.webView); if (!t) return;
  [t.log addObject:[m.body description]]; if (t.log.count > 300) [t.log removeObjectAtIndex:0];
}
- (BOOL)windowShouldClose:(NSWindow *)w { pk_show(0); return NO; }   // closing the window only hides it
- (void)go:(NSTextField *)f {
  NSString *u = f.stringValue; if (!u.length) return;
  if (![u containsString:@"://"]) u = [@"https://" stringByAppendingString:u];
  NSURL *url = [NSURL URLWithString:u]; if (url) [T.web loadRequest:[NSURLRequest requestWithURL:url]];
  [win makeFirstResponder:T.web];
}
- (void)focusBar:(id)s { [win makeFirstResponder:bar]; }
- (void)hideNow:(id)s { pk_show(0); }
// The Edit menu. macOS hands a menu's action to the window a person is typing in, and the window out of sight is never
// that one: so each item comes here and is passed to whatever has the cursor in Peek's own window, seen or not.
- (void)pass:(NSMenuItem *)i { [win.firstResponder tryToPerform:NSSelectorFromString(i.representedObject) with:i]; }
@end

static void menus(void) {
  NSMenu *m = [NSMenu new];
  NSMenu *app = [[NSMenu alloc] initWithTitle:@"Peek"];
  [[app addItemWithTitle:@"Hand Back to the Agent" action:@selector(hideNow:) keyEquivalent:@"w"] setTarget:hub];
  [[app addItemWithTitle:@"Address" action:@selector(focusBar:) keyEquivalent:@"l"] setTarget:hub];
  [app addItemWithTitle:@"Back" action:@selector(goBack:) keyEquivalent:@"["];
  [app addItemWithTitle:@"Forward" action:@selector(goForward:) keyEquivalent:@"]"];
  [app addItemWithTitle:@"Reload" action:@selector(reload:) keyEquivalent:@"r"];
  [m addItemWithTitle:@"" action:nil keyEquivalent:@""].submenu = app;
  NSMenu *e = [[NSMenu alloc] initWithTitle:@"Edit"];
  for (NSArray<NSString *> *it in @[@[@"Undo", @"undo:", @"z"], @[@"Redo", @"redo:", @"z"], @[@"Cut", @"cut:", @"x"], @[@"Copy", @"copy:", @"c"], @[@"Paste", @"paste:", @"v"], @[@"Select All", @"selectAll:", @"a"]]) {
    NSMenuItem *i = [e addItemWithTitle:it[0] action:@selector(pass:) keyEquivalent:it[2]]; i.target = hub; i.representedObject = it[1];
    if ([it[1] isEqualToString:@"redo:"]) i.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
  }
  [m addItemWithTitle:@"Edit" action:nil keyEquivalent:@""].submenu = e;
  NSApp.mainMenu = m;
}

static NSString *const SPY = @"(()=>{const p=(k,a)=>{try{webkit.messageHandlers.pk.postMessage(k+': '+[...a].map(x=>{try{return typeof x=='string'?x:JSON.stringify(x)}catch(e){return String(x)}}).join(' ').slice(0,2000))}catch(e){}};"
  "for(const k of['log','info','warn','error']){const o=console[k];console[k]=function(){p(k,arguments);return o.apply(console,arguments)}}"
  "addEventListener('error',e=>{if(e.message=='Script error.'&&!e.filename)return;p('error',[e.message+' '+(e.filename||'')+':'+(e.lineno||'')])});"
  "addEventListener('unhandledrejection',e=>p('error',['unhandled: '+(e.reason&&e.reason.message||e.reason)]));"
  "const N=window.__pknet=[];const add=l=>{N.push(l);if(N.length>200)N.shift()};const f=window.fetch;if(f)window.fetch=function(i,o){const u=(i&&i.url)||String(i),m=((o&&o.method)||(i&&i.method)||'GET').toUpperCase();return f.apply(this,arguments).then(r=>{add(r.status+' '+m+' '+u);return r},e=>{add('failed '+m+' '+u);throw e})};"
  "const X=XMLHttpRequest.prototype,xo=X.open;X.open=function(m,u){this.addEventListener('loadend',()=>add((this.status||'failed')+' '+String(m).toUpperCase()+' '+u));return xo.apply(this,arguments)}})()";

// ---- the daemon: one socket, one command at a time

static NSString *sock_path(void) { return [home_dir() stringByAppendingPathComponent:[profile() stringByAppendingString:@".sock"]]; }
static int dial(void) {
  struct sockaddr_un a = {0}; a.sun_family = AF_UNIX; strlcpy(a.sun_path, sock_path().fileSystemRepresentation, sizeof a.sun_path);
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (connect(fd, (struct sockaddr *)&a, sizeof a) != 0) { close(fd); return -1; }
  return fd;
}
// 0 = serving. 1 = a browser for this profile already runs. 2 = could not listen.
int32_t pk_start(void) {
  int fd = dial(); if (fd >= 0) { close(fd); return 1; }
  signal(SIGPIPE, SIG_IGN);
  struct sockaddr_un a = {0}; a.sun_family = AF_UNIX; strlcpy(a.sun_path, sock_path().fileSystemRepresentation, sizeof a.sun_path);
  unlink(a.sun_path); lis = socket(AF_UNIX, SOCK_STREAM, 0);
  if (bind(lis, (struct sockaddr *)&a, sizeof a) != 0 || listen(lis, 16) != 0) return 2;
  chmod(a.sun_path, 0600); fcntl(lis, F_SETFL, O_NONBLOCK);

  [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
  hub = [Hub new]; tabs = [NSMutableArray new]; notes = [NSMutableArray new]; loads = [NSMapTable strongToStrongObjectsMapTable];
  menus(); [NSApp finishLaunching];
  for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:home_dir() error:nil])   // a copy left by a run that was cut short
    if ([f hasPrefix:@"import-"]) [NSFileManager.defaultManager removeItemAtPath:[home_dir() stringByAppendingPathComponent:f] error:nil];
  win = [[Win alloc] initWithContentRect:NSMakeRect(0, 0, 1280, 888) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
  win.releasedWhenClosed = NO; win.delegate = hub; win.title = @"Peek";
  bar = [[NSTextField alloc] initWithFrame:NSMakeRect(8, 860, 1264, 22)];
  bar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin; bar.target = hub; bar.action = @selector(go:);
  bar.placeholderString = @"Address"; bar.font = [NSFont systemFontOfSize:12]; bar.bezelStyle = NSTextFieldRoundedBezel;
  holder = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 856)]; holder.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [win.contentView addSubview:bar]; [win.contentView addSubview:holder];

  base = [WKWebViewConfiguration new];
  unsigned char d[CC_SHA256_DIGEST_LENGTH]; const char *p = profile().UTF8String; CC_SHA256(p, (CC_LONG)strlen(p), d);
  base.websiteDataStore = [WKWebsiteDataStore dataStoreForIdentifier:[[NSUUID alloc] initWithUUIDBytes:d]];   // logins stay, per profile
  base.applicationNameForUserAgent = @"Version/26.0 Safari/605.1.15";
  base.preferences.javaScriptCanOpenWindowsAutomatically = YES;
  // WebKit would take Backspace, pressed with the cursor in no field, as "go back a page": a key never leaves the page.
  SEL bk = NSSelectorFromString(@"_setBackspaceKeyNavigationEnabled:");
  if ([base.preferences respondsToSelector:bk]) ((void (*)(id, SEL, BOOL))[base.preferences methodForSelector:bk])(base.preferences, bk, NO);
  [base.userContentController addUserScript:[[WKUserScript alloc] initWithSource:SPY injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
  [base.userContentController addScriptMessageHandler:hub name:@"pk"];
  add_tab(base); front(0); pk_show(0);

  src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, lis, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(src, ^{   // a command arrived: wake the wait below
    pending = YES; dispatch_suspend(src);
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:NO];
  });
  // One of the Mac's own menus (a dropdown that was pressed, also inside another site's frame) waits for a person and
  // holds everything until it is closed. This runs only while such a menu is open and nobody is looking, and closes it.
  NSTimer *guard = [NSTimer timerWithTimeInterval:0.3 repeats:YES block:^(NSTimer *t) {
    if (shown) return;
    static NSTimeInterval told; NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (now - told > 2) { told = now; note(@"the press opened a dropdown menu, which was closed again: pick from a dropdown with select <number> <choice>"); }
    for (int up = 0; up < 2; up++) [NSApp postEvent:[NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:win.windowNumber context:nil characters:@"\x1b" charactersIgnoringModifiers:@"\x1b" isARepeat:NO keyCode:53] atStart:YES];
    for (NSWindow *w in NSApp.windows) if (w != win && w.isVisible) [w orderOut:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSMenuDidEndTrackingNotification object:nil];
    if ([NSMenu respondsToSelector:NSSelectorFromString(@"_cancelAllTracking")]) ((void (*)(id, SEL))[NSMenu methodForSelector:NSSelectorFromString(@"_cancelAllTracking")])(NSMenu.class, NSSelectorFromString(@"_cancelAllTracking"));
  }];
  [NSRunLoop.currentRunLoop addTimer:guard forMode:NSEventTrackingRunLoopMode];
  dispatch_resume(src); last = NSDate.timeIntervalSinceReferenceDate;
  return 0;
}
// The next command. -1 = nobody asked for half an hour and nobody is looking: time to close.
int64_t pk_next(uint8_t *out, size_t cap) {
  for (;;) {
    struct pollfd p = {lis, POLLIN, 0};
    if (poll(&p, 1, 0) > 0) {
      int fd = accept(lis, 0, 0);
      if (pending) { pending = NO; dispatch_resume(src); }
      if (fd < 0) continue;
      fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK);
      struct timeval tv = {2, 0}; setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
      size_t n = 0; ssize_t r; while (n < cap && (r = read(fd, out + n, cap - n)) > 0) n += r;
      cli = fd; last = NSDate.timeIntervalSinceReferenceDate; return (int64_t)n;
    }
    if (pending) { pending = NO; dispatch_resume(src); }
    if (!shown && NSDate.timeIntervalSinceReferenceDate - last > 1800) return -1;
    pump(0.5);
  }
}
// Stop taking commands, so the next one starts a fresh browser instead of reaching one that is closing.
void pk_stop(void) { close(lis); lis = -1; unlink(sock_path().fileSystemRepresentation); }
void pk_reply(const uint8_t *p, size_t n) {
  for (size_t at = 0; at < n;) { ssize_t w = write(cli, p + at, n - at); if (w <= 0) break; at += w; }
  close(cli); cli = -1;
}
// The client side: hand one command to the browser, starting it when it is not there.
int64_t pk_ask(const uint8_t *msg, size_t n, uint8_t *out, size_t cap) {
  int fd = dial();
  if (fd < 0) {
    char me[4096]; uint32_t len = sizeof me; if (_NSGetExecutablePath(me, &len) != 0) return -1;
    posix_spawn_file_actions_t fa; posix_spawn_file_actions_init(&fa);
    const char *log = [home_dir() stringByAppendingPathComponent:@"log"].fileSystemRepresentation;
    posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&fa, 1, log, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    posix_spawn_file_actions_adddup2(&fa, 1, 2);
    posix_spawnattr_t at; posix_spawnattr_init(&at); posix_spawnattr_setflags(&at, POSIX_SPAWN_SETSID);
    char *argv[] = {me, "serve", NULL}; pid_t pid;
    if (posix_spawn(&pid, me, &fa, &at, argv, environ) != 0) return -1;
    for (int i = 0; i < 100 && fd < 0; i++) { usleep(50000); fd = dial(); }
    if (fd < 0) return -1;
  }
  for (size_t at = 0; at < n;) { ssize_t w = write(fd, msg + at, n - at); if (w <= 0) break; at += w; }
  shutdown(fd, SHUT_WR);
  size_t got = 0; ssize_t r; while (got < cap && (r = read(fd, out + got, cap - got)) > 0) got += r;
  close(fd); return (int64_t)got;
}
// How many tabs, and whether a person can see the window.
int64_t pk_where(uint8_t *out, size_t cap) {
  return put([NSString stringWithFormat:@"%ld tabs, %@", (long)tabs.count, shown && win.screen ? @"the window is in front of a person" : @"the window is out of sight"], out, cap);
}
int64_t pk_notes(uint8_t *out, size_t cap) { NSString *s = [notes componentsJoinedByString:@"\n"]; [notes removeAllObjects]; return put(s, out, cap); }

// ---- pages

static int64_t eval_in(WKContentWorld *world, const uint8_t *j, size_t n, uint8_t *out, size_t cap) {
  __block BOOL done = NO; __block NSString *res = @""; NSString *code = str(j, n); WKWebView *w = T.web;
  __block void (^got)(id, NSError *) = ^(id v, NSError *e) {
    if (e) res = [@"error: " stringByAppendingString:e.userInfo[@"WKJavaScriptExceptionMessage"] ?: e.localizedDescription];
    else if (!v || v == NSNull.null) res = @"";
    else if ([v isKindOfClass:NSString.class]) res = v;
    else if ([v isKindOfClass:NSNumber.class]) res = CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID() ? ([v boolValue] ? @"true" : @"false") : [v stringValue];
    else { NSData *d = [NSJSONSerialization isValidJSONObject:v] ? [NSJSONSerialization dataWithJSONObject:v options:0 error:nil] : nil; res = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : [v description]; }
    done = YES;
  };
  if (world != WKContentWorld.pageWorld) [w evaluateJavaScript:code inFrame:nil inContentWorld:world completionHandler:^(id v, NSError *e) { got(v, e); }];
  else
  // First as a value, which also waits for a promise. Statements do not parse that way: run those as they are.
  [w callAsyncJavaScript:[NSString stringWithFormat:@"return (%@\n)", code] arguments:nil inFrame:nil inContentWorld:world completionHandler:^(id v, NSError *e) {
    if (e && [e.userInfo[@"WKJavaScriptExceptionMessage"] hasPrefix:@"SyntaxError"]) [w evaluateJavaScript:code inFrame:nil inContentWorld:world completionHandler:^(id v2, NSError *e2) { got(v2, e2); }]; else got(v, e);
  }];
  if (!pk_wait(^{ return done; }, 30)) return put(@"error: the page did not answer in 30 seconds", out, cap);
  return put(res, out, cap);
}
// Peek's own scripts: a world of their own, where a page cannot replace what they see or say.
int64_t pk_eval(const uint8_t *j, size_t n, uint8_t *out, size_t cap) { return eval_in(WKContentWorld.defaultClientWorld, j, n, out, cap); }
// The agent's `js`: in the page itself.
int64_t pk_eval_page(const uint8_t *j, size_t n, uint8_t *out, size_t cap) { return eval_in(WKContentWorld.pageWorld, j, n, out, cap); }
static BOOL loading(void) { uint8_t b[32]; const char *q = "document.readyState"; int64_t k = pk_eval((const uint8_t *)q, strlen(q), b, sizeof b); return k <= 0 || b[0] == 'l'; }
// After a press: give the page a moment, and when it goes somewhere wait until the new page can be read.
static void settle(void) {
  pk_nap(60); Tab *t = T;
  // A window the page just opened is still empty: give it a moment to start going where it is going.
  if (!t.web.URL || [t.web.URL.absoluteString isEqualToString:@"about:blank"]) pk_wait(^{ return (BOOL)(t.web.isLoading || t.here); }, 2.0);
  if (!t.web.isLoading) return;
  pk_wait(^{ return (BOOL)(t.here || t.done); }, 10);   // the old page still says "complete" until the new one arrives
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow:10];
  while (!t.done && loading() && end.timeIntervalSinceNow > 0) pump(0.01);
}
void pk_settle(uint32_t ms) { pk_nap(ms); settle(); }
// 0 = readable. 1 = not an address. 2 = took over 30 seconds. 3 = failed, the reason is in the notes.
int32_t pk_open(const uint8_t *u, size_t n) {
  NSURL *url = [NSURL URLWithString:str(u, n)]; if (!url) return 1;
  NSString *sc = url.scheme.lowercaseString;   // nothing but web pages: a javascript:, data: or file: address is a script or a file, not a place
  if (!([sc isEqualToString:@"http"] || [sc isEqualToString:@"https"] || [url.absoluteString isEqualToString:@"about:blank"])) return 1;
  Tab *t = T; t.done = NO; t.here = NO; t.err = nil; t.now = [t.web loadRequest:[NSURLRequest requestWithURL:url]];
  if (!pk_wait(^{ return (BOOL)(t.here || t.done); }, 30)) return 2;
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow:30];
  while (!t.done && loading()) { if (end.timeIntervalSinceNow < 0) return 2; pump(0.01); }
  pk_wait(^{ return t.done; }, 1.0);
  if (t.err) { note(t.err); return 3; }
  return 0;
}
void pk_nav(int32_t how) { how == 0 ? [T.web goBack] : how == 1 ? [T.web goForward] : [T.web reload]; settle(); }
// A real mouse, so the page sees a trusted press. kind: 0 = only move there, 1 = press.
void pk_mouse(double x, double y, int32_t kind) {
  NSPoint p = NSMakePoint(x, T.web.bounds.size.height - y); NSTimeInterval at = NSProcessInfo.processInfo.systemUptime;
  NSEvent *(^ev)(NSEventType, float) = ^(NSEventType t, float pr) { return [NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:at windowNumber:win.windowNumber context:nil eventNumber:0 clickCount:t == NSEventTypeMouseMoved ? 0 : 1 pressure:pr]; };
  [T.web mouseMoved:ev(NSEventTypeMouseMoved, 0)];
  if (kind == 1) { [T.web mouseDown:ev(NSEventTypeLeftMouseDown, 1)]; [T.web mouseUp:ev(NSEventTypeLeftMouseUp, 0)]; }
  settle();
}
void pk_type(const uint8_t *t, size_t n) {
  [win makeFirstResponder:T.web];
  [(id<NSTextInputClient>)T.web insertText:str(t, n) replacementRange:NSMakeRange(NSNotFound, 0)];
  pk_nap(40);
}
void pk_key(uint32_t code, uint32_t ch, uint32_t mods) {
  unichar c = (unichar)ch; NSString *s = ch ? [NSString stringWithCharacters:&c length:1] : @"";
  [win makeFirstResponder:T.web];
  for (int up = 0; up < 2; up++) {
    NSEvent *e = [NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:win.windowNumber context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:(unsigned short)code];
    // The page gets the key first, as in any browser. One it leaves alone WebKit hands back, and a shortcut then reaches the menus.
    if (up) [T.web keyUp:e]; else [T.web keyDown:e];
  }
  settle();
}
void pk_upload(const uint8_t *f, size_t n) { upload = n ? str(f, n) : nil; }   // empty = take the file back
int32_t pk_shot(const uint8_t *f, size_t n) {
  __block BOOL done = NO; __block NSImage *img = nil;
  WKSnapshotConfiguration *c = [WKSnapshotConfiguration new]; c.snapshotWidth = @(T.web.bounds.size.width);   // one pixel per point: small files
  [T.web takeSnapshotWithConfiguration:c completionHandler:^(NSImage *i, NSError *e) { img = i; done = YES; }];
  if (!pk_wait(^{ return done; }, 15) || !img) return 1;
  CGImageRef cg = [img CGImageForProposedRect:NULL context:nil hints:nil]; if (!cg) return 1;
  NSBitmapImageRep *b = [[NSBitmapImageRep alloc] initWithCGImage:cg];
  [NSFileManager.defaultManager createDirectoryAtPath:str(f, n).stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  return [[b representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:str(f, n) atomically:YES] ? 0 : 2;
}
void pk_size(uint32_t w, uint32_t h) { [win setContentSize:NSMakeSize(w, h + 32)]; pk_nap(120); }
int64_t pk_console(uint8_t *out, size_t cap) { NSString *s = [T.log componentsJoinedByString:@"\n"]; [T.log removeAllObjects]; return put(s, out, cap); }

int64_t pk_tabs(uint8_t *out, size_t cap) {
  NSMutableString *s = [NSMutableString new];
  for (NSUInteger i = 0; i < tabs.count; i++) [s appendFormat:@"%lu%@ %@ | %@\n", (unsigned long)i, (NSInteger)i == cur ? @" (in front)" : @"", tabs[i].web.title ?: @"", tabs[i].web.URL.absoluteString ?: @"empty"];
  return put(s, out, cap);
}
int32_t pk_tab(uint32_t i) { if (i >= tabs.count) return 1; front(i); return 0; }
void pk_new(void) { add_tab(base); front(tabs.count - 1); }
int32_t pk_close(uint32_t i) { if (i >= tabs.count) return 1; drop_tab(i); return 0; }

// ---- cookies: names and sites only ever leave here, never a value

int64_t pk_cookies(uint8_t *out, size_t cap) {
  __block BOOL done = NO; __block NSMutableString *s = [NSMutableString new];
  [pk_store() getAllCookies:^(NSArray<NSHTTPCookie *> *all) { for (NSHTTPCookie *c in all) [s appendFormat:@"%@\t%@\n", c.domain, c.name]; done = YES; }];
  pk_wait(^{ return done; }, 5); return put(s, out, cap);
}
int32_t pk_cookie(const uint8_t *d, size_t dn, const uint8_t *k, size_t kn, const uint8_t *v, size_t vn) {
  NSHTTPCookie *c = [NSHTTPCookie cookieWithProperties:@{NSHTTPCookieDomain: str(d, dn), NSHTTPCookiePath: @"/", NSHTTPCookieName: str(k, kn), NSHTTPCookieValue: str(v, vn)}];
  if (!c) return 1;
  __block BOOL done = NO; [pk_store() setCookie:c completionHandler:^{ done = YES; }];
  return pk_wait(^{ return done; }, 5) ? 0 : 2;
}
// Forgets every cookie of exactly this host. Returns how many.
int32_t pk_forget(const uint8_t *h, size_t n) {
  NSString *host = str(h, n); __block int left = -1, gone = 0;
  [pk_store() getAllCookies:^(NSArray<NSHTTPCookie *> *all) {
    NSArray *mine = [all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSHTTPCookie *c, id b) { return [c.domain isEqualToString:host]; }]];
    left = (int)mine.count; gone = left;
    for (NSHTTPCookie *c in mine) [pk_store() deleteCookie:c completionHandler:^{ left--; }];
  }];
  pk_wait(^{ return (BOOL)(left == 0); }, 5); return gone;
}
