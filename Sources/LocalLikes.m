#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreData/CoreData.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <unistd.h>
#import <signal.h>

static NSString * const kLLLocalTrackURNPrefix   = @"soundcloud:tracks:9900";
static NSString * const kLLLocalPlaylistURNPrefix = @"soundcloud:playlists:9900";
static NSString * const kLLLocalUserURNPrefix    = @"soundcloud:users:9900";
static NSString * const kLLLocalAlbumUserPrefix  = @"soundcloud:users:9901";
static NSString * const kLLDefaultBadge          = @"\u2913"; // ⤓ native InterVariable.ttf glyph
static NSString * const kLLLegacyTinyBadge       = @"\u2601\uFE0E";
static NSString * const kLLLegacyEmojiBadge      = @"\u2601\uFE0F";
static const uint16_t   kLLServerPort            = 48921;
static const NSInteger  kLLHeaderButtonTag       = 9948921;
static NSString * const kLLArtSchemaVerKey       = @"LocalLikes_ArtSchemaV5";

static BOOL ll_isRussian(void) {
    NSString *lang = [NSLocale preferredLanguages].firstObject.lowercaseString ?: @"";
    if ([lang hasPrefix:@"ru"]) return YES;
    NSString *appLang = [NSBundle mainBundle].preferredLocalizations.firstObject.lowercaseString ?: @"";
    return [appLang hasPrefix:@"ru"];
}

static NSString *LLStr(NSString *ru, NSString *en) {
    return ll_isRussian() ? ru : en;
}

static NSString *ll_formatDuration(int64_t ms) {
    int sec = (int)(ms / 1000);
    if (sec < 0) sec = 0;
    return [NSString stringWithFormat:@"%d:%02d", sec / 60, sec % 60];
}

static NSString *ll_pluralTracks(NSUInteger n) {
    if (!ll_isRussian()) {
        return [NSString stringWithFormat:@"%lu %@", (unsigned long)n, (n == 1 ? @"track" : @"tracks")];
    }
    NSUInteger mod100 = n % 100, mod10 = n % 10;
    NSString *w = (mod100 >= 11 && mod100 <= 14) ? @"треков" : (mod10 == 1 ? @"трек" : (mod10 >= 2 && mod10 <= 4 ? @"трека" : @"треков"));
    return [NSString stringWithFormat:@"%lu %@", (unsigned long)n, w];
}

static NSString *ll_pluralAlbums(NSUInteger n) {
    if (!ll_isRussian()) {
        return [NSString stringWithFormat:@"%lu %@", (unsigned long)n, (n == 1 ? @"album" : @"albums")];
    }
    NSUInteger mod100 = n % 100, mod10 = n % 10;
    NSString *w = (mod100 >= 11 && mod100 <= 14) ? @"альбомов" : (mod10 == 1 ? @"альбом" : (mod10 >= 2 && mod10 <= 4 ? @"альбома" : @"альбомов"));
    return [NSString stringWithFormat:@"%lu %@", (unsigned long)n, w];
}

#pragma mark - Color Palette (Ultra-Minimal SoundCloud Dark)

static UIColor *ll_bgPrimary(void)   { return [UIColor colorWithRed:0.047 green:0.047 blue:0.055 alpha:1.0]; }
static UIColor *ll_bgCard(void)      { return [UIColor colorWithRed:0.094 green:0.094 blue:0.110 alpha:1.0]; }
static UIColor *ll_bgElevated(void)  { return [UIColor colorWithRed:0.130 green:0.130 blue:0.150 alpha:1.0]; }
static UIColor *ll_accent(void)      { return [UIColor colorWithRed:1.000 green:0.333 blue:0.000 alpha:1.0]; }
static UIColor *ll_textPrimary(void) { return [UIColor colorWithWhite:0.96 alpha:1.0]; }
static UIColor *ll_textMuted(void)   { return [UIColor colorWithWhite:0.56 alpha:1.0]; }
static UIColor *ll_hairline(void)    { return [UIColor colorWithWhite:1.00 alpha:0.08]; }

#pragma mark - Diagnostics Logger

@interface LLLogger : NSObject
+ (instancetype)shared;
- (void)log:(NSString *)fmt, ... NS_FORMAT_FUNCTION(1,2);
- (NSString *)dumpLogs;
@end

@implementation LLLogger {
    NSMutableArray<NSString *> *_lines;
    NSDateFormatter *_df;
    dispatch_queue_t _q;
}

+ (instancetype)shared {
    static LLLogger *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [LLLogger new]; });
    return inst;
}

- (instancetype)init {
    if ((self = [super init])) {
        _lines = [NSMutableArray array];
        _df = [NSDateFormatter new];
        _df.dateFormat = @"HH:mm:ss.SSS";
        _q = dispatch_queue_create("com.locallikes.log", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)log:(NSString *)fmt, ... {
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    NSLog(@"[LocalLikes] %@", msg);
    dispatch_async(_q, ^{
        NSString *line = [NSString stringWithFormat:@"[%@] %@", [self->_df stringFromDate:[NSDate date]], msg];
        [self->_lines addObject:line];
        if (self->_lines.count > 250) [self->_lines removeObjectAtIndex:0];
    });
}

- (NSString *)dumpLogs {
    __block NSString *out = @"";
    dispatch_sync(_q, ^{ out = [self->_lines componentsJoinedByString:@"\n"]; });
    return out;
}

@end

#define LLLog(fmt, ...) [[LLLogger shared] log:(fmt), ##__VA_ARGS__]

#pragma mark - Track Model & Disk Storage

@interface LLTrackRecord : NSObject
@property (nonatomic, assign) int64_t trackId;
@property (nonatomic, assign) int64_t albumId;
@property (nonatomic, assign) BOOL inLikes;
@property (nonatomic, copy) NSString *urn;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *badge;
@property (nonatomic, assign) BOOL showCoverBadge;
@property (nonatomic, copy) NSString *fileName;
@property (nonatomic, copy) NSString *artworkFile;
@property (nonatomic, assign) int64_t artworkRev;
@property (nonatomic, assign) int64_t durationMs;
@property (nonatomic, assign) int64_t fileSize;
@property (nonatomic, assign) NSTimeInterval addedAt;
- (NSString *)displayTitle;
- (NSDictionary *)toDict;
+ (instancetype)fromDict:(NSDictionary *)d didMigrate:(BOOL *)migrated;
@end

@implementation LLTrackRecord

- (NSString *)displayTitle {
    NSString *clean = self.title.length > 0 ? self.title : LLStr(@"Без названия", @"Untitled");
    for (NSString *old in @[kLLLegacyTinyBadge, kLLLegacyEmojiBadge, @"\u2601"]) {
        if ([clean hasPrefix:[old stringByAppendingString:@" "]]) clean = [clean substringFromIndex:old.length + 1];
        else if ([clean hasPrefix:old]) clean = [clean substringFromIndex:old.length];
    }
    if (self.badge.length == 0) return clean;
    if ([clean hasPrefix:self.badge]) return clean;
    return [NSString stringWithFormat:@"%@ %@", self.badge, clean];
}

- (NSDictionary *)toDict {
    return @{
        @"trackId": @(self.trackId),
        @"albumId": @(self.albumId),
        @"inLikes": @(self.inLikes),
        @"urn": self.urn ?: @"",
        @"title": self.title ?: @"",
        @"artist": self.artist ?: @"",
        @"badge": self.badge ?: @"",
        @"showCoverBadge": @(self.showCoverBadge),
        @"fileName": self.fileName ?: @"",
        @"artworkFile": self.artworkFile ?: @"",
        @"artworkRev": @(self.artworkRev),
        @"durationMs": @(self.durationMs),
        @"fileSize": @(self.fileSize),
        @"addedAt": @(self.addedAt),
    };
}

+ (instancetype)fromDict:(NSDictionary *)d didMigrate:(BOOL *)migrated {
    LLTrackRecord *r = [LLTrackRecord new];
    r.trackId = [d[@"trackId"] longLongValue];
    r.albumId = [d[@"albumId"] longLongValue];
    r.inLikes = (d[@"inLikes"] != nil) ? [d[@"inLikes"] boolValue] : YES;
    r.urn = d[@"urn"] ?: [NSString stringWithFormat:@"soundcloud:tracks:%lld", r.trackId];
    r.title = d[@"title"] ?: LLStr(@"Без названия", @"Untitled");
    r.artist = d[@"artist"] ?: LLStr(@"Локальный трек", @"Local Track");
    r.fileName = d[@"fileName"] ?: @"";
    r.artworkFile = d[@"artworkFile"] ?: @"";
    r.artworkRev = [d[@"artworkRev"] longLongValue];
    if (r.artworkRev <= 0) r.artworkRev = 1;
    r.durationMs = [d[@"durationMs"] longLongValue];
    r.fileSize = [d[@"fileSize"] longLongValue];
    r.addedAt = [d[@"addedAt"] doubleValue];

    BOOL mig = NO;
    if (d[@"showCoverBadge"] != nil) {
        r.showCoverBadge = [d[@"showCoverBadge"] boolValue];
    } else {
        r.showCoverBadge = YES;
        r.artworkRev += 1;
        mig = YES;
    }

    if (d[@"badge"] != nil) {
        NSString *b = d[@"badge"];
        if ([b isEqualToString:kLLLegacyTinyBadge] || [b isEqualToString:kLLLegacyEmojiBadge] || [b isEqualToString:@"\u2601"]) {
            r.badge = kLLDefaultBadge;
            mig = YES;
        } else {
            r.badge = b;
        }
    } else {
        r.badge = kLLDefaultBadge;
        mig = YES;
    }

    if (migrated) *migrated = mig;
    return r;
}

@end

@interface LLAlbumRecord : NSObject
@property (nonatomic, assign) int64_t albumId;
@property (nonatomic, copy) NSString *urn;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *releaseType; // "album", "single", "compilation"
@property (nonatomic, copy) NSString *badge;
@property (nonatomic, assign) BOOL showCoverBadge;
@property (nonatomic, assign) BOOL alsoInLikes;
@property (nonatomic, copy) NSString *artworkFile;
@property (nonatomic, assign) int64_t artworkRev;
@property (nonatomic, copy) NSArray<NSNumber *> *trackIds;
@property (nonatomic, assign) NSTimeInterval addedAt;
- (NSString *)displayTitle;
- (NSDictionary *)toDict;
+ (instancetype)fromDict:(NSDictionary *)d;
@end

@implementation LLAlbumRecord

- (NSString *)displayTitle {
    NSString *clean = self.title.length > 0 ? self.title : LLStr(@"Без названия", @"Untitled Album");
    if (self.badge.length == 0) return clean;
    if ([clean hasPrefix:self.badge]) return clean;
    return [NSString stringWithFormat:@"%@ %@", self.badge, clean];
}

- (NSDictionary *)toDict {
    return @{
        @"albumId": @(self.albumId),
        @"urn": self.urn ?: @"",
        @"title": self.title ?: @"",
        @"artist": self.artist ?: @"",
        @"releaseType": self.releaseType ?: @"album",
        @"badge": self.badge ?: @"",
        @"showCoverBadge": @(self.showCoverBadge),
        @"alsoInLikes": @(self.alsoInLikes),
        @"artworkFile": self.artworkFile ?: @"",
        @"artworkRev": @(self.artworkRev),
        @"trackIds": self.trackIds ?: @[],
        @"addedAt": @(self.addedAt),
    };
}

+ (instancetype)fromDict:(NSDictionary *)d {
    LLAlbumRecord *a = [LLAlbumRecord new];
    a.albumId = [d[@"albumId"] longLongValue];
    a.urn = d[@"urn"] ?: [NSString stringWithFormat:@"soundcloud:playlists:%lld", a.albumId];
    a.title = d[@"title"] ?: LLStr(@"Без названия", @"Untitled Album");
    a.artist = d[@"artist"] ?: LLStr(@"Локальный альбом", @"Local Artist");
    a.releaseType = d[@"releaseType"] ?: @"album";
    a.badge = (d[@"badge"] != nil) ? d[@"badge"] : kLLDefaultBadge;
    a.showCoverBadge = (d[@"showCoverBadge"] != nil) ? [d[@"showCoverBadge"] boolValue] : YES;
    a.alsoInLikes = [d[@"alsoInLikes"] boolValue];
    a.artworkFile = d[@"artworkFile"] ?: @"";
    a.artworkRev = [d[@"artworkRev"] longLongValue];
    if (a.artworkRev <= 0) a.artworkRev = 1;
    a.trackIds = [d[@"trackIds"] isKindOfClass:[NSArray class]] ? d[@"trackIds"] : @[];
    a.addedAt = [d[@"addedAt"] doubleValue];
    return a;
}

@end

@interface LLStore : NSObject
+ (instancetype)shared;
- (NSString *)baseDir;
- (NSString *)stagingDir;
- (void)clearStagingDir;
- (NSString *)audioPathForRecord:(LLTrackRecord *)r;
- (NSString *)artworkPathForRecord:(LLTrackRecord *)r;
- (NSString *)artworkPathForAlbum:(LLAlbumRecord *)a;
- (NSString *)renderedArtworkPathForTrackId:(int64_t)trackId;
- (NSString *)renderedArtworkPathForAlbumId:(int64_t)albumId;
- (NSString *)waveformPathForTrackId:(int64_t)trackId;
- (NSArray<LLTrackRecord *> *)allTracks;
- (NSArray<LLAlbumRecord *> *)allAlbums;
- (LLTrackRecord *)trackWithId:(int64_t)trackId;
- (LLAlbumRecord *)albumWithId:(int64_t)albumId;
- (LLTrackRecord *)importAudioFromURL:(NSURL *)sourceURL
                                title:(NSString *)title
                               artist:(NSString *)artist
                                badge:(NSString *)badge
                       showCoverBadge:(BOOL)showCoverBadge
                              artwork:(NSData *)artworkData
                                error:(NSError **)outError;
- (void)updateTrackId:(int64_t)trackId
                title:(NSString *)title
               artist:(NSString *)artist
                badge:(NSString *)badge
       showCoverBadge:(BOOL)showCoverBadge
              artwork:(NSData *)artworkData
         clearArtwork:(BOOL)clearArtwork;
- (void)removeTrackId:(int64_t)trackId;
- (void)setTrackId:(int64_t)trackId inLikes:(BOOL)inLikes;
- (LLAlbumRecord *)createAlbumWithTitle:(NSString *)title
                                 artist:(NSString *)artist
                            releaseType:(NSString *)releaseType
                                  badge:(NSString *)badge
                         showCoverBadge:(BOOL)showCoverBadge
                            alsoInLikes:(BOOL)alsoInLikes
                                artwork:(NSData *)artworkData
                            trackDrafts:(NSArray<NSDictionary *> *)drafts
                                  error:(NSError **)outError;
- (NSArray<NSNumber *> *)updateAlbumId:(int64_t)albumId
                                 title:(NSString *)title
                                artist:(NSString *)artist
                           releaseType:(NSString *)releaseType
                                 badge:(NSString *)badge
                        showCoverBadge:(BOOL)showCoverBadge
                           alsoInLikes:(BOOL)alsoInLikes
                               artwork:(NSData *)artworkData
                          clearArtwork:(BOOL)clearArtwork
                           trackDrafts:(NSArray<NSDictionary *> *)drafts;
- (NSArray<NSNumber *> *)removeAlbumId:(int64_t)albumId deleteTracks:(BOOL)deleteTracks;
- (NSData *)defaultArtworkJPEG;
- (NSData *)renderedArtworkJPEGFromRaw:(NSData *)rawData withCoverBadge:(BOOL)withBadge;
- (NSData *)preRenderedArtworkBytesForTrackId:(int64_t)trackId;
- (NSData *)preRenderedArtworkBytesForAlbumId:(int64_t)albumId;
- (void)preRenderAllArtworksOnMainThread;
- (NSData *)waveformJSONForTrackId:(int64_t)trackId;
@end

@implementation LLStore {
    NSMutableArray<LLTrackRecord *> *_tracks;
    NSMutableArray<LLAlbumRecord *> *_albums;
    dispatch_queue_t _q;
    NSData *_cachedDefaultArt;
}

+ (instancetype)shared {
    static LLStore *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [LLStore new]; });
    return inst;
}

- (instancetype)init {
    if ((self = [super init])) {
        _q = dispatch_queue_create("com.locallikes.store", DISPATCH_QUEUE_SERIAL);
        _tracks = [NSMutableArray array];
        _albums = [NSMutableArray array];
        [self ensureDirs];
        [self loadFromDisk];
    }
    return self;
}

- (NSString *)baseDir {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    return [paths.firstObject stringByAppendingPathComponent:@"LocalLikes"];
}

- (NSString *)stagingDir {
    return [[self baseDir] stringByAppendingPathComponent:@"staging"];
}

- (void)clearStagingDir {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *st = [self stagingDir];
    for (NSString *fn in [fm contentsOfDirectoryAtPath:st error:nil]) {
        [fm removeItemAtPath:[st stringByAppendingPathComponent:fn] error:nil];
    }
}

- (void)ensureDirs {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = [self baseDir];
    for (NSString *sub in @[@"", @"audio", @"artwork", @"rendered", @"waveforms", @"staging"]) {
        NSString *p = sub.length ? [base stringByAppendingPathComponent:sub] : base;
        [fm createDirectoryAtPath:p withIntermediateDirectories:YES attributes:nil error:nil];
    }
}

- (NSString *)indexPath {
    return [[self baseDir] stringByAppendingPathComponent:@"tracks.json"];
}

- (NSString *)albumsIndexPath {
    return [[self baseDir] stringByAppendingPathComponent:@"albums.json"];
}

- (NSString *)audioPathForRecord:(LLTrackRecord *)r {
    return [[[self baseDir] stringByAppendingPathComponent:@"audio"] stringByAppendingPathComponent:r.fileName ?: @""];
}

- (NSString *)artworkPathForRecord:(LLTrackRecord *)r {
    if (r.artworkFile.length == 0) return nil;
    return [[[self baseDir] stringByAppendingPathComponent:@"artwork"] stringByAppendingPathComponent:r.artworkFile];
}

- (NSString *)artworkPathForAlbum:(LLAlbumRecord *)a {
    if (a.artworkFile.length == 0) return nil;
    return [[[self baseDir] stringByAppendingPathComponent:@"artwork"] stringByAppendingPathComponent:a.artworkFile];
}

- (NSString *)renderedArtworkPathForTrackId:(int64_t)trackId {
    return [[[self baseDir] stringByAppendingPathComponent:@"rendered"] stringByAppendingPathComponent:[NSString stringWithFormat:@"%lld.jpg", trackId]];
}

- (NSString *)renderedArtworkPathForAlbumId:(int64_t)albumId {
    return [[[self baseDir] stringByAppendingPathComponent:@"rendered"] stringByAppendingPathComponent:[NSString stringWithFormat:@"album_%lld.jpg", albumId]];
}

- (NSString *)defaultArtworkFilePath {
    return [[[self baseDir] stringByAppendingPathComponent:@"rendered"] stringByAppendingPathComponent:@"default.jpg"];
}

- (NSString *)waveformPathForTrackId:(int64_t)trackId {
    return [[[self baseDir] stringByAppendingPathComponent:@"waveforms"] stringByAppendingPathComponent:[NSString stringWithFormat:@"%lld.json", trackId]];
}

- (void)loadFromDisk {
    NSData *data = [NSData dataWithContentsOfFile:[self indexPath]];
    if (!data) return;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    BOOL anyMigrated = NO;
    BOOL bumpForV5 = ![[NSUserDefaults standardUserDefaults] boolForKey:kLLArtSchemaVerKey];
    if ([json isKindOfClass:[NSArray class]]) {
        for (NSDictionary *d in (NSArray *)json) {
            if ([d isKindOfClass:[NSDictionary class]]) {
                BOOL m = NO;
                LLTrackRecord *r = [LLTrackRecord fromDict:d didMigrate:&m];
                if (bumpForV5) { r.artworkRev += 1; m = YES; }
                if (m) anyMigrated = YES;
                if ([[NSFileManager defaultManager] fileExistsAtPath:[self audioPathForRecord:r]]) {
                    [_tracks addObject:r];
                }
            }
        }
    }
    if (bumpForV5) {
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kLLArtSchemaVerKey];
    }
    if (anyMigrated) [self saveToDiskLocked];

    NSData *aData = [NSData dataWithContentsOfFile:[self albumsIndexPath]];
    if (aData) {
        id aJson = [NSJSONSerialization JSONObjectWithData:aData options:0 error:nil];
        if ([aJson isKindOfClass:[NSArray class]]) {
            for (NSDictionary *d in (NSArray *)aJson) {
                if ([d isKindOfClass:[NSDictionary class]]) {
                    LLAlbumRecord *a = [LLAlbumRecord fromDict:d];
                    if (a.albumId > 0) [_albums addObject:a];
                }
            }
        }
    }
    LLLog(@"Loaded %lu local tracks & %lu albums from disk", (unsigned long)_tracks.count, (unsigned long)_albums.count);
}

- (void)saveToDiskLocked {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:_tracks.count];
    for (LLTrackRecord *r in _tracks) [arr addObject:[r toDict]];
    NSData *data = [NSJSONSerialization dataWithJSONObject:arr options:NSJSONWritingPrettyPrinted error:nil];
    if (data) [data writeToFile:[self indexPath] atomically:YES];
}

- (void)saveAlbumsToDiskLocked {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:_albums.count];
    for (LLAlbumRecord *a in _albums) [arr addObject:[a toDict]];
    NSData *data = [NSJSONSerialization dataWithJSONObject:arr options:NSJSONWritingPrettyPrinted error:nil];
    if (data) [data writeToFile:[self albumsIndexPath] atomically:YES];
}

- (NSArray<LLTrackRecord *> *)allTracks {
    __block NSArray *copy = nil;
    dispatch_sync(_q, ^{ copy = [self->_tracks copy]; });
    return copy;
}

- (NSArray<LLAlbumRecord *> *)allAlbums {
    __block NSArray *copy = nil;
    dispatch_sync(_q, ^{ copy = [self->_albums copy]; });
    return copy;
}

- (LLTrackRecord *)trackWithId:(int64_t)trackId {
    __block LLTrackRecord *found = nil;
    dispatch_sync(_q, ^{
        for (LLTrackRecord *r in self->_tracks) {
            if (r.trackId == trackId) { found = r; break; }
        }
    });
    return found;
}

- (LLAlbumRecord *)albumWithId:(int64_t)albumId {
    __block LLAlbumRecord *found = nil;
    dispatch_sync(_q, ^{
        for (LLAlbumRecord *a in self->_albums) {
            if (a.albumId == albumId) { found = a; break; }
        }
    });
    return found;
}

- (int64_t)nextTrackIdLocked {
    int64_t maxId = 9900000000LL;
    for (LLTrackRecord *r in _tracks) {
        if (r.trackId > maxId) maxId = r.trackId;
    }
    return maxId + 1;
}

- (int64_t)nextAlbumIdLocked {
    int64_t maxId = 9900000000LL;
    for (LLAlbumRecord *a in _albums) {
        if (a.albumId > maxId) maxId = a.albumId;
    }
    return maxId + 1;
}

- (NSData *)generateWaveformJSONForAudioURL:(NSURL *)audioURL trackId:(int64_t)trackId {
    NSMutableArray<NSNumber *> *samples = [NSMutableArray arrayWithCapacity:1800];
    NSData *head = [NSData dataWithContentsOfURL:audioURL options:NSDataReadingMappedIfSafe error:nil];
    NSUInteger len = head.length;
    const uint8_t *bytes = (const uint8_t *)head.bytes;
    uint32_t seed = (uint32_t)(trackId & 0xffffffff) ^ (uint32_t)len;
    double prev = 75.0;
    for (int i = 0; i < 1800; i++) {
        double env = 1.0;
        if (i < 60) env = 0.35 + 0.65 * (i / 60.0);
        else if (i > 1720) env = 0.35 + 0.65 * ((1800 - i) / 80.0);
        uint8_t b = (len > 4096) ? bytes[4096 + ((NSUInteger)i * (len - 4096) / 1800)] : (uint8_t)((seed = seed * 1664525u + 1013904223u) >> 24);
        double target = (38.0 + (b / 255.0) * 98.0) * env;
        prev = prev * 0.65 + target * 0.35;
        int val = (int)fmax(16.0, fmin(140.0, prev));
        [samples addObject:@(val)];
    }
    NSDictionary *wf = @{@"width": @1800, @"height": @140, @"samples": samples};
    NSData *json = [NSJSONSerialization dataWithJSONObject:wf options:0 error:nil];
    if (json) [json writeToFile:[self waveformPathForTrackId:trackId] atomically:YES];
    return json;
}

- (NSData *)waveformJSONForTrackId:(int64_t)trackId {
    NSString *p = [self waveformPathForTrackId:trackId];
    NSData *d = [NSData dataWithContentsOfFile:p];
    if (d) return d;
    LLTrackRecord *r = [self trackWithId:trackId];
    if (r) return [self generateWaveformJSONForAudioURL:[NSURL fileURLWithPath:[self audioPathForRecord:r]] trackId:trackId];
    return [@"{\"width\":1800,\"height\":140,\"samples\":[60,80,100,80,60]}" dataUsingEncoding:NSUTF8StringEncoding];
}

- (NSData *)defaultArtworkJPEG {
    if (_cachedDefaultArt) return _cachedDefaultArt;
    NSData *disk = [NSData dataWithContentsOfFile:[self defaultArtworkFilePath]];
    if (disk.length > 0) {
        _cachedDefaultArt = disk;
        return disk;
    }
    CGSize sz = CGSizeMake(500, 500);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = 1.0;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    UIImage *img = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef cg = ctx.CGContext;
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        NSArray *colors = @[
            (__bridge id)[UIColor colorWithRed:0.125 green:0.128 blue:0.160 alpha:1.0].CGColor,
            (__bridge id)[UIColor colorWithRed:0.055 green:0.055 blue:0.070 alpha:1.0].CGColor
        ];
        CGFloat locs[] = {0.0, 1.0};
        CGGradientRef grad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, locs);
        CGContextDrawLinearGradient(cg, grad, CGPointMake(0, 0), CGPointMake(500, 500), 0);
        CGGradientRelease(grad);

        NSArray *glowCols = @[
            (__bridge id)[UIColor colorWithRed:1.0 green:0.34 blue:0.02 alpha:0.26].CGColor,
            (__bridge id)[UIColor colorWithRed:1.0 green:0.34 blue:0.02 alpha:0.00].CGColor
        ];
        CGGradientRef glow = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)glowCols, locs);
        CGContextDrawRadialGradient(cg, glow, CGPointMake(250, 250), 10, CGPointMake(250, 250), 220, 0);
        CGGradientRelease(glow);
        CGColorSpaceRelease(cs);

        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:165 weight:UIImageSymbolWeightMedium];
        UIImage *sym = [UIImage systemImageNamed:@"icloud.and.arrow.down.fill" withConfiguration:cfg];
        if (!sym) sym = [UIImage systemImageNamed:@"icloud.fill" withConfiguration:cfg];
        if (sym) {
            UIImage *tinted = [sym imageWithTintColor:ll_accent() renderingMode:UIImageRenderingModeAlwaysOriginal];
            CGSize ss = tinted.size;
            [tinted drawInRect:CGRectMake((500 - ss.width) * 0.5, (500 - ss.height) * 0.5, ss.width, ss.height)];
        }
    }];
    _cachedDefaultArt = UIImageJPEGRepresentation(img, 0.92);
    [_cachedDefaultArt writeToFile:[self defaultArtworkFilePath] atomically:YES];
    return _cachedDefaultArt;
}

- (NSData *)renderedArtworkJPEGFromRaw:(NSData *)rawData withCoverBadge:(BOOL)withBadge {
    BOOL isDefault = (rawData.length == 0);
    if (isDefault) return [self defaultArtworkJPEG];
    UIImage *baseImg = [UIImage imageWithData:rawData];
    if (!baseImg) return [self defaultArtworkJPEG];

    CGFloat target = 500.0;
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = 1.0;
    UIGraphicsImageRenderer *ren = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(target, target) format:fmt];
    UIImage *out = [ren imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef cg = ctx.CGContext;
        CGFloat scale = MAX(target / baseImg.size.width, target / baseImg.size.height);
        CGFloat dw = baseImg.size.width * scale;
        CGFloat dh = baseImg.size.height * scale;
        [baseImg drawInRect:CGRectMake((target - dw) * 0.5, (target - dh) * 0.5, dw, dh)];

        if (withBadge) {
            CGFloat d = 136.0;
            CGFloat margin = 24.0;
            CGRect badgeRect = CGRectMake(target - d - margin, target - d - margin, d, d);

            CGContextSaveGState(cg);
            CGContextSetShadowWithColor(cg, CGSizeMake(0, 6), 18.0, [UIColor colorWithWhite:0 alpha:0.65].CGColor);
            UIBezierPath *circle = [UIBezierPath bezierPathWithOvalInRect:badgeRect];
            [[UIColor colorWithRed:0.07 green:0.07 blue:0.09 alpha:0.90] setFill];
            [circle fill];
            CGContextRestoreGState(cg);

            circle.lineWidth = 4.0;
            [[UIColor colorWithWhite:1.0 alpha:0.26] setStroke];
            [circle stroke];

            UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:64 weight:UIImageSymbolWeightSemibold];
            UIImage *sym = [UIImage systemImageNamed:@"icloud.and.arrow.down.fill" withConfiguration:cfg];
            if (!sym) sym = [UIImage systemImageNamed:@"icloud.fill" withConfiguration:cfg];
            if (sym) {
                UIImage *tinted = [sym imageWithTintColor:[UIColor whiteColor] renderingMode:UIImageRenderingModeAlwaysOriginal];
                CGSize ss = tinted.size;
                [tinted drawInRect:CGRectMake(CGRectGetMidX(badgeRect) - ss.width * 0.5, CGRectGetMidY(badgeRect) - ss.height * 0.5, ss.width, ss.height)];
            }
        }
    }];
    return UIImageJPEGRepresentation(out, 0.90);
}

