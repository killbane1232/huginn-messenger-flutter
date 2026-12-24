#import <AppKit/AppKit.h>

extern void huginn_macos_selected(const char *paths, int multiple);
extern void huginn_macos_exported(int success);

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
