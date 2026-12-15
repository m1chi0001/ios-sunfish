#import "AMStoreManager.h"
#import <CommonCrypto/CommonDigest.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>

extern char **environ;

#define HELPER_PATH "/usr/libexec/sunfish-ipa/ipa-helper"

NSNotificationName const AMStoreCatalogDidUpdateNotification = @"AMStoreCatalogDidUpdateNotification";
NSNotificationName const AMStoreInstalledDidUpdateNotification = @"AMStoreInstalledDidUpdateNotification";
NSNotificationName const AMStoreTaskDidUpdateNotification = @"AMStoreTaskDidUpdateNotification";

static NSString *const AMDefaultsSourcesKey = @"AMSourceURLsV1";

@interface FBSOpenApplicationOptions : NSObject
+ (instancetype)optionsWithDictionary:(NSDictionary *)dict;
@end

@interface FBSOpenApplicationService : NSObject
+ (instancetype)serviceWithDefaultShellEndpoint;
- (void)openApplication:(NSString *)bundleID withOptions:(FBSOpenApplicationOptions *)options
	     completion:(void (^)(id process, NSError *error))completion;
@end

@interface LSApplicationWorkspace : NSObject
+ (instancetype)defaultWorkspace;
- (BOOL)openApplicationWithBundleID:(NSString *)bundleID;
@end

@implementation AMRecommendedRepo
@end

@interface AMStoreManager () <NSURLSessionDownloadDelegate>
@property (nonatomic, strong, readwrite) NSMutableArray<AMSource *> *sources;
@property (nonatomic, copy, readwrite) NSArray<AMApp *> *allApps;
@property (nonatomic, copy, readwrite) NSArray<AMInstalledApp *> *installedApps;
@property (nonatomic, copy, readwrite) NSDictionary<NSString *, AMInstalledApp *> *installedByBundleID;
@property (nonatomic, copy, readwrite) NSArray<AMRecommendedRepo *> *recommendedRepos;

@property (nonatomic, assign, readwrite) AMTaskPhase activePhase;
@property (nonatomic, copy, readwrite, nullable) NSString *activeBundleID;
@property (nonatomic, copy, readwrite, nullable) NSString *activeAppName;
@property (nonatomic, assign, readwrite) double activeProgress;
@property (nonatomic, copy, readwrite) NSString *activeStatusText;
@property (nonatomic, strong, readwrite) NSMutableString *lastInstallLog;

@property (nonatomic, strong) NSURLSession *apiSession;
@property (nonatomic, strong) NSURLSession *dlSession;
@property (nonatomic, strong, nullable) NSURLSessionDownloadTask *activeDownloadTask;
@property (nonatomic, copy, nullable) void (^activeInstallCompletion)(BOOL ok, NSString * _Nullable errorMsg);
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *imageCache;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray *> *pendingImageCallbacks;
@property (nonatomic, strong) dispatch_queue_t imageDecodeQueue;
@end

@implementation AMStoreManager

+ (instancetype)shared
{
	static AMStoreManager *inst = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		inst = [[AMStoreManager alloc] init];
	});
	return inst;
}

+ (NSArray<NSDictionary<NSString *, NSString *> *> *)defaultRepoEntries
{
	return @[
		@{@"name": @"SideStore Team Picks", @"url": @"https://community-apps.sidestore.io/sidecommunity.json"},
		@{@"name": @"AltStore Official", @"url": @"https://apps.altstore.io"},
		@{@"name": @"UTM Repository", @"url": @"https://alt.getutm.app"},
		@{@"name": @"iSH Shell", @"url": @"https://ish.app/altstore.json"},
		@{@"name": @"iTorrent", @"url": @"https://xitrix.github.io/iTorrent/AltStore.json"},
		@{@"name": @"Kodi (AltKodi)", @"url": @"https://24mu13.github.io/altkodi/apps.json"},
		@{@"name": @"Quantum Source", @"url": @"https://quarksources.github.io/quantumsource.json"},
		@{@"name": @"WuXu's Library", @"url": @"https://wuxu1.github.io/wuxu-complete.json"},
	];
}