- (void)writeRenderedArtworkToDiskForRecord:(LLTrackRecord *)rec rawData:(NSData *)rawData {
    NSData *rendered = [self renderedArtworkJPEGFromRaw:rawData withCoverBadge:rec.showCoverBadge];
    if (rendered.length > 0) {
        [rendered writeToFile:[self renderedArtworkPathForTrackId:rec.trackId] atomically:YES];
    }
}

- (void)writeRenderedArtworkToDiskForAlbum:(LLAlbumRecord *)alb rawData:(NSData *)rawData {
    NSData *rendered = [self renderedArtworkJPEGFromRaw:rawData withCoverBadge:alb.showCoverBadge];
    if (rendered.length > 0) {
        [rendered writeToFile:[self renderedArtworkPathForAlbumId:alb.albumId] atomically:YES];
    }
}

- (void)preRenderAllArtworksOnMainThread {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self defaultArtworkJPEG];
        for (LLTrackRecord *r in [self allTracks]) {
            NSString *ap = [self artworkPathForRecord:r];
            NSData *raw = ap ? [NSData dataWithContentsOfFile:ap] : nil;
            [self writeRenderedArtworkToDiskForRecord:r rawData:raw];
        }
        for (LLAlbumRecord *a in [self allAlbums]) {
            NSString *ap = [self artworkPathForAlbum:a];
            NSData *raw = ap ? [NSData dataWithContentsOfFile:ap] : nil;
            [self writeRenderedArtworkToDiskForAlbum:a rawData:raw];
        }
        LLLog(@"Pre-rendered track & album artworks on main thread");
    });
}

- (NSData *)preRenderedArtworkBytesForTrackId:(int64_t)trackId {
    NSData *d = [NSData dataWithContentsOfFile:[self renderedArtworkPathForTrackId:trackId]];
    if (d.length > 0) return d;
    LLTrackRecord *rec = [self trackWithId:trackId];
    if (rec) {
        NSString *ap = [self artworkPathForRecord:rec];
        if (ap) {
            NSData *raw = [NSData dataWithContentsOfFile:ap];
            if (raw.length > 0) return raw;
        }
    }
    NSData *def = [NSData dataWithContentsOfFile:[self defaultArtworkFilePath]];
    return def ?: _cachedDefaultArt;
}

- (NSData *)preRenderedArtworkBytesForAlbumId:(int64_t)albumId {
    NSData *d = [NSData dataWithContentsOfFile:[self renderedArtworkPathForAlbumId:albumId]];
    if (d.length > 0) return d;
    LLAlbumRecord *alb = [self albumWithId:albumId];
    if (alb) {
        NSString *ap = [self artworkPathForAlbum:alb];
        if (ap) {
            NSData *raw = [NSData dataWithContentsOfFile:ap];
            if (raw.length > 0) return raw;
        }
    }
    NSData *def = [NSData dataWithContentsOfFile:[self defaultArtworkFilePath]];
    return def ?: _cachedDefaultArt;
}

- (NSData *)normalizeSquareJPEG:(NSData *)rawData {
    if (rawData.length == 0) return nil;
    UIImage *img = [UIImage imageWithData:rawData];
    if (!img) return rawData;
    CGFloat target = MIN(MAX(img.size.width, img.size.height), 1000.0);
    if (target < 300) target = 500.0;
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = 1.0;
    UIGraphicsImageRenderer *ren = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(target, target) format:fmt];
    UIImage *sq = [ren imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGFloat scale = MAX(target / img.size.width, target / img.size.height);
        CGFloat dw = img.size.width * scale;
        CGFloat dh = img.size.height * scale;
        [img drawInRect:CGRectMake((target - dw) * 0.5, (target - dh) * 0.5, dw, dh)];
    }];
    return UIImageJPEGRepresentation(sq, 0.90);
}

- (LLTrackRecord *)importAudioFromURL:(NSURL *)sourceURL
                                title:(NSString *)title
                               artist:(NSString *)artist
                                badge:(NSString *)badge
                       showCoverBadge:(BOOL)showCoverBadge
                              artwork:(NSData *)artworkData
                                error:(NSError **)outError {
    [self ensureDirs];
    NSData *jpg = [self normalizeSquareJPEG:artworkData];
    __block LLTrackRecord *rec = nil;
    __block NSError *err = nil;

    dispatch_sync(_q, ^{
        int64_t tid = [self nextTrackIdLocked];
        NSString *ext = sourceURL.pathExtension.lowercaseString;
        if (ext.length == 0) ext = @"mp3";
        NSString *fileName = [NSString stringWithFormat:@"%lld.%@", tid, ext];
        NSString *destPath = [[[self baseDir] stringByAppendingPathComponent:@"audio"] stringByAppendingPathComponent:fileName];

        NSFileManager *fm = [NSFileManager defaultManager];
        [fm removeItemAtPath:destPath error:nil];
        if (![fm copyItemAtURL:sourceURL toURL:[NSURL fileURLWithPath:destPath] error:&err]) return;

        NSDictionary *attrs = [fm attributesOfItemAtPath:destPath error:nil];
        int64_t fsize = [attrs[NSFileSize] longLongValue];

        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:destPath] options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
        CMTime dur = asset.duration;
        int64_t durMs = (CMTIME_IS_NUMERIC(dur) && dur.timescale > 0) ? (int64_t)(CMTimeGetSeconds(dur) * 1000.0) : 180000;
        if (durMs < 1000) durMs = 180000;

        NSString *artFile = @"";
        if (jpg.length > 0) {
            artFile = [NSString stringWithFormat:@"%lld.jpg", tid];
            NSString *artPath = [[[self baseDir] stringByAppendingPathComponent:@"artwork"] stringByAppendingPathComponent:artFile];
            [jpg writeToFile:artPath atomically:YES];
        }

        rec = [LLTrackRecord new];
        rec.trackId = tid;
        rec.albumId = 0;
        rec.inLikes = YES;
        rec.urn = [NSString stringWithFormat:@"soundcloud:tracks:%lld", tid];
        rec.title = title.length > 0 ? title : sourceURL.URLByDeletingPathExtension.lastPathComponent;
        rec.artist = artist.length > 0 ? artist : LLStr(@"Локальный трек", @"Local Track");
        rec.badge = badge ?: kLLDefaultBadge;
        rec.showCoverBadge = showCoverBadge;
        rec.fileName = fileName;
        rec.artworkFile = artFile;
        rec.artworkRev = 1;
        rec.durationMs = durMs;
        rec.fileSize = fsize;
        rec.addedAt = [[NSDate date] timeIntervalSince1970];

        [self generateWaveformJSONForAudioURL:[NSURL fileURLWithPath:destPath] trackId:tid];
        [self->_tracks insertObject:rec atIndex:0];
        [self saveToDiskLocked];
    });

    if (rec) {
        [self writeRenderedArtworkToDiskForRecord:rec rawData:jpg];
        LLLog(@"Imported track %lld (%@ - %@, artBytes=%lu)", rec.trackId, rec.artist, [rec displayTitle], (unsigned long)jpg.length);
    } else if (err) {
        LLLog(@"Import failed: %@", err);
    }
    if (outError) *outError = err;
    return rec;
}

- (void)updateTrackId:(int64_t)trackId
                title:(NSString *)title
               artist:(NSString *)artist
                badge:(NSString *)badge
       showCoverBadge:(BOOL)showCoverBadge
              artwork:(NSData *)artworkData
         clearArtwork:(BOOL)clearArtwork {
    NSData *jpg = clearArtwork ? nil : [self normalizeSquareJPEG:artworkData];
    __block LLTrackRecord *updated = nil;
    __block NSData *finalRaw = nil;

    dispatch_sync(_q, ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        for (LLTrackRecord *r in self->_tracks) {
            if (r.trackId == trackId) {
                if (title.length > 0) r.title = title;
                if (artist.length > 0) r.artist = artist;
                if (badge != nil) r.badge = badge;
                BOOL badgeChanged = (r.showCoverBadge != showCoverBadge);
                r.showCoverBadge = showCoverBadge;
                if (clearArtwork) {
                    NSString *oldP = [self artworkPathForRecord:r];
                    if (oldP) [fm removeItemAtPath:oldP error:nil];
                    r.artworkFile = @"";
                    r.artworkRev += 1;
                } else if (jpg.length > 0) {
                    r.artworkFile = [NSString stringWithFormat:@"%lld.jpg", trackId];
                    NSString *artPath = [[[self baseDir] stringByAppendingPathComponent:@"artwork"] stringByAppendingPathComponent:r.artworkFile];
                    [jpg writeToFile:artPath atomically:YES];
                    r.artworkRev += 1;
                } else if (badgeChanged) {
                    r.artworkRev += 1;
                }
                [self saveToDiskLocked];
                updated = r;
                NSString *ap = [self artworkPathForRecord:r];
                finalRaw = ap ? [NSData dataWithContentsOfFile:ap] : nil;
                break;
            }
        }
    });

    if (updated) {
        [self writeRenderedArtworkToDiskForRecord:updated rawData:finalRaw];
    }
}

- (void)removeTrackId:(int64_t)trackId {
    dispatch_sync(_q, ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSIndexSet *idxs = [self->_tracks indexesOfObjectsPassingTest:^BOOL(LLTrackRecord *r, NSUInteger idx, BOOL *stop) {
            return r.trackId == trackId;
        }];
        [idxs enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL *stop) {
            LLTrackRecord *r = self->_tracks[idx];
            [fm removeItemAtPath:[self audioPathForRecord:r] error:nil];
            NSString *ap = [self artworkPathForRecord:r];
            if (ap) [fm removeItemAtPath:ap error:nil];
            [fm removeItemAtPath:[self renderedArtworkPathForTrackId:r.trackId] error:nil];
            [fm removeItemAtPath:[self waveformPathForTrackId:r.trackId] error:nil];
        }];
        [self->_tracks removeObjectsAtIndexes:idxs];
        // Also strip deleted trackId from any albums referencing it
        BOOL albumsChanged = NO;
        for (LLAlbumRecord *a in self->_albums) {
            if ([a.trackIds containsObject:@(trackId)]) {
                NSMutableArray *m = [a.trackIds mutableCopy];
                [m removeObject:@(trackId)];
                a.trackIds = m;
                albumsChanged = YES;
            }
        }
        [self saveToDiskLocked];
        if (albumsChanged) [self saveAlbumsToDiskLocked];
    });
}

- (void)setTrackId:(int64_t)trackId inLikes:(BOOL)inLikes {
    dispatch_sync(_q, ^{
        for (LLTrackRecord *r in self->_tracks) {
            if (r.trackId == trackId) {
                if (r.inLikes != inLikes) {
                    r.inLikes = inLikes;
                    if (inLikes) r.addedAt = [[NSDate date] timeIntervalSince1970];
                    [self saveToDiskLocked];
                    LLLog(@"Track %lld inLikes -> %d", trackId, inLikes ? 1 : 0);
                }
                break;
            }
        }
    });
}

- (LLTrackRecord *)importTrackLockedFromURL:(NSURL *)sourceURL
                                      title:(NSString *)title
                                     artist:(NSString *)artist
                                      badge:(NSString *)badge
                             showCoverBadge:(BOOL)showCoverBadge
                                    albumId:(int64_t)albumId
                                    inLikes:(BOOL)inLikes
                                 artworkJPG:(NSData *)jpg
                                      error:(NSError **)outError {
    int64_t tid = [self nextTrackIdLocked];
    NSString *ext = sourceURL.pathExtension.lowercaseString;
    if (ext.length == 0) ext = @"mp3";
    NSString *fileName = [NSString stringWithFormat:@"%lld.%@", tid, ext];
    NSString *destPath = [[[self baseDir] stringByAppendingPathComponent:@"audio"] stringByAppendingPathComponent:fileName];

    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:destPath error:nil];
    NSError *err = nil;
    if (![fm copyItemAtURL:sourceURL toURL:[NSURL fileURLWithPath:destPath] error:&err]) {
        if (outError) *outError = err;
        return nil;
    }

    NSDictionary *attrs = [fm attributesOfItemAtPath:destPath error:nil];
    int64_t fsize = [attrs[NSFileSize] longLongValue];
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:destPath] options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
    CMTime dur = asset.duration;
    int64_t durMs = (CMTIME_IS_NUMERIC(dur) && dur.timescale > 0) ? (int64_t)(CMTimeGetSeconds(dur) * 1000.0) : 180000;
    if (durMs < 1000) durMs = 180000;

    NSString *artFile = @"";
    if (jpg.length > 0) {
        artFile = [NSString stringWithFormat:@"%lld.jpg", tid];
        NSString *artPath = [[[self baseDir] stringByAppendingPathComponent:@"artwork"] stringByAppendingPathComponent:artFile];
        [jpg writeToFile:artPath atomically:YES];
    }

    LLTrackRecord *rec = [LLTrackRecord new];
    rec.trackId = tid;
    rec.albumId = albumId;
    rec.inLikes = inLikes;
    rec.urn = [NSString stringWithFormat:@"soundcloud:tracks:%lld", tid];
    rec.title = title.length > 0 ? title : sourceURL.URLByDeletingPathExtension.lastPathComponent;
    rec.artist = artist.length > 0 ? artist : LLStr(@"Локальный трек", @"Local Track");
    rec.badge = badge ?: kLLDefaultBadge;
    rec.showCoverBadge = showCoverBadge;
    rec.fileName = fileName;
    rec.artworkFile = artFile;
    rec.artworkRev = 1;
    rec.durationMs = durMs;
    rec.fileSize = fsize;
    rec.addedAt = [[NSDate date] timeIntervalSince1970];

    [self generateWaveformJSONForAudioURL:[NSURL fileURLWithPath:destPath] trackId:tid];
    [self->_tracks insertObject:rec atIndex:0];
    return rec;
}

- (LLAlbumRecord *)createAlbumWithTitle:(NSString *)title
                                 artist:(NSString *)artist
                            releaseType:(NSString *)releaseType
                                  badge:(NSString *)badge
                         showCoverBadge:(BOOL)showCoverBadge
                            alsoInLikes:(BOOL)alsoInLikes
                                artwork:(NSData *)artworkData
                            trackDrafts:(NSArray<NSDictionary *> *)drafts
                                  error:(NSError **)outError {
    [self ensureDirs];
    NSData *jpg = [self normalizeSquareJPEG:artworkData];
    __block LLAlbumRecord *album = nil;
    __block NSMutableArray<LLTrackRecord *> *importedTracks = [NSMutableArray array];
    __block NSError *err = nil;

    dispatch_sync(_q, ^{
        int64_t aid = [self nextAlbumIdLocked];
        NSString *artFile = @"";
        if (jpg.length > 0) {
            artFile = [NSString stringWithFormat:@"album_%lld.jpg", aid];
            NSString *artPath = [[[self baseDir] stringByAppendingPathComponent:@"artwork"] stringByAppendingPathComponent:artFile];
            [jpg writeToFile:artPath atomically:YES];
        }

        NSMutableArray<NSNumber *> *orderedIds = [NSMutableArray array];
        NSTimeInterval baseTime = [[NSDate date] timeIntervalSince1970];
        NSUInteger total = drafts.count;
        for (NSUInteger i = 0; i < total; i++) {
            NSDictionary *d = drafts[i];
            NSURL *url = d[@"url"];
            NSString *tTitle = d[@"title"];
            if (!url) continue;
            LLTrackRecord *tr = [self importTrackLockedFromURL:url
                                                         title:tTitle
                                                        artist:artist
                                                         badge:badge
                                                showCoverBadge:showCoverBadge
                                                       albumId:aid
                                                       inLikes:alsoInLikes
                                                    artworkJPG:jpg
                                                         error:&err];
            if (tr) {
                // Keep chronological order in Likes if alsoInLikes is enabled (Track 1 newest or Track N newest)
                tr.addedAt = baseTime + (double)(total - i) * 0.01;
                [orderedIds addObject:@(tr.trackId)];
                [importedTracks addObject:tr];
            }
        }
        if (orderedIds.count == 0) return;

        album = [LLAlbumRecord new];
        album.albumId = aid;
        album.urn = [NSString stringWithFormat:@"soundcloud:playlists:%lld", aid];
        album.title = title.length > 0 ? title : LLStr(@"Без названия", @"Untitled Album");
        album.artist = artist.length > 0 ? artist : LLStr(@"Локальный альбом", @"Local Artist");
        album.releaseType = releaseType.length > 0 ? releaseType : @"album";
        album.badge = badge ?: kLLDefaultBadge;
        album.showCoverBadge = showCoverBadge;
        album.alsoInLikes = alsoInLikes;
        album.artworkFile = artFile;
        album.artworkRev = 1;
        album.trackIds = orderedIds;
        album.addedAt = baseTime;

        [self->_albums insertObject:album atIndex:0];
        [self saveToDiskLocked];
        [self saveAlbumsToDiskLocked];
    });

    if (album) {
        [self writeRenderedArtworkToDiskForAlbum:album rawData:jpg];
        for (LLTrackRecord *tr in importedTracks) {
            [self writeRenderedArtworkToDiskForRecord:tr rawData:jpg];
        }
        LLLog(@"Created local album %lld (%@ - %@, %lu tracks)", album.albumId, album.artist, [album displayTitle], (unsigned long)album.trackIds.count);
    }
    if (outError) *outError = err;
    return album;
}

- (NSArray<NSNumber *> *)updateAlbumId:(int64_t)albumId
                                 title:(NSString *)title
                                artist:(NSString *)artist
                           releaseType:(NSString *)releaseType
                                 badge:(NSString *)badge
                        showCoverBadge:(BOOL)showCoverBadge
                           alsoInLikes:(BOOL)alsoInLikes
                               artwork:(NSData *)artworkData
                          clearArtwork:(BOOL)clearArtwork
                           trackDrafts:(NSArray<NSDictionary *> *)drafts {
    NSData *jpg = clearArtwork ? nil : [self normalizeSquareJPEG:artworkData];
    __block LLAlbumRecord *updatedAlbum = nil;
    __block NSData *finalRaw = nil;
    __block NSMutableArray<LLTrackRecord *> *tracksToRender = [NSMutableArray array];
    __block NSMutableArray<NSNumber *> *removedTrackIds = [NSMutableArray array];

    dispatch_sync(_q, ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        LLAlbumRecord *alb = nil;
        for (LLAlbumRecord *a in self->_albums) {
            if (a.albumId == albumId) { alb = a; break; }
        }
        if (!alb) return;

        BOOL artChanged = NO;
        if (title.length > 0) alb.title = title;
        if (artist.length > 0) alb.artist = artist;
        if (releaseType.length > 0) alb.releaseType = releaseType;
        if (badge != nil) alb.badge = badge;
        if (alb.showCoverBadge != showCoverBadge) {
            alb.showCoverBadge = showCoverBadge;
            artChanged = YES;
        }
        alb.alsoInLikes = alsoInLikes;

        if (clearArtwork) {
            NSString *oldP = [self artworkPathForAlbum:alb];
            if (oldP) [fm removeItemAtPath:oldP error:nil];
            alb.artworkFile = @"";
            artChanged = YES;
        } else if (jpg.length > 0) {
            alb.artworkFile = [NSString stringWithFormat:@"album_%lld.jpg", albumId];
            NSString *artPath = [[[self baseDir] stringByAppendingPathComponent:@"artwork"] stringByAppendingPathComponent:alb.artworkFile];
            [jpg writeToFile:artPath atomically:YES];
            artChanged = YES;
        }
        if (artChanged) alb.artworkRev += 1;

        NSString *albArtPath = [self artworkPathForAlbum:alb];
        finalRaw = albArtPath ? [NSData dataWithContentsOfFile:albArtPath] : nil;

        NSSet<NSNumber *> *oldIdSet = [NSSet setWithArray:alb.trackIds ?: @[]];
        NSMutableArray<NSNumber *> *newOrderedIds = [NSMutableArray array];

        for (NSDictionary *d in drafts) {
            int64_t existingTid = [d[@"existingTrackId"] longLongValue];
            NSString *tTitle = d[@"title"];
            if (existingTid > 0) {
                LLTrackRecord *tr = nil;
                for (LLTrackRecord *r in self->_tracks) {
                    if (r.trackId == existingTid) { tr = r; break; }
                }
                if (tr) {
                    if (tTitle.length > 0) tr.title = tTitle;
                    tr.artist = alb.artist;
                    tr.badge = alb.badge;
                    tr.showCoverBadge = alb.showCoverBadge;
                    tr.inLikes = alb.alsoInLikes;
                    if (artChanged) {
                        if (clearArtwork) {
                            NSString *oldTP = [self artworkPathForRecord:tr];
                            if (oldTP) [fm removeItemAtPath:oldTP error:nil];
                            tr.artworkFile = @"";
                        } else if (finalRaw.length > 0) {
                            tr.artworkFile = [NSString stringWithFormat:@"%lld.jpg", tr.trackId];
                            NSString *tArtPath = [[[self baseDir] stringByAppendingPathComponent:@"artwork"] stringByAppendingPathComponent:tr.artworkFile];
                            [finalRaw writeToFile:tArtPath atomically:YES];
                        }
                        tr.artworkRev += 1;
                        [tracksToRender addObject:tr];
                    }
                    [newOrderedIds addObject:@(tr.trackId)];
                }
            } else if (d[@"url"]) {
                LLTrackRecord *tr = [self importTrackLockedFromURL:d[@"url"]
                                                             title:tTitle
                                                            artist:alb.artist
                                                             badge:alb.badge
                                                    showCoverBadge:alb.showCoverBadge
                                                           albumId:alb.albumId
                                                           inLikes:alb.alsoInLikes
                                                        artworkJPG:finalRaw
                                                             error:nil];
                if (tr) {
                    [newOrderedIds addObject:@(tr.trackId)];
                    [tracksToRender addObject:tr];
                }
            }
        }

        // Delete tracks that belonged to this album and were removed from the draft list
        NSSet<NSNumber *> *newIdSet = [NSSet setWithArray:newOrderedIds];
        for (NSNumber *oldNum in oldIdSet) {
            if (![newIdSet containsObject:oldNum]) {
                int64_t remId = oldNum.longLongValue;
                [removedTrackIds addObject:oldNum];
                NSIndexSet *idxs = [self->_tracks indexesOfObjectsPassingTest:^BOOL(LLTrackRecord *r, NSUInteger idx, BOOL *stop) {
                    return r.trackId == remId;
                }];
                [idxs enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL *stop) {
                    LLTrackRecord *r = self->_tracks[idx];
                    [fm removeItemAtPath:[self audioPathForRecord:r] error:nil];
                    NSString *ap = [self artworkPathForRecord:r];
                    if (ap) [fm removeItemAtPath:ap error:nil];
                    [fm removeItemAtPath:[self renderedArtworkPathForTrackId:r.trackId] error:nil];
                    [fm removeItemAtPath:[self waveformPathForTrackId:r.trackId] error:nil];
                }];
                [self->_tracks removeObjectsAtIndexes:idxs];
            }
        }

        alb.trackIds = newOrderedIds;
        [self saveToDiskLocked];
        [self saveAlbumsToDiskLocked];
        updatedAlbum = alb;
    });

    if (updatedAlbum) {
        [self writeRenderedArtworkToDiskForAlbum:updatedAlbum rawData:finalRaw];
        for (LLTrackRecord *tr in tracksToRender) {
            [self writeRenderedArtworkToDiskForRecord:tr rawData:finalRaw];
        }
    }
    return removedTrackIds;
}

- (NSArray<NSNumber *> *)removeAlbumId:(int64_t)albumId deleteTracks:(BOOL)deleteTracks {
    __block NSMutableArray<NSNumber *> *removedTrackIds = [NSMutableArray array];
    dispatch_sync(_q, ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSIndexSet *idxs = [self->_albums indexesOfObjectsPassingTest:^BOOL(LLAlbumRecord *a, NSUInteger idx, BOOL *stop) {
            return a.albumId == albumId;
        }];
        [idxs enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL *stop) {
            LLAlbumRecord *a = self->_albums[idx];
            NSString *ap = [self artworkPathForAlbum:a];
            if (ap) [fm removeItemAtPath:ap error:nil];
            [fm removeItemAtPath:[self renderedArtworkPathForAlbumId:a.albumId] error:nil];
            if (deleteTracks) {
                for (NSNumber *tn in a.trackIds) {
                    [removedTrackIds addObject:tn];
                    int64_t tid = tn.longLongValue;
                    NSIndexSet *tIdxs = [self->_tracks indexesOfObjectsPassingTest:^BOOL(LLTrackRecord *r, NSUInteger i2, BOOL *s2) {
                        return r.trackId == tid;
                    }];
                    [tIdxs enumerateIndexesUsingBlock:^(NSUInteger i2, BOOL *s2) {
                        LLTrackRecord *r = self->_tracks[i2];
                        [fm removeItemAtPath:[self audioPathForRecord:r] error:nil];
                        NSString *tap = [self artworkPathForRecord:r];
                        if (tap) [fm removeItemAtPath:tap error:nil];
                        [fm removeItemAtPath:[self renderedArtworkPathForTrackId:r.trackId] error:nil];
                        [fm removeItemAtPath:[self waveformPathForTrackId:r.trackId] error:nil];
                    }];
                    [self->_tracks removeObjectsAtIndexes:tIdxs];
                }
            }
        }];
        [self->_albums removeObjectsAtIndexes:idxs];
        [self saveToDiskLocked];
        [self saveAlbumsToDiskLocked];
    });
    return removedTrackIds;
}

@end

static int64_t gLLPendingLocalAlbumId = 0;
static CFAbsoluteTime gLLPendingLocalAlbumTime = 0;
static CFAbsoluteTime gLLLastStationOrExternalTime = 0;
static const void *kLLAssocLocalAlbumIdKey = &kLLAssocLocalAlbumIdKey;

#pragma mark - NSURLProtocol: Direct Zero-Latency Local Artwork Delivery for Kingfisher & URLSession

@interface LLArtworkURLProtocol : NSURLProtocol
@end

@implementation LLArtworkURLProtocol

+ (BOOL)ll_matchesURL:(NSURL *)url {
    if (!url) return NO;
    NSString *abs = url.absoluteString;
    if ([abs containsString:@"artworks-local"]) return YES;
    if ([url.host isEqualToString:@"127.0.0.1"] && url.port.unsignedShortValue == kLLServerPort && [url.path hasPrefix:@"/art/"]) return YES;
    return NO;
}

+ (BOOL)ll_isLocalLikeAPIRequest:(NSURLRequest *)req {
    NSURL *url = req.URL;
    if (!url) return NO;
    NSString *method = req.HTTPMethod.uppercaseString ?: @"GET";
    if (!([method isEqualToString:@"DELETE"] || [method isEqualToString:@"PUT"] || [method isEqualToString:@"POST"])) return NO;
    NSString *host = url.host.lowercaseString ?: @"";
    if (![host containsString:@"soundcloud.com"]) return NO;
    NSString *abs = url.absoluteString ?: @"";
    if (([abs containsString:@"soundcloud:tracks:9900"] || [abs containsString:@"soundcloud%3Atracks%3A9900"] || [abs containsString:@"/9900"]) &&
        ([abs.lowercaseString containsString:@"like"] || [abs.lowercaseString containsString:@"track"])) {
        return YES;
    }
    return NO;
}

+ (void)ll_observeExternalNavigationURL:(NSURL *)url {
    if (!url) return;
    NSString *abs = url.absoluteString.lowercaseString;
    if (!abs || [abs containsString:@"artworks-local"]) return;
    if ([abs containsString:@"system-playlists"] ||
        [abs containsString:@"track-stations"] ||
        [abs containsString:@"artist-stations"] ||
        [abs containsString:@"/stations/"] ||
        [abs containsString:@"/stations?"]) {
        gLLPendingLocalAlbumId = 0;
        gLLPendingLocalAlbumTime = 0;
        gLLLastStationOrExternalTime = CFAbsoluteTimeGetCurrent();
    }
}

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    [self ll_observeExternalNavigationURL:request.URL];
    return [self ll_matchesURL:request.URL] || [self ll_isLocalLikeAPIRequest:request];
}

