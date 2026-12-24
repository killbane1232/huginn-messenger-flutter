#import <AppKit/AppKit.h>
#import <UserNotifications/UserNotifications.h>

extern void huginn_macos_selected(const char *paths, int multiple);
extern void huginn_macos_exported(int success);
extern void huginn_macos_open_updates(void);

// Only the download worker waits for Launch Services. Installer handles
// package approval and privileges, including any Gatekeeper prompts.
int huginn_macos_install(const char *source) {
    @autoreleasepool {
        if (NSThread.isMainThread) return 0;
        NSURL *package = [NSURL fileURLWithFileSystemRepresentation:source
            isDirectory:NO relativeToURL:nil];
        if (![package.pathExtension isEqualToString:@"pkg"]) return 0;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block BOOL opened = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSURL *installer = [NSURL fileURLWithPath:@"/System/Library/CoreServices/Installer.app"];
            [NSWorkspace.sharedWorkspace openURLs:@[package]
                withApplicationAtURL:installer
                configuration:NSWorkspaceOpenConfiguration.configuration
                completionHandler:^(NSRunningApplication *app, NSError *error) {
                    opened = app != nil && error == nil;
                    dispatch_semaphore_signal(done);
                }];
        });
        return dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC)) == 0
            && opened;
    }
}

int huginn_macos_open_security_settings(void) {
    @autoreleasepool {
        NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
        for (NSString *address in @[
            @"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
            @"x-apple.systempreferences:com.apple.preference.security?General"
        ]) {
            if ([workspace openURL:[NSURL URLWithString:address]]) return 1;
        }
        NSURL *settings = [workspace URLForApplicationWithBundleIdentifier:@"com.apple.systempreferences"];
        return settings && [workspace openURL:settings];
    }
}

static NSString *const updateIdentifier = @"huginn://settings/updates";

@interface HuginnUpdateNotifications : NSObject <UNUserNotificationCenterDelegate>
@end

@implementation HuginnUpdateNotifications
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))complete {
    complete(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList |
        UNNotificationPresentationOptionSound);
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))complete {
    if ([response.notification.request.identifier isEqualToString:updateIdentifier] &&
        [response.actionIdentifier isEqualToString:UNNotificationDefaultActionIdentifier]) {
        huginn_macos_open_updates();
    }
    complete();
}
@end

void huginn_macos_init_update_notifications(void) {
    // UserNotifications is unavailable in unbundled command-line builds.
    if (!NSBundle.mainBundle.bundleIdentifier.length) return;
    static HuginnUpdateNotifications *events;
    if (!events) events = [HuginnUpdateNotifications new];
    UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
    if (!center.delegate) center.delegate = events;
}

int huginn_macos_notify_update(const char *version) {
    @autoreleasepool {
        if (!NSBundle.mainBundle.bundleIdentifier.length) return 0;
        NSString *number = [NSString stringWithUTF8String:version];
        if (!number.length) return 0;
        UNMutableNotificationContent *content = [UNMutableNotificationContent new];
        content.title = @"Доступно обновление";
        content.body = [NSString stringWithFormat:
            @"Доступна версия Huginn %@. Нажмите, чтобы открыть обновления в настройках.", number];
        content.sound = UNNotificationSound.defaultSound;
        UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:updateIdentifier
            content:content trigger:nil];
        UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
        [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
            completionHandler:^(BOOL granted, NSError *error) {
                if (granted && !error) {
                    [center addNotificationRequest:request withCompletionHandler:nil];
                }
            }];
        return 1;
    }
}

// AppKit panels must be presented on the main queue even when export was
// requested by the network worker. Avoid blocking Slint's event loop.
static void present(NSSavePanel *panel, void (^done)(NSModalResponse)) {
    NSWindow *host = NSApp.keyWindow ?: NSApp.mainWindow;
    if (host && !host.attachedSheet) {
        [panel beginSheetModalForWindow:host completionHandler:done];
    } else {
        [panel beginWithCompletionHandler:done];
    }
}

void huginn_macos_pick(int multiple) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.canChooseFiles = YES;
        panel.canChooseDirectories = NO;
        panel.allowsMultipleSelection = multiple != 0;
        panel.resolvesAliases = YES;
        panel.title = multiple ? @"Выберите файлы" : @"Импорт настроек";
        present(panel, ^(NSModalResponse response) {
            if (response != NSModalResponseOK || panel.URLs.count == 0) {
                huginn_macos_selected("[]", multiple);
                return;
            }
            NSMutableArray<NSURL *> *scopes = [NSMutableArray array];
            NSMutableArray<NSFileAccessIntent *> *intents = [NSMutableArray array];
            for (NSURL *file in panel.URLs) {
                if ([file startAccessingSecurityScopedResource]) [scopes addObject:file];
                [intents addObject:[NSFileAccessIntent readingIntentWithURL:file options:0]];
            }
            NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
            NSOperationQueue *queue = [[NSOperationQueue alloc] init];
            queue.qualityOfService = NSQualityOfServiceUserInitiated;
            [coordinator coordinateAccessWithIntents:intents queue:queue byAccessor:^(NSError *error) {
                @autoreleasepool {
                    NSString *paths = nil;
                    if (!error) {
                        NSMutableArray<NSString *> *list = [NSMutableArray array];
                        for (NSFileAccessIntent *intent in intents) {
                            if (intent.URL.path) [list addObject:intent.URL.path];
                        }
                        NSData *data = [NSJSONSerialization dataWithJSONObject:list options:0 error:nil];
                        if (data) paths = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                    }
                    // Rust stages files off the UI thread before scopes end.
                    huginn_macos_selected(paths.UTF8String, multiple);
                    for (NSURL *url in scopes) [url stopAccessingSecurityScopedResource];
                }
            }];
        });
    });
}

void huginn_macos_save(const char *source) {
    @autoreleasepool {
        NSURL *input = [NSURL fileURLWithFileSystemRepresentation:source isDirectory:NO relativeToURL:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            NSSavePanel *panel = [NSSavePanel savePanel];
            panel.title = @"Сохранить копию";
            panel.nameFieldStringValue = input.lastPathComponent;
            panel.canCreateDirectories = YES;
            present(panel, ^(NSModalResponse response) {
                if (response != NSModalResponseOK) return;
                NSURL *chosen = panel.URL;
                if (!chosen) {
                    huginn_macos_exported(0);
                    return;
                }
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                    @autoreleasepool {
                        BOOL scoped = [chosen startAccessingSecurityScopedResource];
                        NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
                        __block BOOL success = NO;
                        NSError *error = nil;
                        [coordinator coordinateWritingItemAtURL:chosen
                            options:NSFileCoordinatorWritingForReplacing error:&error
                            byAccessor:^(NSURL *output) {
                                if ([output.URLByStandardizingPath isEqual:input.URLByStandardizingPath]) return;
                                NSData *data = [NSData dataWithContentsOfURL:input
                                    options:NSDataReadingMappedIfSafe error:nil];
                                success = [data writeToURL:output options:NSDataWritingAtomic error:nil];
                            }];
                        if (scoped) [chosen stopAccessingSecurityScopedResource];
                        huginn_macos_exported(success && !error);
                    }
                });
            });
        });
    }
}