+ (NSArray<NSDictionary<NSString *, NSString *> *> *)extraRecommendedEntries
{
	return @[
		@{@"name": @"Provenance Emulator", @"sub": @"Emulator wielu konsol retro", @"url": @"https://provenance-emu.com/apps.json"},
		@{@"name": @"crystall1ne.dev (PojavLauncher)", @"sub": @"Minecraft Java na iOS", @"url": @"https://alt.crystall1ne.dev"},
		@{@"name": @"OatmealDome (DolphiniOS)", @"sub": @"Emulator GameCube / Wii", @"url": @"https://altstore.oatmealdome.me"},
		@{@"name": @"Manic EMU", @"sub": @"Emulator wieloplatformowy", @"url": @"https://apps.manicemu.site/altstore"},
		@{@"name": @"PokeMMO", @"sub": @"Wieloplatformowy klient PokeMMO", @"url": @"https://pokemmo.eu/altstore/"},
	];
}

- (instancetype)init
{
	self = [super init];
	if (self) {
		_sources = [NSMutableArray array];
		_allApps = @[];
		_installedApps = @[];
		_installedByBundleID = @{};
		_lastInstallLog = [NSMutableString stringWithString:@"Gotowy. Wybierz aplikacje ze sklepu lub dodaj wlasne zrodlo JSON.\n"];
		_activeStatusText = @"";
		_imageCache = [[NSCache alloc] init];
		_imageCache.countLimit = 120;
		_pendingImageCallbacks = [NSMutableDictionary dictionary];
		_imageDecodeQueue = dispatch_queue_create("org.iosonpixel.altmarket.img", DISPATCH_QUEUE_CONCURRENT);

		NSMutableArray *recs = [NSMutableArray array];
		for (NSDictionary *d in [AMStoreManager extraRecommendedEntries]) {
			AMRecommendedRepo *r = [[AMRecommendedRepo alloc] init];
			r.name = d[@"name"];
			r.subtitle = d[@"sub"];
			r.urlString = d[@"url"];
			[recs addObject:r];
		}
		_recommendedRepos = recs;

		NSURLSessionConfiguration *apiCfg = [NSURLSessionConfiguration defaultSessionConfiguration];
		apiCfg.timeoutIntervalForRequest = 15.0;
		apiCfg.timeoutIntervalForResource = 30.0;
		apiCfg.HTTPAdditionalHeaders = @{@"User-Agent": @"AltStore/2.0 iOS/16.7 AltMarket/1.0"};
		_apiSession = [NSURLSession sessionWithConfiguration:apiCfg];

		NSURLSessionConfiguration *dlCfg = [NSURLSessionConfiguration defaultSessionConfiguration];
		dlCfg.timeoutIntervalForRequest = 30.0;
		dlCfg.timeoutIntervalForResource = 900.0;
		dlCfg.HTTPAdditionalHeaders = @{@"User-Agent": @"AltStore/2.0 iOS/16.7 AltMarket/1.0"};
		_dlSession = [NSURLSession sessionWithConfiguration:dlCfg delegate:self delegateQueue:NSOperationQueue.mainQueue];

		[self ensureCacheDirectories];
		[self loadSourcesFromDefaults];
	}
	return self;
}

- (NSString *)cacheBaseDir
{
	NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject ?: NSTemporaryDirectory();
	return [caches stringByAppendingPathComponent:@"AltMarket"];
}

- (NSString *)sourcesCacheDir
{
	return [[self cacheBaseDir] stringByAppendingPathComponent:@"sources"];
}

- (NSString *)imagesCacheDir
{
	return [[self cacheBaseDir] stringByAppendingPathComponent:@"images"];
}

- (void)ensureCacheDirectories
{
	NSFileManager *fm = [NSFileManager defaultManager];
	[fm createDirectoryAtPath:[self sourcesCacheDir] withIntermediateDirectories:YES attributes:nil error:nil];
	[fm createDirectoryAtPath:[self imagesCacheDir] withIntermediateDirectories:YES attributes:nil error:nil];
}

- (NSString *)sha256Hex:(NSString *)str
{
	NSData *d = [str dataUsingEncoding:NSUTF8StringEncoding];
	uint8_t digest[CC_SHA256_DIGEST_LENGTH];
	CC_SHA256(d.bytes, (CC_LONG)d.length, digest);
	NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
	for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++)
		[hex appendFormat:@"%02x", digest[i]];
	return hex;
}