+ (BOOL)canInitWithTask:(NSURLSessionTask *)task {
    [self ll_observeExternalNavigationURL:task.currentRequest.URL];
    [self ll_observeExternalNavigationURL:task.originalRequest.URL];
    return [self ll_matchesURL:task.currentRequest.URL] ||
           [self ll_matchesURL:task.originalRequest.URL] ||
           [self ll_isLocalLikeAPIRequest:task.currentRequest] ||
           [self ll_isLocalLikeAPIRequest:task.originalRequest];
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

- (void)startLoading {
    NSURL *url = self.request.URL;
    NSString *abs = url.absoluteString ?: @"";

    if ([LLArtworkURLProtocol ll_isLocalLikeAPIRequest:self.request]) {
        LLLog(@"URLProtocol intercepted local like/unlike API %@ %@", self.request.HTTPMethod, abs);
        NSData *okBody = [@"{}" dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *hdrs = @{
            @"Content-Type": @"application/json",
            @"Content-Length": [NSString stringWithFormat:@"%lu", (unsigned long)okBody.length],
        };
        NSHTTPURLResponse *resp = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:hdrs];
        [self.client URLProtocol:self didReceiveResponse:resp cacheStoragePolicy:NSURLCacheStorageNotAllowed];
        [self.client URLProtocol:self didLoadData:okBody];
        [self.client URLProtocolDidFinishLoading:self];
        return;
    }

    NSData *jpg = nil;

    NSRange ar = [abs rangeOfString:@"artworks-localalbum"];
    if (ar.location != NSNotFound) {
        NSString *after = [abs substringFromIndex:ar.location + ar.length];
        NSString *digits = [[[[after componentsSeparatedByString:@"v"].firstObject componentsSeparatedByString:@"-"].firstObject componentsSeparatedByString:@"_"].firstObject componentsSeparatedByString:@"."].firstObject;
        int64_t aid = [digits longLongValue];
        jpg = [[LLStore shared] preRenderedArtworkBytesForAlbumId:aid];
        LLLog(@"URLProtocol served album artwork aid=%lld (%lu bytes) for %@", aid, (unsigned long)jpg.length, abs);
    } else {
        int64_t tid = 0;
        NSRange r = [abs rangeOfString:@"artworks-local"];
        if (r.location != NSNotFound) {
            NSString *after = [abs substringFromIndex:r.location + r.length];
            NSString *digits = [[[[after componentsSeparatedByString:@"v"].firstObject componentsSeparatedByString:@"-"].firstObject componentsSeparatedByString:@"_"].firstObject componentsSeparatedByString:@"."].firstObject;
            tid = [digits longLongValue];
        } else if ([url.path hasPrefix:@"/art/album_"]) {
            NSString *tail = [url.path substringFromIndex:@"/art/album_".length];
            NSString *digits = [[[[tail componentsSeparatedByString:@"v"].firstObject componentsSeparatedByString:@"_"].firstObject componentsSeparatedByString:@"-"].firstObject componentsSeparatedByString:@"."].firstObject;
            jpg = [[LLStore shared] preRenderedArtworkBytesForAlbumId:[digits longLongValue]];
        } else if ([url.path hasPrefix:@"/art/"]) {
            NSString *tail = [url.path substringFromIndex:@"/art/".length];
            NSString *digits = [[[[tail componentsSeparatedByString:@"v"].firstObject componentsSeparatedByString:@"_"].firstObject componentsSeparatedByString:@"-"].firstObject componentsSeparatedByString:@"."].firstObject;
            tid = [digits longLongValue];
        }
        if (!jpg) {
            jpg = [[LLStore shared] preRenderedArtworkBytesForTrackId:tid];
            LLLog(@"URLProtocol served track artwork tid=%lld (%lu bytes) for %@", tid, (unsigned long)jpg.length, abs);
        }
    }

    NSDictionary *hdrs = @{
        @"Content-Type": @"image/jpeg",
        @"Content-Length": [NSString stringWithFormat:@"%lu", (unsigned long)jpg.length],
        @"Cache-Control": @"no-cache",
    };
    NSHTTPURLResponse *resp = [[NSHTTPURLResponse alloc] initWithURL:url
                                                          statusCode:(jpg.length > 0 ? 200 : 404)
                                                         HTTPVersion:@"HTTP/1.1"
                                                        headerFields:hdrs];
    [self.client URLProtocol:self didReceiveResponse:resp cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    if (jpg.length > 0) {
        [self.client URLProtocol:self didLoadData:jpg];
    }
    [self.client URLProtocolDidFinishLoading:self];
}

- (void)stopLoading {}

@end

#pragma mark - Localhost HTTP Audio / Artwork / Waveform Server

@interface LLLocalServer : NSObject
+ (instancetype)shared;
- (void)startIfNeeded;
@end

@implementation LLLocalServer {
    int _listenFD;
    BOOL _running;
    dispatch_queue_t _acceptQueue;
    dispatch_queue_t _clientQueue;
}

+ (instancetype)shared {
    static LLLocalServer *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [LLLocalServer new]; });
    return inst;
}

- (instancetype)init {
    if ((self = [super init])) {
        _listenFD = -1;
        _acceptQueue = dispatch_queue_create("com.locallikes.http.accept", DISPATCH_QUEUE_SERIAL);
        _clientQueue = dispatch_queue_create("com.locallikes.http.client", DISPATCH_QUEUE_CONCURRENT);
        signal(SIGPIPE, SIG_IGN);
    }
    return self;
}

- (void)startIfNeeded {
    dispatch_async(_acceptQueue, ^{
        if (self->_running && self->_listenFD >= 0) return;
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        if (fd < 0) return;
        int yes = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));

        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_port = htons(kLLServerPort);
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

        if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0 || listen(fd, 32) < 0) {
            close(fd);
            return;
        }
        self->_listenFD = fd;
        self->_running = YES;
        LLLog(@"HTTP server listening on 127.0.0.1:%u", kLLServerPort);

        while (self->_running) {
            struct sockaddr_in cli;
            socklen_t clen = sizeof(cli);
            int cfd = accept(fd, (struct sockaddr *)&cli, &clen);
            if (cfd < 0) {
                if (errno == EINTR) continue;
                break;
            }
            setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
            dispatch_async(self->_clientQueue, ^{ [self handleClient:cfd]; });
        }
        close(fd);
        self->_listenFD = -1;
        self->_running = NO;
    });
}

static void ll_send_all(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = send(fd, p + sent, len - sent, 0);
        if (n <= 0) break;
        sent += (size_t)n;
    }
}

static NSString *ll_mime_for_ext(NSString *ext) {
    NSString *e = ext.lowercaseString;
    if ([e isEqualToString:@"mp3"])  return @"audio/mpeg";
    if ([e isEqualToString:@"m4a"])  return @"audio/mp4";
    if ([e isEqualToString:@"mp4"])  return @"audio/mp4";
    if ([e isEqualToString:@"aac"])  return @"audio/aac";
    if ([e isEqualToString:@"wav"])  return @"audio/wav";
    if ([e isEqualToString:@"flac"]) return @"audio/flac";
    return @"audio/mpeg";
}

- (void)sendStatus:(int)code text:(NSString *)statusText contentType:(NSString *)ct body:(NSData *)body headOnly:(BOOL)headOnly toFD:(int)fd {
    NSString *hdr = [NSString stringWithFormat:
        @"HTTP/1.1 %d %@\r\nContent-Type: %@\r\nContent-Length: %lu\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n",
        code, statusText, ct ?: @"text/plain", (unsigned long)body.length];
    NSData *hdrData = [hdr dataUsingEncoding:NSUTF8StringEncoding];
    ll_send_all(fd, hdrData.bytes, hdrData.length);
    if (!headOnly && body.length > 0) ll_send_all(fd, body.bytes, body.length);
}

- (void)streamAudioRecord:(LLTrackRecord *)rec rangeHeader:(NSString *)rangeHdr headOnly:(BOOL)headOnly toFD:(int)fd {
    NSString *path = [[LLStore shared] audioPathForRecord:rec];
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) {
        [self sendStatus:404 text:@"Not Found" contentType:@"text/plain" body:nil headOnly:headOnly toFD:fd];
        return;
    }
    unsigned long long fileSize = [fh seekToEndOfFile];
    unsigned long long start = 0;
    unsigned long long end = (fileSize > 0) ? (fileSize - 1) : 0;
    BOOL isPartial = NO;

    if (rangeHdr.length > 0 && [rangeHdr.lowercaseString hasPrefix:@"bytes="]) {
        NSString *spec = [[rangeHdr substringFromIndex:6] componentsSeparatedByString:@","].firstObject;
        NSArray *parts = [spec componentsSeparatedByString:@"-"];
        if (parts.count == 2) {
            NSString *s0 = [parts[0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            NSString *s1 = [parts[1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (s0.length > 0) {
                start = (unsigned long long)[s0 longLongValue];
                end = (s1.length > 0) ? (unsigned long long)[s1 longLongValue] : (fileSize - 1);
                isPartial = YES;
            } else if (s1.length > 0) {
                unsigned long long suffix = (unsigned long long)[s1 longLongValue];
                start = (suffix < fileSize) ? (fileSize - suffix) : 0;
                end = fileSize - 1;
                isPartial = YES;
            }
        }
    }
    if (fileSize == 0 || start >= fileSize) {
        [fh closeFile];
        [self sendStatus:416 text:@"Range Not Satisfiable" contentType:@"text/plain" body:nil headOnly:headOnly toFD:fd];
        return;
    }
    if (end >= fileSize) end = fileSize - 1;
    unsigned long long length = end - start + 1;
    NSString *mime = ll_mime_for_ext(rec.fileName.pathExtension);

    NSMutableString *hdr = [NSMutableString string];
    if (isPartial) {
        [hdr appendString:@"HTTP/1.1 206 Partial Content\r\n"];
        [hdr appendFormat:@"Content-Range: bytes %llu-%llu/%llu\r\n", start, end, fileSize];
    } else {
        [hdr appendString:@"HTTP/1.1 200 OK\r\n"];
    }
    [hdr appendFormat:@"Content-Type: %@\r\nAccept-Ranges: bytes\r\nContent-Length: %llu\r\nConnection: close\r\n\r\n", mime, length];
    NSData *hdrData = [hdr dataUsingEncoding:NSUTF8StringEncoding];
    ll_send_all(fd, hdrData.bytes, hdrData.length);

    if (!headOnly) {
        [fh seekToFileOffset:start];
        unsigned long long remaining = length;
        while (remaining > 0) {
            @autoreleasepool {
                NSData *chunk = [fh readDataOfLength:(NSUInteger)MIN(remaining, 65536ULL)];
                if (chunk.length == 0) break;
                ssize_t n = send(fd, chunk.bytes, chunk.length, 0);
                if (n <= 0) break;
                remaining -= (unsigned long long)n;
            }
        }
    }
    [fh closeFile];
}

- (void)handleClient:(int)fd {
    @autoreleasepool {
        struct timeval tv = {5, 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        char buf[4096];
        ssize_t n = recv(fd, buf, sizeof(buf) - 1, 0);
        if (n <= 0) { close(fd); return; }
        buf[n] = '\0';

        NSString *req = [NSString stringWithUTF8String:buf];
        NSArray<NSString *> *lines = [req componentsSeparatedByString:@"\r\n"];
        if (lines.count == 0) { close(fd); return; }
        NSArray<NSString *> *reqParts = [lines[0] componentsSeparatedByString:@" "];
        if (reqParts.count < 2) { close(fd); return; }

        NSString *method = reqParts[0].uppercaseString;
        BOOL headOnly = [method isEqualToString:@"HEAD"];
        NSString *rawPath = reqParts[1];
        NSRange qpos = [rawPath rangeOfString:@"?"];
        NSString *path = (qpos.location != NSNotFound) ? [rawPath substringToIndex:qpos.location] : rawPath;

        NSString *rangeHdr = nil;
        NSString *userAgent = @"";
        for (NSUInteger i = 1; i < lines.count; i++) {
            NSRange colon = [lines[i] rangeOfString:@":"];
            if (colon.location == NSNotFound) continue;
            NSString *k = [[lines[i] substringToIndex:colon.location] lowercaseString];
            NSString *v = [[lines[i] substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if ([k isEqualToString:@"range"]) rangeHdr = v;
            else if ([k isEqualToString:@"user-agent"]) userAgent = v;
        }

        if ([path isEqualToString:@"/ping"]) {
            [self sendStatus:200 text:@"OK" contentType:@"text/plain" body:[@"pong" dataUsingEncoding:NSUTF8StringEncoding] headOnly:headOnly toFD:fd];
        } else if ([path hasPrefix:@"/transcoding/"]) {
            NSString *tail = [[path substringFromIndex:@"/transcoding/".length] componentsSeparatedByString:@"."].firstObject;
            LLTrackRecord *rec = [[LLStore shared] trackWithId:[tail longLongValue]];
            if (!rec) {
                [self sendStatus:404 text:@"Not Found" contentType:@"application/json" body:[@"{}" dataUsingEncoding:NSUTF8StringEncoding] headOnly:headOnly toFD:fd];
            } else if (rangeHdr != nil || [userAgent containsString:@"AppleCoreMedia"]) {
                [self streamAudioRecord:rec rangeHeader:rangeHdr headOnly:headOnly toFD:fd];
            } else {
                NSString *audioURL = [NSString stringWithFormat:@"http://127.0.0.1:%u/audio/%@", kLLServerPort, rec.fileName];
                NSString *json = [NSString stringWithFormat:@"{\"url\":\"%@\"}", audioURL];
                [self sendStatus:200 text:@"OK" contentType:@"application/json" body:[json dataUsingEncoding:NSUTF8StringEncoding] headOnly:headOnly toFD:fd];
            }
        } else if ([path hasPrefix:@"/audio/"]) {
            NSString *tail = [[path substringFromIndex:@"/audio/".length] componentsSeparatedByString:@"."].firstObject;
            LLTrackRecord *rec = [[LLStore shared] trackWithId:[tail longLongValue]];
            if (!rec) [self sendStatus:404 text:@"Not Found" contentType:@"text/plain" body:nil headOnly:headOnly toFD:fd];
            else [self streamAudioRecord:rec rangeHeader:rangeHdr headOnly:headOnly toFD:fd];
        } else if ([path hasPrefix:@"/art/album_"]) {
            NSString *tail = [path substringFromIndex:@"/art/album_".length];
            NSString *idPart = [[[[tail componentsSeparatedByString:@"v"].firstObject componentsSeparatedByString:@"_"].firstObject componentsSeparatedByString:@"-"].firstObject componentsSeparatedByString:@"."].firstObject;
            NSData *jpg = [[LLStore shared] preRenderedArtworkBytesForAlbumId:[idPart longLongValue]];
            [self sendStatus:200 text:@"OK" contentType:@"image/jpeg" body:jpg headOnly:headOnly toFD:fd];
        } else if ([path hasPrefix:@"/art/"]) {
            NSString *tail = [path substringFromIndex:@"/art/".length];
            NSString *idPart = [[[[tail componentsSeparatedByString:@"v"].firstObject componentsSeparatedByString:@"_"].firstObject componentsSeparatedByString:@"-"].firstObject componentsSeparatedByString:@"."].firstObject;
            int64_t tid = [idPart longLongValue];
            NSData *jpg = [[LLStore shared] preRenderedArtworkBytesForTrackId:tid];
            [self sendStatus:200 text:@"OK" contentType:@"image/jpeg" body:jpg headOnly:headOnly toFD:fd];
        } else if ([path hasPrefix:@"/waveform/"]) {
            NSString *tail = [[path substringFromIndex:@"/waveform/".length] componentsSeparatedByString:@"."].firstObject;
            NSData *wf = [[LLStore shared] waveformJSONForTrackId:[tail longLongValue]];
            [self sendStatus:200 text:@"OK" contentType:@"application/json" body:wf headOnly:headOnly toFD:fd];
        } else {
            [self sendStatus:404 text:@"Not Found" contentType:@"text/plain" body:nil headOnly:headOnly toFD:fd];
        }
        close(fd);
    }
}

@end

#pragma mark - CoreData Bridge & Sync Protection

static BOOL gLLAllowLocalDelete = NO;
static BOOL gLLInternalFetch = NO;

static BOOL ll_isProtectedLocalObject(NSManagedObject *obj) {
    if (!obj) return NO;
    @try {
        NSString *name = obj.entity.name;
        if ([name isEqualToString:@"CDTrack"] || [name isEqualToString:@"CDPlayable"]) {
            NSString *urn = [obj valueForKey:@"urnString"];
            return [urn isKindOfClass:[NSString class]] && ([urn hasPrefix:kLLLocalTrackURNPrefix] || [urn hasPrefix:kLLLocalPlaylistURNPrefix]);
        }
        if ([name isEqualToString:@"CDPlaylist"]) {
            NSString *urn = [obj valueForKey:@"urnString"];
            return [urn isKindOfClass:[NSString class]] && [urn hasPrefix:kLLLocalPlaylistURNPrefix];
        }
        if ([name isEqualToString:@"CDUser"]) {
            NSString *urn = [obj valueForKey:@"urnString"];
            return [urn isKindOfClass:[NSString class]] && ([urn hasPrefix:kLLLocalUserURNPrefix] || [urn hasPrefix:kLLLocalAlbumUserPrefix]);
        }
        if ([name isEqualToString:@"CDUserLikedTrack"]) {
            NSManagedObject *tr = [obj valueForKey:@"track"];
            if (tr) {
                NSString *urn = [tr valueForKey:@"urnString"];
                return [urn isKindOfClass:[NSString class]] && [urn hasPrefix:kLLLocalTrackURNPrefix];
            }
        }
        if ([name isEqualToString:@"CDPlaylistTrack"]) {
            NSManagedObject *pl = [obj valueForKey:@"playlist"];
            if (pl) {
                NSString *urn = [pl valueForKey:@"urnString"];
                if ([urn isKindOfClass:[NSString class]] && [urn hasPrefix:kLLLocalPlaylistURNPrefix]) return YES;
            }
            NSManagedObject *tr = [obj valueForKey:@"track"];
            if (tr) {
                NSString *urn = [tr valueForKey:@"urnString"];
                if ([urn isKindOfClass:[NSString class]] && [urn hasPrefix:kLLLocalTrackURNPrefix]) return YES;
            }
        }
        if ([name isEqualToString:@"CDUserLikedPlaylist"] || [name isEqualToString:@"CDUserPostedOrLikedPlaylist"]) {
            NSManagedObject *pl = [obj valueForKey:@"playlist"];
            if (pl) {
                NSString *urn = [pl valueForKey:@"urnString"];
                return [urn isKindOfClass:[NSString class]] && [urn hasPrefix:kLLLocalPlaylistURNPrefix];
            }
        }
        if ([name isEqualToString:@"CDTranscoding"]) {
            NSString *url = [obj valueForKey:@"url"];
            return [url isKindOfClass:[NSString class]] && [url containsString:@"127.0.0.1:48921"];
        }
    } @catch (NSException *ex) {}
    return NO;
}

static void ll_safeSet(NSManagedObject *obj, NSString *key, id value) {
    if (!obj || !key) return;
    NSEntityDescription *ent = obj.entity;
    if (ent.attributesByName[key] || ent.relationshipsByName[key]) {
        @try { [obj setValue:value forKey:key]; } @catch (NSException *ex) {}
    }
}

@interface LLCoreDataBridge : NSObject
@property (nonatomic, weak) NSManagedObjectContext *mainContext;
@property (nonatomic, strong) NSPersistentStoreCoordinator *coordinator;
+ (instancetype)shared;
- (void)captureContextIfSoundCloud:(NSManagedObjectContext *)ctx;
- (void)scheduleSyncAfter:(NSTimeInterval)delay;
- (void)syncNow;
- (void)deleteTrackFromCoreData:(int64_t)trackId;
- (void)deleteAlbumFromCoreData:(int64_t)albumId removedTrackIds:(NSArray<NSNumber *> *)removedTrackIds;
@end

@implementation LLCoreDataBridge {
    BOOL _syncPending;
    BOOL _isSyncing;
}

+ (instancetype)shared {
    static LLCoreDataBridge *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [LLCoreDataBridge new]; });
    return inst;
}

- (void)captureContextIfSoundCloud:(NSManagedObjectContext *)ctx {
    if (!ctx) return;
    NSPersistentStoreCoordinator *psc = ctx.persistentStoreCoordinator;
    if (!psc || !psc.managedObjectModel.entitiesByName[@"CDUserLikedTrack"]) return;

    BOOL firstCapture = (self.coordinator == nil);
    if (firstCapture) {
        self.coordinator = psc;
        LLLog(@"Captured SoundCloud CoreData coordinator");
    }
    if (ctx.concurrencyType == NSMainQueueConcurrencyType && self.mainContext != ctx) {
        self.mainContext = ctx;
    }
    if (firstCapture) [self scheduleSyncAfter:1.0];
}

- (void)scheduleSyncAfter:(NSTimeInterval)delay {
    if (_syncPending || _isSyncing) return;
    _syncPending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self->_syncPending = NO;
        [self syncNow];
    });
}

- (NSManagedObjectContext *)workingContext {
    if (self.mainContext) return self.mainContext;
    if (self.coordinator) {
        NSManagedObjectContext *ctx = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType];
        ctx.persistentStoreCoordinator = self.coordinator;
        ctx.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy;
        self.mainContext = ctx;
        return ctx;
    }
    return nil;
}

- (NSManagedObject *)findCurrentUserInContext:(NSManagedObjectContext *)ctx {
    @try {
        NSFetchRequest *req = [NSFetchRequest fetchRequestWithEntityName:@"CDYou"];
        req.fetchLimit = 1;
        NSManagedObject *you = [ctx executeFetchRequest:req error:nil].firstObject;
        if (you) {
            NSManagedObject *u = [you valueForKey:@"user"];
            if (u) return u;
        }
    } @catch (NSException *ex) {}
    @try {
        NSFetchRequest *req = [NSFetchRequest fetchRequestWithEntityName:@"CDUserLikedTrack"];
        req.fetchLimit = 1;
        NSManagedObject *lt = [ctx executeFetchRequest:req error:nil].firstObject;
        if (lt) {
            NSManagedObject *u = [lt valueForKey:@"user"];
            if (u) return u;
        }
    } @catch (NSException *ex) {}
    return nil;
}

- (NSDictionary *)sampleRealTrackDefaultsInContext:(NSManagedObjectContext *)ctx {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:@{
        @"policy": @"ALLOW",
        @"trackState": @"FINISHED",
        @"monetizationModel": @"NOT_APPLICABLE",
        @"sharing": @"private",
        @"trackShareAccess": @"PUBLIC",
        @"artSuffix": @"-{size}.jpg",
    }];
    @try {
        NSFetchRequest *req = [NSFetchRequest fetchRequestWithEntityName:@"CDUserLikedTrack"];
        req.fetchLimit = 8;
        for (NSManagedObject *lt in [ctx executeFetchRequest:req error:nil]) {
            NSManagedObject *tr = [lt valueForKey:@"track"];
            if (!tr) continue;
            NSString *urn = [tr valueForKey:@"urnString"];
            if ([urn hasPrefix:kLLLocalTrackURNPrefix]) continue;
            for (NSString *k in @[@"policy", @"trackState", @"monetizationModel", @"trackShareAccess"]) {
                id v = [tr valueForKey:k];
                if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) d[k] = v;
            }
            NSString *realArt = [tr valueForKey:@"artworkUrlTemplate"];
            if ([realArt isKindOfClass:[NSString class]] && realArt.length > 0) {
                LLLog(@"Sample real track artworkUrlTemplate: %@", realArt);
                if ([realArt containsString:@"{size}"]) d[@"artSuffix"] = @"-{size}.jpg";
                else if ([realArt hasSuffix:@"-large.jpg"]) d[@"artSuffix"] = @"-large.jpg";
                else if ([realArt hasSuffix:@"-t500x500.jpg"]) d[@"artSuffix"] = @"-t500x500.jpg";
                break;
            }
        }
    } @catch (NSException *ex) {}
    return d;
}

