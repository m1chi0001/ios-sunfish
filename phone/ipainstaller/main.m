#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>

extern char **environ;

#define HELPER_PATH "/usr/libexec/sunfish-ipa/ipa-helper"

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

@interface InstalledAppItem : NSObject
@property (nonatomic, copy) NSString *appFolder;
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *displayName;
@end

@implementation InstalledAppItem
@end

@interface MainViewController : UITableViewController <UIDocumentPickerDelegate, NSURLSessionDownloadDelegate>
@property (nonatomic, strong) NSMutableArray<InstalledAppItem *> *installedApps;
@property (nonatomic, strong) NSMutableString *logText;
@property (nonatomic, assign) BOOL busy;
@property (nonatomic, strong) UIAlertController *progressAlert;
@property (nonatomic, strong) NSURLSessionDownloadTask *downloadTask;
@property (nonatomic, strong) NSURL *pendingURL;
@property (nonatomic, assign) BOOL appeared;
- (void)handleIncomingFileURL:(NSURL *)url;
@end

@implementation MainViewController

- (void)viewDidLoad
{
	[super viewDidLoad];
	self.title = @"IPA Installer";
	self.installedApps = [NSMutableArray array];
	self.logText = [NSMutableString stringWithString:@"Gotowy. Wybierz plik .ipa lub wklej URL.\n"];

	UIRefreshControl *rc = [[UIRefreshControl alloc] init];
	[rc addTarget:self action:@selector(reloadApps) forControlEvents:UIControlEventValueChanged];
	self.refreshControl = rc;

	[self reloadApps];
}

- (void)viewDidAppear:(BOOL)animated
{
	[super viewDidAppear:animated];
	self.appeared = YES;
	if (self.pendingURL) {
		NSURL *u = self.pendingURL;
		self.pendingURL = nil;
		[self handleIncomingFileURL:u];
	}
}

- (void)appendLog:(NSString *)line
{
	dispatch_async(dispatch_get_main_queue(), ^{
		[self.logText appendString:line];
		if (![line hasSuffix:@"\n"])
			[self.logText appendString:@"\n"];
		[self.tableView reloadData];
	});
}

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

- (void)reloadApps
{
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSMutableString *out = [NSMutableString string];
		int rc = [self runHelperWithArgs:@[@"list"] onLine:nil output:out];
		NSMutableArray<InstalledAppItem *> *items = [NSMutableArray array];
		if (rc == 0) {
			for (NSString *line in [out componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
				if (line.length == 0) continue;
				NSArray *parts = [line componentsSeparatedByString:@"\t"];
				if (parts.count >= 3) {
					InstalledAppItem *item = [[InstalledAppItem alloc] init];
					item.appFolder = parts[0];
					item.bundleID = parts[1];
					item.displayName = parts[2];
					[items addObject:item];
				}
			}
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			self.installedApps = items;
			[self.refreshControl endRefreshing];
			[self.tableView reloadData];
		});
	});
}

- (void)showAlertTitle:(NSString *)title message:(NSString *)msg
{
	dispatch_async(dispatch_get_main_queue(), ^{
		UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
									    message:msg
								     preferredStyle:UIAlertControllerStyleAlert];
		[ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
		[self presentViewController:ac animated:YES completion:nil];
	});
}

