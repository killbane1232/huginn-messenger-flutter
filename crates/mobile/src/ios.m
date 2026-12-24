#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <UserNotifications/UserNotifications.h>
#import <AVFoundation/AVFoundation.h>
#include <stdlib.h>
#include <string.h>

extern void huginn_ios_picked(const char *paths, int failed);
extern void huginn_ios_foreground(int active);
extern void huginn_ios_scanned(const char *text);

static NSURL *dataRoot(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *support = [fm URLForDirectory:NSApplicationSupportDirectory
                               inDomain:NSUserDomainMask
                      appropriateForURL:nil
                                 create:YES
                                  error:nil];
    NSURL *root = [support URLByAppendingPathComponent:@"Huginn" isDirectory:YES];
    if (!root || ![fm createDirectoryAtURL:root withIntermediateDirectories:YES
                                attributes:nil error:nil]) {
        return nil;
    }
    return root;
}

char *huginn_ios_root(void) {
    @autoreleasepool {
        const char *path = dataRoot().fileSystemRepresentation;
        return path ? strdup(path) : NULL;
    }
}

void huginn_ios_free_path(char *path) { free(path); }

// Slint owns the scene delegate. Only present on its active, visible window.
static UIViewController *presenter(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive ||
            ![scene isKindOfClass:UIWindowScene.class]) {
            continue;
        }
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.isKeyWindow || window.hidden) continue;
            UIViewController *root = window.rootViewController;
            if (root.viewIfLoaded.window && !root.presentedViewController &&
                !root.isBeingDismissed) return root;
        }
    }
    return nil;
}

static int onMain(BOOL (^action)(void)) {
    if (NSThread.isMainThread) return action();
    __block BOOL presented = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{ presented = action(); });
    return presented;
}

static void anchorPopover(UIViewController *sheet, UIViewController *host) {
    UIPopoverPresentationController *popover = sheet.popoverPresentationController;
    popover.sourceView = host.view;
    CGRect bounds = host.view.bounds;
    popover.sourceRect = CGRectMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds), 1, 1);
    popover.permittedArrowDirections = 0;
}

// A picker result can reside in a temporary provider directory. Keep an
// independent copy for queued messages and retries, without moving the source.
static NSURL *importDocument(NSURL *source) {
    if (!source.isFileURL) return nil;
    NSURL *root = dataRoot();
    if (!root) return nil;
    NSURL *imports = [root URLByAppendingPathComponent:@"imports" isDirectory:YES];
    NSURL *folder = [imports URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL scoped = [source startAccessingSecurityScopedResource];
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    __block NSURL *result = nil;
    [coordinator coordinateReadingItemAtURL:source options:0 error:nil byAccessor:^(NSURL *file) {
        NSDictionary *attributes = [file resourceValuesForKeys:@[NSURLIsRegularFileKey,
            NSURLIsSymbolicLinkKey] error:nil];
        if (![attributes[NSURLIsRegularFileKey] boolValue] ||
            [attributes[NSURLIsSymbolicLinkKey] boolValue]) return;
        NSString *name = file.lastPathComponent;
        if (!name.length || [name isEqualToString:@"."] || [name isEqualToString:@".."]) return;
        if (![fm createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil]) return;
        NSURL *dest = [folder URLByAppendingPathComponent:name isDirectory:NO];
        if ([fm copyItemAtURL:file toURL:dest error:nil]) {
            result = dest;
        } else {
            [fm removeItemAtURL:folder error:nil];
        }
    }];
    if (scoped) [source stopAccessingSecurityScopedResource];
    return result;
}

@interface HuginnDocumentDelegate : NSObject <UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate>
@property(nonatomic) BOOL copying;
@end

// Both UIKit delegates are weak. This reference is accessed on the main
// queue only, and survives interactive dismissal and the background copy.
static HuginnDocumentDelegate *activeImport;

@implementation HuginnDocumentDelegate
- (void)finish:(NSArray<NSString *> *)files failed:(int)failed {
    if (activeImport != self) return;
    activeImport = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:files options:0 error:nil];
    NSString *paths = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    huginn_ios_picked(paths.UTF8String, failed);
}

- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (self.copying || activeImport != self) return;
    self.copying = YES;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSMutableArray<NSString *> *paths = [NSMutableArray array];
            for (NSURL *source in urls) {
                NSURL *file = importDocument(source);
                if (file) [paths addObject:file.path];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self finish:paths failed:(int)(urls.count - paths.count)];
            });
        }
    });
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)picker {
    if (!self.copying) [self finish:@[] failed:0];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)controller {
    if (!self.copying) [self finish:@[] failed:0];
}
@end

int huginn_ios_pick(int multiple) {
    return onMain(^BOOL{
        UIViewController *host = presenter();
        if (!host || activeImport) return NO;
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
            initForOpeningContentTypes:@[UTTypeData] asCopy:YES];
        picker.allowsMultipleSelection = multiple != 0;
        activeImport = [HuginnDocumentDelegate new];
        picker.delegate = activeImport;
        anchorPopover(picker, host);
        [host presentViewController:picker animated:YES completion:nil];
        picker.presentationController.delegate = activeImport;
        return YES;
    });
}

int huginn_ios_share(const char *path) {
    @autoreleasepool {
        NSURL *file = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
        if (![NSFileManager.defaultManager isReadableFileAtPath:file.path]) return 0;
        return onMain(^BOOL{
            UIViewController *host = presenter();
            if (!host) return NO;
            UIActivityViewController *sheet = [[UIActivityViewController alloc]
                initWithActivityItems:@[file] applicationActivities:nil];
            anchorPopover(sheet, host);
            [host presentViewController:sheet animated:YES completion:nil];
            return YES;
        });
    }
}

// Scene notifications leave Slint's delegates in control of the event loop.
// These alerts are local to the running app and contain no message text.
@interface HuginnEvents : NSObject <UNUserNotificationCenterDelegate>
@end

@implementation HuginnEvents
- (void)activated:(NSNotification *)event { huginn_ios_foreground(1); }
- (void)deactivated:(NSNotification *)event { huginn_ios_foreground(0); }
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))complete {
    complete(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList);
}
@end

void huginn_ios_observe(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        static HuginnEvents *events;
        if (events) return;
        events = [HuginnEvents new];
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        [nc addObserver:events selector:@selector(activated:) name:UISceneDidActivateNotification object:nil];
        [nc addObserver:events selector:@selector(deactivated:) name:UISceneWillDeactivateNotification object:nil];
        UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
        if (!center.delegate) center.delegate = events;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (scene.activationState == UISceneActivationStateForegroundActive) {
                huginn_ios_foreground(1);
                break;
            }
        }
    });
}

void huginn_ios_request_notifications(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [UNUserNotificationCenter.currentNotificationCenter
            requestAuthorizationWithOptions:UNAuthorizationOptionAlert
            completionHandler:^(__unused BOOL granted, __unused NSError *error) {}];
    });
}

int huginn_ios_notify(const char *from, const char *chat, const char *preview) {
    @autoreleasepool {
        NSString *sender = [NSString stringWithUTF8String:from];
        NSString *identifier = [NSString stringWithUTF8String:chat];
        if (!sender.length || !identifier.length) return 0;
        UNMutableNotificationContent *content = [UNMutableNotificationContent new];
        content.title = sender;
        content.body = [NSString stringWithUTF8String:preview];
        content.threadIdentifier = identifier;
        UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:identifier
            content:content trigger:nil];
        [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:request
            withCompletionHandler:nil];
        return 1;
    }
}

// Configuration and start/stop may block, so they share a private serial
// queue. Only the metadata delegate and the preview layer run on the main queue.
@interface HuginnQRController : UIViewController <AVCaptureMetadataOutputObjectsDelegate>
@property(nonatomic, strong) AVCaptureSession *session;
@property(nonatomic, strong) AVCaptureVideoPreviewLayer *preview;
@property(nonatomic, strong) dispatch_queue_t sessionQueue;
@property(nonatomic) BOOL started;
@property(nonatomic) BOOL done;
@end

