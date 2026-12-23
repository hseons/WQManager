//
//  Hotd0gShim.h
//  hotd0g
//
//  Created by Simon Münch on 7/24/26.
//

/*
     hotd0g - A sandbox escape for iOS 15.0 - 27.3 (RC).
     Copyright (C) 2026 Simon Münch (lostfnm)

     This program is free software: you can redistribute it and/or modify
     it under the terms of the GNU General Public License as published by
     the Free Software Foundation, either version 3 of the License, or
     (at your option) any later version.

     This program is distributed in the hope that it will be useful,
     but WITHOUT ANY WARRANTY; without even the implied warranty of
     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
     GNU General Public License for more details.

     You should have received a copy of the GNU General Public License
     along with this program.  If not, see <https://www.gnu.org/licenses/>.
*/

#ifndef Hotd0gShim_h
#define Hotd0gShim_h

#import <Foundation/Foundation.h>

void hd_set_logger(void (^log)(NSString *line));

NSDictionary *hd_connect(void);
void hd_disconnect(void);
NSDictionary *hd_grant(NSString *path);         // the bug: resolve a caller bookmark -> scope

NSDictionary *hd_status(NSString *path);
NSDictionary *hd_list(NSString *path);
NSDictionary *hd_read(NSString *path, unsigned long long offset, unsigned long long maxBytes);

NSDictionary *hd_identity(void);
NSDictionary *hd_probe_mach(NSString *service);

NSDictionary *hd_fid_grant(NSString *path);     // LocalStorage route, fid=<inode>
NSDictionary *hd_photos_grant(NSString *path);  // PhotosFileProvider route, relative traversal
NSDictionary *hd_write_probe(void);            // write a marker under each reachable container, read it back, delete it

// Blobswap/hotd0g helper compatibility. A token can be stored and imported by
// another process, including one signed with a different Bundle ID.
NSString *hd_issue_token(NSString *path, NSString *extensionClass);
int64_t hd_consume_token(NSString *token);
void hd_release_token(int64_t handle);


typedef NS_ENUM(NSInteger, WQHotdogCarrierState) {
    WQHotdogCarrierMissing = 0,
    WQHotdogCarrierUnchecked,
    WQHotdogCarrierReady,
};
static inline WQHotdogCarrierState WQHotdogCarrierStateFrom(BOOL validated, BOOL fullSearchFailed, BOOL mobileDocumentsHasEntries)
{
    if (validated) return WQHotdogCarrierReady;
    if (fullSearchFailed) return WQHotdogCarrierMissing;
    return mobileDocumentsHasEntries ? WQHotdogCarrierUnchecked : WQHotdogCarrierMissing;
}
static inline BOOL WQHotdogPlainBookmarkAvailableForVersion(NSInteger major) { return major < 18; }

typedef NS_ENUM(NSInteger, WQHotdogServiceState) {
    WQHotdogServiceAnswering,
    WQHotdogServiceNotRunning,
    WQHotdogServiceNotAnswering,
    WQHotdogServiceRefusing,
    WQHotdogServiceUnknown,
};

// Latest WQFiles hotd0g API (also defined in Hotd0gShim.m).
int64_t wq_hotdog_token(NSString *path);
BOOL wq_hotdog_supports(NSString *path);
BOOL wq_hotdog_available(void);
NSString *wq_hotdog_status(void);
BOOL wq_hotdog_plain_bookmark_available(void);
void wq_hotdog_reset(void);

#endif /* Hotd0gShim_h */