- (void)installIpaAtPath:(NSString *)path cleanupAfter:(BOOL)cleanup
{
	if (self.busy) {
		[self showAlertTitle:@"Zajety" message:@"Trwa inna operacja instalacji."];
		return;
	}
	self.busy = YES;
	dispatch_async(dispatch_get_main_queue(), ^{
		self.logText = [NSMutableString stringWithFormat:@"Instalacja: %@\n", path.lastPathComponent];
		[self.tableView reloadData];
		self.progressAlert = [UIAlertController alertControllerWithTitle:@"Instalowanie..."
									 message:@"Rozpakowywanie, podpisywanie i rejestracja w systemie..."
								  preferredStyle:UIAlertControllerStyleAlert];
		[self presentViewController:self.progressAlert animated:YES completion:nil];
	});

	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSMutableString *out = [NSMutableString string];
		int rc = [self runHelperWithArgs:@[@"install", path]
					  onLine:^(NSString *line) {
			[self appendLog:line];
		}
					  output:out];
		if (cleanup) {
			[[NSFileManager defaultManager] removeItemAtPath:path error:nil];
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			self.busy = NO;
			void (^doneBlock)(void) = ^{
				[self reloadApps];
				if (rc == 0) {
					[self showAlertTitle:@"Zainstalowano" message:@"Aplikacja zostala zainstalowana i dodana do ekranu glownego."];
				} else {
					[self showAlertTitle:@"Blad instalacji" message:(out.length ? out : @"Nie udalo sie zainstalowac pliku .ipa.")];
				}
			};
			if (self.progressAlert && self.progressAlert.presentingViewController) {
				[self.progressAlert dismissViewControllerAnimated:YES completion:doneBlock];
			} else {
				doneBlock();
			}
			self.progressAlert = nil;
		});
	});
}

- (void)handleIncomingFileURL:(NSURL *)url
{
	if (!url.isFileURL) return;
	if (!self.appeared) {
		self.pendingURL = url;
		return;
	}
	if (self.presentedViewController) return;
	NSString *path = url.path;
	UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Zainstalowac aplikacje?"
								    message:path.lastPathComponent
							     preferredStyle:UIAlertControllerStyleAlert];
	[ac addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:nil]];
	[ac addAction:[UIAlertAction actionWithTitle:@"Zainstaluj" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
		(void)a;
		[self installIpaAtPath:path cleanupAfter:YES];
	}]];
	[self presentViewController:ac animated:YES completion:nil];
}

- (void)promptForURL
{
	UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Pobierz .ipa z URL"
								    message:@"Wklej bezposredni adres http/https do pliku .ipa"
							     preferredStyle:UIAlertControllerStyleAlert];
	[ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
		tf.placeholder = @"https://example.com/app.ipa";
		tf.keyboardType = UIKeyboardTypeURL;
		tf.autocorrectionType = UITextAutocorrectionTypeNo;
		tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
	}];
	[ac addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:nil]];
	[ac addAction:[UIAlertAction actionWithTitle:@"Pobierz" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
		(void)action;
		NSString *raw = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
		NSURL *u = [NSURL URLWithString:raw];
		if (!u || (![u.scheme.lowercaseString isEqualToString:@"https"] && ![u.scheme.lowercaseString isEqualToString:@"http"])) {
			[self showAlertTitle:@"Nieprawidlowy URL" message:@"Podaj adres zaczynajacy sie od http:// lub https://"];
			return;
		}
		self.busy = YES;
		self.logText = [NSMutableString stringWithFormat:@"Pobieranie %@...\n", u.absoluteString];
		[self.tableView reloadData];
		self.progressAlert = [UIAlertController alertControllerWithTitle:@"Pobieranie..."
									 message:@"0%"
								  preferredStyle:UIAlertControllerStyleAlert];
		[self.progressAlert addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
			(void)a;
			[self.downloadTask cancel];
			self.busy = NO;
		}]];
		[self presentViewController:self.progressAlert animated:YES completion:nil];

		NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
		NSURLSession *sess = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:NSOperationQueue.mainQueue];
		self.downloadTask = [sess downloadTaskWithURL:u];
		[self.downloadTask resume];
	}]];
	[self presentViewController:ac animated:YES completion:nil];
}