- (void)syncNow {
    NSArray<LLTrackRecord *> *records = [[LLStore shared] allTracks];
    NSArray<LLAlbumRecord *> *albums = [[LLStore shared] allAlbums];
    if (records.count == 0 && albums.count == 0) return;
    NSManagedObjectContext *ctx = [self workingContext];
    if (!ctx || _isSyncing) return;
    _isSyncing = YES;

    [ctx performBlock:^{
        gLLInternalFetch = YES;
        @try {
            NSManagedObject *currentUser = [self findCurrentUserInContext:ctx];
            if (!currentUser) { gLLInternalFetch = NO; self->_isSyncing = NO; return; }
            NSDictionary *defaults = [self sampleRealTrackDefaultsInContext:ctx];
            NSString *artSuffix = defaults[@"artSuffix"] ?: @"-{size}.jpg";
            NSDate *farFuture = [NSDate dateWithTimeIntervalSinceNow:86400.0 * 3650.0];
            BOOL changed = NO;

            // Sample real album contentType if available (fallback "PLAYLIST")
            NSString *realPlaylistContentType = @"PLAYLIST";
            @try {
                NSFetchRequest *plSampleReq = [NSFetchRequest fetchRequestWithEntityName:@"CDPlaylist"];
                plSampleReq.predicate = [NSPredicate predicateWithFormat:@"isRelease == YES AND NOT (urnString BEGINSWITH %@)", kLLLocalPlaylistURNPrefix];
                plSampleReq.fetchLimit = 3;
                for (NSManagedObject *sp in [ctx executeFetchRequest:plSampleReq error:nil]) {
                    NSString *ct = [sp valueForKey:@"contentType"];
                    if ([ct isKindOfClass:[NSString class]] && ct.length > 0) {
                        realPlaylistContentType = ct;
                        break;
                    }
                }
            } @catch (NSException *ex) {}

            NSMutableDictionary<NSNumber *, NSManagedObject *> *cdTracksById = [NSMutableDictionary dictionary];

            for (LLTrackRecord *rec in records) {
                NSFetchRequest *tReq = [NSFetchRequest fetchRequestWithEntityName:@"CDTrack"];
                tReq.predicate = [NSPredicate predicateWithFormat:@"urnString == %@", rec.urn];
                tReq.fetchLimit = 1;
                NSManagedObject *cdTrack = [ctx executeFetchRequest:tReq error:nil].firstObject;

                NSString *artistUrn = [NSString stringWithFormat:@"%@%lld", kLLLocalUserURNPrefix, rec.trackId];
                NSFetchRequest *uReq = [NSFetchRequest fetchRequestWithEntityName:@"CDUser"];
                uReq.predicate = [NSPredicate predicateWithFormat:@"urnString == %@", artistUrn];
                uReq.fetchLimit = 1;
                NSManagedObject *artistUser = [ctx executeFetchRequest:uReq error:nil].firstObject;
                if (!artistUser) {
                    artistUser = [NSEntityDescription insertNewObjectForEntityForName:@"CDUser" inManagedObjectContext:ctx];
                    ll_safeSet(artistUser, @"urnString", artistUrn);
                    ll_safeSet(artistUser, @"permalink", [NSString stringWithFormat:@"local-%lld", rec.trackId]);
                    changed = YES;
                }
                if (![[artistUser valueForKey:@"name"] isEqualToString:rec.artist]) {
                    ll_safeSet(artistUser, @"name", rec.artist);
                    changed = YES;
                }

                // Exact SoundCloud CDN format matched from real tracks + intercepted by LLArtworkURLProtocol!
                NSString *artTemplate = [NSString stringWithFormat:@"https://i1.sndcdn.com/artworks-local%lldv%lld%@", rec.trackId, rec.artworkRev, artSuffix];
                if (![[artistUser valueForKey:@"avatarUrlTemplate"] isEqualToString:artTemplate]) {
                    ll_safeSet(artistUser, @"avatarUrlTemplate", artTemplate);
                    changed = YES;
                }

                NSDate *addedDate = [NSDate dateWithTimeIntervalSince1970:rec.addedAt > 0 ? rec.addedAt : [[NSDate date] timeIntervalSince1970]];
                NSString *streamURL = [NSString stringWithFormat:@"http://127.0.0.1:%u/audio/%@", kLLServerPort, rec.fileName];
                NSString *transURL  = [NSString stringWithFormat:@"http://127.0.0.1:%u/transcoding/%lld", kLLServerPort, rec.trackId];
                NSString *wfURL     = [NSString stringWithFormat:@"http://127.0.0.1:%u/waveform/%lld.json", kLLServerPort, rec.trackId];

                if (!cdTrack) {
                    cdTrack = [NSEntityDescription insertNewObjectForEntityForName:@"CDTrack" inManagedObjectContext:ctx];
                    ll_safeSet(cdTrack, @"urnString", rec.urn);
                    ll_safeSet(cdTrack, @"createdAt", addedDate);
                    ll_safeSet(cdTrack, @"publishedAt", addedDate);
                    ll_safeSet(cdTrack, @"permalink", [NSString stringWithFormat:@"local-track-%lld", rec.trackId]);
                    changed = YES;
                }

                NSString *dispTitle = [rec displayTitle];
                if (![[cdTrack valueForKey:@"title"] isEqualToString:dispTitle]) {
                    ll_safeSet(cdTrack, @"title", dispTitle);
                    changed = YES;
                }
                if (![[cdTrack valueForKey:@"artworkUrlTemplate"] isEqualToString:artTemplate]) {
                    ll_safeSet(cdTrack, @"artworkUrlTemplate", artTemplate);
                    changed = YES;
                }
                if (![[cdTrack valueForKey:@"preferredArtistName"] isEqualToString:rec.artist]) {
                    ll_safeSet(cdTrack, @"preferredArtistName", rec.artist);
                    changed = YES;
                }
                ll_safeSet(cdTrack, @"user", artistUser);
                ll_safeSet(cdTrack, @"waveformPointsUrl", wfURL);
                ll_safeSet(cdTrack, @"streamUrl", streamURL);
                ll_safeSet(cdTrack, @"fullDurationInMs", @(rec.durationMs));
                ll_safeSet(cdTrack, @"snipDurationInMs", @(rec.durationMs));
                ll_safeSet(cdTrack, @"cacheValidUntil", farFuture);
                ll_safeSet(cdTrack, @"availableUntil", farFuture);
                ll_safeSet(cdTrack, @"blocked", @NO);
                ll_safeSet(cdTrack, @"snipped", @NO);
                ll_safeSet(cdTrack, @"syncable", @YES);
                ll_safeSet(cdTrack, @"commentable", @NO);
                ll_safeSet(cdTrack, @"displayStats", @NO);
                ll_safeSet(cdTrack, @"subHighTier", @NO);
                ll_safeSet(cdTrack, @"subMidTier", @NO);
                ll_safeSet(cdTrack, @"monetizable", @NO);
                ll_safeSet(cdTrack, @"policy", defaults[@"policy"]);
                ll_safeSet(cdTrack, @"trackState", defaults[@"trackState"]);
                ll_safeSet(cdTrack, @"monetizationModel", defaults[@"monetizationModel"]);
                ll_safeSet(cdTrack, @"sharing", @"private");
                ll_safeSet(cdTrack, @"trackShareAccess", defaults[@"trackShareAccess"]);
                ll_safeSet(cdTrack, @"trackDescription", LLStr(@"Локальный трек", @"Local track"));

                NSSet *existingTrans = [cdTrack valueForKey:@"transcodings"];
                if (existingTrans.count == 0) {
                    NSManagedObject *tr = [NSEntityDescription insertNewObjectForEntityForName:@"CDTranscoding" inManagedObjectContext:ctx];
                    NSString *ext = rec.fileName.pathExtension.lowercaseString;
                    BOOL isM4A = [ext isEqualToString:@"m4a"] || [ext isEqualToString:@"mp4"] || [ext isEqualToString:@"aac"];
                    ll_safeSet(tr, @"url", transURL);
                    ll_safeSet(tr, @"protocol", @"progressive");
                    ll_safeSet(tr, @"mimeType", isM4A ? @"audio/mp4; codecs=\"mp4a.40.2\"" : @"audio/mpeg");
                    ll_safeSet(tr, @"preset", isM4A ? @"aac_160k" : @"mp3_0_1");
                    ll_safeSet(tr, @"quality", @"sq");
                    ll_safeSet(tr, @"duration", @(rec.durationMs));
                    ll_safeSet(tr, @"fileSize", @(rec.fileSize));
                    ll_safeSet(tr, @"snipped", @NO);
                    ll_safeSet(tr, @"track", cdTrack);
                    changed = YES;
                }

                cdTracksById[@(rec.trackId)] = cdTrack;

                NSFetchRequest *lReq = [NSFetchRequest fetchRequestWithEntityName:@"CDUserLikedTrack"];
                lReq.predicate = [NSPredicate predicateWithFormat:@"user == %@ AND track == %@", currentUser, cdTrack];
                lReq.fetchLimit = 1;
                NSManagedObject *liked = [ctx executeFetchRequest:lReq error:nil].firstObject;
                if (rec.inLikes) {
                    if (!liked) {
                        liked = [NSEntityDescription insertNewObjectForEntityForName:@"CDUserLikedTrack" inManagedObjectContext:ctx];
                        ll_safeSet(liked, @"user", currentUser);
                        ll_safeSet(liked, @"track", cdTrack);
                        ll_safeSet(liked, @"createdAt", addedDate);
                        changed = YES;
                    }
                } else if (liked) {
                    gLLAllowLocalDelete = YES;
                    [ctx deleteObject:liked];
                    gLLAllowLocalDelete = NO;
                    changed = YES;
                }
            }

            // Sync local albums into CDPlaylist + CDPlaylistTrack + CDUserPostedOrLikedPlaylist + CDUserLikedPlaylist
            for (LLAlbumRecord *alb in albums) {
                NSMutableArray<NSManagedObject *> *orderedCDTracks = [NSMutableArray array];
                int64_t totalDurMs = 0;
                for (NSNumber *tn in alb.trackIds) {
                    NSManagedObject *ct = cdTracksById[tn];
                    LLTrackRecord *trRec = [[LLStore shared] trackWithId:tn.longLongValue];
                    if (ct && trRec) {
                        [orderedCDTracks addObject:ct];
                        totalDurMs += trRec.durationMs;
                    }
                }
                if (orderedCDTracks.count == 0) continue;

                NSString *albArtistUrn = [NSString stringWithFormat:@"%@%lld", kLLLocalAlbumUserPrefix, alb.albumId];
                NSFetchRequest *auReq = [NSFetchRequest fetchRequestWithEntityName:@"CDUser"];
                auReq.predicate = [NSPredicate predicateWithFormat:@"urnString == %@", albArtistUrn];
                auReq.fetchLimit = 1;
                NSManagedObject *albArtistUser = [ctx executeFetchRequest:auReq error:nil].firstObject;
                if (!albArtistUser) {
                    albArtistUser = [NSEntityDescription insertNewObjectForEntityForName:@"CDUser" inManagedObjectContext:ctx];
                    ll_safeSet(albArtistUser, @"urnString", albArtistUrn);
                    ll_safeSet(albArtistUser, @"permalink", [NSString stringWithFormat:@"local-artist-%lld", alb.albumId]);
                    changed = YES;
                }
                if (![[albArtistUser valueForKey:@"name"] isEqualToString:alb.artist]) {
                    ll_safeSet(albArtistUser, @"name", alb.artist);
                    changed = YES;
                }

                NSString *albArtTemplate = [NSString stringWithFormat:@"https://i1.sndcdn.com/artworks-localalbum%lldv%lld%@", alb.albumId, alb.artworkRev, artSuffix];
                if (![[albArtistUser valueForKey:@"avatarUrlTemplate"] isEqualToString:albArtTemplate]) {
                    ll_safeSet(albArtistUser, @"avatarUrlTemplate", albArtTemplate);
                    changed = YES;
                }

                NSFetchRequest *pReq = [NSFetchRequest fetchRequestWithEntityName:@"CDPlaylist"];
                pReq.predicate = [NSPredicate predicateWithFormat:@"urnString == %@", alb.urn];
                pReq.fetchLimit = 1;
                NSManagedObject *cdPl = [ctx executeFetchRequest:pReq error:nil].firstObject;
                NSDate *addedDate = [NSDate dateWithTimeIntervalSince1970:alb.addedAt > 0 ? alb.addedAt : [[NSDate date] timeIntervalSince1970]];

                if (!cdPl) {
                    cdPl = [NSEntityDescription insertNewObjectForEntityForName:@"CDPlaylist" inManagedObjectContext:ctx];
                    ll_safeSet(cdPl, @"urnString", alb.urn);
                    ll_safeSet(cdPl, @"createdAt", addedDate);
                    ll_safeSet(cdPl, @"releaseDate", addedDate);
                    ll_safeSet(cdPl, @"playlistUpdatedAt", addedDate);
                    ll_safeSet(cdPl, @"permalink", [NSString stringWithFormat:@"local-album-%lld", alb.albumId]);
                    changed = YES;
                }

                NSString *albTitle = [alb displayTitle];
                if (![[cdPl valueForKey:@"title"] isEqualToString:albTitle]) {
                    ll_safeSet(cdPl, @"title", albTitle);
                    changed = YES;
                }
                if (![[cdPl valueForKey:@"artworkUrlTemplate"] isEqualToString:albArtTemplate]) {
                    ll_safeSet(cdPl, @"artworkUrlTemplate", albArtTemplate);
                    changed = YES;
                }
                NSString *relType = alb.releaseType.length > 0 ? alb.releaseType : @"album";
                if (![[cdPl valueForKey:@"releaseSetType"] isEqualToString:relType]) {
                    ll_safeSet(cdPl, @"releaseSetType", relType);
                    changed = YES;
                }
                ll_safeSet(cdPl, @"user", albArtistUser);
                ll_safeSet(cdPl, @"isRelease", @YES);
                ll_safeSet(cdPl, @"isSystemPlaylist", @NO);
                ll_safeSet(cdPl, @"isExplicit", @NO);
                ll_safeSet(cdPl, @"contentType", realPlaylistContentType);
                ll_safeSet(cdPl, @"sharing", @"private");
                ll_safeSet(cdPl, @"playlistDescription", LLStr(@"Локальный альбом", @"Local album"));
                ll_safeSet(cdPl, @"durationInMs", @(totalDurMs));
                ll_safeSet(cdPl, @"trackCount", @(orderedCDTracks.count));
                ll_safeSet(cdPl, @"numberOfNonblockedLoadedTracks", @(orderedCDTracks.count));
                ll_safeSet(cdPl, @"cacheValidUntil", farFuture);
                ll_safeSet(cdPl, @"availableUntil", farFuture);

                // Sync CDPlaylistTrack ordered rows
                NSFetchRequest *ptReq = [NSFetchRequest fetchRequestWithEntityName:@"CDPlaylistTrack"];
                ptReq.predicate = [NSPredicate predicateWithFormat:@"playlist == %@", cdPl];
                ptReq.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"index" ascending:YES]];
                NSArray<NSManagedObject *> *existingPTs = [ctx executeFetchRequest:ptReq error:nil] ?: @[];

                BOOL tracksMatch = (existingPTs.count == orderedCDTracks.count);
                if (tracksMatch) {
                    for (NSUInteger i = 0; i < existingPTs.count; i++) {
                        NSManagedObject *pt = existingPTs[i];
                        if ([pt valueForKey:@"track"] != orderedCDTracks[i] || [[pt valueForKey:@"index"] integerValue] != (NSInteger)i) {
                            tracksMatch = NO;
                            break;
                        }
                    }
                }
                if (!tracksMatch) {
                    gLLAllowLocalDelete = YES;
                    for (NSManagedObject *oldPT in existingPTs) [ctx deleteObject:oldPT];
                    gLLAllowLocalDelete = NO;
                    for (NSUInteger i = 0; i < orderedCDTracks.count; i++) {
                        NSManagedObject *pt = [NSEntityDescription insertNewObjectForEntityForName:@"CDPlaylistTrack" inManagedObjectContext:ctx];
                        ll_safeSet(pt, @"playlist", cdPl);
                        ll_safeSet(pt, @"track", orderedCDTracks[i]);
                        ll_safeSet(pt, @"index", @((int64_t)i));
                    }
                    changed = YES;
                }

                // Ensure CDUserPostedOrLikedPlaylist (used by AlbumLibrary & PlaylistLibrary)
                NSFetchRequest *uplReq = [NSFetchRequest fetchRequestWithEntityName:@"CDUserPostedOrLikedPlaylist"];
                uplReq.predicate = [NSPredicate predicateWithFormat:@"user == %@ AND playlist == %@", currentUser, cdPl];
                uplReq.fetchLimit = 1;
                if (![ctx executeFetchRequest:uplReq error:nil].firstObject) {
                    NSManagedObject *upl = [NSEntityDescription insertNewObjectForEntityForName:@"CDUserPostedOrLikedPlaylist" inManagedObjectContext:ctx];
                    ll_safeSet(upl, @"user", currentUser);
                    ll_safeSet(upl, @"playlist", cdPl);
                    ll_safeSet(upl, @"liked", @YES);
                    ll_safeSet(upl, @"createdAt", addedDate);
                    ll_safeSet(upl, @"index", @0);
                    changed = YES;
                }

                // Ensure CDUserLikedPlaylist
                NSFetchRequest *lpReq = [NSFetchRequest fetchRequestWithEntityName:@"CDUserLikedPlaylist"];
                lpReq.predicate = [NSPredicate predicateWithFormat:@"user == %@ AND playlist == %@", currentUser, cdPl];
                lpReq.fetchLimit = 1;
                if (![ctx executeFetchRequest:lpReq error:nil].firstObject) {
                    NSManagedObject *lp = [NSEntityDescription insertNewObjectForEntityForName:@"CDUserLikedPlaylist" inManagedObjectContext:ctx];
                    ll_safeSet(lp, @"user", currentUser);
                    ll_safeSet(lp, @"playlist", cdPl);
                    ll_safeSet(lp, @"createdAt", addedDate);
                    changed = YES;
                }
            }

            if (changed && ctx.hasChanges) {
                NSError *saveErr = nil;
                if (![ctx save:&saveErr]) LLLog(@"CoreData save error: %@", saveErr);
                else LLLog(@"CoreData synced (%lu tracks, %lu albums)", (unsigned long)records.count, (unsigned long)albums.count);
            }
        } @catch (NSException *ex) {
            LLLog(@"syncNow exc: %@", ex.reason);
        }
        gLLInternalFetch = NO;
        self->_isSyncing = NO;
    }];
}

- (void)deleteTrackFromCoreData:(int64_t)trackId {
    NSManagedObjectContext *ctx = [self workingContext];
    if (!ctx) return;
    NSString *urn = [NSString stringWithFormat:@"soundcloud:tracks:%lld", trackId];
    NSString *artistUrn = [NSString stringWithFormat:@"%@%lld", kLLLocalUserURNPrefix, trackId];

    [ctx performBlock:^{
        gLLAllowLocalDelete = YES;
        gLLInternalFetch = YES;
        @try {
            NSFetchRequest *tReq = [NSFetchRequest fetchRequestWithEntityName:@"CDTrack"];
            tReq.predicate = [NSPredicate predicateWithFormat:@"urnString == %@", urn];
            for (NSManagedObject *tr in [ctx executeFetchRequest:tReq error:nil]) {
                NSFetchRequest *lReq = [NSFetchRequest fetchRequestWithEntityName:@"CDUserLikedTrack"];
                lReq.predicate = [NSPredicate predicateWithFormat:@"track == %@", tr];
                for (NSManagedObject *lt in [ctx executeFetchRequest:lReq error:nil]) [ctx deleteObject:lt];
                NSFetchRequest *ptReq = [NSFetchRequest fetchRequestWithEntityName:@"CDPlaylistTrack"];
                ptReq.predicate = [NSPredicate predicateWithFormat:@"track == %@", tr];
                for (NSManagedObject *pt in [ctx executeFetchRequest:ptReq error:nil]) [ctx deleteObject:pt];
                for (NSManagedObject *tc in [[tr valueForKey:@"transcodings"] copy]) [ctx deleteObject:tc];
                [ctx deleteObject:tr];
            }
            NSFetchRequest *uReq = [NSFetchRequest fetchRequestWithEntityName:@"CDUser"];
            uReq.predicate = [NSPredicate predicateWithFormat:@"urnString == %@", artistUrn];
            for (NSManagedObject *u in [ctx executeFetchRequest:uReq error:nil]) [ctx deleteObject:u];
            [ctx save:nil];
        } @catch (NSException *ex) {}
        gLLInternalFetch = NO;
        gLLAllowLocalDelete = NO;
    }];
}

- (void)deleteAlbumFromCoreData:(int64_t)albumId removedTrackIds:(NSArray<NSNumber *> *)removedTrackIds {
    NSManagedObjectContext *ctx = [self workingContext];
    if (!ctx) return;
    NSString *plUrn = [NSString stringWithFormat:@"soundcloud:playlists:%lld", albumId];
    NSString *albArtistUrn = [NSString stringWithFormat:@"%@%lld", kLLLocalAlbumUserPrefix, albumId];

    [ctx performBlock:^{
        gLLAllowLocalDelete = YES;
        gLLInternalFetch = YES;
        @try {
            NSFetchRequest *pReq = [NSFetchRequest fetchRequestWithEntityName:@"CDPlaylist"];
            pReq.predicate = [NSPredicate predicateWithFormat:@"urnString == %@", plUrn];
            for (NSManagedObject *pl in [ctx executeFetchRequest:pReq error:nil]) {
                NSFetchRequest *uplReq = [NSFetchRequest fetchRequestWithEntityName:@"CDUserPostedOrLikedPlaylist"];
                uplReq.predicate = [NSPredicate predicateWithFormat:@"playlist == %@", pl];
                for (NSManagedObject *o in [ctx executeFetchRequest:uplReq error:nil]) [ctx deleteObject:o];

                NSFetchRequest *lpReq = [NSFetchRequest fetchRequestWithEntityName:@"CDUserLikedPlaylist"];
                lpReq.predicate = [NSPredicate predicateWithFormat:@"playlist == %@", pl];
                for (NSManagedObject *o in [ctx executeFetchRequest:lpReq error:nil]) [ctx deleteObject:o];

                NSFetchRequest *ptReq = [NSFetchRequest fetchRequestWithEntityName:@"CDPlaylistTrack"];
                ptReq.predicate = [NSPredicate predicateWithFormat:@"playlist == %@", pl];
                for (NSManagedObject *o in [ctx executeFetchRequest:ptReq error:nil]) [ctx deleteObject:o];

                [ctx deleteObject:pl];
            }
            NSFetchRequest *auReq = [NSFetchRequest fetchRequestWithEntityName:@"CDUser"];
            auReq.predicate = [NSPredicate predicateWithFormat:@"urnString == %@", albArtistUrn];
            for (NSManagedObject *u in [ctx executeFetchRequest:auReq error:nil]) [ctx deleteObject:u];

            for (NSNumber *tn in removedTrackIds) {
                int64_t tid = tn.longLongValue;
                NSString *tUrn = [NSString stringWithFormat:@"soundcloud:tracks:%lld", tid];
                NSString *tuUrn = [NSString stringWithFormat:@"%@%lld", kLLLocalUserURNPrefix, tid];
                NSFetchRequest *tReq = [NSFetchRequest fetchRequestWithEntityName:@"CDTrack"];
                tReq.predicate = [NSPredicate predicateWithFormat:@"urnString == %@", tUrn];
                for (NSManagedObject *tr in [ctx executeFetchRequest:tReq error:nil]) {
                    NSFetchRequest *lReq = [NSFetchRequest fetchRequestWithEntityName:@"CDUserLikedTrack"];
                    lReq.predicate = [NSPredicate predicateWithFormat:@"track == %@", tr];
                    for (NSManagedObject *lt in [ctx executeFetchRequest:lReq error:nil]) [ctx deleteObject:lt];
                    NSFetchRequest *ptReq = [NSFetchRequest fetchRequestWithEntityName:@"CDPlaylistTrack"];
                    ptReq.predicate = [NSPredicate predicateWithFormat:@"track == %@", tr];
                    for (NSManagedObject *pt in [ctx executeFetchRequest:ptReq error:nil]) [ctx deleteObject:pt];
                    for (NSManagedObject *tc in [[tr valueForKey:@"transcodings"] copy]) [ctx deleteObject:tc];
                    [ctx deleteObject:tr];
                }
                NSFetchRequest *uReq = [NSFetchRequest fetchRequestWithEntityName:@"CDUser"];
                uReq.predicate = [NSPredicate predicateWithFormat:@"urnString == %@", tuUrn];
                for (NSManagedObject *u in [ctx executeFetchRequest:uReq error:nil]) [ctx deleteObject:u];
            }
            [ctx save:nil];
        } @catch (NSException *ex) {}
        gLLInternalFetch = NO;
        gLLAllowLocalDelete = NO;
    }];
}

@end

#pragma mark - Sleek Add / Edit Track Sheet

@interface LLTrackEditorViewController : UIViewController <UITextFieldDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate>
@property (nonatomic, strong) NSURL *sourceAudioURL;
@property (nonatomic, strong) LLTrackRecord *editingRecord;
@property (nonatomic, copy) NSString *initialTitle;
@property (nonatomic, copy) NSString *initialArtist;
@property (nonatomic, copy) NSString *initialBadge;
@property (nonatomic, assign) BOOL initialShowCoverBadge;
@property (nonatomic, strong) NSData *initialArtworkData;
@property (nonatomic, copy) NSString *metaSubtitle;
@property (nonatomic, copy) void (^onComplete)(void);
@end