- (void)saveSourceListToDefaults
{
	NSMutableArray<NSString *> *urls = [NSMutableArray array];
	for (AMSource *s in self.sources) {
		if (s.urlString.length > 0)
			[urls addObject:s.urlString];
	}
	[[NSUserDefaults standardUserDefaults] setObject:urls forKey:AMDefaultsSourcesKey];
	[[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)loadSourcesFromDefaults
{
	[self.sources removeAllObjects];
	NSArray *saved = [[NSUserDefaults standardUserDefaults] stringArrayForKey:AMDefaultsSourcesKey];
	if (saved.count == 0) {
		NSMutableArray *urls = [NSMutableArray array];
		for (NSDictionary *d in [AMStoreManager defaultRepoEntries]) {
			AMSource *s = [[AMSource alloc] init];
			s.urlString = d[@"url"];
			s.name = d[@"name"];
			s.enabled = YES;
			s.apps = @[];
			[self.sources addObject:s];
			[urls addObject:s.urlString];
		}
		[[NSUserDefaults standardUserDefaults] setObject:urls forKey:AMDefaultsSourcesKey];
		[[NSUserDefaults standardUserDefaults] synchronize];
		return;
	}
	NSMutableDictionary<NSString *, NSString *> *knownNames = [NSMutableDictionary dictionary];
	for (NSDictionary *d in [AMStoreManager defaultRepoEntries])
		knownNames[d[@"url"]] = d[@"name"];
	for (NSDictionary *d in [AMStoreManager extraRecommendedEntries])
		knownNames[d[@"url"]] = d[@"name"];

	for (NSString *u in saved) {
		if (u.length == 0) continue;
		AMSource *s = [[AMSource alloc] init];
		s.urlString = u;
		s.name = knownNames[u] ?: ([NSURL URLWithString:u].host ?: u);
		s.enabled = YES;
		s.apps = @[];
		[self.sources addObject:s];
	}
}

- (void)rebuildMergedCatalog
{
	NSMutableDictionary<NSString *, AMApp *> *byBID = [NSMutableDictionary dictionary];
	NSMutableArray<NSString *> *order = [NSMutableArray array];

	for (AMSource *s in self.sources) {
		if (!s.enabled) continue;
		for (AMApp *a in s.apps) {
			NSString *key = a.bundleIdentifier.lowercaseString;
			if (key.length == 0) continue;
			AMApp *existing = byBID[key];
			if (!existing) {
				byBID[key] = a;
				[order addObject:key];
			} else {
				BOOL takeNew = NO;
				if (!existing.isIOS16Compatible && a.isIOS16Compatible) {
					takeNew = YES;
				} else if (existing.isIOS16Compatible == a.isIOS16Compatible) {
					if (AMCompareVersions(a.bestVersion.version, existing.bestVersion.version) == NSOrderedDescending)
						takeNew = YES;
				}
				if (takeNew)
					byBID[key] = a;
			}
		}
	}

	NSMutableArray<AMApp *> *merged = [NSMutableArray arrayWithCapacity:order.count];
	for (NSString *k in order) {
		AMApp *a = byBID[k];
		if (a) [merged addObject:a];
	}
	self.allApps = merged;
	[[NSNotificationCenter defaultCenter] postNotificationName:AMStoreCatalogDidUpdateNotification object:self];
}

- (void)loadCachedAndRefresh
{
	for (AMSource *s in self.sources) {
		NSString *cachePath = [[self sourcesCacheDir] stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.json", [self sha256Hex:s.urlString]]];
		NSData *data = [NSData dataWithContentsOfFile:cachePath];
		if (data.length > 0) {
			AMSource *parsed = [AMSource parseSourceData:data fromURL:s.urlString error:nil];
			if (parsed) {
				s.name = parsed.name;
				s.subtitle = parsed.subtitle;
				s.iconURL = parsed.iconURL;
				s.apps = parsed.apps;
			}
		}
	}
	[self rebuildMergedCatalog];
	[self refreshInstalledApps:nil];
	[self refreshAllSources];
}

- (void)fetchSource:(AMSource *)src
{
	NSURL *u = [NSURL URLWithString:src.urlString];
	if (!u) {
		src.lastError = @"Nieprawidlowy adres URL";
		src.loading = NO;
		return;
	}
	src.loading = YES;
	src.lastError = nil;
	NSURLSessionDataTask *task = [self.apiSession dataTaskWithURL:u completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
		(void)resp;
		if (err || !data) {
			dispatch_async(dispatch_get_main_queue(), ^{
				src.loading = NO;
				src.lastError = err.localizedDescription ?: @"Blad pobierania";
				[[NSNotificationCenter defaultCenter] postNotificationName:AMStoreCatalogDidUpdateNotification object:self];
			});
			return;
		}
		NSError *perr = nil;
		AMSource *parsed = [AMSource parseSourceData:data fromURL:src.urlString error:&perr];
		if (parsed) {
			NSString *cachePath = [[self sourcesCacheDir] stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.json", [self sha256Hex:src.urlString]]];
			[data writeToFile:cachePath atomically:YES];
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			src.loading = NO;
			if (parsed) {
				src.name = parsed.name;
				src.subtitle = parsed.subtitle;
				src.iconURL = parsed.iconURL;
				src.apps = parsed.apps;
				src.lastError = nil;
				[self rebuildMergedCatalog];
			} else {
				src.lastError = perr.localizedDescription ?: @"Blad parsowania JSON";
				[[NSNotificationCenter defaultCenter] postNotificationName:AMStoreCatalogDidUpdateNotification object:self];
			}
		});
	}];
	[task resume];
}

- (void)refreshAllSources
{
	NSArray<AMSource *> *snapshot = [self.sources copy];
	for (AMSource *s in snapshot)
		[self fetchSource:s];
	[[NSNotificationCenter defaultCenter] postNotificationName:AMStoreCatalogDidUpdateNotification object:self];
}

- (void)addSourceURL:(NSString *)urlString completion:(void (^)(BOOL ok, NSString * _Nullable message))completion
{
	NSString *clean = [urlString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	NSURL *u = [NSURL URLWithString:clean];
	if (!u || (![u.scheme.lowercaseString isEqualToString:@"https"] && ![u.scheme.lowercaseString isEqualToString:@"http"])) {
		if (completion) completion(NO, @"Podaj adres zaczynajacy sie od http:// lub https://");
		return;
	}
	for (AMSource *s in self.sources) {
		if ([s.urlString caseInsensitiveCompare:clean] == NSOrderedSame) {
			if (completion) completion(NO, [NSString stringWithFormat:@"Zrodlo '%@' jest juz dodane.", s.name]);
			return;
		}
	}

	NSURLSessionDataTask *task = [self.apiSession dataTaskWithURL:u completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
		(void)resp;
		if (err || !data) {
			dispatch_async(dispatch_get_main_queue(), ^{
				if (completion) completion(NO, err.localizedDescription ?: @"Nie udalo sie polaczyc z repozytorium.");
			});
			return;
		}
		NSError *perr = nil;
		AMSource *parsed = [AMSource parseSourceData:data fromURL:clean error:&perr];
		if (!parsed) {
			dispatch_async(dispatch_get_main_queue(), ^{
				if (completion) completion(NO, perr.localizedDescription ?: @"Plik nie jest poprawnym zrodlem AltStore/SideStore JSON.");
			});
			return;
		}
		NSString *cachePath = [[self sourcesCacheDir] stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.json", [self sha256Hex:clean]]];
		[data writeToFile:cachePath atomically:YES];

		dispatch_async(dispatch_get_main_queue(), ^{
			[self.sources addObject:parsed];
			[self saveSourceListToDefaults];
			[self rebuildMergedCatalog];
			if (completion) completion(YES, [NSString stringWithFormat:@"Dodano '%@' (%lu aplikacji).", parsed.name, (unsigned long)parsed.apps.count]);
		});
	}];
	[task resume];
}

- (void)removeSourceAtIndex:(NSUInteger)index
{
	if (index >= self.sources.count) return;
	[self.sources removeObjectAtIndex:index];
	[self saveSourceListToDefaults];
	[self rebuildMergedCatalog];
}

- (void)resetDefaultSources
{
	[[NSUserDefaults standardUserDefaults] removeObjectForKey:AMDefaultsSourcesKey];
	[self loadSourcesFromDefaults];
	[self loadCachedAndRefresh];
}

#pragma mark - Async Image Loader

- (void)loadImageFromURL:(NSString *)urlString completion:(void (^)(UIImage * _Nullable image))completion
{
	if (!completion) return;
	if (urlString.length == 0) {
		completion(nil);
		return;
	}
	UIImage *mem = [self.imageCache objectForKey:urlString];
	if (mem) {
		completion(mem);
		return;
	}
	NSString *diskPath = [[self imagesCacheDir] stringByAppendingPathComponent:[self sha256Hex:urlString]];

	@synchronized (self.pendingImageCallbacks) {
		NSMutableArray *list = self.pendingImageCallbacks[urlString];
		if (list) {
			[list addObject:[completion copy]];
			return;
		}
		NSMutableArray *newList = [NSMutableArray arrayWithObject:[completion copy]];
		self.pendingImageCallbacks[urlString] = newList;
	}

	void (^finishWithImage)(UIImage *) = ^(UIImage *img) {
		if (img)
			[self.imageCache setObject:img forKey:urlString];
		NSArray *cbs = nil;
		@synchronized (self.pendingImageCallbacks) {
			cbs = [self.pendingImageCallbacks[urlString] copy];
			[self.pendingImageCallbacks removeObjectForKey:urlString];
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			for (void (^cb)(UIImage *) in cbs)
				cb(img);
		});
	};

	dispatch_async(self.imageDecodeQueue, ^{
		NSData *diskData = [NSData dataWithContentsOfFile:diskPath];
		if (diskData.length > 0) {
			UIImage *img = [UIImage imageWithData:diskData];
			if (img) {
				finishWithImage(img);
				return;
			}
		}
		NSURL *u = [NSURL URLWithString:urlString];
		if (!u) {
			finishWithImage(nil);
			return;
		}
		NSURLSessionDataTask *t = [self.apiSession dataTaskWithURL:u completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
			(void)resp;
			if (err || data.length == 0) {
				finishWithImage(nil);
				return;
			}
			dispatch_async(self.imageDecodeQueue, ^{
				UIImage *img = [UIImage imageWithData:data];
				if (img)
					[data writeToFile:diskPath atomically:YES];
				finishWithImage(img);
			});
		}];
		[t resume];
	});
}

#pragma mark - Helper Execution

- (int)runHelperWithArgs:(NSArray<NSString *> *)args onLine:(void (^)(NSString *line))onLine output:(NSMutableString *)fullOut
{
	int pfd[2];
	if (pipe(pfd) != 0)
		return -1;

	posix_spawn_file_actions_t fa;
	posix_spawn_file_actions_init(&fa);
	posix_spawn_file_actions_adddup2(&fa, pfd[1], STDOUT_FILENO);
	posix_spawn_file_actions_adddup2(&fa, pfd[1], STDERR_FILENO);
	posix_spawn_file_actions_addclose(&fa, pfd[0]);
	posix_spawn_file_actions_addclose(&fa, pfd[1]);

	NSUInteger argc = args.count + 1;
	const char **argv = calloc(argc + 1, sizeof(char *));
	argv[0] = HELPER_PATH;
	for (NSUInteger i = 0; i < args.count; i++)
		argv[i + 1] = [args[i] UTF8String];
	argv[argc] = NULL;

	pid_t pid = -1;
	int err = posix_spawn(&pid, HELPER_PATH, &fa, NULL, (char *const *)argv, environ);
	posix_spawn_file_actions_destroy(&fa);
	free(argv);
	close(pfd[1]);

	if (err != 0) {
		close(pfd[0]);
		NSString *msg = [NSString stringWithFormat:@"Blad uruchomienia helpera: %s\n", strerror(err)];
		if (fullOut) [fullOut appendString:msg];
		if (onLine) onLine(msg);
		return -1;
	}

	FILE *fp = fdopen(pfd[0], "r");
	char buf[1024];
	while (fp && fgets(buf, sizeof(buf), fp)) {
		NSString *s = [NSString stringWithUTF8String:buf] ?: [NSString stringWithFormat:@"%s", buf];
		if (fullOut) [fullOut appendString:s];
		if (onLine) onLine(s);
	}
	if (fp) fclose(fp);

	int st = 0;
	waitpid(pid, &st, 0);
	return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

- (void)refreshInstalledApps:(void (^)(void))completion
{
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSMutableString *out = [NSMutableString string];
		int rc = [self runHelperWithArgs:@[@"list"] onLine:nil output:out];
		NSMutableArray<AMInstalledApp *> *items = [NSMutableArray array];
		NSMutableDictionary<NSString *, AMInstalledApp *> *byID = [NSMutableDictionary dictionary];
		if (rc == 0) {
			for (NSString *line in [out componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
				if (line.length == 0) continue;
				NSArray *parts = [line componentsSeparatedByString:@"\t"];
				if (parts.count >= 3) {
					AMInstalledApp *item = [[AMInstalledApp alloc] init];
					item.appFolder = parts[0];
					item.bundleID = parts[1];
					item.displayName = parts[2];
					item.version = parts.count >= 4 ? parts[3] : @"";
					[items addObject:item];
					if (item.bundleID.length > 0)
						byID[item.bundleID.lowercaseString] = item;
				}
			}
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			self.installedApps = items;
			self.installedByBundleID = byID;
			[[NSNotificationCenter defaultCenter] postNotificationName:AMStoreInstalledDidUpdateNotification object:self];
			if (completion) completion();
		});
	});
}

