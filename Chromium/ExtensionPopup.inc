// A native CEF child view on macOS always uses Alloy, which cannot
// service chrome.tabs.create from an extension popup. A frameless Views host
// keeps Chrome's extension APIs without showing a browser frame or toolbar.
namespace {
class PopupWindow final : public CefWindowDelegate {
    CefRect bounds_;
public:
    explicit PopupWindow(CefRect bounds) : bounds_(bounds) {}
    CefRect GetInitialBounds(CefRefPtr<CefWindow>) override { return bounds_; }
    cef_runtime_style_t GetWindowRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }
    bool IsFrameless(CefRefPtr<CefWindow>) override { return true; }
    bool CanResize(CefRefPtr<CefWindow>) override { return false; }
    bool CanMaximize(CefRefPtr<CefWindow>) override { return false; }
    bool CanMinimize(CefRefPtr<CefWindow>) override { return false; }
    IMPLEMENT_REFCOUNTING(PopupWindow);
};
}

// Chromium 156: extensions/browser/disable_reason.h. A runtime.reload()
// can turn a command-line registration into an unpacked installation.
// Only ask Chromium to change its profile preference, never disable reasons.
static constexpr char developerModePref[] = "extensions.ui.developer_mode";
static constexpr int unsupportedDeveloperExtension = 1 << 24;

@implementation ChromiumProfile (Actions)
- (BOOL)extensionDeveloperMode {
    if (!self.isPersistent) return NO;
    auto value = context->GetPreference(developerModePref);
    return value && value->GetType() == VTYPE_BOOL && value->GetBool();
}

- (BOOL)changeExtensionDeveloperMode:(BOOL)enabled {
    if (!self.isPersistent || !context->CanSetPreference(developerModePref)) return NO;
    auto value = CefValue::Create();
    value->SetBool(enabled);
    CefString error;
    return context->SetPreference(developerModePref, value, error) && self.extensionDeveloperMode == enabled;
}

- (NSSet<NSString *> *)extensionsRequiringDeveloperMode:(NSArray<NSString *> *)identifiers {
    NSMutableSet<NSString *> *blocked = [NSMutableSet set];
    if (!self.isPersistent || !identifiers.count) return blocked;
    auto settings = context->GetPreference("extensions.settings");
    if (!settings || settings->GetType() != VTYPE_DICTIONARY) return blocked;
    auto entries = settings->GetDictionary();
    for (NSString *identifier in identifiers) {
        auto entry = entries->GetDictionary(identifier.UTF8String);
        if (!entry) continue;
        // Don't recommend Developer mode for any other or mixed disable reason.
        auto reasons = entry->GetList("disable_reasons");
        if (reasons && reasons->GetSize() == 1 && reasons->GetInt(0) == unsupportedDeveloperExtension)
            [blocked addObject:identifier];
    }
    return blocked;
}

- (BOOL)showOptions:(NSString *)url {
    if (!self.isPersistent || ![url hasPrefix:@"chrome-extension://"]) return NO;
    return standalone(url, context) != nullptr;
}

- (BOOL)extensionOpen:(NSString *)url {
    if (!self.isPersistent) return NO;
    auto it = extensions.find({context->GetCachePath().ToString(), url.UTF8String});
    if (it == extensions.end()) return NO;
    auto window = CefBrowserHost::GetBrowserByIdentifier(it->second);
    if (!window || window->IsLoading() ||
        !window->GetHost()->GetRequestContext()->IsSharingWith(context)) return NO;
    auto frame = window->GetMainFrame();
    if (!frame) return NO;
    // The popup uses client-side routes after the initial document loads.
    NSString *document = [string(frame->GetURL()) componentsSeparatedByString:@"#"].firstObject;
    return [document isEqualToString:[url componentsSeparatedByString:@"#"].firstObject];
}

- (NSWindow *)showExtension:(NSString *)url inWindow:(NSWindow *)parent frame:(NSRect)frame tabID:(int)tab
                    resize:(void (^)(NSWindow *, NSSize))resize {
    if (quitting || !self.isPersistent || ![url hasPrefix:@"chrome-extension://"]) return nil;
    ExtensionKey key{context->GetCachePath().ToString(), url.UTF8String};
    if (extensions.contains(key)) return nil;
    // CEF screen coordinates start at the top left of the primary display.
    CefRect bounds(NSMinX(frame), NSMaxY(NSScreen.screens.firstObject.frame) - NSMaxY(frame),
                   NSWidth(frame), NSHeight(frame));
    auto extra = CefDictionaryValue::Create();
    // The toolbar document is a popup even when there is no target tab.
    extra->SetString("popupURL", url.UTF8String);
    if (tab > 0) extra->SetInt("popupTab", tab);
    CefRefPtr<Client> client = new Client;
    auto content = CefBrowserView::CreateBrowserView(client, url.UTF8String, CefBrowserSettings(),
                                                      extra, context, nullptr);
    if (!content) return nil;
    auto popup = CefWindow::CreateTopLevelWindow(new PopupWindow(bounds));
    if (!popup) return nil;
    popup->AddChildView(content);
    auto browser = content->GetBrowser();
    NSView *handle = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(popup->GetWindowHandle());
    NSWindow *window = handle.window;
    if (!window || !browser || browser->GetHost()->GetRuntimeStyle() != CEF_RUNTIME_STYLE_CHROME ||
        !browser->GetHost()->GetRequestContext()->IsSharingWith(context)) {
        popup->Close();
        return nil;
    }
    extensions[key] = browser->GetIdentifier();
    if (resize) {
        // Hide the maximum frame before Show; AppKit reveals the measured popup.
        window.alphaValue = 0;
        // Blink reports layout sizes in device-independent pixels (AppKit points).
        // Don't keep a dismissed child alive for pending renderer callbacks.
        __weak NSWindow *child = window;
        client->resizePopup = ^(NSSize size) {
            NSWindow *target = child;
            if (target.parentWindow) resize(target, size);
        };
        browser->GetHost()->SetAutoResizeEnabled(true, CefSize(25, 25), CefSize(bounds.width, bounds.height));
    }
    window.excludedFromWindowsMenu = YES;
    window.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary |
                                NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
    window.hasShadow = YES;
    window.movable = NO;
    // Cocoa can restore a previous Chrome frame and include title-bar
    // insets even for a frameless Views window. Pin the content bounds
    // before attachment, and again after Show applies its placement.
    [window setFrame:frame display:NO];
    [parent addChildWindow:window ordered:NSWindowAbove];
    popup->Show();
    [window setFrame:frame display:YES];
    popup->Activate();
    content->RequestFocus();
    return window;
}

- (void)closeExtension:(NSString *)url {
    if (!self.isPersistent) return;
    auto it = extensions.find({context->GetCachePath().ToString(), url.UTF8String});
    if (it == extensions.end()) return;
    auto browser = CefBrowserHost::GetBrowserByIdentifier(it->second);
    extensions.erase(it);
    if (browser) browser->GetHost()->CloseBrowser(true);
}
@end
