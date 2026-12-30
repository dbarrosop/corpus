#include <map>
#include "include/cef_parser.h"

@implementation ChromiumDownload {
@public
    CefRefPtr<CefBeforeDownloadCallback> _start;
    CefRefPtr<CefDownloadItemCallback> _control;
    dispatch_block_t _cancelChoosing;
    BOOL _cancelled;
}

- (instancetype)init {
    if ((self = [super init])) _progress = [NSProgress progressWithTotalUnitCount:-1];
    return self;
}

- (void)saveTo:(NSString *)path {
    auto callback = std::move(_start);
    _cancelChoosing = nil;
    if (callback) callback->Continue(path.fileSystemRepresentation, false);
}

- (void)cancel {
    _cancelled = YES;
    if (_cancelChoosing) {
        // Releasing an unused before-download callback cancels the download.
        auto finish = _cancelChoosing;
        _cancelChoosing = nil;
        _start = nullptr;
        finish();
    } else if (_control) {
        _control->Cancel();
    }
}
@end

class PageHandlers : public CefDownloadHandler, public CefPermissionHandler,
                     public CefJSDialogHandler, public CefDialogHandler {
public:
    explicit PageHandlers(ChromiumView *view) : page_(view) {}

    // CEF routes download notifications to the originating browser's client.
    // Keep its native child alive, but unload the page while the tab is closed.
    static bool DeferClose(CefRefPtr<CefBrowser> browser, dispatch_block_t finish) {
        auto client = browser->GetHost()->GetClient();
        auto handler = client ? client->GetDownloadHandler() : nullptr;
        auto page = static_cast<PageHandlers *>(handler.get());
        if (!page || page->downloads_.empty()) return false;
        if (!page->finishClose_) {
            page->finishClose_ = [finish copy];
            if (auto frame = browser->GetMainFrame()) frame->LoadURL("about:blank");
        }
        return true;
    }

    bool CanDownload(CefRefPtr<CefBrowser>, const CefString &url, const CefString &) override {
        return page_.beginDownload && allowedDownload(url);
    }

    bool OnBeforeDownload(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                          const CefString &name, CefRefPtr<CefBeforeDownloadCallback> callback) override {
        auto begin = page_.beginDownload;
        // Dropping the callback cancels even on Chrome-style windows.
        if (!begin || !item->IsValid()) return true;
        const auto source = item->GetOriginalUrl(), target = item->GetURL();
        if (!allowedDownload(source) || (source != target && !allowedDownload(target, true))) return true;
        const auto id = item->GetId();
        ChromiumDownload *transfer = [ChromiumDownload new];
        downloads_[id] = transfer;
        transfer->_start = callback;
        if (auto early = controls_.extract(id)) transfer->_control = early.mapped();
        CefRefPtr<PageHandlers> owner = this;
        transfer->_cancelChoosing = ^{ owner->finishDownload(id, ChromiumDownloadResultCancelled); };
        begin(transfer, text(name), text(source), text(item->GetMimeType()));
        return true;
    }

    void OnDownloadUpdated(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                           CefRefPtr<CefDownloadItemCallback> callback) override {
        if (!item->IsValid()) return;
        const auto id = item->GetId();
        auto found = downloads_.find(id);
        if (found == downloads_.end()) {
            // CEF can supply the only cancellation handle before OnBeforeDownload.
            if (item->IsInProgress() && page_.beginDownload) controls_[id] = callback;
            else controls_.erase(id);
            return;
        }
        ChromiumDownload *transfer = found->second;
        if (item->IsComplete()) finishDownload(id, ChromiumDownloadResultComplete);
        else if (item->IsCanceled()) finishDownload(id, ChromiumDownloadResultCancelled);
        else if (item->IsInterrupted()) finishDownload(id, ChromiumDownloadResultInterrupted);
        else if (transfer->_cancelled) callback->Cancel();
        else {
            transfer->_control = callback;
            transfer.progress.totalUnitCount = item->GetTotalBytes() ?: -1;
            transfer.progress.completedUnitCount = item->GetReceivedBytes();
        }
    }

    bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                                        const CefString &origin, uint32_t requested,
                                        CefRefPtr<CefMediaAccessCallback> callback) override {
        constexpr auto camera = CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE;
        constexpr auto mic = CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE;
        auto request = page_.requestPermission;
        if (!request || !frame || !frame->IsMain() || !requested || (requested & ~(camera | mic))) {
            callback->Cancel();
            return true;
        }
        ChromiumPermission access = {};
        if (requested & camera) access |= ChromiumPermissionCamera;
        if (requested & mic) access |= ChromiumPermissionMicrophone;
        request(text(origin), access, 0, ^(ChromiumPermissionDecision decision) {
            if (decision == ChromiumPermissionDecisionAllow && frame->IsValid() && frame->IsMain())
                callback->Continue(requested);
            else callback->Cancel();
        });
        return true;
    }

    bool OnShowPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t id, const CefString &origin,
                                uint32_t requested, CefRefPtr<CefPermissionPromptCallback> callback) override {
        auto request = page_.requestPermission;
        if (!request || requested != CEF_PERMISSION_TYPE_GEOLOCATION) {
            callback->Continue(CEF_PERMISSION_RESULT_DISMISS);
            return true;
        }
        request(text(origin), ChromiumPermissionLocation, id, ^(ChromiumPermissionDecision decision) {
            // DENY creates a persistent site exception. Profile policy, lack
            // of a visible window and macOS authorization aren't site choices.
            switch (decision) {
                case ChromiumPermissionDecisionAllow: callback->Continue(CEF_PERMISSION_RESULT_ACCEPT); break;
                case ChromiumPermissionDecisionDeny: callback->Continue(CEF_PERMISSION_RESULT_DENY); break;
                case ChromiumPermissionDecisionDismiss: callback->Continue(CEF_PERMISSION_RESULT_DISMISS); break;
            }
        });
        return true;
    }

    void OnDismissPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t id,
                                   cef_permission_request_result_t) override {
        if (auto dismiss = page_.dismissPermission) dismiss(id);
    }

    void mediaChanged(bool camera, bool microphone) {
        ChromiumView *page = page_;
        page.capturingCamera = camera;
        page.capturingMicrophone = microphone;
        if (page.captureChanged) page.captureChanged();
    }

    // Unlike the other callbacks, GetAuthCredentials runs on CEF's IO thread.
    bool auth(const CefString &origin, bool proxy, const CefString &host, int port,
              const CefString &scheme, CefRefPtr<CefAuthCallback> callback) {
        if (proxy || (scheme != "basic" && scheme != "digest")) return false;
        __weak ChromiumView *page = page_;
        NSString *url = text(origin), *server = text(host);
        dispatch_async(dispatch_get_main_queue(), ^{
            auto authenticate = page.authenticate;
            if (!authenticate) { callback->Cancel(); return; }
            authenticate(url, server, port, ^(NSString *user, NSString *password) {
                if (user && password) callback->Continue(user.UTF8String, password.UTF8String);
                else callback->Cancel();
            });
        });
        return true;
    }

    bool OnJSDialog(CefRefPtr<CefBrowser>, const CefString &origin, JSDialogType type,
                    const CefString &message, const CefString &initial,
                    CefRefPtr<CefJSDialogCallback> callback, bool &suppress) override {
        auto dialog = page_.scriptDialog;
        if (!dialog) { suppress = true; return false; }
        auto kind = type == JSDIALOGTYPE_ALERT ? ChromiumDialogAlert :
                    type == JSDIALOGTYPE_CONFIRM ? ChromiumDialogConfirm : ChromiumDialogPrompt;
        dialog(kind, text(CefFormatUrlForSecurityDisplay(origin)), text(message), text(initial),
               ^(BOOL accepted, NSString *input) { callback->Continue(accepted, input.UTF8String); });
        return true;
    }

    bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser, const CefString &, bool reload,
                              CefRefPtr<CefJSDialogCallback> callback) override {
        __weak ChromiumView *page = page_;
        auto dialog = page.scriptDialog;
        auto frame = browser->GetMainFrame();
        if (!dialog || !frame) callback->Continue(true, {});
        else dialog(reload ? ChromiumDialogReload : ChromiumDialogLeave,
                    text(CefFormatUrlForSecurityDisplay(frame->GetURL())), @"", @"",
                    ^(BOOL accepted, NSString *) {
                        callback->Continue(accepted, {});
                        // A veto has no corresponding DoClose notification.
                        if (!accepted && !reload) {
                            dispatch_async(dispatch_get_main_queue(), ^{
                                ChromiumView *view = page;
                                if (view.closeCancelled) view.closeCancelled();
                            });
                        }
                    });
        return true;
    }

    void OnResetDialogState(CefRefPtr<CefBrowser>) override {
        if (auto reset = page_.resetDialogs) reset();
    }

    bool OnFileDialog(CefRefPtr<CefBrowser>, FileDialogMode mode, const CefString &, const CefString &,
                      const std::vector<CefString> &filters, const std::vector<CefString> &,
                      const std::vector<CefString> &, CefRefPtr<CefFileDialogCallback> callback) override {
        auto choose = page_.chooseFiles;
        if (!choose || (mode != FILE_DIALOG_OPEN && mode != FILE_DIALOG_OPEN_MULTIPLE &&
                        mode != FILE_DIALOG_OPEN_FOLDER)) {
            callback->Cancel(); // No direct writes to the filesystem outside WebFile.
            return true;
        }
        NSMutableArray<NSString *> *types = [NSMutableArray array];
        for (const auto &filter : filters) [types addObject:text(filter)];
        choose(mode == FILE_DIALOG_OPEN_MULTIPLE, mode == FILE_DIALOG_OPEN_FOLDER, types,
               ^(NSArray<NSString *> *paths) {
            std::vector<CefString> files;
            for (NSString *path in paths) files.emplace_back(path.fileSystemRepresentation);
            if (files.empty()) callback->Cancel();
            else callback->Continue(files);
        });
        return true;
    }

