#import "Bridge.h"

#include <cmath>
#include <crt_externs.h>
#include <map>
#include <mutex>
#include <set>
#include "include/cef_app.h"
#include "include/cef_version.h"
#include "include/cef_application_mac.h"
#include "include/cef_client.h"
#include "include/cef_parser.h"
#include "include/wrapper/cef_library_loader.h"
#include "include/views/cef_browser_view.h"
#include "include/views/cef_window.h"
#if DEBUG
#include "include/wrapper/cef_stream_resource_handler.h"
#endif
#include "Handlers.inc"

// Chromium owns the AppKit run loop. Don't let -[NSApplication terminate:]
// exit while renderer views or CEF's profile are still live.
@interface LabApplication : NSApplication <CefAppProtocol>
@property(nonatomic, getter=isHandlingSendEvent) BOOL handlingSendEvent;
@end

@implementation LabApplication
- (void)sendEvent:(NSEvent *)event {
    CefScopedSendingEvent scope;
    [super sendEvent:event];
}
- (void)terminate:(id)sender {
    [(id<ChromiumDelegate>)self.delegate requestQuit];
}
@end

namespace {
std::unique_ptr<CefScopedLibraryLoader> loader;
std::string cacheRoot;
bool quitting = false;
std::set<int> browsers;
using ExtensionKey = std::pair<std::string, std::string>;
std::map<ExtensionKey, int> extensions;
NSString *string(const CefString &value) { return @(value.ToString().c_str()); }

// Runs on the IO thread. Never reach through a Swift view/model from here.
// Use the canonical host, not a substring or regex over the untrusted URL.
class Filter final : public CefRequestContextHandler, public CefResourceRequestHandler {
    std::mutex lock_;
    std::set<std::string> hosts_;
public:
    void set(NSArray<NSString *> *list) {
        std::set<std::string> next;
        for (NSString *entry in list) next.insert(entry.UTF8String);
        std::lock_guard guard(lock_);
        hosts_.swap(next);
    }
    CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
        CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest>, bool,
        bool, const CefString &, bool &) override { return this; }

    ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                     CefRefPtr<CefRequest> request, CefRefPtr<CefCallback>) override {
        std::lock_guard guard(lock_);
        if (hosts_.empty()) return RV_CONTINUE;
        CefURLParts parts;
        if (!CefParseURL(request->GetURL(), parts)) return RV_CANCEL;
        auto host = CefString(&parts.host).ToString();
        if (host.ends_with('.')) host.pop_back();
        while (!host.empty()) {
            if (hosts_.contains(host)) return RV_CANCEL;
            auto dot = host.find('.');
            if (dot == std::string::npos) break;
            host.erase(0, dot + 1);
        }
        return RV_CONTINUE;
    }
    IMPLEMENT_REFCOUNTING(Filter);
};

#if DEBUG
// Only XCTest's synthetic documents need a custom resource handler.
class Fixture final : public CefResourceRequestHandler {
    CefRefPtr<Filter> filter_;
    std::string html_;
public:
    Fixture(CefRefPtr<Filter> filter, const std::string &html) : filter_(filter), html_(html) {}
    CefRefPtr<CefResourceHandler> GetResourceHandler(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                                     CefRefPtr<CefRequest>) override {
        return new CefStreamResourceHandler("text/html", CefStreamReader::CreateForData(html_.data(), html_.size()));
    }
    ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                     CefRefPtr<CefRequest> request, CefRefPtr<CefCallback> callback) override {
        return filter_->OnBeforeResourceLoad(browser, frame, request, callback);
    }
    IMPLEMENT_REFCOUNTING(Fixture);
};
#endif