@implementation LLTrackEditorViewController {
    UIImageView *_coverView;
    UITextField *_titleField;
    UITextField *_artistField;
    UILabel *_previewBadgeLabel;
    UISegmentedControl *_badgeSegment;
    UISwitch *_coverBadgeSwitch;
    NSData *_selectedArtworkData;
    BOOL _artworkCleared;
    NSArray<NSString *> *_badgeValues;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = ll_bgPrimary();
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    _badgeValues = @[@"\u2913", @"\u25C6", @"\u2318", @""];
    _selectedArtworkData = self.initialArtworkData;

    UIView *grabber = [UIView new];
    grabber.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.22];
    grabber.layer.cornerRadius = 2.5;
    grabber.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:grabber];

    UIButton *cancelBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [cancelBtn setTitle:LLStr(@"Отмена", @"Cancel") forState:UIControlStateNormal];
    cancelBtn.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
    [cancelBtn setTitleColor:ll_textMuted() forState:UIControlStateNormal];
    [cancelBtn addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];
    cancelBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:cancelBtn];

    UILabel *headerLbl = [UILabel new];
    headerLbl.text = self.editingRecord ? LLStr(@"Редактировать", @"Edit Track") : LLStr(@"Новый трек", @"New Track");
    headerLbl.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    headerLbl.textColor = ll_textPrimary();
    headerLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:headerLbl];

    UIScrollView *scroll = [UIScrollView new];
    scroll.alwaysBounceVertical = YES;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    UIView *content = [UIView new];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:content];

    UIView *coverContainer = [UIView new];
    coverContainer.translatesAutoresizingMaskIntoConstraints = NO;
    coverContainer.layer.shadowColor = [UIColor blackColor].CGColor;
    coverContainer.layer.shadowOpacity = 0.55;
    coverContainer.layer.shadowRadius = 20;
    coverContainer.layer.shadowOffset = CGSizeMake(0, 10);
    [content addSubview:coverContainer];

    _coverView = [UIImageView new];
    _coverView.contentMode = UIViewContentModeScaleAspectFill;
    _coverView.clipsToBounds = YES;
    _coverView.layer.cornerRadius = 22;
    _coverView.layer.borderWidth = 0.5;
    _coverView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    _coverView.userInteractionEnabled = YES;
    _coverView.translatesAutoresizingMaskIntoConstraints = NO;
    [coverContainer addSubview:_coverView];

    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    UIVisualEffectView *pill = [[UIVisualEffectView alloc] initWithEffect:blur];
    pill.layer.cornerRadius = 13;
    pill.clipsToBounds = YES;
    pill.userInteractionEnabled = NO;
    pill.translatesAutoresizingMaskIntoConstraints = NO;
    [_coverView addSubview:pill];

    UIImageSymbolConfiguration *camCfg = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold];
    UIImageView *camIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"photo" withConfiguration:camCfg]];
    camIcon.tintColor = [UIColor colorWithWhite:0.95 alpha:1.0];
    camIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [pill.contentView addSubview:camIcon];

    UILabel *pillLbl = [UILabel new];
    pillLbl.text = LLStr(@"Обложка", @"Cover");
    pillLbl.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    pillLbl.textColor = [UIColor colorWithWhite:0.95 alpha:1.0];
    pillLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [pill.contentView addSubview:pillLbl];

    UITapGestureRecognizer *coverTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(coverTapped)];
    [_coverView addGestureRecognizer:coverTap];

    UILabel *metaLbl = [UILabel new];
    metaLbl.text = self.metaSubtitle ?: @"";
    metaLbl.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightMedium];
    metaLbl.textColor = ll_textMuted();
    metaLbl.textAlignment = NSTextAlignmentCenter;
    metaLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:metaLbl];

    UIView *fieldsCard = [UIView new];
    fieldsCard.backgroundColor = ll_bgCard();
    fieldsCard.layer.cornerRadius = 16;
    fieldsCard.layer.borderWidth = 0.5;
    fieldsCard.layer.borderColor = ll_hairline().CGColor;
    fieldsCard.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:fieldsCard];

    _previewBadgeLabel = [UILabel new];
    _previewBadgeLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
    _previewBadgeLabel.textAlignment = NSTextAlignmentCenter;
    _previewBadgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [fieldsCard addSubview:_previewBadgeLabel];

    _titleField = [UITextField new];
    _titleField.text = self.initialTitle;
    _titleField.textColor = ll_textPrimary();
    _titleField.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    _titleField.tintColor = ll_accent();
    _titleField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _titleField.returnKeyType = UIReturnKeyNext;
    _titleField.delegate = self;
    _titleField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:LLStr(@"Название трека", @"Track title") attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.38 alpha:1.0]}];
    _titleField.translatesAutoresizingMaskIntoConstraints = NO;
    [fieldsCard addSubview:_titleField];

    UIView *divider = [UIView new];
    divider.backgroundColor = ll_hairline();
    divider.translatesAutoresizingMaskIntoConstraints = NO;
    [fieldsCard addSubview:divider];

    UIImageSymbolConfiguration *personCfg = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightMedium];
    UIImageView *artistIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"person.fill" withConfiguration:personCfg]];
    artistIcon.tintColor = ll_textMuted();
    artistIcon.contentMode = UIViewContentModeScaleAspectFit;
    artistIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [fieldsCard addSubview:artistIcon];

    _artistField = [UITextField new];
    _artistField.text = self.initialArtist;
    _artistField.textColor = ll_textPrimary();
    _artistField.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
    _artistField.tintColor = ll_accent();
    _artistField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _artistField.returnKeyType = UIReturnKeyDone;
    _artistField.delegate = self;
    _artistField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:LLStr(@"Исполнитель", @"Artist") attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.38 alpha:1.0]}];
    _artistField.translatesAutoresizingMaskIntoConstraints = NO;
    [fieldsCard addSubview:_artistField];

    UIView *badgeToggleCard = [UIView new];
    badgeToggleCard.backgroundColor = ll_bgCard();
    badgeToggleCard.layer.cornerRadius = 14;
    badgeToggleCard.layer.borderWidth = 0.5;
    badgeToggleCard.layer.borderColor = ll_hairline().CGColor;
    badgeToggleCard.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:badgeToggleCard];

    UIImageSymbolConfiguration *cbCfg = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightMedium];
    UIImageView *cbIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"icloud.and.arrow.down.fill" withConfiguration:cbCfg]];
    cbIcon.tintColor = ll_accent();
    cbIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [badgeToggleCard addSubview:cbIcon];

    UILabel *cbLabel = [UILabel new];
    cbLabel.text = LLStr(@"Значок облака на обложке", @"Cloud badge on cover");
    cbLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    cbLabel.textColor = ll_textPrimary();
    cbLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [badgeToggleCard addSubview:cbLabel];

    _coverBadgeSwitch = [UISwitch new];
    _coverBadgeSwitch.on = self.initialShowCoverBadge;
    _coverBadgeSwitch.onTintColor = ll_accent();
    [_coverBadgeSwitch addTarget:self action:@selector(refreshCoverPreview) forControlEvents:UIControlEventValueChanged];
    _coverBadgeSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    [badgeToggleCard addSubview:_coverBadgeSwitch];

    UILabel *badgeTitle = [UILabel new];
    badgeTitle.text = LLStr(@"ЗНАЧОК В НАЗВАНИИ", @"TITLE BADGE");
    badgeTitle.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    badgeTitle.textColor = ll_textMuted();
    badgeTitle.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:badgeTitle];

    _badgeSegment = [[UISegmentedControl alloc] initWithItems:@[
        LLStr(@"\u2913 Файл", @"\u2913 File"),
        LLStr(@"\u25C6 Ромб", @"\u25C6 Diamond"),
        LLStr(@"\u2318 Знак", @"\u2318 Mark"),
        LLStr(@"Без значка", @"None")
    ]];
    _badgeSegment.backgroundColor = ll_bgCard();
    _badgeSegment.selectedSegmentTintColor = ll_bgElevated();
    [_badgeSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: ll_textMuted(), NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightMedium]} forState:UIControlStateNormal];
    [_badgeSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: ll_textPrimary(), NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]} forState:UIControlStateSelected];
    NSInteger selIdx = [_badgeValues indexOfObject:(self.initialBadge ?: kLLDefaultBadge)];
    _badgeSegment.selectedSegmentIndex = (selIdx != NSNotFound) ? selIdx : 0;
    [_badgeSegment addTarget:self action:@selector(badgeChanged) forControlEvents:UIControlEventValueChanged];
    _badgeSegment.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:_badgeSegment];

    UIButton *saveBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [saveBtn setTitle:(self.editingRecord ? LLStr(@"Сохранить изменения", @"Save Changes") : LLStr(@"Добавить в Понравившиеся", @"Add to Likes")) forState:UIControlStateNormal];
    saveBtn.titleLabel.font = [UIFont systemFontOfSize:16.5 weight:UIFontWeightBold];
    [saveBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    saveBtn.backgroundColor = ll_accent();
    saveBtn.layer.cornerRadius = 26;
    [saveBtn addTarget:self action:@selector(saveTapped) forControlEvents:UIControlEventTouchUpInside];
    saveBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:saveBtn];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [grabber.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:10],
        [grabber.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [grabber.widthAnchor constraintEqualToConstant:38],
        [grabber.heightAnchor constraintEqualToConstant:5],

        [headerLbl.topAnchor constraintEqualToAnchor:grabber.bottomAnchor constant:16],
        [headerLbl.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [cancelBtn.centerYAnchor constraintEqualToAnchor:headerLbl.centerYAnchor],
        [cancelBtn.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],

        [scroll.topAnchor constraintEqualToAnchor:headerLbl.bottomAnchor constant:12],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [content.topAnchor constraintEqualToAnchor:scroll.topAnchor],
        [content.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
        [content.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
        [content.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor],
        [content.widthAnchor constraintEqualToAnchor:scroll.widthAnchor],

        [coverContainer.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
        [coverContainer.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
        [coverContainer.widthAnchor constraintEqualToConstant:164],
        [coverContainer.heightAnchor constraintEqualToConstant:164],

        [_coverView.topAnchor constraintEqualToAnchor:coverContainer.topAnchor],
        [_coverView.bottomAnchor constraintEqualToAnchor:coverContainer.bottomAnchor],
        [_coverView.leadingAnchor constraintEqualToAnchor:coverContainer.leadingAnchor],
        [_coverView.trailingAnchor constraintEqualToAnchor:coverContainer.trailingAnchor],

        [pill.topAnchor constraintEqualToAnchor:_coverView.topAnchor constant:10],
        [pill.centerXAnchor constraintEqualToAnchor:_coverView.centerXAnchor],
        [pill.heightAnchor constraintEqualToConstant:26],
        [camIcon.leadingAnchor constraintEqualToAnchor:pill.contentView.leadingAnchor constant:10],
        [camIcon.centerYAnchor constraintEqualToAnchor:pill.contentView.centerYAnchor],
        [pillLbl.leadingAnchor constraintEqualToAnchor:camIcon.trailingAnchor constant:5],
        [pillLbl.trailingAnchor constraintEqualToAnchor:pill.contentView.trailingAnchor constant:-10],
        [pillLbl.centerYAnchor constraintEqualToAnchor:pill.contentView.centerYAnchor],

        [metaLbl.topAnchor constraintEqualToAnchor:coverContainer.bottomAnchor constant:12],
        [metaLbl.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],

        [fieldsCard.topAnchor constraintEqualToAnchor:metaLbl.bottomAnchor constant:18],
        [fieldsCard.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [fieldsCard.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
        [fieldsCard.heightAnchor constraintEqualToConstant:108],

        [_previewBadgeLabel.leadingAnchor constraintEqualToAnchor:fieldsCard.leadingAnchor constant:14],
        [_previewBadgeLabel.centerYAnchor constraintEqualToAnchor:fieldsCard.topAnchor constant:27],
        [_previewBadgeLabel.widthAnchor constraintEqualToConstant:26],

        [_titleField.leadingAnchor constraintEqualToAnchor:_previewBadgeLabel.trailingAnchor constant:8],
        [_titleField.trailingAnchor constraintEqualToAnchor:fieldsCard.trailingAnchor constant:-14],
        [_titleField.topAnchor constraintEqualToAnchor:fieldsCard.topAnchor],
        [_titleField.heightAnchor constraintEqualToConstant:53.5],

        [divider.topAnchor constraintEqualToAnchor:fieldsCard.topAnchor constant:54],
        [divider.leadingAnchor constraintEqualToAnchor:fieldsCard.leadingAnchor constant:48],
        [divider.trailingAnchor constraintEqualToAnchor:fieldsCard.trailingAnchor],
        [divider.heightAnchor constraintEqualToConstant:0.5],

        [artistIcon.leadingAnchor constraintEqualToAnchor:fieldsCard.leadingAnchor constant:17],
        [artistIcon.centerYAnchor constraintEqualToAnchor:fieldsCard.bottomAnchor constant:-27],
        [artistIcon.widthAnchor constraintEqualToConstant:20],
        [artistIcon.heightAnchor constraintEqualToConstant:20],

        [_artistField.leadingAnchor constraintEqualToAnchor:_titleField.leadingAnchor],
        [_artistField.trailingAnchor constraintEqualToAnchor:fieldsCard.trailingAnchor constant:-14],
        [_artistField.bottomAnchor constraintEqualToAnchor:fieldsCard.bottomAnchor],
        [_artistField.heightAnchor constraintEqualToConstant:53.5],

        [badgeToggleCard.topAnchor constraintEqualToAnchor:fieldsCard.bottomAnchor constant:14],
        [badgeToggleCard.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [badgeToggleCard.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
        [badgeToggleCard.heightAnchor constraintEqualToConstant:52],

        [cbIcon.leadingAnchor constraintEqualToAnchor:badgeToggleCard.leadingAnchor constant:16],
        [cbIcon.centerYAnchor constraintEqualToAnchor:badgeToggleCard.centerYAnchor],
        [cbLabel.leadingAnchor constraintEqualToAnchor:cbIcon.trailingAnchor constant:10],
        [cbLabel.centerYAnchor constraintEqualToAnchor:badgeToggleCard.centerYAnchor],
        [_coverBadgeSwitch.trailingAnchor constraintEqualToAnchor:badgeToggleCard.trailingAnchor constant:-14],
        [_coverBadgeSwitch.centerYAnchor constraintEqualToAnchor:badgeToggleCard.centerYAnchor],

        [badgeTitle.topAnchor constraintEqualToAnchor:badgeToggleCard.bottomAnchor constant:18],
        [badgeTitle.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:26],

        [_badgeSegment.topAnchor constraintEqualToAnchor:badgeTitle.bottomAnchor constant:8],
        [_badgeSegment.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [_badgeSegment.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
        [_badgeSegment.heightAnchor constraintEqualToConstant:36],

        [saveBtn.topAnchor constraintEqualToAnchor:_badgeSegment.bottomAnchor constant:24],
        [saveBtn.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [saveBtn.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
        [saveBtn.heightAnchor constraintEqualToConstant:52],
        [saveBtn.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-36],
    ]];

    [self refreshCoverPreview];
    [self badgeChanged];
}

- (void)refreshCoverPreview {
    NSData *raw = (_selectedArtworkData.length > 0 && !_artworkCleared) ? _selectedArtworkData : nil;
    NSData *rendered = [[LLStore shared] renderedArtworkJPEGFromRaw:raw withCoverBadge:_coverBadgeSwitch.isOn];
    _coverView.image = [UIImage imageWithData:rendered];
}

- (void)badgeChanged {
    NSString *b = _badgeValues[_badgeSegment.selectedSegmentIndex];
    _previewBadgeLabel.text = b.length > 0 ? b : @"·";
    _previewBadgeLabel.textColor = b.length > 0 ? ll_accent() : ll_textMuted();
}

- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)coverTapped {
    [self.view endEditing:YES];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:LLStr(@"Обложка трека", @"Track Artwork") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:LLStr(@"Выбрать из Фото", @"Choose from Photos") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        PHPickerConfiguration *cfg = [[PHPickerConfiguration alloc] init];
        cfg.filter = [PHPickerFilter imagesFilter];
        cfg.selectionLimit = 1;
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:cfg];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:LLStr(@"Выбрать из Файлов", @"Choose from Files") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeImage] asCopy:YES];
        dp.delegate = self;
        [self presentViewController:dp animated:YES completion:nil];
    }]];
    if (_selectedArtworkData.length > 0 && !_artworkCleared) {
        [ac addAction:[UIAlertAction actionWithTitle:LLStr(@"Сбросить на стандартную", @"Reset to Default") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            self->_selectedArtworkData = nil;
            self->_artworkCleared = YES;
            [self refreshCoverPreview];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:LLStr(@"Отмена", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    ac.popoverPresentationController.sourceView = _coverView;
    ac.popoverPresentationController.sourceRect = _coverView.bounds;
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *res = results.firstObject;
    if (!res) return;
    if ([res.itemProvider canLoadObjectOfClass:[UIImage class]]) {
        [res.itemProvider loadObjectOfClass:[UIImage class] completionHandler:^(id<NSItemProviderReading> object, NSError *error) {
            UIImage *img = (UIImage *)object;
            if ([img isKindOfClass:[UIImage class]]) {
                NSData *jpg = UIImageJPEGRepresentation(img, 0.92);
                dispatch_async(dispatch_get_main_queue(), ^{
                    self->_selectedArtworkData = jpg;
                    self->_artworkCleared = NO;
                    [self refreshCoverPreview];
                });
            }
        }];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *u = urls.firstObject;
    if (!u) return;
    NSData *d = [NSData dataWithContentsOfURL:u];
    if (d.length > 0) {
        _selectedArtworkData = d;
        _artworkCleared = NO;
        [self refreshCoverPreview];
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (textField == _titleField) [_artistField becomeFirstResponder];
    else [textField resignFirstResponder];
    return YES;
}

- (void)saveTapped {
    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [haptic impactOccurred];

    NSString *title = [_titleField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *artist = [_artistField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (title.length == 0) title = self.initialTitle.length ? self.initialTitle : LLStr(@"Без названия", @"Untitled");
    if (artist.length == 0) artist = LLStr(@"Локальный трек", @"Local Track");
    NSString *badge = _badgeValues[_badgeSegment.selectedSegmentIndex];
    BOOL coverBadge = _coverBadgeSwitch.isOn;

    if (self.editingRecord) {
        [[LLStore shared] updateTrackId:self.editingRecord.trackId
                                  title:title
                                 artist:artist
                                  badge:badge
                         showCoverBadge:coverBadge
                                artwork:(_artworkCleared ? nil : _selectedArtworkData)
                           clearArtwork:_artworkCleared];
        [[LLLocalServer shared] startIfNeeded];
        [[LLCoreDataBridge shared] syncNow];
        [self dismissViewControllerAnimated:YES completion:^{ if (self.onComplete) self.onComplete(); }];
    } else if (self.sourceAudioURL) {
        NSError *err = nil;
        LLTrackRecord *rec = [[LLStore shared] importAudioFromURL:self.sourceAudioURL
                                                            title:title
                                                           artist:artist
                                                            badge:badge
                                                   showCoverBadge:coverBadge
                                                          artwork:(_artworkCleared ? nil : _selectedArtworkData)
                                                            error:&err];
        if (rec) {
            [[LLLocalServer shared] startIfNeeded];
            [[LLCoreDataBridge shared] syncNow];
            [self dismissViewControllerAnimated:YES completion:^{ if (self.onComplete) self.onComplete(); }];
        } else {
            UIAlertController *al = [UIAlertController alertControllerWithTitle:LLStr(@"Ошибка импорта", @"Import Error") message:err.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
            [al addAction:[UIAlertAction actionWithTitle:LLStr(@"ОК", @"OK") style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:al animated:YES completion:nil];
        }
    }
}

@end

#pragma mark - Album Creator / Editor Sheet (Drag-to-Reorder Tracklist)

@interface LLAlbumDraftTrackCell : UITableViewCell
@property (nonatomic, strong) UILabel *numLbl;
@property (nonatomic, strong) UILabel *nameLbl;
@property (nonatomic, strong) UILabel *durLbl;
@end

@implementation LLAlbumDraftTrackCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = ll_bgCard();
        self.contentView.backgroundColor = [UIColor clearColor];
        UIView *selBg = [UIView new];
        selBg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
        self.selectedBackgroundView = selBg;

        _numLbl = [UILabel new];
        _numLbl.font = [UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightSemibold];
        _numLbl.textColor = ll_accent();
        _numLbl.textAlignment = NSTextAlignmentCenter;
        _numLbl.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_numLbl];

        _nameLbl = [UILabel new];
        _nameLbl.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        _nameLbl.textColor = ll_textPrimary();
        _nameLbl.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_nameLbl];

        _durLbl = [UILabel new];
        _durLbl.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightRegular];
        _durLbl.textColor = ll_textMuted();
        _durLbl.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_durLbl];

        [NSLayoutConstraint activateConstraints:@[
            [_numLbl.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:4],
            [_numLbl.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_numLbl.widthAnchor constraintEqualToConstant:26],

            [_durLbl.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-8],
            [_durLbl.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],

            [_nameLbl.leadingAnchor constraintEqualToAnchor:_numLbl.trailingAnchor constant:6],
            [_nameLbl.trailingAnchor constraintLessThanOrEqualToAnchor:_durLbl.leadingAnchor constant:-10],
            [_nameLbl.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        ]];
        [_durLbl setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    }
    return self;
}

@end

@interface LLAlbumEditorViewController : UIViewController <UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate>
@property (nonatomic, strong) LLAlbumRecord *editingAlbum;
@property (nonatomic, copy) void (^onComplete)(void);
@end

@implementation LLAlbumEditorViewController {
    UITableView *_tableView;
    UIView *_headerBox;
    UIView *_footerBox;
    CGFloat _lastLaidWidth;

    UIImageView *_coverView;
    UITextField *_titleField;
    UITextField *_artistField;
    UISegmentedControl *_typeSegment;
    UILabel *_tracksHeaderLbl;
    UILabel *_tracksHintLbl;
    UISwitch *_likesSwitch;
    UISwitch *_coverBadgeSwitch;
    UISegmentedControl *_badgeSegment;
    UIButton *_topSaveBtn;
    UIButton *_bottomSaveBtn;

    NSMutableArray<NSMutableDictionary *> *_draftTracks; // {title, url?, existingTrackId, durationMs}
    NSData *_selectedArtworkData;
    BOOL _artworkCleared;
    BOOL _pickingImage;
    NSArray<NSString *> *_typeValues;
    NSArray<NSString *> *_badgeValues;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = ll_bgPrimary();
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    _typeValues = @[@"album", @"single", @"compilation"];
    _badgeValues = @[@"\u2913", @"\u25C6", @"\u2318", @""];
    _draftTracks = [NSMutableArray array];

    if (self.editingAlbum) {
        NSString *ap = [[LLStore shared] artworkPathForAlbum:self.editingAlbum];
        if (ap) _selectedArtworkData = [NSData dataWithContentsOfFile:ap];
        for (NSNumber *tn in self.editingAlbum.trackIds) {
            LLTrackRecord *tr = [[LLStore shared] trackWithId:tn.longLongValue];
            if (tr) {
                [_draftTracks addObject:[@{
                    @"title": tr.title ?: @"",
                    @"existingTrackId": @(tr.trackId),
                    @"durationMs": @(tr.durationMs),
                } mutableCopy]];
            }
        }
    }

    UIView *grabber = [UIView new];
    grabber.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.22];
    grabber.layer.cornerRadius = 2.5;
    grabber.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:grabber];

    UIButton *cancelBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [cancelBtn setTitle:LLStr(@"Отмена", @"Cancel") forState:UIControlStateNormal];
    cancelBtn.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
    [cancelBtn setTitleColor:ll_textMuted() forState:UIControlStateNormal];
    [cancelBtn addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];
    cancelBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:cancelBtn];

    UILabel *navTitle = [UILabel new];
    navTitle.text = self.editingAlbum ? LLStr(@"Редактировать", @"Edit Album") : LLStr(@"Новый альбом", @"New Album");
    navTitle.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    navTitle.textColor = ll_textPrimary();
    navTitle.textAlignment = NSTextAlignmentCenter;
    navTitle.adjustsFontSizeToFitWidth = YES;
    navTitle.minimumScaleFactor = 0.78;
    navTitle.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:navTitle];

    _topSaveBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [_topSaveBtn setTitle:(self.editingAlbum ? LLStr(@"Сохранить", @"Save") : LLStr(@"Создать", @"Create")) forState:UIControlStateNormal];
    _topSaveBtn.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    [_topSaveBtn setTitleColor:ll_accent() forState:UIControlStateNormal];
    [_topSaveBtn addTarget:self action:@selector(saveTapped) forControlEvents:UIControlEventTouchUpInside];
    _topSaveBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_topSaveBtn];
    [cancelBtn setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_topSaveBtn setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _tableView.backgroundColor = ll_bgPrimary();
    _tableView.separatorColor = ll_hairline();
    _tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.rowHeight = 52;
    _tableView.editing = YES;
    _tableView.allowsSelectionDuringEditing = YES;
    [_tableView registerClass:[LLAlbumDraftTrackCell class] forCellReuseIdentifier:@"LLDraftRow"];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_tableView];

    [self buildHeaderView];
    [self buildFooterView];
    _tableView.tableHeaderView = _headerBox;
    _tableView.tableFooterView = _footerBox;

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [grabber.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:10],
        [grabber.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [grabber.widthAnchor constraintEqualToConstant:38],
        [grabber.heightAnchor constraintEqualToConstant:5],

        [navTitle.topAnchor constraintEqualToAnchor:grabber.bottomAnchor constant:14],
        [navTitle.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [navTitle.leadingAnchor constraintGreaterThanOrEqualToAnchor:cancelBtn.trailingAnchor constant:10],
        [navTitle.trailingAnchor constraintLessThanOrEqualToAnchor:_topSaveBtn.leadingAnchor constant:-10],
        [cancelBtn.centerYAnchor constraintEqualToAnchor:navTitle.centerYAnchor],
        [cancelBtn.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [_topSaveBtn.centerYAnchor constraintEqualToAnchor:navTitle.centerYAnchor],
        [_topSaveBtn.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],

        [_tableView.topAnchor constraintEqualToAnchor:navTitle.bottomAnchor constant:10],
        [_tableView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    [self refreshCoverPreview];
    [self refreshTracksHeader];
}

- (void)buildHeaderView {
    _headerBox = [UIView new];
    _headerBox.backgroundColor = [UIColor clearColor];

    UIView *coverContainer = [UIView new];
    coverContainer.translatesAutoresizingMaskIntoConstraints = NO;
    coverContainer.layer.shadowColor = [UIColor blackColor].CGColor;
    coverContainer.layer.shadowOpacity = 0.55;
    coverContainer.layer.shadowRadius = 18;
    coverContainer.layer.shadowOffset = CGSizeMake(0, 8);
    [_headerBox addSubview:coverContainer];

    _coverView = [UIImageView new];
    _coverView.contentMode = UIViewContentModeScaleAspectFill;
    _coverView.clipsToBounds = YES;
    _coverView.layer.cornerRadius = 20;
    _coverView.layer.borderWidth = 0.5;
    _coverView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    _coverView.userInteractionEnabled = YES;
    _coverView.translatesAutoresizingMaskIntoConstraints = NO;
    [coverContainer addSubview:_coverView];

    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    UIVisualEffectView *pill = [[UIVisualEffectView alloc] initWithEffect:blur];
    pill.layer.cornerRadius = 12;
    pill.clipsToBounds = YES;
    pill.userInteractionEnabled = NO;
    pill.translatesAutoresizingMaskIntoConstraints = NO;
    [_coverView addSubview:pill];

    UIImageSymbolConfiguration *camCfg = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold];
    UIImageView *camIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"photo" withConfiguration:camCfg]];
    camIcon.tintColor = [UIColor colorWithWhite:0.95 alpha:1.0];
    camIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [pill.contentView addSubview:camIcon];

    UILabel *pillLbl = [UILabel new];
    pillLbl.text = LLStr(@"Обложка", @"Cover");
    pillLbl.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    pillLbl.textColor = [UIColor colorWithWhite:0.95 alpha:1.0];
    pillLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [pill.contentView addSubview:pillLbl];

    [_coverView addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(coverTapped)]];

    UIView *fieldsCard = [UIView new];
    fieldsCard.backgroundColor = ll_bgCard();
    fieldsCard.layer.cornerRadius = 16;
    fieldsCard.layer.borderWidth = 0.5;
    fieldsCard.layer.borderColor = ll_hairline().CGColor;
    fieldsCard.translatesAutoresizingMaskIntoConstraints = NO;
    [_headerBox addSubview:fieldsCard];

    UIImageSymbolConfiguration *icCfg = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightMedium];
    UIImageView *albIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"square.stack.fill" withConfiguration:icCfg]];
    albIcon.tintColor = ll_accent();
    albIcon.contentMode = UIViewContentModeScaleAspectFit;
    albIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [fieldsCard addSubview:albIcon];

    _titleField = [UITextField new];
    _titleField.text = self.editingAlbum ? self.editingAlbum.title : @"";
    _titleField.textColor = ll_textPrimary();
    _titleField.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    _titleField.tintColor = ll_accent();
    _titleField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _titleField.returnKeyType = UIReturnKeyNext;
    _titleField.delegate = self;
    _titleField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:LLStr(@"Название альбома", @"Album title") attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.38 alpha:1.0]}];
    _titleField.translatesAutoresizingMaskIntoConstraints = NO;
    [fieldsCard addSubview:_titleField];

    UIView *div = [UIView new];
    div.backgroundColor = ll_hairline();
    div.translatesAutoresizingMaskIntoConstraints = NO;
    [fieldsCard addSubview:div];

    UIImageView *artIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"person.fill" withConfiguration:icCfg]];
    artIcon.tintColor = ll_textMuted();
    artIcon.contentMode = UIViewContentModeScaleAspectFit;
    artIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [fieldsCard addSubview:artIcon];

    _artistField = [UITextField new];
    _artistField.text = self.editingAlbum ? self.editingAlbum.artist : @"";
    _artistField.textColor = ll_textPrimary();
    _artistField.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
    _artistField.tintColor = ll_accent();
    _artistField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _artistField.returnKeyType = UIReturnKeyDone;
    _artistField.delegate = self;
    _artistField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:LLStr(@"Исполнитель", @"Artist") attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.38 alpha:1.0]}];
    _artistField.translatesAutoresizingMaskIntoConstraints = NO;
    [fieldsCard addSubview:_artistField];

    _typeSegment = [[UISegmentedControl alloc] initWithItems:@[
        LLStr(@"Альбом", @"Album"),
        LLStr(@"Сингл", @"Single"),
        LLStr(@"Сборник", @"Compilation")
    ]];
    _typeSegment.backgroundColor = ll_bgCard();
    _typeSegment.selectedSegmentTintColor = ll_bgElevated();
    [_typeSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: ll_textMuted(), NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightMedium]} forState:UIControlStateNormal];
    [_typeSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: ll_textPrimary(), NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]} forState:UIControlStateSelected];
    NSInteger typeIdx = self.editingAlbum ? [_typeValues indexOfObject:(self.editingAlbum.releaseType ?: @"album")] : 0;
    _typeSegment.selectedSegmentIndex = (typeIdx != NSNotFound) ? typeIdx : 0;
    _typeSegment.translatesAutoresizingMaskIntoConstraints = NO;
    [_headerBox addSubview:_typeSegment];

    _tracksHeaderLbl = [UILabel new];
    _tracksHeaderLbl.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    _tracksHeaderLbl.textColor = ll_textMuted();
    _tracksHeaderLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [_headerBox addSubview:_tracksHeaderLbl];

    UIButton *addFilesBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [addFilesBtn setTitle:LLStr(@"+ Добавить треки", @"+ Add Tracks") forState:UIControlStateNormal];
    addFilesBtn.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    [addFilesBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    addFilesBtn.backgroundColor = ll_accent();
    addFilesBtn.layer.cornerRadius = 15;
    addFilesBtn.contentEdgeInsets = UIEdgeInsetsMake(6, 14, 6, 14);
    [addFilesBtn addTarget:self action:@selector(addFilesTapped) forControlEvents:UIControlEventTouchUpInside];
    addFilesBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [_headerBox addSubview:addFilesBtn];

    _tracksHintLbl = [UILabel new];
    _tracksHintLbl.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    _tracksHintLbl.textColor = [UIColor colorWithWhite:0.46 alpha:1.0];
    _tracksHintLbl.numberOfLines = 0;
    _tracksHintLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [_headerBox addSubview:_tracksHintLbl];

    [NSLayoutConstraint activateConstraints:@[
        [coverContainer.topAnchor constraintEqualToAnchor:_headerBox.topAnchor constant:12],
        [coverContainer.centerXAnchor constraintEqualToAnchor:_headerBox.centerXAnchor],
        [coverContainer.widthAnchor constraintEqualToConstant:126],
        [coverContainer.heightAnchor constraintEqualToConstant:126],

        [_coverView.topAnchor constraintEqualToAnchor:coverContainer.topAnchor],
        [_coverView.bottomAnchor constraintEqualToAnchor:coverContainer.bottomAnchor],
        [_coverView.leadingAnchor constraintEqualToAnchor:coverContainer.leadingAnchor],
        [_coverView.trailingAnchor constraintEqualToAnchor:coverContainer.trailingAnchor],

        [pill.centerXAnchor constraintEqualToAnchor:_coverView.centerXAnchor],
        [pill.bottomAnchor constraintEqualToAnchor:_coverView.bottomAnchor constant:-8],
        [pill.heightAnchor constraintEqualToConstant:24],
        [camIcon.leadingAnchor constraintEqualToAnchor:pill.contentView.leadingAnchor constant:9],
        [camIcon.centerYAnchor constraintEqualToAnchor:pill.contentView.centerYAnchor],
        [pillLbl.leadingAnchor constraintEqualToAnchor:camIcon.trailingAnchor constant:4],
        [pillLbl.trailingAnchor constraintEqualToAnchor:pill.contentView.trailingAnchor constant:-9],
        [pillLbl.centerYAnchor constraintEqualToAnchor:pill.contentView.centerYAnchor],

        [fieldsCard.topAnchor constraintEqualToAnchor:coverContainer.bottomAnchor constant:16],
        [fieldsCard.leadingAnchor constraintEqualToAnchor:_headerBox.leadingAnchor constant:20],
        [fieldsCard.trailingAnchor constraintEqualToAnchor:_headerBox.trailingAnchor constant:-20],

        [albIcon.leadingAnchor constraintEqualToAnchor:fieldsCard.leadingAnchor constant:14],
        [albIcon.topAnchor constraintEqualToAnchor:fieldsCard.topAnchor constant:15],
        [albIcon.widthAnchor constraintEqualToConstant:22],
        [albIcon.heightAnchor constraintEqualToConstant:22],

        [_titleField.leadingAnchor constraintEqualToAnchor:albIcon.trailingAnchor constant:10],
        [_titleField.trailingAnchor constraintEqualToAnchor:fieldsCard.trailingAnchor constant:-12],
        [_titleField.centerYAnchor constraintEqualToAnchor:albIcon.centerYAnchor],
        [_titleField.heightAnchor constraintEqualToConstant:36],

        [div.topAnchor constraintEqualToAnchor:fieldsCard.topAnchor constant:52],
        [div.leadingAnchor constraintEqualToAnchor:fieldsCard.leadingAnchor constant:46],
        [div.trailingAnchor constraintEqualToAnchor:fieldsCard.trailingAnchor],
        [div.heightAnchor constraintEqualToConstant:0.5],

        [artIcon.leadingAnchor constraintEqualToAnchor:fieldsCard.leadingAnchor constant:14],
        [artIcon.topAnchor constraintEqualToAnchor:div.bottomAnchor constant:15],
        [artIcon.widthAnchor constraintEqualToConstant:22],
        [artIcon.heightAnchor constraintEqualToConstant:22],

        [_artistField.leadingAnchor constraintEqualToAnchor:artIcon.trailingAnchor constant:10],
        [_artistField.trailingAnchor constraintEqualToAnchor:fieldsCard.trailingAnchor constant:-12],
        [_artistField.centerYAnchor constraintEqualToAnchor:artIcon.centerYAnchor],
        [_artistField.heightAnchor constraintEqualToConstant:36],
        [fieldsCard.heightAnchor constraintEqualToConstant:104],

        [_typeSegment.topAnchor constraintEqualToAnchor:fieldsCard.bottomAnchor constant:12],
        [_typeSegment.leadingAnchor constraintEqualToAnchor:_headerBox.leadingAnchor constant:20],
        [_typeSegment.trailingAnchor constraintEqualToAnchor:_headerBox.trailingAnchor constant:-20],
        [_typeSegment.heightAnchor constraintEqualToConstant:34],

        [_tracksHeaderLbl.topAnchor constraintEqualToAnchor:_typeSegment.bottomAnchor constant:22],
        [_tracksHeaderLbl.leadingAnchor constraintEqualToAnchor:_headerBox.leadingAnchor constant:24],
        [addFilesBtn.centerYAnchor constraintEqualToAnchor:_tracksHeaderLbl.centerYAnchor],
        [addFilesBtn.trailingAnchor constraintEqualToAnchor:_headerBox.trailingAnchor constant:-20],

        [_tracksHintLbl.topAnchor constraintEqualToAnchor:addFilesBtn.bottomAnchor constant:8],
        [_tracksHintLbl.leadingAnchor constraintEqualToAnchor:_headerBox.leadingAnchor constant:24],
        [_tracksHintLbl.trailingAnchor constraintEqualToAnchor:_headerBox.trailingAnchor constant:-20],
        [_tracksHintLbl.bottomAnchor constraintEqualToAnchor:_headerBox.bottomAnchor constant:-6],
    ]];
}

