#pragma once
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, ChromiumDownloadResult) {
    ChromiumDownloadResultComplete, ChromiumDownloadResultCancelled, ChromiumDownloadResultInterrupted
};

NS_SWIFT_UI_ACTOR
@interface ChromiumDownload : NSObject
@property(nonatomic, readonly) NSProgress *progress;
@property(nonatomic, copy, nullable) void (^finished)(ChromiumDownloadResult result);
- (void)saveTo:(NSString *)path NS_SWIFT_NAME(save(to:));
- (void)cancel;
@end

typedef NS_OPTIONS(NSUInteger, ChromiumPermission) {
    ChromiumPermissionCamera = 1, ChromiumPermissionMicrophone = 2, ChromiumPermissionLocation = 4
};

typedef NS_ENUM(NSInteger, ChromiumDialog) {
    ChromiumDialogAlert, ChromiumDialogConfirm, ChromiumDialogPrompt, ChromiumDialogLeave, ChromiumDialogReload
};

typedef void (^ChromiumAuthReply)(NSString *_Nullable user, NSString *_Nullable password);
typedef NS_ENUM(NSInteger, ChromiumPermissionDecision) {
    ChromiumPermissionDecisionDismiss, ChromiumPermissionDecisionDeny, ChromiumPermissionDecisionAllow
};
typedef void (^ChromiumPermissionReply)(ChromiumPermissionDecision decision);
typedef void (^ChromiumDialogReply)(BOOL accepted, NSString *input);
typedef void (^ChromiumFilesReply)(NSArray<NSString *> *paths);

#define CORPUS_HANDLER_PROPERTIES \
@property(nonatomic, copy, nullable) void (^beginDownload)(ChromiumDownload *, NSString *name, NSString *source, NSString *mimeType); \
@property(nonatomic, copy, nullable) void (^authenticate)(NSString *, NSString *, NSInteger, ChromiumAuthReply); \
@property(nonatomic, copy, nullable) void (^requestPermission)(NSString *, ChromiumPermission, uint64_t, ChromiumPermissionReply); \
@property(nonatomic, copy, nullable) void (^dismissPermission)(uint64_t); \
@property(nonatomic) BOOL capturingCamera; \
@property(nonatomic) BOOL capturingMicrophone; \
@property(nonatomic, copy, nullable) void (^captureChanged)(void); \
@property(nonatomic, copy, nullable) void (^scriptDialog)(ChromiumDialog, NSString *, NSString *, NSString *, ChromiumDialogReply); \
@property(nonatomic, copy, nullable) void (^resetDialogs)(void); \
@property(nonatomic, copy, nullable) void (^chooseFiles)(BOOL, BOOL, NSArray<NSString *> *, ChromiumFilesReply);

NS_ASSUME_NONNULL_END