class ProtocolObserver final : public CefDevToolsMessageObserver {
    __weak ChromiumView *view_;
public:
    explicit ProtocolObserver(ChromiumView *view) : view_(view) {}
    void OnDevToolsMethodResult(CefRefPtr<CefBrowser>, int identifier, bool success,
                                const void *bytes, size_t count) override {
        ChromiumView *view = view_;
        if (view.resultReceived) view.resultReceived(identifier, success, [NSData dataWithBytes:bytes length:count]);
    }
    void OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString &method, const void *params, size_t count) override {
        ChromiumView *view = view_;
        if (method == "Runtime.executionContextCreated" && view.scriptContextCreated)
            view.scriptContextCreated([NSData dataWithBytes:params length:count]);
        else if ((method == "Media.playerCreated" || method == "WebAudio.contextCreated") && view.mediaActivity)
            view.mediaActivity(string(method));
    }
    void OnDevToolsAgentDetached(CefRefPtr<CefBrowser>) override {
        ChromiumView *view = view_;
        if (view.disconnected) view.disconnected();
    }
    IMPLEMENT_REFCOUNTING(ProtocolObserver);
};

// CDP can need a renderer before the first navigation. The resulting
// about:blank entry is not a user destination. In particular it must not
// take precedence over a hibernated tab's saved Back stack.
class BackHistory final : public CefNavigationEntryVisitor {
public:
    bool available = false;
    bool Visit(CefRefPtr<CefNavigationEntry> entry, bool current, int, int) override {
        if (current) return false;
        if (entry->GetURL() == "about:blank") return true;
        available = true;
        return false;
    }
    IMPLEMENT_REFCOUNTING(BackHistory);
};

class History final : public CefNavigationEntryVisitor {
    void (^visitor_)(NSString *, BOOL, BOOL, BOOL);
public:
    explicit History(decltype(visitor_) visitor) : visitor_(visitor) {}
    bool Visit(CefRefPtr<CefNavigationEntry> entry, bool current, int index, int total) override {
        bool form = (entry->GetTransitionType() & TT_SOURCE_MASK) == TT_FORM_SUBMIT;
        visitor_(string(entry->GetURL()), current, form || entry->HasPostData(), index == total - 1);
        return true;
    }
    IMPLEMENT_REFCOUNTING(History);
};
}

// CEF snapshots the initial bounds before a named profile finishes loading.
// Size the native child at insertion, not just on subsequent window resizes.
// Swift's empty/error overlays are siblings of this host, never its children.
@interface ChromiumHostView : NSView
@end

@implementation ChromiumHostView
- (void)didAddSubview:(NSView *)child {
    [super didAddSubview:child];
    child.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    child.frame = self.bounds;
}
@end

@interface ChromiumView (Lifecycle)
- (NSView *)contentHost;
- (void)attach:(CefRefPtr<CefBrowser>)browser;
- (void)detach;
@end

static CefRefPtr<CefBrowser> standalone(NSString *, CefRefPtr<CefRequestContext>);

