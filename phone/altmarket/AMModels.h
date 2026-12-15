#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * _Nullable AMStr(id _Nullable obj);
FOUNDATION_EXPORT int64_t AMInt64(id _Nullable obj);
FOUNDATION_EXPORT NSArray * _Nullable AMArr(id _Nullable obj);
FOUNDATION_EXPORT NSDictionary * _Nullable AMDict(id _Nullable obj);

FOUNDATION_EXPORT NSComparisonResult AMCompareVersions(NSString * _Nullable a, NSString * _Nullable b);
FOUNDATION_EXPORT BOOL AMIsIOS16Compatible(NSString * _Nullable minOS);
FOUNDATION_EXPORT NSString *AMFormatBytes(int64_t bytes);

@interface AMVersion : NSObject
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy, nullable) NSString *date;
@property (nonatomic, copy) NSString *downloadURL;
@property (nonatomic, copy, nullable) NSString *minOSVersion;
@property (nonatomic, copy, nullable) NSString *localizedDescription;
@property (nonatomic, assign) int64_t size;
@property (nonatomic, assign) BOOL isPatreon;
@property (nonatomic, assign) BOOL isIOS16Compatible;
@end

@interface AMApp : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *developerName;
@property (nonatomic, copy, nullable) NSString *subtitle;
@property (nonatomic, copy, nullable) NSString *localizedDescription;
@property (nonatomic, copy, nullable) NSString *iconURL;
@property (nonatomic, copy, nullable) NSString *tintColorHex;
@property (nonatomic, copy, nullable) NSString *category;
@property (nonatomic, copy) NSString *normalizedCategory;
@property (nonatomic, copy) NSString *sourceName;
@property (nonatomic, copy) NSString *sourceURL;
@property (nonatomic, copy) NSArray<NSString *> *screenshotURLs;
@property (nonatomic, copy) NSArray<AMVersion *> *versions;
@property (nonatomic, strong, nullable) AMVersion *bestVersion;
@property (nonatomic, assign) BOOL isIOS16Compatible;
@end

@interface AMSource : NSObject
@property (nonatomic, copy) NSString *urlString;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy, nullable) NSString *subtitle;
@property (nonatomic, copy, nullable) NSString *iconURL;
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, copy) NSArray<AMApp *> *apps;
@property (nonatomic, copy, nullable) NSString *lastError;
@property (nonatomic, assign) BOOL loading;

+ (nullable AMSource *)parseSourceData:(NSData *)data fromURL:(NSString *)url error:(NSError **)errOut;
@end

@interface AMInstalledApp : NSObject
@property (nonatomic, copy) NSString *appFolder;
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *version;
@end

NS_ASSUME_NONNULL_END