- (void)postTaskUpdate
{
	[[NSNotificationCenter defaultCenter] postNotificationName:AMStoreTaskDidUpdateNotification object:self];
}

- (void)installApp:(AMApp *)app version:(AMVersion *)version completion:(void (^)(BOOL ok, NSString * _Nullable errorMsg))completion
{
	if (self.activePhase != AMTaskPhaseIdle) {
		if (completion) completion(NO, @"Trwa juz inna instalacja. Poczekaj na jej zakonczenie.");
		return;
	}
	NSURL *u = [NSURL URLWithString:version.downloadURL];
	if (!u) {
		if (completion) completion(NO, @"Nieprawidlowy adres pobierania .ipa.");
		return;
	}
	self.activePhase = AMTaskPhaseDownloading;
	self.activeBundleID = app.bundleIdentifier;
	self.activeAppName = app.name;
	self.activeProgress = 0.0;
	self.activeStatusText = [NSString stringWithFormat:@"Pobieranie %@ v%@...", app.name, version.version];
	self.lastInstallLog = [NSMutableString stringWithFormat:@"Pobieranie %@ v%@ (%@)...\n",
			       app.name, version.version, version.downloadURL];
	self.activeInstallCompletion = completion;
	[self postTaskUpdate];

	self.activeDownloadTask = [self.dlSession downloadTaskWithURL:u];
	[self.activeDownloadTask resume];
}

