#import <UIKit/UIKit.h>
#import "AMModels.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const AMStoreCatalogDidUpdateNotification;
FOUNDATION_EXPORT NSNotificationName const AMStoreInstalledDidUpdateNotification;
FOUNDATION_EXPORT NSNotificationName const AMStoreTaskDidUpdateNotification;

typedef NS_ENUM(NSInteger, AMTaskPhase) {
	AMTaskPhaseIdle = 0,
	AMTaskPhaseDownloading = 1,
	AMTaskPhaseInstalling = 2
};

@interface AMRecommendedRepo : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, copy) NSString *urlString;
@end

@interface AMStoreManager : NSObject

@property (nonatomic, strong, readonly) NSMutableArray<AMSource *> *sources;
@property (nonatomic, copy, readonly) NSArray<AMApp *> *allApps;
@property (nonatomic, copy, readonly) NSArray<AMInstalledApp *> *installedApps;
@property (nonatomic, copy, readonly) NSDictionary<NSString *, AMInstalledApp *> *installedByBundleID;
@property (nonatomic, copy, readonly) NSArray<AMRecommendedRepo *> *recommendedRepos;

@property (nonatomic, assign, readonly) AMTaskPhase activePhase;
@property (nonatomic, copy, readonly, nullable) NSString *activeBundleID;
@property (nonatomic, copy, readonly, nullable) NSString *activeAppName;
@property (nonatomic, assign, readonly) double activeProgress;
@property (nonatomic, copy, readonly) NSString *activeStatusText;
@property (nonatomic, strong, readonly) NSMutableString *lastInstallLog;

+ (instancetype)shared;

- (void)loadCachedAndRefresh;
- (void)refreshAllSources;
- (void)refreshInstalledApps:(nullable void (^)(void))completion;

- (void)addSourceURL:(NSString *)urlString completion:(void (^)(BOOL ok, NSString * _Nullable message))completion;
- (void)removeSourceAtIndex:(NSUInteger)index;
- (void)resetDefaultSources;

- (void)loadImageFromURL:(nullable NSString *)urlString completion:(void (^)(UIImage * _Nullable image))completion;

- (void)installApp:(AMApp *)app version:(AMVersion *)version completion:(void (^)(BOOL ok, NSString * _Nullable errorMsg))completion;
- (void)installDirectURL:(NSString *)urlString title:(nullable NSString *)title completion:(void (^)(BOOL ok, NSString * _Nullable errorMsg))completion;
- (void)installLocalIPA:(NSString *)path cleanupAfter:(BOOL)cleanup completion:(void (^)(BOOL ok, NSString * _Nullable errorMsg))completion;
- (void)cancelActiveDownload;

- (void)uninstallAppFolder:(NSString *)appFolder completion:(void (^)(BOOL ok, NSString * _Nullable errorMsg))completion;
- (void)refreshHomeScreenWithCompletion:(void (^)(BOOL ok, NSString * _Nullable errorMsg))completion;
- (void)launchBundleID:(NSString *)bundleID fromViewController:(UIViewController *)vc;

@end

NS_ASSUME_NONNULL_END
