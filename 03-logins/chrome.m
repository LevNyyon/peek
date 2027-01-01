// The door to another browser's logins (Chrome and its family). It reads that browser's cookie file,
// opens each value with the key macOS hands over after the person says yes, and puts the cookie
// straight into Peek's own store. A value never goes back to the caller.
#import <Foundation/Foundation.h>
#import <WebKit/WebKit.h>
#import <Security/Security.h>
#import <CommonCrypto/CommonCrypto.h>
#include <sqlite3.h>

extern WKHTTPCookieStore *pk_store(void);
extern BOOL pk_wait(BOOL (^ok)(void), double limit);
static NSString *s8(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }

// The other browser may be running, so work on a private copy that is deleted right after.
static sqlite3 *open_copy(NSString *db, NSString **dir) {
  NSFileManager *fm = NSFileManager.defaultManager;
  if (![fm isReadableFileAtPath:db]) return NULL;
  *dir = [NSHomeDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@".peek/import-%d", getpid()]];
  [fm removeItemAtPath:*dir error:nil];
  [fm createDirectoryAtPath:*dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil];
  for (NSString *tail in @[@"", @"-wal", @"-journal"])
    [fm copyItemAtPath:[db stringByAppendingString:tail] toPath:[[*dir stringByAppendingPathComponent:@"Cookies"] stringByAppendingString:tail] error:nil];
  sqlite3 *h = NULL;
  if (sqlite3_open_v2([*dir stringByAppendingPathComponent:@"Cookies"].fileSystemRepresentation, &h, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) { sqlite3_close(h); h = NULL; }
  return h;
}
static void done_copy(sqlite3 *h, NSString *dir) { sqlite3_close(h); [NSFileManager.defaultManager removeItemAtPath:dir error:nil]; }

// Every site that browser holds cookies for, one a line. No names, no values. -1 = no such cookie file.
int64_t pk_chrome_hosts(const uint8_t *db, size_t n, uint8_t *out, size_t cap) {
  NSString *dir; sqlite3 *h = open_copy(s8(db, n), &dir); if (!h) return -1;
  NSMutableString *s = [NSMutableString new]; sqlite3_stmt *q;
  if (sqlite3_prepare_v2(h, "SELECT DISTINCT host_key FROM cookies", -1, &q, NULL) == SQLITE_OK) {
    while (sqlite3_step(q) == SQLITE_ROW) [s appendFormat:@"%s\n", sqlite3_column_text(q, 0)];
    sqlite3_finalize(q);
  }
  done_copy(h, dir);
  NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding]; size_t len = MIN(d.length, cap); memcpy(out, d.bytes, len); return (int64_t)len;
}

static NSData *key_for(NSString *service, NSString *account) {
  // The key is asked for every time and never kept: each import is one yes from the person, not a standing permission.
  const char *proof = [service isEqualToString:@"Peek Test Safe Storage"] ? getenv("PEEK_PROOF_KEY") : NULL;   // the proof's made-up browser only
  NSData *pw = proof ? [NSData dataWithBytes:proof length:strlen(proof)] : nil;
  NSDictionary *q = @{(id)kSecClass: (id)kSecClassGenericPassword, (id)kSecAttrService: service, (id)kSecAttrAccount: account, (id)kSecReturnData: @YES, (id)kSecMatchLimit: (id)kSecMatchLimitOne};
  CFTypeRef r = NULL;
  if (!pw) { if (SecItemCopyMatching((CFDictionaryRef)q, &r) != errSecSuccess || !r) return nil; pw = CFBridgingRelease(r); }   // macOS asks the person here
  uint8_t k[16];
  CCKeyDerivationPBKDF(kCCPBKDF2, pw.bytes, pw.length, (const uint8_t *)"saltysalt", 9, kCCPRFHmacAlgSHA1, 1003, k, sizeof k);
  return [NSData dataWithBytes:k length:sizeof k];
}