- (void)installDirectURL:(NSString *)urlString title:(NSString *)title completion:(void (^)(BOOL ok, NSString * _Nullable errorMsg))completion
{
	if (self.activePhase != AMTaskPhaseIdle) {
		if (completion) completion(NO, @"Trwa juz inna instalacja.");
		return;
	}
	NSURL *u = [NSURL URLWithString:[urlString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]];
	if (!u || (![u.scheme.lowercaseString isEqualToString:@"https"] && ![u.scheme.lowercaseString isEqualToString:@"http"])) {
		if (completion) completion(NO, @"Podaj adres zaczynajacy sie od http:// lub https://");
		return;
	}
	self.activePhase = AMTaskPhaseDownloading;
	self.activeBundleID = @"_direct_";
	self.activeAppName = title.length ? title : u.lastPathComponent;
	self.activeProgress = 0.0;
	self.activeStatusText = [NSString stringWithFormat:@"Pobieranie %@...", self.activeAppName];
	self.lastInstallLog = [NSMutableString stringWithFormat:@"Pobieranie %@...\n", u.absoluteString];
	self.activeInstallCompletion = completion;
	[self postTaskUpdate];

	self.activeDownloadTask = [self.dlSession downloadTaskWithURL:u];
	[self.activeDownloadTask resume];
}

