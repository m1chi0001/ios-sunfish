#import <UIKit/UIKit.h>
#import "AMModels.h"
#import "AMStoreManager.h"

static void AMShowAlert(UIViewController *vc, NSString *title, NSString *msg)
{
	dispatch_async(dispatch_get_main_queue(), ^{
		UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
									    message:msg
								     preferredStyle:UIAlertControllerStyleAlert];
		[ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
		if (!vc.presentedViewController)
			[vc presentViewController:ac animated:YES completion:nil];
	});
}

#pragma mark - App Cell

@interface AMAppCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy, nullable) NSString *representedIconURL;
@property (nonatomic, copy, nullable) void (^onActionTap)(void);
@end

@implementation AMAppCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
	self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
	if (self) {
		_iconView = [[UIImageView alloc] init];
		_iconView.translatesAutoresizingMaskIntoConstraints = NO;
		_iconView.contentMode = UIViewContentModeScaleAspectFill;
		_iconView.layer.cornerRadius = 13.0;
		_iconView.layer.cornerCurve = kCACornerCurveContinuous;
		_iconView.layer.borderWidth = 0.5;
		_iconView.layer.borderColor = [UIColor separatorColor].CGColor;
		_iconView.backgroundColor = [UIColor secondarySystemFillColor];
		_iconView.clipsToBounds = YES;
		[self.contentView addSubview:_iconView];

		_titleLabel = [[UILabel alloc] init];
		_titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
		_titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
		_titleLabel.numberOfLines = 1;

		_subtitleLabel = [[UILabel alloc] init];
		_subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
		_subtitleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
		_subtitleLabel.textColor = [UIColor secondaryLabelColor];
		_subtitleLabel.numberOfLines = 1;

		_metaLabel = [[UILabel alloc] init];
		_metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
		_metaLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
		_metaLabel.textColor = [UIColor tertiaryLabelColor];
		_metaLabel.numberOfLines = 1;

		UIStackView *textStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _subtitleLabel, _metaLabel]];
		textStack.translatesAutoresizingMaskIntoConstraints = NO;
		textStack.axis = UILayoutConstraintAxisVertical;
		textStack.spacing = 2.0;
		[self.contentView addSubview:textStack];

		_actionButton = [UIButton buttonWithType:UIButtonTypeSystem];
		_actionButton.translatesAutoresizingMaskIntoConstraints = NO;
		_actionButton.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
		_actionButton.layer.cornerRadius = 15.0;
		_actionButton.contentEdgeInsets = UIEdgeInsetsMake(6, 14, 6, 14);
		[_actionButton addTarget:self action:@selector(buttonTapped) forControlEvents:UIControlEventTouchUpInside];
		[_actionButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
		[_actionButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
		[self.contentView addSubview:_actionButton];

		[NSLayoutConstraint activateConstraints:@[
			[_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
			[_iconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
			[_iconView.widthAnchor constraintEqualToConstant:56],
			[_iconView.heightAnchor constraintEqualToConstant:56],

			[textStack.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:12],
			[textStack.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:10],
			[textStack.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-10],
			[textStack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
			[textStack.trailingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor constant:-10],

			[_actionButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
			[_actionButton.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
			[_actionButton.heightAnchor constraintEqualToConstant:30],
			[self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:76],
		]];
	}
	return self;
}

- (void)buttonTapped
{
	if (self.onActionTap)
		self.onActionTap();
}

- (void)configureWithApp:(AMApp *)app store:(AMStoreManager *)store
{
	self.titleLabel.text = app.name;
	self.subtitleLabel.text = app.subtitle.length ? app.subtitle : (app.developerName ?: app.bundleIdentifier);

	NSString *sz = AMFormatBytes(app.bestVersion.size);
	NSString *compat = app.isIOS16Compatible ? @"" : [NSString stringWithFormat:@" • iOS %@+", app.bestVersion.minOSVersion ?: @"17"];
	self.metaLabel.text = [NSString stringWithFormat:@"v%@ • %@ • %@%@",
			       app.bestVersion.version, sz, app.sourceName, compat];
	self.metaLabel.textColor = app.isIOS16Compatible ? [UIColor tertiaryLabelColor] : [UIColor systemOrangeColor];

	AMInstalledApp *inst = store.installedByBundleID[app.bundleIdentifier.lowercaseString];
	BOOL isActive = (store.activePhase != AMTaskPhaseIdle &&
			 [store.activeBundleID caseInsensitiveCompare:app.bundleIdentifier] == NSOrderedSame);

	if (isActive) {
		self.actionButton.backgroundColor = [UIColor secondarySystemFillColor];
		[self.actionButton setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
		if (store.activePhase == AMTaskPhaseDownloading) {
			NSString *lbl = [NSString stringWithFormat:@"%d%%", (int)(store.activeProgress * 100.0)];
			[self.actionButton setTitle:lbl forState:UIControlStateNormal];
		} else {
			[self.actionButton setTitle:@"Instal..." forState:UIControlStateNormal];
		}
	} else if (inst) {
		BOOL hasUpdate = (inst.version.length > 0 && app.bestVersion.version.length > 0 &&
				  AMCompareVersions(app.bestVersion.version, inst.version) == NSOrderedDescending);
		if (hasUpdate) {
			self.actionButton.backgroundColor = [UIColor systemBlueColor];
			[self.actionButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
			[self.actionButton setTitle:@"AKTUALIZUJ" forState:UIControlStateNormal];
		} else {
			self.actionButton.backgroundColor = [UIColor secondarySystemFillColor];
			[self.actionButton setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
			[self.actionButton setTitle:@"OTWORZ" forState:UIControlStateNormal];
		}
	} else {
		self.actionButton.backgroundColor = app.isIOS16Compatible ? [UIColor systemBlueColor] : [UIColor systemOrangeColor];
		[self.actionButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
		[self.actionButton setTitle:@"POBIERZ" forState:UIControlStateNormal];
	}

	self.representedIconURL = app.iconURL;
	self.iconView.image = [UIImage systemImageNamed:@"app.dashed"];
	self.iconView.tintColor = [UIColor tertiaryLabelColor];
	if (app.iconURL.length > 0) {
		__weak typeof(self) weakSelf = self;
		NSString *expected = [app.iconURL copy];
		[store loadImageFromURL:expected completion:^(UIImage *image) {
			if (weakSelf && image && [weakSelf.representedIconURL isEqualToString:expected]) {
				weakSelf.iconView.image = image;
				weakSelf.iconView.tintColor = nil;
			}
		}];
	}
}

@end

#pragma mark - App Detail View Controller

@interface AMAppDetailViewController : UIViewController
@property (nonatomic, strong) AMApp *app;
@property (nonatomic, strong) UIProgressView *progressView;
@property (nonatomic, strong) UILabel *progressLabel;
@property (nonatomic, strong) UIButton *primaryButton;
@property (nonatomic, strong) UIButton *uninstallButton;
@property (nonatomic, strong) UIStackView *versionsStack;
- (instancetype)initWithApp:(AMApp *)app;
@end

@implementation AMAppDetailViewController

- (instancetype)initWithApp:(AMApp *)app
{
	self = [super init];
	if (self) {
		_app = app;
		self.title = app.name;
	}
	return self;
}

- (void)dealloc
{
	[[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad
{
	[super viewDidLoad];
	self.view.backgroundColor = [UIColor systemBackgroundColor];
	self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;

	UIScrollView *scroll = [[UIScrollView alloc] init];
	scroll.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:scroll];

	UIStackView *root = [[UIStackView alloc] init];
	root.translatesAutoresizingMaskIntoConstraints = NO;
	root.axis = UILayoutConstraintAxisVertical;
	root.spacing = 18.0;
	root.layoutMargins = UIEdgeInsetsMake(16, 16, 28, 16);
	root.layoutMarginsRelativeArrangement = YES;
	[scroll addSubview:root];

	[NSLayoutConstraint activateConstraints:@[
		[scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
		[scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
		[scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
		[scroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
		[root.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
		[root.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
		[root.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
		[root.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
		[root.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
	]];

	/* Header */
	UIView *header = [[UIView alloc] init];
	UIImageView *icon = [[UIImageView alloc] init];
	icon.translatesAutoresizingMaskIntoConstraints = NO;
	icon.layer.cornerRadius = 19.0;
	icon.layer.cornerCurve = kCACornerCurveContinuous;
	icon.layer.borderWidth = 0.5;
	icon.layer.borderColor = [UIColor separatorColor].CGColor;
	icon.backgroundColor = [UIColor secondarySystemFillColor];
	icon.clipsToBounds = YES;
	icon.contentMode = UIViewContentModeScaleAspectFill;
	icon.image = [UIImage systemImageNamed:@"app.dashed"];
	[header addSubview:icon];

	AMStoreManager *store = [AMStoreManager shared];
	[store loadImageFromURL:self.app.iconURL completion:^(UIImage *image) {
		if (image) icon.image = image;
	}];

	UILabel *titleLbl = [[UILabel alloc] init];
	titleLbl.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBold];
	titleLbl.text = self.app.name;
	titleLbl.numberOfLines = 2;

	UILabel *devLbl = [[UILabel alloc] init];
	devLbl.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
	devLbl.textColor = [UIColor secondaryLabelColor];
	devLbl.text = [NSString stringWithFormat:@"%@ • %@", self.app.developerName ?: @"Open Source", self.app.sourceName];
	devLbl.numberOfLines = 2;

	self.primaryButton = [UIButton buttonWithType:UIButtonTypeSystem];
	self.primaryButton.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightBold];
	self.primaryButton.layer.cornerRadius = 16.0;
	self.primaryButton.contentEdgeInsets = UIEdgeInsetsMake(7, 18, 7, 18);
	[self.primaryButton addTarget:self action:@selector(primaryTapped) forControlEvents:UIControlEventTouchUpInside];

	self.uninstallButton = [UIButton buttonWithType:UIButtonTypeSystem];
	self.uninstallButton.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
	self.uninstallButton.layer.cornerRadius = 16.0;
	self.uninstallButton.contentEdgeInsets = UIEdgeInsetsMake(7, 14, 7, 14);
	self.uninstallButton.backgroundColor = [UIColor secondarySystemFillColor];
	[self.uninstallButton setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];
	[self.uninstallButton setTitle:@"USUN" forState:UIControlStateNormal];
	[self.uninstallButton addTarget:self action:@selector(uninstallTapped) forControlEvents:UIControlEventTouchUpInside];

	UIStackView *btnRow = [[UIStackView alloc] initWithArrangedSubviews:@[self.primaryButton, self.uninstallButton, [[UIView alloc] init]]];
	btnRow.spacing = 10.0;

	UIStackView *headerText = [[UIStackView alloc] initWithArrangedSubviews:@[titleLbl, devLbl, btnRow]];
	headerText.translatesAutoresizingMaskIntoConstraints = NO;
	headerText.axis = UILayoutConstraintAxisVertical;
	headerText.spacing = 6.0;
	[header addSubview:headerText];

	[NSLayoutConstraint activateConstraints:@[
		[icon.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
		[icon.topAnchor constraintEqualToAnchor:header.topAnchor],
		[icon.widthAnchor constraintEqualToConstant:84],
		[icon.heightAnchor constraintEqualToConstant:84],
		[icon.bottomAnchor constraintLessThanOrEqualToAnchor:header.bottomAnchor],

		[headerText.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:14],
		[headerText.trailingAnchor constraintEqualToAnchor:header.trailingAnchor],
		[headerText.topAnchor constraintEqualToAnchor:header.topAnchor],
		[headerText.bottomAnchor constraintLessThanOrEqualToAnchor:header.bottomAnchor],
	]];
	[root addArrangedSubview:header];

	/* Progress area */
	self.progressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
	self.progressLabel = [[UILabel alloc] init];
	self.progressLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
	self.progressLabel.textColor = [UIColor secondaryLabelColor];
	self.progressLabel.numberOfLines = 0;
	[root addArrangedSubview:self.progressView];
	[root addArrangedSubview:self.progressLabel];

	/* Metadata strip */
	UILabel *metaLbl = [[UILabel alloc] init];
	metaLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
	metaLbl.textColor = self.app.isIOS16Compatible ? [UIColor secondaryLabelColor] : [UIColor systemOrangeColor];
	metaLbl.numberOfLines = 0;
	metaLbl.text = [NSString stringWithFormat:@"Wersja: %@   |   Rozmiar: %@   |   Min. iOS: %@   |   Kategoria: %@",
			self.app.bestVersion.version,
			AMFormatBytes(self.app.bestVersion.size),
			self.app.bestVersion.minOSVersion.length ? self.app.bestVersion.minOSVersion : @"14.0+",
			self.app.normalizedCategory];
	[root addArrangedSubview:metaLbl];

	/* Screenshots carousel */
	if (self.app.screenshotURLs.count > 0) {
		UIScrollView *scScroll = [[UIScrollView alloc] init];
		scScroll.showsHorizontalScrollIndicator = NO;
		[scScroll.heightAnchor constraintEqualToConstant:230].active = YES;

		UIStackView *scRow = [[UIStackView alloc] init];
		scRow.translatesAutoresizingMaskIntoConstraints = NO;
		scRow.axis = UILayoutConstraintAxisHorizontal;
		scRow.spacing = 10.0;
		[scScroll addSubview:scRow];

		[NSLayoutConstraint activateConstraints:@[
			[scRow.topAnchor constraintEqualToAnchor:scScroll.contentLayoutGuide.topAnchor],
			[scRow.bottomAnchor constraintEqualToAnchor:scScroll.contentLayoutGuide.bottomAnchor],
			[scRow.leadingAnchor constraintEqualToAnchor:scScroll.contentLayoutGuide.leadingAnchor],
			[scRow.trailingAnchor constraintEqualToAnchor:scScroll.contentLayoutGuide.trailingAnchor],
			[scRow.heightAnchor constraintEqualToAnchor:scScroll.frameLayoutGuide.heightAnchor],
		]];

		NSUInteger limit = MIN(self.app.screenshotURLs.count, (NSUInteger)6);
		for (NSUInteger i = 0; i < limit; i++) {
			UIImageView *siv = [[UIImageView alloc] init];
			siv.translatesAutoresizingMaskIntoConstraints = NO;
			siv.contentMode = UIViewContentModeScaleAspectFit;
			siv.backgroundColor = [UIColor secondarySystemBackgroundColor];
			siv.layer.cornerRadius = 12.0;
			siv.clipsToBounds = YES;
			[siv.widthAnchor constraintEqualToConstant:128].active = YES;
			[siv.heightAnchor constraintEqualToConstant:224].active = YES;
			[scRow addArrangedSubview:siv];
			[store loadImageFromURL:self.app.screenshotURLs[i] completion:^(UIImage *image) {
				if (image) {
					siv.image = image;
					if (image.size.height > 0) {
						CGFloat ratio = image.size.width / image.size.height;
						for (NSLayoutConstraint *c in siv.constraints) {
							if (c.firstAttribute == NSLayoutAttributeWidth)
								c.constant = MAX(105.0, MIN(300.0, 224.0 * ratio));
						}
					}
				}
			}];
		}
		[root addArrangedSubview:scScroll];
	}

	/* Description */
	if (self.app.localizedDescription.length > 0) {
		UILabel *h = [[UILabel alloc] init];
		h.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
		h.text = @"Opis";
		[root addArrangedSubview:h];

		UILabel *desc = [[UILabel alloc] init];
		desc.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
		desc.textColor = [UIColor labelColor];
		desc.numberOfLines = 0;
		desc.text = self.app.localizedDescription;
		[root addArrangedSubview:desc];
	}

	/* Versions list */
	UILabel *vh = [[UILabel alloc] init];
	vh.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
	vh.text = @"Dostepne wersje";
	[root addArrangedSubview:vh];

	self.versionsStack = [[UIStackView alloc] init];
	self.versionsStack.axis = UILayoutConstraintAxisVertical;
	self.versionsStack.spacing = 8.0;
	NSUInteger vlimit = MIN(self.app.versions.count, (NSUInteger)12);
	for (NSUInteger i = 0; i < vlimit; i++) {
		AMVersion *v = self.app.versions[i];
		UIButton *vb = [UIButton buttonWithType:UIButtonTypeSystem];
		vb.tag = (NSInteger)i;
		vb.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
		vb.backgroundColor = [UIColor secondarySystemBackgroundColor];
		vb.layer.cornerRadius = 10.0;
		vb.contentEdgeInsets = UIEdgeInsetsMake(10, 12, 10, 12);
		vb.titleLabel.numberOfLines = 2;
		vb.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
		NSString *badge = v.isPatreon ? @"Patreon" : (v.isIOS16Compatible ? @"iOS 16 OK" : [NSString stringWithFormat:@"iOS %@+", v.minOSVersion]);
		NSString *t = [NSString stringWithFormat:@"v%@  •  %@  •  %@\n%@",
			       v.version, AMFormatBytes(v.size), badge, v.date ?: @""];
		[vb setTitle:t forState:UIControlStateNormal];
		[vb setTitleColor:(v.isPatreon ? [UIColor secondaryLabelColor] : (v.isIOS16Compatible ? [UIColor labelColor] : [UIColor systemOrangeColor]))
			  forState:UIControlStateNormal];
		[vb addTarget:self action:@selector(versionRowTapped:) forControlEvents:UIControlEventTouchUpInside];
		[self.versionsStack addArrangedSubview:vb];
	}
	[root addArrangedSubview:self.versionsStack];

	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateUIState) name:AMStoreTaskDidUpdateNotification object:store];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateUIState) name:AMStoreInstalledDidUpdateNotification object:store];
	[self updateUIState];
}

- (void)updateUIState
{
	AMStoreManager *store = [AMStoreManager shared];
	AMInstalledApp *inst = store.installedByBundleID[self.app.bundleIdentifier.lowercaseString];
	BOOL isActive = (store.activePhase != AMTaskPhaseIdle &&
			 [store.activeBundleID caseInsensitiveCompare:self.app.bundleIdentifier] == NSOrderedSame);

	self.progressView.hidden = !isActive;
	self.progressLabel.hidden = !isActive;
	if (isActive) {
		self.progressView.progress = (float)store.activeProgress;
		self.progressLabel.text = store.activeStatusText;
	}

	self.uninstallButton.hidden = (inst == nil || store.activePhase != AMTaskPhaseIdle);

	if (isActive) {
		self.primaryButton.backgroundColor = [UIColor secondarySystemFillColor];
		[self.primaryButton setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];
		[self.primaryButton setTitle:(store.activePhase == AMTaskPhaseDownloading ? @"ANULUJ" : @"INSTALACJA...") forState:UIControlStateNormal];
	} else if (inst) {
		BOOL hasUpdate = (inst.version.length > 0 && self.app.bestVersion.version.length > 0 &&
				  AMCompareVersions(self.app.bestVersion.version, inst.version) == NSOrderedDescending);
		if (hasUpdate) {
			self.primaryButton.backgroundColor = [UIColor systemBlueColor];
			[self.primaryButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
			[self.primaryButton setTitle:[NSString stringWithFormat:@"AKTUALIZUJ (v%@)", self.app.bestVersion.version] forState:UIControlStateNormal];
		} else {
			self.primaryButton.backgroundColor = [UIColor secondarySystemFillColor];
			[self.primaryButton setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
			[self.primaryButton setTitle:@"OTWORZ" forState:UIControlStateNormal];
		}
	} else {
		self.primaryButton.backgroundColor = self.app.isIOS16Compatible ? [UIColor systemBlueColor] : [UIColor systemOrangeColor];
		[self.primaryButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
		[self.primaryButton setTitle:@"POBIERZ" forState:UIControlStateNormal];
	}
}

- (void)triggerInstallVersion:(AMVersion *)ver
{
	if (ver.isPatreon) {
		AMShowAlert(self, @"Wymaga Patreona", @"Ta wersja beta jest dostepna tylko dla wspierajacych na Patreon. Wybierz darmowa wersje stabilna ponizej.");
		return;
	}
	void (^doStart)(void) = ^{
		[[AMStoreManager shared] installApp:self.app version:ver completion:^(BOOL ok, NSString *errorMsg) {
			if (ok) {
				AMShowAlert(self, @"Zainstalowano", [NSString stringWithFormat:@"%@ v%@ zostala dodana do ekranu glownego.", self.app.name, ver.version]);
			} else if (errorMsg.length > 0) {
				AMShowAlert(self, @"Blad instalacji", errorMsg);
			}
		}];
	};
	if (!ver.isIOS16Compatible) {
		UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Uwaga: nowsza wersja iOS"
									    message:[NSString stringWithFormat:@"Ta wersja wymaga iOS %@ (Pixel 4a ma iOS 16.7.16) i moze nie dzialac. Zainstalowac mimo to?", ver.minOSVersion]
								     preferredStyle:UIAlertControllerStyleAlert];
		[ac addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:nil]];
		[ac addAction:[UIAlertAction actionWithTitle:@"Zainstaluj" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
			(void)a;
			doStart();
		}]];
		[self presentViewController:ac animated:YES completion:nil];
	} else {
		doStart();
	}
}

- (void)primaryTapped
{
	AMStoreManager *store = [AMStoreManager shared];
	BOOL isActive = (store.activePhase != AMTaskPhaseIdle &&
			 [store.activeBundleID caseInsensitiveCompare:self.app.bundleIdentifier] == NSOrderedSame);
	if (isActive) {
		if (store.activePhase == AMTaskPhaseDownloading)
			[store cancelActiveDownload];
		return;
	}
	AMInstalledApp *inst = store.installedByBundleID[self.app.bundleIdentifier.lowercaseString];
	if (inst) {
		BOOL hasUpdate = (inst.version.length > 0 && self.app.bestVersion.version.length > 0 &&
				  AMCompareVersions(self.app.bestVersion.version, inst.version) == NSOrderedDescending);
		if (hasUpdate && self.app.bestVersion) {
			[self triggerInstallVersion:self.app.bestVersion];
		} else {
			[store launchBundleID:self.app.bundleIdentifier fromViewController:self];
		}
		return;
	}
	if (self.app.bestVersion)
		[self triggerInstallVersion:self.app.bestVersion];
}

- (void)versionRowTapped:(UIButton *)sender
{
	if ((NSUInteger)sender.tag >= self.app.versions.count) return;
	AMVersion *ver = self.app.versions[(NSUInteger)sender.tag];
	[self triggerInstallVersion:ver];
}

- (void)uninstallTapped
{
	AMInstalledApp *inst = [AMStoreManager shared].installedByBundleID[self.app.bundleIdentifier.lowercaseString];
	if (!inst) return;
	UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Usunac aplikacje?"
								    message:inst.displayName
							     preferredStyle:UIAlertControllerStyleAlert];
	[ac addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:nil]];
	[ac addAction:[UIAlertAction actionWithTitle:@"Usun" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
		(void)a;
		[[AMStoreManager shared] uninstallAppFolder:inst.appFolder completion:^(BOOL ok, NSString *err) {
			if (!ok)
				AMShowAlert(self, @"Blad usuwania", err ?: @"Nie udalo sie usunac aplikacji.");
		}];
	}]];
	[self presentViewController:ac animated:YES completion:nil];
}

@end

#pragma mark - Browse View Controller

@interface AMBrowseViewController : UITableViewController <UISearchResultsUpdating>
@property (nonatomic, strong, nullable) AMSource *singleSource;
@property (nonatomic, strong) UISegmentedControl *categoryControl;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, copy) NSArray<AMApp *> *filteredApps;
@end

@implementation AMBrowseViewController

- (void)dealloc
{
	[[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad
{
	[super viewDidLoad];
	self.title = self.singleSource ? self.singleSource.name : @"AltMarket";
	self.filteredApps = @[];
	[self.tableView registerClass:[AMAppCell class] forCellReuseIdentifier:@"AppCell"];
	self.tableView.rowHeight = UITableViewAutomaticDimension;
	self.tableView.estimatedRowHeight = 76.0;

	self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
	self.searchController.searchResultsUpdater = self;
	self.searchController.obscuresBackgroundDuringPresentation = NO;
	self.searchController.searchBar.placeholder = @"Szukaj aplikacji, gier, emulatorow...";
	self.navigationItem.searchController = self.searchController;
	self.definesPresentationContext = YES;

	UIRefreshControl *rc = [[UIRefreshControl alloc] init];
	[rc addTarget:self action:@selector(pullRefresh) forControlEvents:UIControlEventValueChanged];
	self.refreshControl = rc;
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(pullRefresh)];

	UIView *hdr = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 48)];
	self.categoryControl = [[UISegmentedControl alloc] initWithItems:@[@"Wszystkie", @"Gry", @"Narzedzia", @"Media"]];
	self.categoryControl.selectedSegmentIndex = 0;
	self.categoryControl.translatesAutoresizingMaskIntoConstraints = NO;
	[self.categoryControl addTarget:self action:@selector(applyFilter) forControlEvents:UIControlEventValueChanged];
	[hdr addSubview:self.categoryControl];
	[NSLayoutConstraint activateConstraints:@[
		[self.categoryControl.leadingAnchor constraintEqualToAnchor:hdr.leadingAnchor constant:16],
		[self.categoryControl.trailingAnchor constraintEqualToAnchor:hdr.trailingAnchor constant:-16],
		[self.categoryControl.centerYAnchor constraintEqualToAnchor:hdr.centerYAnchor],
	]];
	self.tableView.tableHeaderView = hdr;

	AMStoreManager *store = [AMStoreManager shared];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(catalogChanged) name:AMStoreCatalogDidUpdateNotification object:store];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadVisibleState) name:AMStoreInstalledDidUpdateNotification object:store];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadVisibleState) name:AMStoreTaskDidUpdateNotification object:store];

	[self applyFilter];
}

- (void)viewWillAppear:(BOOL)animated
{
	[super viewWillAppear:animated];
	AMStoreManager *store = [AMStoreManager shared];
	if (!self.singleSource && store.allApps.count == 0) {
		BOOL anyLoading = NO;
		for (AMSource *s in store.sources) {
			if (s.loading) {
				anyLoading = YES;
				break;
			}
		}
		if (!anyLoading)
			[store refreshAllSources];
	}
}

- (void)pullRefresh
{
	[[AMStoreManager shared] refreshAllSources];
	[[AMStoreManager shared] refreshInstalledApps:nil];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		[self.refreshControl endRefreshing];
	});
}

- (void)catalogChanged
{
	[self applyFilter];
}

- (void)reloadVisibleState
{
	[self.tableView reloadData];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController
{
	(void)searchController;
	[self applyFilter];
}

- (void)applyFilter
{
	NSArray<AMApp *> *base = self.singleSource ? self.singleSource.apps : [AMStoreManager shared].allApps;
	NSInteger seg = self.categoryControl.selectedSegmentIndex;
	NSString *wantCat = nil;
	if (seg == 1) wantCat = @"Gry";
	else if (seg == 2) wantCat = @"Narzedzia";
	else if (seg == 3) wantCat = @"Media";

	NSString *q = [self.searchController.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
	NSMutableArray<AMApp *> *out = [NSMutableArray array];
	for (AMApp *a in base) {
		if (wantCat && ![a.normalizedCategory isEqualToString:wantCat])
			continue;
		if (q.length > 0) {
			BOOL match = ([a.name.lowercaseString containsString:q] ||
				      [a.subtitle.lowercaseString containsString:q] ||
				      [a.developerName.lowercaseString containsString:q] ||
				      [a.bundleIdentifier.lowercaseString containsString:q] ||
				      [a.sourceName.lowercaseString containsString:q]);
			if (!match) continue;
		}
		[out addObject:a];
	}
	self.filteredApps = out;
	[self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
	(void)tableView;
	(void)section;
	return self.filteredApps.count ? (NSInteger)self.filteredApps.count : 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
	(void)tableView;
	(void)section;
	AMStoreManager *store = [AMStoreManager shared];
	if (store.activePhase != AMTaskPhaseIdle)
		return store.activeStatusText;
	return [NSString stringWithFormat:@"Katalog (%lu aplikacji)", (unsigned long)self.filteredApps.count];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
	if (self.filteredApps.count == 0) {
		UITableViewCell *empty = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
		empty.selectionStyle = UITableViewCellSelectionStyleNone;
		empty.textLabel.numberOfLines = 0;
		empty.textLabel.textColor = [UIColor secondaryLabelColor];
		BOOL anyLoading = NO;
		for (AMSource *s in [AMStoreManager shared].sources) {
			if (s.loading) { anyLoading = YES; break; }
		}
		empty.textLabel.text = anyLoading ? @"Ladowanie katalogow aplikacji..." : @"Brak pasujacych aplikacji. Przeciagnij w dol aby odswiezyc lub sprawdz zakladke Zrodla.";
		return empty;
	}
	AMAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"AppCell" forIndexPath:indexPath];
	AMApp *app = self.filteredApps[(NSUInteger)indexPath.row];
	AMStoreManager *store = [AMStoreManager shared];
	[cell configureWithApp:app store:store];

	__weak typeof(self) weakSelf = self;
	cell.onActionTap = ^{
		__strong typeof(weakSelf) strongSelf = weakSelf;
		if (!strongSelf) return;
		AMStoreManager *sm = [AMStoreManager shared];
		BOOL isActive = (sm.activePhase != AMTaskPhaseIdle &&
				 [sm.activeBundleID caseInsensitiveCompare:app.bundleIdentifier] == NSOrderedSame);
		if (isActive) {
			if (sm.activePhase == AMTaskPhaseDownloading)
				[sm cancelActiveDownload];
			return;
		}
		AMInstalledApp *inst = sm.installedByBundleID[app.bundleIdentifier.lowercaseString];
		if (inst) {
			BOOL hasUpdate = (inst.version.length > 0 && app.bestVersion.version.length > 0 &&
					  AMCompareVersions(app.bestVersion.version, inst.version) == NSOrderedDescending);
			if (!hasUpdate) {
				[sm launchBundleID:app.bundleIdentifier fromViewController:strongSelf];
				return;
			}
		}
		AMAppDetailViewController *dvc = [[AMAppDetailViewController alloc] initWithApp:app];
		if (!app.isIOS16Compatible) {
			[strongSelf.navigationController pushViewController:dvc animated:YES];
			return;
		}
		[sm installApp:app version:app.bestVersion completion:^(BOOL ok, NSString *err) {
			if (ok) {
				AMShowAlert(strongSelf, @"Zainstalowano", [NSString stringWithFormat:@"%@ v%@ zostala dodana do ekranu glownego.", app.name, app.bestVersion.version]);
			} else if (err.length > 0) {
				AMShowAlert(strongSelf, @"Blad instalacji", err);
			}
		}];
	};
	return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
	[tableView deselectRowAtIndexPath:indexPath animated:YES];
	if (self.filteredApps.count == 0) return;
	AMApp *app = self.filteredApps[(NSUInteger)indexPath.row];
	AMAppDetailViewController *dvc = [[AMAppDetailViewController alloc] initWithApp:app];
	[self.navigationController pushViewController:dvc animated:YES];
}

@end

#pragma mark - Sources View Controller

@interface AMSourcesViewController : UITableViewController
@end

@implementation AMSourcesViewController

- (void)dealloc
{
	[[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad
{
	[super viewDidLoad];
	self.title = @"Zrodla";
	self.navigationItem.rightBarButtonItems = @[
		[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(addTapped)],
		[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refreshTapped)],
	];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reload) name:AMStoreCatalogDidUpdateNotification object:[AMStoreManager shared]];
}

- (void)reload
{
	[self.tableView reloadData];
}

- (void)refreshTapped
{
	[[AMStoreManager shared] refreshAllSources];
}

- (void)promptAddURL:(NSString *)prefill
{
	UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Dodaj zrodlo AltStore / SideStore"
								    message:@"Wklej adres URL pliku JSON repozytorium"
							     preferredStyle:UIAlertControllerStyleAlert];
	[ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
		tf.placeholder = @"https://example.com/apps.json";
		tf.text = prefill;
		tf.keyboardType = UIKeyboardTypeURL;
		tf.autocorrectionType = UITextAutocorrectionTypeNo;
		tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
	}];
	[ac addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:nil]];
	[ac addAction:[UIAlertAction actionWithTitle:@"Dodaj" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
		(void)a;
		NSString *u = ac.textFields.firstObject.text ?: @"";
		[[AMStoreManager shared] addSourceURL:u completion:^(BOOL ok, NSString *msg) {
			AMShowAlert(self, ok ? @"Dodano zrodlo" : @"Blad", msg ?: @"");
		}];
	}]];
	[self presentViewController:ac animated:YES completion:nil];
}

- (void)addTapped
{
	[self promptAddURL:@""];
}

- (NSArray<AMRecommendedRepo *> *)availableRecommended
{
	AMStoreManager *store = [AMStoreManager shared];
	NSMutableSet *activeURLs = [NSMutableSet set];
	for (AMSource *s in store.sources)
		[activeURLs addObject:s.urlString.lowercaseString];
	NSMutableArray *out = [NSMutableArray array];
	for (AMRecommendedRepo *r in store.recommendedRepos) {
		if (![activeURLs containsObject:r.urlString.lowercaseString])
			[out addObject:r];
	}
	return out;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
	(void)tableView;
	return 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
	(void)tableView;
	if (section == 0) return @"Aktywne repozytoria";
	if (section == 1) return @"Polecane katalogi (1-klik)";
	return @"Konfiguracja";
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
	(void)tableView;
	if (section == 0) return (NSInteger)[AMStoreManager shared].sources.count;
	if (section == 1) {
		NSInteger cnt = (NSInteger)[self availableRecommended].count;
		return cnt > 0 ? cnt : 1;
	}
	return 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
	(void)tableView;
	if (indexPath.section == 0) {
		UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
		AMSource *s = [AMStoreManager shared].sources[(NSUInteger)indexPath.row];
		cell.textLabel.text = s.name;
		cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
		if (s.loading) {
			cell.detailTextLabel.text = [NSString stringWithFormat:@"Odswiezanie... %@", s.urlString];
			cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
		} else if (s.lastError.length > 0 && s.apps.count == 0) {
			cell.detailTextLabel.text = [NSString stringWithFormat:@"Blad: %@ (%@)", s.lastError, s.urlString];
			cell.detailTextLabel.textColor = [UIColor systemRedColor];
		} else {
			cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu aplikacji • %@", (unsigned long)s.apps.count, s.urlString];
			cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
		}
		return cell;
	}
	if (indexPath.section == 1) {
		UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
		NSArray *recs = [self availableRecommended];
		if (recs.count == 0) {
			cell.textLabel.text = @"Wszystkie polecane katalogi zostaly juz dodane.";
			cell.textLabel.textColor = [UIColor secondaryLabelColor];
			cell.selectionStyle = UITableViewCellSelectionStyleNone;
		} else {
			AMRecommendedRepo *r = recs[(NSUInteger)indexPath.row];
			cell.textLabel.text = [NSString stringWithFormat:@"+ %@", r.name];
			cell.textLabel.textColor = [UIColor systemBlueColor];
			cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ • %@", r.subtitle, r.urlString];
		}
		return cell;
	}
	UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
	cell.textLabel.text = @"Przywroc domyslna liste zrodel";
	cell.textLabel.textColor = [UIColor systemOrangeColor];
	return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath
{
	(void)tableView;
	return indexPath.section == 0;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath
{
	(void)tableView;
	if (editingStyle == UITableViewCellEditingStyleDelete && indexPath.section == 0)
		[[AMStoreManager shared] removeSourceAtIndex:(NSUInteger)indexPath.row];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
	[tableView deselectRowAtIndexPath:indexPath animated:YES];
	if (indexPath.section == 0) {
		AMSource *s = [AMStoreManager shared].sources[(NSUInteger)indexPath.row];
		AMBrowseViewController *bvc = [[AMBrowseViewController alloc] initWithStyle:UITableViewStylePlain];
		bvc.singleSource = s;
		[self.navigationController pushViewController:bvc animated:YES];
	} else if (indexPath.section == 1) {
		NSArray *recs = [self availableRecommended];
		if ((NSUInteger)indexPath.row >= recs.count) return;
		AMRecommendedRepo *r = recs[(NSUInteger)indexPath.row];
		[[AMStoreManager shared] addSourceURL:r.urlString completion:^(BOOL ok, NSString *msg) {
			AMShowAlert(self, ok ? @"Dodano zrodlo" : @"Blad", msg ?: @"");
		}];
	} else {
		[[AMStoreManager shared] resetDefaultSources];
	}
}

@end

#pragma mark - Installed & Direct IPA View Controller

@interface AMInstalledViewController : UITableViewController <UIDocumentPickerDelegate>
@end

@implementation AMInstalledViewController

- (void)dealloc
{
	[[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad
{
	[super viewDidLoad];
	self.title = @"Zainstalowane";
	UIRefreshControl *rc = [[UIRefreshControl alloc] init];
	[rc addTarget:self action:@selector(pullRefresh) forControlEvents:UIControlEventValueChanged];
	self.refreshControl = rc;

	AMStoreManager *store = [AMStoreManager shared];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reload) name:AMStoreInstalledDidUpdateNotification object:store];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reload) name:AMStoreTaskDidUpdateNotification object:store];
}

- (void)pullRefresh
{
	[[AMStoreManager shared] refreshInstalledApps:^{
		[self.refreshControl endRefreshing];
	}];
}

- (void)reload
{
	[self.tableView reloadData];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
	(void)controller;
	NSURL *u = urls.firstObject;
	if (!u) return;
	[[AMStoreManager shared] installLocalIPA:u.path cleanupAfter:YES completion:^(BOOL ok, NSString *err) {
		AMShowAlert(self, ok ? @"Zainstalowano" : @"Blad instalacji", ok ? @"Aplikacja zostala zainstalowana." : (err ?: @"Blad"));
	}];
}

- (void)promptDirectURL
{
	UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Zainstaluj .ipa z URL"
								    message:@"Wklej bezposredni link http/https do pliku .ipa"
							     preferredStyle:UIAlertControllerStyleAlert];
	[ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
		tf.placeholder = @"https://example.com/app.ipa";
		tf.keyboardType = UIKeyboardTypeURL;
		tf.autocorrectionType = UITextAutocorrectionTypeNo;
		tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
	}];
	[ac addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:nil]];
	[ac addAction:[UIAlertAction actionWithTitle:@"Pobierz" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
		(void)a;
		NSString *u = ac.textFields.firstObject.text ?: @"";
		[[AMStoreManager shared] installDirectURL:u title:nil completion:^(BOOL ok, NSString *err) {
			AMShowAlert(self, ok ? @"Zainstalowano" : @"Blad", ok ? @"Aplikacja zostala dodana do ekranu glownego." : (err ?: @"Blad"));
		}];
	}]];
	[self presentViewController:ac animated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
	(void)tableView;
	return 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
	(void)tableView;
	if (section == 0) return @"Instalacja wlasnych paczek .ipa";
	if (section == 1) return @"Aplikacje zainstalowane (bez wygasania)";
	return @"Log operacji";
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
	(void)tableView;
	if (section == 0) return 3;
	if (section == 1) {
		NSUInteger cnt = [AMStoreManager shared].installedApps.count;
		return cnt > 0 ? (NSInteger)cnt : 1;
	}
	return 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
	(void)tableView;
	AMStoreManager *store = [AMStoreManager shared];
	if (indexPath.section == 0) {
		UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
		cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
		if (indexPath.row == 0) {
			cell.textLabel.text = @"Wybierz lokalny plik .ipa (Pliki / Safari)";
			cell.detailTextLabel.text = @"Rozpakuje, podpisze ad-hoc i zainstaluje na ekranie";
		} else if (indexPath.row == 1) {
			cell.textLabel.text = @"Pobierz i zainstaluj z URL (.ipa)";
			cell.detailTextLabel.text = @"Bezposredni adres http/https pliku .ipa";
		} else {
			cell.textLabel.text = @"Odswiez ekran glowny (lsreg -r)";
			cell.detailTextLabel.text = @"Przebuduj baze ikon LaunchServices";
		}
		return cell;
	}
	if (indexPath.section == 1) {
		UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
		if (store.installedApps.count == 0) {
			cell.textLabel.text = @"Brak dodatkowych aplikacji (.ipa)";
			cell.textLabel.textColor = [UIColor secondaryLabelColor];
			cell.selectionStyle = UITableViewCellSelectionStyleNone;
		} else {
			AMInstalledApp *item = store.installedApps[(NSUInteger)indexPath.row];
			cell.textLabel.text = item.version.length ? [NSString stringWithFormat:@"%@ (v%@)", item.displayName, item.version] : item.displayName;
			cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ • przesun w lewo aby usunac", item.bundleID];
			cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
		}
		return cell;
	}
	UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
	cell.selectionStyle = UITableViewCellSelectionStyleNone;
	cell.textLabel.text = store.activePhase != AMTaskPhaseIdle ? [NSString stringWithFormat:@"%@\n\n%@", store.activeStatusText, store.lastInstallLog] : store.lastInstallLog;
	cell.textLabel.numberOfLines = 0;
	cell.textLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
	return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath
{
	(void)tableView;
	return indexPath.section == 1 && [AMStoreManager shared].installedApps.count > 0;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath
{
	(void)tableView;
	if (editingStyle != UITableViewCellEditingStyleDelete || indexPath.section != 1) return;
	NSArray *apps = [AMStoreManager shared].installedApps;
	if ((NSUInteger)indexPath.row >= apps.count) return;
	AMInstalledApp *item = apps[(NSUInteger)indexPath.row];
	[[AMStoreManager shared] uninstallAppFolder:item.appFolder completion:^(BOOL ok, NSString *err) {
		if (!ok)
			AMShowAlert(self, @"Blad usuwania", err ?: @"Nie udalo sie usunac aplikacji.");
	}];
}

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
			[self promptDirectURL];
		} else {
			[[AMStoreManager shared] refreshHomeScreenWithCompletion:^(BOOL ok, NSString *err) {
				AMShowAlert(self, ok ? @"Odswiezono" : @"Blad", ok ? @"Baza ikon zostala zaktualizowana." : (err ?: @"Blad"));
			}];
		}
		return;
	}
	if (indexPath.section == 1) {
		NSArray *apps = [AMStoreManager shared].installedApps;
		if ((NSUInteger)indexPath.row < apps.count) {
			AMInstalledApp *item = apps[(NSUInteger)indexPath.row];
			[[AMStoreManager shared] launchBundleID:item.bundleID fromViewController:self];
		}
	}
}