- (void)buildFooterView {
    _footerBox = [UIView new];
    _footerBox.backgroundColor = [UIColor clearColor];

    UIView *optCard = [UIView new];
    optCard.backgroundColor = ll_bgCard();
    optCard.layer.cornerRadius = 16;
    optCard.layer.borderWidth = 0.5;
    optCard.layer.borderColor = ll_hairline().CGColor;
    optCard.translatesAutoresizingMaskIntoConstraints = NO;
    [_footerBox addSubview:optCard];

    UIImageSymbolConfiguration *icCfg = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightMedium];
    UIImageView *heartIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"heart.fill" withConfiguration:icCfg]];
    heartIcon.tintColor = ll_accent();
    heartIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [optCard addSubview:heartIcon];

    UILabel *likesLbl = [UILabel new];
    likesLbl.text = LLStr(@"Также добавить в «Понравившиеся»", @"Also add tracks to Likes");
    likesLbl.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightMedium];
    likesLbl.textColor = ll_textPrimary();
    likesLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [optCard addSubview:likesLbl];

    _likesSwitch = [UISwitch new];
    _likesSwitch.on = self.editingAlbum ? self.editingAlbum.alsoInLikes : NO;
    _likesSwitch.onTintColor = ll_accent();
    _likesSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    [optCard addSubview:_likesSwitch];

    UIView *div = [UIView new];
    div.backgroundColor = ll_hairline();
    div.translatesAutoresizingMaskIntoConstraints = NO;
    [optCard addSubview:div];

    UIImageView *cbIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"icloud.and.arrow.down.fill" withConfiguration:icCfg]];
    cbIcon.tintColor = ll_accent();
    cbIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [optCard addSubview:cbIcon];

    UILabel *cbLbl = [UILabel new];
    cbLbl.text = LLStr(@"Значок облака на обложке", @"Cloud badge on cover");
    cbLbl.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightMedium];
    cbLbl.textColor = ll_textPrimary();
    cbLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [optCard addSubview:cbLbl];

    _coverBadgeSwitch = [UISwitch new];
    _coverBadgeSwitch.on = self.editingAlbum ? self.editingAlbum.showCoverBadge : YES;
    _coverBadgeSwitch.onTintColor = ll_accent();
    [_coverBadgeSwitch addTarget:self action:@selector(refreshCoverPreview) forControlEvents:UIControlEventValueChanged];
    _coverBadgeSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    [optCard addSubview:_coverBadgeSwitch];

    UILabel *badgeTitle = [UILabel new];
    badgeTitle.text = LLStr(@"ЗНАЧОК В НАЗВАНИИ", @"TITLE BADGE");
    badgeTitle.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    badgeTitle.textColor = ll_textMuted();
    badgeTitle.translatesAutoresizingMaskIntoConstraints = NO;
    [_footerBox addSubview:badgeTitle];

    _badgeSegment = [[UISegmentedControl alloc] initWithItems:@[
        LLStr(@"\u2913 Файл", @"\u2913 File"),
        LLStr(@"\u25C6 Ромб", @"\u25C6 Diamond"),
        LLStr(@"\u2318 Знак", @"\u2318 Mark"),
        LLStr(@"Без значка", @"None")
    ]];
    _badgeSegment.backgroundColor = ll_bgCard();
    _badgeSegment.selectedSegmentTintColor = ll_bgElevated();
    [_badgeSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: ll_textMuted(), NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightMedium]} forState:UIControlStateNormal];
    [_badgeSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: ll_textPrimary(), NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]} forState:UIControlStateSelected];
    NSInteger bIdx = self.editingAlbum ? [_badgeValues indexOfObject:(self.editingAlbum.badge ?: kLLDefaultBadge)] : 0;
    _badgeSegment.selectedSegmentIndex = (bIdx != NSNotFound) ? bIdx : 0;
    _badgeSegment.translatesAutoresizingMaskIntoConstraints = NO;
    [_footerBox addSubview:_badgeSegment];

    _bottomSaveBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [_bottomSaveBtn setTitle:(self.editingAlbum ? LLStr(@"Сохранить изменения", @"Save Changes") : LLStr(@"Создать альбом", @"Create Album")) forState:UIControlStateNormal];
    _bottomSaveBtn.titleLabel.font = [UIFont systemFontOfSize:16.5 weight:UIFontWeightBold];
    [_bottomSaveBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _bottomSaveBtn.backgroundColor = ll_accent();
    _bottomSaveBtn.layer.cornerRadius = 26;
    [_bottomSaveBtn addTarget:self action:@selector(saveTapped) forControlEvents:UIControlEventTouchUpInside];
    _bottomSaveBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [_footerBox addSubview:_bottomSaveBtn];

    [NSLayoutConstraint activateConstraints:@[
        [optCard.topAnchor constraintEqualToAnchor:_footerBox.topAnchor constant:12],
        [optCard.leadingAnchor constraintEqualToAnchor:_footerBox.leadingAnchor constant:20],
        [optCard.trailingAnchor constraintEqualToAnchor:_footerBox.trailingAnchor constant:-20],
        [optCard.heightAnchor constraintEqualToConstant:104],

        [heartIcon.leadingAnchor constraintEqualToAnchor:optCard.leadingAnchor constant:14],
        [heartIcon.topAnchor constraintEqualToAnchor:optCard.topAnchor constant:16],
        [heartIcon.widthAnchor constraintEqualToConstant:20],
        [likesLbl.leadingAnchor constraintEqualToAnchor:heartIcon.trailingAnchor constant:10],
        [likesLbl.trailingAnchor constraintLessThanOrEqualToAnchor:_likesSwitch.leadingAnchor constant:-8],
        [likesLbl.centerYAnchor constraintEqualToAnchor:heartIcon.centerYAnchor],
        [_likesSwitch.trailingAnchor constraintEqualToAnchor:optCard.trailingAnchor constant:-14],
        [_likesSwitch.centerYAnchor constraintEqualToAnchor:heartIcon.centerYAnchor],

        [div.topAnchor constraintEqualToAnchor:optCard.topAnchor constant:52],
        [div.leadingAnchor constraintEqualToAnchor:optCard.leadingAnchor constant:44],
        [div.trailingAnchor constraintEqualToAnchor:optCard.trailingAnchor],
        [div.heightAnchor constraintEqualToConstant:0.5],

        [cbIcon.leadingAnchor constraintEqualToAnchor:optCard.leadingAnchor constant:14],
        [cbIcon.topAnchor constraintEqualToAnchor:div.bottomAnchor constant:16],
        [cbIcon.widthAnchor constraintEqualToConstant:20],
        [cbLbl.leadingAnchor constraintEqualToAnchor:cbIcon.trailingAnchor constant:10],
        [cbLbl.trailingAnchor constraintLessThanOrEqualToAnchor:_coverBadgeSwitch.leadingAnchor constant:-8],
        [cbLbl.centerYAnchor constraintEqualToAnchor:cbIcon.centerYAnchor],
        [_coverBadgeSwitch.trailingAnchor constraintEqualToAnchor:optCard.trailingAnchor constant:-14],
        [_coverBadgeSwitch.centerYAnchor constraintEqualToAnchor:cbIcon.centerYAnchor],

        [badgeTitle.topAnchor constraintEqualToAnchor:optCard.bottomAnchor constant:16],
        [badgeTitle.leadingAnchor constraintEqualToAnchor:_footerBox.leadingAnchor constant:26],

        [_badgeSegment.topAnchor constraintEqualToAnchor:badgeTitle.bottomAnchor constant:8],
        [_badgeSegment.leadingAnchor constraintEqualToAnchor:_footerBox.leadingAnchor constant:20],
        [_badgeSegment.trailingAnchor constraintEqualToAnchor:_footerBox.trailingAnchor constant:-20],
        [_badgeSegment.heightAnchor constraintEqualToConstant:36],

        [_bottomSaveBtn.topAnchor constraintEqualToAnchor:_badgeSegment.bottomAnchor constant:22],
        [_bottomSaveBtn.leadingAnchor constraintEqualToAnchor:_footerBox.leadingAnchor constant:20],
        [_bottomSaveBtn.trailingAnchor constraintEqualToAnchor:_footerBox.trailingAnchor constant:-20],
        [_bottomSaveBtn.heightAnchor constraintEqualToConstant:52],
        [_bottomSaveBtn.bottomAnchor constraintEqualToAnchor:_footerBox.bottomAnchor constant:-36],
    ]];
}

- (void)sizeHeaderFooterIfNeeded {
    CGFloat w = _tableView.bounds.size.width;
    if (w <= 0) return;
    _lastLaidWidth = w;
    for (UIView *box in @[_headerBox, _footerBox]) {
        CGSize fit = [box systemLayoutSizeFittingSize:CGSizeMake(w, UILayoutFittingCompressedSize.height)
                        withHorizontalFittingPriority:UILayoutPriorityRequired
                              verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
        CGRect f = box.frame;
        if (fabs(f.size.width - w) > 0.5 || fabs(f.size.height - fit.height) > 0.5) {
            box.frame = CGRectMake(0, 0, w, fit.height);
            if (box == _headerBox) _tableView.tableHeaderView = box;
            else _tableView.tableFooterView = box;
        }
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (fabs(_lastLaidWidth - _tableView.bounds.size.width) > 0.5) {
        [self sizeHeaderFooterIfNeeded];
    }
}

- (void)refreshCoverPreview {
    NSData *raw = (_selectedArtworkData.length > 0 && !_artworkCleared) ? _selectedArtworkData : nil;
    NSData *rendered = [[LLStore shared] renderedArtworkJPEGFromRaw:raw withCoverBadge:_coverBadgeSwitch.isOn];
    _coverView.image = [UIImage imageWithData:rendered];
}

- (void)refreshTracksHeader {
    _tracksHeaderLbl.text = [NSString stringWithFormat:@"%@ (%lu)", LLStr(@"ТРЕКИ В АЛЬБОМЕ", @"ALBUM TRACKS"), (unsigned long)_draftTracks.count];
    if (_draftTracks.count == 0) {
        _tracksHintLbl.text = LLStr(@"Нажмите «+ Добавить треки», выберите один или несколько аудиофайлов из «Файлов», затем расставьте их в нужном порядке.", @"Tap \"+ Add Tracks\" to pick one or more audio files, then drag ≡ to arrange the tracklist order.");
    } else {
        _tracksHintLbl.text = LLStr(@"Перетаскивайте за ≡ для нужного порядка · нажмите на трек, чтобы переименовать", @"Drag ≡ to reorder · tap a track to rename");
    }
    BOOL hasTracks = (_draftTracks.count > 0);
    _topSaveBtn.enabled = hasTracks;
    _topSaveBtn.alpha = hasTracks ? 1.0 : 0.4;
    _bottomSaveBtn.enabled = hasTracks;
    _bottomSaveBtn.alpha = hasTracks ? 1.0 : 0.45;
    [self sizeHeaderFooterIfNeeded];
}

- (void)cancelTapped {
    [[LLStore shared] clearStagingDir];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)coverTapped {
    [self.view endEditing:YES];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:LLStr(@"Обложка альбома", @"Album Artwork") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:LLStr(@"Выбрать из Фото", @"Choose from Photos") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        PHPickerConfiguration *cfg = [[PHPickerConfiguration alloc] init];
        cfg.filter = [PHPickerFilter imagesFilter];
        cfg.selectionLimit = 1;
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:cfg];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:LLStr(@"Выбрать из Файлов", @"Choose from Files") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        self->_pickingImage = YES;
        UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeImage] asCopy:YES];
        dp.delegate = self;
        dp.allowsMultipleSelection = NO;
        [self presentViewController:dp animated:YES completion:nil];
    }]];
    if (_selectedArtworkData.length > 0 && !_artworkCleared) {
        [ac addAction:[UIAlertAction actionWithTitle:LLStr(@"Сбросить на стандартную", @"Reset to Default") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            self->_selectedArtworkData = nil;
            self->_artworkCleared = YES;
            [self refreshCoverPreview];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:LLStr(@"Отмена", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    ac.popoverPresentationController.sourceView = _coverView;
    ac.popoverPresentationController.sourceRect = _coverView.bounds;
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)addFilesTapped {
    [self.view endEditing:YES];
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [h impactOccurred];
    _pickingImage = NO;
    NSArray<UTType *> *types = @[UTTypeAudio, UTTypeMP3, UTTypeMPEG4Audio, UTTypeWAV, UTTypeAIFF];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = YES;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *res = results.firstObject;
    if (!res) return;
    if ([res.itemProvider canLoadObjectOfClass:[UIImage class]]) {
        [res.itemProvider loadObjectOfClass:[UIImage class] completionHandler:^(id<NSItemProviderReading> object, NSError *error) {
            UIImage *img = (UIImage *)object;
            if ([img isKindOfClass:[UIImage class]]) {
                NSData *jpg = UIImageJPEGRepresentation(img, 0.92);
                dispatch_async(dispatch_get_main_queue(), ^{
                    self->_selectedArtworkData = jpg;
                    self->_artworkCleared = NO;
                    [self refreshCoverPreview];
                });
            }
        }];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (urls.count == 0) return;
    if (_pickingImage) {
        NSData *d = [NSData dataWithContentsOfURL:urls.firstObject];
        if (d.length > 0) {
            _selectedArtworkData = d;
            _artworkCleared = NO;
            [self refreshCoverPreview];
        }
        return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *staging = [[LLStore shared] stagingDir];
    [fm createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:nil];

    for (NSURL *srcURL in urls) {
        NSString *ext = srcURL.pathExtension.lowercaseString;
        if (ext.length == 0) ext = @"mp3";
        NSString *stagedName = [NSString stringWithFormat:@"%@.%@", [NSUUID UUID].UUIDString, ext];
        NSURL *stagedURL = [NSURL fileURLWithPath:[staging stringByAppendingPathComponent:stagedName]];
        if (![fm copyItemAtURL:srcURL toURL:stagedURL error:nil]) continue;

        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:stagedURL options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
        NSString *tTitle = srcURL.URLByDeletingPathExtension.lastPathComponent;
        NSString *tArtist = @"";
        NSString *tAlbum = @"";
        NSData *tArt = nil;
        for (AVMetadataItem *item in asset.commonMetadata) {
            if ([item.commonKey isEqualToString:AVMetadataCommonKeyTitle] && item.stringValue.length > 0) tTitle = item.stringValue;
            else if ([item.commonKey isEqualToString:AVMetadataCommonKeyArtist] && item.stringValue.length > 0) tArtist = item.stringValue;
            else if ([item.commonKey isEqualToString:AVMetadataCommonKeyAlbumName] && item.stringValue.length > 0) tAlbum = item.stringValue;
            else if ([item.commonKey isEqualToString:AVMetadataCommonKeyArtwork] && item.dataValue.length > 0) tArt = item.dataValue;
        }
        if (tArtist.length == 0) {
            NSRange dash = [tTitle rangeOfString:@" - "];
            if (dash.location != NSNotFound && dash.location > 0) {
                tArtist = [tTitle substringToIndex:dash.location];
                tTitle = [tTitle substringFromIndex:dash.location + 3];
            }
        }
        CMTime dur = asset.duration;
        int64_t durMs = (CMTIME_IS_NUMERIC(dur) && dur.timescale > 0) ? (int64_t)(CMTimeGetSeconds(dur) * 1000.0) : 180000;

        if (_artistField.text.length == 0 && tArtist.length > 0) _artistField.text = tArtist;
        if (_titleField.text.length == 0 && tAlbum.length > 0) _titleField.text = tAlbum;
        if (!_selectedArtworkData && !_artworkCleared && tArt.length > 0) {
            _selectedArtworkData = tArt;
            [self refreshCoverPreview];
        }

        [_draftTracks addObject:[@{
            @"title": tTitle ?: LLStr(@"Без названия", @"Untitled"),
            @"url": stagedURL,
            @"existingTrackId": @0,
            @"durationMs": @(durMs),
        } mutableCopy]];
    }

    [_tableView reloadData];
    [self refreshTracksHeader];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (textField == _titleField) [_artistField becomeFirstResponder];
    else [textField resignFirstResponder];
    return YES;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_draftTracks.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    LLAlbumDraftTrackCell *cell = [tableView dequeueReusableCellWithIdentifier:@"LLDraftRow" forIndexPath:indexPath];
    NSDictionary *d = _draftTracks[indexPath.row];
    cell.numLbl.text = [NSString stringWithFormat:@"%ld", (long)(indexPath.row + 1)];
    cell.nameLbl.text = d[@"title"] ?: @"";
    cell.durLbl.text = ll_formatDuration([d[@"durationMs"] longLongValue]);
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canMoveRowAtIndexPath:(NSIndexPath *)indexPath {
    return YES;
}

- (void)tableView:(UITableView *)tableView moveRowAtIndexPath:(NSIndexPath *)src toIndexPath:(NSIndexPath *)dst {
    if (src.row == dst.row) return;
    NSMutableDictionary *item = _draftTracks[src.row];
    [_draftTracks removeObjectAtIndex:src.row];
    [_draftTracks insertObject:item atIndex:dst.row];
    // Refresh visible track numbers immediately
    for (NSIndexPath *ip in tableView.indexPathsForVisibleRows) {
        LLAlbumDraftTrackCell *cell = (LLAlbumDraftTrackCell *)[tableView cellForRowAtIndexPath:ip];
        if (cell) cell.numLbl.text = [NSString stringWithFormat:@"%ld", (long)(ip.row + 1)];
    }
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return YES;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle == UITableViewCellEditingStyleDelete) {
        [_draftTracks removeObjectAtIndex:indexPath.row];
        [tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [tableView reloadData];
            [self refreshTracksHeader];
        });
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSMutableDictionary *d = _draftTracks[indexPath.row];
    UIAlertController *al = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@ #%ld", LLStr(@"Трек", @"Track"), (long)(indexPath.row + 1)]
                                                                message:nil
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = d[@"title"];
        tf.placeholder = LLStr(@"Название трека", @"Track title");
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [al addAction:[UIAlertAction actionWithTitle:LLStr(@"Отмена", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [al addAction:[UIAlertAction actionWithTitle:LLStr(@"Сохранить", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *t = [al.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (t.length > 0) {
            d[@"title"] = t;
            [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
        }
    }]];
    [self presentViewController:al animated:YES completion:nil];
}

- (void)saveTapped {
    if (_draftTracks.count == 0) return;
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [h impactOccurred];

    NSString *title = [_titleField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *artist = [_artistField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (title.length == 0) title = LLStr(@"Мой альбом", @"My Album");
    if (artist.length == 0) artist = LLStr(@"Локальный исполнитель", @"Local Artist");
    NSString *relType = _typeValues[_typeSegment.selectedSegmentIndex];
    NSString *badge = _badgeValues[_badgeSegment.selectedSegmentIndex];
    BOOL coverBadge = _coverBadgeSwitch.isOn;
    BOOL alsoInLikes = _likesSwitch.isOn;

    if (self.editingAlbum) {
        NSArray<NSNumber *> *removed = [[LLStore shared] updateAlbumId:self.editingAlbum.albumId
                                                                 title:title
                                                                artist:artist
                                                           releaseType:relType
                                                                 badge:badge
                                                        showCoverBadge:coverBadge
                                                           alsoInLikes:alsoInLikes
                                                               artwork:(_artworkCleared ? nil : _selectedArtworkData)
                                                          clearArtwork:_artworkCleared
                                                           trackDrafts:_draftTracks];
        [[LLStore shared] clearStagingDir];
        [[LLLocalServer shared] startIfNeeded];
        if (removed.count > 0) {
            for (NSNumber *tn in removed) [[LLCoreDataBridge shared] deleteTrackFromCoreData:tn.longLongValue];
        }
        [[LLCoreDataBridge shared] syncNow];
        [self dismissViewControllerAnimated:YES completion:^{ if (self.onComplete) self.onComplete(); }];
    } else {
        NSError *err = nil;
        LLAlbumRecord *alb = [[LLStore shared] createAlbumWithTitle:title
                                                             artist:artist
                                                        releaseType:relType
                                                              badge:badge
                                                     showCoverBadge:coverBadge
                                                        alsoInLikes:alsoInLikes
                                                            artwork:(_artworkCleared ? nil : _selectedArtworkData)
                                                        trackDrafts:_draftTracks
                                                              error:&err];
        [[LLStore shared] clearStagingDir];
        if (alb) {
            [[LLLocalServer shared] startIfNeeded];
            [[LLCoreDataBridge shared] syncNow];
            [self dismissViewControllerAnimated:YES completion:^{ if (self.onComplete) self.onComplete(); }];
        } else {
            UIAlertController *al = [UIAlertController alertControllerWithTitle:LLStr(@"Ошибка создания альбома", @"Album Creation Error") message:err.localizedDescription ?: LLStr(@"Не удалось импортировать треки", @"Failed to import tracks") preferredStyle:UIAlertControllerStyleAlert];
            [al addAction:[UIAlertAction actionWithTitle:LLStr(@"ОК", @"OK") style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:al animated:YES completion:nil];
        }
    }
}

@end

#pragma mark - Minimalist Local Tracks Manager Sheet

@interface LLTrackRowCell : UITableViewCell
@property (nonatomic, strong) UIImageView *artView;
@property (nonatomic, strong) UILabel *titleLbl;
@property (nonatomic, strong) UILabel *subLbl;
@property (nonatomic, strong) UIButton *heartBtn;
@property (nonatomic, strong) UIButton *moreBtn;
@property (nonatomic, copy) void (^onHeartTap)(void);
@end

@implementation LLTrackRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = [UIColor clearColor];
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        UIView *card = [UIView new];
        card.backgroundColor = ll_bgCard();
        card.layer.cornerRadius = 14;
        card.layer.borderWidth = 0.5;
        card.layer.borderColor = ll_hairline().CGColor;
        card.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:card];

        _artView = [UIImageView new];
        _artView.contentMode = UIViewContentModeScaleAspectFill;
        _artView.clipsToBounds = YES;
        _artView.layer.cornerRadius = 10;
        _artView.layer.borderWidth = 0.5;
        _artView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
        _artView.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:_artView];

        _titleLbl = [UILabel new];
        _titleLbl.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightSemibold];
        _titleLbl.textColor = ll_textPrimary();
        _titleLbl.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:_titleLbl];

        _subLbl = [UILabel new];
        _subLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        _subLbl.textColor = ll_textMuted();
        _subLbl.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:_subLbl];

        _heartBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        [_heartBtn addTarget:self action:@selector(heartTapped) forControlEvents:UIControlEventTouchUpInside];
        _heartBtn.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:_heartBtn];

        _moreBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightMedium];
        [_moreBtn setImage:[UIImage systemImageNamed:@"ellipsis" withConfiguration:cfg] forState:UIControlStateNormal];
        _moreBtn.tintColor = ll_textMuted();
        _moreBtn.showsMenuAsPrimaryAction = YES;
        _moreBtn.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:_moreBtn];

        [NSLayoutConstraint activateConstraints:@[
            [card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [card.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [card.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],

            [_artView.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:10],
            [_artView.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            [_artView.widthAnchor constraintEqualToConstant:52],
            [_artView.heightAnchor constraintEqualToConstant:52],

            [_moreBtn.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-4],
            [_moreBtn.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            [_moreBtn.widthAnchor constraintEqualToConstant:36],
            [_moreBtn.heightAnchor constraintEqualToConstant:38],

            [_heartBtn.trailingAnchor constraintEqualToAnchor:_moreBtn.leadingAnchor constant:2],
            [_heartBtn.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            [_heartBtn.widthAnchor constraintEqualToConstant:34],
            [_heartBtn.heightAnchor constraintEqualToConstant:38],

            [_titleLbl.leadingAnchor constraintEqualToAnchor:_artView.trailingAnchor constant:12],
            [_titleLbl.trailingAnchor constraintEqualToAnchor:_heartBtn.leadingAnchor constant:-4],
            [_titleLbl.bottomAnchor constraintEqualToAnchor:card.centerYAnchor constant:-1],

            [_subLbl.leadingAnchor constraintEqualToAnchor:_titleLbl.leadingAnchor],
            [_subLbl.trailingAnchor constraintEqualToAnchor:_titleLbl.trailingAnchor],
            [_subLbl.topAnchor constraintEqualToAnchor:card.centerYAnchor constant:2],
        ]];
    }
    return self;
}

- (void)heartTapped {
    if (self.onHeartTap) self.onHeartTap();
}

@end

@interface LLManagerViewController : UIViewController <UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate>
@property (nonatomic, assign) NSInteger initialTabIndex;
@end

@implementation LLManagerViewController {
    UITableView *_tableView;
    UISegmentedControl *_tabSegment;
    NSArray<LLTrackRecord *> *_tracks;
    NSArray<LLAlbumRecord *> *_albums;
    UILabel *_countLabel;
    UIView *_emptyStateView;
    UILabel *_emptyLabel;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = ll_bgPrimary();
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    UIView *grabber = [UIView new];
    grabber.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.22];
    grabber.layer.cornerRadius = 2.5;
    grabber.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:grabber];

    UILabel *titleLbl = [UILabel new];
    titleLbl.text = LLStr(@"Локальная музыка", @"Local Music");
    titleLbl.font = [UIFont systemFontOfSize:24 weight:UIFontWeightBold];
    titleLbl.textColor = ll_textPrimary();
    titleLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:titleLbl];

    _countLabel = [UILabel new];
    _countLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    _countLabel.textColor = ll_textMuted();
    _countLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_countLabel];

    UIButton *menuBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *mCfg = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightMedium];
    [menuBtn setImage:[UIImage systemImageNamed:@"ellipsis.circle" withConfiguration:mCfg] forState:UIControlStateNormal];
    menuBtn.tintColor = ll_textMuted();
    menuBtn.showsMenuAsPrimaryAction = YES;
    __weak typeof(self) weakSelf = self;
    menuBtn.menu = [UIMenu menuWithTitle:@"" children:@[
        [UIAction actionWithTitle:LLStr(@"Обновить в медиатеке", @"Sync to Library") image:[UIImage systemImageNamed:@"arrow.clockwise"] identifier:nil handler:^(__kindof UIAction *a) {
            [[LLLocalServer shared] startIfNeeded];
            [[LLStore shared] preRenderAllArtworksOnMainThread];
            [[LLCoreDataBridge shared] syncNow];
            [weakSelf showMiniToast:LLStr(@"Обновлено", @"Synced")];
        }],
        [UIAction actionWithTitle:LLStr(@"Скопировать лог", @"Copy Debug Log") image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(__kindof UIAction *a) {
            [UIPasteboard generalPasteboard].string = [[LLLogger shared] dumpLogs];
            [weakSelf showMiniToast:LLStr(@"Лог скопирован", @"Log copied")];
        }],
    ]];
    menuBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:menuBtn];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *cCfg = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium];
    [closeBtn setImage:[UIImage systemImageNamed:@"xmark.circle.fill" withConfiguration:cCfg] forState:UIControlStateNormal];
    closeBtn.tintColor = [UIColor colorWithWhite:0.32 alpha:1.0];
    [closeBtn addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    closeBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:closeBtn];

    // Two sleek side-by-side action cards: + Track | + Album
    UIControl *addTrackCard = [self makeActionCardWithIcon:@"waveform.badge.plus"
                                                     title:LLStr(@"Добавить трек", @"Add Track")
                                                  subtitle:LLStr(@"В «Понравившиеся»", @"To Liked Tracks")
                                                accentRing:YES
                                                    action:@selector(addAudioTapped)];
    [self.view addSubview:addTrackCard];

    UIControl *addAlbumCard = [self makeActionCardWithIcon:@"square.stack.badge.plus"
                                                     title:LLStr(@"Создать альбом", @"Create Album")
                                                  subtitle:LLStr(@"В «Альбомы»", @"To Albums")
                                                accentRing:NO
                                                    action:@selector(addAlbumTapped)];
    [self.view addSubview:addAlbumCard];

    _tabSegment = [[UISegmentedControl alloc] initWithItems:@[LLStr(@"Треки", @"Tracks"), LLStr(@"Альбомы", @"Albums")]];
    _tabSegment.backgroundColor = ll_bgCard();
    _tabSegment.selectedSegmentTintColor = ll_bgElevated();
    [_tabSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: ll_textMuted(), NSFontAttributeName: [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium]} forState:UIControlStateNormal];
    [_tabSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: ll_textPrimary(), NSFontAttributeName: [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold]} forState:UIControlStateSelected];
    _tabSegment.selectedSegmentIndex = (self.initialTabIndex == 1) ? 1 : 0;
    [_tabSegment addTarget:self action:@selector(tabChanged) forControlEvents:UIControlEventValueChanged];
    _tabSegment.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_tabSegment];

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _tableView.backgroundColor = [UIColor clearColor];
    _tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.rowHeight = 82;
    _tableView.contentInset = UIEdgeInsetsMake(6, 0, 24, 0);
    [_tableView registerClass:[LLTrackRowCell class] forCellReuseIdentifier:@"LLRow"];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_tableView];

    _emptyStateView = [UIView new];
    _emptyStateView.userInteractionEnabled = NO;
    _emptyStateView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_emptyStateView];

    UIImageSymbolConfiguration *eCfg = [UIImageSymbolConfiguration configurationWithPointSize:40 weight:UIImageSymbolWeightLight];
    UIImageView *eImg = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"icloud.and.arrow.up" withConfiguration:eCfg]];
    eImg.tintColor = [UIColor colorWithWhite:0.30 alpha:1.0];
    eImg.translatesAutoresizingMaskIntoConstraints = NO;
    [_emptyStateView addSubview:eImg];

    _emptyLabel = [UILabel new];
    _emptyLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    _emptyLabel.textColor = ll_textMuted();
    _emptyLabel.textAlignment = NSTextAlignmentCenter;
    _emptyLabel.numberOfLines = 0;
    _emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_emptyStateView addSubview:_emptyLabel];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [grabber.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:10],
        [grabber.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [grabber.widthAnchor constraintEqualToConstant:38],
        [grabber.heightAnchor constraintEqualToConstant:5],

        [titleLbl.topAnchor constraintEqualToAnchor:grabber.bottomAnchor constant:18],
        [titleLbl.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [_countLabel.topAnchor constraintEqualToAnchor:titleLbl.bottomAnchor constant:2],
        [_countLabel.leadingAnchor constraintEqualToAnchor:titleLbl.leadingAnchor],

        [closeBtn.centerYAnchor constraintEqualToAnchor:titleLbl.centerYAnchor constant:4],
        [closeBtn.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [closeBtn.widthAnchor constraintEqualToConstant:34],
        [closeBtn.heightAnchor constraintEqualToConstant:34],

        [menuBtn.centerYAnchor constraintEqualToAnchor:closeBtn.centerYAnchor],
        [menuBtn.trailingAnchor constraintEqualToAnchor:closeBtn.leadingAnchor constant:-6],
        [menuBtn.widthAnchor constraintEqualToConstant:34],
        [menuBtn.heightAnchor constraintEqualToConstant:34],

        [addTrackCard.topAnchor constraintEqualToAnchor:_countLabel.bottomAnchor constant:16],
        [addTrackCard.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [addTrackCard.heightAnchor constraintEqualToConstant:68],

        [addAlbumCard.topAnchor constraintEqualToAnchor:addTrackCard.topAnchor],
        [addAlbumCard.leadingAnchor constraintEqualToAnchor:addTrackCard.trailingAnchor constant:10],
        [addAlbumCard.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [addAlbumCard.widthAnchor constraintEqualToAnchor:addTrackCard.widthAnchor],
        [addAlbumCard.heightAnchor constraintEqualToConstant:68],

        [_tabSegment.topAnchor constraintEqualToAnchor:addTrackCard.bottomAnchor constant:14],
        [_tabSegment.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [_tabSegment.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [_tabSegment.heightAnchor constraintEqualToConstant:34],

        [_tableView.topAnchor constraintEqualToAnchor:_tabSegment.bottomAnchor constant:8],
        [_tableView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [_emptyStateView.centerXAnchor constraintEqualToAnchor:_tableView.centerXAnchor],
        [_emptyStateView.centerYAnchor constraintEqualToAnchor:_tableView.centerYAnchor constant:-20],
        [_emptyStateView.widthAnchor constraintEqualToAnchor:_tableView.widthAnchor constant:-64],
        [eImg.topAnchor constraintEqualToAnchor:_emptyStateView.topAnchor],
        [eImg.centerXAnchor constraintEqualToAnchor:_emptyStateView.centerXAnchor],
        [_emptyLabel.topAnchor constraintEqualToAnchor:eImg.bottomAnchor constant:12],
        [_emptyLabel.leadingAnchor constraintEqualToAnchor:_emptyStateView.leadingAnchor],
        [_emptyLabel.trailingAnchor constraintEqualToAnchor:_emptyStateView.trailingAnchor],
        [_emptyLabel.bottomAnchor constraintEqualToAnchor:_emptyStateView.bottomAnchor],
    ]];

    [self reloadData];
}

- (UIControl *)makeActionCardWithIcon:(NSString *)symName title:(NSString *)title subtitle:(NSString *)subtitle accentRing:(BOOL)accentRing action:(SEL)sel {
    UIControl *card = [UIControl new];
    card.backgroundColor = ll_bgCard();
    card.layer.cornerRadius = 15;
    card.layer.borderWidth = 0.5;
    card.layer.borderColor = accentRing ? [UIColor colorWithRed:1.0 green:0.34 blue:0.02 alpha:0.38].CGColor : ll_hairline().CGColor;
    [card addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    card.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *iconBg = [UIView new];
    iconBg.backgroundColor = [UIColor colorWithRed:1.0 green:0.34 blue:0.02 alpha:0.15];
    iconBg.layer.cornerRadius = 10;
    iconBg.userInteractionEnabled = NO;
    iconBg.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:iconBg];

    UIImageSymbolConfiguration *wCfg = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
    UIImage *img = [UIImage systemImageNamed:symName withConfiguration:wCfg];
    if (!img) img = [UIImage systemImageNamed:@"plus.square.on.square" withConfiguration:wCfg];
    UIImageView *iv = [[UIImageView alloc] initWithImage:img];
    iv.tintColor = ll_accent();
    iv.contentMode = UIViewContentModeScaleAspectFit;
    iv.translatesAutoresizingMaskIntoConstraints = NO;
    [iconBg addSubview:iv];

    UILabel *tLbl = [UILabel new];
    tLbl.text = title;
    tLbl.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    tLbl.textColor = ll_textPrimary();
    tLbl.adjustsFontSizeToFitWidth = YES;
    tLbl.minimumScaleFactor = 0.82;
    tLbl.userInteractionEnabled = NO;
    tLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:tLbl];

    UILabel *sLbl = [UILabel new];
    sLbl.text = subtitle;
    sLbl.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
    sLbl.textColor = ll_textMuted();
    sLbl.adjustsFontSizeToFitWidth = YES;
    sLbl.minimumScaleFactor = 0.82;
    sLbl.userInteractionEnabled = NO;
    sLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:sLbl];

    [NSLayoutConstraint activateConstraints:@[
        [iconBg.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:10],
        [iconBg.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [iconBg.widthAnchor constraintEqualToConstant:38],
        [iconBg.heightAnchor constraintEqualToConstant:38],
        [iv.centerXAnchor constraintEqualToAnchor:iconBg.centerXAnchor],
        [iv.centerYAnchor constraintEqualToAnchor:iconBg.centerYAnchor],

        [tLbl.leadingAnchor constraintEqualToAnchor:iconBg.trailingAnchor constant:9],
        [tLbl.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-8],
        [tLbl.bottomAnchor constraintEqualToAnchor:card.centerYAnchor constant:-1],

        [sLbl.leadingAnchor constraintEqualToAnchor:tLbl.leadingAnchor],
        [sLbl.trailingAnchor constraintEqualToAnchor:tLbl.trailingAnchor],
        [sLbl.topAnchor constraintEqualToAnchor:card.centerYAnchor constant:2],
    ]];
    return card;
}

- (void)tabChanged {
    [self reloadData];
}

- (void)reloadData {
    NSArray<LLTrackRecord *> *allT = [[LLStore shared] allTracks];
    NSMutableArray<LLTrackRecord *> *visibleTracks = [NSMutableArray array];
    for (LLTrackRecord *r in allT) {
        if (r.albumId == 0 || r.inLikes) [visibleTracks addObject:r];
    }
    _tracks = visibleTracks;
    _albums = [[LLStore shared] allAlbums];

    [_tabSegment setTitle:[NSString stringWithFormat:@"%@ (%lu)", LLStr(@"Треки", @"Tracks"), (unsigned long)_tracks.count] forSegmentAtIndex:0];
    [_tabSegment setTitle:[NSString stringWithFormat:@"%@ (%lu)", LLStr(@"Альбомы", @"Albums"), (unsigned long)_albums.count] forSegmentAtIndex:1];

    if (_tracks.count == 0 && _albums.count == 0) {
        _countLabel.text = LLStr(@"Только для вас · офлайн", @"Private · local offline");
    } else if (_albums.count == 0) {
        _countLabel.text = [NSString stringWithFormat:@"%@ · %@", ll_pluralTracks(_tracks.count), LLStr(@"только для вас", @"only visible to you")];
    } else {
        _countLabel.text = [NSString stringWithFormat:@"%@ · %@", ll_pluralTracks(_tracks.count), ll_pluralAlbums(_albums.count)];
    }

    BOOL isAlbumsTab = (_tabSegment.selectedSegmentIndex == 1);
    if (isAlbumsTab) {
        _emptyLabel.text = LLStr(@"Здесь появятся ваши локальные альбомы.\nОни сразу попадают в «Библиотека → Альбомы».", @"Your local albums will appear here.\nThey show up directly in Library → Albums.");
        _emptyStateView.hidden = (_albums.count > 0);
    } else {
        _emptyLabel.text = LLStr(@"Здесь появятся ваши локальные треки.\nОни видны только вам и сразу попадают в «Понравившиеся».", @"Your local tracks will appear here.\nThey are private to you and appear in Liked Tracks.");
        _emptyStateView.hidden = (_tracks.count > 0);
    }
    [_tableView reloadData];
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)addAudioTapped {
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [h impactOccurred];
    NSArray<UTType *> *types = @[UTTypeAudio, UTTypeMP3, UTTypeMPEG4Audio, UTTypeWAV, UTTypeAIFF];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)addAlbumTapped {
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [h impactOccurred];
    LLAlbumEditorViewController *ed = [LLAlbumEditorViewController new];
    __weak typeof(self) weakSelf = self;
    ed.onComplete = ^{
        LLManagerViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_tabSegment.selectedSegmentIndex = 1;
        [strongSelf reloadData];
    };
    ed.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:ed animated:YES completion:nil];
}

- (void)openAlbumEditor:(LLAlbumRecord *)alb {
    LLAlbumEditorViewController *ed = [LLAlbumEditorViewController new];
    ed.editingAlbum = alb;
    __weak typeof(self) weakSelf = self;
    ed.onComplete = ^{ [weakSelf reloadData]; };
    ed.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:ed animated:YES completion:nil];
}

- (void)showMiniToast:(NSString *)msg {
    UILabel *toast = [UILabel new];
    toast.text = [NSString stringWithFormat:@"  %@  ", msg];
    toast.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    toast.textColor = ll_textPrimary();
    toast.backgroundColor = [UIColor colorWithWhite:0.18 alpha:0.95];
    toast.layer.cornerRadius = 16;
    toast.clipsToBounds = YES;
    toast.alpha = 0;
    toast.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:toast];
    [NSLayoutConstraint activateConstraints:@[
        [toast.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [toast.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-18],
        [toast.heightAnchor constraintEqualToConstant:32],
    ]];
    [UIView animateWithDuration:0.2 animations:^{ toast.alpha = 1; } completion:^(BOOL f) {
        [UIView animateWithDuration:0.25 delay:1.1 options:0 animations:^{ toast.alpha = 0; } completion:^(BOOL f2) {
            [toast removeFromSuperview];
        }];
    }];
}

- (void)openEditorForExisting:(LLTrackRecord *)r {
    LLTrackEditorViewController *ed = [LLTrackEditorViewController new];
    ed.editingRecord = r;
    ed.initialTitle = r.title;
    ed.initialArtist = r.artist;
    ed.initialBadge = r.badge;
    ed.initialShowCoverBadge = r.showCoverBadge;
    NSString *ap = [[LLStore shared] artworkPathForRecord:r];
    if (ap) ed.initialArtworkData = [NSData dataWithContentsOfFile:ap];
    double mb = r.fileSize / (1024.0 * 1024.0);
    ed.metaSubtitle = [NSString stringWithFormat:@"%@ · %@ · %.1f %@", r.fileName.pathExtension.uppercaseString, ll_formatDuration(r.durationMs), mb, LLStr(@"МБ", @"MB")];
    __weak typeof(self) weakSelf = self;
    ed.onComplete = ^{ [weakSelf reloadData]; };
    ed.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:ed animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;

    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
    NSString *defTitle = url.URLByDeletingPathExtension.lastPathComponent;
    NSString *defArtist = @"";
    NSData *artData = nil;

    for (AVMetadataItem *item in asset.commonMetadata) {
        if ([item.commonKey isEqualToString:AVMetadataCommonKeyTitle] && item.stringValue.length > 0) defTitle = item.stringValue;
        else if ([item.commonKey isEqualToString:AVMetadataCommonKeyArtist] && item.stringValue.length > 0) defArtist = item.stringValue;
        else if ([item.commonKey isEqualToString:AVMetadataCommonKeyArtwork] && item.dataValue.length > 0) artData = item.dataValue;
    }
    if (defArtist.length == 0) {
        NSRange dash = [defTitle rangeOfString:@" - "];
        if (dash.location != NSNotFound && dash.location > 0) {
            defArtist = [defTitle substringToIndex:dash.location];
            defTitle = [defTitle substringFromIndex:dash.location + 3];
        } else {
            defArtist = LLStr(@"Локальный трек", @"Local Track");
        }
    }

    CMTime dur = asset.duration;
    int64_t durMs = (CMTIME_IS_NUMERIC(dur) && dur.timescale > 0) ? (int64_t)(CMTimeGetSeconds(dur) * 1000.0) : 0;
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:url.path error:nil];
    double mb = [attrs[NSFileSize] doubleValue] / (1024.0 * 1024.0);
    NSString *ext = url.pathExtension.length ? url.pathExtension.uppercaseString : @"AUDIO";

    LLTrackEditorViewController *ed = [LLTrackEditorViewController new];
    ed.sourceAudioURL = url;
    ed.initialTitle = defTitle;
    ed.initialArtist = defArtist;
    ed.initialBadge = kLLDefaultBadge;
    ed.initialShowCoverBadge = YES;
    ed.initialArtworkData = artData;
    ed.metaSubtitle = durMs > 0
        ? [NSString stringWithFormat:@"%@ · %@ · %.1f %@", ext, ll_formatDuration(durMs), mb, LLStr(@"МБ", @"MB")]
        : [NSString stringWithFormat:@"%@ · %.1f %@", ext, mb, LLStr(@"МБ", @"MB")];
    __weak typeof(self) weakSelf = self;
    ed.onComplete = ^{
        LLManagerViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_tabSegment.selectedSegmentIndex = 0;
        [strongSelf reloadData];
    };
    ed.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:ed animated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (_tabSegment.selectedSegmentIndex == 1) ? (NSInteger)_albums.count : (NSInteger)_tracks.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    LLTrackRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"LLRow" forIndexPath:indexPath];
    __weak typeof(self) weakSelf = self;

    if (_tabSegment.selectedSegmentIndex == 1) {
        LLAlbumRecord *alb = _albums[indexPath.row];
        cell.titleLbl.text = [alb displayTitle];
        cell.titleLbl.alpha = 1.0;
        cell.artView.alpha = 1.0;
        cell.heartBtn.hidden = YES;
        cell.onHeartTap = nil;
        int64_t totalMs = 0;
        for (NSNumber *tn in alb.trackIds) {
            LLTrackRecord *tr = [[LLStore shared] trackWithId:tn.longLongValue];
            if (tr) totalMs += tr.durationMs;
        }
        cell.subLbl.text = [NSString stringWithFormat:@"%@ · %@ · %@", alb.artist, ll_pluralTracks(alb.trackIds.count), ll_formatDuration(totalMs)];
        cell.artView.image = [UIImage imageWithData:[[LLStore shared] preRenderedArtworkBytesForAlbumId:alb.albumId]];

        cell.moreBtn.menu = [UIMenu menuWithTitle:@"" children:@[
            [UIAction actionWithTitle:LLStr(@"Редактировать альбом", @"Edit Album") image:[UIImage systemImageNamed:@"pencil"] identifier:nil handler:^(__kindof UIAction *a) {
                [weakSelf openAlbumEditor:alb];
            }],
            [UIAction actionWithTitle:LLStr(@"Удалить альбом", @"Delete Album") image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(__kindof UIAction *a) {
                NSArray<NSNumber *> *remIds = [[LLStore shared] removeAlbumId:alb.albumId deleteTracks:YES];
                [[LLCoreDataBridge shared] deleteAlbumFromCoreData:alb.albumId removedTrackIds:remIds];
                [weakSelf reloadData];
            }],
        ]];
        if (@available(iOS 15.0, *)) {
            UIAction *delAct = (UIAction *)cell.moreBtn.menu.children.lastObject;
            delAct.attributes = UIMenuElementAttributesDestructive;
        }
        return cell;
    }

    LLTrackRecord *r = _tracks[indexPath.row];
    cell.titleLbl.text = [r displayTitle];
    cell.titleLbl.alpha = r.inLikes ? 1.0 : 0.58;
    cell.artView.alpha = r.inLikes ? 1.0 : 0.62;
    cell.subLbl.text = r.inLikes
        ? [NSString stringWithFormat:@"%@ · %@", r.artist, ll_formatDuration(r.durationMs)]
        : [NSString stringWithFormat:@"%@ · %@ · %@", r.artist, ll_formatDuration(r.durationMs), LLStr(@"скрыт из лайков", @"not in Likes")];
    cell.artView.image = [UIImage imageWithData:[[LLStore shared] preRenderedArtworkBytesForTrackId:r.trackId]];

    cell.heartBtn.hidden = NO;
    UIImageSymbolConfiguration *hCfg = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightMedium];
    [cell.heartBtn setImage:[UIImage systemImageNamed:(r.inLikes ? @"heart.fill" : @"heart") withConfiguration:hCfg] forState:UIControlStateNormal];
    cell.heartBtn.tintColor = r.inLikes ? ll_accent() : [UIColor colorWithWhite:0.42 alpha:1.0];
    cell.onHeartTap = ^{
        UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [h impactOccurred];
        BOOL nextLiked = !r.inLikes;
        [[LLStore shared] setTrackId:r.trackId inLikes:nextLiked];
        [[LLCoreDataBridge shared] syncNow];
        [weakSelf reloadData];
        [weakSelf showMiniToast:(nextLiked ? LLStr(@"Возвращён в Понравившиеся", @"Restored to Likes") : LLStr(@"Убран из Понравившихся", @"Removed from Likes"))];
    };

    NSString *toggleTitle = r.inLikes ? LLStr(@"Убрать из Лайков", @"Remove from Likes") : LLStr(@"Вернуть в Лайки", @"Restore to Likes");
    NSString *toggleSym = r.inLikes ? @"heart.slash" : @"heart.fill";
    cell.moreBtn.menu = [UIMenu menuWithTitle:@"" children:@[
        [UIAction actionWithTitle:toggleTitle image:[UIImage systemImageNamed:toggleSym] identifier:nil handler:^(__kindof UIAction *a) {
            BOOL nextLiked = !r.inLikes;
            [[LLStore shared] setTrackId:r.trackId inLikes:nextLiked];
            [[LLCoreDataBridge shared] syncNow];
            [weakSelf reloadData];
            [weakSelf showMiniToast:(nextLiked ? LLStr(@"Возвращён в Понравившиеся", @"Restored to Likes") : LLStr(@"Убран из Понравившихся", @"Removed from Likes"))];
        }],
        [UIAction actionWithTitle:LLStr(@"Редактировать", @"Edit") image:[UIImage systemImageNamed:@"pencil"] identifier:nil handler:^(__kindof UIAction *a) {
            [weakSelf openEditorForExisting:r];
        }],
        [UIAction actionWithTitle:LLStr(@"Удалить полностью", @"Delete Permanently") image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(__kindof UIAction *a) {
            [[LLCoreDataBridge shared] deleteTrackFromCoreData:r.trackId];
            [[LLStore shared] removeTrackId:r.trackId];
            [weakSelf reloadData];
        }],
    ]];
    if (@available(iOS 15.0, *)) {
        UIAction *delAct = (UIAction *)cell.moreBtn.menu.children.lastObject;
        delAct.attributes = UIMenuElementAttributesDestructive;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_tabSegment.selectedSegmentIndex == 1) {
        [self openAlbumEditor:_albums[indexPath.row]];
    } else {
        [self openEditorForExisting:_tracks[indexPath.row]];
    }
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    __weak typeof(self) weakSelf = self;
    if (_tabSegment.selectedSegmentIndex == 1) {
        LLAlbumRecord *alb = _albums[indexPath.row];
        UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:LLStr(@"Удалить", @"Delete") handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
            NSArray<NSNumber *> *remIds = [[LLStore shared] removeAlbumId:alb.albumId deleteTracks:YES];
            [[LLCoreDataBridge shared] deleteAlbumFromCoreData:alb.albumId removedTrackIds:remIds];
            [weakSelf reloadData];
            done(YES);
        }];
        return [UISwipeActionsConfiguration configurationWithActions:@[del]];
    }
    LLTrackRecord *r = _tracks[indexPath.row];
    UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:LLStr(@"Удалить", @"Delete") handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
        [[LLCoreDataBridge shared] deleteTrackFromCoreData:r.trackId];
        [[LLStore shared] removeTrackId:r.trackId];
        [weakSelf reloadData];
        done(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[del]];
}