- (void)runHelperInstallForPath:(NSString *)path cleanupAfter:(BOOL)cleanup
{
	self.activePhase = AMTaskPhaseInstalling;
	self.activeProgress = 1.0;
	self.activeStatusText = [NSString stringWithFormat:@"Podpisywanie i instalacja %@...", self.activeAppName ?: path.lastPathComponent];
	[self.lastInstallLog appendFormat:@"Instalowanie %@...\n", path.lastPathComponent];
	[self postTaskUpdate];

	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSMutableString *out = [NSMutableString string];
		int rc = [self runHelperWithArgs:@[@"install", path]
					  onLine:^(NSString *line) {
			dispatch_async(dispatch_get_main_queue(), ^{
				[self.lastInstallLog appendString:line];
				if (![line hasSuffix:@"\n"])
					[self.lastInstallLog appendString:@"\n"];
				NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
				if (trimmed.length > 0)
					self.activeStatusText = trimmed;
				[self postTaskUpdate];
			});
		}
					  output:out];
		if (cleanup)
			[[NSFileManager defaultManager] removeItemAtPath:path error:nil];

		dispatch_async(dispatch_get_main_queue(), ^{
			void (^cb)(BOOL, NSString *) = self.activeInstallCompletion;
			self.activeInstallCompletion = nil;
			self.activePhase = AMTaskPhaseIdle;
			self.activeBundleID = nil;
			self.activeAppName = nil;
			self.activeProgress = 0.0;
			self.activeStatusText = @"";
			[self postTaskUpdate];
			[self refreshInstalledApps:nil];
			if (cb)
				cb(rc == 0, rc == 0 ? nil : (out.length ? out : @"Nie udalo sie zainstalowac paczki .ipa."));
		});
	});
}

