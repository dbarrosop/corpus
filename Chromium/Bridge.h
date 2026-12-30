#import <AppKit/AppKit.h>
#import "Handlers.h"

NS_ASSUME_NONNULL_BEGIN

NS_SWIFT_UI_ACTOR
@protocol ChromiumDelegate <NSApplicationDelegate>
- (void)requestQuit;
@end

#ifdef __cplusplus
extern "C" {
#endif
int ChromiumStart(NSString *root, NSArray<NSString *> *extensions, BOOL testing);
NSString *ChromiumVersion(void);
void ChromiumRun(void);
void ChromiumQuit(void);
#ifdef __cplusplus
}
#endif

NS_SWIFT_UI_ACTOR
@interface ChromiumProfile : NSObject
- (instancetype)initWithIdentifier:(NSString *_Nullable)identifier
    NS_SWIFT_NAME(init(identifier:)); // nil: private, empty: global
- (void)setBlockedHosts:(NSArray<NSString *> *)hosts;
- (BOOL)showClearData;
- (void)revokeLocationGrant:(NSString *)address;
#if DEBUG
- (void)seedLocationGrant:(NSString *)address;
- (BOOL)hasLocationGrant:(NSString *)address;
#endif
@property(nonatomic, readonly) BOOL isPersistent;
@end

@interface ChromiumProfile (Actions)
- (nullable NSWindow *)showExtension:(NSString *)url inWindow:(NSWindow *)parent frame:(NSRect)frame tabID:(int)tab
                             resize:(void (^_Nullable)(NSWindow *, NSSize))resize
    NS_SWIFT_NAME(showExtension(_:in:frame:tabID:resize:));
- (void)closeExtension:(NSString *)url;
- (BOOL)extensionOpen:(NSString *)url;
- (BOOL)showOptions:(NSString *)url;
@property(nonatomic, readonly) BOOL extensionDeveloperMode;
- (BOOL)changeExtensionDeveloperMode:(BOOL)enabled;
- (NSSet<NSString *> *)extensionsRequiringDeveloperMode:(NSArray<NSString *> *)identifiers;
@end

NS_SWIFT_UI_ACTOR
@interface ChromiumView : NSView
CORPUS_HANDLER_PROPERTIES
@property(nonatomic, copy, nullable) void (^ready)(void);
@property(nonatomic, copy, nullable) void (^unhandledPalette)(void);
@property(nonatomic, copy, nullable) void (^changed)(void);
@property(nonatomic, copy, nullable) void (^addressChanged)(NSString *address);
@property(nonatomic, copy, nullable) void (^titleChanged)(NSString *title);
@property(nonatomic, copy, nullable) void (^progressChanged)(double fraction);
@property(nonatomic, copy, nullable) BOOL (^beforeNavigation)(NSString *url, NSString *method, BOOL gesture, BOOL form);
@property(nonatomic, copy, nullable) void (^committed)(NSString *address);
@property(nonatomic, copy, nullable) void (^loaded)(NSString *address, int status);
@property(nonatomic, copy, nullable) void (^failed)(NSString *error, NSString *_Nullable address, BOOL terminated);
@property(nonatomic, copy, nullable) void (^aborted)(NSString *address);
@property(nonatomic, copy, nullable) void (^mediaActivity)(NSString *event);
@property(nonatomic, copy, nullable) ChromiumView *_Nullable (^popup)(NSString *address, BOOL background);
@property(nonatomic, copy, nullable) void (^opened)(NSString *address, BOOL background);
@property(nonatomic, copy, nullable) void (^didClose)(void);
@property(nonatomic, copy, nullable) void (^closeCancelled)(void);
@property(nonatomic, copy, nullable) void (^found)(BOOL result);
@property(nonatomic, copy, nullable) void (^resultReceived)(int identifier, BOOL success, NSData *result);
@property(nonatomic, copy, nullable) void (^disconnected)(void);
@property(nonatomic, readonly) BOOL hasDevTools;
@property(nonatomic, readonly) BOOL isLoading;
@property(nonatomic, readonly) BOOL hasBackEntry;
@property(nonatomic, readonly) BOOL hasForwardEntry;
@property(nonatomic, readonly) BOOL hasBrowser;
@property(nonatomic, copy, nullable) void (^scriptContextCreated)(NSData *context);
- (BOOL)startInProfile:(ChromiumProfile *)profile NS_SWIFT_NAME(start(in:));
- (void)navigate:(NSString *)address;
- (void)back;
- (void)forward;
- (void)reload;
- (void)reloadFromOrigin;
- (void)stopLoading;
- (void)focus;
- (void)zoom:(double)scale;
- (void)search:(NSString *)text forward:(BOOL)forward next:(BOOL)next;
- (nullable NSWindow *)openDevTools:(ChromiumView *)frontend NS_SWIFT_NAME(openDevTools(frontend:));
- (void)closeDevTools;
- (BOOL)tryCloseBrowser;
- (void)close;
- (BOOL)sendProtocolMessage:(NSData *)message;
- (void)visitHistory:(void (^)(NSString *address, BOOL current, BOOL unsafeToRestore, BOOL last))visitor;
#if DEBUG
- (void)loadFixture:(NSString *)html address:(NSString *)address;
#endif
@end

NS_ASSUME_NONNULL_END