// Copies the cookies of exactly this host. Returns how many. -1 = no cookie file, -2 = the person or
// macOS did not give the key, -3 = the key did not open them.
int32_t pk_chrome_copy(const uint8_t *db, size_t dn, const uint8_t *sv, size_t sn, const uint8_t *ac, size_t an, const uint8_t *host, size_t hn) {
  if (![NSFileManager.defaultManager isReadableFileAtPath:s8(db, dn)]) return -1;
  NSData *key = key_for(s8(sv, sn), s8(ac, an)); if (!key) return -2;   // asked before any copy exists, so a long wait leaves nothing behind
  NSString *dir; sqlite3 *h = open_copy(s8(db, dn), &dir); if (!h) return -1;
  int version = 0; sqlite3_stmt *q;
  if (sqlite3_prepare_v2(h, "SELECT value FROM meta WHERE key='version'", -1, &q, NULL) == SQLITE_OK) { if (sqlite3_step(q) == SQLITE_ROW) version = atoi((const char *)sqlite3_column_text(q, 0)); sqlite3_finalize(q); }
  int count = 0, bad = 0; __block int waiting = 0;
  if (sqlite3_prepare_v2(h, "SELECT name, value, encrypted_value, path, expires_utc, is_secure, is_httponly, samesite FROM cookies WHERE host_key = ?", -1, &q, NULL) == SQLITE_OK) {
    NSString *hs = s8(host, hn); sqlite3_bind_text(q, 1, hs.UTF8String, -1, SQLITE_TRANSIENT);
    while (sqlite3_step(q) == SQLITE_ROW) {
      NSString *value = @((const char *)sqlite3_column_text(q, 1) ?: "");
      const uint8_t *enc = sqlite3_column_blob(q, 2); int len = sqlite3_column_bytes(q, 2);
      if (len > 3 && memcmp(enc, "v10", 3) == 0) {
        uint8_t iv[16]; memset(iv, ' ', sizeof iv); NSMutableData *plain = [NSMutableData dataWithLength:len + 16]; size_t got = 0;
        if (CCCrypt(kCCDecrypt, kCCAlgorithmAES128, kCCOptionPKCS7Padding, key.bytes, key.length, iv, enc + 3, len - 3, plain.mutableBytes, plain.length, &got) != kCCSuccess) { bad++; continue; }
        size_t skip = version >= 24 && got >= 32 ? 32 : 0;   // newer files put a hash of the site in front
        value = [[NSString alloc] initWithBytes:(const uint8_t *)plain.bytes + skip length:got - skip encoding:NSUTF8StringEncoding];
        if (!value) { bad++; continue; }
      }
      NSMutableDictionary *p = [@{NSHTTPCookieDomain: hs, NSHTTPCookieName: @((const char *)sqlite3_column_text(q, 0)), NSHTTPCookieValue: value, NSHTTPCookiePath: @((const char *)sqlite3_column_text(q, 3) ?: "/")} mutableCopy];
      sqlite3_int64 exp = sqlite3_column_int64(q, 4);   // millionths of a second since 1601
      if (exp > 0) p[NSHTTPCookieExpires] = [NSDate dateWithTimeIntervalSince1970:exp / 1e6 - 11644473600.0];
      if (sqlite3_column_int(q, 5)) p[NSHTTPCookieSecure] = @"TRUE";
      if (sqlite3_column_int(q, 6)) p[@"HttpOnly"] = @"TRUE";
      int ss = sqlite3_column_int(q, 7); if (ss == 1) p[NSHTTPCookieSameSitePolicy] = NSHTTPCookieSameSiteLax; else if (ss == 2) p[NSHTTPCookieSameSitePolicy] = NSHTTPCookieSameSiteStrict;
      NSHTTPCookie *c = [NSHTTPCookie cookieWithProperties:p]; if (!c) { bad++; continue; }
      waiting++; count++; [pk_store() setCookie:c completionHandler:^{ waiting--; }];
    }
    sqlite3_finalize(q);
  }
  done_copy(h, dir); pk_wait(^{ return (BOOL)(waiting == 0); }, 10);
  return count == 0 && bad > 0 ? -3 : count;
}