- (void)installLocalIPA:(NSString *)path cleanupAfter:(BOOL)cleanup completion:(void (^)(BOOL ok, NSString * _Nullable errorMsg))completion
{
	if (self.activePhase != AMTaskPhaseIdle) {
		if (completion) completion(NO, @"Trwa juz inna instalacja.");
		return;
	}
	self.activeBundleID = @"_local_";
	self.activeAppName = path.lastPathComponent;
	self.lastInstallLog = [NSMutableString stringWithFormat:@"Lokalny plik: %@\n", path.lastPathComponent];
	self.activeInstallCompletion = completion;
	[self runHelperInstallForPath:path cleanupAfter:cleanup];
}

- (void)cancelActiveDownload
{
	if (self.activePhase == AMTaskPhaseDownloading && self.activeDownloadTask)
		[self.activeDownloadTask cancel];
}

#pragma mark - NSURLSessionDownloadDelegate

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask
      didWriteData:(int64_t)bytesWritten totalBytesWritten:(int64_t)totalBytesWritten totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite
{
	(void)session;
	(void)downloadTask;
	(void)bytesWritten;
	if (totalBytesExpectedToWrite > 0) {
		double frac = (double)totalBytesWritten / (double)totalBytesExpectedToWrite;
		self.activeProgress = MAX(0.0, MIN(1.0, frac));
		self.activeStatusText = [NSString stringWithFormat:@"Pobieranie %d%% (%@ / %@)",
					 (int)(frac * 100.0),
					 AMFormatBytes(totalBytesWritten),
					 AMFormatBytes(totalBytesExpectedToWrite)];
	} else {
		self.activeProgress = 0.5;
		self.activeStatusText = [NSString stringWithFormat:@"Pobieranie (%@)...", AMFormatBytes(totalBytesWritten)];
	}
	[self postTaskUpdate];
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask didFinishDownloadingToURL:(NSURL *)location
{
	(void)session;
	(void)downloadTask;
	NSString *dest = [NSTemporaryDirectory() stringByAppendingPathComponent:@"altmarket-dl.ipa"];
	[[NSFileManager defaultManager] removeItemAtPath:dest error:nil];
	NSError *err = nil;
	BOOL ok = [[NSFileManager defaultManager] moveItemAtURL:location toURL:[NSURL fileURLWithPath:dest] error:&err];
	if (!ok) {
		void (^cb)(BOOL, NSString *) = self.activeInstallCompletion;
		self.activeInstallCompletion = nil;
		self.activeDownloadTask = nil;
		self.activePhase = AMTaskPhaseIdle;
		self.activeBundleID = nil;
		self.activeAppName = nil;
		self.activeProgress = 0.0;
		self.activeStatusText = @"";
		[self postTaskUpdate];
		if (cb) cb(NO, err.localizedDescription ?: @"Nie udalo sie zapisac pobranego pliku .ipa.");
		return;
	}
	self.activeDownloadTask = nil;
	[self runHelperInstallForPath:dest cleanupAfter:YES];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error
{
	(void)session;
	(void)task;
	if (!error) return;
	self.activeDownloadTask = nil;
	void (^cb)(BOOL, NSString *) = self.activeInstallCompletion;
	self.activeInstallCompletion = nil;
	self.activePhase = AMTaskPhaseIdle;
	self.activeBundleID = nil;
	self.activeAppName = nil;
	self.activeProgress = 0.0;
	self.activeStatusText = @"";
	if (error.code != NSURLErrorCancelled)
		[self.lastInstallLog appendFormat:@"Blad pobierania: %@\n", error.localizedDescription];
	[self postTaskUpdate];
	if (cb) {
		if (error.code == NSURLErrorCancelled)
			cb(NO, @"Pobieranie zostalo anulowane.");
		else
			cb(NO, error.localizedDescription ?: @"Blad pobierania.");
	}
}

#pragma mark - Uninstall / Refresh / Launch

- (void)uninstallAppFolder:(NSString *)appFolder completion:(void (^)(BOOL ok, NSString * _Nullable errorMsg))completion
{
	if (self.activePhase != AMTaskPhaseIdle) {
		if (completion) completion(NO, @"Poczekaj na zakonczenie trwajacej operacji.");
		return;
	}
	self.activePhase = AMTaskPhaseInstalling;
	self.activeAppName = appFolder;
	self.activeStatusText = [NSString stringWithFormat:@"Usuwanie %@...", appFolder];
	self.lastInstallLog = [NSMutableString stringWithFormat:@"Usuwanie %@...\n", appFolder];
	[self postTaskUpdate];

	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSMutableString *out = [NSMutableString string];
		int rc = [self runHelperWithArgs:@[@"uninstall", appFolder]
					  onLine:^(NSString *line) {
			dispatch_async(dispatch_get_main_queue(), ^{
				[self.lastInstallLog appendString:line];
				[self postTaskUpdate];
			});
		}
					  output:out];
		dispatch_async(dispatch_get_main_queue(), ^{
			self.activePhase = AMTaskPhaseIdle;
			self.activeBundleID = nil;
			self.activeAppName = nil;
			self.activeStatusText = @"";
			[self postTaskUpdate];
			[self refreshInstalledApps:nil];
			if (completion) completion(rc == 0, rc == 0 ? nil : out);
		});
	});
}