#pragma mark - NSURLSessionDownloadDelegate

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask
      didWriteData:(int64_t)bytesWritten totalBytesWritten:(int64_t)totalBytesWritten totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite
{
	(void)session;
	(void)downloadTask;
	(void)bytesWritten;
	if (self.progressAlert) {
		if (totalBytesExpectedToWrite > 0) {
			int pct = (int)((totalBytesWritten * 100LL) / totalBytesExpectedToWrite);
			self.progressAlert.message = [NSString stringWithFormat:@"%d%% (%.1f / %.1f MB)", pct,
				totalBytesWritten / (1024.0 * 1024.0), totalBytesExpectedToWrite / (1024.0 * 1024.0)];
		} else {
			self.progressAlert.message = [NSString stringWithFormat:@"Pobrano %.1f MB", totalBytesWritten / (1024.0 * 1024.0)];
		}
	}
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask didFinishDownloadingToURL:(NSURL *)location
{
	(void)session;
	(void)downloadTask;
	NSString *dest = [NSTemporaryDirectory() stringByAppendingPathComponent:@"downloaded.ipa"];
	[[NSFileManager defaultManager] removeItemAtPath:dest error:nil];
	NSError *err = nil;
	BOOL ok = [[NSFileManager defaultManager] moveItemAtURL:location toURL:[NSURL fileURLWithPath:dest] error:&err];
	void (^nextBlock)(void) = ^{
		self.busy = NO;
		if (!ok) {
			[self showAlertTitle:@"Blad zapisu" message:err.localizedDescription ?: @"Nie udalo sie zapisac pliku."];
			return;
		}
		[self installIpaAtPath:dest cleanupAfter:YES];
	};
	if (self.progressAlert && self.progressAlert.presentingViewController) {
		[self.progressAlert dismissViewControllerAnimated:YES completion:nextBlock];
	} else {
		nextBlock();
	}
	self.progressAlert = nil;
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error
{
	(void)session;
	(void)task;
	if (!error) return;
	void (^errBlock)(void) = ^{
		self.busy = NO;
		if (error.code != NSURLErrorCancelled) {
			[self appendLog:[NSString stringWithFormat:@"Blad pobierania: %@\n", error.localizedDescription]];
			[self showAlertTitle:@"Blad pobierania" message:error.localizedDescription];
		}
	};
	if (self.progressAlert && self.progressAlert.presentingViewController) {
		[self.progressAlert dismissViewControllerAnimated:YES completion:errBlock];
	} else {
		errBlock();
	}
	self.progressAlert = nil;
}

#pragma mark - UIDocumentPickerDelegate

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
	(void)controller;
	NSURL *u = urls.firstObject;
	if (!u) return;
	[self installIpaAtPath:u.path cleanupAfter:YES];
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
	(void)tableView;
	return 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
	(void)tableView;
	switch (section) {
	case 0: return @"Instalacja aplikacji";
	case 1: return @"Zainstalowane aplikacje (.ipa)";
	default: return @"Log operacji";
	}
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
	(void)tableView;
	switch (section) {
	case 0: return 3;
	case 1: return self.installedApps.count ? (NSInteger)self.installedApps.count : 1;
	default: return 1;
	}
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
	(void)tableView;
	if (indexPath.section == 0) {
		UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
		cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
		if (indexPath.row == 0) {
			cell.textLabel.text = @"Wybierz plik .ipa (Pliki / Safari)";
			cell.detailTextLabel.text = @"Zainstaluj pobrana paczke .ipa z pamieci telefonu";
		} else if (indexPath.row == 1) {
			cell.textLabel.text = @"Pobierz i zainstaluj z URL (.ipa)";
			cell.detailTextLabel.text = @"Pobierz bezposrednio z linku HTTP/HTTPS";
		} else {
			cell.textLabel.text = @"Odswiez ekran glowny (lsreg -r)";
			cell.detailTextLabel.text = @"Przebuduj baze ikon po recznych zmianach";
		}
		return cell;
	}
	if (indexPath.section == 1) {
		UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
		if (self.installedApps.count == 0) {
			cell.textLabel.text = @"Brak aplikacji zainstalowanych przez IPA Installer";
			cell.textLabel.textColor = [UIColor secondaryLabelColor];
			cell.selectionStyle = UITableViewCellSelectionStyleNone;
		} else {
			InstalledAppItem *item = self.installedApps[(NSUInteger)indexPath.row];
			cell.textLabel.text = item.displayName;
			cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ (%@) - przesun aby usunac", item.bundleID, item.appFolder];
			cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
		}
		return cell;
	}
	UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
	cell.selectionStyle = UITableViewCellSelectionStyleNone;
	cell.textLabel.text = self.logText;
	cell.textLabel.numberOfLines = 0;
	cell.textLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
	return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath
{
	(void)tableView;
	return indexPath.section == 1 && self.installedApps.count > 0;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath
{
	(void)tableView;
	if (editingStyle != UITableViewCellEditingStyleDelete || indexPath.section != 1 ||
	    (NSUInteger)indexPath.row >= self.installedApps.count)
		return;
	InstalledAppItem *item = self.installedApps[(NSUInteger)indexPath.row];
	self.busy = YES;
	self.logText = [NSMutableString stringWithFormat:@"Usuwanie %@...\n", item.appFolder];
	[self.tableView reloadData];
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSMutableString *out = [NSMutableString string];
		int rc = [self runHelperWithArgs:@[@"uninstall", item.appFolder]
					  onLine:^(NSString *line) { [self appendLog:line]; }
					  output:out];
		dispatch_async(dispatch_get_main_queue(), ^{
			self.busy = NO;
			[self reloadApps];
			if (rc != 0)
				[self showAlertTitle:@"Blad usuwania" message:(out.length ? out : @"Nie udalo sie usunac aplikacji.")];
		});
	});
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
	[tableView deselectRowAtIndexPath:indexPath animated:YES];
	if (indexPath.section == 0) {
		if (indexPath.row == 0) {
			UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.item", @"public.data"]
																    inMode:UIDocumentPickerModeImport];
			dp.delegate = self;
			[self presentViewController:dp animated:YES completion:nil];
		} else if (indexPath.row == 1) {
			[self promptForURL];
		} else {
			if (self.busy) return;
			self.busy = YES;
			self.logText = [NSMutableString stringWithString:@"Odswiezanie bazy aplikacji (lsreg -r)...\n"];
			[self.tableView reloadData];
			dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
				NSMutableString *out = [NSMutableString string];
				int rc = [self runHelperWithArgs:@[@"refresh"]
							  onLine:^(NSString *line) { [self appendLog:line]; }
							  output:out];
				dispatch_async(dispatch_get_main_queue(), ^{
					self.busy = NO;
					[self reloadApps];
					[self showAlertTitle:(rc == 0 ? @"Odswiezono" : @"Blad")
							     message:(rc == 0 ? @"Baza ikon zostala zaktualizowana." : out)];
				});
			});
		}
		return;
	}
	if (indexPath.section == 1 && (NSUInteger)indexPath.row < self.installedApps.count) {
		InstalledAppItem *item = self.installedApps[(NSUInteger)indexPath.row];
		dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices", RTLD_NOW);
		Class svc = NSClassFromString(@"FBSOpenApplicationService");
		Class optc = NSClassFromString(@"FBSOpenApplicationOptions");
		if (svc && optc && [svc respondsToSelector:@selector(serviceWithDefaultShellEndpoint)]) {
			NSDictionary *opts = @{ @"__UnlockDevice": @YES, @"__ActivateSuspended": @NO };
			[[svc serviceWithDefaultShellEndpoint] openApplication:item.bundleID
								   withOptions:[optc optionsWithDictionary:opts]
								    completion:^(id proc, NSError *err) {
				(void)proc;
				if (err)
					[self showAlertTitle:@"Blad uruchamiania" message:err.localizedDescription];
			}];
		} else {
			id ws = ((id (*)(Class, SEL))objc_msgSend)(NSClassFromString(@"LSApplicationWorkspace"), sel_registerName("defaultWorkspace"));
			[ws openApplicationWithBundleID:item.bundleID];
		}
	}
}

@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) MainViewController *mainVC;
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions
{
	(void)application;
	(void)launchOptions;
	self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
	self.mainVC = [[MainViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
	UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:self.mainVC];
	nav.navigationBar.prefersLargeTitles = YES;
	self.window.rootViewController = nav;
	[self.window makeKeyAndVisible];
	return YES;
}

- (BOOL)application:(UIApplication *)app openURL:(NSURL *)url options:(NSDictionary<UIApplicationOpenURLOptionsKey,id> *)options
{
	(void)app;
	(void)options;
	if (self.mainVC)
		[self.mainVC handleIncomingFileURL:url];
	return YES;
}

@end

int main(int argc, char *argv[])
{
	@autoreleasepool {
		return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
	}
}