@end

#pragma mark - 1:1 Pixel-Matched Header Button (Likes next to ↓ & Opened Album next to ⋯ ONLY)

typedef NS_ENUM(NSInteger, LLScreenMode) {
    LLScreenModeNone = 0,
    LLScreenModeLikes = 1,
    LLScreenModeAlbum = 2,
};

@interface LLUIManager : NSObject
+ (instancetype)shared;
- (void)handleViewDidAppearForVC:(UIViewController *)vc isExplicitAlbumVC:(BOOL)isAlbumVC;
- (void)handleViewWillDisappearForVC:(UIViewController *)vc;
- (void)presentManagerWithInitialTab:(NSInteger)tabIndex;
- (void)presentManager;
- (void)installGlobalGestureIfNeeded;
@end

@implementation LLUIManager {
    BOOL _gestureInstalled;
    LLScreenMode _lastTappedMode;
}

+ (instancetype)shared {
    static LLUIManager *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [LLUIManager new]; });
    return inst;
}

- (UIWindow *)activeKeyWindow {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]] && scene.activationState == UISceneActivationStateForegroundActive) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *w in ws.windows) if (w.isKeyWindow) return w;
            if (ws.windows.firstObject) return ws.windows.firstObject;
        }
    }
    return nil;
}

- (UIViewController *)topViewController {
    UIViewController *vc = [self activeKeyWindow].rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

- (void)installGlobalGestureIfNeeded {
    if (_gestureInstalled) return;
    UIWindow *w = [self activeKeyWindow];
    if (!w) return;
    _gestureInstalled = YES;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(presentManager)];
    tap.numberOfTouchesRequired = 2;
    tap.numberOfTapsRequired = 2;
    tap.cancelsTouchesInView = NO;
    [w addGestureRecognizer:tap];
}

- (UIScrollView *)findPrimaryScrollViewIn:(UIView *)root {
    if (!root) return nil;
    UIScrollView *best = nil;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    while (stack.count > 0) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([v isKindOfClass:[UIScrollView class]] && v.bounds.size.height > 250 && v.bounds.size.width > 250) {
            UIScrollView *sv = (UIScrollView *)v;
            if (!best || sv.bounds.size.height > best.bounds.size.height) best = sv;
        }
        for (UIView *sub in v.subviews) [stack addObject:sub];
    }
    return best;
}

- (NSString *)findTopHeaderTextIn:(UIView *)root {
    if (!root) return nil;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    NSInteger visited = 0;
    NSString *fallbackLabel = nil;
    while (stack.count > 0 && visited < 600) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        visited++;
        if (v.hidden || v.alpha < 0.1) continue;
        if ([v isKindOfClass:[UITextField class]]) {
            CGRect r = [v convertRect:v.bounds toView:root];
            if (r.origin.y >= 15 && r.origin.y < 230) {
                UITextField *tf = (UITextField *)v;
                NSString *ph = tf.placeholder ?: tf.attributedPlaceholder.string;
                if (ph.length > 0) return ph;
            }
        } else if ([v isKindOfClass:[UILabel class]]) {
            CGRect r = [v convertRect:v.bounds toView:root];
            if (r.origin.y >= 15 && r.origin.y < 230) {
                NSString *t = ((UILabel *)v).text;
                if (t.length > 0 && ([t localizedCaseInsensitiveContainsString:@"альбом"] ||
                                     [t localizedCaseInsensitiveContainsString:@"album"] ||
                                     [t localizedCaseInsensitiveContainsString:@"плейлист"] ||
                                     [t localizedCaseInsensitiveContainsString:@"playlist"] ||
                                     [t localizedCaseInsensitiveContainsString:@"трек"] ||
                                     [t localizedCaseInsensitiveContainsString:@"track"] ||
                                     [t isEqualToString:@"Понравившиеся"] ||
                                     [t isEqualToString:@"Liked tracks"])) {
                    fallbackLabel = t;
                }
            }
        }
        for (UIView *sub in v.subviews) [stack addObject:sub];
    }
    return fallbackLabel;
}

// Detect large centered square album artwork near top (unique to Opened Album detail screen!)
- (BOOL)hasCenteredAlbumArtworkIn:(UIView *)root {
    if (!root || !root.layer) return NO;
    CGFloat viewW = root.bounds.size.width;
    NSMutableArray<CALayer *> *stack = [NSMutableArray arrayWithObject:root.layer];
    NSInteger visited = 0;
    while (stack.count > 0 && visited < 600) {
        CALayer *l = stack.lastObject;
        [stack removeLastObject];
        visited++;
        if (l.hidden || l.opacity < 0.1) continue;
        CGRect r = [l convertRect:l.bounds toLayer:root.layer];
        if (r.size.width >= 135 && r.size.width <= 265 &&
            fabs(r.size.width - r.size.height) < 12 &&
            fabs(CGRectGetMidX(r) - viewW * 0.5) < 28 &&
            r.origin.y >= 60 && r.origin.y <= 210) {
            return YES;
        }
        for (CALayer *sub in l.sublayers) [stack addObject:sub];
    }
    return NO;
}

// Detect top-left square track artwork (Track Detail / Profile avatar) — never present on Likes!
- (BOOL)hasTopLeftTrackArtworkIn:(UIView *)root safeTop:(CGFloat)safeTop {
    if (!root || !root.layer) return NO;
    CGFloat viewW = root.bounds.size.width;
    NSMutableArray<CALayer *> *stack = [NSMutableArray arrayWithObject:root.layer];
    NSInteger visited = 0;
    while (stack.count > 0 && visited < 600) {
        CALayer *l = stack.lastObject;
        [stack removeLastObject];
        visited++;
        if (l.hidden || l.opacity < 0.1) continue;
        CGRect r = [l convertRect:l.bounds toLayer:root.layer];
        if (r.size.width >= 76.0 && r.size.width <= 165.0 &&
            fabs(r.size.width - r.size.height) < 12.0 &&
            r.origin.x >= 4.0 && r.origin.x <= viewW * 0.16 &&
            r.origin.y >= (safeTop + 30.0) && r.origin.y <= (safeTop + 155.0)) {
            return YES;
        }
        for (CALayer *sub in l.sublayers) [stack addObject:sub];
    }
    return NO;
}

// Find exact Y of the big white circular Play button (exact same centerY as ↓ in Likes and ⋯ in Album!)
- (CGFloat)findPlayButtonCenterYInView:(UIView *)root minY:(CGFloat)minY maxY:(CGFloat)maxY {
    if (!root || !root.layer) return -1.0;
    CGFloat viewW = root.bounds.size.width;
    NSMutableArray<CALayer *> *stack = [NSMutableArray arrayWithObject:root.layer];
    NSInteger visited = 0;
    CGFloat fallbackSquareY = -1.0;
    while (stack.count > 0 && visited < 700) {
        CALayer *l = stack.lastObject;
        [stack removeLastObject];
        visited++;
        if (l.hidden || l.opacity < 0.1) continue;

        CGRect r = [l convertRect:l.bounds toLayer:root.layer];
        if (r.size.width >= 42 && r.size.width <= 62 &&
            fabs(r.size.width - r.size.height) < 4 &&
            r.origin.x > viewW * 0.74 &&
            r.origin.y >= minY && r.origin.y <= maxY) {
            BOOL isWhite = NO;
            CGColorRef cgCol = l.backgroundColor;
            if (!cgCol && [l isKindOfClass:[CAShapeLayer class]]) {
                cgCol = ((CAShapeLayer *)l).fillColor;
            }
            if (cgCol) {
                CGFloat rC = 0, gC = 0, bC = 0, aC = 0;
                UIColor *bg = [UIColor colorWithCGColor:cgCol];
                if ([bg getRed:&rC green:&gC blue:&bC alpha:&aC] && rC > 0.85 && gC > 0.85 && bC > 0.85 && aC > 0.8) isWhite = YES;
                else if ([bg getWhite:&rC alpha:&aC] && rC > 0.85 && aC > 0.8) isWhite = YES;
            }
            if (isWhite || l.cornerRadius >= 20.0) {
                return CGRectGetMidY(r);
            }
            if (fallbackSquareY < 0 && r.size.width >= 44 && r.size.width <= 54 && r.origin.x > viewW * 0.78) {
                fallbackSquareY = CGRectGetMidY(r);
            }
        }
        for (CALayer *sub in l.sublayers) [stack addObject:sub];
    }
    return fallbackSquareY;
}