- (void)refreshHomeScreenWithCompletion:(void (^)(BOOL ok, NSString * _Nullable errorMsg))completion
{
	if (self.activePhase != AMTaskPhaseIdle) {
		if (completion) completion(NO, @"Trwa inna operacja.");
		return;
	}
	self.activePhase = AMTaskPhaseInstalling;
	self.activeStatusText = @"Odswiezanie bazy ikon (lsreg -r)...";
	self.lastInstallLog = [NSMutableString stringWithString:@"Odswiezanie bazy aplikacji (lsreg -r)...\n"];
	[self postTaskUpdate];

	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSMutableString *out = [NSMutableString string];
		int rc = [self runHelperWithArgs:@[@"refresh"]
					  onLine:^(NSString *line) {
			dispatch_async(dispatch_get_main_queue(), ^{
				[self.lastInstallLog appendString:line];
				[self postTaskUpdate];
			});
		}
					  output:out];
		dispatch_async(dispatch_get_main_queue(), ^{
			self.activePhase = AMTaskPhaseIdle;
			self.activeStatusText = @"";
			[self postTaskUpdate];
			[self refreshInstalledApps:nil];
			if (completion) completion(rc == 0, rc == 0 ? nil : out);
		});
	});
}

- (void)launchBundleID:(NSString *)bundleID fromViewController:(UIViewController *)vc
{
	if (bundleID.length == 0) return;
	dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices", RTLD_NOW);
	Class svc = NSClassFromString(@"FBSOpenApplicationService");
	Class optc = NSClassFromString(@"FBSOpenApplicationOptions");
	if (svc && optc && [svc respondsToSelector:@selector(serviceWithDefaultShellEndpoint)]) {
		NSDictionary *opts = @{@"__UnlockDevice": @YES, @"__ActivateSuspended": @NO};
		[[svc serviceWithDefaultShellEndpoint] openApplication:bundleID
							   withOptions:[optc optionsWithDictionary:opts]
							    completion:^(id proc, NSError *err) {
			(void)proc;
			if (err) {
				dispatch_async(dispatch_get_main_queue(), ^{
					UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Blad uruchamiania"
												    message:err.localizedDescription
											     preferredStyle:UIAlertControllerStyleAlert];
					[ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
					[vc presentViewController:ac animated:YES completion:nil];
				});
			}
		}];
	} else {
		id ws = ((id (*)(Class, SEL))objc_msgSend)(NSClassFromString(@"LSApplicationWorkspace"), sel_registerName("defaultWorkspace"));
		[ws openApplicationWithBundleID:bundleID];
	}
}

@end
