#import "AMModels.h"

NSString *AMStr(id obj)
{
	if (!obj || obj == [NSNull null])
		return nil;
	if ([obj isKindOfClass:[NSString class]])
		return (NSString *)obj;
	if ([obj isKindOfClass:[NSNumber class]])
		return [(NSNumber *)obj stringValue];
	return nil;
}

int64_t AMInt64(id obj)
{
	if (!obj || obj == [NSNull null])
		return 0;
	if ([obj isKindOfClass:[NSNumber class]])
		return [(NSNumber *)obj longLongValue];
	if ([obj isKindOfClass:[NSString class]])
		return [(NSString *)obj longLongValue];
	return 0;
}

NSArray *AMArr(id obj)
{
	return [obj isKindOfClass:[NSArray class]] ? (NSArray *)obj : nil;
}

NSDictionary *AMDict(id obj)
{
	return [obj isKindOfClass:[NSDictionary class]] ? (NSDictionary *)obj : nil;
}

static NSArray<NSNumber *> *AMParseVersionParts(NSString *v)
{
	NSMutableArray<NSNumber *> *parts = [NSMutableArray array];
	if (v.length == 0)
		return parts;
	NSString *s = [v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if ([s hasPrefix:@"v"] || [s hasPrefix:@"V"])
		s = [s substringFromIndex:1];
	NSArray<NSString *> *segs = [s componentsSeparatedByString:@"."];
	for (NSString *seg in segs) {
		if (seg.length == 0) {
			[parts addObject:@0];
			continue;
		}
		NSScanner *sc = [NSScanner scannerWithString:seg];
		long long val = 0;
		if ([sc scanLongLong:&val])
			[parts addObject:@(val)];
		else
			[parts addObject:@0];
	}
	return parts;
}

NSComparisonResult AMCompareVersions(NSString *a, NSString *b)
{
	NSArray<NSNumber *> *pa = AMParseVersionParts(a ?: @"");
	NSArray<NSNumber *> *pb = AMParseVersionParts(b ?: @"");
	NSUInteger count = MAX(pa.count, pb.count);
	for (NSUInteger i = 0; i < count; i++) {
		long long va = i < pa.count ? pa[i].longLongValue : 0;
		long long vb = i < pb.count ? pb[i].longLongValue : 0;
		if (va < vb)
			return NSOrderedAscending;
		if (va > vb)
			return NSOrderedDescending;
	}
	return NSOrderedSame;
}

BOOL AMIsIOS16Compatible(NSString *minOS)
{
	NSString *clean = [minOS stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (clean.length == 0)
		return YES;
	return AMCompareVersions(clean, @"16.7.16") != NSOrderedDescending;
}

NSString *AMFormatBytes(int64_t bytes)
{
	if (bytes <= 0)
		return @"—";
	if (bytes < 1024LL * 1024LL)
		return [NSString stringWithFormat:@"%lld KB", MAX(1LL, bytes / 1024LL)];
	if (bytes < 1024LL * 1024LL * 1024LL)
		return [NSString stringWithFormat:@"%.1f MB", bytes / (1024.0 * 1024.0)];
	return [NSString stringWithFormat:@"%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0)];
}

static BOOL AMIsHTTPURL(NSString *u)
{
	if (u.length == 0)
		return NO;
	NSString *low = u.lowercaseString;
	return [low hasPrefix:@"https://"] || [low hasPrefix:@"http://"];
}

static BOOL AMURLIsPatreon(NSString *u)
{
	return u.length > 0 && [u.lowercaseString containsString:@"patreon.com"];
}

static NSArray<NSString *> *AMExtractScreenshots(NSDictionary *dict)
{
	NSMutableArray<NSString *> *out = [NSMutableArray array];
	id raw = dict[@"screenshotURLs"] ?: dict[@"screenshots"];
	NSArray *arr = AMArr(raw);
	if (!arr) {
		NSDictionary *sdict = AMDict(raw);
		if (sdict)
			arr = AMArr(sdict[@"iphone"]) ?: AMArr(sdict[@"ipad"]);
	}
	for (id item in arr) {
		NSString *u = AMStr(item);
		if (!u) {
			NSDictionary *idict = AMDict(item);
			if (idict)
				u = AMStr(idict[@"imageURL"]) ?: AMStr(idict[@"url"]);
		}
		if (AMIsHTTPURL(u) && ![out containsObject:u])
			[out addObject:u];
	}
	return out;
}

static NSString *AMClassifyCategory(NSString *rawCat, NSString *name, NSString *desc)
{
	NSString *c = rawCat.lowercaseString ?: @"";
	if ([c containsString:@"game"] || [c containsString:@"emu"] || [c containsString:@"gra"])
		return @"Gry";
	if ([c containsString:@"entertain"] || [c containsString:@"media"] || [c containsString:@"video"] ||
	    [c containsString:@"music"] || [c containsString:@"photo"] || [c containsString:@"social"])
		return @"Media";
	if ([c containsString:@"util"] || [c containsString:@"dev"] || [c containsString:@"tool"] ||
	    [c containsString:@"productiv"] || [c containsString:@"system"])
		return @"Narzedzia";

	NSString *blob = [[NSString stringWithFormat:@"%@ %@", name ?: @"", desc ?: @""] lowercaseString];
	NSArray *gameKeys = @[@"emu", @"nes", @"psp", @"retro", @"game", @"bird", @"dos", @"mame",
			      @"scumm", @"vcmi", @"poke", @"cube", @"dolphin", @"citra", @"n64", @"gba", @"flycast", @"play!"];
	for (NSString *k in gameKeys) {
		if ([blob containsString:k])
			return @"Gry";
	}
	NSArray *mediaKeys = @[@"kodi", @"torrent", @"player", @"video", @"music", @"stream", @"media", @"spotify", @"youtube", @"manga", @"rewound"];
	for (NSString *k in mediaKeys) {
		if ([blob containsString:k])
			return @"Media";
	}
	return @"Narzedzia";
}

@implementation AMVersion
@end

@implementation AMApp
@end

@implementation AMSource

+ (nullable AMSource *)parseSourceData:(NSData *)data fromURL:(NSString *)url error:(NSError **)errOut
{
	if (!data || data.length == 0) {
		if (errOut)
			*errOut = [NSError errorWithDomain:@"AltMarket" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Pusta odpowiedz serwera"}];
		return nil;
	}
	NSError *jerr = nil;
	id rootObj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jerr];
	if (jerr || ![rootObj isKindOfClass:[NSDictionary class]]) {
		if (errOut)
			*errOut = jerr ?: [NSError errorWithDomain:@"AltMarket" code:2 userInfo:@{NSLocalizedDescriptionKey: @"Nieprawidlowy format JSON (oczekiwano obiektu z tablica apps)"}];
		return nil;
	}
	NSDictionary *root = (NSDictionary *)rootObj;
	NSArray *rawApps = AMArr(root[@"apps"]);
	if (!rawApps) {
		if (errOut)
			*errOut = [NSError errorWithDomain:@"AltMarket" code:3 userInfo:@{NSLocalizedDescriptionKey: @"JSON nie zawiera listy aplikacji 'apps'"}];
		return nil;
	}

	AMSource *src = [[AMSource alloc] init];
	src.urlString = url;
	src.name = AMStr(root[@"name"]) ?: ([NSURL URLWithString:url].host ?: @"Zrodlo");
	src.subtitle = AMStr(root[@"subtitle"]) ?: AMStr(root[@"description"]);
	src.iconURL = AMStr(root[@"iconURL"]);
	src.enabled = YES;

	NSMutableArray<AMApp *> *parsedApps = [NSMutableArray array];
	for (id obj in rawApps) {
		NSDictionary *ad = AMDict(obj);
		if (!ad)
			continue;
		NSString *name = AMStr(ad[@"name"]);
		NSString *bid = AMStr(ad[@"bundleIdentifier"]) ?: AMStr(ad[@"bundleID"]);
		if (name.length == 0 || bid.length == 0)
			continue;

		NSMutableArray<AMVersion *> *vers = [NSMutableArray array];
		NSArray *rawVers = AMArr(ad[@"versions"]);
		for (id vobj in rawVers) {
			NSDictionary *vd = AMDict(vobj);
			if (!vd)
				continue;
			NSString *dl = AMStr(vd[@"downloadURL"]);
			if (!AMIsHTTPURL(dl))
				continue;
			AMVersion *ver = [[AMVersion alloc] init];
			ver.version = AMStr(vd[@"version"]) ?: AMStr(vd[@"buildVersion"]) ?: @"1.0";
			ver.date = AMStr(vd[@"date"]);
			ver.downloadURL = dl;
			ver.minOSVersion = AMStr(vd[@"minOSVersion"]);
			ver.localizedDescription = AMStr(vd[@"localizedDescription"]);
			ver.size = AMInt64(vd[@"size"]);
			ver.isPatreon = AMURLIsPatreon(dl);
			ver.isIOS16Compatible = AMIsIOS16Compatible(ver.minOSVersion);
			[vers addObject:ver];
		}

		if (vers.count == 0) {
			NSString *dl = AMStr(ad[@"downloadURL"]);
			if (AMIsHTTPURL(dl)) {
				AMVersion *ver = [[AMVersion alloc] init];
				ver.version = AMStr(ad[@"version"]) ?: @"1.0";
				ver.date = AMStr(ad[@"versionDate"]);
				ver.downloadURL = dl;
				ver.minOSVersion = AMStr(ad[@"minOSVersion"]);
				ver.localizedDescription = AMStr(ad[@"versionDescription"]);
				ver.size = AMInt64(ad[@"size"]);
				ver.isPatreon = AMURLIsPatreon(dl);
				ver.isIOS16Compatible = AMIsIOS16Compatible(ver.minOSVersion);
				[vers addObject:ver];
			}
		}

		AMVersion *bestCompat = nil;
		AMVersion *bestAny = nil;
		for (AMVersion *v in vers) {
			if (v.isPatreon)
				continue;
			if (!bestAny)
				bestAny = v;
			if (v.isIOS16Compatible && !bestCompat) {
				bestCompat = v;
				break;
			}
		}
		AMVersion *best = bestCompat ?: bestAny;
		if (!best)
			continue; /* Skip Patreon-only / non-downloadable entries */

		AMApp *app = [[AMApp alloc] init];
		app.name = name;
		app.bundleIdentifier = bid;
		app.developerName = AMStr(ad[@"developerName"]);
		app.subtitle = AMStr(ad[@"subtitle"]);
		app.localizedDescription = AMStr(ad[@"localizedDescription"]) ?: AMStr(ad[@"subtitle"]);
		app.iconURL = AMStr(ad[@"iconURL"]);
		app.tintColorHex = AMStr(ad[@"tintColor"]);
		app.category = AMStr(ad[@"category"]);
		app.normalizedCategory = AMClassifyCategory(app.category, app.name, app.localizedDescription);
		app.sourceName = src.name;
		app.sourceURL = url;
		app.screenshotURLs = AMExtractScreenshots(ad);
		app.versions = vers;
		app.bestVersion = best;
		app.isIOS16Compatible = best.isIOS16Compatible;
		[parsedApps addObject:app];
	}
	src.apps = parsedApps;
	return src;
}

@end

@implementation AMInstalledApp
@end