@implementation ChromiumProfile {
@public
    CefRefPtr<CefRequestContext> context;
    CefRefPtr<Filter> filter;
    BOOL needsProfileLoad;
}
- (instancetype)initWithIdentifier:(NSString *)identifier {
    if (!(self = [super init])) return nil;
    filter = new Filter;
    if (identifier && !identifier.length) {
        context = CefRequestContext::CreateContext(CefRequestContext::GetGlobalContext(), filter);
    } else {
        CefRequestContextSettings settings;
        needsProfileLoad = identifier != nil;
        if (identifier) CefString(&settings.cache_path) = cacheRoot + "/Profile-" + identifier.UTF8String;
        context = CefRequestContext::CreateContext(settings, filter);
    }
    return self;
}
// A saved grant bypasses OnShowPermissionPrompt. Chromium is migrating
// location from a content setting to separate approximate/precise options.
- (BOOL)hasLocationOptionsGrant:(const CefString &)site {
    auto entry = context->GetWebsiteSetting(site, site, CEF_CONTENT_SETTING_TYPE_GEOLOCATION_WITH_OPTIONS);
    if (!entry || entry->GetType() != VTYPE_DICTIONARY) return NO;
    auto parts = entry->GetDictionary();
    return parts->GetInt("approximate") == CEF_CONTENT_SETTING_VALUE_ALLOW ||
           parts->GetInt("precise") == CEF_CONTENT_SETTING_VALUE_ALLOW;
}
- (void)revokeLocationGrant:(NSString *)address {
    if (!context || !address.length) return;
    const CefString site = address.UTF8String;
    if ([self hasLocationOptionsGrant:site])
        context->SetWebsiteSetting(site, site, CEF_CONTENT_SETTING_TYPE_GEOLOCATION_WITH_OPTIONS, nullptr);
    const auto legacy = CEF_CONTENT_SETTING_TYPE_GEOLOCATION;
    if (context->GetContentSetting(site, site, legacy) == CEF_CONTENT_SETTING_VALUE_ALLOW)
        context->SetContentSetting(site, site, legacy, CEF_CONTENT_SETTING_VALUE_DEFAULT);
}
#if DEBUG
// Inspect the Chromium setting directly: the JS Permissions API also
// reflects macOS authorization, which shouldn't be requested by tests.
- (BOOL)hasLocationGrant:(NSString *)address {
    const CefString site = address.UTF8String;
    return [self hasLocationOptionsGrant:site] ||
           context->GetContentSetting(site, site, CEF_CONTENT_SETTING_TYPE_GEOLOCATION) == CEF_CONTENT_SETTING_VALUE_ALLOW;
}
- (void)seedLocationGrant:(NSString *)address {
    if (!context || !NSClassFromString(@"XCTestCase")) return;
    const CefString site = address.UTF8String;
    auto parts = CefDictionaryValue::Create();
    parts->SetInt("approximate", CEF_CONTENT_SETTING_VALUE_ALLOW);
    parts->SetInt("precise", CEF_CONTENT_SETTING_VALUE_ALLOW);
    auto value = CefValue::Create();
    value->SetDictionary(parts);
    context->SetWebsiteSetting(site, site, CEF_CONTENT_SETTING_TYPE_GEOLOCATION_WITH_OPTIONS, value);
    context->SetContentSetting(site, site, CEF_CONTENT_SETTING_TYPE_GEOLOCATION, CEF_CONTENT_SETTING_VALUE_ALLOW);
}
#endif
- (BOOL)showClearData {
    // Use the engine's own full-profile removal UI, including IndexedDB and
    // service workers. Deleting cookies alone is not "clear website data".
    return standalone(@"chrome://settings/clearBrowserData", context) != nullptr;
}
- (BOOL)isPersistent { return context && !context->GetCachePath().empty(); }
- (void)setBlockedHosts:(NSArray<NSString *> *)hosts { filter->set(hosts); }
@end

namespace {
CefWindowInfo childWindow(ChromiumView *view) {
    CefWindowInfo info;
    NSView *host = [view contentHost];
    info.SetAsChild(CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(host),
                    CefRect(0, 0, host.bounds.size.width, host.bounds.size.height));
    info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
    return info;
}

void browserClosed(int id) {
    std::erase_if(extensions, [id](const auto &entry) { return entry.second == id; });
    browsers.erase(id);
    if (browsers.empty() && quitting) CefQuitMessageLoop();
}

// The frontend is a separate Chrome-style browser. Leave Chromium's own
// dialogs, downloads and keyboard handling intact; never give DevTools the
// inspected page’s navigation, permission or popup callbacks.
class DevToolsClient final : public CefClient, public CefLifeSpanHandler, public CefLoadHandler {
    __weak ChromiumView *frontend_;
    int id_ = 0;
public:
    explicit DevToolsClient(ChromiumView *frontend) : frontend_(frontend) {}
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        browsers.insert(browser->GetIdentifier());
        // Additional windows can inherit this client. Only the original
        // DevTools frontend can receive panel-selection commands.
        if (!id_) {
            id_ = browser->GetIdentifier();
            [frontend_ attach:browser];
        }
        if (quitting) browser->GetHost()->CloseBrowser(true);
    }

    void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int status) override {
        ChromiumView *view = frontend_;
        if (browser->GetIdentifier() == id_ && frame->IsMain() && view.loaded)
            view.loaded(string(frame->GetURL()), status);
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        if (browser->GetIdentifier() == id_) {
            ChromiumView *view = frontend_;
            // Release the browser before Swift cleans up the frontend so
            // that close() cannot issue commands to a closing CEF host.
            [view detach];
            if (view.didClose) view.didClose();
        }
        browserClosed(browser->GetIdentifier());
    }
    IMPLEMENT_REFCOUNTING(DevToolsClient);
};