@implementation HuginnQRController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Сканировать QR-код";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"Отмена" style:UIBarButtonItemStylePlain target:self action:@selector(cancel)];
    self.view.backgroundColor = UIColor.blackColor;
    self.sessionQueue = dispatch_queue_create("com.huginn.rustclient.scanner", DISPATCH_QUEUE_SERIAL);
}

- (void)finish:(NSString *)code {
    if (self.done) return;
    self.done = YES;
    AVCaptureSession *session = self.session;
    if (session) dispatch_async(self.sessionQueue, ^{ [session stopRunning]; });
    [self.navigationController dismissViewControllerAnimated:YES completion:^{
        if (code.length) huginn_ios_scanned(code.UTF8String);
    }];
}

- (void)cancel { [self finish:nil]; }

- (void)showError:(NSString *)reason {
    if (self.done || !self.view.window) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Камера недоступна"
        message:reason preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Закрыть" style:UIAlertActionStyleCancel
        handler:^(__unused UIAlertAction *action) { [self cancel]; }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.started) return;
    self.started = YES;
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.done) return;
            if (granted) [self configureCamera];
            else [self showError:@"Разрешите Huginn доступ к камере в настройках iOS."];
        });
    }];
}

- (void)configureCamera {
    AVCaptureSession *session = [AVCaptureSession new];
    self.session = session;
    dispatch_async(self.sessionQueue, ^{
        AVCaptureDevice *camera = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
        AVCaptureDeviceInput *input = camera ? [AVCaptureDeviceInput deviceInputWithDevice:camera error:nil] : nil;
        AVCaptureMetadataOutput *output = [AVCaptureMetadataOutput new];
        if (input && [session canAddInput:input]) {
            [session addInput:input];
            if ([session canAddOutput:output]) [session addOutput:output];
        }
        if (![output.availableMetadataObjectTypes containsObject:AVMetadataObjectTypeQRCode]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self showError:@"Устройство не поддерживает чтение QR-кодов."];
            });
            return;
        }
        output.metadataObjectTypes = @[AVMetadataObjectTypeQRCode];
        [output setMetadataObjectsDelegate:self queue:dispatch_get_main_queue()];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.done) return;
            self.preview = [AVCaptureVideoPreviewLayer layerWithSession:session];
            self.preview.videoGravity = AVLayerVideoGravityResizeAspectFill;
            [self.view.layer addSublayer:self.preview];
            [self.view setNeedsLayout];
            dispatch_async(self.sessionQueue, ^{
                [session startRunning];
                if (!session.isRunning) dispatch_async(dispatch_get_main_queue(), ^{
                    [self showError:@"Не удалось запустить камеру."];
                });
            });
        });
    });
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.preview.frame = self.view.bounds;
    AVCaptureConnection *connection = self.preview.connection;
    UIInterfaceOrientation orientation = self.view.window.windowScene.interfaceOrientation;
    if (connection.isVideoOrientationSupported && orientation != UIInterfaceOrientationUnknown) {
        connection.videoOrientation = (AVCaptureVideoOrientation)orientation;
    }
}

- (void)captureOutput:(AVCaptureOutput *)output didOutputMetadataObjects:(NSArray<AVMetadataObject *> *)objects
       fromConnection:(AVCaptureConnection *)connection {
    for (AVMetadataObject *object in objects) {
        if (![object.type isEqual:AVMetadataObjectTypeQRCode]) continue;
        NSString *value = ((AVMetadataMachineReadableCodeObject *)object).stringValue;
        const char *utf8 = value.UTF8String;
        if (value.length && utf8 && strlen(utf8) == [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) {
            [self finish:value];
            return;
        }
    }
}
@end

int huginn_ios_scan(void) {
    return onMain(^BOOL{
        UIViewController *host = presenter();
        if (!host) return NO;
        UINavigationController *scanner = [[UINavigationController alloc]
            initWithRootViewController:[HuginnQRController new]];
        scanner.modalPresentationStyle = UIModalPresentationFullScreen;
        [host presentViewController:scanner animated:YES completion:nil];
        return YES;
    });
}