private:
    __weak ChromiumView *page_;
    std::map<uint32_t, ChromiumDownload *> downloads_;
    std::map<uint32_t, CefRefPtr<CefDownloadItemCallback>> controls_;
    dispatch_block_t finishClose_ = nil;

    static NSString *text(const CefString &value) {
        return value.empty() ? @"" : [NSString stringWithCharacters:reinterpret_cast<const unichar *>(value.c_str())
                                                           length:value.length()];
    }

    static bool allowedDownload(const CefString &url, bool redirected = false) {
        const auto value = url.ToString();
        if (value.starts_with("blob:") || value.starts_with("data:")) return !redirected;
        if (!value.starts_with("https://") && !value.starts_with("http://")) return false;
        CefURLParts parts;
        return CefParseURL(url, parts) && parts.host.length && !parts.username.length && !parts.password.length;
    }

    void finishDownload(uint32_t id, ChromiumDownloadResult result) {
        auto found = downloads_.find(id);
        if (found == downloads_.end()) return;
        ChromiumDownload *transfer = found->second;
        downloads_.erase(found);
        transfer->_cancelChoosing = nil;
        transfer->_control = nullptr;
        transfer->_start = nullptr;
        if (transfer.finished) transfer.finished(result);
        transfer.finished = nil;
        if (downloads_.empty() && finishClose_) {
            dispatch_async(dispatch_get_main_queue(), finishClose_);
            finishClose_ = nil;
        }
    }
};

#define CORPUS_CLIENT_HANDLERS \
    CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; } \
    CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; } \
    CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; } \
    CefRefPtr<CefDialogHandler> GetDialogHandler() override { return this; } \
    void OnMediaAccessChange(CefRefPtr<CefBrowser>, bool camera, bool microphone) override { \
        mediaChanged(camera, microphone); \
    } \
    bool GetAuthCredentials(CefRefPtr<CefBrowser>, const CefString &origin, bool proxy, \
                            const CefString &host, int port, const CefString &, const CefString &scheme, \
                            CefRefPtr<CefAuthCallback> callback) override { \
        return auth(origin, proxy, host, port, scheme, callback); \
    }