class Client final : public CefClient, public PageHandlers, public CefRequestHandler, public CefLifeSpanHandler,
                     public CefDisplayHandler, public CefLoadHandler, public CefFindHandler, public CefKeyboardHandler, public CefFocusHandler {
    __weak ChromiumView *view_;
    CefRefPtr<Filter> filter_;
    // Keep an unparented popup alive until CEF accepts or aborts creation.
    std::map<int, ChromiumView *> pending_;
public:
    ChromiumView *starting = nil;
    void (^resizePopup)(NSSize) = nil;
    explicit Client(ChromiumView *view = nil, CefRefPtr<Filter> filter = nullptr)
        : PageHandlers(view), view_(view), filter_(filter) {}
    CORPUS_CLIENT_HANDLERS
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return filter_ ? this : nullptr; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
    CefRefPtr<CefFocusHandler> GetFocusHandler() override { return filter_ ? this : nullptr; }
    CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return filter_ ? this : nullptr; }
    bool OnKeyEvent(CefRefPtr<CefBrowser>, const CefKeyEvent &event, CefEventHandle) override {
        if (event.type != KEYEVENT_RAWKEYDOWN || event.windows_key_code != 'K' ||
            (event.modifiers & (EVENTFLAG_COMMAND_DOWN | EVENTFLAG_CONTROL_DOWN |
                                EVENTFLAG_SHIFT_DOWN | EVENTFLAG_ALT_DOWN)) != EVENTFLAG_COMMAND_DOWN) return false;
        ChromiumView *view = view_;
        if (view.unhandledPalette) view.unhandledPalette();
        return true;
    }
    bool OnAutoResize(CefRefPtr<CefBrowser>, const CefSize &size) override {
        if (!resizePopup) return false;
        resizePopup(NSMakeSize(size.width, size.height));
        return true;
    }
    bool OnSetFocus(CefRefPtr<CefBrowser>, FocusSource source) override {
        // Navigation in a background tab must not take keyboard focus.
        ChromiumView *view = view_;
        return !view.window || source == FOCUS_SOURCE_NAVIGATION;
    }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        browsers.insert(browser->GetIdentifier());
        ChromiumView *view = view_;
        starting = nil;
        if (opener_) {
            opener_->pending_.erase(popupID_);
            opener_ = nullptr;
        }
        if (view) [view attach:browser];
        if (quitting || (filter_ && !view)) browser->GetHost()->CloseBrowser(true);
    }

    bool DoClose(CefRefPtr<CefBrowser>) override {
        ChromiumView *view = view_;
        if (!filter_) return false;
        // The default sends performClose: to the entire parent NSWindow.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (view.didClose) view.didClose();
            [view close];
        });
        return true;
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        pending_.clear();
        browserClosed(browser->GetIdentifier());
    }

    void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString &url) override {
        ChromiumView *view = view_;
        if (frame->IsMain() && view.addressChanged) view.addressChanged(string(url));
    }
    void OnTitleChange(CefRefPtr<CefBrowser>, const CefString &title) override {
        ChromiumView *view = view_;
        if (view.titleChanged) view.titleChanged(string(title));
    }
    void OnLoadingProgressChange(CefRefPtr<CefBrowser>, double progress) override {
        ChromiumView *view = view_;
        if (view.progressChanged) view.progressChanged(progress);
    }
    void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool, bool, bool) override {
        ChromiumView *view = view_;
        if (view.changed) view.changed();
    }
    void OnLoadStart(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, TransitionType) override {
        ChromiumView *view = view_;
        if (frame->IsMain() && view.committed) view.committed(string(frame->GetURL()));
    }
    void OnLoadEnd(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, int status) override {
        ChromiumView *view = view_;
        if (frame->IsMain() && view.loaded) view.loaded(string(frame->GetURL()), status);
    }
    void OnLoadError(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, ErrorCode code,
                     const CefString &error, const CefString &address) override {
        if (!frame->IsMain()) return;
        ChromiumView *view = view_;
        if (code == ERR_ABORTED) {
            if (view.aborted) view.aborted(string(address));
        } else if (view.failed) view.failed(string(error), string(address), NO);
    }
    void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, TerminationStatus, int, const CefString &) override {
        ChromiumView *view = view_;
        if (view.failed) view.failed(@"The web process stopped.", nil, YES);
    }
    void OnFindResult(CefRefPtr<CefBrowser>, int, int count, const CefRect &, int, bool final) override {
        ChromiumView *view = view_;
        if (final && view.found) view.found(count > 0);
    }
    bool OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefRequest> request, bool gesture, bool redirect) override {
        if (!frame->IsMain()) return false;
        ChromiumView *view = view_;
        if (request->GetURL() == "about:blank") return false;
        bool form = (request->GetTransitionType() & TT_SOURCE_MASK) == TT_FORM_SUBMIT || request->GetPostData();
        return !view.beforeNavigation ||
            !view.beforeNavigation(string(request->GetURL()), string(request->GetMethod()), gesture && !redirect, form);
    }