@end

#pragma mark - AppDelegate & Entry

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) UITabBarController *tabs;
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions
{
	(void)application;
	(void)launchOptions;
	self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];

	AMBrowseViewController *browse = [[AMBrowseViewController alloc] initWithStyle:UITableViewStylePlain];
	UINavigationController *navBrowse = [[UINavigationController alloc] initWithRootViewController:browse];
	navBrowse.navigationBar.prefersLargeTitles = YES;
	navBrowse.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Sklep" image:[UIImage systemImageNamed:@"bag.fill"] tag:0];

	AMSourcesViewController *sources = [[AMSourcesViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
	UINavigationController *navSources = [[UINavigationController alloc] initWithRootViewController:sources];
	navSources.navigationBar.prefersLargeTitles = YES;
	navSources.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Zrodla" image:[UIImage systemImageNamed:@"globe"] tag:1];

	AMInstalledViewController *installed = [[AMInstalledViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
	UINavigationController *navInstalled = [[UINavigationController alloc] initWithRootViewController:installed];
	navInstalled.navigationBar.prefersLargeTitles = YES;
	navInstalled.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Zainstalowane" image:[UIImage systemImageNamed:@"square.and.arrow.down.fill"] tag:2];

	self.tabs = [[UITabBarController alloc] init];
	self.tabs.viewControllers = @[navBrowse, navSources, navInstalled];
	self.window.rootViewController = self.tabs;
	[self.window makeKeyAndVisible];

	[[AMStoreManager shared] loadCachedAndRefresh];
	return YES;
}

- (void)handleURL:(NSURL *)url
{
	UIViewController *top = self.tabs.selectedViewController ?: self.tabs;
	if (url.isFileURL) {
		NSString *path = url.path;
		UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Zainstalowac paczke .ipa?"
									    message:path.lastPathComponent
								     preferredStyle:UIAlertControllerStyleAlert];
		[ac addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:nil]];
		[ac addAction:[UIAlertAction actionWithTitle:@"Zainstaluj" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
			(void)a;
			[[AMStoreManager shared] installLocalIPA:path cleanupAfter:YES completion:^(BOOL ok, NSString *err) {
				AMShowAlert(top, ok ? @"Zainstalowano" : @"Blad instalacji", ok ? @"Aplikacja zostala zainstalowana." : (err ?: @"Blad"));
			}];
		}]];
		[top presentViewController:ac animated:YES completion:nil];
		return;
	}

	NSURLComponents *comp = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
	NSString *targetURL = nil;
	for (NSURLQueryItem *qi in comp.queryItems) {
		if ([qi.name isEqualToString:@"url"] && qi.value.length > 0) {
			targetURL = qi.value;
			break;
		}
	}
	if (targetURL.length == 0) return;

	NSString *host = comp.host.lowercaseString ?: @"";
	if ([host isEqualToString:@"install"]) {
		UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Pobrac i zainstalowac .ipa?"
									    message:targetURL
								     preferredStyle:UIAlertControllerStyleAlert];
		[ac addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:nil]];
		[ac addAction:[UIAlertAction actionWithTitle:@"Zainstaluj" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
			(void)a;
			[[AMStoreManager shared] installDirectURL:targetURL title:nil completion:^(BOOL ok, NSString *err) {
				AMShowAlert(top, ok ? @"Zainstalowano" : @"Blad", ok ? @"Aplikacja zostala dodana do ekranu glownego." : (err ?: @"Blad"));
			}];
		}]];
		[top presentViewController:ac animated:YES completion:nil];
	} else {
		UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Dodac repozytorium do AltMarket?"
									    message:targetURL
								     preferredStyle:UIAlertControllerStyleAlert];
		[ac addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:nil]];
		[ac addAction:[UIAlertAction actionWithTitle:@"Dodaj" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
			(void)a;
			[[AMStoreManager shared] addSourceURL:targetURL completion:^(BOOL ok, NSString *msg) {
				AMShowAlert(top, ok ? @"Dodano zrodlo" : @"Blad", msg ?: @"");
			}];
		}]];
		[top presentViewController:ac animated:YES completion:nil];
	}
}

- (BOOL)application:(UIApplication *)app openURL:(NSURL *)url options:(NSDictionary<UIApplicationOpenURLOptionsKey,id> *)options
{
	(void)app;
	(void)options;
	dispatch_async(dispatch_get_main_queue(), ^{
		[self handleURL:url];
	});
	return YES;
}

@end

int main(int argc, char *argv[])
{
	@autoreleasepool {
		return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
	}
}