// Draw exact 19.5pt outer diameter circle + crisp centered plus (1:1 match to SoundCloud's ↓ circle!)
- (UIImage *)drawMatchedPlusCircleImage:(CGFloat)diameter {
    CGSize sz = CGSizeMake(diameter, diameter);
    UIGraphicsImageRenderer *ren = [[UIGraphicsImageRenderer alloc] initWithSize:sz];
    UIImage *img = [ren imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGFloat stroke = 1.45;
        UIColor *col = [UIColor colorWithWhite:0.84 alpha:1.0];
        [col setStroke];

        CGRect circleRect = CGRectInset(CGRectMake(0, 0, diameter, diameter), stroke * 0.5, stroke * 0.5);
        UIBezierPath *circle = [UIBezierPath bezierPathWithOvalInRect:circleRect];
        circle.lineWidth = stroke;
        [circle stroke];

        CGFloat mid = diameter * 0.5;
        CGFloat arm = diameter * 0.24;
        UIBezierPath *plus = [UIBezierPath bezierPath];
        plus.lineWidth = stroke;
        plus.lineCapStyle = kCGLineCapRound;
        [plus moveToPoint:CGPointMake(mid - arm, mid)];
        [plus addLineToPoint:CGPointMake(mid + arm, mid)];
        [plus moveToPoint:CGPointMake(mid, mid - arm)];
        [plus addLineToPoint:CGPointMake(mid, mid + arm)];
        [plus stroke];
    }];
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

- (UIButton *)makeNativeHeaderAddButtonForMode:(LLScreenMode)mode {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.tag = (mode == LLScreenModeAlbum) ? (kLLHeaderButtonTag + 1) : kLLHeaderButtonTag;
    [btn setImage:[self drawMatchedPlusCircleImage:19.5] forState:UIControlStateNormal];
    btn.layer.zPosition = 999;
    btn.accessibilityLabel = LLStr(@"Локальная музыка", @"Local Music");
    [btn addTarget:self action:@selector(headerBtnDown:) forControlEvents:UIControlEventTouchDown];
    [btn addTarget:self action:@selector(headerBtnUp:) forControlEvents:UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [btn addTarget:self action:@selector(headerBtnTapped:) forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)headerBtnDown:(UIButton *)btn {
    [UIView animateWithDuration:0.12 animations:^{ btn.transform = CGAffineTransformMakeScale(0.86, 0.86); btn.alpha = 0.65; }];
}

- (void)headerBtnUp:(UIButton *)btn {
    [UIView animateWithDuration:0.18 animations:^{ btn.transform = CGAffineTransformIdentity; btn.alpha = 1.0; }];
}

- (void)headerBtnTapped:(UIButton *)btn {
    [UIView animateWithDuration:0.18 animations:^{ btn.transform = CGAffineTransformIdentity; btn.alpha = 1.0; }];
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [h impactOccurred];
    BOOL isAlbum = (btn.tag == (kLLHeaderButtonTag + 1));
    _lastTappedMode = isAlbum ? LLScreenModeAlbum : LLScreenModeLikes;
    [self presentManagerWithInitialTab:(isAlbum ? 1 : 0)];
}

- (void)removeButtonsInViewTree:(UIView *)root {
    if (!root) return;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    while (stack.count > 0) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if (v.tag == kLLHeaderButtonTag || v.tag == (kLLHeaderButtonTag + 1)) {
            [v removeFromSuperview];
            continue;
        }
        for (UIView *sub in [v.subviews copy]) [stack addObject:sub];
    }
}

- (BOOL)hasProfileOrPagerAncestor:(UIViewController *)vc {
    UIViewController *p = vc.parentViewController;
    int guard = 0;
    while (p && guard < 8) {
        guard++;
        if ([p isKindOfClass:[UIPageViewController class]]) return YES;
        NSString *pcls = NSStringFromClass([p class]);
        if (![pcls containsString:@"UIHostingController"] &&
            ([pcls localizedCaseInsensitiveContainsString:@"Profile"] ||
             [pcls localizedCaseInsensitiveContainsString:@"UserProfile"])) {
            return YES;
        }
        p = p.parentViewController;
    }
    return NO;
}

- (void)placeButtonOnVC:(UIViewController *)vc mode:(LLScreenMode)mode exactPlayY:(CGFloat)playYInVC {
    if (!vc || !vc.view.window || playYInVC <= 0) return;
    UIScrollView *sv = [self findPrimaryScrollViewIn:vc.view];
    UIView *host = sv ?: vc.view;
    NSInteger wantTag = (mode == LLScreenModeAlbum) ? (kLLHeaderButtonTag + 1) : kLLHeaderButtonTag;

    // Already placed on THIS exact scrollView with the right mode -> DO NOT MOVE (prevents pull-to-refresh drift!)
    UIButton *existing = (UIButton *)[host viewWithTag:wantTag];
    if (existing) {
        [host bringSubviewToFront:existing];
        return;
    }

    // Do not attach mid-pull-to-refresh; wait for calm state
    if (sv && (sv.isDragging || sv.isTracking || sv.isDecelerating || (sv.refreshControl && sv.refreshControl.isRefreshing))) {
        return;
    }

    // Remove any button with the other mode's tag inside this VC
    [self removeButtonsInViewTree:vc.view];

    UIButton *btn = [self makeNativeHeaderAddButtonForMode:mode];
    [host addSubview:btn];

    CGFloat btnSize = 44.0;
    CGFloat targetXInVC = 64.0;
    CGPoint ptInHost = [host convertPoint:CGPointMake(targetXInVC, playYInVC) fromView:vc.view];

    btn.frame = CGRectMake(ptInHost.x - btnSize * 0.5, ptInHost.y - btnSize * 0.5, btnSize, btnSize);
    [host bringSubviewToFront:btn];
    NSString *shortCls = NSStringFromClass([vc class]);
    if (shortCls.length > 48) shortCls = [shortCls substringToIndex:48];
    LLLog(@"Placed + mode=%ld vc=%@ frame=%@ playY=%.1f", (long)mode, shortCls, NSStringFromCGRect(btn.frame), playYInVC);
}

- (void)classifyAndAttachOnVC:(UIViewController *)vc isExplicitAlbumVC:(BOOL)isAlbumVC {
    if (!vc || !vc.view.window) return;
    [self installGlobalGestureIfNeeded];

    NSString *cls = NSStringFromClass([vc class]);
    NSString *shortCls = (cls.length > 48) ? [cls substringToIndex:48] : cls;
    CGFloat safeTop = vc.view.safeAreaInsets.top;
    if (safeTop < 20) safeTop = vc.view.window.safeAreaInsets.top;
    CGRect winRect = [vc.view convertRect:vc.view.bounds toView:nil];
    CGFloat screenH = vc.view.window.bounds.size.height;

    // Never attach on embedded/non-fullscreen views (e.g. Profile inner tabs)
    if ([self hasProfileOrPagerAncestor:vc] || winRect.origin.y > 40.0 || (screenH > 0 && winRect.size.height < screenH * 0.72)) {
        [self removeButtonsInViewTree:vc.view];
        return;
    }

    // 1. Opened Album detail: ONLY on OUR local plugin albums (soundcloud:playlists:9900...)!
    BOOL isAlbumScreen = isAlbumVC ||
                         [cls localizedCaseInsensitiveContainsString:@"VPlaylistDetailHostingController"] ||
                         [self hasCenteredAlbumArtworkIn:vc.view];
    if (isAlbumScreen) {
        NSNumber *claimedAid = objc_getAssociatedObject(vc, kLLAssocLocalAlbumIdKey);
        if (!claimedAid) {
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (gLLPendingLocalAlbumId > 0 &&
                (now - gLLPendingLocalAlbumTime) < 4.0 &&
                gLLPendingLocalAlbumTime >= gLLLastStationOrExternalTime) {
                claimedAid = @(gLLPendingLocalAlbumId);
                objc_setAssociatedObject(vc, kLLAssocLocalAlbumIdKey, claimedAid, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                gLLPendingLocalAlbumId = 0;
                gLLPendingLocalAlbumTime = 0;
            }
        }
        if (claimedAid.longLongValue <= 0) {
            LLLog(@"Classify -> Skip external album/station cls=%@", shortCls);
            [self removeButtonsInViewTree:vc.view];
            return;
        }
        CGFloat albumPlayY = [self findPlayButtonCenterYInView:vc.view minY:295.0 maxY:560.0];
        if (albumPlayY > 0) {
            LLLog(@"Classify -> LocalAlbumDetail (aid=%lld) cls=%@ playY=%.1f", claimedAid.longLongValue, shortCls, albumPlayY);
            [self placeButtonOnVC:vc mode:LLScreenModeAlbum exactPlayY:albumPlayY];
            return;
        }
        [self removeButtonsInViewTree:vc.view];
        return;
    }

    // 2. My Likes screen ONLY:
    //    Reject Track Detail / Profile screens that have a top-left square artwork near safeTop
    if ([self hasTopLeftTrackArtworkIn:vc.view safeTop:safeTop]) {
        LLLog(@"Classify -> Skip TrackDetail/Profile (top-left artwork) cls=%@", shortCls);
        [self removeButtonsInViewTree:vc.view];
        return;
    }

    //    Must NOT be Albums/Playlists/Profile/Stations/Downloads/History AND MUST have the real circular Play button in the tighter Likes header band (safeTop + 115..172)!
    //    Zero fallback when playY < 0 -> guarantees ZERO button on Albums list, Profile, Home, Feed, Search, Settings, Track Detail, Station!
    NSString *navT = vc.navigationItem.title ?: @"";
    NSString *vcT  = vc.title ?: @"";
    NSString *topText = [self findTopHeaderTextIn:vc.view] ?: @"";
    NSString *topLower = topText.lowercaseString;
    if ([navT isEqualToString:@"Альбомы"] || [navT isEqualToString:@"Albums"] ||
        [vcT isEqualToString:@"Альбомы"] || [vcT isEqualToString:@"Albums"] ||
        [navT isEqualToString:@"Плейлисты"] || [navT isEqualToString:@"Playlists"] ||
        [navT isEqualToString:@"Профиль"] || [navT isEqualToString:@"Profile"] ||
        [topLower containsString:@"альбом"] || [topLower containsString:@"album"] ||
        [topLower containsString:@"плейлист"] || [topLower containsString:@"playlist"] ||
        [topLower containsString:@"станции"] || [topLower containsString:@"stations"] ||
        [topLower containsString:@"загрузки"] || [topLower containsString:@"downloads"] ||
        [topLower containsString:@"история"] || [topLower containsString:@"history"]) {
        [self removeButtonsInViewTree:vc.view];
        return;
    }

    CGFloat likesPlayY = [self findPlayButtonCenterYInView:vc.view minY:(safeTop + 115.0) maxY:(safeTop + 172.0)];
    if (likesPlayY > 0) {
        LLLog(@"Classify -> Likes cls=%@ playY=%.1f safeTop=%.1f", shortCls, likesPlayY, safeTop);
        [self placeButtonOnVC:vc mode:LLScreenModeLikes exactPlayY:likesPlayY];
        return;
    }

    // Any other NaryaScreenHostingController (Albums list, Profile, Home, Feed, Search, Settings, Track Detail, Station): NO button!
    LLLog(@"Classify -> None cls=%@ safeTop=%.1f", shortCls, safeTop);
    [self removeButtonsInViewTree:vc.view];
}

- (void)handleViewDidAppearForVC:(UIViewController *)vc isExplicitAlbumVC:(BOOL)isAlbumVC {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self classifyAndAttachOnVC:vc isExplicitAlbumVC:isAlbumVC];
    });
    // Follow-up passes in case SwiftUI lays out the search bar or album cover slightly after viewDidAppear
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self classifyAndAttachOnVC:vc isExplicitAlbumVC:isAlbumVC];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.55 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self classifyAndAttachOnVC:vc isExplicitAlbumVC:isAlbumVC];
    });
}

- (void)handleViewWillDisappearForVC:(UIViewController *)vc {
    if (!vc) return;
    if (objc_getAssociatedObject(vc, kLLAssocLocalAlbumIdKey) != nil) {
        gLLPendingLocalAlbumId = 0;
        gLLPendingLocalAlbumTime = 0;
    }
    if (vc.isMovingFromParentViewController || vc.isBeingDismissed) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self removeButtonsInViewTree:vc.view];
        });
    }
}

- (void)presentManagerWithInitialTab:(NSInteger)tabIndex {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *top = [self topViewController];
        if (!top || [top isKindOfClass:[LLManagerViewController class]] || [top isKindOfClass:[LLTrackEditorViewController class]] || [top isKindOfClass:[LLAlbumEditorViewController class]]) return;
        LLManagerViewController *mgr = [LLManagerViewController new];
        mgr.initialTabIndex = tabIndex;
        mgr.modalPresentationStyle = UIModalPresentationPageSheet;
        [top presentViewController:mgr animated:YES completion:nil];
    });
}

- (void)presentManager {
    [self presentManagerWithInitialTab:(_lastTappedMode == LLScreenModeAlbum ? 1 : 0)];
}

@end

#pragma mark - Runtime Swizzling (CoreData, UIViewController, LikeCommand, AVURLAsset, NSURLSessionConfiguration)

static IMP orig_executeFetchRequest = NULL;
static IMP orig_deleteObject = NULL;
static IMP orig_executeRequest = NULL;
static IMP orig_viewDidAppear = NULL;
static IMP orig_viewWillDisappear = NULL;
static IMP orig_avURLAssetInit = NULL;
static IMP orig_defaultSessionConfig = NULL;
static IMP orig_ephemeralSessionConfig = NULL;
static IMP orig_sessionWithConfig = NULL;
static IMP orig_sessionWithConfigDelegate = NULL;
static IMP orig_deleteLikedTrack = NULL;

static void ll_injectProtocolIntoConfig(NSURLSessionConfiguration *cfg) {
    if (!cfg) return;
    @try {
        NSArray<Class> *cur = cfg.protocolClasses ?: @[];
        if ([cur containsObject:[LLArtworkURLProtocol class]]) return;
        NSMutableArray<Class> *next = [NSMutableArray arrayWithObject:[LLArtworkURLProtocol class]];
        [next addObjectsFromArray:cur];
        cfg.protocolClasses = next;
    } @catch (NSException *ex) {}
}

static NSURLSessionConfiguration *ll_defaultSessionConfig(id self, SEL _cmd) {
    typedef NSURLSessionConfiguration *(*Fn)(id, SEL);
    NSURLSessionConfiguration *cfg = ((Fn)orig_defaultSessionConfig)(self, _cmd);
    ll_injectProtocolIntoConfig(cfg);
    return cfg;
}

static NSURLSessionConfiguration *ll_ephemeralSessionConfig(id self, SEL _cmd) {
    typedef NSURLSessionConfiguration *(*Fn)(id, SEL);
    NSURLSessionConfiguration *cfg = ((Fn)orig_ephemeralSessionConfig)(self, _cmd);
    ll_injectProtocolIntoConfig(cfg);
    return cfg;
}

static NSURLSession *ll_sessionWithConfig(id self, SEL _cmd, NSURLSessionConfiguration *cfg) {
    ll_injectProtocolIntoConfig(cfg);
    typedef NSURLSession *(*Fn)(id, SEL, id);
    return ((Fn)orig_sessionWithConfig)(self, _cmd, cfg);
}

static NSURLSession *ll_sessionWithConfigDelegate(id self, SEL _cmd, NSURLSessionConfiguration *cfg, id del, NSOperationQueue *q) {
    ll_injectProtocolIntoConfig(cfg);
    typedef NSURLSession *(*Fn)(id, SEL, id, id, id);
    return ((Fn)orig_sessionWithConfigDelegate)(self, _cmd, cfg, del, q);
}

static BOOL ll_isLikesCandidateVC(UIViewController *vc) {
    if (!vc) return NO;
    NSString *cls = NSStringFromClass([vc class]);
    if ([cls localizedCaseInsensitiveContainsString:@"LikedTracks"]) return YES;
    NSString *t1 = vc.navigationItem.title ?: @"";
    NSString *t2 = vc.title ?: @"";
    for (NSString *t in @[t1, t2]) {
        if ([t isEqualToString:@"Понравившиеся"] || [t isEqualToString:@"Liked tracks"] || [t isEqualToString:@"Likes"]) return YES;
    }
    return NO;
}

static BOOL ll_isAlbumDetailVC(UIViewController *vc) {
    if (!vc) return NO;
    NSString *cls = NSStringFromClass([vc class]);
    return [cls localizedCaseInsensitiveContainsString:@"VPlaylistDetailHostingController"];
}

static void ll_deleteLikedTrack(id self, SEL _cmd, id playable) {
    int64_t localTid = 0;
    @try {
        if (playable && [playable respondsToSelector:@selector(valueForKey:)]) {
            NSString *urn = [playable valueForKey:@"urnString"];
            if ([urn isKindOfClass:[NSString class]] && [urn hasPrefix:kLLLocalTrackURNPrefix]) {
                NSString *digits = [[urn componentsSeparatedByString:@":"] lastObject];
                localTid = [digits longLongValue];
            }
        }
    } @catch (NSException *ex) {}

    if (localTid > 0) {
        LLLog(@"User unliked local track %lld via SoundCloud UI -> hiding from Likes, keeping in menu", localTid);
        [[LLStore shared] setTrackId:localTid inLikes:NO];
        gLLAllowLocalDelete = YES;
        typedef void (*Fn)(id, SEL, id);
        ((Fn)orig_deleteLikedTrack)(self, _cmd, playable);
        gLLAllowLocalDelete = NO;
        return;
    }
    typedef void (*Fn)(id, SEL, id);
    ((Fn)orig_deleteLikedTrack)(self, _cmd, playable);
}

static NSArray *ll_executeFetchRequest(NSManagedObjectContext *self, SEL _cmd, NSFetchRequest *req, NSError **err) {
    [[LLCoreDataBridge shared] captureContextIfSoundCloud:self];
    typedef NSArray *(*Fn)(id, SEL, id, NSError **);
    NSArray *res = ((Fn)orig_executeFetchRequest)(self, _cmd, req, err);

    if (!gLLInternalFetch && req) {
        NSString *ent = req.entityName ?: req.entity.name;
        if ([ent isEqualToString:@"CDPlaylist"] || [ent isEqualToString:@"CDPlaylistTrack"]) {
            @try {
                NSString *pf = req.predicate.predicateFormat ?: @"";
                NSString *pfLow = pf.lowercaseString;
                if ([pf containsString:@"soundcloud:playlists:9900"] && ![pf containsString:@" IN "]) {
                    int64_t aid = 0;
                    NSRange r = [pf rangeOfString:@"soundcloud:playlists:"];
                    if (r.location != NSNotFound) {
                        NSString *tail = [pf substringFromIndex:r.location + r.length];
                        aid = [tail longLongValue];
                    }
                    gLLPendingLocalAlbumId = aid;
                    gLLPendingLocalAlbumTime = CFAbsoluteTimeGetCurrent();
                    LLLog(@"AlbumFetch(%@) -> PENDING LOCAL album %lld", ent, aid);
                } else if ([pfLow containsString:@"system-playlists"] ||
                           [pfLow containsString:@"station"] ||
                           ([pf containsString:@"soundcloud:playlists:"] && ![pf containsString:@" IN "])) {
                    gLLPendingLocalAlbumId = 0;
                    gLLPendingLocalAlbumTime = 0;
                    gLLLastStationOrExternalTime = CFAbsoluteTimeGetCurrent();
                    LLLog(@"AlbumFetch(%@) -> EXTERNAL/STATION cleared pending", ent);
                } else if ([ent isEqualToString:@"CDPlaylist"] && res.count == 1 && ![pf containsString:@" IN "] && ([pf containsString:@"=="] || req.fetchLimit == 1)) {
                    NSString *urn = [res.firstObject valueForKey:@"urnString"];
                    if ([urn isKindOfClass:[NSString class]] && urn.length > 0) {
                        if ([urn hasPrefix:kLLLocalPlaylistURNPrefix]) {
                            int64_t aid = [[[urn componentsSeparatedByString:@":"] lastObject] longLongValue];
                            gLLPendingLocalAlbumId = aid;
                            gLLPendingLocalAlbumTime = CFAbsoluteTimeGetCurrent();
                            LLLog(@"AlbumFetch(CDPlaylist single) -> PENDING LOCAL (%@)", urn);
                        } else {
                            gLLPendingLocalAlbumId = 0;
                            gLLPendingLocalAlbumTime = 0;
                            gLLLastStationOrExternalTime = CFAbsoluteTimeGetCurrent();
                            LLLog(@"AlbumFetch(CDPlaylist single) -> EXTERNAL (%@)", urn);
                        }
                    }
                }
            } @catch (NSException *ex) {}
        }
    }
    return res;
}

static void ll_deleteObject(NSManagedObjectContext *self, SEL _cmd, NSManagedObject *obj) {
    if (!gLLAllowLocalDelete && ll_isProtectedLocalObject(obj)) return;
    typedef void (*Fn)(id, SEL, id);
    ((Fn)orig_deleteObject)(self, _cmd, obj);
}

static NSPersistentStoreResult *ll_executeRequest(NSManagedObjectContext *self, SEL _cmd, NSPersistentStoreRequest *req, NSError **err) {
    typedef NSPersistentStoreResult *(*Fn)(id, SEL, id, NSError **);
    NSPersistentStoreResult *res = ((Fn)orig_executeRequest)(self, _cmd, req, err);
    if ([req isKindOfClass:[NSBatchDeleteRequest class]]) {
        [[LLCoreDataBridge shared] scheduleSyncAfter:0.5];
    }
    return res;
}

static void ll_viewWillDisappear(UIViewController *self, SEL _cmd, BOOL animated) {
    typedef void (*Fn)(id, SEL, BOOL);
    ((Fn)orig_viewWillDisappear)(self, _cmd, animated);
    if (ll_isAlbumDetailVC(self) || ll_isLikesCandidateVC(self)) {
        [[LLUIManager shared] handleViewWillDisappearForVC:self];
    }
}

static void ll_viewDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    typedef void (*Fn)(id, SEL, BOOL);
    ((Fn)orig_viewDidAppear)(self, _cmd, animated);

    if ([self isKindOfClass:[LLManagerViewController class]] ||
        [self isKindOfClass:[LLTrackEditorViewController class]] ||
        [self isKindOfClass:[LLAlbumEditorViewController class]] ||
        [self isKindOfClass:[UIAlertController class]]) {
        return;
    }

    if (ll_isAlbumDetailVC(self)) {
        [[LLUIManager shared] handleViewDidAppearForVC:self isExplicitAlbumVC:YES];
        [[LLCoreDataBridge shared] scheduleSyncAfter:0.3];
    } else if (ll_isLikesCandidateVC(self)) {
        [[LLUIManager shared] handleViewDidAppearForVC:self isExplicitAlbumVC:NO];
        [[LLCoreDataBridge shared] scheduleSyncAfter:0.3];
    } else {
        NSString *cls = NSStringFromClass([self class]);
        if ([cls localizedCaseInsensitiveContainsString:@"AlbumLibrary"] ||
            [cls localizedCaseInsensitiveContainsString:@"PlaylistLibrary"] ||
            [self.navigationItem.title isEqualToString:@"Альбомы"] ||
            [self.navigationItem.title isEqualToString:@"Albums"]) {
            [[LLCoreDataBridge shared] scheduleSyncAfter:0.3];
        }
    }
}

static id ll_avURLAssetInit(AVURLAsset *self, SEL _cmd, NSURL *url, NSDictionary *options) {
    NSURL *useURL = url;
    if (url && [url.host isEqualToString:@"127.0.0.1"] && url.port.unsignedShortValue == kLLServerPort) {
        if ([url.path hasPrefix:@"/transcoding/"]) {
            NSString *tail = [[url.path substringFromIndex:@"/transcoding/".length] componentsSeparatedByString:@"."].firstObject;
            LLTrackRecord *rec = [[LLStore shared] trackWithId:[tail longLongValue]];
            if (rec) {
                useURL = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%u/audio/%@", kLLServerPort, rec.fileName]];
            }
        }
    }
    typedef id (*Fn)(id, SEL, id, id);
    return ((Fn)orig_avURLAssetInit)(self, _cmd, useURL, options);
}

static void ll_swizzleInstance(Class cls, SEL sel, IMP newImp, IMP *outOrig) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    *outOrig = method_getImplementation(m);
    method_setImplementation(m, newImp);
}

static void ll_swizzleClass(Class cls, SEL sel, IMP newImp, IMP *outOrig) {
    Method m = class_getClassMethod(cls, sel);
    if (!m) return;
    *outOrig = method_getImplementation(m);
    method_setImplementation(m, newImp);
}

__attribute__((constructor))
static void LocalLikesInit(void) {
    @autoreleasepool {
        LLLog(@"LocalLikes v12 loaded!");
        [NSURLProtocol registerClass:[LLArtworkURLProtocol class]];

        // Inject LLArtworkURLProtocol into EVERY NSURLSessionConfiguration & NSURLSession (including Kingfisher!)
        ll_swizzleClass([NSURLSessionConfiguration class], @selector(defaultSessionConfiguration), (IMP)ll_defaultSessionConfig, &orig_defaultSessionConfig);
        ll_swizzleClass([NSURLSessionConfiguration class], @selector(ephemeralSessionConfiguration), (IMP)ll_ephemeralSessionConfig, &orig_ephemeralSessionConfig);
        ll_swizzleClass([NSURLSession class], @selector(sessionWithConfiguration:), (IMP)ll_sessionWithConfig, &orig_sessionWithConfig);
        ll_swizzleClass([NSURLSession class], @selector(sessionWithConfiguration:delegate:delegateQueue:), (IMP)ll_sessionWithConfigDelegate, &orig_sessionWithConfigDelegate);

        [[LLStore shared] clearStagingDir];
        [[LLStore shared] allTracks];
        [[LLStore shared] preRenderAllArtworksOnMainThread];
        [[LLLocalServer shared] startIfNeeded];

        ll_swizzleInstance([NSManagedObjectContext class], @selector(executeFetchRequest:error:), (IMP)ll_executeFetchRequest, &orig_executeFetchRequest);
        ll_swizzleInstance([NSManagedObjectContext class], @selector(deleteObject:), (IMP)ll_deleteObject, &orig_deleteObject);
        ll_swizzleInstance([NSManagedObjectContext class], @selector(executeRequest:error:), (IMP)ll_executeRequest, &orig_executeRequest);
        ll_swizzleInstance([UIViewController class], @selector(viewDidAppear:), (IMP)ll_viewDidAppear, &orig_viewDidAppear);
        ll_swizzleInstance([UIViewController class], @selector(viewWillDisappear:), (IMP)ll_viewWillDisappear, &orig_viewWillDisappear);
        ll_swizzleInstance([AVURLAsset class], @selector(initWithURL:options:), (IMP)ll_avURLAssetInit, &orig_avURLAssetInit);

        // Hook SoundCloud's native Unlike command so tapping the heart removes a local track from Likes while keeping its file in our menu!
        Class likeCmdCls = NSClassFromString(@"LikeCommand");
        if (likeCmdCls) {
            ll_swizzleInstance(likeCmdCls, NSSelectorFromString(@"deleteLikedTrackWithPlayable:"), (IMP)ll_deleteLikedTrack, &orig_deleteLikedTrack);
            LLLog(@"Hooked LikeCommand.deleteLikedTrackWithPlayable:");
        }

        [[NSNotificationCenter defaultCenter] addObserverForName:NSManagedObjectContextDidSaveNotification
                                                          object:nil
                                                           queue:nil
                                                      usingBlock:^(NSNotification *note) {
            NSManagedObjectContext *ctx = note.object;
            if ([ctx isKindOfClass:[NSManagedObjectContext class]]) {
                [[LLCoreDataBridge shared] captureContextIfSoundCloud:ctx];

                // If user manually re-liked a local track via SoundCloud's heart button, persist inLikes = YES!
                NSSet *inserted = note.userInfo[NSInsertedObjectsKey];
                for (NSManagedObject *o in inserted) {
                    if ([o.entity.name isEqualToString:@"CDUserLikedTrack"]) {
                        @try {
                            NSManagedObject *tr = [o valueForKey:@"track"];
                            NSString *urn = [tr valueForKey:@"urnString"];
                            if ([urn isKindOfClass:[NSString class]] && [urn hasPrefix:kLLLocalTrackURNPrefix]) {
                                int64_t tid = [[[urn componentsSeparatedByString:@":"] lastObject] longLongValue];
                                if (tid > 0) [[LLStore shared] setTrackId:tid inLikes:YES];
                            }
                        } @catch (NSException *ex) {}
                    }
                }

                NSSet *deleted = note.userInfo[NSDeletedObjectsKey];
                for (NSManagedObject *o in deleted) {
                    NSString *en = o.entity.name;
                    if ([en isEqualToString:@"CDUserLikedTrack"] ||
                        [en isEqualToString:@"CDUserPostedOrLikedPlaylist"] ||
                        [en isEqualToString:@"CDUserLikedPlaylist"]) {
                        [[LLCoreDataBridge shared] scheduleSyncAfter:1.5];
                        break;
                    }
                }
            }
        }];

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillEnterForegroundNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            [[LLLocalServer shared] startIfNeeded];
            [[LLUIManager shared] installGlobalGestureIfNeeded];
        }];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[LLUIManager shared] installGlobalGestureIfNeeded];
        });
    }
}