#if DEBUG
    std::mutex fixtureLock;
    std::string fixtureURL, fixtureBody;
    CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
        CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
        bool navigation, bool, const CefString &, bool &) override {
        if (!navigation || !frame || !frame->IsMain()) return nullptr;
        std::lock_guard guard(fixtureLock);
        if (!fixtureBody.empty() && request->GetURL() == fixtureURL) return new Fixture(filter_, fixtureBody);
        return nullptr;
    }
#endif
    bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, int id,
                       const CefString &url, const CefString &, cef_window_open_disposition_t disposition,
                       bool gesture, const CefPopupFeatures &, CefWindowInfo &info, CefRefPtr<CefClient> &client,
                       CefBrowserSettings &, CefRefPtr<CefDictionaryValue> &, bool *) override {
        if (!filter_) return false;
        ChromiumView *view = view_;
        if (!gesture || !view.popup) return true;
        if (!frame->IsMain() && !url.empty() && !url.ToString().starts_with("http")) return true;
        ChromiumView *child = view.popup(string(url), disposition == CEF_WOD_NEW_BACKGROUND_TAB);
        if (!child) return true;
        // Keep Chromium's opener, request body, referrer policy and context.
        info = childWindow(child);
        pending_[id] = child;
        auto next = new Client(child, filter_);
        next->opener_ = this;
        next->popupID_ = id;
        client = next;
        return false;
    }
    void OnBeforePopupAborted(CefRefPtr<CefBrowser>, int id) override {
        auto it = pending_.find(id);
        if (it == pending_.end()) return;
        ChromiumView *child = it->second;
        pending_.erase(it);
        if (child.didClose) child.didClose();
    }
    bool OnOpenURLFromTab(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString &url,
                          cef_window_open_disposition_t disposition, bool gesture) override {
        if (disposition == CEF_WOD_CURRENT_TAB) return false;
        ChromiumView *view = view_;
        if (gesture && view.opened && (frame->IsMain() || url.ToString().starts_with("http")))
            view.opened(string(url), disposition == CEF_WOD_NEW_BACKGROUND_TAB);
        return true;
    }
private:
    CefRefPtr<Client> opener_;
    int popupID_ = 0;
    IMPLEMENT_REFCOUNTING(Client);
};

class Application final : public CefApp, public CefBrowserProcessHandler {
    std::string paths_;
    bool testing_;
public:
    Application(NSArray<NSString *> *paths, bool testing)
        : paths_([paths componentsJoinedByString:@","].UTF8String), testing_(testing) {}
    CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }
    CefRefPtr<CefClient> GetDefaultClient() override { return new Client; }
    void OnBeforeCommandLineProcessing(const CefString &process, CefRefPtr<CefCommandLine> command) override {
        if (!process.empty()) return;
        // Route HTTP challenges to the pane's GetAuthCredentials handler,
        // not Chrome's window-specific dialog on an embedded Alloy view.
        command->AppendSwitch("disable-chrome-login-prompt");
        // Never access the interactive keychain from a disposable test profile.
        if (testing_) command->AppendSwitch("use-mock-keychain");
        if (!paths_.empty()) command->AppendSwitchWithValue("load-extension", paths_);
    }
    IMPLEMENT_REFCOUNTING(Application);
};
}

NSString *ChromiumVersion(void) {
    return [NSString stringWithFormat:@"%d.%d.%d.%d", CHROME_VERSION_MAJOR, CHROME_VERSION_MINOR,
            CHROME_VERSION_BUILD, CHROME_VERSION_PATCH];
}

int ChromiumStart(NSString *root, NSArray<NSString *> *paths, BOOL testing) {
    loader = std::make_unique<CefScopedLibraryLoader>();
    if (!loader->LoadInMain()) return 1;
    [LabApplication sharedApplication];
    if (![NSApp isKindOfClass:LabApplication.class]) return 1;
    // Canonicalize before appending not-yet-created children. CEF resolves
    // existing parents (e.g. /var -> /private/var) but not missing leaves.
    char canonical[PATH_MAX];
    if (!realpath(root.fileSystemRepresentation, canonical)) return 1;
    cacheRoot = canonical;
    CefSettings settings;
    settings.command_line_args_disabled = true;
    settings.no_sandbox = false;
    CefString(&settings.root_cache_path) = root.fileSystemRepresentation;
    CefString(&settings.cache_path) = root.fileSystemRepresentation;
#if CEF_API_ADDED(15600)
    CefString(&settings.keychain_service_name) = "CorpusLab Safe Storage";
    CefString(&settings.keychain_account_name) = "CorpusLab";
#endif
    settings.log_severity = LOGSEVERITY_DISABLE;
    if (!CefInitialize(CefMainArgs(1, *_NSGetArgv()), settings,
                       new Application(paths, testing), nullptr)) return CefGetExitCode() ?: 1;
    return 0;
}

void ChromiumRun() {
    CefRunMessageLoop();
    CefShutdown();
    loader.reset();
}

void ChromiumQuit() {
    if (quitting) return;
    quitting = true;
    if (browsers.empty()) CefQuitMessageLoop();
    // Includes DevTools, settings and extension-created windows.
    const auto windows = browsers;
    for (int id : windows) {
        if (auto browser = CefBrowserHost::GetBrowserByIdentifier(id))
            browser->GetHost()->CloseBrowser(true);
    }
}

static CefRefPtr<CefBrowser> standalone(NSString *url, CefRefPtr<CefRequestContext> context) {
    if (quitting || !context) return nullptr;
    CefWindowInfo info;
    info.runtime_style = CEF_RUNTIME_STYLE_CHROME;
    return CefBrowserHost::CreateBrowserSync(info, new Client, url.UTF8String, CefBrowserSettings(),
                                              nullptr, context);
}

#include "ExtensionPopup.inc"

@implementation ChromiumView {
    CefRefPtr<CefBrowser> _browser;
    CefRefPtr<CefRegistration> _observer;
    BOOL _closed;
    ChromiumHostView *_contentHost;
}

- (NSView *)contentHost {
    if (!_contentHost) {
        _contentHost = [[ChromiumHostView alloc] initWithFrame:self.bounds];
        _contentHost.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [self addSubview:_contentHost positioned:NSWindowBelow relativeTo:nil];
    }
    return _contentHost;
}

- (BOOL)startInProfile:(ChromiumProfile *)profile {
    if (_closed || _browser || quitting || !profile->context) return NO;
    // An empty initial URL has no renderer until the first navigation.
    // Start a real blank document so CDP is available before navigation.
    CefRefPtr<Client> client = new Client(self, profile->filter);
    if (profile->needsProfileLoad) {
        // Chromium loads non-default persistent profiles asynchronously.
        // Keep the native parent valid even if the user immediately closes it.
        client->starting = self;
        return CefBrowserHost::CreateBrowser(childWindow(self), client, "about:blank", CefBrowserSettings(),
                                             nullptr, profile->context);
    }
    auto browser = CefBrowserHost::CreateBrowserSync(childWindow(self), client,
                                                    "about:blank", CefBrowserSettings(), nullptr, profile->context);
    return browser && _browser && browser->GetHost()->GetRuntimeStyle() == CEF_RUNTIME_STYLE_ALLOY;
}

- (void)attach:(CefRefPtr<CefBrowser>)browser {
    _browser = browser;
    if (_closed) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self detach]; });
        return;
    }
    _observer = browser->GetHost()->AddDevToolsMessageObserver(new ProtocolObserver(self));
    if (self.ready) self.ready();
}

- (BOOL)sendProtocolMessage:(NSData *)message {
    return _browser && !_closed && _browser->GetHost()->SendDevToolsMessage(message.bytes, message.length);
}

- (void)visitHistory:(void (^)(NSString *, BOOL, BOOL, BOOL))visitor {
    if (_browser) _browser->GetHost()->GetNavigationEntries(new History(visitor), false);
}

#if DEBUG
- (void)loadFixture:(NSString *)html address:(NSString *)address {
    if (!_browser || !NSClassFromString(@"XCTestCase")) return;
    auto client = static_cast<Client *>(_browser->GetHost()->GetClient().get());
    {
        std::lock_guard guard(client->fixtureLock);
        client->fixtureURL = address.UTF8String;
        client->fixtureBody = "<meta charset=utf-8>" + std::string(html.UTF8String);
    }
    [self navigate:address];
}
#endif

- (void)navigate:(NSString *)address {
    if (_closed || !_browser) return;
    if (auto frame = _browser->GetMainFrame()) frame->LoadURL(address.UTF8String);
}
- (void)back { if (_browser) _browser->GoBack(); }
- (void)forward { if (_browser) _browser->GoForward(); }
- (void)reload { if (_browser) _browser->Reload(); }
- (void)reloadFromOrigin { if (_browser) _browser->ReloadIgnoreCache(); }
- (void)stopLoading { if (_browser) _browser->StopLoad(); }
- (void)focus { if (_browser && self.window) _browser->GetHost()->SetFocus(true); }
- (void)zoom:(double)scale {
    if (_browser && scale > 0) _browser->GetHost()->SetZoomLevel(std::log(scale) / std::log(1.2));
}
- (void)search:(NSString *)text forward:(BOOL)forward next:(BOOL)next {
    if (!_browser) return;
    if (text.length) _browser->GetHost()->Find(text.UTF8String, forward, false, next);
    else _browser->GetHost()->StopFinding(true);
}
- (BOOL)hasBrowser { return _browser && !_closed; }
- (BOOL)hasDevTools { return _browser && _browser->GetHost()->HasDevTools(); }
- (BOOL)isLoading { return _browser && _browser->IsLoading(); }
- (BOOL)hasBackEntry {
    if (!_browser || !_browser->CanGoBack()) return NO;
    CefRefPtr<BackHistory> history = new BackHistory;
    _browser->GetHost()->GetNavigationEntries(history, false);
    return history->available;
}
- (BOOL)hasForwardEntry { return _browser && _browser->CanGoForward(); }
- (void)closeDevTools { if (_browser) _browser->GetHost()->CloseDevTools(); }
- (NSWindow *)openDevTools:(ChromiumView *)frontend {
    if (!_browser || _closed || quitting || self.hasDevTools || frontend.hasBrowser) return nil;
    // CEF requires Chrome style for DevTools, but SetAsChild forces Alloy
    // on macOS. Obtain the Chrome window after ShowDevTools returns (its
    // native handle is not yet available during OnAfterCreated).
    CefWindowInfo info;
    info.runtime_style = CEF_RUNTIME_STYLE_CHROME;
    _browser->GetHost()->ShowDevTools(info, new DevToolsClient(frontend), CefBrowserSettings(), CefPoint());
    if (!frontend->_browser) return nil;
    NSView *handle = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(frontend->_browser->GetHost()->GetWindowHandle());
    if (!handle.window) [self closeDevTools];
    return handle.window;
}

// A false result defers the decision to DoClose or OnBeforeUnloadDialog.
- (BOOL)tryCloseBrowser {
    return !_browser || _closed || _browser->GetHost()->TryCloseBrowser();
}

- (void)close {
    if (_closed) return;
    _closed = YES;
    self.didClose = nil;
    self.closeCancelled = nil;
    _observer = nullptr;
    if (!_browser) return;
    [self closeDevTools];
    if (!PageHandlers::DeferClose(_browser, ^{ [self detach]; })) [self detach];
}

- (void)detach {
    _browser = nullptr;
    // The CEF child view's dealloc notifies CEF (WindowDestroyed).
    [_contentHost removeFromSuperview];
    _contentHost = nil;
}
@end
